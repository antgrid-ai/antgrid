import 'package:antgrid/design/ab_carbon.dart';
import 'package:antgrid/widgets/transcript/selection/transcript_clipboard.dart';
import 'package:antgrid/widgets/transcript/selection/transcript_selection_menu.dart';
import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

/// A bare SelectionArea wired the way AgentTranscriptView wires its menu, so a
/// synthetic long-press really selects a word here.
Future<({List<String?> selections, List<CopyKind> copies})> _pump(
  WidgetTester tester,
) async {
  final selections = <String?>[];
  final copies = <CopyKind>[];
  await tester.pumpWidget(
    MaterialApp(
      theme: ThemeData(brightness: Brightness.dark),
      home: AbCarbonScope(
        child: Scaffold(
          body: Builder(
            builder: (scoped) => SelectionArea(
              onSelectionChanged: (c) => selections.add(c?.plainText),
              contextMenuBuilder: (_, s) => TranscriptSelectionMenu(
                host: scoped,
                anchors: s.contextMenuAnchors,
                onDismissed: () => s.hideToolbar(false),
                onCopy: (kind) {
                  copies.add(kind);
                  s.hideToolbar();
                },
              ),
              child: const Center(child: Text('alpha beta gamma')),
            ),
          ),
        ),
      ),
    ),
  );
  return (selections: selections, copies: copies);
}

void main() {
  testWidgets(
    'a long-press shows the menu and keeps the selection it acts on',
    (tester) async {
      final r = await _pump(tester);

      await tester.longPress(find.text('alpha beta gamma'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      expect(find.text('Copy'), findsOneWidget);
      expect(find.text('Copy as Plain Text'), findsOneWidget);
      expect(find.text('Copy as Markdown'), findsOneWidget);
      // Taking focus would make SelectableRegion clear the selection (and its
      // handles), leaving nothing to extend on touch.
      expect(r.selections, isNotEmpty);
      expect(r.selections.last, isNotNull);
      expect(r.selections.last, isNotEmpty);

      final menuTheme = CarbonTheme.of(tester.element(find.text('Copy')));
      expect(
        menuTheme.colors.background,
        CarbonThemeData.forBrightness(Brightness.dark).colors.background,
      );
    },
  );

  testWidgets('choosing an item copies in that format and closes the menu', (
    tester,
  ) async {
    final r = await _pump(tester);

    await tester.longPress(find.text('alpha beta gamma'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.text('Copy as Markdown'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    expect(r.copies, [CopyKind.markdown]);
    expect(find.text('Copy as Markdown'), findsNothing);
  });

  testWidgets(
    'the menu closes with the toolbar, as a handle drag hides it, and the '
    'selection survives',
    (tester) async {
      final r = await _pump(tester);

      await tester.longPress(find.text('alpha beta gamma'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('Copy'), findsOneWidget);

      tester
          .state<SelectableRegionState>(find.byType(SelectableRegion))
          .hideToolbar(false);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      expect(find.text('Copy'), findsNothing);
      expect(r.selections.last, isNotEmpty);
      expect(r.copies, isEmpty);
    },
  );
}
