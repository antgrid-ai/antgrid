// A finished task's page through the real Tasks tab: its goals, what they
// carry, and the follow-up. Only the bridge's replies are made up.
import 'dart:async';

import 'package:antgrid/lead/lead_strings.dart';
import 'package:antgrid/lead/lead_tasks_strings.dart';
import 'package:antgrid/lead/lead_tasks_tab.dart';
import 'package:antgrid/lead/lead_ui_api.dart';
import 'package:antgrid/models/lead_state.dart';
import 'package:antgrid/widgets/lead/lead_answer_section.dart';
import 'package:antgrid/widgets/transcript/markdown_body.dart';
import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../helpers/carbon_fonts.dart';
import '../../lead/lead_fixtures.dart';
import 'lead_row_states.dart';
import 'lead_tasks_tab_harness.dart';

const _fix = 'Fix the login timeout';
const _merge = 'Merge into development';

Map<String, Object?> _report(
  List<String> goals,
  String text, {
  int? at,
  bool endCut = false,
}) => {
  'goals': [
    for (final g in goals) <String, dynamic>{'id': g, 'title': g},
  ],
  'text': text,
  'at': ?at,
  if (endCut) 'endCut': true,
};

class _Bridge {
  _Bridge(this.reports);

  List<Map<String, Object?>> reports;
  bool unreachable = false;
  Completer<void>? holdAnswer;
  Completer<LeadOutcome>? holdSay;
  List<Map<String, Object?>> record = const [];
  final said = <Object?>[];

  Future<LeadOutcome> call(Map<String, Object?> a) async {
    switch (a['kind']) {
      case 'get_answer':
        await holdAnswer?.future;
        return unreachable
            ? const LeadUnreachable()
            : LeadOk({
                'answers': [
                  for (final r in reports) Map<String, dynamic>.from(r),
                ],
              });
      case 'say':
        said.add(a['text']);
        return holdSay?.future ?? Future.value(const LeadOk({}));
      case 'list_done':
        return leadDonePageReply(record, a);
      default:
        return const LeadOk({});
    }
  }
}

final _two = [
  _report(['t1-g1'], 'Raised it to 30s.\n\nNot verified: none\nNot done: none'),
  _report(['t1-g2'], 'Merged.\n\nNot verified: the phone\nNot done: none'),
];

Map<String, Object?> _goal(String id, {Map<String, Object?> patch = const {}}) =>
    {
      ...leadGoalJson(
        id,
        title: id == 't1-g1' ? _fix : _merge,
        state: 'done',
      ),
      'proofLine': 'proof of $id',
      ...patch,
    };

LeadStateModel _state({
  String state = 'done',
  bool noBranch = false,
  List<Map<String, Object?>> workers = const [],
  Map<String, Object?> patch = const {},
}) => leadStateFixture(
  approvals: const [],
  needsYou: const [],
  workers: workers,
  doneCount: 0,
  tasks: [
    {
      ...leadTaskJson(
        't1',
        title: 'Login limits',
        state: state,
        n: 2,
        m: 2,
        areas: const [],
        noBranch: noBranch,
        finishedAt: state == 'done' ? leadAt(9, 12) : null,
      ),
      'reportAt': 100,
      ...patch,
    },
  ],
);

final _empty = leadStateFixture(
  approvals: const [],
  needsYou: const [],
  workers: const [],
  tasks: const [],
  doneCount: 1,
);

Future<LeadTasksTabRig> _pump(
  WidgetTester tester,
  _Bridge bridge, {
  bool phone = false,
  LeadStateModel? state,
  List<Map<String, Object?>>? goals,
  Map<String, Object?> detail = const {},
  Widget? above,
}) async {
  final rig = await pumpLeadTasksTab(
    tester,
    state: state ?? _state(),
    size: phone ? const Size(390, 844) : const Size(1000, 900),
    now: DateTime(2026, 12, 12, 11),
    request: bridge.call,
    above: above,
    detail: LeadTaskDetailModel.fromJson({
      ...leadDetailJson(state: 'done'),
      'goals': goals ?? [_goal('t1-g1'), _goal('t1-g2')],
      ...detail,
    })!,
  );
  await tester.pump();
  rig.container.read(leadTasksTabProvider('s1').notifier).openTask('t1');
  await tester.pump();
  await tester.pump();
  return rig;
}

