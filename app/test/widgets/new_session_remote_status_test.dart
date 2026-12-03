import 'dart:async';

import 'package:antgrid/connection/supervisor_state.dart';
import 'package:antgrid/design/ab_carbon.dart';
import 'package:antgrid/design/ab_theme.dart';
import 'package:antgrid/providers/agent_setup.dart';
import 'package:antgrid/providers/control_plane.dart';
import 'package:antgrid/providers/new_session_picker.dart';
import 'package:antgrid/providers/supervisor_status.dart';
import 'package:antgrid/services/control_plane_client.dart';
import 'package:antgrid/widgets/new_session/new_session_remote_status.dart';
import 'package:antgrid/widgets/new_session/picker_sources.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/fake_agent_transport.dart';
import '../helpers/prefs_test_mock.dart';

const _work = (uuid: 'work', label: 'Work laptop');

List<Override> _remote(
  AsyncValue<Map<String, String?>?> tools,
  SupervisorStatus status, {
  bool? peerOnline,
}) => [
  newSessionRemoteMachineProvider.overrideWithValue(_work),
  newSessionDetectedToolsProvider.overrideWithValue(tools),
  supervisorStatusProvider('work').overrideWith((_) => Stream.value(status)),
  machinePeerOnlineProvider(
    'work',
  ).overrideWith((_) => Stream.value(peerOnline)),
];

Widget _host(List<Override> overrides) => ProviderScope(
  overrides: overrides,
  child: MaterialApp(
    theme: buildAbTheme(),
    home: const Scaffold(
      body: AbCarbonScope(child: NewSessionRemoteStatus()),
    ),
  ),
);

final _offline = AsyncError<Map<String, String?>?>(
  StateError('Computer is not connected'),
  StackTrace.empty,
);

void main() {
  setUp(useInMemoryPrefs);

  testWidgets('connecting shows progress and no button', (tester) async {
    await tester.pumpWidget(
      _host(_remote(const AsyncLoading(), const Climbing(ConnRung.wanted))),
    );
    await tester.pump();
    expect(find.text('Connecting to Work laptop…'), findsOneWidget);
    expect(find.text('Reconnect'), findsNothing);
  });

  testWidgets('a machine the relay sees keeps connecting quietly', (
    tester,
  ) async {
    await tester.pumpWidget(
      _host(
        _remote(
          const AsyncLoading(),
          const Climbing(ConnRung.coords),
          peerOnline: true,
        ),
      ),
    );
    await tester.pump();
    expect(find.text('Connecting to Work laptop…'), findsOneWidget);
    expect(find.text('Reconnect'), findsNothing);
  });

  testWidgets('a machine the relay reports absent is offline before the dial '
      'gives up', (tester) async {
    await tester.pumpWidget(
      _host(
        _remote(
          const AsyncLoading(),
          const Climbing(ConnRung.coords),
          peerOnline: false,
        ),
      ),
    );
    // The offline verdict derives from two streams: a frame after they emit.
    await tester.pump();
    await tester.pump();
    expect(
      find.textContaining('Work laptop is offline', findRichText: true),
      findsOneWidget,
    );
    expect(find.text('Reconnect'), findsOneWidget);
    expect(find.text('Connecting to Work laptop…'), findsNothing);
  });

  testWidgets('an unreachable machine offers Reconnect', (tester) async {
    await tester.pumpWidget(
      _host(_remote(_offline, const Climbing(ConnRung.wanted))),
    );
    await tester.pump();
    expect(
      find.textContaining('Work laptop is offline', findRichText: true),
      findsOneWidget,
    );
    expect(find.text('Reconnect'), findsOneWidget);
  });

  testWidgets('a connected machine without an advert offers Retry', (
    tester,
  ) async {
    await tester.pumpWidget(_host(_remote(_offline, const Connected())));
    await tester.pump();
    expect(
      find.text('Couldn’t check coding agents on Work laptop'),
      findsOneWidget,
    );
    expect(find.text('Retry'), findsOneWidget);
  });

  testWidgets('says nothing once the machine has answered', (tester) async {
    await tester.pumpWidget(
      _host(_remote(const AsyncData({}), const Connected())),
    );
    await tester.pump();
    expect(find.byType(Text), findsNothing);
  });

  testWidgets('Reconnect is busy until the retry settles', (tester) async {
    final transport = FakeAgentTransport();
    final client = ControlPlaneClient(transport: transport);
    addTearDown(transport.dispose);
    addTearDown(client.dispose);
    final refresh = Completer<Map<String, dynamic>>();
    transport.requestHandler = (_, _) => refresh.future;
    await tester.pumpWidget(
      _host([
        ..._remote(_offline, const Climbing(ConnRung.wanted)),
        controlPlaneClientForProvider('work').overrideWith((_) async => client),
      ]),
    );
    await tester.pump();
    await tester.tap(find.text('Reconnect'));
    await tester.pump();
    expect(find.text('Reconnecting…'), findsOneWidget);
    expect(find.text('Reconnect'), findsNothing);

    refresh.complete({
      'frames': [
        {
          'type': 'agent:tools',
          'tools': [
            {'tool': 'codex', 'label': 'Codex'},
          ],
        },
      ],
    });
    await tester.pumpAndSettle();
    expect(transport.requests, hasLength(1));
    expect(find.text('Reconnect'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  group('setup gating for a remote machine', () {
    ProviderContainer container(
      AsyncValue<Map<String, String?>?> tools, {
      AgentSetupMachine? machine = _work,
    }) {
      final c = ProviderContainer(
        overrides: [
          newSessionRemoteMachineProvider.overrideWithValue(machine),
          newSessionDetectedToolsProvider.overrideWithValue(tools),
        ],
      );
      addTearDown(c.dispose);
      return c;
    }

    test('connecting keeps the composer and blocks a start', () {
      final c = container(const AsyncLoading());
      expect(c.read(newSessionNeedsAgentSetupProvider), isFalse);
      expect(c.read(newSessionRemoteWaitingProvider), isTrue);
    });

    test('unreachable keeps the composer and blocks a start', () {
      final c = container(_offline);
      expect(c.read(newSessionNeedsAgentSetupProvider), isFalse);
      expect(c.read(newSessionRemoteWaitingProvider), isTrue);
    });

    test('a machine that answered with no agents needs setup', () {
      final c = container(const AsyncData({}));
      expect(c.read(newSessionNeedsAgentSetupProvider), isTrue);
      expect(c.read(newSessionRemoteWaitingProvider), isFalse);
    });

    test('this computer keeps setup while its check runs', () {
      final c = container(const AsyncLoading(), machine: null);
      expect(c.read(newSessionNeedsAgentSetupProvider), isTrue);
      expect(c.read(newSessionRemoteWaitingProvider), isFalse);
    });
  });

  test('the remote machine follows the visible machine source', () {
    const source = PickerSource(
      id: 'machine:work',
      label: 'Work laptop',
      isLocal: false,
      projects: [],
      machineUuid: 'work',
    );
    final c = ProviderContainer(
      overrides: [
        pickerSourcesProvider.overrideWithValue(const [source]),
        visiblePickerSourceProvider.overrideWithValue(source),
      ],
    );
    addTearDown(c.dispose);
    expect(c.read(newSessionRemoteMachineProvider), _work);
  });
}
