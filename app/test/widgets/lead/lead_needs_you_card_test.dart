import 'dart:async';

import 'package:antgrid/design/ab_carbon.dart';
import 'package:antgrid/design/ab_theme.dart';
import 'package:antgrid/lead/lead_stepper_strings.dart';
import 'package:antgrid/lead/lead_strings.dart';
import 'package:antgrid/lead/lead_ui_api.dart';
import 'package:antgrid/models/lead_state.dart';
import 'package:antgrid/models/lead_tasks_view.dart';
import 'package:antgrid/providers/providers.dart' show focusAgentInputProvider;
import 'package:antgrid/providers/value_controller.dart';
import 'package:antgrid/services/app_settings_service.dart';
import 'package:antgrid/widgets/lead/lead_needs_you_card.dart';
import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../helpers/carbon_fonts.dart';
import '../../helpers/prefs_test_mock.dart';
import '../../lead/lead_fixtures.dart';
import 'button_looks.dart';

Future<void> _mount(
  WidgetTester tester,
  LeadStateModel state,
  Widget Function(LeadStateModel s) build, {
  List<Map<String, Object?>>? sent,
  Size size = const Size(1000, 800),
}) async {
  useInMemoryPrefs();
  final prefs = await openAppSettingsPrefs();
  final service = AppSettingsService(prefs, AppSettings.fromPrefs(prefs));
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        appSettingsServiceProvider.overrideWith(() => service),
        ...leadTestOverrides(state: state, sentLog: sent),
      ],
      child: MaterialApp(
        theme: buildAbTheme(),
        home: Scaffold(
          body: AbCarbonScope(
            density: size.width < 600
                ? CarbonDensity.touch
                : CarbonDensity.compact,
            child: build(state),
          ),
        ),
      ),
    ),
  );
  await tester.pump();
}

Future<void> _card(
  WidgetTester tester,
  Map<String, Object?> item, {
  List<Map<String, Object?>>? sent,
  VoidCallback? onCloseLead,
  Size size = const Size(1000, 800),
}) async {
  final state = leadStateFixture(needsYou: [item]);
  await _mount(
    tester,
    state,
    (s) => SingleChildScrollView(
      child: LeadNeedsYouCard(
        item: s.needsYou.single,
        state: s,
        onCloseLead: onCloseLead,
      ),
    ),
    sent: sent,
    size: size,
  );
}

/// One question with enough options that its step outgrows a phone sheet.
Map<String, Object?> _tallAsk([int extra = 0]) => leadAskJson(
  questions: [
    {
      'id': 'q1',
      'text': 'Which branch should this land on?',
      'options': [
        for (final (i, l) in [
          'development', 'main', 'release', 'staging', 'hotfix',
          for (var k = 0; k < extra; k++) 'branch-$k',
        ].indexed)
          {'id': 'o$i', 'label': l, 'recommended': i == 0},
      ],
    },
  ],
);

/// Labels of the card's buttons, left to right.
List<CarbonButtonKind> _kinds(WidgetTester tester) {
  final found = <MapEntry<double, CarbonButtonKind>>[];
  for (final e in tester.widgetList<CarbonButton>(find.byType(CarbonButton))) {
    if (e.label == null) continue;
    found.add(MapEntry(tester.getTopLeft(find.byWidget(e)).dx, e.kind));
  }
  found.sort((a, b) => a.key.compareTo(b.key));
  return [for (final f in found) f.value];
}

List<String> _buttons(WidgetTester tester) {
  final found = <MapEntry<double, String>>[];
  for (final e in tester.widgetList<CarbonButton>(find.byType(CarbonButton))) {
    final label = e.label;
    if (label == null) continue;
    found.add(MapEntry(tester.getTopLeft(find.byWidget(e)).dx, label));
  }
  found.sort((a, b) => a.key.compareTo(b.key));
  return [for (final f in found) f.value];
}

Map<String, Object?> _ny(String kind, {Map<String, Object?> detail = const {}, String? goalId = 't1-g2', String? taskId = 't1', String id = 'ny1'}) =>
    leadNeedsYouJson(id: id, kind: kind, taskId: taskId, goalId: goalId, detail: detail)
      ..['workerId'] = 'w1';

