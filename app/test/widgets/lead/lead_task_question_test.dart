// The orchestrator's question on a finished task's page, through the real Tasks
// tab and beside the chat card. Only the bridge's replies are made up.
import 'dart:async';
import 'dart:ui' show PointerDeviceKind;

import 'package:antgrid/lead/lead_stepper_strings.dart';
import 'package:antgrid/lead/lead_strings.dart';
import 'package:antgrid/lead/lead_tasks_tab.dart';
import 'package:antgrid/lead/lead_ui_api.dart';
import 'package:antgrid/models/lead_state.dart';
import 'package:antgrid/models/lead_tasks_view.dart';
import 'package:antgrid/widgets/lead/lead_ask_choices.dart';
import 'package:antgrid/widgets/lead/lead_needs_you_card.dart';
import 'package:antgrid/widgets/lead/lead_question_choices.dart';
import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../helpers/carbon_fonts.dart';
import '../../helpers/toast_host.dart';
import '../../lead/lead_fixtures.dart';
import 'button_looks.dart';
import 'lead_row_states.dart';
import 'lead_tasks_tab_harness.dart';

const _first = 'Push it or keep it on the branch?';
const _second = 'Also update the docs?';

Map<String, Object?> _ask(
  String id,
  String text, {
  String taskId = 't1',
  required int minute,
  String? withdrawnBy,
}) => leadNeedsYouJson(
  id: id,
  kind: 'lead_question',
  taskId: taskId,
  since: leadAt(10, minute),
  ask: leadAskJson(
    withdrawnBy: withdrawnBy,
    questions: [
      {
        'id': 'q1',
        'text': text,
        'options': [
          {'id': 'a', 'label': 'Yes', 'recommended': true},
          {'id': 'b', 'label': 'No'},
        ],
      },
    ],
  ),
);

LeadStateModel _state(
  List<Map<String, Object?>> needsYou, {
  String state = 'done',
  String chat = 's1',
}) => leadStateFixture(
  lead: {
    'sessionId': chat,
    'tool': 'claude',
    'status': 'running',
    'concurrency': 3,
  },
  approvals: const [],
  needsYou: needsYou,
  workers: const [],
  doneCount: 0,
  tasks: [
    {
      ...leadTaskJson(
        't1',
        title: 'Login limits',
        state: state,
        n: 1,
        m: 1,
        areas: const [],
        finishedAt: leadAt(9, 12),
        needsYouIds: [for (final n in needsYou) n['id']! as String],
      ),
      'reportAt': 100,
      'changes': {'files': 1, 'additions': 1, 'deletions': 0, 'at': 1},
    },
  ],
);

final _one = [_ask('n1', _first, minute: 1)];

/// Toasts, as against the page's own lines that share their words.
Finder get _toast => find.byType(CarbonToast);

class _Bridge {
  final answered = <Map<String, Object?>>[];
  Completer<void>? hold;
  LeadOutcome reply = const LeadOk({});

  Future<LeadOutcome> call(Map<String, Object?> a) async {
    switch (a['kind']) {
      case 'get_answer':
        return LeadOk({
          'answers': [
            <String, dynamic>{
              'goals': [
                <String, dynamic>{'id': 't1-g1', 'title': 'g'},
              ],
              'text': 'Fixed it.\n\nNot verified: the phone\nNot done: none',
              'at': 10,
            },
          ],
        });
      case 'answer_needs_you':
        answered.add(a);
        await hold?.future;
        return reply;
      default:
        return const LeadOk({});
    }
  }
}

Future<LeadTasksTabRig> _pump(
  WidgetTester tester,
  _Bridge bridge,
  LeadStateModel state, {
  Size size = const Size(1000, 900),
  Widget? above,
}) async {
  final rig = await pumpLeadTasksTab(
    tester,
    state: state,
    size: size,
    now: DateTime(2026, 12, 12, 11),
    request: bridge.call,
    above: above,
    builder: appToastHostBuilder,
    detail: LeadTaskDetailModel.fromJson({
      ...leadDetailJson(state: 'done'),
      'goals': [
        {
          ...leadGoalJson('t1-g1', title: 'Fix it', state: 'done'),
          'proofLine': 'fixed',
        },
      ],
    })!,
  );
  await tester.pump();
  rig.container.read(leadTasksTabProvider('s1').notifier).openTask('t1');
  await tester.pumpAndSettle();
  return rig;
}

