// The answer on the two pages that show it, through the real Tasks tab and the
// real provider: only the bridge's replies are made up.
import 'dart:async';
import 'dart:ui' show Tristate;

import 'package:antgrid/lead/lead_strings.dart';
import 'package:antgrid/lead/lead_tasks_tab.dart';
import 'package:antgrid/lead/lead_ui_api.dart';
import 'package:antgrid/models/lead_state.dart';
import 'package:antgrid/widgets/lead/lead_answer_section.dart';
import 'package:antgrid/widgets/transcript/markdown_body.dart';
import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../helpers/carbon_fonts.dart';
import '../../lead/lead_fixtures.dart';
import 'lead_tasks_tab_harness.dart';

const _proof = 'the login limit is 5 per minute';
const _goal = 'Rate-limit relay hello per IP';
const _second = 'And signup?';
const _secondProof = 'signup allows 10 an hour';
const _five = 'Five tries per minute.';

/// A `get_answer` reply with one answer for each goal id and title.
LeadOk _kept(
  List<(List<(String, String)>, String)> answers, {
  bool olderDropped = false,
  bool endCut = false,
}) => LeadOk({
  'answers': [
    for (final (goals, text) in answers)
      <String, dynamic>{
        'goals': [
          for (final (id, title) in goals)
            <String, dynamic>{'id': id, 'title': title},
        ],
        'text': text,
        if (endCut) 'endCut': true,
      },
  ],
  if (olderDropped) 'olderDropped': true,
});

final _one = _kept([
  ([('t1-g1', _goal)], _five),
]);
final _two = _kept([
  ([('t1-g1', _goal)], _five),
  ([('t1-g2', _second)], 'Ten an hour.'),
]);

class _Bridge {
  LeadOutcome answer = _one;
  Completer<LeadOutcome>? held;
  List<Map<String, Object?>> record = const [];
  final asked = <Map<String, Object?>>[];

  Future<LeadOutcome> call(Map<String, Object?> a) async => switch (a['kind']) {
    'get_answer' => _answer(a),
    'list_done' => leadDonePageReply(record, a),
    _ => const LeadOk({}),
  };

  Future<LeadOutcome> _answer(Map<String, Object?> a) {
    asked.add(a);
    return held?.future ?? Future.value(answer);
  }
}

LeadStateModel _task({
  String state = 'done',
  int? answeredAt = 100,
}) => leadStateFixture(
  approvals: const [],
  needsYou: const [],
  workers: const [],
  doneCount: 0,
  tasks: [
    leadTaskJson(
      't1',
      title: 'Login limits',
      state: state,
      n: 1,
      areas: const [],
      noBranch: true,
      finishedAt: state == 'done' ? leadAt(9, 12) : null,
      answeredAt: answeredAt,
    ),
  ],
);

/// The detail holds the goal's proof line, which the light summary leaves out.
LeadTaskDetailModel _detail({required bool waived, required bool followUp}) {
  final goal =
      (leadDetailJson()['goals']! as List).first as Map<String, Object?>;
  return LeadTaskDetailModel.fromJson({
    ...leadDetailJson(state: 'done'),
    'noBranch': true,
    'goals': [
      <String, Object?>{
        ...goal,
        'proofLine': _proof,
        if (waived) 'waived': true,
      },
      if (followUp)
        <String, Object?>{
          ...goal,
          'id': 't1-g2',
          'title': _second,
          'proofLine': _secondProof,
        },
    ],
  })!;
}

Future<LeadTasksTabRig> _pump(
  WidgetTester tester,
  _Bridge bridge,
  LeadStateModel state, {
  String open = 't1',
  bool phone = false,
  bool waived = false,
  bool followUp = false,
}) async {
  final rig = await pumpLeadTasksTab(
    tester,
    state: state,
    size: phone ? const Size(390, 844) : const Size(1000, 900),
    now: DateTime(2026, 12, 12, 11),
    request: bridge.call,
    detail: _detail(waived: waived, followUp: followUp),
  );
  await tester.pump();
  rig.container.read(leadTasksTabProvider('s1').notifier).openTask(open);
  await tester.pump();
  await tester.pump();
  return rig;
}

Finder _said(String words) => find.textContaining(words, findRichText: true);
final _loading = find.byType(CarbonSpinner);

