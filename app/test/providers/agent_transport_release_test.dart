// A stream transport bound by a superseded provider build must not be left
// reopening with no owner, and must not be disposed out from under a newer
// build that adopted it.
import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:antgrid/connection/connection_supervisor.dart';
import 'package:antgrid/connection/peer_connection.dart';
import 'package:antgrid/providers/account_agents.dart';
import 'package:antgrid/providers/agent_transport.dart';
import 'package:antgrid/providers/connection_identity.dart';
import 'package:antgrid/providers/device_provisioning.dart';
import 'package:antgrid/providers/peer_runtime.dart';
import 'package:antgrid/providers/providers.dart';
import 'package:antgrid/providers/relay_connection.dart';
import 'package:antgrid/services/account_agents_api.dart';
import 'package:antgrid/services/keychain_device_store.dart';
import 'package:antgrid/storage/recent_agents_store.dart';
import 'package:antgrid_relay_client/antgrid_relay_client.dart';
import 'package:cryptography/cryptography.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/prefs_test_mock.dart';
import '../helpers/test_license_token_minter.dart';
import '../helpers/test_peer_runtime.dart';
import '../helpers/test_store_overrides.dart';

class _FakeHandshaker implements SessionHandshaker {
  @override
  Future<bool> perform() async => true;

  @override
  void abort() {}
}

/// A minimal [PeerLink] double: enough to establish a [MachineSession] and
/// open native project streams over it.
class _FakeLink implements PeerLink {
  final _messages = StreamController<IncomingSessionRecord>.broadcast();
  final _states = StreamController<PeerLinkState>.broadcast();

  /// Every native project stream opened, in call order — a reopen appends a
  /// SECOND entry rather than replacing the first.
  final openedStreams = <_FakeProjectStream>[];

  @override
  bool get isDispatchAllowed => true;
  @override
  Stream<IncomingSessionRecord> get messageStream => _messages.stream;
  @override
  Stream<PeerLinkState> get payloadStateStream => _states.stream;
  @override
  Stream<PeerPath> get pathStream => const Stream.empty();
  @override
  Stream<PeerLinkFailure> get failureStream => const Stream.empty();
  @override
  PeerLinkDiagnostic? get netTap => null;

  @override
  Future<PeerSendOutcome> sendRecord(Uint8List payload) async =>
      PeerSendOutcome.accepted;

  @override
  Future<PeerStream> openStream(
    StreamOpen open, {
    required int maxRecordBytes,
    required int maxQueuedBytes,
    int? rawAfterRecords,
  }) async {
    final stream = _FakeProjectStream(open);
    openedStreams.add(stream);
    return stream;
  }

  /// Counts closes without closing the controllers: the one [MachineSession]
  /// under test re-handshakes over this same link after a failed attempt
  /// closes it, which is how the production wrapper (`LeasedPeerLink`)
  /// redials underneath a session.
  int closes = 0;

  @override
  Future<void> close() async {
    closes++;
  }

  /// Simulates the payload socket itself dying, distinct from any single
  /// project's own stream ending — this is what MachineSession's own
  /// liveness/close path reacts to.
  void simulateSocketClosed() => _states.add(PeerLinkState.closed);

  /// Injects a plaintext record on the session stream — a control-plane
  /// `AbMessage` or a session frame, told apart only by its own `type`.
  void inject(Map<String, dynamic> message) => _messages.add(
    IncomingSessionRecord(
      payload: Uint8List.fromList(utf8.encode(jsonEncode(message))),
    ),
  );
}

/// One project's native stream, the bridge side.
class _FakeProjectStream implements PeerStream {
  _FakeProjectStream(this.open);

  final StreamOpen open;
  final _records = StreamController<Uint8List>.broadcast();
  final sent = <Map<String, dynamic>>[];
  bool _ended = false;

  @override
  Stream<Uint8List> get records => _records.stream;

