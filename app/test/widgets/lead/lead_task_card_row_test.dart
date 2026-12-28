import 'dart:async';

import 'package:antgrid/design/ab_carbon.dart';
import 'package:antgrid/lead/lead_strings.dart';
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

  testWidgets('an answered row says Answered and offers Read', (tester) async {
    final handle = tester.ensureSemantics();
    final s = leadStateFixture(
      tasks: [
        leadTaskJson('a', state: 'done', noBranch: true, answeredAt: 5, n: 1),
      ],
    );
    final opened = <String>[];
    await _pump(
      tester,
      _row(s, _task(s, 'a'), LeadTaskRowKind.ready, onOpen: opened.add),
      state: s,
    );
    expect(find.text('Answered'), findsOneWidget);
    expect(find.text('Review'), findsNothing);
    expect(find.bySemanticsLabel(RegExp('Ready for review')), findsNothing);
    await tester.tap(find.text('Read'));
    expect(opened, ['a']);
    handle.dispose();
  });

  testWidgets('needs-you card shows the approval question', (tester) async {
    final s = leadStateFixture();
    await _pump(
      tester,
      _row(s, _task(s, 't1'), LeadTaskRowKind.card),
      state: s,
    );
    expect(find.text('Needs you: $kLeadApprovalDefaultQuestion'), findsOneWidget);
  });

  testWidgets('queued card says which task it waits on', (tester) async {
    final s = leadStateFixture();
    await _pump(
      tester,
      _row(s, _task(s, 't4'), LeadTaskRowKind.card),
      state: s,
    );
    expect(
      find.text('Waits on Dark mode tokens'),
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

  LeadStateModel finished(Map<String, Object?> patch) => leadStateFixture(
    tasks: [
      {
        ...leadTaskJson(
          'tr',
          title: 'Fix login timeout',
          state: 'done',
          n: 3,
          m: 3,
          finishedAt: leadAt(9, 12),
        ),
        ...patch,
      },
    ],
  );

  testWidgets('a ready row says what was done, offers Review and names the day', (
    tester,
  ) async {
    final s = finished({
      'pr': {'url': 'https://github.com/o/r/pull/7', 'at': 1},
      'closesAt': leadAt(20, 0),
    });
    final opened = <String>[];
    await _pump(
      tester,
      _row(s, s.tasks.single, LeadTaskRowKind.ready, onOpen: opened.add),
      state: s,
    );
    final title = tester.widget<Text>(find.text('Fix login timeout'));
    final colors = CarbonTheme.of(
      tester.element(find.byType(LeadGlyph)),
    ).colors;
    expect(title.style?.color, colors.textPrimary);
    expect(
      tester.widget<CarbonIcon>(
        find.descendant(
          of: find.byType(LeadGlyph),
          matching: find.byType(CarbonIcon),
        ),
      ),
      isA<CarbonIcon>()
          .having((i) => i.icon, 'icon', CarbonIcons.checkmarkFilled)
          .having((i) => i.color, 'color', colors.supportSuccess),
    );
    expect(
      find.text(
        '3 of 3 goals done · PR opened · Marked done automatically after today',
      ),
      findsOneWidget,
    );
    expect(find.text('Today'), findsOneWidget);
    await tester.tap(find.widgetWithText(CarbonLink, 'Review'));
    expect(opened, ['tr']);
  });

  testWidgets('a ready row marked done on a later day does not say so', (
    tester,
  ) async {
    final s = finished({
      'finishedAt': DateTime(2025, 12, 22, 9).millisecondsSinceEpoch,
      'closesAt': DateTime(2026, 12, 13, 0, 5).millisecondsSinceEpoch,
    });
    await _pump(
      tester,
      _row(s, s.tasks.single, LeadTaskRowKind.ready),
      state: s,
    );
    expect(find.text('3 of 3 goals done'), findsOneWidget);
    expect(find.text('Dec 22, 2025'), findsOneWidget);
  });

  testWidgets('phone: the whole ready row is the target, with no Review link', (
    tester,
  ) async {
    final s = finished(const {});
    final opened = <String>[];
    await _pump(
      tester,
      _row(s, s.tasks.single, LeadTaskRowKind.ready, onOpen: opened.add),
      state: s,
      phone: true,
    );
    expect(find.text('Review'), findsNothing);
    final row = find.byType(LeadTaskCardRow);
    expect(tester.getSize(row).height, greaterThanOrEqualTo(44));
    await tester.tapAt(tester.getBottomRight(row) - const Offset(4, 4));
    expect(opened, ['tr']);
    expect(
      find.bySemanticsLabel(
        'Fix login timeout, Ready for review, 3 of 3 goals done, Today',
      ),
      findsOneWidget,
    );
  });

  for (final phone in [false, true]) {
    testWidgets(
      '${phone ? 'phone' : 'desktop'}: a cancelled row is a grey cross and a day',
      (tester) async {
        final s = finished({
          'state': 'cancelled',
          'finishedAt': DateTime(2026, 12, 10, 9).millisecondsSinceEpoch,
        });
        await _pump(
          tester,
          _row(s, s.tasks.single, LeadTaskRowKind.cancelled),
          state: s,
          phone: phone,
        );
        expect(
          find.text(phone ? 'Dec 10' : 'Cancelled Dec 10'),
          findsOneWidget,
        );
        expect(
          find.bySemanticsLabel('Fix login timeout, Cancelled Dec 10'),
          findsOneWidget,
        );
        expect(
          tester.widget<CarbonIcon>(find.byType(CarbonIcon)).icon,
          CarbonIcons.close,
        );
        expect(
          tester.getSize(find.byType(LeadTaskCardRow)).height,
          phone ? greaterThanOrEqualTo(44) : 32,
        );
      },
    );
  }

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

  testWidgets("a question from the orchestrator titles its row", (tester) async {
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
    expect(find.text('Needs you: Question from the orchestrator'), findsOneWidget);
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
    final wake = find.text('Orchestrator checks back at 14:00');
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
    expect(find.text('Orchestrator checks back at Dec 13 09:30'), findsOneWidget);
  });

  testWidgets('a paused task keeps its wake line', (tester) async {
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
    expect(find.textContaining('Orchestrator checks back'), findsOneWidget);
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
          find.text('The agent asked a question · the orchestrator is reading it'),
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
}