Widget _card(LeadStateModel s) =>
    LeadNeedsYouCard(item: s.needsYou.first, state: s);

Finder _page(Finder f) =>
    find.descendant(of: find.byType(LeadAskChoices).last, matching: f);

Finder _row(String label) =>
    find.byWidgetPredicate((w) => w is LeadRadioRow && w.label == label);

const _yes = 'Yes (recommended)';

bool _picked(WidgetTester tester, Finder row) =>
    tester.widget<LeadRadioRow>(row).selected;

CarbonButton _sendOf(WidgetTester tester) =>
    tester.widget<CarbonButton>(_page(leadButton(kLeadQuestionSend)));

Future<void> _tap(WidgetTester tester, Finder f) async {
  await tester.ensureVisible(f);
  await tester.pump();
  await tester.tap(f, warnIfMissed: false);
  await tester.pump();
}

/// What the button paints behind its label.
Color? _fill(WidgetTester tester, Finder button) =>
    (tester
                .widgetList<DecoratedBox>(
                  find.descendant(
                    of: button,
                    matching: find.byType(DecoratedBox),
                  ),
                )
                .map((d) => d.decoration)
                .whereType<BoxDecoration>()
                .first)
            .color;

void main() {
  setUpAll(loadCarbonFonts);
  setUp(debugResetCarbonInputModality);

  group('which question', () {
    test('the oldest open one of this task', () {
      LeadNeedsYouModel? of(List<Map<String, Object?>> rows) =>
          leadTaskQuestion(_state(rows), 't1');
      expect(
        of([
          _ask('late', _second, minute: 9),
          _ask('other', _first, taskId: 't2', minute: 0),
          _ask('gone', _first, minute: 1, withdrawnBy: 'm1'),
          {..._ask('over', _first, minute: 2), 'resolvedAt': 5},
          _ask('early', _first, minute: 3),
          leadNeedsYouJson(id: 'w', kind: 'worker_question', since: 1),
        ])?.id,
        'early',
      );
      expect(of(const []), isNull);
    });

    testWidgets('sits between what was left open and the changed files', (
      tester,
    ) async {
      await _pump(tester, _Bridge(), _state(_one));
      double top(String text) => tester.getTopLeft(find.text(text)).dy;
      expect(top(_first), greaterThan(top(kLeadLeftOpenHeading)));
      expect(top(_first), lessThan(top(kLeadChangedFilesHeading)));
      expect(find.text(kLeadAskNote), findsNothing);
      expect(
        tester.widget<Text>(find.text(_first)).style!.fontWeight,
        tester.widget<Text>(find.text(kLeadLeftOpenHeading)).style!.fontWeight,
      );
    });

    testWidgets('the next takes its place once it is answered', (tester) async {
      final both = [
        _ask('n2', _second, minute: 2),
        _ask('n1', _first, minute: 1),
      ];
      final rig = await _pump(tester, _Bridge(), _state(both));
      expect(find.text(_first), findsOneWidget);
      expect(find.text(_second), findsNothing);
      rig.frame(_state([both.first]));
      await tester.pumpAndSettle();
      expect(find.text(_second), findsOneWidget);
      expect(find.text(_first), findsNothing);
      expect(_sendOf(tester).busy, isFalse);
    });

    testWidgets('a task that is not finished shows none', (tester) async {
      await _pump(tester, _Bridge(), _state(_one, state: 'working'));
      expect(find.byType(LeadAskChoices), findsNothing);
    });
  });

  testWidgets('page and card send the same request', (tester) async {
    final state = _state(_one);
    final logs = <List<Map<String, Object?>>>[];
    for (final fromCard in [false, true]) {
      await tester.pumpWidget(const SizedBox());
      final bridge = _Bridge();
      await _pump(
        tester,
        bridge,
        state,
        above: fromCard ? _card(state) : null,
      );
      final asks = find.byType(LeadAskChoices);
      final here = fromCard ? asks.first : asks.last;
      await _tap(tester, find.descendant(of: here, matching: _row('No')));
      await _tap(
        tester,
        find.descendant(of: here, matching: leadButton(kLeadQuestionSend)),
      );
      logs.add(bridge.answered);
    }
    expect(logs[0], logs[1]);
    expect(logs[0].single, {
      'kind': 'answer_needs_you',
      'needsYouId': 'n1',
      'choice': 'answer',
      'answers': [
        {'questionId': 'q1', 'optionId': 'b'},
      ],
    });
  });

  testWidgets('page and card share the draft and the send', (tester) async {
    final state = _state(_one);
    final bridge = _Bridge()..hold = Completer();
    await _pump(
      tester,
      bridge,
      state,
      size: const Size(1000, 1200),
      above: _card(state),
    );
    final card = find.byType(LeadAskChoices).first;
    Finder onCard(Finder f) => find.descendant(of: card, matching: f);
    await _tap(tester, onCard(_row(kLeadSomethingElse)));
    await tester.enterText(onCard(find.byType(EditableText)), 'tomorrow');
    await tester.pump();
    expect(
      tester
          .widget<EditableText>(_page(find.byType(EditableText)))
          .controller
          .text,
      'tomorrow',
    );
    await _tap(tester, _page(leadButton(kLeadQuestionSend)));
    expect(
      tester.widget<CarbonButton>(onCard(leadButton(kLeadQuestionSend))).busy,
      isTrue,
    );
    await _tap(tester, onCard(leadButton(kLeadQuestionSend)));
    expect(bridge.answered, hasLength(1));
    bridge.hold!.complete();
    await tester.pump();
  });

  testWidgets('a second press sends nothing, waiting or accepted', (
    tester,
  ) async {
    final bridge = _Bridge()..hold = Completer();
    await _pump(tester, bridge, _state(_one));
    final send = _page(leadButton(kLeadQuestionSend));
    await _tap(tester, send);
    await _tap(tester, send);
    bridge.hold!.complete();
    await tester.pump();
    expect(_sendOf(tester).busy, isTrue);
    await _tap(tester, send);
    _sendOf(tester).onPressed!();
    await tester.pump();
    expect(bridge.answered, hasLength(1));
  });

  testWidgets('a failed send keeps the choice and text and goes again', (
    tester,
  ) async {
    final bridge = _Bridge()..reply = const LeadRefused('TASK_BUSY');
    await _pump(tester, bridge, _state(_one));
    await _tap(tester, _row(kLeadSomethingElse));
    await tester.enterText(_page(find.byType(EditableText)), 'later');
    await tester.pump();
    final send = _page(leadButton(kLeadQuestionSend));
    await _tap(tester, send);
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text(kLeadTaskBusy), findsOneWidget);
    expect(_toast, findsOneWidget);
    expect(_picked(tester, _row(kLeadSomethingElse)), isTrue);
    expect(find.text('later'), findsOneWidget);
    expect(_sendOf(tester).busy, isFalse);
    await tester.pumpAndSettle(const Duration(seconds: 10));
    bridge.reply = const LeadOk({});
    await _tap(tester, send);
    expect(bridge.answered, hasLength(2));
    expect(bridge.answered.last, bridge.answered.first);
  });

  testWidgets('answered elsewhere it leaves without a word', (tester) async {
    final rig = await _pump(tester, _Bridge(), _state(_one));
    await _tap(tester, _row(kLeadSomethingElse));
    await tester.enterText(_page(find.byType(EditableText)), 'half');
    rig.frame(_state(const []));
    await tester.pumpAndSettle();
    expect(find.byType(LeadAskChoices), findsNothing);
    expect(find.text(kLeadAskAnswered), findsNothing);
    expect(_toast, findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('an answer the bridge already has is said calmly', (
    tester,
  ) async {
    final bridge = _Bridge()..reply = const LeadRefused('ALREADY_ANSWERED');
    await _pump(tester, bridge, _state(_one));
    await _tap(tester, _page(leadButton(kLeadQuestionSend)));
    await tester.pumpAndSettle();
    expect(find.text(kLeadAskAnswered), findsOneWidget);
    expect(_toast, findsNothing);
    expect(_sendOf(tester).onPressed, isNull);
    expect(_sendOf(tester).busy, isFalse);
    expect(tester.widget<LeadRadioRow>(_row('No')).onPressed, isNull);
  });

  for (final (name, reply) in <(String, LeadOutcome)>[
    ('took', const LeadOk({})),
    ('already had', const LeadRefused('ALREADY_ANSWERED')),
  ]) {
    testWidgets('an answer the bridge $name and then lost can be sent again', (
      tester,
    ) async {
      final bridge = _Bridge()..reply = reply;
      final rig = await _pump(tester, bridge, _state(_one));
      final send = _page(leadButton(kLeadQuestionSend));
      await _tap(tester, _row('No'));
      await _tap(tester, send);
      await _tap(tester, send);
      expect(bridge.answered, hasLength(1));
      rig.frame(_state(const []));
      await tester.pumpAndSettle();
      rig.frame(null);
      await tester.pumpAndSettle();
      rig.frame(_state(_one));
      await tester.pumpAndSettle();
      expect(_sendOf(tester).busy, isFalse);
      expect(find.text(kLeadAskAnswered), findsNothing);
      expect(_picked(tester, _row('No')), isTrue);
      await _tap(tester, send);
      expect(bridge.answered, hasLength(2));
      await tester.pump(const Duration(seconds: 10));
    });
  }

  testWidgets('a state from before the answer keeps the question locked', (
    tester,
  ) async {
    final bridge = _Bridge()..hold = Completer();
    final rig = await _pump(tester, bridge, _state(_one));
    final send = _page(leadButton(kLeadQuestionSend));
    await _tap(tester, send);
    rig.frame(_state(_one));
    await tester.pump();
    bridge.hold!.complete();
    await tester.pump();
    // The page builds again without a newer state.
    rig.frame(null);
    await tester.pump();
    expect(_sendOf(tester).busy, isTrue);
    await _tap(tester, send);
    expect(bridge.answered, hasLength(1));
  });

  testWidgets('a new chat keeps the pick and the running send', (tester) async {
    final bridge = _Bridge()
      ..hold = Completer()
      ..reply = const LeadRefused('ALREADY_ANSWERED');
    final rig = await _pump(tester, bridge, _state(_one));
    final send = _page(leadButton(kLeadQuestionSend));
    await _tap(tester, _row('No'));
    await _tap(tester, send);
    rig.frame(_state(_one, chat: 's2'));
    await tester.pump();
    expect(_picked(tester, _row('No')), isTrue);
    expect(_sendOf(tester).busy, isTrue);
    await _tap(tester, send);
    expect(bridge.answered, hasLength(1));
    bridge.hold!.complete();
    await tester.pump();
    expect(find.text(kLeadAskAnswered), findsOneWidget);
    expect(_sendOf(tester).onPressed, isNull);
    expect(tester.widget<LeadRadioRow>(_row('No')).onPressed, isNull);
  });

  group('the footer', () {
    const labels = {kLeadMarkDone, kLeadFollowUp, kLeadQuestionSend};

    testWidgets('steps back while a question is open', (tester) async {
      final rig = await _pump(tester, _Bridge(), _state(_one));
      expect(buttonLooks(tester, labels), [
        '$kLeadQuestionSend: primary',
        '$kLeadMarkDone: tertiary',
      ]);
      rig.frame(_state(const []));
      await tester.pumpAndSettle();
      expect(buttonLooks(tester, labels), [
        '$kLeadMarkDone: primary',
        '$kLeadFollowUp: tertiary',
      ]);
    });

    testWidgets('Mark done still warns of the open question', (tester) async {
      await _pump(tester, _Bridge(), _state(_one));
      await _tap(tester, leadButton(kLeadMarkDone));
      await tester.pumpAndSettle();
      expect(find.byType(CarbonModal), findsOneWidget);
      expect(find.textContaining(_first), findsNWidgets(2));
    });

    testWidgets('an open follow-up stays when a question arrives', (
      tester,
    ) async {
      final rig = await _pump(tester, _Bridge(), _state(const []));
      await _tap(tester, leadButton(kLeadFollowUp));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(EditableText).last, 'merge it');
      rig.frame(_state(_one));
      await tester.pumpAndSettle();
      expect(find.text('merge it'), findsOneWidget);
      expect(
        tester
            .widget<EditableText>(find.byType(EditableText).last)
            .focusNode
            .hasFocus,
        isTrue,
      );
      // Only the question's Send is the primary one.
      expect(buttonLooks(tester, labels), [
        '$kLeadQuestionSend: primary',
        '$kLeadQuestionSend: tertiary',
      ]);
      await _tap(tester, leadButton(kLeadCancel));
      await tester.pumpAndSettle();
      expect(leadButton(kLeadFollowUp), findsNothing);
      expect(leadButton(kLeadMarkDone), findsOneWidget);
      expect(_pageFocused(tester), isTrue);
    });
  });

  group('focus when the question leaves', () {
    for (final next in [false, true]) {
      testWidgets('goes to the page${next ? ' as the next arrives' : ''}', (
        tester,
      ) async {
        final rows = [..._one, if (next) _ask('n2', _second, minute: 2)];
        final bridge = _Bridge();
        final rig = await _pump(tester, bridge, _state(rows));
        await leadTabTo(tester, _row(_yes));
        for (var i = 0; i < 3; i++) {
          await tester.sendKeyEvent(LogicalKeyboardKey.tab);
          await tester.pump();
        }
        await tester.sendKeyEvent(LogicalKeyboardKey.enter);
        await tester.pump();
        expect(bridge.answered, hasLength(1));
        rig.frame(_state(rows.sublist(1)));
        await tester.pumpAndSettle();
        expect(_pageFocused(tester), isTrue);
      });
    }

    testWidgets('goes to the page after a send the bridge already had', (
      tester,
    ) async {
      final bridge = _Bridge()..reply = const LeadRefused('ALREADY_ANSWERED');
      final rig = await _pump(tester, bridge, _state(_one));
      await leadTabTo(tester, _row(_yes));
      for (var i = 0; i < 3; i++) {
        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.pump();
      }
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(bridge.answered, hasLength(1));
      rig.frame(_state(const []));
      await tester.pumpAndSettle();
      expect(_pageFocused(tester), isTrue);
    });

    for (final (name, reply, next) in <(String, LeadOutcome, bool)>[
      ('taken', const LeadOk({}), false),
      ('taken, with another waiting', const LeadOk({}), true),
      ('already had', const LeadRefused('ALREADY_ANSWERED'), false),
    ]) {
      testWidgets('goes to the page after typing and a click on Send: $name', (
        tester,
      ) async {
        final rows = [..._one, if (next) _ask('n2', _second, minute: 2)];
        final bridge = _Bridge()..reply = reply;
        final rig = await _pump(tester, bridge, _state(rows));
        await _tap(tester, _row(kLeadSomethingElse));
        await _tap(tester, _page(find.byType(EditableText)));
        await tester.enterText(_page(find.byType(EditableText)), 'later');
        await tester.pump();
        await tester.tap(
          _page(leadButton(kLeadQuestionSend)),
          kind: PointerDeviceKind.mouse,
        );
        await tester.pump();
        expect(bridge.answered, hasLength(1));
        await tester.pump(const Duration(milliseconds: 300));
        rig.frame(_state(rows.sublist(1)));
        await tester.pumpAndSettle();
        expect(_pageFocused(tester), isTrue);
      });
    }

    testWidgets('a click on Send leaves someone typing elsewhere', (
      tester,
    ) async {
      final elsewhere = FocusNode();
      addTearDown(elsewhere.dispose);
      await _pump(
        tester,
        _Bridge(),
        _state(_one),
        above: CarbonTextInput(label: 'Chat', focusNode: elsewhere),
      );
      elsewhere.requestFocus();
      await tester.pump();
      await _tap(tester, _page(leadButton(kLeadQuestionSend)));
      expect(elsewhere.hasPrimaryFocus, isTrue);
    });

    testWidgets('stays with someone typing elsewhere', (tester) async {
      final elsewhere = FocusNode();
      addTearDown(elsewhere.dispose);
      final rig = await _pump(
        tester,
        _Bridge(),
        _state(_one),
        above: CarbonTextInput(label: 'Chat', focusNode: elsewhere),
      );
      await _tap(tester, _page(leadButton(kLeadQuestionSend)));
      elsewhere.requestFocus();
      await tester.pump();
      rig.frame(_state(const []));
      await tester.pumpAndSettle();
      expect(elsewhere.hasPrimaryFocus, isTrue);
    });
  });

  testWidgets('a phone at twice the text size holds it all', (tester) async {
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    final state = _state([
      {
        ..._one.single,
        'ask': leadAskJson(
          questions: [
            {
              'id': 'q1',
              'text':
                  '"Drop inert agy GODEBUG setting" is done on its own branch. '
                  'How should it end?',
              'options': [
                {
                  'id': 'a',
                  'label':
                      'Push the branch and open a pull request into development',
                  'recommended': true,
                },
                {'id': 'b', 'label': 'Leave it on its branch for now'},
              ],
            },
          ],
        ),
      },
    ]);
    await _pump(tester, _Bridge(), state, size: const Size(320, 700));
    final send = _page(leadButton(kLeadQuestionSend));
    await tester.ensureVisible(send);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    final ask = tester.getSize(find.byType(LeadAskChoices));
    expect(tester.getSize(send).width, ask.width);
    expect(tester.getSize(send).height, greaterThanOrEqualTo(44));
    for (var i = 0; i < 3; i++) {
      expect(
        tester.getSize(find.byType(LeadRadioRow).at(i)).height,
        greaterThanOrEqualTo(44),
      );
    }
    // The question scrolls with the page and never inside itself.
    expect(
      _page(find.byType(SingleChildScrollView)),
      findsNothing,
    );
  });

  for (final (scale, width, stacked) in [(1.0, 390.0, false), (2.0, 320.0, true)]) {
    testWidgets('no button label breaks on a phone at $scale x text', (
      tester,
    ) async {
      tester.platformDispatcher.textScaleFactorTestValue = scale;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      final options = [
        {'id': 'a', 'label': 'Yes', 'recommended': true},
        {'id': 'b', 'label': 'No'},
      ];
      final state = _state([
        {
          ..._one.single,
          'ask': leadAskJson(
            questions: [
              {'id': 'q1', 'text': _first, 'options': options},
              {'id': 'q2', 'text': _second, 'options': options},
            ],
          ),
        },
      ]);
      await _pump(tester, _Bridge(), state, size: Size(width, 700));
      await _tap(tester, leadButton(kLeadWizardNext));
      final back = tester.getRect(leadButton(kLeadWizardBack));
      final review = tester.getRect(leadButton(kLeadWizardReviewButton));
      expect(review.width, back.width);
      expect(review.height, back.height);
      expect(review.bottom <= back.top, stacked);
      expect(tester.takeException(), isNull);
    });
  }

  group('painted states', () {
    for (final phone in [false, true]) {
      final at = phone ? 'phone' : 'desktop';
      final size = phone ? const Size(390, 844) : const Size(1000, 900);

      testWidgets('an option on the page ($at)', (tester) async {
        await _pump(tester, _Bridge(), _state(_one), size: size);
        final no = _row('No');
        await tester.ensureVisible(no);
        await tester.pumpAndSettle();
        await expectLeadRowStates(
          tester,
          no,
          phone: phone,
          acted: (how) => expect(_picked(tester, no), isTrue, reason: how),
        );
      });

      testWidgets('the picked option lines up with the page ($at)', (
        tester,
      ) async {
        await _pump(tester, _Bridge(), _state(_one), size: size);
        final yes = _row(_yes);
        await tester.ensureVisible(yes);
        await tester.pumpAndSettle();
        expect(_picked(tester, yes), isTrue);
        expectNoLeadRowFill(tester, yes);
        final c = CarbonTheme.of(tester.element(yes)).colors;
        expect(
          tester.renderObject(yes),
          isNot(paints..rect(color: c.layerSelected01)),
        );
        final question = tester.getRect(find.text(_first));
        final mark = find.descendant(
          of: yes,
          matching: find.byWidgetPredicate(
            (w) =>
                w is DecoratedBox &&
                (w.decoration as BoxDecoration).border != null,
          ),
        );
        expect(tester.getRect(mark).left, question.left);
        expect(
          tester.getRect(yes).top - question.bottom,
          CarbonSpacing.spacing03,
        );
        if (phone) return;
        final mouse = await tester.createGesture(
          kind: PointerDeviceKind.mouse,
        );
        await mouse.addPointer(location: const Offset(-1, -1));
        await mouse.moveTo(tester.getCenter(yes));
        await tester.pump();
        expectLeadRowFill(tester, yes, (c) => c.layerHover01);
        await mouse.removePointer();
      });

      for (final (label, primary) in [
        (kLeadQuestionSend, true),
        (kLeadMarkDone, false),
      ]) {
        testWidgets('$label ($at)', (tester) async {
          final bridge = _Bridge()..reply = const LeadRefused('TASK_BUSY');
          await _pump(tester, bridge, _state(_one), size: size);
          final button = leadButton(label);
          await tester.ensureVisible(button);
          await tester.pumpAndSettle();
          final c = CarbonTheme.of(tester.element(button)).colors;
          final rest = primary ? c.buttonPrimary : const Color(0x00000000);
          final hover = primary
              ? c.buttonPrimaryHover
              : c.buttonTertiaryHover;
          final active = primary
              ? c.buttonPrimaryActive
              : c.buttonTertiaryActive;
          expect(_fill(tester, button), rest);
          if (phone) {
            final finger = await tester.startGesture(tester.getCenter(button));
            await tester.pump(leadHold);
            expect(_fill(tester, button), active);
            await finger.cancel();
            await tester.pump();
            expect(_fill(tester, button), rest);
          } else {
            final mouse = await tester.createGesture(
              kind: PointerDeviceKind.mouse,
            );
            await mouse.addPointer(location: const Offset(-1, -1));
            await mouse.moveTo(tester.getCenter(button));
            await tester.pump();
            expect(_fill(tester, button), hover);
            await mouse.down(tester.getCenter(button));
            await tester.pump(leadHold);
            expect(_fill(tester, button), active);
            await mouse.cancel();
            await mouse.removePointer();
            await tester.pump();
          }
          // Only the keyboard draws the ring, and each key acts once.
          bool ringed() => find
              .descendant(
                of: button,
                matching: find.byWidgetPredicate(
                  (w) => w is CarbonFocusRing && w.visible,
                ),
              )
              .evaluate()
              .isNotEmpty;
          expect(ringed(), isFalse);
          for (var i = 0; i < 30 && !ringed(); i++) {
            await tester.sendKeyEvent(LogicalKeyboardKey.tab);
            await tester.pump();
          }
          expect(ringed(), isTrue);
          if (!primary) {
            expect(_fill(tester, button), c.buttonTertiary);
            return;
          }
          for (final key in [
            LogicalKeyboardKey.enter,
            LogicalKeyboardKey.space,
          ]) {
            final before = bridge.answered.length;
            await tester.sendKeyEvent(key);
            await tester.pump();
            expect(bridge.answered, hasLength(before + 1));
          }
          await tester.pumpAndSettle(const Duration(seconds: 10));
        });
      }
    }
  });
}

bool _pageFocused(WidgetTester tester) =>
    Focus.of(tester.element(find.text(kLeadResultHeading))).hasPrimaryFocus;