void main() {
  testWidgets('worker_exited card', (tester) async {
    await _card(tester, _ny('worker_exited', detail: {'exitCode': 1, 'during': 'bun test'}));
    expect(find.text('Toggle in app settings stopped unexpectedly'), findsOneWidget);
    expect(find.textContaining('It stopped during bun test. Its work is kept.', findRichText: true), findsOneWidget);
    expect(_buttons(tester), ['Restart', 'Hand to a fresh agent', 'Open its terminal']);
  });

  testWidgets('worker exited with null code uses the plain sentence', (tester) async {
    await _card(tester, _ny('worker_exited'));
    expect(find.textContaining('Its work is kept.', findRichText: true), findsOneWidget);
  });

  testWidgets('no_proof card', (tester) async {
    await _card(tester, _ny('no_proof'));
    expect(find.text('No proof for this goal'), findsOneWidget);
    expect(
      find.text("“Toggle in app settings” is not backed up by the agent's report."),
      findsOneWidget,
    );
    expect(
      find.text(
        "Accept without proof counts the goal as done. The task's summary will say so.",
      ),
      findsOneWidget,
    );
    expect(find.textContaining('What is in the way'), findsNothing);
    expect(_buttons(tester), ['Keep waiting for proof', 'Accept without proof', 'Open its terminal']);
    expect(
      tester.widgetList<CarbonButton>(find.byType(CarbonButton)).map((b) => b.kind),
      [CarbonButtonKind.primary, CarbonButtonKind.secondary, CarbonButtonKind.ghost],
    );
  });

  testWidgets('no_proof shows what is in the way between the goal and the note', (tester) async {
    await _card(tester, _ny('no_proof', detail: {'blocker': 'The agent has no staging login.'}));
    final body = find.textContaining('is not backed up by');
    final blocker = find.text('What is in the way: The agent has no staging login.');
    final note = find.text(kLeadNoProofNote);
    expect(blocker, findsOneWidget);
    expect(tester.getTopLeft(blocker).dy, greaterThanOrEqualTo(tester.getBottomLeft(body).dy));
    expect(tester.getTopLeft(note).dy, greaterThanOrEqualTo(tester.getBottomLeft(blocker).dy));
    expect(_buttons(tester), ['Keep waiting for proof', 'Accept without proof', 'Open its terminal']);
  });

  for (final blocker in <Object>['', '  ', 7]) {
    testWidgets('no_proof with the unusable blocker "$blocker" shows no blocker line', (tester) async {
      await _card(tester, _ny('no_proof', detail: {'blocker': blocker}));
      expect(find.text('No proof for this goal'), findsOneWidget);
      expect(find.textContaining('What is in the way'), findsNothing);
    });
  }

  testWidgets('no_proof shows the longest blocker the bridge sends in full, and cuts a longer one', (tester) async {
    await _card(tester, _ny('no_proof', detail: {'blocker': 'x' * 300}));
    expect(find.text('What is in the way: ${'x' * 300}'), findsOneWidget);
    await _card(tester, _ny('no_proof', detail: {'blocker': 'x' * 301}));
    expect(find.text('What is in the way: ${'x' * 300}…'), findsOneWidget);
  });

  testWidgets('no_proof Keep waiting for proof answers ask_for_proof', (tester) async {
    final sent = <Map<String, Object?>>[];
    await _card(tester, _ny('no_proof'), sent: sent);
    await tester.tap(find.text('Keep waiting for proof'));
    await tester.pump();
    expect(sent.single['choice'], 'ask_for_proof');
  });

  testWidgets('lead_stopped card', (tester) async {
    await _card(
      tester,
      _ny('lead_stopped', taskId: null, goalId: null),
      onCloseLead: () {},
    );
    expect(find.text('Needs you · the orchestrator'), findsOneWidget);
    expect(find.text('The orchestrator stopped'), findsOneWidget);
    expect(
      find.text("Your tasks finish their current step, then wait until it's back."),
      findsOneWidget,
    );
    expect(_buttons(tester), ['Restart orchestrator', 'Close orchestrator']);
  });

  testWidgets('orchestrator stopped Restart orchestrator answers restart_lead', (tester) async {
    final sent = <Map<String, Object?>>[];
    await _card(tester, _ny('lead_stopped', taskId: null, goalId: null), sent: sent);
    await tester.tap(find.text('Restart orchestrator'));
    await tester.pump();
    expect(sent.single['choice'], 'restart_lead');
  });

  testWidgets('orchestrator stopped for an unknown vendor offers Close orchestrator, not Restart orchestrator', (tester) async {
    final item = _ny('lead_stopped', taskId: null, goalId: null, detail: {'reason': 'LEAD_VENDOR_UNKNOWN', 'tool': 'foo'});
    await _card(tester, item, onCloseLead: () {});
    expect(find.text('Close orchestrator'), findsOneWidget);
    expect(find.text('Restart orchestrator'), findsNothing);
    expect(find.text("This computer doesn't have the orchestrator's agent (foo) anymore. Your tasks are kept."), findsOneWidget);
    await _card(tester, item);
    expect(find.text('Close orchestrator'), findsNothing);
    expect(find.text('Restart orchestrator'), findsNothing);
  });

  testWidgets('cleanup held says why in plain words', (tester) async {
    await _card(tester, _ny('cleanup_held', detail: {'reason': 'EBUSY'}));
    expect(find.textContaining('EBUSY'), findsNothing);
    expect(find.text(leadCleanupHeldBody('EBUSY')), findsOneWidget);
  });

  testWidgets('cleanup held Retry answers retry', (tester) async {
    final sent = <Map<String, Object?>>[];
    await _card(tester, _ny('cleanup_held', detail: {'reason': 'busy'}), sent: sent);
    expect(find.text("Couldn't clean up Rate limit on relay hello"), findsOneWidget);
    await tester.tap(find.text('Retry'));
    await tester.pump();
    expect(sent.single['choice'], 'retry');
  });

  group('pinned stepper', () {
    Finder step(String label) => find.byWidgetPredicate(
      (w) => w is CarbonButton && w.semanticLabel == label,
    );
    Finder labelled(String label) =>
        find.byWidgetPredicate((w) => w is CarbonButton && w.label == label);

    LeadStateModel three() => leadStateFixture(
      approvals: [leadApprovalJson(id: 'a1', createdAt: leadAt(11, 20))],
      needsYou: [
        leadNeedsYouJson(id: 'm', kind: 'approval', approvalId: 'a1'),
        leadNeedsYouJson(id: 'c', kind: 'cancel_confirm'),
        leadNeedsYouJson(id: 'u', kind: 'unknown'),
        leadNeedsYouJson(id: 'r', kind: 'worker_exited', since: leadAt(11, 10), detail: {'exitCode': 1}),
        leadNeedsYouJson(id: 'b', kind: 'cleanup_held', since: leadAt(11, 30), detail: {'reason': 'busy'}),
      ],
    );

    Widget stack(LeadStateModel s) =>
        LeadPinnedStack(state: s);

    ProviderContainer container(WidgetTester tester) =>
        ProviderScope.containerOf(tester.element(find.byType(LeadPinnedStack)));

    testWidgets('shows one card at a time, oldest first, without mirror, cancel_confirm or unknown', (tester) async {
      await _mount(tester, three(), stack);
      expect(find.byType(LeadNeedsYouCard), findsOneWidget);
      expect(find.text('1 of 3'), findsOneWidget);
      expect(find.text('Rate limit on relay hello stopped unexpectedly'), findsOneWidget);
      expect(find.text(kLeadApprovalDefaultQuestion), findsNothing);
      expect(tester.widget<CarbonButton>(step(kLeadStepperPrevious)).onPressed, isNull);

      await tester.tap(step(kLeadStepperNext));
      await tester.pump();
      expect(find.text('2 of 3'), findsOneWidget);
      expect(find.text(kLeadApprovalDefaultQuestion), findsOneWidget);
      expect(labelled(kLeadStepperCollapse), findsOneWidget);
      expect(find.text('Rate limit on relay hello stopped unexpectedly'), findsNothing);

      await tester.tap(step(kLeadStepperNext));
      await tester.pump();
      expect(find.text('3 of 3'), findsOneWidget);
      expect(find.text("Couldn't clean up Rate limit on relay hello"), findsOneWidget);
      expect(tester.widget<CarbonButton>(step(kLeadStepperNext)).onPressed, isNull);

      await tester.tap(step(kLeadStepperPrevious));
      await tester.pump();
      expect(find.text('2 of 3'), findsOneWidget);
    });

    testWidgets('the total is the bridge count of cards that need you', (tester) async {
      final state = leadTasksViewFixture();
      await _mount(tester, state, stack);
      expect(leadTasksView(state).needsYouCards, 2);
      expect(find.text('1 of ${leadTasksView(state).needsYouCards}'), findsOneWidget);
    });

    testWidgets('shows an orchestrator prompt that has no task', (tester) async {
      final state = leadStateFixture(
        approvals: [leadApprovalJson(id: 'lp', taskId: null, goalId: null, kind: 'lead_prompt')],
      );
      await _mount(tester, state, stack);
      expect(find.text(kLeadApprovalLeadQuestion), findsOneWidget);
      expect(find.text(kLeadNeedsYouLead), findsOneWidget);
    });

    testWidgets('a new card does not move the user off the one they are on', (tester) async {
      final older = leadStateFixture(
        approvals: const [],
        needsYou: [
          leadNeedsYouJson(id: 'r', kind: 'worker_exited', since: leadAt(11, 10), detail: {'exitCode': 1}),
          leadNeedsYouJson(id: 'b', kind: 'cleanup_held', since: leadAt(11, 30), detail: {'reason': 'busy'}),
        ],
      );
      final newer = leadStateFixture(
        approvals: const [],
        needsYou: [
          leadNeedsYouJson(id: 'n', kind: 'cleanup_held', since: leadAt(11, 5), detail: {'reason': 'locked'}),
          leadNeedsYouJson(id: 'r', kind: 'worker_exited', since: leadAt(11, 10), detail: {'exitCode': 1}),
          leadNeedsYouJson(id: 'b', kind: 'cleanup_held', since: leadAt(11, 30), detail: {'reason': 'busy'}),
        ],
      );
      final current = ValueNotifier(older);
      addTearDown(current.dispose);
      await _mount(
        tester,
        older,
        (_) => ValueListenableBuilder(
          valueListenable: current,
          builder: (_, s, _) => stack(s),
        ),
      );
      await tester.tap(step(kLeadStepperNext));
      await tester.pump();
      expect(find.text('2 of 2'), findsOneWidget);
      expect(find.text("Couldn't clean up Rate limit on relay hello"), findsOneWidget);

      current.value = newer;
      await tester.pump();
      expect(find.text('3 of 3'), findsOneWidget);
      expect(find.text("Couldn't clean up Rate limit on relay hello"), findsOneWidget);
    });

    testWidgets('a card that leaves hands the place to the next one', (tester) async {
      final both = leadStateFixture(
        approvals: const [],
        needsYou: [
          leadNeedsYouJson(id: 'r', kind: 'worker_exited', since: leadAt(11, 10), detail: {'exitCode': 1}),
          leadNeedsYouJson(id: 'b', kind: 'cleanup_held', since: leadAt(11, 30), detail: {'reason': 'busy'}),
        ],
      );
      final only = leadStateFixture(
        approvals: const [],
        needsYou: [leadNeedsYouJson(id: 'b', kind: 'cleanup_held', since: leadAt(11, 30), detail: {'reason': 'busy'})],
      );
      final current = ValueNotifier(both);
      addTearDown(current.dispose);
      await _mount(
        tester,
        both,
        (_) => ValueListenableBuilder(
          valueListenable: current,
          builder: (_, s, _) => stack(s),
        ),
      );
      current.value = only;
      await tester.pump();
      expect(find.text('1 of 1'), findsNothing);
      expect(step(kLeadStepperNext), findsNothing);
      expect(labelled(kLeadStepperCollapse), findsOneWidget);
      expect(find.text("Couldn't clean up Rate limit on relay hello"), findsOneWidget);
    });

    testWidgets('Collapse hides the whole stack, a new card stays folded and unfolding shows the same card', (tester) async {
      final two = leadStateFixture(
        approvals: const [],
        needsYou: [
          leadNeedsYouJson(id: 'r', kind: 'worker_exited', since: leadAt(11, 10), detail: {'exitCode': 1}),
          leadNeedsYouJson(id: 'b', kind: 'cleanup_held', since: leadAt(11, 30), detail: {'reason': 'busy'}),
        ],
      );
      final withNew = leadStateFixture(
        approvals: const [],
        needsYou: [
          leadNeedsYouJson(id: 'r', kind: 'worker_exited', since: leadAt(11, 10), detail: {'exitCode': 1}),
          leadNeedsYouJson(id: 'b', kind: 'cleanup_held', since: leadAt(11, 30), detail: {'reason': 'busy'}),
          leadNeedsYouJson(id: 'n', kind: 'no_proof', since: leadAt(11, 50)),
        ],
      );
      final current = ValueNotifier(two);
      addTearDown(current.dispose);
      await _mount(
        tester,
        two,
        (_) => ValueListenableBuilder(
          valueListenable: current,
          builder: (_, s, _) => stack(s),
        ),
      );
      await tester.tap(step(kLeadStepperNext));
      await tester.pump();
      expect(find.text('2 of 2'), findsOneWidget);
      final expandedHeight = tester.getSize(find.byType(LeadPinnedStack)).height;

      await tester.tap(labelled(kLeadStepperCollapse));
      await tester.pump();
      expect(container(tester).read(leadNeedsYouFoldedProvider), isNotEmpty);
      expect(find.textContaining(' of '), findsNothing);
      expect(find.text("Couldn't clean up Rate limit on relay hello"), findsNothing);
      expect(find.text(kLeadChatAboutThis), findsNothing);
      expect(labelled(kLeadStepperCollapse), findsNothing);
      expect(tester.getSize(find.byType(LeadPinnedStack)).height, lessThan(expandedHeight));

      current.value = withNew;
      await tester.pump();
      expect(find.textContaining(' of '), findsNothing);
      expect(find.text('Marked done without proof'), findsNothing);

      container(tester).read(leadNeedsYouFoldedProvider.notifier).set(const <String>{});
      await tester.pump();
      expect(find.text('2 of 3'), findsOneWidget);
      expect(find.text("Couldn't clean up Rate limit on relay hello"), findsOneWidget);
    });

    testWidgets('a half-typed answer survives a fold', (tester) async {
      final state = leadStateFixture(
        approvals: const [],
        needsYou: [
          leadNeedsYouJson(id: 'lq', kind: 'lead_question', taskId: null, since: leadAt(11, 10), ask: leadAskJson()),
          leadNeedsYouJson(id: 'b', kind: 'cleanup_held', since: leadAt(11, 30), detail: {'reason': 'busy'}),
        ],
      );
      await _mount(tester, state, stack);
      await tester.tap(find.text(kLeadSomethingElse));
      await tester.pump();
      await tester.enterText(find.byType(EditableText), 'Release branch');
      await tester.pump();
      await tester.tap(labelled(kLeadStepperCollapse));
      await tester.pump();
      expect(find.byType(EditableText), findsNothing);
      container(tester).read(leadNeedsYouFoldedProvider.notifier).set(const <String>{});
      await tester.pump();
      expect(find.text('Release branch'), findsOneWidget);
    });

    testWidgets('cards resolved while folded leave the next card unfolded', (tester) async {
      final one = leadStateFixture(
        approvals: const [],
        needsYou: [leadNeedsYouJson(id: 'b', kind: 'cleanup_held', detail: {'reason': 'busy'})],
      );
      final none = leadStateFixture(approvals: const [], needsYou: const []);
      final other = leadStateFixture(
        approvals: const [],
        needsYou: [leadNeedsYouJson(id: 'c', kind: 'cleanup_held', detail: {'reason': 'locked'})],
      );
      final current = ValueNotifier(one);
      addTearDown(current.dispose);
      await _mount(
        tester,
        one,
        (_) => ValueListenableBuilder(
          valueListenable: current,
          builder: (_, s, _) => stack(s),
        ),
      );
      await tester.tap(labelled(kLeadStepperCollapse));
      await tester.pump();
      expect(container(tester).read(leadNeedsYouFoldedProvider), {'needs_you:b'});

      current.value = none;
      await tester.pump();
      await tester.pump();

      current.value = other;
      await tester.pump();
      expect(find.text('Couldn\'t clean up Rate limit on relay hello'), findsOneWidget);
      expect(labelled(kLeadStepperCollapse), findsOneWidget);
    });

    test('the fold is derived from the ids pinned at the fold', () {
      LeadStateModel only(List<String> ids) => leadStateFixture(
        approvals: const [],
        needsYou: [
          for (final id in ids)
            leadNeedsYouJson(id: id, kind: 'cleanup_held', detail: {'reason': 'busy'}),
        ],
      );
      expect(leadPinnedIds(only(['b'])), {'needs_you:b'});
      expect(leadNeedsYouFolded(const {}, only(['b'])), isFalse);
      expect(leadNeedsYouFolded({'needs_you:b'}, only(['b'])), isTrue);
      // A card arriving while folded stays folded.
      expect(leadNeedsYouFolded({'needs_you:b'}, only(['b', 'c'])), isTrue);
      // Every folded card resolved: the next batch is unfolded with no write,
      // whether or not a stack was mounted while they resolved.
      expect(leadNeedsYouFolded({'needs_you:b'}, only(['c'])), isFalse);
      expect(leadNeedsYouFolded({'needs_you:b'}, only(const [])), isFalse);
    });

    test("one chat's fold and unfold leave another chat's fold alone", () {
      LeadStateModel only(String id) => leadStateFixture(
        approvals: const [],
        needsYou: [
          leadNeedsYouJson(id: id, kind: 'cleanup_held', detail: {'reason': 'busy'}),
        ],
      );
      final x = only('x');
      final y = only('y');
      var folded = leadFoldIds(const {}, x);
      folded = leadFoldIds(folded, y);
      expect(leadNeedsYouFolded(folded, x), isTrue);
      expect(leadNeedsYouFolded(folded, y), isTrue);
      folded = leadUnfoldIds(folded, y);
      expect(leadNeedsYouFolded(folded, y), isFalse);
      expect(leadNeedsYouFolded(folded, x), isTrue);
    });

    testWidgets('a half-typed answer survives a step to another card and back', (tester) async {
      final state = leadStateFixture(
        approvals: const [],
        needsYou: [
          leadNeedsYouJson(
            id: 'lq',
            kind: 'lead_question',
            taskId: null,
            since: leadAt(11, 10),
            ask: leadAskJson(),
          ),
          leadNeedsYouJson(id: 'b', kind: 'cleanup_held', since: leadAt(11, 30), detail: {'reason': 'busy'}),
        ],
      );
      await _mount(tester, state, stack);
      await tester.tap(find.text(kLeadSomethingElse));
      await tester.pump();
      await tester.enterText(find.byType(EditableText), 'Release branch');
      await tester.pump();
      await tester.tap(step(kLeadStepperNext));
      await tester.pump();
      expect(find.byType(EditableText), findsNothing);
      await tester.tap(step(kLeadStepperPrevious));
      await tester.pump();
      expect(find.text('Release branch'), findsOneWidget);
    });

    testWidgets('Chat about this folds the stack, focuses the composer and sends nothing', (tester) async {
      final sent = <Map<String, Object?>>[];
      await _mount(tester, three(), stack, sent: sent);
      var focused = 0;
      container(tester).read(focusAgentInputProvider.notifier).set(() => focused++);
      await tester.tap(find.text(kLeadChatAboutThis));
      await tester.pump();
      expect(focused, 1);
      expect(sent, isEmpty);
      expect(container(tester).read(leadNeedsYouFoldedProvider), isNotEmpty);
      expect(find.text('Rate limit on relay hello stopped unexpectedly'), findsNothing);
      expect(find.textContaining(' of '), findsNothing);
    });

    testWidgets('a reveal request unfolds the stack and selects that approval', (tester) async {
      await _mount(tester, three(), stack);
      await tester.tap(labelled(kLeadStepperCollapse));
      await tester.pump();
      expect(container(tester).read(leadNeedsYouFoldedProvider), isNotEmpty);
      container(tester).read(leadRevealApprovalProvider.notifier).set('a1');
      await tester.pump();
      await tester.pump();
      expect(container(tester).read(leadNeedsYouFoldedProvider), isEmpty);
      expect(find.text('2 of 3'), findsOneWidget);
      expect(find.text(kLeadApprovalDefaultQuestion), findsOneWidget);
      expect(container(tester).read(leadRevealApprovalProvider), isNull);
    });

    // An expanded context panel unmounts the chat, so the request is already
    // set by the time the stack is back.
    testWidgets('a reveal made before the stack mounted selects that approval', (tester) async {
      final shown = ValueNotifier(false);
      addTearDown(shown.dispose);
      await _mount(
        tester,
        three(),
        (s) => ValueListenableBuilder<bool>(
          valueListenable: shown,
          builder: (context, on, _) => on ? stack(s) : const SizedBox.shrink(),
        ),
      );
      final c = ProviderScope.containerOf(
        tester.element(find.byType(AbCarbonScope)),
      );
      c.read(leadRevealApprovalProvider.notifier).set('a1');
      shown.value = true;
      await tester.pumpAndSettle();
      expect(find.text('2 of 3'), findsOneWidget);
      expect(c.read(leadRevealApprovalProvider), isNull);
    });

    testWidgets('a reveal for a card that is not pinned changes nothing and is cleared', (tester) async {
      await _mount(tester, three(), stack);
      container(tester).read(leadRevealApprovalProvider.notifier).set('gone');
      await tester.pump();
      await tester.pump();
      expect(find.text('1 of 3'), findsOneWidget);
      expect(container(tester).read(leadRevealApprovalProvider), isNull);
    });

    testWidgets('a withdrawn orchestrator question is one line with no answer buttons', (tester) async {
      final sent = <Map<String, Object?>>[];
      final state = leadStateFixture(
        approvals: const [],
        needsYou: [
          leadNeedsYouJson(
            id: 'lq',
            kind: 'lead_question',
            taskId: null,
            ask: leadAskJson(withdrawnBy: 'lead'),
          ),
        ],
      );
      await _mount(tester, state, stack, sent: sent);
      expect(find.text(kLeadAskWithdrawn), findsOneWidget);
      expect(find.text('development (recommended)'), findsNothing);
      expect(labelled('Send'), findsNothing);
      expect(find.text('1 of 1'), findsNothing);
      expect(sent, isEmpty);
    });

    testWidgets('caps at half the screen on desktop, scrolls inside and keeps the way out in view', (tester) async {
      final state = leadStateFixture(
        approvals: const [],
        needsYou: [leadNeedsYouJson(id: 'lq', kind: 'lead_question', taskId: null, ask: _tallAsk())],
      );
      await _mount(
        tester,
        state,
        (s) => Column(children: [const Spacer(), stack(s)]),
      );
      expect(tester.getSize(find.byType(LeadPinnedStack)).height, lessThanOrEqualTo(400.01));
      final scroll = find.descendant(of: find.byType(LeadPinnedStack), matching: find.byType(Scrollable));
      expect(scroll, findsWidgets);
      expect(tester.state<ScrollableState>(scroll.first).position.maxScrollExtent, greaterThan(0));
      final tell = find.text(kLeadChatAboutThis);
      expect(tell, findsOneWidget);
      expect(find.descendant(of: scroll.first, matching: tell), findsNothing);
      final stackBox = tester.getRect(find.byType(LeadPinnedStack));
      expect(tester.getRect(tell).bottom, lessThanOrEqualTo(stackBox.bottom + 0.01));
    });

    testWidgets('the step and collapse controls are at least 44pt on a phone', (tester) async {
      await _mount(tester, three(), stack, size: const Size(390, 844));
      for (final f in [step(kLeadStepperPrevious), step(kLeadStepperNext), labelled(kLeadStepperCollapse)]) {
        final size = tester.getSize(f);
        expect(size.height, greaterThanOrEqualTo(44));
        expect(size.width, greaterThanOrEqualTo(44));
      }
    });

    group('sheet', () {
      late NotifierProvider<ValueController<LeadStateModel>, LeadStateModel> liveState;

      Finder inSheet(Finder f) =>
          find.descendant(of: find.byType(LeadPinnedStack), matching: f);

      Future<ProviderContainer> openSheet(
        WidgetTester tester,
        LeadStateModel state, {
        List<Map<String, Object?>>? sent,
        VoidCallback? onCloseLead,
        PageStorageBucket? drafts,
        String? reveal,
      }) async {
        useInMemoryPrefs();
        final prefs = await openAppSettingsPrefs();
        final service = AppSettingsService(prefs, AppSettings.fromPrefs(prefs));
        tester.view.physicalSize = const Size(390, 844);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        final live = NotifierProvider<ValueController<LeadStateModel>, LeadStateModel>(
          () => ValueController(state),
        );
        liveState = live;
        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              appSettingsServiceProvider.overrideWith(() => service),
              // Not leadTestOverrides: its fixed state would be a second
              // override of the live one.
              focusedLeadSupportedProvider.overrideWithValue(true),
              focusedLeadTaskDetailProvider.overrideWith((ref, taskId) => const AsyncData(null)),
              leadRequestFnProvider.overrideWithValue((action) async {
                sent?.add(action);
                return const LeadOk({});
              }),
              focusedLeadStateProvider.overrideWith((ref) => ref.watch(live)),
            ],
            child: MaterialApp(
              theme: buildAbTheme(),
              builder: (context, child) =>
                  AbCarbonScope(density: CarbonDensity.touch, child: child!),
              home: const Scaffold(body: SizedBox.expand()),
            ),
          ),
        );
        final container = ProviderScope.containerOf(tester.element(find.byType(Scaffold)));
        container.read(leadRevealApprovalProvider.notifier).set(reveal);
        unawaited(
          showLeadNeedsYouSheet(
            tester.element(find.byType(Scaffold)),
            onCloseLead: onCloseLead,
            drafts: drafts,
          ),
        );
        await tester.pumpAndSettle();
        return container;
      }

      LeadStateModel tall() => leadStateFixture(
        approvals: const [],
        needsYou: [leadNeedsYouJson(id: 'lq', kind: 'lead_question', taskId: null, ask: _tallAsk(14))],
      );

      testWidgets('is at most 85% of the screen, scrolls the question and keeps Send in view', (tester) async {
        await openSheet(tester, tall());
        final frame = find.ancestor(of: find.byType(LeadPinnedStack), matching: find.byType(CarbonModalFrame));
        expect(frame, findsOneWidget);
        expect(tester.getSize(frame).height, lessThanOrEqualTo(844 * 0.85 + 0.01));
        final scroll = inSheet(find.byType(Scrollable));
        expect(tester.state<ScrollableState>(scroll.first).position.maxScrollExtent, greaterThan(0));
        final send = find.byWidgetPredicate((w) => w is CarbonButton && w.label == 'Send');
        expect(send, findsOneWidget);
        expect(find.descendant(of: scroll.first, matching: send), findsNothing);
        expect(tester.getRect(send).top, greaterThanOrEqualTo(tester.getRect(scroll.first).bottom - 0.01));
        expect(tester.getRect(send).bottom, lessThanOrEqualTo(tester.getRect(frame).bottom + 0.01));
      });

      testWidgets('a tall approval keeps its buttons in view', (tester) async {
        final state = leadStateFixture(
          approvals: [
            leadApprovalJson(id: 'a1', command: List.filled(60, 'git push origin some/long-branch-name').join(' && ')),
          ],
        );
        await openSheet(tester, state);
        final frame = find.ancestor(of: find.byType(LeadPinnedStack), matching: find.byType(CarbonModalFrame));
        expect(tester.getSize(frame).height, lessThanOrEqualTo(844 * 0.85 + 0.01));
        final scroll = inSheet(find.byType(Scrollable));
        expect(tester.state<ScrollableState>(scroll.first).position.maxScrollExtent, greaterThan(0));
        final approve = find.byWidgetPredicate((w) => w is CarbonButton && w.label == kLeadApproveOnce);
        expect(find.descendant(of: scroll.first, matching: approve), findsNothing);
        expect(tester.getRect(approve).bottom, lessThanOrEqualTo(tester.getRect(frame).bottom + 0.01));
      });

      testWidgets('ignores the fold flag, shows no Collapse and has 44pt controls', (tester) async {
        final container = await openSheet(tester, three());
        // Opened with the flag false; folding it afterwards must not hide the sheet's cards.
        container.read(leadNeedsYouFoldedProvider.notifier).set({'needs_you:ny-x'});
        await tester.pump();
        expect(find.text('1 of 3'), findsOneWidget);
        expect(labelled(kLeadStepperCollapse), findsNothing);
        for (final f in [step(kLeadStepperPrevious), step(kLeadStepperNext), step(kLeadStepperClose)]) {
          final size = tester.getSize(f);
          expect(size.height, greaterThanOrEqualTo(44));
          expect(size.width, greaterThanOrEqualTo(44));
        }
      });

      testWidgets('opens on the card it is asked for', (tester) async {
        final container = await openSheet(tester, three(), reveal: 'a1');
        expect(container.read(leadRevealApprovalProvider), isNull);
        expect(find.text('2 of 3'), findsOneWidget);
        expect(find.text(kLeadApprovalDefaultQuestion), findsOneWidget);
      });

      testWidgets('a single card says how many in its header, with no arrows', (tester) async {
        await openSheet(
          tester,
          leadStateFixture(
            approvals: const [],
            needsYou: [leadNeedsYouJson(id: 'b', kind: 'cleanup_held', detail: {'reason': 'busy'})],
          ),
        );
        expect(inSheet(find.text('1 needs you')), findsOneWidget);
        expect(step(kLeadStepperNext), findsNothing);
      });

      testWidgets('the close button closes the sheet', (tester) async {
        await openSheet(tester, three());
        await tester.tap(step(kLeadStepperClose));
        await tester.pumpAndSettle();
        expect(find.byType(LeadPinnedStack), findsNothing);
      });

      testWidgets('answering the last card closes the sheet', (tester) async {
        final container = await openSheet(tester, tall());
        expect(find.byType(LeadPinnedStack), findsOneWidget);
        container
            .read(liveState.notifier)
            .set(leadStateFixture(approvals: const [], needsYou: const []));
        await tester.pump();
        await tester.pump();
        await tester.pumpAndSettle();
        expect(find.byType(LeadPinnedStack), findsNothing);
      });

      testWidgets('a half-typed answer is back after the sheet closes and reopens', (tester) async {
        final drafts = PageStorageBucket();
        final state = leadStateFixture(
          approvals: const [],
          needsYou: [leadNeedsYouJson(id: 'lq', kind: 'lead_question', taskId: null, ask: leadAskJson())],
        );
        await openSheet(tester, state, drafts: drafts);
        await tester.tap(find.text(kLeadSomethingElse));
        await tester.pump();
        await tester.enterText(find.byType(EditableText), 'Release branch');
        await tester.pump();
        await tester.tap(step(kLeadStepperClose));
        await tester.pumpAndSettle();
        expect(find.byType(LeadPinnedStack), findsNothing);

        unawaited(
          showLeadNeedsYouSheet(
            tester.element(find.byType(Scaffold)),
            drafts: drafts,
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('Release branch'), findsOneWidget);
      });

      testWidgets("a worker question's typed answer is back after the sheet closes and reopens", (tester) async {
        final drafts = PageStorageBucket();
        final state = leadStateFixture(
          approvals: const [],
          needsYou: [
            leadNeedsYouJson(id: 'q1', kind: 'worker_question')
              ..['workerId'] = 'w1'
              ..['question'] = {
                'questionId': 'qq1',
                'kind': 'text',
                'prompt': 'Which database?',
                'isSecret': false,
                'options': const <Object>[],
                'more': 0,
              },
          ],
        );
        await openSheet(tester, state, drafts: drafts);
        await tester.enterText(find.byType(EditableText), 'Postgres');
        await tester.pump();
        await tester.tap(step(kLeadStepperClose));
        await tester.pumpAndSettle();
        expect(find.byType(LeadPinnedStack), findsNothing);

        unawaited(
          showLeadNeedsYouSheet(
            tester.element(find.byType(Scaffold)),
            drafts: drafts,
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('Postgres'), findsOneWidget);
      });

      testWidgets('Open its terminal closes the sheet', (tester) async {
        final state = leadStateFixture(
          approvals: const [],
          needsYou: [
            leadNeedsYouJson(id: 'r', kind: 'worker_exited', detail: {'exitCode': 1})
              ..['workerId'] = 'w1',
          ],
        );
        await openSheet(tester, state);
        await tester.tap(find.text(kLeadOpenItsTerminal));
        await tester.pumpAndSettle();
        expect(find.byType(LeadPinnedStack), findsNothing);
        expect(find.byType(Scaffold), findsOneWidget);
      });

      testWidgets('a card emptying the stack while the sheet is leaving does not pop the route under it', (tester) async {
        final container = await openSheet(tester, tall());
        await tester.tap(step(kLeadStepperClose));
        await tester.pump();
        container
            .read(liveState.notifier)
            .set(leadStateFixture(approvals: const [], needsYou: const []));
        await tester.pumpAndSettle();
        expect(find.byType(LeadPinnedStack), findsNothing);
        expect(find.byType(Scaffold), findsOneWidget);
      });

      testWidgets('shows no store-write warning', (tester) async {
        final state = leadStateFixture(
          storeWriteFailing: true,
          approvals: const [],
          needsYou: [leadNeedsYouJson(id: 'b', kind: 'cleanup_held', detail: {'reason': 'busy'})],
        );
        await openSheet(tester, state);
        expect(find.text("Couldn't save the orchestrator's tasks. Retrying."), findsNothing);
        expect(find.text("Couldn't clean up Rate limit on relay hello"), findsOneWidget);
      });

      testWidgets('Chat about this closes the sheet and focuses the composer, sending nothing', (tester) async {
        final sent = <Map<String, Object?>>[];
        var focused = 0;
        final container = await openSheet(tester, three(), sent: sent);
        container.read(focusAgentInputProvider.notifier).set(() => focused++);
        await tester.tap(find.text(kLeadChatAboutThis));
        await tester.pumpAndSettle();
        expect(find.byType(LeadPinnedStack), findsNothing);
        expect(focused, 1);
        expect(sent, isEmpty);
        expect(container.read(leadNeedsYouFoldedProvider), isEmpty);
      });
    });

  });

  Map<String, Object?> question(
    String kind, {
    List<Map<String, Object?>> options = const [],
    bool secret = false,
    int more = 0,
    String? workerId = 'w1',
  }) =>
      leadNeedsYouJson(id: 'q1', kind: 'worker_question', goalId: 't1-g2')
        ..['workerId'] = workerId
        ..['question'] = {
          'questionId': 'qq1',
          'kind': kind,
          'prompt': 'Which database?',
          'isSecret': secret,
          'options': options,
          'more': more,
        };

  const pgOptions = [
    {'id': 'a', 'label': 'Postgres', 'description': 'Hosted'},
    {'id': 'b', 'label': 'SQLite'},
  ];

  Finder sendBtn() => find.byWidgetPredicate(
    (w) => w is CarbonButton && w.label == 'Send',
  );

  for (final phone in [false, true]) {
    final size = phone ? const Size(390, 844) : const Size(1000, 800);
    final at = phone ? 'phone' : 'desktop';

    testWidgets('single select picks, then Send answers ($at)', (tester) async {
      final sent = <Map<String, Object?>>[];
      await _card(tester, question('single_select', options: pgOptions), sent: sent, size: size);
      expect(find.text('The agent asks'), findsOneWidget);
      expect(find.text('Which database?'), findsOneWidget);
      expect(find.text('Hosted'), findsOneWidget);
      expect(find.bySemanticsLabel('Postgres. Hosted'), findsOneWidget);
      expect(tester.widget<CarbonButton>(sendBtn()).onPressed, isNull);
      await tester.tap(find.text('Postgres'));
      await tester.pump();
      expect(sent, isEmpty);
      await tester.ensureVisible(sendBtn());
      await tester.tap(sendBtn());
      await tester.pump();
      expect(sent.single['choice'], 'answer');
      expect(sent.single['optionIds'], ['a']);
      expect(find.text('Step in on your computer.'), findsNothing);
      expect(find.text('Open its terminal'), findsOneWidget);
      final lone = tester.widget<CarbonButton>(
        find.widgetWithText(CarbonButton, 'Open its terminal'),
      );
      expect(lone.kind, CarbonButtonKind.ghost);
      expect(lone.flushStart, isTrue);
      expect(
        tester.getTopLeft(find.text('Open its terminal')).dx,
        closeTo(tester.getTopLeft(find.text('Which database?')).dx, 0.5),
        reason: 'the label lines up with the text above it',
      );
    });
  }

  testWidgets('a question card has at most one primary and no lone secondary', (
    tester,
  ) async {
    const send = {kLeadQuestionSend};
    await _card(tester, question('single_select', options: pgOptions));
    expect(buttonLooks(tester, send), ['Send: primary']);
    await _card(tester, question('multi_select', options: pgOptions));
    expect(buttonLooks(tester, send), ['Send: primary']);
    await _card(tester, question('text'));
    expect(buttonLooks(tester, send), ['Send: primary']);
  });

  testWidgets("the agent's own question, opened under its rewrite, adds no "
      'second primary', (tester) async {
    for (final (kind, options) in [
      ('text', const <Map<String, Object?>>[]),
      ('multi_select', pgOptions),
    ]) {
      await tester.pumpWidget(const SizedBox());
      await _card(
        tester,
        question(kind, options: options)..['plain'] = leadPlainQuestionJson(),
      );
      await tester.tap(find.text(kLeadSeeAgentsQuestion));
      await tester.pumpAndSettle();
      final kinds = [
        for (final b in tester.widgetList<CarbonButton>(sendBtn())) b.kind,
      ];
      expect(kinds.length, greaterThan(1), reason: kind);
      expect(
        kinds.where((k) => k == CarbonButtonKind.primary),
        hasLength(1),
        reason: kind,
      );
      expect(kinds, isNot(contains(CarbonButtonKind.secondary)), reason: kind);
    }
  });

  testWidgets('multi select Send waits for a checked box', (tester) async {
    final sent = <Map<String, Object?>>[];
    await _card(tester, question('multi_select', options: pgOptions), sent: sent);
    CarbonButton send() => tester.widgetList<CarbonButton>(sendBtn()).first;
    expect(send().onPressed, isNull);
    await tester.tap(find.text('Postgres'));
    await tester.pump();
    await tester.tap(find.text('SQLite'));
    await tester.pump();
    expect(send().onPressed, isNotNull);
    await tester.tap(sendBtn().first);
    await tester.pump();
    expect(sent.single['optionIds'], ['a', 'b']);
  });

  testWidgets('typing clears the pick and a pick wins over typed words', (
    tester,
  ) async {
    final sent = <Map<String, Object?>>[];
    await _card(tester, question('single_select', options: pgOptions), sent: sent);
    await tester.tap(find.text('Postgres'));
    await tester.pump();
    await tester.enterText(find.byType(EditableText), 'DuckDB');
    await tester.pump();
    await tester.tap(sendBtn());
    await tester.pump();
    expect(sent.single['text'], 'DuckDB');
    expect(sent.single.containsKey('optionIds'), isFalse);
    sent.clear();
    await tester.tap(find.text('SQLite'));
    await tester.pump();
    await tester.tap(sendBtn());
    await tester.pump();
    expect(sent.single['optionIds'], ['b']);
    expect(sent.single.containsKey('text'), isFalse);
  });

  testWidgets('text question sends the typed answer', (tester) async {
    final sent = <Map<String, Object?>>[];
    await _card(tester, question('text'), sent: sent);
    await tester.enterText(find.byType(EditableText), 'my answer');
    await tester.pump();
    await tester.tap(sendBtn());
    await tester.pump();
    expect(sent.single['choice'], 'answer');
    expect(sent.single['text'], 'my answer');
  });

  testWidgets('a secret question obscures its field', (tester) async {
    await _card(tester, question('text', secret: true));
    expect(tester.widget<EditableText>(find.byType(EditableText)).obscureText, isTrue);
  });

  testWidgets('select kinds send free text and block a bare option number', (tester) async {
    final sent = <Map<String, Object?>>[];
    const numbered = [
      {'id': '0', 'label': 'Yes'},
      {'id': '1', 'label': 'No'},
    ];
    await _card(tester, question('single_select', options: numbered), sent: sent);
    await tester.enterText(find.byType(EditableText), 'maybe');
    await tester.pump();
    await tester.tap(sendBtn());
    await tester.pump();
    expect(sent.single['text'], 'maybe');
    sent.clear();
    for (final typed in ['1', ' 1', '1.0', '0x1']) {
      await tester.enterText(find.byType(EditableText), typed);
      await tester.pump();
      expect(find.text('Pick that option instead of typing its number.'), findsOneWidget, reason: typed);
      expect(tester.widget<CarbonButton>(sendBtn()).onPressed, isNull, reason: typed);
    }
    await tester.enterText(find.byType(EditableText), '2');
    await tester.pump();
    expect(find.text('Pick that option instead of typing its number.'), findsNothing);
    expect(sent, isEmpty);
  });

  testWidgets('the number of an option cut from the card is blocked too', (tester) async {
    final sent = <Map<String, Object?>>[];
    const numbered = [
      {'id': '0', 'label': 'Yes'},
      {'id': '1', 'label': 'No'},
    ];
    await _card(tester, question('multi_select', options: numbered, more: 1), sent: sent);
    for (final typed in ['2', '+0x1']) {
      await tester.enterText(find.byType(EditableText), typed);
      await tester.pump();
      final blocked = typed == '2';
      expect(
        find.text('Pick that option instead of typing its number.'),
        blocked ? findsOneWidget : findsNothing,
        reason: typed,
      );
    }
    await tester.enterText(find.byType(EditableText), '3');
    await tester.pump();
    await tester.tap(sendBtn().last);
    await tester.pump();
    expect(sent.single['text'], '3');
  });

  testWidgets('a question card uses no Material widgets', (tester) async {
    await _card(tester, question('multi_select', options: pgOptions, secret: true));
    expect(find.byType(InkWell), findsNothing);
    expect(find.byType(Checkbox), findsNothing);
    expect(find.byType(ElevatedButton), findsNothing);
  });

  testWidgets('more options show the more line', (tester) async {
    await _card(tester, question('single_select', options: pgOptions, more: 3));
    expect(find.text('And 3 more options in its terminal.'), findsOneWidget);
  });

  testWidgets('a question without a worker has no terminal button', (tester) async {
    await _card(tester, question('text', workerId: null));
    expect(find.text('Open its terminal'), findsNothing);
  });

  group('worker_failed', () {
    Map<String, Object?> failed({Map<String, Object?> detail = const {}}) =>
        _ny('worker_failed', detail: detail);

    for (final phone in [false, true]) {
      testWidgets('sign_in card (${phone ? 'phone' : 'desktop'})', (tester) async {
        final sent = <Map<String, Object?>>[];
        await _card(
          tester,
          failed(detail: {'agent': 'Claude Code', 'reason': 'sign_in', 'message': 'm' * 300}),
          sent: sent,
          size: phone ? const Size(390, 844) : const Size(1000, 800),
        );
        expect(find.text("Claude Code can't sign in"), findsOneWidget);
        expect(
          find.textContaining('Sign in to Claude Code on your computer, then press Retry.'),
          findsOneWidget,
        );
        final mono = tester.widget<Text>(find.text('${'m' * 200}\u2026'));
        final ty = CarbonTheme.of(tester.element(find.byType(LeadNeedsYouCard))).typography;
        expect(mono.style?.fontFamily, ty.code.fontFamily);
        expect(find.text('The orchestrator sends it nothing until you press Retry.'), findsOneWidget);
        expect(find.textContaining('Your other tasks keep working.'), findsNothing);
        expect(_buttons(tester), ['Retry', 'Open its terminal', 'Stop task']);
        expect(_kinds(tester), [
          CarbonButtonKind.primary,
          CarbonButtonKind.tertiary,
          CarbonButtonKind.dangerTertiary,
        ]);
        expect(find.byType(CarbonOverflowMenu), findsNothing);
        expect(
          tester.getTopLeft(find.byType(CarbonButton).first).dx,
          tester.getTopLeft(find.text("Claude Code can't sign in")).dx,
          reason: 'the group is left-aligned under the text',
        );
        await tester.tap(find.text('Retry'));
        await tester.pump();
        expect(sent.single['choice'], 'retry');
      });
    }

    testWidgets('an error card says the orchestrator may act, not that it is held', (tester) async {
      await _card(tester, failed(detail: {'agent': 'Codex', 'reason': 'unknown'}));
      expect(find.text('Codex keeps failing'), findsOneWidget);
      expect(find.text('The orchestrator may try again or hand the task to a fresh agent.'), findsOneWidget);
      expect(find.text('The orchestrator sends it nothing until you press Retry.'), findsNothing);
    });

    testWidgets('without detail the title is generic and no mono line shows', (tester) async {
      await _card(tester, failed());
      expect(find.text('The agent keeps failing'), findsOneWidget);
      final code = CarbonTheme.of(tester.element(find.byType(LeadNeedsYouCard))).typography.code;
      expect(
        find.byWidgetPredicate((w) => w is Text && w.style?.fontFamily == code.fontFamily),
        findsNothing,
      );
    });

    testWidgets('uses no Material widgets', (tester) async {
      await _card(tester, failed());
      expect(find.byType(ElevatedButton), findsNothing);
      expect(find.byType(TextField), findsNothing);
      expect(find.byType(Icon), findsNothing);
    });
  });

  group('plain worker question', () {
    Map<String, Object?> plainQuestion({String? handed}) =>
        leadNeedsYouJson(
            id: 'q1',
            kind: 'worker_question',
            goalId: 't1-g2',
            handedReason: handed,
            plain: {
              'prompt': 'Keep the old data?',
              'recommended': 1,
              'options': [
                {
                  'label': 'Throw it away',
                  'answer': {'optionIds': ['a']},
                },
                {
                  'label': 'Keep it',
                  'detail': 'Safer',
                  'answer': {'optionIds': ['b']},
                },
              ],
            },
          )
          ..['workerId'] = 'w1'
          ..['question'] = {
            'questionId': 'qq1',
            'kind': 'single_select',
            'prompt': 'Run migration 0042 destructively?',
            'options': [
              {'id': 'a', 'label': 'Drop'},
              {'id': 'b', 'label': 'Preserve'},
            ],
          };

    for (final phone in [false, true]) {
      final size = phone ? const Size(390, 844) : const Size(1000, 800);
      final at = phone ? 'phone' : 'desktop';

      testWidgets('shows the prompt, one recommended option, sends the index ($at)', (tester) async {
        final sent = <Map<String, Object?>>[];
        await _card(tester, plainQuestion(), sent: sent, size: size);
        expect(find.text('The agent needs your choice'), findsOneWidget);
        expect(find.text('Keep the old data?'), findsOneWidget);
        expect(find.text('Throw it away'), findsOneWidget);
        expect(find.text('Keep it (recommended)'), findsOneWidget);
        expect(find.textContaining('(recommended)'), findsOneWidget);
        expect(find.text('Safer'), findsOneWidget);
        expect(find.text('Run migration 0042 destructively?'), findsNothing);
        await tester.tap(find.text('Throw it away'));
        await tester.pump();
        await tester.tap(find.byWidgetPredicate((w) => w is CarbonButton && w.label == 'Send'));
        await tester.pump();
        expect(sent.single['choice'], 'answer');
        expect(sent.single['plainOptionIndex'], 0);
        expect(sent.single.containsKey('optionIds'), isFalse);
        if (phone) {
          for (final t in tester.widgetList<CarbonClickableTile>(find.byType(CarbonClickableTile))) {
            expect(tester.getSize(find.byWidget(t)).height, greaterThanOrEqualTo(44));
          }
          final send = find.byWidgetPredicate((w) => w is CarbonButton && w.label == 'Send');
          expect(tester.getSize(send).height, greaterThanOrEqualTo(44));
        }
      });
    }

    testWidgets('typed words are sent as text', (tester) async {
      final sent = <Map<String, Object?>>[];
      await _card(tester, plainQuestion(), sent: sent);
      await tester.tap(find.text(kLeadSomethingElse));
      await tester.pump();
      await tester.enterText(find.byType(EditableText), 'Archive it first');
      await tester.pump();
      await tester.tap(find.byWidgetPredicate((w) => w is CarbonButton && w.label == 'Send'));
      await tester.pump();
      expect(sent.single['text'], 'Archive it first');
      expect(sent.single.containsKey('plainOptionIndex'), isFalse);
    });

    testWidgets("See the agent's question reveals the original and picking sends optionIds", (tester) async {
      final sent = <Map<String, Object?>>[];
      await _card(tester, plainQuestion(), sent: sent);
      await tester.tap(find.text("See the agent's question"));
      await tester.pump();
      expect(find.text("Hide the agent's question"), findsOneWidget);
      final prompt = tester.widget<Text>(find.text('Run migration 0042 destructively?'));
      final ty = CarbonTheme.of(tester.element(find.byType(LeadNeedsYouCard))).typography;
      expect(prompt.style?.fontFamily, ty.code.fontFamily);
      await tester.tap(find.text('Preserve'));
      await tester.pump();
      final send = find.byWidgetPredicate(
        (w) => w is CarbonButton && w.label == 'Send',
      );
      // The original's Send sits above the rewrite's, which is in the footer.
      await tester.ensureVisible(send.first);
      await tester.tap(send.first);
      await tester.pump();
      expect(sent.single['optionIds'], ['b']);
      expect(sent.single.containsKey('plainOptionIndex'), isFalse);
    });

    testWidgets('an orchestrator that passed shows the went-to-you line', (tester) async {
      await _card(tester, plainQuestion(handed: 'lead_passed'));
      expect(
        find.text("The orchestrator did not answer, so this is the agent's question as asked."),
        findsOneWidget,
      );
    });

    testWidgets('no line when the owner opened it', (tester) async {
      await _card(tester, plainQuestion(handed: 'user_opened'));
      expect(find.textContaining('The orchestrator did not answer'), findsNothing);
    });

    testWidgets('a row without plain renders the agent question', (tester) async {
      final item = plainQuestion()..remove('plain');
      await _card(tester, item);
      expect(find.text('The agent asks'), findsOneWidget);
      expect(find.text('Run migration 0042 destructively?'), findsOneWidget);
      expect(find.text("See the agent's question"), findsNothing);
    });
  });

  group('orchestrator question', () {
    Map<String, Object?> ask(int n, {String? taskId = 't1'}) => leadNeedsYouJson(
      id: 'lq1',
      kind: 'lead_question',
      taskId: taskId,
      ask: {
        'questions': [
          for (var i = 1; i <= n; i++)
            {
              'id': 'q$i',
              'text': 'Question text $i',
              'options': [
                {'id': 'a', 'label': 'Yes $i', 'recommended': i == 1},
                {'id': 'b', 'label': 'No $i'},
              ],
            },
        ],
      },
    );

    Finder btn(String l) => find.byWidgetPredicate((w) => w is CarbonButton && w.label == l);

    testWidgets('one question is preselected and sends the option', (tester) async {
      final sent = <Map<String, Object?>>[];
      await _card(tester, ask(1), sent: sent);
      expect(find.text('The orchestrator asks'), findsOneWidget);
      expect(find.text('Yes 1 (recommended)'), findsOneWidget);
      expect(find.textContaining('Your answer counts as your own words.'), findsOneWidget);
      expect(tester.widget<CarbonButton>(btn('Send')).onPressed, isNotNull);
      await tester.tap(btn('Send'));
      await tester.pump();
      expect(sent.single['choice'], 'answer');
      expect(sent.single['answers'], [
        {'questionId': 'q1', 'optionId': 'a'},
      ]);
    });

    testWidgets('typing sends the words', (tester) async {
      final sent = <Map<String, Object?>>[];
      await _card(tester, ask(1), sent: sent);
      await tester.tap(find.text(kLeadSomethingElse));
      await tester.pump();
      await tester.enterText(find.byType(EditableText), 'Something else');
      await tester.pump();
      await tester.tap(btn('Send'));
      await tester.pump();
      expect(sent.single['answers'], [
        {'questionId': 'q1', 'text': 'Something else'},
      ]);
    });

    testWidgets('three questions are a wizard with step dots and a review step', (tester) async {
      final sent = <Map<String, Object?>>[];
      await _card(tester, ask(3), sent: sent);
      expect(find.text('Question 1 of 3'), findsOneWidget);
      expect(find.text('Question text 1'), findsOneWidget);
      expect(find.text('Question text 2'), findsNothing);
      expect(btn('Send answers'), findsNothing);
      expect(tester.widget<CarbonButton>(btn('Next')).onPressed, isNotNull);

      await tester.tap(btn('Next'));
      await tester.pump();
      expect(find.text('Question 2 of 3'), findsOneWidget);
      expect(tester.widget<CarbonButton>(btn('Next')).onPressed, isNull);
      await tester.tap(find.text('No 2'));
      await tester.pump();
      await tester.tap(btn('Next'));
      await tester.pump();
      await tester.tap(find.text('Yes 3'));
      await tester.pump();
      await tester.tap(btn('Review answers'));
      await tester.pump();

      expect(find.text('Check your answers'), findsOneWidget);
      expect(find.text('Yes 1'), findsOneWidget);
      expect(find.text('No 2'), findsOneWidget);
      expect(find.text('Yes 3'), findsOneWidget);
      expect(sent, isEmpty);
      await tester.tap(btn('Send answers'));
      await tester.pump();
      expect(sent.single['answers'], [
        {'questionId': 'q1', 'optionId': 'a'},
        {'questionId': 'q2', 'optionId': 'b'},
        {'questionId': 'q3', 'optionId': 'a'},
      ]);
    });

    testWidgets('the header names the orchestrator without a task', (tester) async {
      await _card(tester, ask(1, taskId: null));
      expect(find.text('Needs you · the orchestrator'), findsOneWidget);
    });

    testWidgets('the header names the task when there is one', (tester) async {
      await _card(tester, ask(1));
      final title = tester
          .widget<LeadNeedsYouCard>(find.byType(LeadNeedsYouCard))
          .state
          .tasks
          .firstWhere((t) => t.id == 't1')
          .title;
      expect(find.text('Needs you · $title'), findsOneWidget);
      expect(find.text('Needs you · the orchestrator'), findsNothing);
    });
  });

  group('orchestrator unavailable', () {
    Map<String, Object?> unavailable(Map<String, Object?> detail) =>
        leadNeedsYouJson(id: 'lu1', kind: 'lead_unavailable', taskId: null, detail: detail);

    testWidgets('usage limit with a reset time', (tester) async {
      final at = DateTime(2026, 12, 12, 14, 5).millisecondsSinceEpoch;
      await _card(tester, unavailable({'reason': 'usage_limit', 'resetsAt': at}));
      expect(find.text('Orchestrator unavailable'), findsOneWidget);
      expect(
        find.textContaining(RegExp(r"^Back on its own at .*14:05, or wake it now\. Agents' reports wait for it\.$")),
        findsOneWidget,
      );
      expect(_buttons(tester), ['Wake the orchestrator']);
    });

    testWidgets('usage limit without a reset time', (tester) async {
      await _card(tester, unavailable({'reason': 'usage_limit'}));
      expect(find.text('Orchestrator unavailable'), findsOneWidget);
    });

    testWidgets('sign in names the tool', (tester) async {
      await _card(tester, unavailable({'reason': 'sign_in', 'tool': 'claude'}));
      expect(find.text("The orchestrator can't sign in"), findsOneWidget);
      expect(find.text('Sign in to claude on this computer, then wake the orchestrator.'), findsOneWidget);
    });

    testWidgets('an error shows its excerpt in the code style', (tester) async {
      final sent = <Map<String, Object?>>[];
      await _card(tester, unavailable({'reason': 'error', 'message': 'spawn failed'}), sent: sent);
      expect(find.text('The orchestrator keeps failing'), findsOneWidget);
      final text = tester.widget<Text>(find.text('spawn failed'));
      final ty = CarbonTheme.of(tester.element(find.byType(LeadNeedsYouCard))).typography;
      expect(text.style?.fontFamily, ty.code.fontFamily);
      await tester.tap(find.text('Wake the orchestrator'));
      await tester.pump();
      expect(sent.single['choice'], 'wake_lead');
    });

    testWidgets('while waking the primary is disabled', (tester) async {
      await _card(tester, unavailable({'reason': 'error', 'wokenAt': 5000}));
      expect(find.text('Wake the orchestrator'), findsNothing);
      final wake = tester.widget<CarbonButton>(
        find.byWidgetPredicate((w) => w is CarbonButton && w.label == 'Waking the orchestrator…'),
      );
      expect(wake.onPressed, isNull);
    });

    testWidgets('phone buttons are at least 44pt and full width', (tester) async {
      await _card(tester, unavailable({'reason': 'usage_limit'}), size: const Size(390, 844));
      for (final b in tester.widgetList<CarbonButton>(find.byType(CarbonButton))) {
        final size = tester.getSize(find.byWidget(b));
        expect(size.height, greaterThanOrEqualTo(44));
        expect(size.width, greaterThan(300));
      }
    });
  });

  // Last in the file: a loaded font stays loaded for every test after it.
  group('with the real font', () {
    setUpAll(loadCarbonFonts);

    for (final scale in [1.0, 2.0]) {
      testWidgets('no_proof fits a narrow phone at text scale $scale', (tester) async {
        tester.platformDispatcher.textScaleFactorTestValue = scale;
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        await _card(
          tester,
          _ny('no_proof', detail: {'blocker': 'No staging login. ' * 20}),
          size: const Size(320, 844),
        );
        expect(tester.takeException(), isNull);
        final card = tester.getRect(find.byType(LeadNeedsYouCard));
        var above = 0.0;
        for (final label in ['Keep waiting for proof', 'Accept without proof', 'Open its terminal']) {
          final text = find.text(label);
          final button = tester.getRect(find.ancestor(of: text, matching: find.byType(CarbonButton)));
          final ink = tester.getRect(text);
          expect(button.height, greaterThanOrEqualTo(44));
          expect(button.left, greaterThanOrEqualTo(card.left));
          expect(button.right, lessThanOrEqualTo(card.right));
          expect(button.top, greaterThanOrEqualTo(above));
          above = button.bottom;
          expect(ink.left, greaterThanOrEqualTo(button.left));
          expect(ink.right, lessThanOrEqualTo(button.right));
          expect(ink.top, greaterThanOrEqualTo(button.top));
          expect(ink.bottom, lessThanOrEqualTo(button.bottom));
          final paragraph = tester.renderObject<RenderParagraph>(
            find.descendant(of: text, matching: find.byType(RichText)),
          );
          expect(paragraph.didExceedMaxLines, isFalse, reason: '$label is cut');
        }
      });
    }
  });
}
