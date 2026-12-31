import 'package:antgrid/design/ab_carbon.dart';
import 'package:antgrid/lead/lead_strings.dart';
import 'package:antgrid/lead/lead_ui_api.dart';
import 'package:antgrid/models/agent_descriptor.dart';
import 'package:antgrid/models/agent_work_status.dart';
import 'package:antgrid/models/lead_state.dart';
import 'package:antgrid/models/session_entry.dart';
import 'package:antgrid/project/project_session.dart';
import 'package:antgrid/project/project_session_registry.dart';
import 'package:antgrid/providers/agent_transport.dart';
import 'package:antgrid/providers/lead.dart';
import 'package:antgrid/providers/lead_hand_over.dart';
import 'package:antgrid/providers/project_index.dart';
import 'package:antgrid/providers/project_work_status.dart';
import 'package:antgrid/providers/sessions.dart';
import 'package:antgrid/services/lead_service.dart' show LeadActionKind;
import 'package:antgrid/storage/cached_sessions_store.dart';
import 'package:antgrid/widgets/session_overflow_menu.dart';
import 'package:antgrid/widgets/session_row.dart';
import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/fake_agent_transport.dart';
import '../helpers/prefs_test_mock.dart';
import '../helpers/test_store_overrides.dart';
import '../helpers/toast_host.dart';
import '../lead/lead_fixtures.dart';

const _projectId = 'p';

SessionEntry _entry({
  String? agentKey = 'claude-code',
  String? conversation = 'conv-1',
  String? leadTaskId,
  bool handedOver = false,
  bool running = true,
  String? role,
  String? command,
}) => SessionEntry(
  id: 's1',
  name: 'Login fix',
  createdAt: 0,
  lastUsedAt: 0,
  archived: false,
  running: running,
  forkSupported: true,
  handoffSupported: true,
  agentKey: agentKey,
  agentSessionId: conversation,
  leadTaskId: leadTaskId,
  leadHandedOver: handedOver,
  role: role,
  command: command,
);

class _Descriptors extends MachineAgentDescriptorsController {
  _Descriptors(this.capable, {this.handsOver = true});
  final bool capable;

  /// False for a bridge that has an orchestrator but no hand over.
  final bool handsOver;

  @override
  Map<String, List<AgentDescriptor>> build() => {
    'local': [
      AgentDescriptor(
        tool: 'claude-code',
        label: 'Claude',
        chatCapable: true,
        leadCapable: capable,
        leadHandOver: capable && handsOver,
      ),
      const AgentDescriptor(
        tool: 'other',
        label: 'Other',
        chatCapable: true,
        leadCapable: false,
      ),
    ],
  };
}

LeadStateModel _waitingState([String title = 'Finish login']) =>
    leadStateFixture(
  tasks: [
    {
      ...leadTaskJson('t1', title: title),
      'handOver': leadHandOverJson('waiting'),
    },
  ],
);

LeadStateModel _workerState({bool finished = false, bool inControl = false}) =>
    leadStateFixture(
      tasks: [
        finished
            ? leadTaskJson('t1', state: 'done', finishedAt: leadAt(10, 0))
            : leadTaskJson('t1'),
      ],
      workers: [leadWorkerJson(sessionId: 's1', inControl: inControl)],
    );

typedef _Rig = ({ProviderContainer container, List<Map<String, Object?>> sent});

