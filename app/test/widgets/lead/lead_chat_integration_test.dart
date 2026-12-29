import 'package:antgrid/design/ab_carbon.dart';
import 'package:antgrid/design/ab_theme.dart';
import 'package:antgrid/lead/lead_stepper_strings.dart';
import 'package:antgrid/lead/lead_strings.dart';
import 'package:antgrid/lead/lead_tasks_tab.dart';
import 'package:antgrid/models/workspace_view.dart';
import 'package:antgrid/providers/visible_surface.dart';
import 'package:antgrid/lead/lead_transcript_overlay.dart' show kLeadTakeoverPrefix;
import 'package:antgrid/lead/lead_ui_api.dart';
import 'package:antgrid/services/lead_service.dart' show LeadActionKind;
import 'package:antgrid/services/agent_session_service.dart' show AgentSessionState, AgentSessionService, AgentTurn;
import 'package:antgrid/project/project_session.dart';
import 'package:antgrid/project/project_session_registry.dart';
import 'package:antgrid/providers/agent_transport.dart';
import 'package:antgrid/providers/providers.dart';
import 'package:antgrid/providers/sessions.dart';
import 'package:antgrid/providers/value_controller.dart';
import 'package:antgrid/services/app_settings_service.dart';
import 'package:antgrid/services/sessions_service.dart';
import 'package:antgrid/storage/cached_sessions_store.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:antgrid/models/agent_descriptor.dart';
import 'package:antgrid/models/lead_state.dart';
import 'package:antgrid/providers/pending_lead_task.dart';
import 'package:antgrid/widgets/agent_transcript_view.dart';
import 'package:antgrid/widgets/lead/lead_needs_you_card.dart';
import 'package:antgrid/widgets/transcript/rows/message_row.dart' show MessageRow, kCopyReplyLabel;
import 'package:antgrid/widgets/lead/lead_start_button.dart';
import 'package:antgrid/widgets/lead/lead_status_bar.dart';
import 'package:antgrid/widgets/lead/lead_task_card_row.dart';
import 'package:antgrid/widgets/lead/lead_transcript_rows.dart';
import 'package:antgrid/widgets/transcript/composer/rich_composer.dart';
import 'package:antgrid/widgets/transcript/composer_override.dart';
import 'package:antgrid/widgets/transcript/transcript_composer.dart';
import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/material.dart' show MaterialApp, Scaffold;
import 'package:flutter/foundation.dart' show TargetPlatform;
import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/widgets.dart'
    show Widget, Size, SizedBox, Text, TextSelection, Visibility;
import 'package:flutter_test/flutter_test.dart';

import '../../helpers/prefs_test_mock.dart';
import '../../lead/lead_fixtures.dart';
import '../../helpers/fake_agent_transport.dart';
import '../../helpers/hover.dart';
import '../../helpers/toast_host.dart';
import 'button_looks.dart';
import 'lead_chat_harness.dart';

final _revert = find.byWidgetPredicate(
  (w) => w is CarbonButton && w.semanticLabel == 'Revert conversation',
);

const _closedLead = <String, Object?>{
  'sessionId': kHarnessLeadSession,
  'tool': 'claude',
  'status': 'closed',
  'concurrency': 3,
};

/// Tasks whose cards hang from turns 1 and 2.
List<Map<String, Object?>> _tasks() => [
  leadTaskJson(
    't1',
    title: 'Rate limit on relay hello',
    firstMessageId: harnessMessageId(1),
    needsYouIds: const ['ny1'],
    state: 'needs_you',
  ),
  leadTaskJson(
    't2',
    title: 'Dark mode tokens',
    order: 2,
    firstMessageId: harnessMessageId(2),
  ),
];

/// Two tasks and one open approval, with the cards hung from the transcript.
LeadStateModel _story() => leadStateFixture(
  tasks: _tasks(),
  approvals: [leadApprovalJson(goalId: null)],
  needsYou: [leadNeedsYouJson(approvalId: 'a1')],
);

final _liveLeadState =
    NotifierProvider<ValueController<LeadStateModel>, LeadStateModel>(
      () => ValueController(leadStateFixture()),
    );

/// The chat with a Lead state the test can replace after mount, which
/// [pumpLeadChat]'s fixed one cannot.
Future<ProviderContainer> _pumpLiveChat(
  WidgetTester tester, {
  bool phone = true,
  required AgentSessionState transcript,
  required LeadStateModel state,
}) async {
  final prefs = await openAppSettingsPrefs();
  tester.view.physicalSize = phone
      ? const Size(390, 1000)
      : const Size(1280, 1000);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final transport = FakeAgentTransport();
  final cache = await CachedSessionsStore.open();
  final session = ProjectSession(
    projectId: 'p',
    transport: transport,
    mode: ProjectSessionMode.local,
    cachedSessionsStore: cache,
    onClose: () async => await transport.dispose(),
  );
  final container = ProviderContainer(
    overrides: [
      appSettingsServiceProvider.overrideWith(
        () => AppSettingsService(prefs, AppSettings.fromPrefs(prefs)),
      ),
      _liveLeadState.overrideWith(() => ValueController(state)),
      focusedLeadSupportedProvider.overrideWithValue(true),
      focusedLeadStateProvider.overrideWith(
        (ref) => ref.watch(_liveLeadState),
      ),
      focusedLeadTaskDetailProvider.overrideWith(
        (ref, taskId) => const AsyncData(null),
      ),
      leadRequestFnProvider.overrideWithValue(
        (action) async => const LeadOk({}),
      ),
      freshSessionsStateProvider.overrideWithValue(
        SessionsState(
          projectId: 'p',
          sessions: [harnessEntry(kHarnessLeadSession, role: 'lead')],
        ),
      ),
      agentSessionStateProvider.overrideWith(
        (ref, id) => Stream.value(transcript),
      ),
      selectedRegistrationIdProvider.overrideWithValue('p'),
      projectSessionProvider.overrideWith((ref, id) async => session),
      agentSessionServiceProvider.overrideWithValue(
        AgentSessionService.fromSession(session),
      ),
    ],
  );
  addTearDown(container.dispose);
  await container.read(projectSessionProvider('p').future);
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        theme: buildAbTheme(),
        builder: appToastHostBuilder,
        home: const Scaffold(
          body: AbCarbonScope(
            child: AgentTranscriptView(sessionId: kHarnessLeadSession),
          ),
        ),
      ),
    ),
  );
  await tester.pump();
  await tester.pump();
  return container;
}

