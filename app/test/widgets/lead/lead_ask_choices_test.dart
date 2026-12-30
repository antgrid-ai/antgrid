import 'dart:async';

import 'package:antgrid/design/ab_carbon.dart';
import 'package:antgrid/design/ab_theme.dart';
import 'package:antgrid/lead/lead_strings.dart';
import 'package:antgrid/lead/lead_stepper_strings.dart';
import 'package:antgrid/lead/lead_ui_api.dart';
import 'package:antgrid/models/lead_state.dart';
import 'package:antgrid/widgets/lead/lead_ask_choices.dart';
import 'package:antgrid/widgets/lead/lead_needs_you_card.dart';
import 'package:antgrid/widgets/lead/lead_question_choices.dart';
import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../helpers/toast_host.dart';
import '../../lead/lead_fixtures.dart';
import 'lead_row_states.dart';

const _desktop = Size(1000, 800);
const _phone = Size(390, 844);

LeadStateModel _state([Map<String, Object?>? ask]) => leadStateFixture(
  approvals: const [],
  needsYou: [
    leadNeedsYouJson(
      id: 'lq',
      kind: 'lead_question',
      taskId: null,
      ask: ask ?? leadAskJson(),
    ),
  ],
);

/// Two questions with nothing recommended, so both have to be answered.
Map<String, Object?> _twoAsk() => leadAskJson(
  questions: [
    for (final (id, text) in [('q1', 'First?'), ('q2', 'Second?')])
      {
        'id': id,
        'text': text,
        'options': [
          {'id': 'a', 'label': '$id-yes'},
          {'id': 'b', 'label': '$id-no'},
        ],
      },
  ],
);

/// The task page's way of showing the question: in a scroll view, on its own.
Widget _page(LeadStateModel s) => LeadAskChoices(item: s.needsYou.single);

Widget _card(LeadStateModel s) =>
    LeadNeedsYouCard(item: s.needsYou.single, state: s);

Future<void> _mount(
  WidgetTester tester,
  Widget child, {
  Size size = _desktop,
  List<Map<String, Object?>>? sent,
  LeadOutcome Function(Map<String, Object?>)? reply,
  Future<void>? gate,
  LeadStateModel? state,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    ProviderScope(
      overrides: leadTestOverrides(
        state: state ?? _state(),
        sentLog: sent,
        reply: reply,
        gate: gate,
      ),
      child: MaterialApp(
        theme: buildAbTheme(),
        builder: appToastHostBuilder,
        home: Scaffold(
          body: AbCarbonScope(
            density: size.width < 600
                ? CarbonDensity.touch
                : CarbonDensity.compact,
            child: SingleChildScrollView(child: child),
          ),
        ),
      ),
    ),
  );
  await tester.pump();
  await tester.pump();
}

Finder _button(String label) =>
    find.byWidgetPredicate((w) => w is CarbonButton && w.label == label);

CarbonButton _buttonOf(WidgetTester tester, String label) =>
    tester.widget<CarbonButton>(_button(label));

Finder _row(String label) =>
    find.byWidgetPredicate((w) => w is LeadRadioRow && w.label == label);

bool _picked(WidgetTester tester, String label) =>
    tester.widget<LeadRadioRow>(_row(label).first).selected;