Future<_Rig> _pump(
  WidgetTester tester, {
  required SessionEntry session,
  bool capable = true,
  bool handsOver = true,
  LeadStateModel? state,
  AgentWorkStatus work = AgentWorkStatus.done,
  bool header = false,
}) async {
  final transport = FakeAgentTransport();
  final cache = await CachedSessionsStore.open();
  final project = ProjectSession(
    projectId: _projectId,
    transport: transport,
    mode: ProjectSessionMode.local,
    cachedSessionsStore: cache,
    onClose: () async => await transport.dispose(),
  );
  final stores = await buildTestStoreOverrides();
  addTearDown(stores.close);
  final sent = <Map<String, Object?>>[];
  final container = ProviderContainer(
    overrides: [
      ...stores.overrides,
      selectedRegistrationIdProvider.overrideWithValue(_projectId),
      projectSessionProvider.overrideWith((ref, id) async => project),
      machineAgentDescriptorsProvider.overrideWith(
        () => _Descriptors(capable, handsOver: handsOver),
      ),
      projectGroupsProvider.overrideWithValue(const [
        ProjectGroup(
          key: 'name:p',
          name: 'p',
          members: [
            ProjectMember(
              machineId: 'local',
              entryId: _projectId,
              projectId: _projectId,
              name: 'p',
            ),
          ],
        ),
      ]),
      leadStateProvider.overrideWith((ref, id) => Stream.value(state)),
      sessionWorkStatusProvider.overrideWith((ref, args) => work),
      activeSessionProvider.overrideWithValue(session),
      leadRequestFnProvider.overrideWithValue((action) async {
        sent.add(action);
        return const LeadOk({});
      }),
    ],
  );
  addTearDown(container.dispose);
  await container.read(projectSessionProvider(_projectId).future);
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        builder: appToastHostBuilder,
        home: AbCarbonScope(
          child: Scaffold(
            body: header
                ? const SessionOverflowButton(compact: false)
                : SessionRow(entryId: _projectId, session: session),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return (container: container, sent: sent);
}

Future<void> _openMenu(WidgetTester tester) async {
  await tester.tap(find.byType(CarbonOverflowMenu));
  await tester.runAsync(
    () => Future<void>.delayed(const Duration(milliseconds: 50)),
  );
  await tester.pumpAndSettle();
}

Future<void> _pickTakeBack(WidgetTester tester) async {
  await _openMenu(tester);
  await tester.tap(find.text(kLeadTakeBackMenu));
  await tester.pumpAndSettle();
}

Finder _inDialog(String text) => find.descendant(
  of: find.byType(CarbonModal),
  matching: find.textContaining(text),
);

Future<void> _unmount(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox());
  await tester.pump(const Duration(seconds: 40));
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(useInMemoryPrefs);

  for (final header in [false, true]) {
    final where = header ? 'header' : 'row';

    testWidgets('$where menu offers the hand over', (tester) async {
      await _pump(tester, session: _entry(), header: header);
      await _openMenu(tester);
      expect(find.text(kLeadHandOverMenu), findsOneWidget);
      expect(find.text(kLeadTakeBackMenu), findsNothing);
      await _unmount(tester);
    });

    testWidgets('$where menu offers only take back once handed over', (
      tester,
    ) async {
      await _pump(
        tester,
        session: _entry(leadTaskId: 't1', handedOver: true, running: false),
        header: header,
      );
      await _openMenu(tester);
      expect(find.text(kLeadTakeBackMenu), findsOneWidget);
      expect(find.text(kLeadHandOverMenu), findsNothing);
      for (final refused in [
        'Start',
        'Fork session',
        'Archive',
        'Delete',
        'Switch to terminal',
        'Switch to chat',
      ]) {
        expect(find.text(refused), findsNothing, reason: refused);
      }
      await _unmount(tester);
    });
  }

  testWidgets('with no conversation the hand over says why and does nothing', (
    tester,
  ) async {
    final rig = await _pump(tester, session: _entry(conversation: null));
    await _openMenu(tester);
    await tester.tap(find.text(kLeadHandOverMenu));
    await tester.pumpAndSettle();
    expect(find.text(kLeadHandOverNoConversation), findsOneWidget);
    expect(rig.container.read(leadAttachedSessionProvider(_projectId)), isNull);
    await _unmount(tester);
  });

  testWidgets('a session a task already holds names that task', (tester) async {
    final rig = await _pump(
      tester,
      session: _entry(),
      state: _waitingState('Finish login'),
    );
    await _openMenu(tester);
    await tester.tap(find.text(kLeadHandOverMenu));
    await tester.pumpAndSettle();
    expect(find.text(leadHandOverAlreadyOn('Finish login')), findsOneWidget);
    expect(rig.container.read(leadAttachedSessionProvider(_projectId)), isNull);
    await _unmount(tester);
  });

  final hidden = <String, (SessionEntry, bool, LeadStateModel?)>{
    'a tool that cannot be an agent': (_entry(agentKey: 'other'), true, null),
    'a custom command': (_entry(command: 'my-agent --go'), true, null),
    'no orchestrator on the machine': (_entry(), false, null),
    "an orchestrator's agent": (_entry(leadTaskId: 't9'), true, null),
    "the orchestrator's own session": (_entry(role: 'lead'), true, null),
  };
  for (final MapEntry(key: name, value: (session, capable, state))
      in hidden.entries) {
    testWidgets('no hand over for $name', (tester) async {
      await _pump(tester, session: session, capable: capable, state: state);
      await _openMenu(tester);
      expect(find.text(kLeadHandOverMenu), findsNothing);
      expect(find.text('Rename'), findsOneWidget);
      await _unmount(tester);
    });
  }

  testWidgets('no hand over on a bridge that would drop the session', (
    tester,
  ) async {
    await _pump(tester, session: _entry(), handsOver: false);
    await _openMenu(tester);
    expect(find.text(kLeadHandOverMenu), findsNothing);
    expect(find.text('Rename'), findsOneWidget);
    await _unmount(tester);
  });

  testWidgets('picking hand over attaches the session and sends nothing', (
    tester,
  ) async {
    final rig = await _pump(tester, session: _entry(), header: true);
    await _openMenu(tester);
    await tester.tap(find.text(kLeadHandOverMenu));
    await tester.pumpAndSettle();
    expect(rig.container.read(leadAttachedSessionProvider(_projectId)), (
      sessionId: 's1',
      name: 'Login fix',
    ));
    expect(rig.sent, isEmpty);
    await _unmount(tester);
  });

  testWidgets('take back asks first while the task is unfinished', (
    tester,
  ) async {
    final rig = await _pump(
      tester,
      session: _entry(leadTaskId: 't1', handedOver: true),
      state: _workerState(),
    );
    await _pickTakeBack(tester);
    expect(_inDialog(kLeadTakeBackCancelsTask), findsOneWidget);
    expect(_inDialog(kLeadHandOverTakeNowReplyBody), findsNothing);
    await tester.tap(find.text(kLeadCancel));
    await tester.pumpAndSettle();
    expect(rig.sent, isEmpty);

    await _pickTakeBack(tester);
    await tester.tap(
      find.descendant(
        of: find.byType(CarbonModal),
        matching: find.text(kLeadTakeBackMenu),
      ),
    );
    await tester.pumpAndSettle();
    expect(rig.sent.single, {
      'kind': LeadActionKind.takeBack,
      'sessionId': 's1',
    });
    await _unmount(tester);
  });

  testWidgets('take back during a reply says the reply is lost too', (
    tester,
  ) async {
    await _pump(
      tester,
      session: _entry(leadTaskId: 't1', handedOver: true),
      work: AgentWorkStatus.working,
      state: _workerState(),
    );
    await _pickTakeBack(tester);
    expect(_inDialog(kLeadHandOverTakeNowReplyBody), findsOneWidget);
    expect(_inDialog(kLeadTakeBackCancelsTask), findsOneWidget);
    await _unmount(tester);
  });

  for (final inControl in [false, true]) {
    testWidgets(
      'take back ${inControl ? 'leaves out' : 'offers'} stepping in when the '
      '${inControl ? 'user' : 'orchestrator'} has the agent',
      (tester) async {
        await _pump(
          tester,
          session: _entry(leadTaskId: 't1', handedOver: true),
          state: _workerState(inControl: inControl),
        );
        await _pickTakeBack(tester);
        expect(_inDialog(kLeadTakeBackCancelsTask), findsOneWidget);
        expect(
          _inDialog(kLeadTakeBackStepInInstead),
          inControl ? findsNothing : findsOneWidget,
        );
        await _unmount(tester);
      },
    );
  }

  testWidgets('take back from a finished task does not ask', (tester) async {
    final rig = await _pump(
      tester,
      session: _entry(leadTaskId: 't1', handedOver: true),
      state: _workerState(finished: true),
    );
    await _pickTakeBack(tester);
    expect(find.byType(CarbonModal), findsNothing);
    expect(rig.sent.single['kind'], LeadActionKind.takeBack);
    await _unmount(tester);
  });

  testWidgets('take back from a finished task cancels nothing', (tester) async {
    await _pump(
      tester,
      session: _entry(leadTaskId: 't1', handedOver: true),
      work: AgentWorkStatus.working,
      state: _workerState(finished: true),
    );
    await _pickTakeBack(tester);
    expect(_inDialog(kLeadHandOverTakeNowReplyBody), findsOneWidget);
    expect(_inDialog(kLeadTakeBackCancelsTask), findsNothing);
    expect(_inDialog(kLeadTakeBackStepInInstead), findsNothing);
    await _unmount(tester);
  });
}
