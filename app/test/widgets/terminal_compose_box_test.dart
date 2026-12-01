import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:antgrid/design/ab_carbon.dart';
import 'package:antgrid/design/ab_theme.dart';
import 'package:antgrid/widgets/composer/carbon_prompt_parts.dart';
import 'package:antgrid/widgets/terminal_compose_box.dart';

void main() {
  late TextEditingController draft;
  late FocusNode focus;
  final sent = <String>[];
  var direct = 0;

  setUp(() {
    draft = TextEditingController();
    focus = FocusNode();
    sent.clear();
    direct = 0;
  });
  tearDown(() {
    draft.dispose();
    focus.dispose();
  });

  Future<void> pump(WidgetTester tester, {int maxLines = 10}) =>
      tester.pumpWidget(
        MaterialApp(
          theme: buildAbTheme(),
          home: Scaffold(
            body: Align(
              alignment: Alignment.bottomCenter,
              child: SizedBox(
                width: 400,
                child: AbCarbonScope(
                  child: TerminalComposeBox(
                    draft: draft,
                    focusNode: focus,
                    maxLines: maxLines,
                    onSend: sent.add,
                    onDirectInput: () => direct++,
                  ),
                ),
              ),
            ),
          ),
        ),
      );

  Finder send() => find.byType(CarbonComposerSendKey);
  Finder directKey() => find.bySemanticsLabel('Type directly in terminal');

  // Measured rather than read off the widget: a field once carried a large
  // maxLines while its box held it at a single row's height, so nothing past
  // the first line was ever visible.
  testWidgets('the box grows with each line of the draft', (tester) async {
    await pump(tester);
    double boxHeight() =>
        tester.getSize(find.byType(TerminalComposeBox)).height;

    // Baseline from a one-line draft, not the empty box: the empty box also
    // shows the labelled direct-input key, and the test font's double-width
    // glyphs can wrap the placeholder beside it.
    await tester.enterText(find.byType(TextField), 'one');
    await tester.pump();
    final oneLine = boxHeight();
    await tester.enterText(
      find.byType(TextField),
      'one\ntwo\nthree\nfour\nfive\nsix',
    );
    await tester.pump();
    expect(boxHeight(), greaterThan(oneLine));

    await tester.enterText(find.byType(TextField), 'one');
    await tester.pump();
    expect(boxHeight(), oneLine);
  });

  testWidgets('Send needs text, then submits the whole draft', (tester) async {
    await pump(tester);
    await tester.tap(send());
    await tester.pump();
    expect(sent, isEmpty);

    await tester.enterText(find.byType(TextField), 'a\nb');
    await tester.pump();
    await tester.tap(send());
    await tester.pump();
    expect(sent, ['a\nb']);
  });

  testWidgets('offers nothing but the field and Send', (tester) async {
    await pump(tester);
    expect(find.byType(TextField), findsOneWidget);
    expect(send(), findsOneWidget);
    expect(find.bySemanticsLabel('Send'), findsOneWidget);
    expect(find.bySemanticsLabel('Close'), findsNothing);
    expect(find.bySemanticsLabel('Direct input'), findsNothing);
    expect(find.text('Insert'), findsNothing);
  });

  testWidgets('a short pane caps the field so the box stays on screen', (
    tester,
  ) async {
    await pump(tester, maxLines: 2);
    await tester.enterText(find.byType(TextField), '1\n2\n3\n4\n5\n6\n7\n8');
    await tester.pump();
    // Two rows of the field's own line height plus the box's padding.
    expect(
      tester.getSize(find.byType(TerminalComposeBox)).height,
      lessThan(100),
    );
  });

  testWidgets(
    'direct-input key shows while empty and is gone once typing starts',
    (tester) async {
      await pump(tester);
      final key = directKey();
      expect(key, findsOneWidget);

      await tester.tap(key);
      expect(direct, 1);

      draft.text = 'ls';
      await tester.pump();
      expect(directKey(), findsNothing);
      expect(send(), findsOneWidget);

      draft.clear();
      await tester.pump();
      expect(directKey(), findsOneWidget);
      await tester.tap(directKey());
      expect(direct, 2);
    },
  );

  testWidgets('the direct-input key says where typing goes', (tester) async {
    await pump(tester);
    final key = find.ancestor(
      of: find.text('Terminal'),
      matching: find.byType(CarbonButton),
    );
    expect(key, findsOneWidget);
    expect(
      find.descendant(of: key, matching: find.byType(CarbonIcon)),
      findsOneWidget,
    );
    // The visible word is short; the announced name says what it does.
    expect(
      tester.widget<CarbonButton>(key).semanticLabel,
      'Type directly in terminal',
    );

    draft.text = 'ls';
    await tester.pump();
    expect(find.text('Terminal'), findsNothing);
  });

  testWidgets('Send stays rightmost and both keys share one bottom edge', (
    tester,
  ) async {
    await pump(tester);
    final keyRect = tester.getRect(directKey());
    final sendRect = tester.getRect(send());
    expect(keyRect.bottom, sendRect.bottom);
    expect(keyRect.top, sendRect.top);
    expect(keyRect.right, lessThan(sendRect.left));

    final rightEdge = sendRect.right;
    draft.text = 'ls';
    await tester.pump();
    expect(tester.getRect(send()).right, rightEdge);

    await tester.enterText(find.byType(TextField), '1\n2\n3\n4\n5\n6');
    await tester.pump();
    final box = tester.getRect(find.byType(TerminalComposeBox));
    expect(tester.getRect(send()).bottom, lessThan(box.bottom));
    expect(box.bottom - tester.getRect(send()).bottom, lessThan(16));
  });
}
