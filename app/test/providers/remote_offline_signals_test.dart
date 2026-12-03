// How the app learns a remote machine is offline before the 90 s dial gives
// up (relay presence on MachineConnection), and how a dial that did give up
// recovers once the machine connects after all.
import 'dart:async';

import 'package:antgrid/connection/connection_supervisor.dart';
import 'package:antgrid/connection/peer_connection.dart';
import 'package:antgrid/connection/supervisor_state.dart';
import 'package:antgrid/providers/agent_transport.dart';
import 'package:antgrid/providers/control_plane.dart';
import 'package:antgrid/providers/relay_connection.dart';
import 'package:antgrid/providers/supervisor_status.dart';
import 'package:antgrid_relay_client/antgrid_relay_client.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/fake_agent_transport.dart';
import '../helpers/fixed_peer_connector.dart';

/// Delivers state and presence like the real service: the current state is
/// updated synchronously, listeners hear about it a microtask later.
class _PresenceRelay extends RelayService {
  _PresenceRelay() : super(crypto: CryptoService());

  final _states = StreamController<AppState>.broadcast();
  final _presence = StreamController<bool>.broadcast();
  AppState _cur = const AppState();

  @override
  Stream<AppState> get stateStream => _states.stream;
  @override
  AppState get currentState => _cur;
  @override
  Stream<bool> get peerPresenceStream => _presence.stream;

  void setState(RelayConnectionState state) {
    _cur = AppState(connectionState: state);
    _states.add(_cur);
  }

  void admit() => setState(RelayConnectionState.authenticated);
  void peer(bool online) => _presence.add(online);

  /// The real service reports presence false before it marks its socket
  /// disconnected.
  void dropSocket() {
    _presence.add(false);
    setState(RelayConnectionState.disconnected);
  }
}

class _Mechanisms extends PeerConnectionMechanisms {
  _Mechanisms()
    : super(
        machineDeviceId: 'm',
        resolveCoords: () async => const ConnCoords(
          relayUrl: 'ws://relay.test',
          agentEd25519PubB64: 'AGENT_PUB',
        ),
        peerRuntime: FixedPeerConnector.stub(),
      );

  @override
  bool get payloadConnected => false;
  @override
  bool get sessionEstablished => false;
  @override
  Future<void> connectPayload(ConnCoords coords) async =>
      throw StateError('machine unreachable');
  @override
  Future<void> release() async {}
}

const _settle = Duration(milliseconds: 20);

({MachineConnection conn, _PresenceRelay relay, List<bool?> seen}) _started() {
  final relay = _PresenceRelay();
  final conn = MachineConnection(
    machineDeviceId: 'm',
    crypto: CryptoService(),
    relayOverride: relay,
    presenceSettle: _settle,
  );
  final seen = <bool?>[];
  final sub = conn.peerOnlineStream.listen(seen.add);
  addTearDown(() async {
    await sub.cancel();
    await conn.dispose();
  });
  conn.ensureStarted(mechanisms: _Mechanisms());
  return (conn: conn, relay: relay, seen: seen);
}

Future<void> _pastSettle() => Future<void>.delayed(_settle * 3);

void main() {
  group('MachineConnection.peerOnlineStream', () {
    test('an admitted socket that hears nothing of the machine calls it '
        'absent', () async {
      final h = _started();
      h.relay.admit();
      await Future<void>.delayed(Duration.zero);
      expect(h.seen.last, isNull, reason: 'the relay gets a moment first');
      await _pastSettle();
      expect(h.seen.last, isFalse);
    });

    test('the peer-online that follows welcome keeps it online', () async {
      final h = _started();
      h.relay
        ..admit()
        ..peer(true);
      await _pastSettle();
      expect(h.seen, isNot(contains(false)));
      expect(h.seen.last, isTrue);
    });

    test('follows the relay going offline and back', () async {
      final h = _started();
      h.relay
        ..admit()
        ..peer(true);
      await Future<void>.delayed(Duration.zero);
      h.relay.peer(false);
      await Future<void>.delayed(Duration.zero);
      expect(h.seen.last, isFalse);
      h.relay.peer(true);
      await Future<void>.delayed(Duration.zero);
      expect(h.seen.last, isTrue);
    });

    test('our own socket dropping is unknown, never offline', () async {
      final h = _started();
      h.relay
        ..admit()
        ..peer(true);
      await Future<void>.delayed(Duration.zero);
      h.relay.dropSocket();
      await _pastSettle();
      expect(h.seen, isNot(contains(false)));
      expect(h.seen.last, isNull);
    });
  });

  test('a dial that timed out rebuilds once the machine connects', () async {
    final status = StreamController<SupervisorStatus?>.broadcast();
    final transport = FakeAgentTransport();
    final manager = MachineConnectionManager(crypto: CryptoService());
    addTearDown(status.close);
    addTearDown(transport.dispose);
    addTearDown(manager.disposeAll);
    var dials = 0;
    final container = ProviderContainer(
      overrides: [
        relayConnectionManagerProvider.overrideWithValue(manager),
        supervisorStatusProvider('m').overrideWith((_) => status.stream),
        agentTransportForProvider('m').overrideWith((_) async {
          dials++;
          if (dials == 1) throw TimeoutException('awaitSession');
          return transport;
        }),
      ],
    );
    addTearDown(container.dispose);
    final sub = container.listen(
      controlPlaneClientForProvider('m'),
      (_, _) {},
    );
    addTearDown(sub.close);

    await expectLater(
      container.read(controlPlaneClientForProvider('m').future),
      throwsA(isA<TimeoutException>()),
    );
    status.add(const Climbing(ConnRung.payload));
    await Future<void>.delayed(Duration.zero);
    expect(dials, 1, reason: 'still climbing: nothing to rebuild for');

    status.add(const Connected());
    await Future<void>.delayed(Duration.zero);
    final client = await container.read(
      controlPlaneClientForProvider('m').future,
    );
    expect(client, isNotNull);
    expect(dials, 2);
  });

  test('a dial that fails on a machine already connected is left for Retry', () async {
    final status = StreamController<SupervisorStatus?>.broadcast();
    final manager = MachineConnectionManager(crypto: CryptoService());
    addTearDown(status.close);
    addTearDown(manager.disposeAll);
    var dials = 0;
    final container = ProviderContainer(
      overrides: [
        relayConnectionManagerProvider.overrideWithValue(manager),
        supervisorStatusProvider('m').overrideWith((_) => status.stream),
        agentTransportForProvider('m').overrideWith((_) async {
          dials++;
          throw StateError('transport connect failed');
        }),
      ],
    );
    addTearDown(container.dispose);
    final sub = container.listen(
      controlPlaneClientForProvider('m'),
      (_, _) {},
    );
    addTearDown(sub.close);

    await expectLater(
      container.read(controlPlaneClientForProvider('m').future),
      throwsA(isA<StateError>()),
    );
    status.add(const Connected());
    await Future<void>.delayed(Duration.zero);
    // Any machine dialled or reaped reloads the status, which then replays
    // Connected: that is not this machine connecting.
    container.invalidate(supervisorStatusProvider('m'));
    await Future<void>.delayed(Duration.zero);
    status.add(const Connected());
    await Future<void>.delayed(Duration.zero);
    expect(dials, 1);
  });
}
