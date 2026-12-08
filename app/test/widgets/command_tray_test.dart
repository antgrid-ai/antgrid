import 'dart:async';

import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
// Riverpod 3 keeps `Override` out of the main barrel.
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';

import 'package:antgrid/design/ab_carbon.dart';
import 'package:antgrid/models/ab_message.dart' show CommandInfo;
import 'package:antgrid/models/command_models.dart';
import 'package:antgrid/providers/agent_transport.dart'
    show selectedRegistrationIdProvider;
import 'package:antgrid/project/project_session.dart';
import 'package:antgrid/project/project_session_registry.dart';
import 'package:antgrid/providers/providers.dart';
import 'package:antgrid/storage/cached_sessions_store.dart';
import 'package:antgrid/widgets/command_bar.dart';

import '../helpers/carbon_guard.dart';
import '../helpers/fake_agent_transport.dart';
import '../helpers/prefs_test_mock.dart';

const _commands = [
  CommandInfo(name: 'build'),
  CommandInfo(name: 'deploy', confirm: true),
];

CommandState _state(String name, CommandStatus status) => CommandState(
  current: CommandExecution(
    commandName: name,
    projectId: 'p',
    status: status,
    output: CommandOutput(),
  ),
);

Widget _app(List<Override> overrides) => ProviderScope(
  overrides: [
    commandsProvider.overrideWithValue(_commands),
    ...overrides,
  ],
  child: const MaterialApp(
    home: Scaffold(
      body: Column(
        children: [
          Expanded(child: SizedBox.expand()),
          CommandTray(),
        ],
      ),
    ),
  ),
);

CarbonButton _button(WidgetTester tester, String name) =>
    tester.widget<CarbonButton>(find.widgetWithText(CarbonButton, name));

void main() {
  testWidgets('renders a ghost button per command, in Carbon only', (
    tester,
  ) async {
    await tester.pumpWidget(
      _app([
        commandStateProvider.overrideWith(
          (ref) => const Stream<CommandState>.empty(),
        ),
      ]),
    );

    expect(find.byType(CarbonButton), findsNWidgets(2));
    expect(_button(tester, 'build').kind, CarbonButtonKind.ghost);
    expect(_button(tester, 'build').icon, isNull);
    // A command that asks first carries the shield before it has ever run.
    expect(_button(tester, 'deploy').icon, isNotNull);
    expect(abWidgetsInScope(tester), isEmpty);
  });

  testWidgets('no commands mounts no Carbon scope', (tester) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [commandsProvider.overrideWithValue(const [])],
        child: const MaterialApp(home: Scaffold(body: CommandTray())),
      ),
    );

    expect(find.byType(AbCarbonScope), findsNothing);
  });

  testWidgets('a running command is busy and a finished one keeps its result', (
    tester,
  ) async {
    final controller = StreamController<CommandState>.broadcast();
    addTearDown(controller.close);
    await tester.pumpWidget(
      _app([commandStateProvider.overrideWith((ref) => controller.stream)]),
    );

    controller.add(_state('build', CommandStatus.running));
    await tester.pump();
    await tester.pump();
    expect(_button(tester, 'build').busy, isTrue);
    expect(_button(tester, 'deploy').busy, isFalse);

    controller.add(_state('build', CommandStatus.failed));
    await tester.pump();
    await tester.pump();
    final failed = _button(tester, 'build');
    expect(failed.busy, isFalse);
    expect((failed.icon! as CarbonIcon).icon, CarbonIcons.errorFilled);

    controller.add(_state('build', CommandStatus.success));
    await tester.pump();
    await tester.pump();
    expect(
      (_button(tester, 'build').icon! as CarbonIcon).icon,
      CarbonIcons.checkmarkFilled,
    );
  });

  testWidgets('a confirm command asks first and runs on Run', (tester) async {
    useInMemoryPrefs();
    final transport = FakeAgentTransport();
    final session = ProjectSession(
      projectId: 'p',
      transport: transport,
      mode: ProjectSessionMode.local,
      cachedSessionsStore: await CachedSessionsStore.open(),
      onClose: () async => transport.dispose(),
    );
    addTearDown(() => unawaited(session.close()));

    await tester.pumpWidget(
      _app([
        selectedRegistrationIdProvider.overrideWithValue('p'),
        projectSessionProvider.overrideWith((ref, id) async => session),
      ]),
    );
    final container = ProviderScope.containerOf(
      tester.element(find.byType(CommandTray)),
    );
    await container.read(projectSessionProvider('p').future);
    await tester.pump();

    await tester.tap(find.widgetWithText(CarbonButton, 'deploy'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    expect(find.text('Run "deploy"?'), findsOneWidget);
    expect(transport.sent.where((m) => m['type'] == 'command:run'), isEmpty);

    await tester.tap(find.text('Run'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    final sent = transport.sent.where((m) => m['type'] == 'command:run');
    expect(sent, hasLength(1));
    expect(sent.single['commandName'], 'deploy');
    expect(sent.single['confirmed'], isTrue);
  });
}
