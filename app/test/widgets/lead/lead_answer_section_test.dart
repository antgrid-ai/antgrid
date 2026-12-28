// The answer on the two pages that show it, through the real Tasks tab and the
// real provider: only the bridge's replies are made up.
import 'dart:async';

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
final _loading = find.descendant(
  of: find.byType(LeadAnswerSection),
  matching: find.byType(CarbonSpinner),
);

void main() {
  setUpAll(loadCarbonFonts);

  test('a goal is covered by an answer that has its id', () {
    final answer = AsyncData(LeadAnswers.fromJson(_two.result)!);
    expect(leadAnswerCovers(answer), isTrue);
    expect(leadAnswerCovers(answer, goalId: 't1-g2'), isTrue);
    expect(leadAnswerCovers(answer, goalId: _second), isFalse);
  });

  group('the task page', () {
    testWidgets('shows the answer above the goals, once', (tester) async {
      final bridge = _Bridge();
      await _pump(tester, bridge, _task());
      expect(bridge.asked, [
        {'kind': 'get_answer', 'taskId': 't1'},
      ]);
      expect(find.byType(TranscriptMarkdown), findsOneWidget);
      expect(_said('Five tries per minute.'), findsOneWidget);
      expect(find.text(_proof), findsNothing);
      expect(find.textContaining('Ready for review'), findsNothing);
      expect(
        tester.getTopLeft(find.text(kLeadAnswerHeading)).dy,
        lessThan(
          tester.getTopLeft(find.text(_goal)).dy,
        ),
      );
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
      expect(_said('Five tries per minute.'), findsOneWidget);
      expect(_loading, findsNothing);

      bridge.held!.complete(_two);
      await tester.pump();
      await tester.pump();
      expect(_said('Five tries per minute.'), findsOneWidget);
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

    testWidgets('a goal the answer leaves out keeps its proof line', (
      tester,
    ) async {
      await _pump(tester, _Bridge(), _task(), followUp: true);
      expect(_said('Five tries per minute.'), findsOneWidget);
      expect(find.text(_secondProof), findsOneWidget);
      expect(find.text(_proof), findsNothing);
    });

    testWidgets('a lone answer does not repeat its goal, two name theirs', (
      tester,
    ) async {
      await _pump(tester, _Bridge(), _task(), followUp: true);
      // Once, in the list of goals.
      expect(_said(_goal), findsOneWidget);
      await tester.pumpWidget(const SizedBox());

      await _pump(tester, _Bridge()..answer = _two, _task(), followUp: true);
      expect(_said(_goal), findsNWidgets(2));
      expect(_said(_second), findsNWidgets(2));
      expect(find.text(_secondProof), findsNothing);
      // Each title is over its own answer.
      final page = find.byType(LeadAnswerSection);
      double top(String words) => tester
          .getTopLeft(find.descendant(of: page, matching: _said(words)))
          .dy;
      expect(top(_goal), lessThan(top(_five)));
      expect(top(_five), lessThan(top(_second)));
      expect(top(_second), lessThan(top('Ten an hour.')));
    });

    testWidgets('a report keeps its own headings, whatever they say', (
      tester,
    ) async {
      final bridge = _Bridge()
        ..answer = _kept([
          ([('t1-g1', _goal)], '## $_second\n\n$_five'),
        ]);
      await _pump(tester, bridge, _task(), followUp: true);
      expect(_said(_second), findsNWidgets(2));
      // The heading is not an answer to the goal of that name.
      expect(find.text(_secondProof), findsOneWidget);
    });

    testWidgets('one answer to two goals covers both', (tester) async {
      final bridge = _Bridge()
        ..answer = _kept([
          ([('t1-g1', _goal), ('t1-g2', _second)], _five),
        ]);
      await _pump(tester, bridge, _task(), followUp: true);
      expect(find.text(_proof), findsNothing);
      expect(find.text(_secondProof), findsNothing);
      expect(_said(_goal), findsOneWidget);
    });

    testWidgets('says what was left out, and then names the goal', (
      tester,
    ) async {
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
      expect(_said(_goal), findsNWidgets(2));
    });

    testWidgets('a moment without a state keeps the reader in place', (
      tester,
    ) async {
      final long = [for (var i = 0; i < 120; i++) 'Point $i.'].join('\n\n');
      final bridge = _Bridge()..answer = _kept([
          ([('t1-g2', _second)], long),
        ]);
      final rig = await _pump(tester, bridge, _task(), phone: true);
      final page = find.byType(LeadAnswerSection);
      await tester.dragFrom(const Offset(195, 600), const Offset(0, -1000));
      await tester.pump();
      final top = tester.getTopLeft(page).dy;
      expect(top, lessThan(-500));

      rig.frame(null);
      await tester.pump();
      await tester.pump();
      expect(tester.getTopLeft(page).dy, top);
      expect(find.text(_proof), findsOneWidget);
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
      expect(find.text(kLeadAnswerHeading), findsNothing);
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
      final last = _said('Point 119.');
      expect(tester.getTopLeft(last).dy, greaterThan(844));
      await tester.dragUntilVisible(
        last,
        find.byType(LeadAnswerSection),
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