void main() {
  setUp(() {
    useInMemoryPrefs();
    debugResetTranscriptExtensions();
    debugResetComposerOverride();
    debugResetLeadTranscript();
    registerLeadTranscript();
  });
  tearDown(() {
    debugResetTranscriptExtensions();
    debugResetComposerOverride();
    debugResetLeadTranscript();
  });

  testWidgets('a started task is a Tasks tab row, not a card in the chat', (
    tester,
  ) async {
    await pumpLeadChat(
      tester,
      transcript: harnessTranscript(2),
      state: leadStateFixture(
        tasks: _tasks(),
        approvals: const [],
        needsYou: const [],
      ),
    );
    final user1 = tester.getTopLeft(find.text('ask 1')).dy;
    final reply1 = tester.getTopLeft(find.text('reply 1')).dy;
    final user2 = tester.getTopLeft(find.text('ask 2')).dy;
    expect(user1, lessThan(reply1));
    expect(reply1, lessThan(user2));
    expect(find.byType(LeadTaskCardRow), findsNothing);
    expect(find.text('Rate limit on relay hello'), findsNothing);
    expect(find.textContaining('[Antgrid'), findsNothing);
    await unmountLeadChat(tester);
  });

  group('a new orchestrator', () {
    LeadStateModel fresh() => leadStateFixture(tasks: const [], approvals: const [], needsYou: const [], userMessages: const []);

    testWidgets('opens on the ready card, and a suggestion says it', (
      tester,
    ) async {
      final rig = await pumpLeadChat(
        tester,
        transcript: const AgentSessionState(),
        state: fresh(),
      );
      expect(find.text(kLeadReadyHeading), findsOneWidget);
      expect(find.text(kLeadReadyBody), findsOneWidget);
      await tester.tap(find.text(kLeadSuggestionLeft));
      await tester.pumpAndSettle();
      expect(
        rig.sent.where((a) => a['kind'] == 'say').map((a) => a['text']),
        [kLeadSuggestionLeft],
      );
      await unmountLeadChat(tester);
    });

    testWidgets('the ready card goes once the chat has a message', (
      tester,
    ) async {
      await pumpLeadChat(
        tester,
        transcript: harnessTranscript(1),
        state: fresh(),
      );
      expect(find.text(kLeadReadyHeading), findsNothing);
      await unmountLeadChat(tester);
    });

    testWidgets('the ready card goes once there is a task', (tester) async {
      await pumpLeadChat(
        tester,
        transcript: const AgentSessionState(),
        state: leadStateFixture(userMessages: const []),
      );
      expect(find.text(kLeadReadyHeading), findsNothing);
      await unmountLeadChat(tester);
    });
  });

  testWidgets('the pinned card sits between list and composer with the status '
      'bar under it', (tester) async {
    await pumpLeadChat(tester, transcript: harnessTranscript(2), state: _story());
    final list = tester.getTopLeft(find.text('reply 2')).dy;
    final stack = tester.getTopLeft(find.byType(LeadPinnedStack)).dy;
    final bar = tester.getTopLeft(find.byType(LeadStatusBar)).dy;
    final composer = tester.getTopLeft(find.byType(TranscriptComposer)).dy;
    expect(list, lessThan(stack));
    expect(stack, lessThan(bar));
    expect(bar, lessThan(composer));
    await unmountLeadChat(tester);
  });

  testWidgets('the task strip is gone on the phone and the composer stays', (
    tester,
  ) async {
    await pumpLeadChat(
      tester,
      transcript: harnessTranscript(1),
      state: _story(),
      phone: true,
    );
    expect(find.byType(LeadStatusBar), findsOneWidget);
    expect(find.byType(TranscriptComposer), findsOneWidget);
    final bar = tester.getTopLeft(find.byType(LeadStatusBar)).dy;
    final composer = tester.getTopLeft(find.byType(TranscriptComposer)).dy;
    expect(bar, lessThan(composer));
    await unmountLeadChat(tester);
  });

  final needYouLink = find.descendant(
    of: find.byType(LeadStatusBar),
    matching: find.byWidgetPredicate(
      (w) => w is Text && RegExp(r'^\d+ needs? you$').hasMatch(w.data ?? ''),
    ),
  );

  testWidgets('on the phone the cards are not pinned and the bar link opens '
      'them in a sheet', (tester) async {
    await pumpLeadChat(
      tester,
      transcript: harnessTranscript(1),
      state: _story(),
      phone: true,
    );
    expect(find.byType(LeadPinnedStack), findsNothing);
    expect(needYouLink, findsOneWidget);

    await tester.tap(needYouLink);
    await tester.pumpAndSettle();
    expect(find.byType(LeadPinnedStack), findsOneWidget);
    await unmountLeadChat(tester);
  });

  testWidgets('on the phone a new card never opens the sheet on its own', (
    tester,
  ) async {
    final container = await _pumpLiveChat(
      tester,
      transcript: harnessTranscript(1),
      state: leadStateFixture(approvals: const [], needsYou: const []),
    );
    await tester.pumpAndSettle();
    expect(find.byType(LeadPinnedStack), findsNothing);

    container
        .read(_liveLeadState.notifier)
        .set(
          leadStateFixture(
            approvals: [leadApprovalJson(goalId: null)],
            needsYou: [leadNeedsYouJson(approvalId: 'a1')],
          ),
        );
    await tester.pumpAndSettle();
    expect(needYouLink, findsOneWidget);
    expect(find.byType(LeadPinnedStack), findsNothing);
    expect(find.byType(CarbonModalFrame), findsNothing);
    await unmountLeadChat(tester);
  });

  testWidgets('on the phone a failing store write still warns above the bar', (
    tester,
  ) async {
    await pumpLeadChat(
      tester,
      transcript: harnessTranscript(1),
      state: leadStateFixture(
        tasks: _tasks(),
        approvals: [leadApprovalJson(goalId: null)],
        needsYou: [leadNeedsYouJson(approvalId: 'a1')],
        storeWriteFailing: true,
      ),
      phone: true,
    );
    expect(find.text(kLeadStoreWriteFailing), findsOneWidget);
    expect(
      tester.getTopLeft(find.text(kLeadStoreWriteFailing)).dy,
      lessThan(tester.getTopLeft(find.byType(LeadStatusBar)).dy),
    );
    await unmountLeadChat(tester);
  });

  testWidgets('on desktop a failing store write warns above the pinned card', (
    tester,
  ) async {
    await pumpLeadChat(
      tester,
      transcript: harnessTranscript(1),
      state: leadStateFixture(
        tasks: _tasks(),
        approvals: [leadApprovalJson(goalId: null)],
        needsYou: [leadNeedsYouJson(approvalId: 'a1')],
        storeWriteFailing: true,
      ),
    );
    expect(find.text(kLeadStoreWriteFailing), findsOneWidget);
    expect(
      tester.getTopLeft(find.text(kLeadStoreWriteFailing)).dy,
      lessThan(tester.getTopLeft(find.byType(LeadPinnedStack)).dy),
    );
    await unmountLeadChat(tester);
  });

  testWidgets('on desktop Collapse folds the stack into the bar and the bar '
      'link unfolds it', (tester) async {
    final rig = await pumpLeadChat(
      tester,
      transcript: harnessTranscript(2),
      state: _story(),
    );
    expect(needYouLink, findsNothing);
    expect(rig.container.read(leadNeedsYouFoldedProvider), isEmpty);

    await tester.tap(
      find.byWidgetPredicate(
        (w) => w is CarbonButton && w.label == kLeadStepperCollapse,
      ),
    );
    await tester.pump();
    await tester.pump();
    expect(rig.container.read(leadNeedsYouFoldedProvider), isNotEmpty);
    expect(needYouLink, findsOneWidget);

    await tester.tap(needYouLink);
    await tester.pump();
    await tester.pump();
    expect(rig.container.read(leadNeedsYouFoldedProvider), isEmpty);
    expect(needYouLink, findsNothing);
    await unmountLeadChat(tester);
  });

  testWidgets('revert is not offered on Orchestrator user rows', (tester) async {
    await pumpLeadChat(tester, transcript: harnessTranscript(1), state: _story());
    expect(find.text('ask 1'), findsOneWidget);
    expect(_revert, findsNothing);
    await unmountLeadChat(tester);
  });

  testWidgets('closed orchestrator shows the readable line instead of the composer', (
    tester,
  ) async {
    await pumpLeadChat(
      tester,
      transcript: harnessTranscript(1),
      state: leadStateFixture(lead: _closedLead),
    );
    expect(find.text(kLeadClosedChat), findsOneWidget);
    expect(find.byType(TranscriptComposer), findsNothing);
    expect(find.text('ask 1'), findsOneWidget);
    // The sidebar row of a closed orchestrator lands here, so this chat has to
    // offer a way to start the next one.
    expect(find.byType(LeadStartButton), findsOneWidget);
    expect(find.text(kLeadOpenCurrent), findsNothing);
    await unmountLeadChat(tester);
  });

  testWidgets('starting from a closed chat asks the bridge to open', (
    tester,
  ) async {
    final rig = await pumpLeadChat(
      tester,
      transcript: harnessTranscript(1),
      state: leadStateFixture(lead: _closedLead),
      agents: const [
        AgentDescriptor(
          tool: 'claude',
          label: 'Claude',
          chatCapable: true,
          leadCapable: true,
        ),
      ],
    );
    rig.transport.emit('lead:state', {
      ...leadStateFrame(const []),
      'lead': _closedLead,
    });
    await tester.pump();

    await tester.tap(find.text(leadsStartWith('Claude')));
    await tester.pump();
    await tester.pump();
    final opens = [
      for (final m in rig.transport.sent)
        if (m['type'] == 'lead:request')
          if (m['action'] case final Map<Object?, Object?> a
              when a['kind'] == 'open')
            a['tool'],
    ];
    expect(opens, ['claude']);
    await unmountLeadChat(tester);
  });

  testWidgets('the closed chat fits a phone with a tool menu', (tester) async {
    await pumpLeadChat(
      tester,
      transcript: harnessTranscript(1),
      state: leadStateFixture(lead: _closedLead),
      phone: true,
      agents: const [
        AgentDescriptor(
          tool: 'claude',
          label: 'Claude',
          chatCapable: true,
          leadCapable: true,
        ),
        AgentDescriptor(
          tool: 'codex',
          label: 'Codex',
          chatCapable: true,
          leadCapable: true,
        ),
      ],
    );
    expect(tester.takeException(), isNull);
    expect(find.text(leadsStartWith('Claude')).hitTestable(), findsOneWidget);
    expect(tester.getSize(find.text(kLeadClosedChat)).width, greaterThan(60));
    await unmountLeadChat(tester);
  });

  testWidgets('a past chat links to the orchestrator that is open now', (
    tester,
  ) async {
    await pumpLeadChat(
      tester,
      transcript: harnessTranscript(1),
      state: leadStateFixture(),
      sessionId: 's-old',
    );
    expect(find.text(kLeadClosedChat), findsOneWidget);
    expect(find.text(kLeadOpenCurrent), findsOneWidget);
    expect(find.byType(LeadStartButton), findsNothing);
    await unmountLeadChat(tester);
  });

  testWidgets('unreadable store replaces the chat with the reset card', (
    tester,
  ) async {
    await pumpLeadChat(
      tester,
      transcript: harnessTranscript(1),
      state: leadStateFixture(tasks: const [], storeUnreadable: true),
    );
    expect(find.byType(LeadStoreUnreadableCard), findsOneWidget);
    expect(find.text('reply 1'), findsNothing);
    expect(find.byType(TranscriptComposer), findsNothing);
    await unmountLeadChat(tester);
  });

  testWidgets('resetting an unreadable store is confirmed first', (
    tester,
  ) async {
    final rig = await pumpLeadChat(
      tester,
      transcript: harnessTranscript(1),
      state: leadStateFixture(tasks: const [], storeUnreadable: true),
    );
    Iterable<Object?> resets() => rig.sent.where(
      (a) => a['kind'] == LeadActionKind.resetStore,
    );

    await tester.tap(find.text(kLeadReset));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(resets(), isEmpty);

    await tester.tap(find.text(kLeadResetConfirm));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(resets(), hasLength(1));
    await unmountLeadChat(tester);
  });

  group('one primary button', () {
    const send = 'Send message';
    final approval = [leadApprovalJson(goalId: null)];
    final task = leadTaskJson('t1');

    // Each waiting chat card: its state (with or without a pinned approval)
    // and its buttons while it holds the primary and while it does not.
    final cards = <String, (LeadStateModel Function(bool), List<String>, List<String>)>{
      'draft': (
        (pinned) => leadStateFixture(
          tasks: [task, leadDraftJson()],
          approvals: pinned ? approval : const [],
        ),
        ['$kLeadStart: primary', '$kLeadEdit: ghost'],
        ['$kLeadStart: tertiary', '$kLeadEdit: ghost'],
      ),
      'full draft': (
        (pinned) => leadStateFixture(
          tasks: [leadDraftJson()],
          approvals: pinned
              ? [leadApprovalJson(taskId: null, goalId: null, kind: 'lead_prompt')]
              : const [],
        ),
        ['$kLeadStart: primary', '$kLeadCancel: secondary'],
        ['$kLeadStart: tertiary', '$kLeadCancel: ghost'],
      ),
      'plan': (
        (pinned) => leadStateFixture(
          tasks: [task],
          approvals: pinned ? approval : const [],
          todos: leadTodosJson(plans: [leadPlanHeaderJson('p1')]),
        ),
        ['$kLeadStartTask: primary'],
        ['$kLeadStartTask: tertiary'],
      ),
      'to-do changes': (
        (pinned) => leadStateFixture(
          tasks: [task],
          approvals: pinned ? approval : const [],
          todos: leadTodosJson(
            items: [leadTodoItemJson('i1')],
            changeSets: [
              leadChangeSetJson('c1', nextUp: 'offered', nextUpTaskId: 'i1'),
            ],
          ),
        ),
        ['$kLeadStartTask: primary', '$kLeadNotNow: secondary'],
        ['$kLeadStartTask: tertiary', '$kLeadNotNow: ghost'],
      ),
      'cancel confirmation': (
        (pinned) => leadStateFixture(
          tasks: [task],
          approvals: pinned ? approval : const [],
          needsYou: [leadNeedsYouJson(kind: 'cancel_confirm')],
        ),
        ['$kLeadCancelTask: danger', '$kLeadKeepWorking: secondary'],
        ['$kLeadCancelTask: dangerTertiary', '$kLeadKeepWorking: ghost'],
      ),
    };
    const pinnedLabels = {kLeadDeny, kLeadApproveOnce};
    const cardLabels = {
      kLeadEdit,
      kLeadStart,
      kLeadCancel,
      kLeadStartTask,
      kLeadNotNow,
      kLeadKeepWorking,
      kLeadCancelTask,
    };

    Map<String, Size> sizes(WidgetTester tester) => {
      for (final b in tester.widgetList<CarbonButton>(
        find.byWidgetPredicate(
          (w) =>
              w is CarbonButton &&
              (cardLabels.contains(w.label) || w.semanticLabel == send),
        ),
      ))
        b.label ?? b.semanticLabel!: tester.getSize(find.byWidget(b)),
    };

    final desktop = TargetPlatformVariant.only(TargetPlatform.windows);

    /// Text in the box, so the send key is there and enabled.
    Future<void> typeDraft(WidgetTester tester) async {
      tester
          .widget<RichComposer>(find.byType(RichComposer))
          .controller
          .fleather
          .replaceText(
            0,
            0,
            'hi',
            selection: const TextSelection.collapsed(offset: 2),
          );
      await tester.pump();
      await tester.pump();
    }

    Future<void> tapLabel(WidgetTester tester, String label) async {
      await tester.tap(
        find.byWidgetPredicate((w) => w is CarbonButton && w.label == label),
      );
      await tester.pump();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
    }

    for (final MapEntry(key: name, value: (state, held, stepped))
        in cards.entries) {
      testWidgets('$name: the pinned card has it, then the chat card once '
          'folded, and back', (tester) async {
        await pumpLeadChat(
          tester,
          transcript: harnessTranscript(1),
          state: state(true),
        );
        await typeDraft(tester);
        expect(buttonLooks(tester, pinnedLabels), [
          '$kLeadApproveOnce: primary',
          '$kLeadDeny: secondary',
        ]);
        expect(buttonLooks(tester, cardLabels), stepped);
        expect(buttonLooks(tester, {send}), ['$send: tertiary']);
        final before = sizes(tester);

        await tapLabel(tester, kLeadStepperCollapse);
        expect(buttonLooks(tester, pinnedLabels), isEmpty);
        expect(buttonLooks(tester, cardLabels), held);
        expect(buttonLooks(tester, {send}), ['$send: tertiary']);
        expect(sizes(tester), before);

        await tester.tap(needYouLink);
        await tester.pump();
        await tester.pump();
        expect(buttonLooks(tester, cardLabels), stepped);
        await unmountLeadChat(tester);
      }, variant: desktop);

      testWidgets('$name: on the phone it has the primary behind the sheet', (
        tester,
      ) async {
        await pumpLeadChat(
          tester,
          transcript: harnessTranscript(1),
          state: state(true),
          phone: true,
        );
        await typeDraft(tester);
        expect(buttonLooks(tester, cardLabels).toSet(), held.toSet());
        expect(buttonLooks(tester, {send}), ['$send: tertiary']);
        await unmountLeadChat(tester);
      });
    }

    testWidgets('two drafts: only the one nearest the composer has it, and it '
        'moves as they are settled', (tester) async {
      LeadStateModel drafts(List<String> ids) => leadStateFixture(
        tasks: [
          task,
          for (final (i, id) in ids.indexed)
            leadDraftJson(id: id, title: 'Draft $id', order: i + 2),
        ],
      );
      final container = await _pumpLiveChat(
        tester,
        phone: false,
        transcript: harnessTranscript(1),
        state: drafts(['d1', 'd2']),
      );
      await typeDraft(tester);
      const labels = {kLeadEdit, kLeadStart, send};
      expect(
        tester.getTopLeft(find.text('Draft d1')).dy,
        lessThan(tester.getTopLeft(find.text('Draft d2')).dy),
      );
      expect(buttonLooks(tester, labels), [
        '$kLeadStart: tertiary',
        '$kLeadEdit: ghost',
        '$kLeadStart: primary',
        '$kLeadEdit: ghost',
        '$send: tertiary',
      ]);

      container.read(_liveLeadState.notifier).set(drafts(['d1']));
      await tester.pump();
      await tester.pump();
      expect(buttonLooks(tester, labels), [
        '$kLeadStart: primary',
        '$kLeadEdit: ghost',
        '$send: tertiary',
      ]);

      container.read(_liveLeadState.notifier).set(drafts([]));
      await tester.pump();
      await tester.pump();
      expect(buttonLooks(tester, labels), ['$send: primary']);
      await unmountLeadChat(tester);
    }, variant: desktop);

    testWidgets('on the phone the needs-you sheet leaves Send primary', (
      tester,
    ) async {
      await pumpLeadChat(
        tester,
        transcript: harnessTranscript(1),
        state: _story(),
        phone: true,
      );
      await typeDraft(tester);
      expect(buttonLooks(tester, {send}), ['$send: primary']);
      await unmountLeadChat(tester);
    });

    testWidgets('a newer plan takes it from an older draft', (tester) async {
      await pumpLeadChat(
        tester,
        transcript: harnessTranscript(2),
        state: leadStateFixture(
          tasks: [
            task,
            leadDraftJson()..['firstMessageId'] = harnessMessageId(1),
          ],
          todos: leadTodosJson(
            plans: [leadPlanHeaderJson('p1')..['askedBy'] = harnessMessageId(2)],
          ),
        ),
      );
      expect(buttonLooks(tester, cardLabels), [
        '$kLeadStart: tertiary',
        '$kLeadEdit: ghost',
        '$kLeadStartTask: primary',
      ]);
      await unmountLeadChat(tester);
    });

    testWidgets('an ordinary chat keeps Send primary whatever the '
        'Orchestrator waits for', (tester) async {
      await pumpLeadChat(
        tester,
        transcript: harnessTranscript(1),
        state: cards['draft']!.$1(true),
        sessionId: 'plain',
        role: null,
      );
      await typeDraft(tester);
      expect(buttonLooks(tester, {send}), ['$send: primary']);
      await unmountLeadChat(tester);
    }, variant: desktop);
  });

  testWidgets('non-orchestrator session renders unchanged', (tester) async {
    await pumpLeadChat(
      tester,
      transcript: harnessTranscript(1),
      state: _story(),
      sessionId: 'plain',
      role: null,
    );
    expect(find.byType(LeadPinnedStack), findsNothing);
    expect(find.byType(TranscriptComposer), findsOneWidget);
    expect(find.textContaining('[Antgrid'), findsOneWidget);
    expect(_revert, findsOneWidget);
    await unmountLeadChat(tester);
  });

  testWidgets('no Orchestrator surface without Orchestrator support', (tester) async {
    await pumpLeadChat(
      tester,
      transcript: harnessTranscript(1),
      state: _story(),
      supported: false,
    );
    expect(find.byType(LeadPinnedStack), findsNothing);
    expect(find.byType(LeadTaskCardRow), findsNothing);
    expect(find.textContaining('[Antgrid'), findsOneWidget);
    await unmountLeadChat(tester);
  });

  testWidgets('Answer it scrolls the pinned approval into view', (tester) async {
    final rig = await pumpLeadChat(
      tester,
      transcript: harnessTranscript(2),
      state: _story(),
    );
    rig.container.read(leadRevealApprovalProvider.notifier).set('a1');
    await tester.pump();
    await tester.pump();
    expect(rig.container.read(leadRevealApprovalProvider), isNull);
    expect(find.text(kLeadApprovalDefaultQuestion), findsWidgets);
    await unmountLeadChat(tester);
  });

  testWidgets('Chat about this collapses the card, focuses the real '
      'composer and sends nothing', (tester) async {
    final rig = await pumpLeadChat(
      tester,
      transcript: harnessTranscript(2),
      state: _story(),
    );
    expect(find.text(kLeadApprovalDefaultQuestion), findsWidgets);
    await tester.tap(find.text(kLeadChatAboutThis));
    await tester.pump();
    await tester.pump();
    expect(find.text(kLeadApprovalDefaultQuestion), findsNothing);
    expect(
      tester.widget<RichComposer>(find.byType(RichComposer)).focusNode!.hasFocus,
      isTrue,
    );
    expect(rig.sent, isEmpty);
    await unmountLeadChat(tester);
  });

  testWidgets('a pending push task opens in the Tasks tab once', (
    tester,
  ) async {
    final rig = await pumpLeadChat(
      tester,
      transcript: harnessTranscript(1),
      state: _story(),
    );
    final pending = PendingLeadTask(
      entryId: 'p',
      sessionId: kHarnessLeadSession,
      taskId: 't2',
    );
    rig.container.read(pendingLeadTaskProvider.notifier).set(pending);
    await tester.pump();
    await tester.pump();
    final tab = leadTasksTabProvider(kHarnessLeadSession);
    expect(rig.container.read(pendingLeadTaskProvider), isNull);
    expect(rig.container.read(tab).taskId, 't2');
    expect(
      rig.container.read(pendingWorkspaceViewProvider)?.value,
      WorkspaceView.tasks,
    );

    // Back to the list: the spent request must not reopen the task.
    rig.container.read(tab.notifier).closeTask();
    await tester.pump();
    await tester.pump();
    expect(rig.container.read(tab).taskId, isNull);
    await unmountLeadChat(tester);
  });

  group('Answer it', () {
    /// Two open approvals, so the sheet landing on the asked one and on the
    /// first one look different.
    LeadStateModel two() => leadStateFixture(
      tasks: _tasks(),
      approvals: [
        leadApprovalJson(goalId: null, command: 'first command'),
        leadApprovalJson(id: 'a2', goalId: null, command: 'second command'),
      ],
      needsYou: [
        leadNeedsYouJson(approvalId: 'a1'),
        leadNeedsYouJson(id: 'ny2', approvalId: 'a2', since: leadAt(11, 25)),
      ],
    );

    Finder sheet() => find.byType(LeadPinnedStack);

    /// As a phone does: the chat page is disposed while the workspace page
    /// shows, the request is made there, and the chat mounts with it set.
    Future<LeadChatRig> answerFromElsewhere(
      WidgetTester tester, {
      required bool phone,
      required String approvalId,
    }) async {
      final rig = await pumpLeadChat(
        tester,
        transcript: harnessTranscript(2),
        state: two(),
        phone: phone,
      );
      final chat = tester.widget(find.byType(UncontrolledProviderScope));
      await tester.pumpWidget(const SizedBox());
      rig.container.read(leadRevealApprovalProvider.notifier).set(approvalId);
      await tester.pumpWidget(chat);
      await tester.pumpAndSettle();
      return rig;
    }

    testWidgets('a phone chat mounted after the tap opens the sheet on that '
        'card', (tester) async {
      final rig = await answerFromElsewhere(
        tester,
        phone: true,
        approvalId: 'a2',
      );
      expect(sheet(), findsOneWidget);
      expect(
        find.textContaining('second command', findRichText: true),
        findsWidgets,
      );
      expect(
        find.textContaining('first command', findRichText: true),
        findsNothing,
      );
      expect(rig.container.read(leadRevealApprovalProvider), isNull);
      await unmountLeadChat(tester);
    });

    testWidgets('a mounted phone chat opens one sheet, which answers a second '
        'request itself', (tester) async {
      final rig = await pumpLeadChat(
        tester,
        transcript: harnessTranscript(2),
        state: two(),
        phone: true,
      );
      expect(sheet(), findsNothing);
      rig.container.read(leadRevealApprovalProvider.notifier).set('a2');
      await tester.pumpAndSettle();
      expect(sheet(), findsOneWidget);
      expect(rig.container.read(leadRevealApprovalProvider), isNull);

      rig.container.read(leadRevealApprovalProvider.notifier).set('a1');
      await tester.pumpAndSettle();
      expect(sheet(), findsOneWidget);
      expect(
        find.textContaining('first command', findRichText: true),
        findsWidgets,
      );
      await unmountLeadChat(tester);
    });

    testWidgets('a card that is no longer pinned opens nothing and is '
        'forgotten', (tester) async {
      final rig = await answerFromElsewhere(
        tester,
        phone: true,
        approvalId: 'gone',
      );
      expect(sheet(), findsNothing);
      expect(rig.container.read(leadRevealApprovalProvider), isNull);
      await unmountLeadChat(tester);
    });

    testWidgets('a desktop chat shows the card in place, with no sheet', (
      tester,
    ) async {
      final rig = await answerFromElsewhere(
        tester,
        phone: false,
        approvalId: 'a2',
      );
      expect(sheet(), findsOneWidget);
      expect(
        find.textContaining('second command', findRichText: true),
        findsWidgets,
      );
      expect(rig.container.read(leadRevealApprovalProvider), isNull);
      await unmountLeadChat(tester);
    });
  });

  group('marks the chat cannot show itself', () {
    AgentSessionState stopped() => AgentSessionState(
      turns: [
        AgentTurn(
          turnId: 't1',
          items: [
            harnessItem(
              'u1',
              'user',
              '[Antgrid · message ${harnessMessageId(1)}]\nask 1',
            ),
            harnessItem('m1', 'assistant', 'half a reply'),
          ],
          stopReason: 'cancelled',
          startedAt: DateTime(2026, 12, 12, 10),
          endedAt: DateTime(2026, 12, 12, 10, 1),
        ),
      ],
    );

    testWidgets('a stopped turn is followed by a quiet line', (tester) async {
      await pumpLeadChat(tester, transcript: stopped());
      expect(find.text(kLeadStoppedTurn), findsOneWidget);
      await unmountLeadChat(tester);
    });

    testWidgets('a finished turn has no such line', (tester) async {
      await pumpLeadChat(tester, transcript: harnessTranscript(1));
      expect(find.text(kLeadStoppedTurn), findsNothing);
      await unmountLeadChat(tester);
    });

    testWidgets('the Lead a fresh start made opens with Started fresh', (
      tester,
    ) async {
      await pumpLeadChat(
        tester,
        transcript: harnessTranscript(1),
        state: leadStateFixture(
          lead: {
            'sessionId': kHarnessLeadSession,
            'tool': 'claude',
            'status': 'running',
            'concurrency': 3,
            'freshFrom': 's-earlier',
          },
        ),
      );
      expect(find.text(kLeadStartedFresh), findsOneWidget);
      await unmountLeadChat(tester);
    });

    testWidgets('the line and a task line share the replies\' left edge', (
      tester,
    ) async {
      await pumpLeadChat(
        tester,
        transcript: harnessTranscript(1),
        phone: true,
        state: leadStateFixture(
          lead: {
            'sessionId': kHarnessLeadSession,
            'tool': 'claude',
            'status': 'running',
            'concurrency': 3,
            'freshFrom': 's-earlier',
          },
          tasks: _tasks(),
          approvals: const [],
          needsYou: const [],
          userMessages: [
            leadUserMessageJson(
              harnessMessageId(1),
              taskId: 't1',
              binding: 'lead',
              triage: leadTriageJson(outcome: 'new_ask', taskIds: ['t1']),
            ),
          ],
        ),
      );
      final edge = tester.getTopLeft(find.text('reply 1')).dx;
      expect(tester.getTopLeft(find.text(kLeadStartedFresh)).dx, edge);
      expect(tester.getTopLeft(find.text(kLeadTriageNewTask)).dx, edge);
      await unmountLeadChat(tester);
    });

    testWidgets('a forked chat is not a fresh one even without a takeover row', (
      tester,
    ) async {
      await pumpLeadChat(
        tester,
        transcript: harnessTranscript(1),
        forkedFrom: 's-old',
      );
      expect(find.text(kLeadStartedFresh), findsNothing);
      await unmountLeadChat(tester);
    });

    testWidgets('the first Lead chat has no such line', (tester) async {
      await pumpLeadChat(tester, transcript: harnessTranscript(1));
      expect(find.text(kLeadStartedFresh), findsNothing);
      await unmountLeadChat(tester);
    });

    testWidgets('a chat that took over shows the takeover line, not this', (
      tester,
    ) async {
      final takeover = AgentSessionState(
        turns: [
          AgentTurn(
            turnId: 't1',
            items: [
              harnessItem(
                'u1',
                'user',
                '$kLeadTakeoverPrefix''Codex. Antgrid saved the chat.',
              ),
            ],
            stopReason: 'end_turn',
            startedAt: DateTime(2026, 12, 12, 10),
            endedAt: DateTime(2026, 12, 12, 10, 1),
          ),
        ],
      );
      await pumpLeadChat(
        tester,
        transcript: takeover,
        forkedFrom: 's-old',
      );
      expect(find.text(kLeadStartedFresh), findsNothing);
      expect(find.textContaining(leadSwitchedFrom('Codex')), findsOneWidget);
      await unmountLeadChat(tester);
    });
  });

  group('the reply menu', () {
    bool isReplyMenu(Widget w) =>
        w is CarbonOverflowMenu && w.semanticLabel == 'Reply options';
    final menu = find.byWidgetPredicate(isReplyMenu);
    final copy = find.byWidgetPredicate(
      (w) => w is CarbonButton && w.semanticLabel == kCopyReplyLabel,
    );
    LeadStateModel state(int message) => leadStateFixture(
      tasks: _tasks(),
      approvals: const [],
      needsYou: const [],
      userMessages: [
        leadUserMessageJson(harnessMessageId(message), binding: 'lead'),
      ],
    );

    testWidgets('stands in for Copy on a reply it can correct', (
      tester,
    ) async {
      final rig = await pumpLeadChat(
        tester,
        transcript: harnessTranscript(2),
        state: state(2),
        phone: true,
      );
      expect(menu, findsOneWidget);
      expect(copy, findsOneWidget);
      await tester.tap(menu);
      await tester.pumpAndSettle();
      await tester.tap(find.text(kLeadChangeTask));
      await tester.pumpAndSettle();
      await tester.tap(
        find.text(leadPickerRow('Dark mode tokens', kLeadStateWorking)),
      );
      await tester.pumpAndSettle();
      final moved = rig.sent.singleWhere(
        (a) => a['kind'] == LeadActionKind.rebindMessage,
      );
      expect(moved['userMessageId'], harnessMessageId(2));
      expect(moved['taskId'], 't2');
      await unmountLeadChat(tester);
    });

    LeadStateModel withLine({
      String short = 'Rate limit',
      String? assumed,
      List<String> also = const [],
    }) => leadStateFixture(
      tasks: [
        leadTaskJson('t1', short: short, firstMessageId: harnessMessageId(1)),
        for (final id in also) leadTaskJson(id),
      ],
      approvals: const [],
      needsYou: const [],
      userMessages: [
        leadUserMessageJson(
          harnessMessageId(1),
          taskId: 't1',
          binding: 'lead',
          triage: leadTriageJson(
            outcome: 'new_ask',
            taskIds: ['t1', ...also],
            assumed: assumed,
          ),
        ),
      ],
    );

    double endEdge(WidgetTester tester) =>
        tester.getTopRight(find.byType(MessageRow).last).dx -
        CarbonSpacing.spacing03;

    for (final phone in [true, false]) {
      final where = phone ? 'phone' : 'desktop';
      final platform = TargetPlatformVariant.only(
        phone ? TargetPlatform.iOS : TargetPlatform.windows,
      );

      for (final textScale in [1.0, 1.3, 2.0]) {
        testWidgets('is level with the line at $textScale times text, $where', (
          tester,
        ) async {
          tester.platformDispatcher.textScaleFactorTestValue = textScale;
          addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
          for (final (also, label) in [
            (const <String>[], 'Rate limit'),
            (const ['t2'], leadTriageNewTasks(2)),
          ]) {
            await pumpLeadChat(
              tester,
              transcript: harnessTranscript(1),
              state: withLine(also: also),
              phone: phone,
            );
            await hoverRow(tester, find.text('reply 1'));
            final link = tester.getRect(find.widgetWithText(CarbonLink, label));
            expect(
              link.center.dy,
              closeTo(tester.getRect(menu).center.dy, 1.5),
              reason: label,
            );
            await unmountLeadChat(tester);
          }
        }, variant: platform);
      }

      testWidgets('what was assumed takes the full width above the line, '
          '$where', (tester) async {
        final assumed = 'the staging server ' * 12;
        await pumpLeadChat(
          tester,
          transcript: harnessTranscript(1),
          state: withLine(assumed: assumed),
          phone: phone,
        );
        await hoverRow(tester, find.text('reply 1'));
        final said = tester.getRect(find.text(leadAssumed(assumed)));
        final link = tester.getRect(find.byType(CarbonLink));
        final button = tester.getRect(menu);
        expect(said.right, closeTo(endEdge(tester), 0.5));
        expect(said.bottom, lessThanOrEqualTo(button.top));
        expect(link.center.dy, closeTo(button.center.dy, 1));
        await unmountLeadChat(tester);
      }, variant: platform);
    }

    testWidgets('a message steered over keeps its line and its menu', (
      tester,
    ) async {
      final rig = await pumpLeadChat(
        tester,
        transcript: AgentSessionState(
          turns: [
            AgentTurn(
              turnId: 't1',
              items: [
                for (final i in [1, 2]) ...[
                  harnessItem(
                    'u$i',
                    'user',
                    '[Antgrid · message ${harnessMessageId(i)}]\nask $i',
                  ),
                  harnessItem('m$i', 'assistant', 'reply $i'),
                ],
              ],
              // A finished turn folds the reply the line is on.
              startedAt: DateTime(2026, 12, 12, 10),
            ),
          ],
        ),
        state: withLine(),
        phone: true,
      );
      final link = find.widgetWithText(CarbonLink, 'Rate limit');
      expect(
        tester.getTopLeft(link).dy,
        inExclusiveRange(
          tester.getBottomLeft(find.text('reply 1')).dy - 1,
          tester.getTopLeft(find.text('ask 2')).dy,
        ),
      );
      expect(
        find.descendant(
          of: find.ancestor(of: link, matching: find.byType(MessageRow)),
          matching: menu,
        ),
        findsOneWidget,
      );
      await tester.tap(link);
      expect(
        rig.container.read(leadTasksTabProvider(kHarnessLeadSession)).taskId,
        't1',
      );
      await unmountLeadChat(tester);
    });

    testWidgets('shares one line with a link that opens the task', (
      tester,
    ) async {
      final rig = await pumpLeadChat(
        tester,
        transcript: harnessTranscript(1),
        state: withLine(),
        phone: true,
      );
      final link = find.widgetWithText(CarbonLink, 'Rate limit');
      final button = tester.getRect(menu);
      expect(tester.getRect(link).center.dy, button.center.dy);
      expect(button.right, endEdge(tester));
      await tester.tap(link);
      await tester.pump();
      expect(
        rig.container.read(leadTasksTabProvider(kHarnessLeadSession)).taskId,
        't1',
      );
      await unmountLeadChat(tester);
    });

    testWidgets('a long name at twice the text size stays on its line', (
      tester,
    ) async {
      tester.platformDispatcher.textScaleFactorTestValue = 2;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      final name = 'Invoice export ' * 6;
      await pumpLeadChat(
        tester,
        transcript: harnessTranscript(1),
        state: withLine(short: name),
        phone: true,
      );
      expect(tester.takeException(), isNull);
      final link = tester.getRect(find.widgetWithText(CarbonLink, name));
      final button = tester.getRect(menu);
      expect(link.width, greaterThan(44));
      expect(link.right, lessThanOrEqualTo(button.left));
      expect(button.right, lessThanOrEqualTo(390));
      expect(menu.hitTestable(), findsOneWidget);
      await unmountLeadChat(tester);
    });

    testWidgets('the footer stays shown while the menu is open', (
      tester,
    ) async {
      await pumpLeadChat(
        tester,
        transcript: harnessTranscript(1),
        state: state(1),
      );
      final trigger = find.byWidgetPredicate(
        isReplyMenu,
        skipOffstage: false,
      );
      bool shown() => tester
          .widget<Visibility>(
            find
                .ancestor(of: trigger, matching: find.byType(Visibility))
                .first,
          )
          .visible;
      expect(shown(), isFalse);
      await hoverRow(tester, find.text('reply 1'));
      expect(shown(), isTrue);
      await hoverRow(tester, menu);
      await tester.tap(menu, kind: PointerDeviceKind.mouse);
      await tester.pumpAndSettle();
      await hoverRow(tester, find.text(kCopyReplyLabel));
      await tester.pumpAndSettle();
      expect(shown(), isTrue);
      await unmountLeadChat(tester);
    }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

    testWidgets('a closed orchestrator chat keeps the copy button', (
      tester,
    ) async {
      await pumpLeadChat(
        tester,
        transcript: harnessTranscript(2),
        state: leadStateFixture(lead: _closedLead),
        phone: true,
      );
      expect(menu, findsNothing);
      expect(copy, findsNWidgets(2));
      // Where the current chat has it.
      expect(tester.getTopRight(copy.last).dx, endEdge(tester));
      await unmountLeadChat(tester);
    });

    testWidgets('an ordinary chat keeps the copy button', (tester) async {
      await pumpLeadChat(
        tester,
        transcript: harnessTranscript(2),
        role: null,
        sessionId: 'plain',
        phone: true,
      );
      expect(menu, findsNothing);
      expect(copy, findsNWidgets(2));
      expect(
        tester.getTopLeft(copy.last).dx,
        tester.getTopLeft(find.byType(MessageRow).last).dx +
            CarbonSpacing.spacing03,
      );
      await unmountLeadChat(tester);
    });
  });
}