/// The control that opens the rest of a report.
Future<void> _showAll(WidgetTester tester) async {
  await tester.ensureVisible(find.text(kLeadShowFullReport));
  await tester.pump();
  await tester.tap(find.text(kLeadShowFullReport));
  await tester.pump();
}

/// Opens one goal's own report.
Future<void> _openGoal(WidgetTester tester, String title) async {
  await tester.tap(find.text(title));
  await tester.pump();
}

void main() {
  setUpAll(loadCarbonFonts);

  test('a goal is covered by an answer that has its id', () {
    final answer = AsyncData(LeadAnswers.fromJson(_two.result)!);
    expect(leadAnswerCovers(answer), isTrue);
    expect(leadAnswerCovers(answer, goalId: 't1-g2'), isTrue);
    expect(leadAnswerCovers(answer, goalId: _second), isFalse);
  });

  group('the task page', () {
    testWidgets('shows the answer of its one goal, once', (tester) async {
      final bridge = _Bridge();
      await _pump(tester, bridge, _task());
      expect(bridge.asked, [
        {'kind': 'get_answer', 'taskId': 't1'},
      ]);
      expect(find.text(kLeadStateAnswered), findsOneWidget);
      expect(find.text(kLeadAnswerHeading), findsOneWidget);
      expect(find.byType(TranscriptMarkdown), findsOneWidget);
      expect(_said(_five), findsOneWidget);
      expect(find.text(_proof), findsNothing);
      // One goal is not listed apart from what came of it.
      expect(find.text(kLeadGoalsHeading), findsNothing);
      expect(find.text(kLeadShowFullReport), findsNothing);
    });

    testWidgets('a waived goal keeps saying what the user took as proof', (
      tester,
    ) async {
      await _pump(tester, _Bridge(), _task(), waived: true);
      expect(_said('Five tries per minute.'), findsOneWidget);
      expect(find.textContaining(_proof), findsOneWidget);
    });

    testWidgets('waits with a spinner and no text', (tester) async {
      final bridge = _Bridge()..held = Completer();
      await _pump(tester, bridge, _task());
      expect(find.text(kLeadAnswerHeading), findsOneWidget);
      expect(_loading, findsOneWidget);
      expect(find.byType(TranscriptMarkdown), findsNothing);
      bridge.held!.complete(bridge.answer);
      await tester.pump();
      await tester.pump();
      expect(_loading, findsNothing);
      expect(_said('Five tries per minute.'), findsOneWidget);
    });

    testWidgets('a failure says so, keeps the proof line, and tries again', (
      tester,
    ) async {
      final bridge = _Bridge()..answer = const LeadUnreachable();
      await _pump(tester, bridge, _task());
      expect(find.text(kLeadCouldNotReach), findsOneWidget);
      expect(find.text(_proof), findsOneWidget);
      bridge.answer = _one;
      await tester.tap(leadButton(kLeadRetry));
      await tester.pump();
      await tester.pump();
      expect(bridge.asked, hasLength(2));
      expect(find.text(kLeadCouldNotReach), findsNothing);
      expect(_said('Five tries per minute.'), findsOneWidget);
    });

    testWidgets('an answer that is gone, or blank, offers no retry', (
      tester,
    ) async {
      for (final outcome in <LeadOutcome>[
        const LeadRefused('ANSWER_NOT_FOUND'),
        const LeadOk({'answers': <Object?>[]}),
        _kept([
          ([('t1-g1', _goal)], ' \n'),
        ]),
      ]) {
        await _pump(tester, _Bridge()..answer = outcome, _task());
        expect(find.text(kLeadAnswerNotFound), findsOneWidget);
        expect(leadButton(kLeadRetry), findsNothing);
        await tester.pumpWidget(const SizedBox());
      }
    });

    testWidgets('a reply without answers is a failure', (tester) async {
      await _pump(tester, _Bridge()..answer = const LeadOk({}), _task());
      expect(find.text(kLeadRequestRefused), findsOneWidget);
      expect(leadButton(kLeadRetry), findsOneWidget);
    });

    testWidgets('a follow-up keeps the answer up and reads it again', (
      tester,
    ) async {
      final bridge = _Bridge();
      final rig = await _pump(tester, bridge, _task());
      rig.frame(_task(state: 'working'));
      await tester.pump();
      await tester.pump();
      expect(bridge.asked, hasLength(1));
      expect(_said('Five tries per minute.'), findsOneWidget);

      bridge.held = Completer();
      rig.frame(_task(answeredAt: 200));
      await tester.pump();
      await tester.pump();
      expect(bridge.asked, hasLength(2));
      expect(_said(_five), findsOneWidget);
      expect(_loading, findsNothing);

      bridge.held!.complete(_two);
      await tester.pump();
      await tester.pump();
      // The newest report opens the section; the rest is on request.
      expect(_said('Ten an hour.'), findsOneWidget);
      expect(_said(_five), findsNothing);
      await _showAll(tester);
      expect(_said(_five), findsOneWidget);
      expect(_said('Ten an hour.'), findsOneWidget);
    });

    testWidgets('a failed read of a follow-up leaves the earlier text', (
      tester,
    ) async {
      final bridge = _Bridge();
      final rig = await _pump(tester, bridge, _task());
      bridge.answer = const LeadUnreachable();
      rig.frame(_task(answeredAt: 200));
      await tester.pump();
      await tester.pump();
      expect(_said('Five tries per minute.'), findsOneWidget);
      expect(find.text(kLeadCouldNotReach), findsOneWidget);
    });

    testWidgets('a goal no report names shows its proof and does not open', (
      tester,
    ) async {
      await _pump(tester, _Bridge(), _task(), followUp: true);
      expect(find.text(_proof), findsOneWidget);
      expect(find.text(_secondProof), findsOneWidget);
      expect(_said(_five), findsNothing);
      expect(
        find.byWidgetPredicate(
          (w) => w is CarbonIcon && w.icon == CarbonIcons.chevronDown,
        ),
        findsOneWidget,
      );
      await _openGoal(tester, _second);
      expect(_said(_five), findsNothing);
      await _openGoal(tester, _goal);
      expect(_said(_five), findsOneWidget);
      await _openGoal(tester, _goal);
      expect(_said(_five), findsNothing);
    });

    testWidgets('each goal opens its own report', (tester) async {
      final handle = tester.ensureSemantics();
      await _pump(tester, _Bridge()..answer = _two, _task(), followUp: true);
      final row = find.bySemanticsLabel(RegExp(_goal));
      expect(
        tester.getSemantics(row).flagsCollection.isExpanded,
        Tristate.isFalse,
      );
      await _openGoal(tester, _goal);
      expect(
        tester.getSemantics(row).flagsCollection.isExpanded,
        Tristate.isTrue,
      );
      expect(_said(_five), findsOneWidget);
      expect(_said('Ten an hour.'), findsNothing);
      await _openGoal(tester, _second);
      expect(_said('Ten an hour.'), findsOneWidget);
      // Each report is under its own goal.
      double top(String words) => tester.getTopLeft(_said(words)).dy;
      expect(top(_goal), lessThan(top(_five)));
      expect(top(_five), lessThan(top(_second)));
      expect(top(_second), lessThan(top('Ten an hour.')));
      handle.dispose();
    });

    testWidgets('a report keeps its own headings, whatever they say', (
      tester,
    ) async {
      final bridge = _Bridge()
        ..answer = _kept([
          ([('t1-g1', _goal)], '## $_second\n\n$_five'),
        ]);
      await _pump(tester, bridge, _task(), followUp: true);
      await _openGoal(tester, _goal);
      expect(_said(_second), findsNWidgets(2));
    });

    testWidgets('one report to two goals opens under both', (tester) async {
      final bridge = _Bridge()
        ..answer = _kept([
          ([('t1-g1', _goal), ('t1-g2', _second)], _five),
        ]);
      await _pump(tester, bridge, _task(), followUp: true);
      await _openGoal(tester, _goal);
      await _openGoal(tester, _second);
      expect(_said(_five), findsNWidgets(2));
    });

    testWidgets('says what was left out', (tester) async {
      await _pump(tester, _Bridge(), _task());
      expect(find.text(kLeadAnswersDropped), findsNothing);
      expect(find.text(kLeadAnswerEndCut), findsNothing);
      await tester.pumpWidget(const SizedBox());

      final bridge = _Bridge()
        ..answer = _kept(
          [
            ([('t1-g1', _goal)], _five),
          ],
          olderDropped: true,
          endCut: true,
        );
      await _pump(tester, bridge, _task());
      expect(find.text(kLeadAnswersDropped), findsOneWidget);
      expect(find.text(kLeadAnswerEndCut), findsOneWidget);
    });

    testWidgets('a moment without a state keeps the reader in place', (
      tester,
    ) async {
      final long = [for (var i = 0; i < 120; i++) 'Point $i.'].join('\n\n');
      final bridge = _Bridge()..answer = _kept([
          ([('t1-g2', _second)], long),
        ]);
      final rig = await _pump(tester, bridge, _task(), phone: true);
      await _showAll(tester);
      final page = find.byType(LeadResultSection);
      await tester.dragFrom(const Offset(195, 600), const Offset(0, -1000));
      await tester.pump();
      final top = tester.getTopLeft(page).dy;
      expect(top, lessThan(-500));

      rig.frame(null);
      await tester.pump();
      await tester.pump();
      expect(tester.getTopLeft(page).dy, top);
      rig.frame(_task());
      await tester.pump();
      await tester.pump();
      expect(tester.getTopLeft(page).dy, top);
      expect(bridge.asked, hasLength(1));
    });

    testWidgets('a task with no answer asks for none', (tester) async {
      final bridge = _Bridge();
      await _pump(tester, bridge, _task(answeredAt: null));
      expect(bridge.asked, isEmpty);
      // What came of it is then the one line.
      expect(find.text(kLeadAnswerHeading), findsOneWidget);
      expect(find.text(_proof), findsOneWidget);
    });

    testWidgets('a long answer scrolls with the page on a phone', (
      tester,
    ) async {
      final long = [for (var i = 0; i < 120; i++) 'Point $i.'].join('\n\n');
      final bridge = _Bridge()..answer = _kept([
          ([('t1-g1', _goal)], long),
        ]);
      await _pump(tester, bridge, _task(), phone: true);
      expect(tester.takeException(), isNull);
      expect(_said('Point 119.'), findsNothing);
      await _showAll(tester);
      final last = _said('Point 119.');
      expect(tester.getTopLeft(last).dy, greaterThan(844));
      await tester.dragUntilVisible(
        last,
        find.byType(LeadResultSection),
        const Offset(0, -600),
        maxIteration: 40,
      );
      expect(tester.getTopLeft(last).dy, lessThan(844));
      expect(tester.takeException(), isNull);
    });

    testWidgets('Retry is a 44pt target on a phone', (tester) async {
      final bridge = _Bridge()..answer = const LeadUnreachable();
      await _pump(tester, bridge, _task(), phone: true);
      expect(
        tester.getSize(leadButton(kLeadRetry)).height,
        greaterThanOrEqualTo(44),
      );
    });
  });

  group('a task with a branch', () {
    const report =
        'Timeout raised to `30s`.\n\n'
        'Not verified: the **phone** layout.\n'
        'Not done: none';

    LeadStateModel branch() => leadStateFixture(
      approvals: const [],
      needsYou: const [],
      workers: const [],
      doneCount: 0,
      tasks: [
        leadTaskJson(
          't1',
          title: 'Login limits',
          state: 'done',
          n: 1,
          areas: const [],
          finishedAt: leadAt(9, 12),
          answeredAt: 100,
        ),
      ],
    );

    for (final phone in [false, true]) {
      testWidgets(
        '${phone ? 'phone' : 'desktop'}: shows the result and what it left open',
        (tester) async {
          final bridge = _Bridge()
            ..answer = _kept([
              ([('t1-g1', _goal)], report),
            ]);
          await _pump(tester, bridge, branch(), phone: phone);
          expect(find.text(kLeadStateReady), findsOneWidget);
          expect(find.text(kLeadResultHeading), findsOneWidget);
          expect(find.text(kLeadAnswerHeading), findsNothing);
          expect(_said('Timeout raised to'), findsOneWidget);
          expect(find.text(kLeadLeftOpenHeading), findsOneWidget);
          expect(find.text(kLeadNotVerified), findsOneWidget);
          expect(find.text(kLeadNotDone), findsNothing);
          expect(_said('the phone layout.'), findsOneWidget);
          // The label sits beside the text, or above it where room is short.
          final label = tester.getRect(find.text(kLeadNotVerified));
          final value = tester.getRect(_said('the phone layout.'));
          if (phone) {
            expect(value.top, greaterThanOrEqualTo(label.bottom));
          } else {
            expect(value.left, greaterThan(label.right));
          }
          expect(find.text(kLeadShowFullReport), findsNothing);
          expect(tester.takeException(), isNull);
        },
      );
    }

    testWidgets('nothing overflows on a narrow phone at twice the text', (
      tester,
    ) async {
      tester.platformDispatcher.textScaleFactorTestValue = 2;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      final bridge = _Bridge()
        ..answer = _kept([
          ([('t1-g1', _goal)], report),
        ]);
      await _pump(tester, bridge, branch(), phone: true);
      tester.view.physicalSize = const Size(360, 700) * tester.view.devicePixelRatio;
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      await tester.ensureVisible(leadButton(kLeadFollowUp));
      await tester.pumpAndSettle();
      await tester.tap(leadButton(kLeadFollowUp));
      await tester.pumpAndSettle();
      expect(find.byType(CarbonTextInput), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('a report with nothing left open has no such section', (
      tester,
    ) async {
      await _pump(tester, _Bridge(), branch());
      expect(_said(_five), findsOneWidget);
      expect(find.text(kLeadLeftOpenHeading), findsNothing);
    });

    testWidgets('the record of a closed one says both, without buttons', (
      tester,
    ) async {
      final bridge = _Bridge()
        ..answer = _kept([
          ([('t1-g1', _goal)], report),
        ])
        ..record = [
          leadDoneRecordJson('old', summary: _proof, answer: true),
        ];
      await _pump(
        tester,
        bridge,
        leadStateFixture(
          tasks: const [],
          approvals: const [],
          needsYou: const [],
          workers: const [],
          doneCount: 1,
        ),
        open: 'old',
      );
      await tester.pumpAndSettle();
      expect(find.text(kLeadResultHeading), findsOneWidget);
      expect(find.text(kLeadLeftOpenHeading), findsOneWidget);
      expect(leadButton(kLeadFollowUp), findsNothing);
      expect(find.byType(CarbonButton), findsOneWidget);
    });
  });

  group('the Done page', () {
    LeadStateModel state() => leadStateFixture(
      tasks: const [],
      approvals: const [],
      needsYou: const [],
      workers: const [],
      doneCount: 1,
    );
    List<Map<String, Object?>> record({bool answer = true}) => [
      leadDoneRecordJson(
        'old',
        title: 'Login limits',
        summary: _proof,
        branches: const [],
        noBranch: true,
        answer: answer,
      ),
    ];

    testWidgets('shows the kept answer in place of its summary', (
      tester,
    ) async {
      final bridge = _Bridge()..record = record();
      await _pump(tester, bridge, state(), open: 'old');
      await tester.pump();
      expect(bridge.asked, [
        {'kind': 'get_answer', 'taskId': 'old'},
      ]);
      expect(find.text(kLeadAnswerHeading), findsOneWidget);
      expect(_said('Five tries per minute.'), findsOneWidget);
      expect(find.text(_proof), findsNothing);
    });

    testWidgets('falls back to the summary when it cannot be read', (
      tester,
    ) async {
      final bridge = _Bridge()
        ..record = record()
        ..answer = const LeadUnreachable();
      await _pump(tester, bridge, state(), open: 'old');
      await tester.pump();
      expect(find.text(_proof), findsOneWidget);
      expect(find.text(kLeadCouldNotReach), findsOneWidget);
      bridge.answer = _one;
      await tester.tap(leadButton(kLeadRetry));
      await tester.pump();
      await tester.pump();
      expect(_said('Five tries per minute.'), findsOneWidget);
      expect(find.text(_proof), findsNothing);
    });

    testWidgets('a record without one stays as it is', (tester) async {
      final bridge = _Bridge()..record = record(answer: false);
      await _pump(tester, bridge, state(), open: 'old');
      await tester.pump();
      expect(bridge.asked, isEmpty);
      expect(find.text(_proof), findsOneWidget);
      expect(find.text(kLeadAnswerHeading), findsNothing);
    });
  });
}
