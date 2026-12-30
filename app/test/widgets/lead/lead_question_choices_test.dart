import 'dart:ui' show PointerDeviceKind, Tristate;

import 'package:antgrid/design/ab_carbon.dart';
import 'package:antgrid/design/ab_theme.dart';
import 'package:antgrid/widgets/lead/lead_question_choices.dart';
import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'lead_row_states.dart';

const _one = [
  LeadChoiceQuestion(
    id: 'q1',
    text: 'Which store?',
    options: [
      LeadChoiceOption(id: 'a', label: 'Postgres', detail: 'Hosted'),
      LeadChoiceOption(id: 'b', label: 'SQLite', recommended: true),
    ],
  ),
];

const _three = [
  LeadChoiceQuestion(
    id: 'q1',
    text: 'First?',
    options: [
      LeadChoiceOption(id: 'a', label: 'Red', recommended: true),
      LeadChoiceOption(id: 'b', label: 'Blue'),
    ],
  ),
  LeadChoiceQuestion(
    id: 'q2',
    text: 'Second?',
    options: [
      LeadChoiceOption(id: 'a', label: 'Small'),
      LeadChoiceOption(id: 'b', label: 'Large'),
    ],
  ),
  LeadChoiceQuestion(
    id: 'q3',
    text: 'Third?',
    options: [
      LeadChoiceOption(id: 'a', label: 'Now'),
      LeadChoiceOption(id: 'b', label: 'Later'),
    ],
  ),
];

Future<void> _mount(
  WidgetTester tester,
  Widget child, {
  Size size = const Size(1000, 800),
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      theme: buildAbTheme(),
      home: Scaffold(
        body: AbCarbonScope(
          density: size.width < 600
              ? CarbonDensity.touch
              : CarbonDensity.compact,
          child: SingleChildScrollView(child: child),
        ),
      ),
    ),
  );
  await tester.pump();
  await tester.pump();
}

Finder _send(String label) =>
    find.byWidgetPredicate((w) => w is CarbonButton && w.label == label);

Finder _row(String label) =>
    find.byWidgetPredicate((w) => w is LeadRadioRow && w.label == label);

bool _picked(WidgetTester tester, String label) =>
    tester.widget<LeadRadioRow>(_row(label)).selected;

