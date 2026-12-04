import 'package:antgrid/design/ab_carbon.dart';
import 'package:antgrid/widgets/carbon_selection_menu.dart';
import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/carbon_guard.dart';

Future<void> _pumpMenu(
  WidgetTester tester, {
  required Offset anchor,
  required List<ContextMenuButtonItem> items,
  VoidCallback? onDismissed,
}) async {
  await tester.pumpWidget(
    MaterialApp(
      theme: ThemeData(brightness: Brightness.dark),
      home: AbCarbonScope(
        child: Builder(
          builder: (scoped) => CarbonSelectionMenu(
            host: scoped,
            anchors: TextSelectionToolbarAnchors(primaryAnchor: anchor),
            items: items,
            onDismissed: onDismissed ?? () {},
          ),
        ),
      ),
    ),
  );
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 300));
}

List<ContextMenuButtonItem> _plain(int count) => [
  for (var i = 0; i < count; i++)
    ContextMenuButtonItem(label: 'Item $i', onPressed: () {}),
];

Future<void> _pumpArea(
  WidgetTester tester,
  List<String?> selections, {
  Brightness brightness = Brightness.dark,
}) async {
  await tester.pumpWidget(
    MaterialApp(
      theme: ThemeData(brightness: brightness),
      home: AbCarbonScope(
        child: Scaffold(
          body: Builder(
            builder: (scoped) => SelectionArea(
              onSelectionChanged: (c) => selections.add(c?.plainText),
              contextMenuBuilder: (_, state) =>
                  CarbonSelectionMenu.region(host: scoped, state: state),
              child: const Center(child: Text('alpha beta gamma')),
            ),
          ),
        ),
      ),
    ),
  );
}

void main() {
  testWidgets('Flutter button types map to sentence-case labels and custom '
      'labels are kept', (tester) async {
    await _pumpMenu(
      tester,
      anchor: const Offset(200, 300),
      items: [
        ContextMenuButtonItem(
          type: ContextMenuButtonType.copy,
          onPressed: () {},
        ),
        ContextMenuButtonItem(
          type: ContextMenuButtonType.selectAll,
          onPressed: () {},
        ),
        ContextMenuButtonItem(
          type: ContextMenuButtonType.cut,
          onPressed: () {},
        ),
        ContextMenuButtonItem(
          type: ContextMenuButtonType.paste,
          onPressed: () {},
        ),
        ContextMenuButtonItem(label: 'Send to agent', onPressed: () {}),
      ],
    );

    for (final label in [
      'Copy',
      'Select all',
      'Cut',
      'Paste',
      'Send to agent',
    ]) {
      expect(find.text(label), findsOneWidget, reason: label);
    }
    expect(platformSelectionToolbars(), isEmpty);
  });

  testWidgets('touch: opens above the selection, sized from the item count', (
    tester,
  ) async {
    const anchor = Offset(200, 500);

    await _pumpMenu(tester, anchor: anchor, items: _plain(2));
    final twoTop = tester.getTopLeft(find.text('Item 0')).dy;
    expect(tester.getBottomLeft(find.text('Item 1')).dy, lessThan(anchor.dy));

    // Unmount first: the first menu lives as long as its toolbar.
    await tester.pumpWidget(const SizedBox());
    await tester.pump();
    await _pumpMenu(tester, anchor: anchor, items: _plain(5));
    final fiveTop = tester.getTopLeft(find.text('Item 0')).dy;
    expect(tester.getBottomLeft(find.text('Item 4')).dy, lessThan(anchor.dy));

    // Three more 44pt rows, so the menu starts three rows higher.
    expect(twoTop - fiveTop, closeTo(3 * AbCarbonScope.touchTarget, 1));
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  testWidgets('touch rows are 44 high', (tester) async {
    await _pumpMenu(tester, anchor: const Offset(200, 500), items: _plain(3));
    final first = tester.getTopLeft(find.text('Item 0')).dy;
    final second = tester.getTopLeft(find.text('Item 1')).dy;
    expect(second - first, closeTo(44, 1));
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  testWidgets('desktop: opens at the pointer', (tester) async {
    await _pumpMenu(tester, anchor: const Offset(300, 200), items: _plain(3));

    final topLeft = tester.getTopLeft(find.text('Item 0'));
    expect(topLeft.dx, inInclusiveRange(300, 300 + 64));
    expect(topLeft.dy, inInclusiveRange(200, 200 + 64));
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

  testWidgets('choosing an item runs it without reporting a dismissal', (
    tester,
  ) async {
    var pressed = 0;
    var dismissed = 0;
    await _pumpMenu(
      tester,
      anchor: const Offset(200, 300),
      items: [ContextMenuButtonItem(label: 'Mine', onPressed: () => pressed++)],
      onDismissed: () => dismissed++,
    );

    await tester.tap(find.text('Mine'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    expect(pressed, 1);
    expect(dismissed, 0);
    expect(find.text('Mine'), findsNothing);
  });

  testWidgets('an outside tap dismisses it', (tester) async {
    var dismissed = 0;
    await _pumpMenu(
      tester,
      anchor: const Offset(300, 300),
      items: _plain(2),
      onDismissed: () => dismissed++,
    );

    await tester.tapAt(const Offset(2, 2));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    expect(dismissed, 1);
    expect(find.text('Item 0'), findsNothing);
  });

  testWidgets('a long-press keeps its selection while the menu is open', (
    tester,
  ) async {
    final selections = <String?>[];
    await _pumpArea(tester, selections);

    await tester.longPress(find.text('alpha beta gamma'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    expect(find.text('Copy'), findsOneWidget);
    expect(selections, isNotEmpty);
    expect(selections.last, isNotEmpty);
    expect(platformSelectionToolbars(), isEmpty);
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  for (final (name, brightness, scheme) in [
    ('Gray 100', Brightness.dark, CarbonThemeScheme.gray100),
    ('White', Brightness.light, CarbonThemeScheme.white),
  ]) {
    testWidgets("the menu wears the host's $name theme", (tester) async {
      await _pumpArea(tester, [], brightness: brightness);

      await tester.longPress(find.text('alpha beta gamma'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));

      final shown = CarbonTheme.of(tester.element(find.text('Copy')));
      final expected = CarbonThemeData.forBrightness(brightness);
      expect(shown.colors.background, expected.colors.background);
      expect(shown.scheme, scheme);
    }, variant: TargetPlatformVariant.only(TargetPlatform.android));
  }

  testWidgets('a menu with no items opens nothing', (tester) async {
    await _pumpMenu(tester, anchor: const Offset(200, 200), items: const []);
    expect(find.byType(CarbonMenu), findsNothing);
  });
}
