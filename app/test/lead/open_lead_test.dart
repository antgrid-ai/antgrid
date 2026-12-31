import 'package:antgrid/design/ab_theme.dart';
import 'package:antgrid/lead/lead_strings.dart';
import 'package:antgrid/lead/open_lead.dart';
import 'package:antgrid/navigation/nav_controller.dart';
import 'package:antgrid/providers/open_target_session.dart';
import 'package:antgrid/models/lead_state.dart';
import 'package:antgrid/models/project_catalog.dart';
import 'package:antgrid/project/project_session.dart';
import 'package:antgrid/project/project_session_registry.dart';
import 'package:antgrid/providers/account_machines.dart' show machinePickProvider;
import 'package:antgrid/providers/machine_directory.dart';
import 'package:antgrid/providers/new_session_picker.dart';
import 'package:antgrid/providers/pending_lead_task.dart';
import 'package:antgrid/providers/project_index.dart';
import 'package:antgrid/providers/recent_sessions.dart';
import 'package:antgrid/providers/ui_attention_providers.dart';
import 'package:antgrid/services/lead_service.dart';
import 'package:antgrid/widgets/new_session/picker_sources.dart';
import 'package:antgrid/providers/visible_surface.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';

import '../helpers/prefs_test_mock.dart';
import '../helpers/test_store_overrides.dart';
import '../helpers/toast_host.dart';
import 'lead_fixtures.dart';

class _FakeLead implements LeadService {
  _FakeLead(this.currentState, [this.stateStream = const Stream.empty()]);

  @override
  final LeadStateModel? currentState;

