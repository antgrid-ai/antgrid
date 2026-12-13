import 'dart:async';

import 'package:antgrid/connection/connection_supervisor.dart';
import 'package:antgrid/connection/peer_connection.dart';
import 'package:antgrid/models/memory.dart';
import 'package:antgrid/providers/control_plane.dart';
import 'package:antgrid/providers/memory.dart';
import 'package:antgrid/providers/relay_connection.dart';
import 'package:antgrid/providers/scheduler.dart';
import 'package:antgrid/services/control_plane_client.dart';
import 'package:antgrid_peer_transport/antgrid_peer_transport.dart';
import 'package:antgrid_relay_client/antgrid_relay_client.dart';
import 'package:fake_async/fake_async.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/fake_agent_transport.dart';
import '../helpers/fixed_peer_connector.dart';

ProviderContainer _neverDials() {
  final c = ProviderContainer(
    overrides: [
      controlPlaneClientForProvider.overrideWith(
        (ref, uuid) => Completer<ControlPlaneClient?>().future,
      ),
      schedulerTargetProvider.overrideWithValue('m1'),
    ],
  );
  addTearDown(c.dispose);
  return c;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('Scheduler gives up on a machine that never connects', () {
    fakeAsync((async) {
      final c = _neverDials();
      Object? error;
      c.read(schedulerRequestProvider)('scheduler.list').catchError((Object e) {
        error = e;
        return <String, dynamic>{};
      });

      async.elapse(
        kMachineRequestDialWait - const Duration(milliseconds: 1),
      );
      expect(error, isNull);
      async.elapse(const Duration(milliseconds: 1));
      expect(
        error,
        isA<StateError>().having(
          (e) => e.message,
          'message',
          'Machine unavailable. Connect it to manage schedules.',
        ),
      );
    });
  });

  test('a resolved client is awaited until its transport establishes', () {
    fakeAsync((async) {
      final transport = FakeAgentTransport()..setEstablished(false);
      final client = ControlPlaneClient(transport: transport);
      final c = ProviderContainer(
        overrides: [
          controlPlaneClientForProvider.overrideWith((ref, uuid) async => client),
        ],
      );
      ControlPlaneClient? got;
      var done = false;
      connectedControlPlaneClient(c, 'm1').then((v) {
        got = v;
        done = true;
      });
      async.elapse(const Duration(seconds: 5));
      expect(done, isFalse);
      transport.setEstablished(true);
      async.flushMicrotasks();
      expect(got, same(client));
    });
  });

  test('a resolved client that never establishes yields null at the cap', () {
    fakeAsync((async) {
      final transport = FakeAgentTransport()..setEstablished(false);
      final client = ControlPlaneClient(transport: transport);
      final c = ProviderContainer(
        overrides: [
          controlPlaneClientForProvider.overrideWith((ref, uuid) async => client),
        ],
      );
      var done = false;
      ControlPlaneClient? got = client;
      connectedControlPlaneClient(c, 'm1').then((v) {
        got = v;
        done = true;
      });
      async.elapse(kMachineRequestDialWait - const Duration(milliseconds: 1));
      expect(done, isFalse);
      async.elapse(const Duration(milliseconds: 1));
      expect(done, isTrue);
      expect(got, isNull);
    });
  });

  test('Memory gives up on a machine that never connects', () {
    fakeAsync((async) {
      final c = _neverDials();
      Object? error;
      c
          .read(memoryRequestProvider(const MemoryTarget.machine(machineId: 'm1')))(
            {'op': 'status'},
          )
          .catchError((Object e) {
            error = e;
            return <String, dynamic>{};
          });

      async.elapse(kMachineRequestDialWait);
      expect(
        error,
        isA<MemoryException>().having((e) => e.code, 'code', 'NOT_CONNECTED'),
      );
    });
  });

  group('a blocked machine yields null without waiting out the cap', () {
    void block(MachineConnectionManager mgr, String uuid) {
      final conn = mgr.connectionFor(uuid);
      conn.ensureStarted(
        mechanisms: PeerConnectionMechanisms(
          machineDeviceId: uuid,
          resolveCoords: () async => const ConnCoords(
            relayUrl: 'wss://relay.test',
            agentEd25519PubB64: 'pin',
          ),
          peerRuntime: FailingPeerConnector(
            const PeerConnectionFailure('AUTHORIZATION_DENIED', terminal: true),
          ),
        ),
      );
      conn.nativeSupervisor!.setWanted(true);
    }

    Future<ControlPlaneClient?> run({required bool blockDuringDial}) {
      final mgr = MachineConnectionManager(crypto: CryptoService());
      addTearDown(mgr.disposeAll);
      final transport = FakeAgentTransport()..setEstablished(false);
      final client = ControlPlaneClient(transport: transport);
      addTearDown(client.dispose);
      if (!blockDuringDial) block(mgr, 'm1');
      final c = ProviderContainer(
        overrides: [
          relayConnectionManagerProvider.overrideWithValue(mgr),
          controlPlaneClientForProvider.overrideWith((ref, uuid) async {
            await Future<void>.delayed(Duration.zero);
            if (blockDuringDial) block(mgr, uuid);
            return client;
          }),
        ],
      );
      addTearDown(c.dispose);
      // Far below the cap: only the blocked status can end the wait in time.
      return connectedControlPlaneClient(
        c,
        'm1',
      ).timeout(const Duration(seconds: 5));
    }

    test('when it was already blocked', () async {
      expect(await run(blockDuringDial: false), isNull);
    });

    test('when its connection only appears during the dial', () async {
      expect(await run(blockDuringDial: true), isNull);
    });
  });

  group('a remote memory request reports how it failed', () {
    Future<Object?> failWith(String code) async {
      final transport = FakeAgentTransport()
        ..requestHandler = (_, _) => throw RpcException(code, 'x');
      final client = ControlPlaneClient(transport: transport);
      addTearDown(client.dispose);
      final c = ProviderContainer(
        overrides: [
          controlPlaneClientForProvider.overrideWith((ref, uuid) async => client),
        ],
      );
      addTearDown(c.dispose);
      try {
        await c.read(
          memoryRequestProvider(const MemoryTarget.machine(machineId: 'm1')),
        )({'op': 'status'});
      } catch (e) {
        return e;
      }
      return null;
    }

    for (final (code, want) in [
      ('E_NOT_CONNECTED', 'NOT_CONNECTED'),
      ('E_TIMEOUT', 'E_TIMEOUT'),
      ('E_SESSION_DOWN', 'TRANSPORT'),
    ]) {
      test('$code as $want', () async {
        expect(
          await failWith(code),
          isA<MemoryException>().having((e) => e.code, 'code', want),
        );
      });
    }

    test('a refusal as the bridge worded it', () async {
      expect(
        await failWith('FORBIDDEN'),
        isA<RpcException>().having((e) => e.code, 'code', 'FORBIDDEN'),
      );
    });
  });
}
