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
const _text = '## $_goal\n\nFive tries per minute.';

class _Bridge {
  LeadOutcome answer = const LeadOk({'text': _text});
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

  test('only the heading of a lone answer is left out', () {
    const report = '## Limits\n\nFive.\n';
    expect(leadAnswerBody('## A b\n\n$report', goals: ['A \n b']), report);
    expect(leadAnswerBody('## A · B\n\n$report', goals: ['A', 'B']), report);
    // Without the goals, the report's own heading could be a second answer.
    expect(leadAnswerBody('## A\n\n$report'), '## A\n\n$report');
    expect(leadAnswerBody('## A\n\nFive.'), 'Five.');
    const dropped = 'Older answers were left out.\n\n## A\n\nFive.';
    expect(leadAnswerBody(dropped, goals: ['A']), dropped);
  });

  test('a goal is covered by a heading that names it, whole', () {
    bool covers(String text, String goal) =>
        leadAnswerCovers(AsyncData(text), goal: goal);
    expect(covers('## A · B c\n\nFive.', 'B  c'), isTrue);
    expect(covers('## A · B c\n\nFive.', 'B'), isFalse);
    expect(covers('A\n\nFive.', 'A'), isFalse);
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
      bridge.answer = const LeadOk({'text': _text});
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
      for (final outcome in const <LeadOutcome>[
        LeadRefused('ANSWER_NOT_FOUND'),
        LeadOk({'text': ' \n'}),
      ]) {
        await _pump(tester, _Bridge()..answer = outcome, _task());
        expect(find.text(kLeadAnswerNotFound), findsOneWidget);
        expect(leadButton(kLeadRetry), findsNothing);
        await tester.pumpWidget(const SizedBox());
      }
    });

    testWidgets('a reply without text is a failure', (tester) async {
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

      bridge.held!.complete(
        const LeadOk({'text': '$_text\n\n## $_second\n\nTen an hour.'}),
      );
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

      final bridge = _Bridge()
        ..answer = const LeadOk({
          'text': '$_text\n\n## $_second\n\nTen an hour.',
        });
      await _pump(tester, bridge, _task(), followUp: true);
      expect(_said(_goal), findsNWidgets(2));
      expect(_said(_second), findsNWidgets(2));
      expect(find.text(_secondProof), findsNothing);
    });

    testWidgets('a moment without a state keeps the reader in place', (
      tester,
    ) async {
      final long = [for (var i = 0; i < 120; i++) 'Point $i.'].join('\n\n');
      final bridge = _Bridge()..answer = LeadOk({'text': long});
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
      final bridge = _Bridge()..answer = LeadOk({'text': long});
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
      bridge.answer = const LeadOk({'text': _text});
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