  @override
  final Stream<LeadStateModel> stateStream;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeSession implements ProjectSession {
  _FakeSession(this.leadService);

  @override
  final LeadService leadService;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Future<({BuildContext context, ProviderContainer container})> _pump(
  WidgetTester tester,
  List<Override> overrides,
) async {
  late BuildContext ctx;
  await tester.pumpWidget(
    ProviderScope(
      overrides: overrides,
      child: MaterialApp(
        theme: ThemeData.dark().copyWith(
          extensions: <ThemeExtension<dynamic>>[kDefaultPalette],
        ),
        builder: appToastHostBuilder,
        home: Builder(
          builder: (context) {
            ctx = context;
            return const SizedBox.shrink();
          },
        ),
      ),
    ),
  );
  return (context: ctx, container: ProviderScope.containerOf(ctx));
}

List<Override> _overrides(
  LeadStateModel? state, [
  Stream<LeadStateModel> later = const Stream.empty(),
]) => [
  projectSessionProvider('p').overrideWith(
    (ref) async => _FakeSession(_FakeLead(state, later)),
  ),
  // The old failure: no sidebar row for the Lead exists.
  recentSessionsProvider.overrideWithValue(const []),
];

OpenLeadSession _opens(
  List<String> into, [
  OpenSessionOutcome outcome = OpenSessionOutcome.opened,
]) => (container, {required registrationId, required sessionId}) async {
  into.add('$registrationId/$sessionId');
  return outcome;
};

void main() {
  testWidgets('openLeadChat opens the orchestrator row and leaves the task pending',
      (tester) async {
    final opened = <String>[];
    final h = await _pump(tester, _overrides(leadStateFixture()));
    final ok = await openLeadChat(
      h.context,
      h.container,
      entryId: 'p',
      taskId: 't1',
      openSession: _opens(opened),
    );
    expect(ok, isTrue);
    expect(opened, ['p/s-lead']);
    expect(
      h.container.read(workbenchSurfaceProvider),
      WorkbenchSurface.workspace,
    );
    expect(h.container.read(navControllerProvider).current?.sessionId, 's-lead');
    expect(
      h.container.read(pendingLeadTaskProvider),
      const PendingLeadTask(entryId: 'p', sessionId: 's-lead', taskId: 't1'),
    );
    expect(h.container.read(pendingAgentPageProvider)?.value, isTrue);
  });

  testWidgets('openLeadChat returns false without an orchestrator', (tester) async {
    final opened = <String>[];
    final h = await _pump(
      tester,
      _overrides(leadStateFixture(hasLead: false)),
    );
    final ok = await openLeadChat(
      h.context,
      h.container,
      entryId: 'p',
      openSession: _opens(opened),
    );
    expect(ok, isFalse);
    expect(opened, isEmpty);
    expect(h.container.read(pendingLeadTaskProvider), isNull);
  });

  testWidgets('openLeadChat opens the row of a closed orchestrator', (tester) async {
    final opened = <String>[];
    final h = await _pump(
      tester,
      _overrides(
        leadStateFixture(
          lead: {
            'sessionId': 's-lead',
            'tool': 'claude',
            'status': 'closed',
            'concurrency': 3,
          },
        ),
      ),
    );
    final ok = await openLeadChat(
      h.context,
      h.container,
      entryId: 'p',
      openSession: _opens(opened),
    );
    expect(ok, isTrue);
    expect(opened, ['p/s-lead']);
  });

  testWidgets('a second Open orchestrator still navigates', (tester) async {
    var opens = 0;
    final h = await _pump(tester, _overrides(leadStateFixture()));
    for (var i = 0; i < 2; i++) {
      expect(
        await openLeadChat(
          h.context,
          h.container,
          entryId: 'p',
          openSession: (_, {required registrationId, required sessionId}) async {
            opens++;
            return OpenSessionOutcome.opened;
          },
        ),
        isTrue,
      );
    }
    expect(opens, 2);
  });

  testWidgets('unreachable toasts and still shows the surface', (tester) async {
    final h = await _pump(tester, _overrides(leadStateFixture()));
    final ok = await openLeadChat(
      h.context,
      h.container,
      entryId: 'p',
      openSession: _opens([], OpenSessionOutcome.unreachable),
    );
    await tester.pump();
    expect(ok, isFalse);
    expect(find.text(kLeadCouldNotReach), findsOneWidget);
    expect(
      h.container.read(workbenchSurfaceProvider),
      WorkbenchSurface.workspace,
    );
  });

  testWidgets('a chat being removed toasts and does not navigate', (
    tester,
  ) async {
    final h = await _pump(tester, _overrides(leadStateFixture()));
    final ok = await openLeadChat(
      h.context,
      h.container,
      entryId: 'p',
      openSession: _opens([], OpenSessionOutcome.refused),
    );
    await tester.pump();
    expect(ok, isFalse);
    expect(find.text(kLeadChatBeingRemoved), findsOneWidget);
    expect(h.container.read(navControllerProvider).current?.sessionId, isNull);
  });

  testWidgets('a throwing open toasts and returns false', (tester) async {
    final h = await _pump(tester, _overrides(leadStateFixture()));
    final ok = await openLeadChat(
      h.context,
      h.container,
      entryId: 'p',
      openSession: (_, {required registrationId, required sessionId}) =>
          throw StateError('boom'),
    );
    await tester.pump();
    expect(ok, isFalse);
    expect(find.text(kLeadCouldNotReach), findsOneWidget);
  });

  group('openLeadOrLeadsScreen', () {
    const member = ProjectMember(
      machineId: kLocalMachineKey,
      entryId: 'p',
      projectId: 'p',
      name: 'antgrid',
    );
    final view = ProjectView(
      group: const ProjectGroup(
        key: 'name:antgrid',
        name: 'antgrid',
        members: [member],
      ),
      members: const [member],
      machines: const [
        MachineInfo(
          id: kLocalMachineKey,
          name: 'here',
          isLocal: true,
          online: true,
        ),
      ],
      hasSessionsAnywhere: false,
      sessions: const [],
      liveCount: 0,
      needsYouCount: 0,
    );

    Future<({BuildContext context, ProviderContainer container})> pumpWith(
      WidgetTester tester,
      LeadStateModel? state, [
      Stream<LeadStateModel> later = const Stream.empty(),
    ]) async {
      useInMemoryPrefs();
      final stores = (await tester.runAsync(buildTestStoreOverrides))!;
      addTearDown(() => tester.runAsync(stores.close));
      return _pump(tester, [
        ..._overrides(state, later),
        ...stores.overrides,
        pickerSourcesProvider.overrideWithValue(const [
          PickerSource(
            id: 'local',
            label: 'This device',
            isLocal: true,
            projects: [],
          ),
        ]),
      ]);
    }

    for (final (name, state) in [
      ('no orchestrator answers', null),
      ('there is no orchestrator', leadStateFixture(hasLead: false)),
      (
        'the orchestrator is closed',
        leadStateFixture(lead: {...leadRunJson(), 'status': 'closed'}),
      ),
    ]) {
      testWidgets('shows the Orchestrators screen when $name', (tester) async {
        final h = await pumpWith(tester, state);
        final opened = <String>[];
        final chat = await openLeadOrLeadsScreen(
          h.context,
          h.container,
          view,
          entryId: 'p',
          openSession: _opens(opened),
        );
        expect(chat, isFalse);
        expect(opened, isEmpty);
        expect(h.container.read(machinePickProvider), kLocalMachineKey);
        expect(
          h.container.read(workbenchSurfaceProvider),
          WorkbenchSurface.leads,
        );
      });
    }

    testWidgets('opens the chat of a project no machine has advertised', (
      tester,
    ) async {
      // A project just warmed has no state yet.
      final h = await pumpWith(tester, null, Stream.value(leadStateFixture()));
      final opened = <String>[];
      final chat = await openLeadOrLeadsScreen(
        h.context,
        h.container,
        view,
        entryId: 'p',
        openSession: _opens(opened),
      );
      expect(chat, isTrue);
      expect(opened, ['p/s-lead']);
      expect(
        h.container.read(workbenchSurfaceProvider),
        WorkbenchSurface.workspace,
      );
    });
  });
}