  @override
  Future<PeerSendOutcome> send(Uint8List record) async {
    sent.add(jsonDecode(utf8.decode(record)) as Map<String, dynamic>);
    return PeerSendOutcome.accepted;
  }

  final sentRaw = <Uint8List>[];

  @override
  Future<PeerSendOutcome> sendRaw(Uint8List bytes) async {
    sentRaw.add(bytes);
    return PeerSendOutcome.accepted;
  }

  // The bridge answers an app FIN or reset by ending its own half, which is
  // what lets a disposed transport release its slot.
  @override
  Future<void> reset() async => end();
  bool finishCalled = false;

  @override
  Future<void> finish() async {
    finishCalled = true;
    end();
  }

  void injectStreamReady(String projectId) => _injectJson({
    'type': 'stream-ready',
    'projectId': projectId,
  });

  void _injectJson(Map<String, dynamic> json) {
    if (!_ended && !_records.isClosed) {
      _records.add(Uint8List.fromList(utf8.encode(jsonEncode(json))));
    }
  }

  /// Ends the bridge's send half — the stream's OWN end, which is what
  /// drives StreamTransport's reopen (never our own reset/finish).
  void end() {
    if (_ended) return;
    _ended = true;
    unawaited(_records.close());
  }

  int countSent(String type) => sent.where((m) => m['type'] == type).length;
}

const _machine = 'machine-uuid';
const _projectId = 'p1';
const _registrationId = '$_machine.$_projectId';
const _agentPubB64 = 'AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=';

class _RecordingSession extends MachineSession {
  _RecordingSession({required super.relay, required super.handshaker})
    : super(machineDeviceId: _machine);

  int openCalls = 0;

  @override
  Future<StreamTransport> openProject(
    String projectId,
    Map<String, dynamic> startMessage, {
    Duration timeout = kProjectStartAllowance,
  }) {
    openCalls++;
    return super.openProject(projectId, startMessage, timeout: timeout);
  }
}

/// Hands the transport builder a prepared session instead of dialling one.
class _SessionConnection extends MachineConnection {
  _SessionConnection(this._session, RelayService relay)
    : super(
        machineDeviceId: _machine,
        crypto: CryptoService(),
        relayOverride: relay,
      );

  final MachineSession _session;

  @override
  void ensureStarted({
    required PeerConnectionMechanisms mechanisms,
    CentralControlContract? central,
  }) {}

  @override
  Future<MachineSession> awaitSession({
    Duration timeout = const Duration(seconds: 90),
  }) async => _session;
}

class _IdleRelay extends RelayService {
  _IdleRelay() : super(crypto: CryptoService());
}

class _SessionManager extends MachineConnectionManager {
  _SessionManager(this._conn) : super(crypto: CryptoService());

  final MachineConnection _conn;

  @override
  MachineConnection connectionFor(String machineDeviceId) => _conn;

  @override
  MachineConnection? peek(String machineDeviceId) => _conn;
}

Future<DeviceRecord> _connectionRecord() async {
  final seed = List<int>.generate(32, (i) => (i * 5 + 1) % 256);
  final kp = await Ed25519().newKeyPairFromSeed(seed);
  final pub = await kp.extractPublicKey();
  return DeviceRecord(
    userId: 'u-1',
    deviceUuid: 'controller-device-uuid',
    clientId: 'cid',
    clientSecret: 'csec',
    ed25519Pub: base64Encode(pub.bytes),
    ed25519Priv: base64Encode(seed),
    x25519Pub: base64Encode(List<int>.filled(32, 5)),
    x25519Priv: base64Encode(List<int>.filled(32, 6)),
  );
}

