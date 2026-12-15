import 'dart:async';

import 'package:antgrid/design/ab_carbon.dart';
import 'package:antgrid/lead/lead_strings.dart';
import 'package:antgrid/lead/lead_ui_api.dart';
import 'package:antgrid/models/git_sync_state.dart';
import 'package:antgrid/models/lead_state.dart';
import 'package:antgrid/providers/now_ticker.dart';
import 'package:antgrid/widgets/lead/lead_glyph.dart';
import 'package:antgrid/widgets/lead/lead_task_card_row.dart';
import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../helpers/toast_host.dart';
import '../../lead/lead_fixtures.dart';

final _now = DateTime(2026, 12, 12, 11, 2);

Future<void> _pump(
  WidgetTester tester,
  Widget child, {
  LeadStateModel? state,
  Map<String, LeadTaskDetailModel?>? details,
  List<Map<String, Object?>>? sent,
  LeadOutcome Function(Map<String, Object?>)? reply,
  bool phone = false,
  LeadBaseGit? baseGit,
  VoidCallback? push,
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = phone ? const Size(390, 844) : const Size(1280, 800);
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        ...leadTestOverrides(
          state: state,
          details: details,
          sentLog: sent,
          reply: reply,
          baseGit: baseGit,
          push: push,
        ),
        nowMinuteProvider.overrideWith((ref) => Stream.value(_now)),
      ],
      child: MaterialApp(
        builder: appToastHostBuilder,
        home: AbCarbonScope(
          density: phone ? CarbonDensity.touch : CarbonDensity.compact,
          child: Scaffold(
            body: SingleChildScrollView(child: Center(child: child)),
          ),
        ),
      ),
    ),
  );
  await tester.pump();
  await tester.pump();
}

LeadTaskModel _task(LeadStateModel s, String id) =>
    s.tasks.firstWhere((t) => t.id == id);

Widget _row(
  LeadStateModel s,
  LeadTaskModel t,
  LeadTaskRowKind kind, {
  void Function(String)? onOpen,
}) => SizedBox(
  width: 600,
  child: LeadTaskCardRow(
    task: t,
    kind: kind,
    state: s,
    onOpenTask: onOpen ?? (_) {},
    onReply: (_) {},
  ),
);

LeadTaskDetailModel _detail() =>
    LeadTaskDetailModel.fromJson(Map<String, dynamic>.from(leadDetailJson()))!;

/// A finished task with a merge goal and two areas.
LeadStateModel _doneState({
  Map<String, Object?>? integration,
  bool unmerged = false,
}) =>
    leadStateFixture(
  tasks: [
    leadTaskJson(
      'tx',
      title: 'Rate limit on relay hello',
      state: 'done',
      areas: const ['relay', 'app'],
      n: 4,
      m: 4,
      goals: [
        leadGoalJson('g1', state: 'done'),
        leadGoalJson('g2', state: 'done', proofKind: 'merge'),
      ],
      finishedAt: leadAt(11, 2),
      unmerged: unmerged,
      integration:
          integration ??
          const {
            'state': 'merged',
            'mergedSha': 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa',
            'base': 'development',
          },
    ),
  ],
);

Widget _done(
  LeadStateModel s, {
  void Function(String)? onOpen,
  Future<void> Function(String)? onClose,
  Future<void> Function(String)? onMerge,
}) => SizedBox(
  width: 600,
  child: LeadDoneCard(
    task: s.tasks.single,
    state: s,
    onOpenTask: onOpen ?? (_) {},
    onClose: onClose ?? (_) async {},
    onMerge: onMerge,
  ),
);

LeadBaseGit _git({
  String branch = 'development',
  int ahead = 0,
  bool hasUpstream = true,
  bool hasRemote = true,
  GitSyncOp? syncing,
}) => (
  sync: GitSyncState(
    branch: branch,
    ahead: ahead,
    hasUpstream: hasUpstream,
    hasRemote: hasRemote,
  ),
  syncing: syncing,
  committing: false,
);

