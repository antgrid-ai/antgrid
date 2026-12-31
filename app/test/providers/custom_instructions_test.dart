import 'dart:async';

import 'package:antgrid/demo/demo_identity.dart';
import 'package:antgrid/launcher/host_control_client.dart';
import 'package:antgrid/launcher/host_controller.dart';
import 'package:antgrid/lead/custom_instructions.dart';
import 'package:antgrid/models/memory.dart' show MemoryTarget;
import 'package:antgrid/providers/account_machines.dart';
import 'package:antgrid/providers/control_plane.dart';
import 'package:antgrid/providers/custom_instructions.dart';
import 'package:antgrid/providers/demo_mode.dart';
import 'package:antgrid/providers/provider_retry.dart';
import 'package:antgrid/providers/value_controller.dart';
import 'package:antgrid/services/control_plane_client.dart';
import 'package:antgrid_relay_client/antgrid_relay_client.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/fake_agent_transport.dart';

const _remote = MemoryTarget.machine(machineId: 'm1');
const _local = MemoryTarget.machine();

class _Online extends Notifier<bool> {
  @override
  bool build() => true;
  void set(bool value) => state = value;
}

final _online = NotifierProvider<_Online, bool>(_Online.new);

/// A container whose machines are connected while [_online] is true, and whose
/// requests [answer] serves.
({ProviderContainer c, List<Map<String, dynamic>> asked}) _rig(
  FutureOr<Map<String, dynamic>> Function() answer, {
  bool demo = false,
}) {
  final asked = <Map<String, dynamic>>[];
  final c = ProviderContainer(
    retry: noProviderRetry,
    overrides: [
      demoModeProvider.overrideWith(() => ValueController(demo)),
      machineConnectedProvider.overrideWith((ref, _) => ref.watch(_online)),
      customInstructionsRequestProvider.overrideWith(
        (ref, _) => (request) async {
          asked.add(request);
          return answer();
        },
      ),
    ],
  );
  addTearDown(c.dispose);
  return (c: c, asked: asked);
}

Future<CustomInstructionsRead> _read(ProviderContainer c) {
  final sub = c.listen(customInstructionsProvider(_remote).future, (_, _) {});
  addTearDown(sub.close);
  return sub.read();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'a machine that is not connected is not asked, and is once it is',
    () async {
      final rig = _rig(() => {'text': 'Ask first.', 'revision': 'r1'});
      rig.c.read(_online.notifier).set(false);
      expect(await _read(rig.c), isA<CustomInstructionsNotConnected>());
      expect(rig.asked, isEmpty);

      rig.c.read(_online.notifier).set(true);
      final read = await _read(rig.c);
      expect((read as CustomInstructionsLoaded).current.text, 'Ask first.');
      expect(rig.asked, [
        {'op': 'get'},
      ]);
    },
  );

  test('the sample has none, and is not asked', () async {
    final rig = _rig(() => {'text': '', 'revision': 'none'}, demo: true);
    expect(await _read(rig.c), isA<CustomInstructionsUnsupported>());
    expect(rig.asked, isEmpty);
  });

  for (final (route, error) in <(String, Object)>[
    ('this computer', HostControlException('BAD_REQUEST', 'x')),
    ('a remote machine', RpcException('E_UNKNOWN_METHOD', 'x')),
  ]) {
    test('an older bridge on $route reads as unsupported', () async {
      expect(
        await _read(_rig(() => throw error).c),
        isA<CustomInstructionsUnsupported>(),
      );
    });
  }

  for (final (what, answer) in <(String, Map<String, dynamic> Function())>[
    ('an unreadable file', () => throw RpcException('UNREADABLE', 'x')),
    ('a malformed answer', () => {'revision': 'r1'}),
  ]) {
    test('$what is a failure, not an empty text', () async {
      await expectLater(_read(_rig(answer).c), throwsA(anything));
    });
  }

  group('the remote route', () {
    ProviderContainer remote(FakeAgentTransport transport) {
      final client = ControlPlaneClient(transport: transport);
      addTearDown(client.dispose);
      final c = ProviderContainer(
        retry: noProviderRetry,
        overrides: [
          controlPlaneClientForProvider.overrideWith((ref, _) async => client),
        ],
      );
      addTearDown(c.dispose);
      return c;
    }

    test('calls the RPC with the params as given', () async {
      final calls = <(String, Object?)>[];
      final transport = FakeAgentTransport()
        ..requestHandler = (method, params) async {
          calls.add((method, params));
          return {'text': '', 'revision': 'none'};
        };
      await remote(transport).read(customInstructionsRequestProvider(_remote))({
        'op': 'get',
      });
      expect(calls.single.$1, 'customInstructions.request');
      expect(calls.single.$2, {'op': 'get'});
    });

    for (final (code, want) in [
      ('E_NOT_CONNECTED', 'NOT_CONNECTED'),
      ('E_TIMEOUT', 'E_TIMEOUT'),
      ('E_SESSION_DOWN', 'TRANSPORT'),
      ('TOO_LONG', 'TOO_LONG'),
    ]) {
      test('$code is reported as $want', () async {
        final transport = FakeAgentTransport()
          ..requestHandler = (_, _) => throw RpcException(code, 'x');
        Object? error;
        try {
          await remote(
            transport,
          ).read(customInstructionsRequestProvider(_remote))({'op': 'get'});
        } catch (e) {
          error = e;
        }
        expect(customInstructionsErrorCode(error!), want);
      });
    }
  });

  test("this computer's host is never started for it", () async {
    var spawned = 0;
    final c = ProviderContainer(
      overrides: [
        hostControllerProvider.overrideWithValue(
          HostController(
            readHost: () async => null,
            spawnHost: () async {
              spawned++;
              throw StateError('spawned');
            },
          ),
        ),
      ],
    );
    addTearDown(c.dispose);
    await expectLater(
      c.read(customInstructionsRequestProvider(_local))({'op': 'get'}),
      throwsA(
        isA<CustomInstructionsException>().having(
          (e) => e.code,
          'code',
          'NOT_CONNECTED',
        ),
      ),
    );
    expect(spawned, 0);
  });

  test('the sample refuses a save', () async {
    final c = ProviderContainer(
      overrides: [demoModeProvider.overrideWith(() => ValueController(true))],
    );
    addTearDown(c.dispose);
    await expectLater(
      c.read(customInstructionsRequestProvider(_local))({'op': 'set'}),
      throwsA(
        isA<CustomInstructionsException>().having(
          (e) => e.code,
          'code',
          kDemoRefusalCode,
        ),
      ),
    );
  });
}