Future<void> _waitFor(
  bool Function() until, {
  Duration timeout = const Duration(seconds: 10),
}) async {
  final deadline = DateTime.now().add(timeout);
  while (!until() && DateTime.now().isBefore(deadline)) {
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late TestStoreOverrides stores;
  late _FakeLink link;
  late _RecordingSession session;
  late ProviderContainer container;

  setUp(() async {
    useInMemoryPrefs();
    stores = await buildTestStoreOverrides();
    final now = DateTime.now();
    await stores.recentAgentsStore.upsert(
      RecentAgent(
        agentDeviceId: _machine,
        agentLabel: _machine,
        agentEd25519Pubkey: _agentPubB64,
        relayUrl: 'wss://relay.example/ws',
        pairedAt: now,
        lastConnectedAt: now,
      ),
    );
    link = _FakeLink();
    session = _RecordingSession(relay: link, handshaker: _FakeHandshaker());
    session.start();
    await session.ensureEstablished();
    final record = await _connectionRecord();
    container = ProviderContainer(
      overrides: [
        ...stores.overrides,
        peerRuntimeProvider.overrideWith((ref) async {
          final runtime = TestPeerRuntime();
          ref.onDispose(runtime.dispose);
          return runtime;
        }),
        accountAgentsProvider.overrideWith(
          (_) async => const <InventoryAgent>[],
        ),
        localDeviceUuidProvider.overrideWith((_) async => 'this-device'),
        connectionDeviceRecordProvider.overrideWith((_) async => record),
        connectionTokenMinterProvider.overrideWith(
          (_) async => TestLicenseTokenMinter(),
        ),
        cryptoServiceProvider.overrideWith((_) => CryptoService()),
        relayConnectionManagerProvider.overrideWithValue(
          _SessionManager(_SessionConnection(session, _IdleRelay())),
        ),
      ],
    );
  });

  tearDown(() async {
    container.dispose();
    await session.dispose();
    await stores.close();
  });

  test('a build superseded during the bind releases its hold, the newer '
      'build keeps a live transport, and the last release disposes it', () async {
    link.inject({'type': 'stream-ready', 'projectId': _projectId});
    await Future<void>.delayed(const Duration(milliseconds: 20));

    container.listen(agentTransportForProvider(_registrationId), (_, _) {});
    await _waitFor(() => session.openCalls == 1);
    container.invalidate(agentTransportForProvider(_registrationId));
    await _waitFor(() => session.openCalls == 2);
    expect(session.openCalls, 2, reason: 'the rebuild joined the same bind');

    link.openedStreams.single.injectStreamReady(_projectId);
    final transport =
        await container.read(agentTransportForProvider(_registrationId).future)
            as StreamTransport;
    await Future<void>.delayed(const Duration(milliseconds: 50));

    expect(identical(session.projectTransport(_projectId), transport), isTrue);
    expect(transport.isProjectBound, isTrue);
    expect(link.openedStreams, hasLength(1));
    expect(
      link.openedStreams.single.finishCalled,
      isFalse,
      reason: 'the superseded build must not dispose the adopted transport',
    );

    // Had the superseded build kept its hold, the newer build's release would
    // leave one holder and the transport would reopen with no owner.
    container.dispose();
    await _waitFor(() => link.openedStreams.single.finishCalled);
    expect(link.openedStreams.single.finishCalled, isTrue);
  }, timeout: const Timeout(Duration(seconds: 30)));

  test('the last release disposes the project transport', () async {
    link.inject({'type': 'stream-ready', 'projectId': _projectId});
    await Future<void>.delayed(const Duration(milliseconds: 20));

    container.listen(agentTransportForProvider(_registrationId), (_, _) {});
    await _waitFor(() => session.openCalls == 1);
    link.openedStreams.single.injectStreamReady(_projectId);
    final transport =
        await container.read(agentTransportForProvider(_registrationId).future)
            as StreamTransport;
    expect(transport.isProjectBound, isTrue);

    container.dispose();
    await _waitFor(() => link.openedStreams.single.finishCalled);

    expect(link.openedStreams.single.finishCalled, isTrue);
  }, timeout: const Timeout(Duration(seconds: 30)));
}