void main() {
  setUp(debugResetCarbonInputModality);

  for (final size in [_desktop, _phone]) {
    final at = size == _phone ? 'phone' : 'desktop';
    testWidgets('the card and a scrolling page send the same request ($at)', (
      tester,
    ) async {
      final state = _state();
      final fromCard = <Map<String, Object?>>[];
      final fromPage = <Map<String, Object?>>[];
      for (final (build, log) in [(_card, fromCard), (_page, fromPage)]) {
        await tester.pumpWidget(const SizedBox());
        await _mount(
          tester,
          build(state),
          size: size,
          sent: log,
          state: state,
        );
        await tester.tap(_row('main'));
        await tester.pump();
        await tester.tap(_button(kLeadQuestionSend));
        await tester.pump();
      }
      expect(fromPage, fromCard);
      expect(fromPage.single, {
        'kind': 'answer_needs_you',
        'needsYouId': 'lq',
        'choice': 'answer',
        'answers': [
          {'questionId': 'q1', 'optionId': 'b'},
        ],
      });
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('with several questions Send waits for every answer', (
    tester,
  ) async {
    final sent = <Map<String, Object?>>[];
    final state = _state(_twoAsk());
    await _mount(tester, _page(state), sent: sent, state: state);
    expect(_buttonOf(tester, kLeadWizardNext).onPressed, isNull);
    await tester.tap(_row('q1-yes'));
    await tester.pump();
    await tester.tap(_button(kLeadWizardNext));
    await tester.pump();
    expect(_buttonOf(tester, kLeadWizardReviewButton).onPressed, isNull);
    await tester.tap(_row(kLeadSomethingElse));
    await tester.pump();
    expect(_buttonOf(tester, kLeadWizardReviewButton).onPressed, isNull);
    await tester.enterText(find.byType(TextField), 'later');
    await tester.pump();
    await tester.tap(_button(kLeadWizardReviewButton));
    await tester.pump();
    await tester.tap(_button(kLeadAskSend));
    await tester.pump();
    expect(sent.single['answers'], [
      {'questionId': 'q1', 'optionId': 'a'},
      {'questionId': 'q2', 'text': 'later'},
    ]);
  });

  testWidgets('a send in flight holds every copy and goes out once', (
    tester,
  ) async {
    final sent = <Map<String, Object?>>[];
    final gate = Completer<void>();
    final state = _state();
    await _mount(
      tester,
      Column(children: [_card(state), _page(state)]),
      sent: sent,
      gate: gate.future,
      state: state,
    );
    final send = _button(kLeadQuestionSend);
    await tester.tap(send.first);
    await tester.pump();
    expect(tester.widget<CarbonButton>(send.first).busy, isTrue);
    await tester.tap(send.first, warnIfMissed: false);
    await tester.tap(send.last, warnIfMissed: false);
    await tester.tap(_row('main').last, warnIfMissed: false);
    await tester.pump();
    expect(sent, hasLength(1));
    expect(_picked(tester, 'main'), isFalse);
    for (final row in tester.widgetList<LeadRadioRow>(find.byType(LeadRadioRow))) {
      expect(row.onPressed, isNull);
    }
    gate.complete();
    await tester.pump();
    // Accepted, but the item has not left yet: a press now would send twice.
    for (final button in [send.first, send.last]) {
      expect(tester.widget<CarbonButton>(button).busy, isTrue);
      await tester.tap(button, warnIfMissed: false);
    }
    await tester.pump();
    expect(sent, hasLength(1));
  });

  testWidgets('a failed send keeps the choice and says why', (tester) async {
    final state = _state();
    await _mount(
      tester,
      _page(state),
      state: state,
      reply: (_) => const LeadRefused('TASK_BUSY'),
    );
    await tester.tap(_row('main'));
    await tester.pump();
    await tester.tap(_button(kLeadQuestionSend));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text(kLeadTaskBusy), findsOneWidget);
    expect(_picked(tester, 'main'), isTrue);
    expect(_buttonOf(tester, kLeadQuestionSend).onPressed, isNotNull);
    await tester.pumpAndSettle(const Duration(seconds: 10));
  });

  testWidgets('an answer given elsewhere reads as a notice, not an error', (
    tester,
  ) async {
    final sent = <Map<String, Object?>>[];
    final state = _state();
    await _mount(
      tester,
      _page(state),
      sent: sent,
      state: state,
      reply: (_) => const LeadRefused('ALREADY_ANSWERED'),
    );
    await tester.tap(_button(kLeadQuestionSend));
    await tester.pump();
    await tester.pump();
    expect(find.text(kLeadAskAnswered), findsOneWidget);
    expect(find.text(kLeadRequestRefused), findsNothing);
    expect(_buttonOf(tester, kLeadQuestionSend).onPressed, isNull);
    expect(_buttonOf(tester, kLeadQuestionSend).busy, isFalse);
    expect(tester.widget<LeadRadioRow>(_row('main')).onPressed, isNull);
    expect(sent, hasLength(1));
  });

  testWidgets('an item resolved while the user types just goes away', (
    tester,
  ) async {
    final state = _state();
    final shown = ValueNotifier(true);
    addTearDown(shown.dispose);
    await _mount(
      tester,
      ValueListenableBuilder<bool>(
        valueListenable: shown,
        builder: (_, on, _) => on ? _page(state) : const SizedBox(),
      ),
      state: state,
    );
    await tester.tap(_row(kLeadSomethingElse));
    await tester.pump();
    await tester.enterText(find.byType(TextField), 'half an ans');
    shown.value = false;
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.byType(LeadQuestionChoices), findsNothing);
  });

  testWidgets('a withdrawn question draws no controls', (tester) async {
    final state = _state(leadAskJson(withdrawnBy: 'lead'));
    await _mount(tester, _page(state), state: state);
    expect(find.byType(LeadQuestionChoices), findsNothing);
  });

  testWidgets('two copies on screen share one draft, and it outlives both', (
    tester,
  ) async {
    final sent = <Map<String, Object?>>[];
    final state = _state();
    final both = ValueNotifier(2);
    addTearDown(both.dispose);
    await _mount(
      tester,
      ValueListenableBuilder<int>(
        valueListenable: both,
        builder: (_, n, _) => Column(
          children: [if (n > 1) _card(state), if (n > 0) _page(state)],
        ),
      ),
      sent: sent,
      state: state,
    );
    await tester.tap(_row(kLeadSomethingElse).first);
    await tester.pump();
    await tester.enterText(find.byType(TextField).first, 'a new branch');
    await tester.pump();
    final fields = tester.widgetList<TextField>(find.byType(TextField));
    expect([for (final f in fields) f.controller!.text], [
      'a new branch',
      'a new branch',
    ]);
    expect(
      tester.widget<CarbonButton>(_button(kLeadQuestionSend).last).onPressed,
      isNotNull,
    );
    both.value = 0;
    await tester.pump();
    both.value = 1;
    await tester.pump();
    expect(find.text('a new branch'), findsOneWidget);
    await tester.tap(_button(kLeadQuestionSend));
    await tester.pump();
    expect(sent.single['answers'], [
      {'questionId': 'q1', 'text': 'a new branch'},
    ]);
  });

  for (final phone in [false, true]) {
    final at = phone ? 'phone' : 'desktop';
    testWidgets('an option row shows each of its states ($at)', (tester) async {
      var acted = 0;
      var expected = 0;
      await _mount(
        tester,
        LeadRadioRow(label: 'main', selected: false, onPressed: () => acted++),
        size: phone ? _phone : _desktop,
      );
      await expectLeadRowStates(
        tester,
        find.byType(LeadRadioRow),
        phone: phone,
        acted: (how) => expect(acted, ++expected, reason: how),
      );
    });
  }

  testWidgets('a picked option in a card shows its hover too', (tester) async {
    await _mount(
      tester,
      LeadRadioRow(label: 'main', selected: true, onPressed: () {}),
    );
    final row = find.byType(LeadRadioRow);
    expectLeadRowFill(tester, row, (c) => c.layerSelected01);
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: const Offset(-1, -1));
    await mouse.moveTo(tester.getCenter(row));
    await tester.pump();
    expectLeadRowFill(tester, row, (c) => c.layerSelectedHover01);
  });

  testWidgets('the arrow keys go on from an option that was clicked', (
    tester,
  ) async {
    final state = _state();
    await _mount(tester, _page(state), state: state);
    await leadTabTo(tester, _row('development (recommended)'));
    await tester.tap(_row('main'), kind: PointerDeviceKind.mouse);
    await tester.pump();
    expect(_picked(tester, 'main'), isTrue);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pump();
    expect(_picked(tester, kLeadSomethingElse), isTrue);
  });

  testWidgets('a disabled option has no hover, no click cursor and grey text', (
    tester,
  ) async {
    await _mount(
      tester,
      const LeadRadioRow(
        label: 'main',
        detail: 'The usual one',
        selected: false,
        onPressed: null,
      ),
    );
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: const Offset(-1, -1));
    await mouse.moveTo(tester.getCenter(find.byType(LeadRadioRow)));
    await tester.pump();
    expectNoLeadRowFill(tester, find.byType(LeadRadioRow));
    expect(
      RendererBinding.instance.mouseTracker.debugDeviceActiveCursor(1),
      SystemMouseCursors.basic,
    );
    final c = CarbonTheme.of(tester.element(find.text('main'))).colors;
    for (final text in ['main', 'The usual one']) {
      expect(
        tester.widget<Text>(find.text(text)).style!.color,
        c.textDisabled,
      );
    }
  });

  testWidgets('arrow keys move through one question and pick', (tester) async {
    final state = _state();
    await _mount(tester, _page(state), state: state);
    await leadTabTo(tester, _row('development (recommended)'));
    Future<void> press(LogicalKeyboardKey key) async {
      await tester.sendKeyEvent(key);
      await tester.pump();
    }

    await press(LogicalKeyboardKey.arrowDown);
    expect(_picked(tester, 'main'), isTrue);
    await press(LogicalKeyboardKey.arrowDown);
    expect(_picked(tester, kLeadSomethingElse), isTrue);
    await press(LogicalKeyboardKey.arrowDown);
    expect(_picked(tester, 'development (recommended)'), isTrue);
    await press(LogicalKeyboardKey.arrowUp);
    expect(_picked(tester, kLeadSomethingElse), isTrue);
  });

  testWidgets('arrow keys that pass another option keep the typed answer', (
    tester,
  ) async {
    final state = _state();
    await _mount(tester, _page(state), state: state);
    await tester.tap(_row(kLeadSomethingElse));
    await tester.pump();
    await tester.enterText(find.byType(EditableText), 'a long answer');
    await leadTabTo(tester, _row(kLeadSomethingElse));
    for (final key in [
      LogicalKeyboardKey.arrowUp,
      LogicalKeyboardKey.arrowDown,
    ]) {
      await tester.sendKeyEvent(key);
      await tester.pump();
    }
    expect(_picked(tester, kLeadSomethingElse), isTrue);
    expect(find.text('a long answer'), findsOneWidget);
  });

  testWidgets('a drag that scrolls picks nothing', (tester) async {
    final state = _state();
    await _mount(
      tester,
      Column(children: [_page(state), const SizedBox(height: 900)]),
      size: _phone,
      state: state,
    );
    await tester.drag(_row('main'), const Offset(0, -100));
    await tester.pumpAndSettle();
    expect(_picked(tester, 'main'), isFalse);
  });
}