void main() {
  setUp(debugResetCarbonInputModality);

  testWidgets('a remount under the same bucket restores the pick, the typed '
      'text and the step', (tester) async {
    final semantics = tester.ensureSemantics();
    final bucket = PageStorageBucket();
    Widget choices() => PageStorage(
      bucket: bucket,
      child: LeadQuestionChoices(
        draftKey: 'card-1',
        questions: _three,
        sendLabel: 'Send',
        onSend: (_) {},
      ),
    );
    await _mount(tester, choices());
    await tester.tap(find.text('Blue'));
    await tester.pump();
    await tester.tap(_send('Next'));
    await tester.pump();
    await tester.tap(find.text('Something else'));
    await tester.pump();
    await tester.enterText(find.byType(EditableText), 'Huge');
    await tester.pump();
    expect(find.text('Second?'), findsOneWidget);

    await tester.pumpWidget(const SizedBox());
    await _mount(tester, choices());
    expect(find.text('Second?'), findsOneWidget);
    expect(find.text('Huge'), findsOneWidget);
    await tester.tap(_send('Back'));
    await tester.pump();
    expect(find.text('First?'), findsOneWidget);
    final blue = tester
        .getSemantics(
          find
              .ancestor(
                of: find.text('Blue'),
                matching: find.byType(CarbonInteraction),
              )
              .first,
        )
        .getSemanticsData();
    expect(blue.flagsCollection.isSelected, Tristate.isTrue);
    semantics.dispose();
  });

  testWidgets('without a draft key nothing is kept across a remount', (
    tester,
  ) async {
    final bucket = PageStorageBucket();
    Widget choices() => PageStorage(
      bucket: bucket,
      child: LeadQuestionChoices(
        questions: _three,
        sendLabel: 'Send',
        onSend: (_) {},
      ),
    );
    await _mount(tester, choices());
    await tester.tap(_send('Next'));
    await tester.pump();
    await tester.pumpWidget(const SizedBox());
    await _mount(tester, choices());
    expect(find.text('First?'), findsOneWidget);
  });

  testWidgets('the recommended option is preselected and labelled', (
    tester,
  ) async {
    List<LeadChoiceAnswer>? sent;
    await _mount(
      tester,
      LeadQuestionChoices(
        questions: _one,
        sendLabel: 'Send',
        onSend: (a) => sent = a,
      ),
    );
    expect(find.text('SQLite (recommended)'), findsOneWidget);
    expect(find.text('Postgres'), findsOneWidget);
    expect(find.text('Hosted'), findsOneWidget);
    expect(find.textContaining('(recommended)'), findsOneWidget);
    expect(find.textContaining('Question 1 of'), findsNothing);
    expect(tester.widget<CarbonButton>(_send('Send')).onPressed, isNotNull);
    await tester.tap(_send('Send'));
    expect(sent!.single.optionId, 'b');
    expect(sent!.single.text, isNull);
  });

  testWidgets('a typed answer and a pick replace each other', (
    tester,
  ) async {
    List<LeadChoiceAnswer>? sent;
    await _mount(
      tester,
      LeadQuestionChoices(
        questions: _one,
        sendLabel: 'Send',
        onSend: (a) => sent = a,
      ),
    );
    expect(find.byType(EditableText), findsNothing);
    await tester.tap(find.text('Something else'));
    await tester.pump();
    await tester.enterText(find.byType(EditableText), 'Neither');
    await tester.pump();
    await tester.tap(_send('Send'));
    expect(sent!.single.text, 'Neither');
    expect(sent!.single.optionId, isNull);

    await tester.tap(find.text('Postgres'));
    await tester.pump();
    expect(find.byType(EditableText), findsNothing);
    await tester.tap(_send('Send'));
    expect(sent!.single.optionId, 'a');
    expect(sent!.single.text, isNull);
  });

  testWidgets('blank text without a pick keeps Send disabled', (tester) async {
    const noRec = [
      LeadChoiceQuestion(
        id: 'q1',
        text: 'Which?',
        options: [
          LeadChoiceOption(id: 'a', label: 'One'),
          LeadChoiceOption(id: 'b', label: 'Two'),
        ],
      ),
    ];
    final changes = <List<LeadChoiceAnswer>?>[];
    await _mount(
      tester,
      LeadQuestionChoices(
        questions: noRec,
        sendLabel: 'Send',
        onSend: (_) {},
        onChanged: changes.add,
      ),
    );
    expect(tester.widget<CarbonButton>(_send('Send')).onPressed, isNull);
    expect(changes.last, isNull);
    await tester.tap(find.text('Something else'));
    await tester.pump();
    expect(tester.widget<CarbonButton>(_send('Send')).onPressed, isNull);
    await tester.enterText(find.byType(EditableText), '   ');
    await tester.pump();
    expect(tester.widget<CarbonButton>(_send('Send')).onPressed, isNull);
    await tester.tap(find.text('Two'));
    await tester.pump();
    expect(tester.widget<CarbonButton>(_send('Send')).onPressed, isNotNull);
    expect(changes.last!.single.optionId, 'b');
  });

  Finder step(String label) => find.byWidgetPredicate(
    (w) => w is CarbonButton && w.label == label,
  );

  testWidgets('several questions are a wizard: one a step, then a review', (
    tester,
  ) async {
    List<LeadChoiceAnswer>? sent;
    final handle = tester.ensureSemantics();
    await _mount(
      tester,
      LeadQuestionChoices(
        questions: _three,
        sendLabel: 'Send answers',
        note: 'A note',
        onSend: (a) => sent = a,
      ),
    );
    expect(find.text('Question 1 of 3'), findsOneWidget);
    expect(find.text('First?'), findsOneWidget);
    expect(find.text('Second?'), findsNothing);
    expect(find.text('A note'), findsNothing);
    expect(_send('Send answers'), findsNothing);
    expect(step('Back'), findsNothing);
    for (final label in ['Step 1 of 3', 'Step 2 of 3', 'Step 3 of 3', 'Review, after 3 questions']) {
      expect(find.bySemanticsLabel(label), findsOneWidget);
    }
    expect(tester.widget<CarbonButton>(step('Next')).onPressed, isNotNull);

    await tester.tap(step('Next'));
    await tester.pump();
    expect(find.text('Question 2 of 3'), findsOneWidget);
    expect(find.text('First?'), findsNothing);
    expect(tester.widget<CarbonButton>(step('Next')).onPressed, isNull);
    await tester.tap(find.text('Large'));
    await tester.pump();
    await tester.tap(step('Next'));
    await tester.pump();
    expect(step('Next'), findsNothing);
    await tester.tap(find.text('Now'));
    await tester.pump();
    await tester.tap(step('Review answers'));
    await tester.pump();

    expect(find.text('Check your answers'), findsOneWidget);
    expect(find.text('A note'), findsOneWidget);
    expect(find.text('Red'), findsOneWidget);
    expect(find.text('Large'), findsOneWidget);
    expect(find.text('Now'), findsOneWidget);
    await tester.tap(_send('Send answers'));
    expect([for (final a in sent!) '${a.questionId}:${a.optionId}'], [
      'q1:a',
      'q2:b',
      'q3:a',
    ]);
    handle.dispose();
  });

  testWidgets('Back keeps the picks and Change on the review jumps to a step', (
    tester,
  ) async {
    await _mount(
      tester,
      LeadQuestionChoices(
        questions: _three,
        sendLabel: 'Send answers',
        onSend: (_) {},
      ),
    );
    await tester.tap(step('Next'));
    await tester.pump();
    await tester.tap(find.text('Large'));
    await tester.pump();
    await tester.tap(step('Back'));
    await tester.pump();
    expect(find.text('First?'), findsOneWidget);
    expect(find.text('Red (recommended)'), findsOneWidget);
    await tester.tap(step('Next'));
    await tester.pump();
    await tester.tap(step('Next'));
    await tester.pump();
    await tester.tap(find.text('Later'));
    await tester.pump();
    await tester.tap(step('Review answers'));
    await tester.pump();
    await tester.tap(find.text('Change').at(1));
    await tester.pump();
    expect(find.text('Question 2 of 3'), findsOneWidget);
    expect(find.text('Large'), findsOneWidget);
  });

  testWidgets('Something else in a wizard step is the typed answer', (
    tester,
  ) async {
    List<LeadChoiceAnswer>? sent;
    await _mount(
      tester,
      LeadQuestionChoices(
        questions: _three,
        sendLabel: 'Send answers',
        onSend: (a) => sent = a,
      ),
    );
    await tester.tap(step('Next'));
    await tester.pump();
    await tester.tap(find.text('Something else'));
    await tester.pump();
    expect(tester.widget<CarbonButton>(step('Next')).onPressed, isNull);
    await tester.enterText(find.byType(EditableText), 'Medium');
    await tester.pump();
    await tester.tap(step('Next'));
    await tester.pump();
    await tester.tap(find.text('Later'));
    await tester.pump();
    await tester.tap(step('Review answers'));
    await tester.pump();
    expect(find.text('Medium'), findsOneWidget);
    await tester.tap(_send('Send answers'));
    expect(sent![1].text, 'Medium');
    expect(sent![1].optionId, isNull);
  });

  testWidgets('without onSend every question shows at once, for a parent that '
      'confirms elsewhere', (tester) async {
    await _mount(
      tester,
      const LeadQuestionChoices(questions: _three, sendLabel: 'Send answers'),
    );
    expect(find.text('Question 1 of 3'), findsOneWidget);
    expect(find.text('Question 2 of 3'), findsOneWidget);
    expect(find.text('Question 3 of 3'), findsOneWidget);
    expect(find.byType(CarbonButton), findsNothing);
  });

  testWidgets('the picked option is announced as selected', (tester) async {
    final handle = tester.ensureSemantics();
    await _mount(
      tester,
      LeadQuestionChoices(
        questions: _one,
        sendLabel: 'Send',
        onSend: (_) {},
      ),
    );
    SemanticsData tile(String text) => tester
        .getSemantics(
          find.ancestor(of: find.text(text), matching: find.byType(CarbonInteraction)).first,
        )
        .getSemanticsData();
    expect(tile('SQLite (recommended)').flagsCollection.isSelected, Tristate.isTrue);
    expect(tile('Postgres').flagsCollection.isSelected, Tristate.isFalse);
    expect(tile('Postgres').label, contains('Hosted'));
    expect(tile('Postgres').flagsCollection.isInMutuallyExclusiveGroup, isTrue);
    await tester.tap(find.text('Postgres'));
    await tester.pump();
    expect(tile('Postgres').flagsCollection.isSelected, Tristate.isTrue);
    expect(tile('SQLite (recommended)').flagsCollection.isSelected, Tristate.isFalse);
    handle.dispose();
  });

  testWidgets('a question that arrives on rebuild gets its recommended pick', (
    tester,
  ) async {
    final changes = <List<LeadChoiceAnswer>?>[];
    Widget build(List<LeadChoiceQuestion> qs) => LeadQuestionChoices(
      questions: qs,
      sendLabel: 'Send',
      onSend: (_) {},
      onChanged: changes.add,
    );
    await _mount(tester, build(_one));
    expect(changes.last!.single.optionId, 'b');
    await _mount(
      tester,
      build(const [
        LeadChoiceQuestion(
          id: 'q2',
          text: 'Which port?',
          options: [
            LeadChoiceOption(id: 'x', label: '80'),
            LeadChoiceOption(id: 'y', label: '8080', recommended: true),
          ],
        ),
      ]),
    );
    expect(find.text('8080 (recommended)'), findsOneWidget);
    expect(tester.widget<CarbonButton>(_send('Send')).onPressed, isNotNull);
    expect(changes.last!.single.questionId, 'q2');
    expect(changes.last!.single.optionId, 'y');
  });

  testWidgets('one question puts Send first on the left, a wizard puts Next '
      'last on the right', (tester) async {
    final own = CarbonButton(
      label: 'Own',
      kind: CarbonButtonKind.ghost,
      onPressed: () {},
    );
    Widget choices(List<LeadChoiceQuestion> questions) => LeadQuestionChoices(
      key: ValueKey(questions.length),
      questions: questions,
      sendLabel: 'Send',
      extraButtons: [own],
      onSend: (_) {},
    );
    Rect rect(String label) => tester.getRect(_send(label));

    await _mount(tester, choices(_one));
    expect(rect('Send').left, 0);
    expect(rect('Send').right, lessThan(rect('Own').left));

    await _mount(tester, choices(_three));
    expect(rect('Own').right, lessThan(rect('Next').left));
    expect(rect('Next').right, 1000);
  });

  testWidgets('without onSend there is no Send button', (tester) async {
    await _mount(
      tester,
      const LeadQuestionChoices(questions: _one, sendLabel: 'Send'),
    );
    expect(find.byType(CarbonButton), findsNothing);
  });

  testWidgets('phone tiles and the Send button are at least 44pt', (
    tester,
  ) async {
    await _mount(
      tester,
      LeadQuestionChoices(
        questions: _one,
        sendLabel: 'Send',
        onSend: (_) {},
      ),
      size: const Size(390, 844),
    );
    final rows = find.byType(LeadRadioRow);
    expect(rows, findsNWidgets(3));
    for (final row in rows.evaluate()) {
      expect(row.size!.height, greaterThanOrEqualTo(44));
    }
    final button = tester.getSize(_send('Send'));
    expect(button.height, greaterThanOrEqualTo(44));
    expect(button.width, greaterThan(300));
  });

  for (final (at, phone, onPage) in [
    ('on a card', false, false),
    ('on a page', false, true),
    ('on a phone card', true, false),
    ('on a phone page', true, true),
  ]) {
    testWidgets('an option $at shows each of its states', (tester) async {
      var acted = 0;
      var expected = 0;
      await _mount(
        tester,
        Padding(
          padding: const EdgeInsets.all(CarbonSpacing.spacing05),
          child: LeadRadioRow(
            label: 'main',
            selected: false,
            bleeds: onPage,
            onPressed: () => acted++,
          ),
        ),
        size: phone ? const Size(390, 844) : const Size(1000, 800),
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
      expect(tester.widget<Text>(find.text(text)).style!.color, c.textDisabled);
    }
  });

  testWidgets('the arrow keys pick, go round, start from a clicked option and '
      'keep the typed answer', (tester) async {
    await _mount(
      tester,
      LeadQuestionChoices(questions: _one, sendLabel: 'Send', onSend: (_) {}),
    );
    Future<void> press(LogicalKeyboardKey key, String picked) async {
      await tester.sendKeyEvent(key);
      await tester.pump();
      expect(_picked(tester, picked), isTrue, reason: picked);
    }

    const postgres = 'Postgres';
    const sqlite = 'SQLite (recommended)';
    const typed = 'Something else';
    await leadTabTo(tester, _row(sqlite));
    await press(LogicalKeyboardKey.arrowDown, typed);
    await press(LogicalKeyboardKey.arrowDown, postgres);
    await press(LogicalKeyboardKey.arrowUp, typed);
    await tester.tap(_row(postgres), kind: PointerDeviceKind.mouse);
    await tester.pump();
    await press(LogicalKeyboardKey.arrowDown, sqlite);

    await tester.tap(_row(typed));
    await tester.pump();
    await tester.enterText(find.byType(EditableText), 'a long answer');
    await leadTabTo(tester, _row(typed));
    await press(LogicalKeyboardKey.arrowUp, sqlite);
    await press(LogicalKeyboardKey.arrowDown, typed);
    expect(find.text('a long answer'), findsOneWidget);
  });
}
