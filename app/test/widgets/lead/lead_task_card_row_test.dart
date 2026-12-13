import 'package:antgrid/design/ab_carbon.dart';
import 'package:antgrid/lead/lead_ui_api.dart';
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
LeadStateModel _doneState() => leadStateFixture(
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
    ),
  ],
);

Widget _done(
  LeadStateModel s, {
  void Function(String)? onOpen,
  Future<void> Function(String)? onClose,
}) => SizedBox(
  width: 600,
  child: LeadDoneCard(
    task: s.tasks.single,
    state: s,
    onOpenTask: onOpen ?? (_) {},
    onClose: onClose ?? (_) async {},
  ),
);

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
}