Finder _btn(String label) =>
    find.byWidgetPredicate((w) => w is CarbonButton && w.label == label);

void main() {
  testWidgets('card puts title and n of m on one line and Now below', (
    tester,
  ) async {
    final s = leadStateFixture();
    await _pump(
      tester,
      _row(s, _task(s, 't2'), LeadTaskRowKind.card),
      state: s,
    );
    final title = tester.getCenter(find.text('Dark mode tokens'));
    final count = tester.getCenter(find.text('1 of 3'));
    expect((title.dy - count.dy).abs(), lessThan(4));
    final now = find.text('Now: replacing colours… · 1 min ago');
    expect(now, findsOneWidget);
    expect(tester.getTopLeft(now).dy, greaterThan(title.dy));
  });

  testWidgets('needs-you card shows the approval question', (tester) async {
    final s = leadStateFixture();
    await _pump(
      tester,
      _row(s, _task(s, 't1'), LeadTaskRowKind.card),
      state: s,
    );
    expect(find.text('Needs you: Run a database migration?'), findsOneWidget);
  });

  testWidgets('queued card names its dependency', (tester) async {
    final s = leadStateFixture();
    await _pump(
      tester,
      _row(s, _task(s, 't4'), LeadTaskRowKind.card),
      state: s,
    );
    expect(
      find.text('Queued · Starts when Dark mode tokens finishes'),
      findsOneWidget,
    );
  });

  testWidgets('card note appears for a later message bound to the task', (
    tester,
  ) async {
    final s = leadStateFixture(
      tasks: leadStoryTasks(),
      userMessages: [
        leadUserMessageJson('m-t2', taskId: 't2'),
        leadUserMessageJson(
          'm-later',
          taskId: 't2',
          preview: 'put the toggle under Network',
          at: leadAt(11, 50),
        ),
      ],
    );
    await _pump(
      tester,
      _row(s, _task(s, 't2'), LeadTaskRowKind.card),
      state: s,
    );
    expect(
      find.text('+ from you · 11:50 · put the toggle under Network'),
      findsOneWidget,
    );
  });

  testWidgets('no card note when only the first message is bound', (
    tester,
  ) async {
    final s = leadStateFixture();
    await _pump(
      tester,
      _row(s, _task(s, 't2'), LeadTaskRowKind.card),
      state: s,
    );
    expect(find.textContaining('+ from you'), findsNothing);
  });

  testWidgets('folded done row is one line', (tester) async {
    final s = leadStateFixture();
    await _pump(
      tester,
      _row(s, _task(s, 't5'), LeadTaskRowKind.folded),
      state: s,
    );
    final h = tester.getSize(find.byType(LeadTaskCardRow)).height;
    expect(h, lessThanOrEqualTo(32 + 1));
    expect(find.textContaining('· Done · 5 risks listed'), findsOneWidget);
    expect(find.text('11:02'), findsOneWidget);
  });

  testWidgets('an unknown state renders as working', (tester) async {
    final s = leadStateFixture(
      tasks: [leadTaskJson('tu', title: 'Odd one', state: 'from_the_future')],
    );
    await _pump(
      tester,
      _row(s, s.tasks.single, LeadTaskRowKind.card),
      state: s,
    );
    expect(find.text('Working'), findsOneWidget);
    final dot = find.descendant(
      of: find.byType(LeadGlyph),
      matching: find.byWidgetPredicate(
        (w) =>
            w is DecoratedBox &&
            w.decoration is BoxDecoration &&
            (w.decoration as BoxDecoration).shape == BoxShape.circle &&
            (w.decoration as BoxDecoration).color != null,
      ),
    );
    final colors = CarbonTheme.of(tester.element(dot)).colors;
    expect(
      (tester.widget<DecoratedBox>(dot).decoration as BoxDecoration).color,
      colors.supportInfo,
    );
  });

  testWidgets('tapping the card calls onOpenTask with its id', (tester) async {
    final s = leadStateFixture();
    final opened = <String>[];
    await _pump(
      tester,
      _row(s, _task(s, 't2'), LeadTaskRowKind.card, onOpen: opened.add),
      state: s,
    );
    await tester.tap(find.text('Now: replacing colours… · 1 min ago'));
    await tester.pump();
    expect(opened, ['t2']);
  });

  testWidgets('phone folded row is at least 44 tall', (tester) async {
    final s = leadStateFixture();
    await _pump(
      tester,
      _row(s, _task(s, 't5'), LeadTaskRowKind.folded),
      state: s,
      phone: true,
    );
    expect(
      tester.getSize(find.byType(LeadTaskCardRow)).height,
      greaterThanOrEqualTo(44),
    );
  });

  testWidgets('done card header names the base and goals', (tester) async {
    final s = _doneState();
    await _pump(tester, _done(s), state: s);
    expect(
      find.text(
        "Rate limit on relay hello is done: all 4 goals passed, it's merged "
        'into development, and tests pass after the merge.',
      ),
      findsOneWidget,
    );
    expect(find.text('Lead · 11:02'), findsOneWidget);
  });

  testWidgets('done card final check lines come from the task detail', (
    tester,
  ) async {
    final s = _doneState();
    await _pump(tester, _done(s), state: s, details: {'tx': _detail()});
    expect(find.text('bun test tests pass'), findsOneWidget);
    expect(find.text('at a41d7e0'), findsOneWidget);
    expect(
      find.textContaining('Tests pass on development after the merge'),
      findsOneWidget,
    );
  });

  testWidgets('done card shows no final check while the detail loads', (
    tester,
  ) async {
    final s = _doneState();
    await _pump(
      tester,
      ProviderScope(
        overrides: [
          focusedLeadTaskDetailProvider.overrideWith(
            (ref, id) => const AsyncLoading(),
          ),
        ],
        child: _done(s),
      ),
      state: s,
    );
    expect(find.text('bun test tests pass'), findsNothing);
    expect(find.text('at a41d7e0'), findsNothing);
    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(find.byType(CarbonLoading), findsNothing);
    expect(find.byType(CarbonSpinner), findsNothing);
  });

  testWidgets("done card Changed line lists the task's areas", (tester) async {
    final s = _doneState();
    await _pump(tester, _done(s), state: s);
    expect(find.text('Changed: relay · app'), findsOneWidget);
  });

  testWidgets('done card Review is left of Close task', (tester) async {
    final s = _doneState();
    await _pump(tester, _done(s), state: s);
    Finder button(String label) => find.byWidgetPredicate(
      (w) => w is CarbonButton && w.label == label,
    );
    expect(
      tester.getTopLeft(button('Review')).dx,
      lessThan(tester.getTopLeft(button('Close task')).dx),
    );
  });

  testWidgets('done card shows what closing cleans up', (tester) async {
    final s = _doneState();
    await _pump(
      tester,
      _done(s),
      state: s,
      reply: (a) => a['kind'] == 'close_preview'
          ? const LeadOk({'removable': 2, 'kept': []})
          : const LeadOk({}),
    );
    expect(
      find.text('Cleans up 2 copies. Unmerged work is kept.'),
      findsOneWidget,
    );
  });

  testWidgets('an unmerged done task offers Merge into its base', (
    tester,
  ) async {
    final s = _doneState(
      unmerged: true,
      integration: const {'state': 'refused', 'base': 'development'},
    );
    final merged = <String>[];
    await _pump(
      tester,
      _done(s, onMerge: (id) async => merged.add(id)),
      state: s,
    );
    final button = find.byWidgetPredicate(
      (w) => w is CarbonButton && w.label == 'Merge into development',
    );
    expect(button, findsOneWidget);
    await tester.tap(button);
    await tester.pump();
    expect(merged, ['tx']);
  });

  testWidgets('a merged or non-merging done task has no Merge button', (
    tester,
  ) async {
    final s = _doneState();
    await _pump(tester, _done(s, onMerge: (_) async {}), state: s);
    expect(
      find.byWidgetPredicate(
        (w) => w is CarbonButton && (w.label ?? '').startsWith('Merge'),
      ),
      findsNothing,
    );
  });

  testWidgets('Merge is disabled while it runs', (tester) async {
    final s = _doneState(
      unmerged: true,
      integration: const {'state': 'refused', 'base': 'development'},
    );
    final gate = Completer<void>();
    var calls = 0;
    await _pump(
      tester,
      _done(
        s,
        onMerge: (_) {
          calls++;
          return gate.future;
        },
      ),
      state: s,
    );
    await tester.tap(find.text('Merge into development'));
    await tester.pump();
    expect(find.text(kLeadMerging), findsOneWidget);
    await tester.tap(find.text(kLeadMerging), warnIfMissed: false);
    await tester.pump();
    expect(calls, 1);
    gate.complete();
    await tester.pump();
    await tester.pump();
    expect(find.text('Merge into development'), findsOneWidget);
  });

  testWidgets('Close task passes the task id to onClose', (tester) async {
    final s = _doneState();
    final closed = <String>[];
    await _pump(
      tester,
      _done(s, onClose: (id) async => closed.add(id)),
      state: s,
    );
    await tester.tap(
      find.byWidgetPredicate((w) => w is CarbonButton && w.label == 'Close task'),
    );
    await tester.pump();
    expect(closed, ['tx']);
  });

  testWidgets('merged without git state says merged locally and has no Push', (
    tester,
  ) async {
    final s = _doneState();
    await _pump(tester, _done(s), state: s);
    expect(
      find.text('Merged locally into development \u00b7 not pushed'),
      findsOneWidget,
    );
    expect(_btn('Push'), findsNothing);
  });

  testWidgets('Push fires the callback once on the base branch', (
    tester,
  ) async {
    final s = _doneState();
    var pushed = 0;
    await _pump(
      tester,
      _done(s),
      state: s,
      baseGit: _git(ahead: 2),
      push: () => pushed++,
    );
    await tester.tap(_btn('Push'));
    await tester.pump();
    expect(pushed, 1);
    expect(
      tester.getTopLeft(_btn('Push')).dx,
      lessThan(tester.getTopLeft(_btn('Review')).dx),
    );
  });

  testWidgets('another checked-out branch shows the line but no button', (
    tester,
  ) async {
    final s = _doneState();
    await _pump(
      tester,
      _done(s),
      state: s,
      baseGit: _git(branch: 'feature', ahead: 2),
      push: () {},
    );
    expect(
      find.text('Merged locally into development \u00b7 not pushed'),
      findsOneWidget,
    );
    expect(_btn('Push'), findsNothing);
    expect(_btn('Publish branch'), findsNothing);
  });

  testWidgets('no upstream offers Publish branch', (tester) async {
    final s = _doneState();
    await _pump(
      tester,
      _done(s),
      state: s,
      baseGit: _git(hasUpstream: false),
      push: () {},
    );
    expect(_btn('Publish branch'), findsOneWidget);
  });

  testWidgets('level with upstream says pushed and has no button', (
    tester,
  ) async {
    final s = _doneState();
    await _pump(tester, _done(s), state: s, baseGit: _git(), push: () {});
    expect(find.text('Merged into development \u00b7 pushed'), findsOneWidget);
    expect(_btn('Push'), findsNothing);
  });

  testWidgets('a push in flight disables the button and says Pushing', (
    tester,
  ) async {
    final s = _doneState();
    await _pump(
      tester,
      _done(s),
      state: s,
      baseGit: _git(ahead: 2, syncing: GitSyncOp.push),
      push: () {},
    );
    final b = tester.widget<CarbonButton>(_btn('Pushing\u2026'));
    expect(b.onPressed, isNull);
  });

  testWidgets('a refused or absent merge shows neither line', (tester) async {
    for (final integration in <Map<String, Object?>?>[
      {'state': 'refused', 'base': 'development'},
      null,
    ]) {
      final s = integration == null
          ? leadStateFixture(
              tasks: [
                leadTaskJson(
                  'tx',
                  state: 'done',
                  goals: [leadGoalJson('g1', state: 'done')],
                  finishedAt: leadAt(11, 2),
                ),
              ],
            )
          : _doneState(integration: integration);
      await _pump(
        tester,
        _done(s),
        state: s,
        baseGit: _git(ahead: 2),
        push: () {},
      );
      expect(find.textContaining('not pushed'), findsNothing);
      expect(find.textContaining('\u00b7 pushed'), findsNothing);
      expect(_btn('Push'), findsNothing);
    }
  });

  testWidgets('a needs-you task whose only item is a question is titled by it', (
    tester,
  ) async {
    final s = leadStateFixture(
      tasks: [
        leadTaskJson('tq', state: 'needs_you', needsYouIds: const ['q1']),
      ],
      approvals: const [],
      needsYou: [
        leadNeedsYouJson(id: 'q1', taskId: 'tq', kind: 'worker_question'),
      ],
    );
    await _pump(
      tester,
      _row(s, _task(s, 'tq'), LeadTaskRowKind.card),
      state: s,
    );
    expect(find.textContaining('Question from the agent'), findsOneWidget);
  });

  testWidgets('a failed worker titles its task row', (tester) async {
    final s = leadStateFixture(
      tasks: [
        leadTaskJson('tf', state: 'needs_you', needsYouIds: const ['f1']),
      ],
      approvals: const [],
      needsYou: [
        leadNeedsYouJson(
          id: 'f1',
          taskId: 'tf',
          kind: 'worker_failed',
          detail: {'agent': 'Claude Code', 'reason': 'sign_in'},
        ),
      ],
    );
    await _pump(
      tester,
      _row(s, _task(s, 'tf'), LeadTaskRowKind.card),
      state: s,
    );
    expect(find.textContaining("Claude Code can't sign in"), findsOneWidget);
  });

  LeadStateModel needsYouState(Map<String, Object?> item) => leadStateFixture(
    tasks: [
      leadTaskJson('tq', state: 'needs_you', needsYouIds: [item['id']! as String]),
    ],
    approvals: const [],
    needsYou: [item],
  );

  testWidgets('a plain-terms question titles its row A choice for you', (
    tester,
  ) async {
    final s = needsYouState(
      leadNeedsYouJson(
        id: 'q1',
        taskId: 'tq',
        kind: 'worker_question',
        plain: leadPlainQuestionJson(),
      ),
    );
    await _pump(
      tester,
      _row(s, _task(s, 'tq'), LeadTaskRowKind.card),
      state: s,
    );
    expect(find.text('Needs you: A choice for you'), findsOneWidget);
  });

  testWidgets("a question from the lead titles its row", (tester) async {
    final s = needsYouState(
      leadNeedsYouJson(
        id: 'q1',
        taskId: 'tq',
        kind: 'lead_question',
        ask: leadAskJson(),
      ),
    );
    await _pump(
      tester,
      _row(s, _task(s, 'tq'), LeadTaskRowKind.card),
      state: s,
    );
    expect(find.text('Needs you: Question from the lead'), findsOneWidget);
  });

  testWidgets('a research task says so in its subtitle', (tester) async {
    final s = leadStateFixture(
      tasks: [leadTaskJson('tr', research: true)],
    );
    await _pump(
      tester,
      _row(s, _task(s, 'tr'), LeadTaskRowKind.card),
      state: s,
    );
    expect(find.text('Research · Working'), findsOneWidget);
  });

  testWidgets('a task with no research flag has no Research label', (
    tester,
  ) async {
    final s = leadStateFixture();
    await _pump(
      tester,
      _row(s, _task(s, 't2'), LeadTaskRowKind.card),
      state: s,
    );
    expect(find.textContaining('Research'), findsNothing);
  });

  testWidgets('a working task with a wake shows the wake line under Now', (
    tester,
  ) async {
    final s = leadStateFixture(
      tasks: [
        leadTaskJson(
          'tw',
          now: {'text': 'waiting on CI', 'at': leadAt(11, 1), 'by': 'worker'},
          wake: leadWakeJson(dueAt: leadAt(14, 0)),
        ),
      ],
    );
    await _pump(
      tester,
      _row(s, _task(s, 'tw'), LeadTaskRowKind.card),
      state: s,
    );
    final now = find.text('Now: waiting on CI · 1 min ago');
    final wake = find.text('Lead checks back at 14:00');
    expect(wake, findsOneWidget);
    expect(
      tester.getTopLeft(wake).dy,
      greaterThan(tester.getTopLeft(now).dy),
    );
  });

  testWidgets('a wake on another day keeps its day', (tester) async {
    final s = leadStateFixture(
      tasks: [
        leadTaskJson(
          'tw',
          wake: leadWakeJson(
            dueAt: DateTime(2026, 12, 13, 9, 30).millisecondsSinceEpoch,
          ),
        ),
      ],
    );
    await _pump(
      tester,
      _row(s, _task(s, 'tw'), LeadTaskRowKind.card),
      state: s,
    );
    expect(find.text('Lead checks back at Dec 13 09:30'), findsOneWidget);
  });

  testWidgets('a paused task shows no wake line', (tester) async {
    final s = leadStateFixture(
      tasks: [
        leadTaskJson('tw', state: 'paused', wake: leadWakeJson()),
      ],
    );
    await _pump(
      tester,
      _row(s, _task(s, 'tw'), LeadTaskRowKind.card),
      state: s,
    );
    expect(find.textContaining('Lead checks back'), findsNothing);
  });

  for (final phone in [false, true]) {
    testWidgets(
      '${phone ? 'phone' : 'desktop'}: a held question shows who reads it',
      (tester) async {
        final s = leadStateFixture(
          tasks: [
            leadTaskJson(
              'th',
              questionWithLead: {'id': 'q1', 'since': leadAt(11, 0)},
              now: {'text': 'x', 'at': leadAt(11, 1), 'by': 'worker'},
            ),
          ],
        );
        await _pump(
          tester,
          _row(s, _task(s, 'th'), LeadTaskRowKind.card),
          state: s,
          phone: phone,
        );
        expect(
          find.text('The agent asked a question · the lead is reading it'),
          findsOneWidget,
        );
        expect(find.text('Working'), findsNothing);
      },
    );
  }

  testWidgets('a task with no held question keeps its Now line', (tester) async {
    final s = leadStateFixture(
      tasks: [
        leadTaskJson(
          'tn',
          now: {'text': 'reading', 'at': leadAt(11, 1), 'by': 'worker'},
        ),
      ],
    );
    await _pump(
      tester,
      _row(s, _task(s, 'tn'), LeadTaskRowKind.card),
      state: s,
    );
    expect(find.text('Now: reading · 1 min ago'), findsOneWidget);
  });

  testWidgets('a merge into a landing says Landed and offers no Push', (
    tester,
  ) async {
    final s = leadStateFixture(
      tasks: [
        leadTaskJson(
          'tx',
          title: 'Settings toggle',
          state: 'done',
          goals: [
            leadGoalJson('g1', state: 'done'),
            leadGoalJson('g2', state: 'done', proofKind: 'merge'),
          ],
          finishedAt: leadAt(11, 2),
          landingId: 'l1',
          integration: const {
            'state': 'merged',
            'mergedSha': 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa',
            'base': 'feat/settings',
          },
        ),
      ],
      landings: [leadLandingJson('l1', landedCount: 1)],
    );
    await _pump(
      tester,
      _done(s),
      state: s,
      baseGit: _git(branch: 'feat/settings', ahead: 2),
      push: () {},
    );
    expect(find.text('Landed on feat/settings · not pushed'), findsOneWidget);
    expect(_btn('Push'), findsNothing);
    expect(_btn('Publish branch'), findsNothing);
    expect(find.textContaining('Merged locally'), findsNothing);
  });
}