Finder _said(String words) => find.textContaining(words, findRichText: true);

Finder _row(String title) => find.ancestor(
  of: find.text(title),
  matching: find.byWidgetPredicate(
    (w) => w is CarbonInteraction && w.expanded != null,
  ),
);

Future<void> _openFollowUp(WidgetTester tester, {String? text}) async {
  await tester.pumpAndSettle();
  await tester.tap(leadButton(kLeadFollowUp));
  await tester.pumpAndSettle();
  if (text == null) return;
  await tester.enterText(find.byType(EditableText).last, text);
  await tester.pump();
}

CarbonButton _send(WidgetTester tester) =>
    tester.widget<CarbonButton>(leadButton(kLeadQuestionSend));

bool _focused(WidgetTester tester, Finder f) =>
    Focus.of(tester.element(f)).hasFocus;

void main() {
  setUpAll(loadCarbonFonts);

  group('the goals of a task with a branch', () {
    testWidgets('left open comes from the newest report', (tester) async {
      await _pump(tester, _Bridge(_two));
      expect(find.text(kLeadStateReady), findsOneWidget);
      expect(find.text(kLeadLeftOpenHeading), findsOneWidget);
      expect(_said('the phone'), findsOneWidget);
      expect(find.text(kLeadNotDone), findsNothing);
    });

    testWidgets('the newest is by when it was sent, not by its goal', (
      tester,
    ) async {
      await _pump(
        tester,
        _Bridge([
          _report(['t1-g2'], 'Merged.\n\nNot done: none', at: 20),
          _report(['t1-g1'], 'Fixed.\n\nNot done: the merge', at: 10),
        ]),
      );
      expect(find.text(kLeadLeftOpenHeading), findsNothing);
    });

    for (final (reopenedAt, shown) in [(99, true), (100, false), (150, false)]) {
      testWidgets(
        'a report at 100 and a reopen at $reopenedAt: left open '
        '${shown ? 'shows' : 'is out of date'}',
        (tester) async {
          await _pump(
            tester,
            _Bridge(_two),
            detail: {'reopenedAt': reopenedAt},
          );
          expect(
            find.text(kLeadLeftOpenHeading),
            shown ? findsOneWidget : findsNothing,
          );
        },
      );
    }

    testWidgets('waits with a spinner, then lets a goal open', (tester) async {
      final bridge = _Bridge(_two)..holdAnswer = Completer();
      await _pump(tester, bridge);
      expect(find.byType(CarbonSpinner), findsOneWidget);
      expect(_row(_fix), findsNothing);
      bridge.holdAnswer!.complete();
      await tester.pump();
      await tester.pump();
      expect(find.byType(CarbonSpinner), findsNothing);
      expect(_row(_fix), findsOneWidget);
    });

    testWidgets('a failure says so and tries again', (tester) async {
      final bridge = _Bridge(_two)..unreachable = true;
      await _pump(tester, bridge);
      expect(find.text(kLeadCouldNotReach), findsOneWidget);
      expect(find.text('proof of t1-g1'), findsOneWidget);
      bridge.unreachable = false;
      await tester.tap(leadButton(kLeadRetry));
      await tester.pump();
      await tester.pump();
      expect(find.text(kLeadCouldNotReach), findsNothing);
      expect(_row(_fix), findsOneWidget);
    });

    testWidgets('an open goal leaves out the lines that say none, and says '
        'when its end was cut', (tester) async {
      await _pump(
        tester,
        _Bridge([
          _two.first,
          _report(
            ['t1-g2'],
            'Merged.\n\nNot verified: the phone\nNot done: none',
            endCut: true,
          ),
        ]),
      );
      await tester.tap(find.text(_fix));
      await tester.pump();
      expect(_said('Raised it to 30s.'), findsOneWidget);
      expect(_said('Not verified: none'), findsNothing);
      expect(find.text(kLeadAnswerEndCut), findsNothing);
      await tester.tap(find.text(_merge));
      await tester.pump();
      expect(_said('Not verified: the phone'), findsOneWidget);
      expect(_said('Not done: none'), findsNothing);
      expect(find.text(kLeadAnswerEndCut), findsOneWidget);
    });

    testWidgets('an open report is not read out as part of the heading', (
      tester,
    ) async {
      final handle = tester.ensureSemantics();
      await _pump(tester, _Bridge(_two));
      await tester.tap(find.text(_fix));
      await tester.pump();
      expect(find.bySemanticsLabel(kLeadGoalsHeading), findsOneWidget);
      expect(
        tester
            .getSemantics(find.bySemanticsLabel(RegExp('Raised it to 30s')))
            .flagsCollection
            .isHeader,
        isFalse,
      );
      handle.dispose();
    });

    for (final phone in [false, true]) {
      testWidgets(
        '${phone ? 'phone' : 'desktop'}: titles start where the text of the '
        'headings starts',
        (tester) async {
          await _pump(tester, _Bridge(_two), phone: phone);
          final edge = tester.getTopLeft(find.text(kLeadLeftOpenHeading)).dx;
          expect(tester.getTopLeft(find.text(_fix)).dx, edge);
          expect(tester.getTopLeft(find.text(kLeadStateReady)).dx, edge);
        },
      );

      testWidgets(
        '${phone ? 'phone' : 'desktop'}: a goal row shows hover, press and '
        'focus, and opens once',
        (tester) async {
          await _pump(tester, _Bridge(_two), phone: phone);
          await tester.pumpAndSettle();
          await tester.ensureVisible(_row(_fix));
          await tester.pumpAndSettle();
          var open = false;
          await expectLeadRowStates(
            tester,
            _row(_fix),
            phone: phone,
            acted: (how) {
              open = !open;
              expect(
                _said('Raised it to 30s.'),
                open ? findsOneWidget : findsNothing,
                reason: how,
              );
            },
          );
        },
      );
    }
  });

  for (final several in [false, true]) {
    testWidgets(
      '${several ? 'several goals' : 'one goal'}: a finished goal keeps its '
      'assumption, its change and its files',
      (tester) async {
        await _pump(
          tester,
          _Bridge(_two),
          goals: [
            _goal(
              't1-g1',
              patch: {
                'assumed': 'the relay only',
                'changedBecause': 'the limit moved',
                'evidence': [
                  <String, dynamic>{
                    'id': 'e1',
                    'name': 'before.png',
                    'bytes': 2048,
                  },
                ],
              },
            ),
            if (several) _goal('t1-g2'),
          ],
        );
        expect(find.text(leadAssumed('the relay only')), findsOneWidget);
        expect(find.text(leadGoalAdded('the limit moved')), findsOneWidget);
        expect(find.textContaining('before.png'), findsOneWidget);
      },
    );
  }

  testWidgets('a merged task says into what, and not its work branch', (
    tester,
  ) async {
    await _pump(
      tester,
      _Bridge(_two),
      state: _state(
        patch: {
          'newBranch': 'fix/login',
          'pr': {'url': 'https://github.com/o/r/pull/7', 'at': 1},
        },
      ),
      goals: [
        _goal('t1-g1'),
        _goal('t1-g2', patch: {'proofKind': 'merge', 'into': 'development'}),
      ],
    );
    expect(
      find.text(leadReviewStatus(kLeadStateReady, ['development'])),
      findsOneWidget,
    );
    expect(find.textContaining('fix/login'), findsNothing);
    expect(find.textContaining(RegExp(r'at 09:12 ·$')), findsOneWidget);
    expect(find.text('PR #7'), findsOneWidget);
  });

  testWidgets('the links under the result are one size', (tester) async {
    await _pump(
      tester,
      _Bridge(_two),
      state: _state(workers: [leadWorkerJson()]),
    );
    CarbonLinkSize size(String label) =>
        tester.widget<CarbonLink>(find.widgetWithText(CarbonLink, label)).size;
    expect(size(kLeadOpenSession), size(kLeadOpenTheDiff));
  });

  testWidgets('a folder task without an answer says where it ran', (
    tester,
  ) async {
    await _pump(
      tester,
      _Bridge(const []),
      state: _state(noBranch: true, patch: {'reportAt': null}),
    );
    expect(find.text(kLeadNoBranchTag), findsOneWidget);
    expect(find.text(kLeadStateReady), findsOneWidget);
  });

  testWidgets('the full report does not repeat what left open shows', (
    tester,
  ) async {
    final long = 'More about it. ' * 60;
    await _pump(
      tester,
      _Bridge([
        _report(['t1-g1'], 'Raised it.\n\n$long\n\nNot verified: the phone'),
      ]),
      goals: [_goal('t1-g1')],
    );
    await tester.tap(find.text(kLeadShowFullReport));
    await tester.pump();
    expect(_said('More about it.'), findsOneWidget);
    expect(_said('Not verified: the phone'), findsNothing);
    expect(_said('the phone'), findsOneWidget);
  });

  testWidgets('the values left open carry no margin of their own', (
    tester,
  ) async {
    await _pump(
      tester,
      _Bridge([
        _report(['t1-g1'], 'Done.\n\nNot verified: the phone\nNot done: docs'),
      ]),
      goals: [_goal('t1-g1')],
    );
    double top(Finder f) => tester.getTopLeft(f).dy;
    expect(top(_said('the phone')), top(find.text(kLeadNotVerified)));
    expect(
      top(find.text(kLeadNotDone)) - top(find.text(kLeadNotVerified)),
      lessThan(28),
    );
    // Its Markdown brings the space under the heading.
    expect(
      tester.getTopLeft(find.byType(TranscriptMarkdown).first).dy,
      tester
          .getBottomLeft(
            find.widgetWithText(LeadSectionHeading, kLeadResultHeading),
          )
          .dy,
    );
  });

  group('the follow-up', () {
    testWidgets('Send waits for words', (tester) async {
      await _pump(tester, _Bridge(_two));
      await _openFollowUp(tester);
      expect(_send(tester).onPressed, isNull);
      await _openTyped(tester, '  ');
      expect(_send(tester).onPressed, isNull);
      await _openTyped(tester, 'merge it');
      expect(_send(tester).onPressed, isNotNull);
    });

    testWidgets('the field grows with a long message', (tester) async {
      await _pump(tester, _Bridge(_two), phone: true);
      await _openFollowUp(tester, text: 'a');
      final field = find.byType(EditableText).last;
      final line = tester.widget<EditableText>(field).style;
      final oneLine = line.fontSize! * line.height!;
      expect(tester.getSize(field).height, greaterThanOrEqualTo(2 * oneLine));
      final short = tester.getSize(field).height;
      await _openTyped(tester, 'Leave my own terminals alone. ' * 6);
      await tester.pumpAndSettle();
      expect(tester.getSize(field).height, greaterThan(short));
      expect(tester.takeException(), isNull);
    });

    testWidgets('sends once however often it is pressed, and looks busy', (
      tester,
    ) async {
      final bridge = _Bridge(_two)..holdSay = Completer();
      await _pump(tester, bridge);
      await _openFollowUp(tester, text: 'merge it');
      await tester.tap(leadButton(kLeadQuestionSend));
      await tester.pump();
      expect(_send(tester).busy, isTrue);
      expect(_send(tester).onPressed, isNotNull);
      await tester.tap(leadButton(kLeadQuestionSend), warnIfMissed: false);
      _send(tester).onPressed!();
      await tester.pump();
      expect(bridge.said, ['merge it']);
      bridge.holdSay!.complete(const LeadOk({}));
      await tester.pumpAndSettle();
      expect(find.byType(CarbonTextInput), findsNothing);
      expect(_focused(tester, _label(kLeadFollowUp)), isTrue);
    });

    testWidgets('words typed while it sends stay, with the field', (
      tester,
    ) async {
      final bridge = _Bridge(_two)..holdSay = Completer();
      await _pump(tester, bridge);
      await _openFollowUp(tester, text: 'merge it');
      await tester.tap(leadButton(kLeadQuestionSend));
      await tester.pump();
      await _openTyped(tester, 'merge it into main');
      bridge.holdSay!.complete(const LeadOk({}));
      await tester.pumpAndSettle();
      expect(find.text('merge it into main'), findsOneWidget);
      expect(_send(tester).onPressed, isNotNull);
    });

    testWidgets('a send leaves the focus where the user took it', (
      tester,
    ) async {
      final elsewhere = FocusNode();
      addTearDown(elsewhere.dispose);
      final bridge = _Bridge(_two)..holdSay = Completer();
      await _pump(
        tester,
        bridge,
        above: CarbonTextInput(label: 'Chat', focusNode: elsewhere),
      );
      await _openFollowUp(tester, text: 'merge it');
      await tester.tap(leadButton(kLeadQuestionSend));
      await tester.pump();
      elsewhere.requestFocus();
      await tester.pump();
      bridge.holdSay!.complete(const LeadOk({}));
      await tester.pumpAndSettle();
      expect(leadButton(kLeadFollowUp), findsOneWidget);
      expect(elsewhere.hasFocus, isTrue);
    });

    testWidgets('a task back at work drops the field and asks for no focus '
        'later', (tester) async {
      final bridge = _Bridge(_two)..holdSay = Completer();
      final rig = await _pump(tester, bridge);
      await _openFollowUp(tester, text: 'merge it');
      await tester.tap(leadButton(kLeadQuestionSend));
      await tester.pump();
      bridge.holdSay!.complete(const LeadOk({}));
      rig.frame(_state(state: 'working'));
      await tester.pump();
      await tester.pump();
      expect(leadButton(kLeadFollowUp), findsNothing);
      rig.frame(_state());
      await tester.pump();
      await tester.pump();
      // The button, and not the field left up from before.
      expect(leadButton(kLeadFollowUp), findsOneWidget);
      expect(_focused(tester, _label(kLeadFollowUp)), isFalse);
    });

    testWidgets('an open field does not outlast work on the task', (
      tester,
    ) async {
      final rig = await _pump(tester, _Bridge(_two));
      await _openFollowUp(tester, text: 'merge it');
      rig.frame(_state(state: 'working'));
      await tester.pump();
      rig.frame(_state());
      await tester.pump();
      expect(leadButton(kLeadFollowUp), findsOneWidget);
      expect(leadButton(kLeadQuestionSend), findsNothing);
    });

    testWidgets('one Escape leaves a task that closed under an open field', (
      tester,
    ) async {
      final bridge = _Bridge(_two)
        ..record = [leadDoneRecordJson('t1', summary: 'Raised', answer: true)];
      final rig = await _pump(tester, bridge);
      await _openFollowUp(tester);
      rig.frame(_empty);
      await tester.pumpAndSettle();
      expect(rig.container.read(leadTasksTabProvider('s1')).taskId, 't1');
      Focus.of(tester.element(find.text(kLeadResultHeading))).requestFocus();
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(rig.container.read(leadTasksTabProvider('s1')).taskId, isNull);
    });
  });
}

Finder _label(String button) =>
    find.descendant(of: leadButton(button), matching: find.text(button));

Future<void> _openTyped(WidgetTester tester, String text) async {
  await tester.enterText(find.byType(EditableText).last, text);
  await tester.pump();
}
