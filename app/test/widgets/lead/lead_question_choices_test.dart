import 'dart:ui' show Tristate;

import 'package:antgrid/design/ab_carbon.dart';
import 'package:antgrid/design/ab_theme.dart';
import 'package:antgrid/widgets/lead/lead_question_choices.dart';
import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';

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

void main() {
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

  testWidgets('typing clears the pick and picking clears the text', (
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
    await tester.enterText(find.byType(EditableText), 'Neither');
    await tester.pump();
    await tester.tap(_send('Send'));
    expect(sent!.single.text, 'Neither');
    expect(sent!.single.optionId, isNull);

    await tester.tap(find.text('Postgres'));
    await tester.pump();
    expect(
      tester.widget<EditableText>(find.byType(EditableText)).controller.text,
      isEmpty,
    );
    await tester.tap(_send('Send'));
    expect(sent!.single.optionId, 'a');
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
    await tester.enterText(find.byType(EditableText), '   ');
    await tester.pump();
    expect(tester.widget<CarbonButton>(_send('Send')).onPressed, isNull);
    await tester.tap(find.text('Two'));
    await tester.pump();
    expect(tester.widget<CarbonButton>(_send('Send')).onPressed, isNotNull);
    expect(changes.last!.single.optionId, 'b');
  });

  testWidgets('several questions are numbered and need every answer', (
    tester,
  ) async {
    List<LeadChoiceAnswer>? sent;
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
    expect(find.text('Question 2 of 3'), findsOneWidget);
    expect(find.text('Question 3 of 3'), findsOneWidget);
    expect(find.text('A note'), findsOneWidget);
    expect(
      tester.widget<CarbonButton>(_send('Send answers')).onPressed,
      isNull,
    );
    await tester.tap(find.text('Large'));
    await tester.pump();
    expect(
      tester.widget<CarbonButton>(_send('Send answers')).onPressed,
      isNull,
    );
    await tester.tap(find.text('Now'));
    await tester.pump();
    await tester.tap(_send('Send answers'));
    expect([for (final a in sent!) '${a.questionId}:${a.optionId}'], [
      'q1:a',
      'q2:b',
      'q3:a',
    ]);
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
          find.ancestor(of: find.text(text), matching: find.byType(MergeSemantics)),
        )
        .getSemanticsData();
    expect(tile('SQLite (recommended)').flagsCollection.isSelected, Tristate.isTrue);
    expect(tile('Postgres').flagsCollection.isSelected, Tristate.isFalse);
    expect(tile('Postgres').label, contains('Hosted'));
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
    for (final t in tester.widgetList<CarbonClickableTile>(
      find.byType(CarbonClickableTile),
    )) {
      expect(
        tester.getSize(find.byWidget(t)).height,
        greaterThanOrEqualTo(44),
      );
    }
    final button = tester.getSize(_send('Send'));
    expect(button.height, greaterThanOrEqualTo(44));
    expect(button.width, greaterThan(300));
  });
}
