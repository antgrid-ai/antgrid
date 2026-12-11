import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/harness.dart';

List<CarbonMenuEntry> _entries(List<String> log) => <CarbonMenuEntry>[
  CarbonMenuItem(label: 'Rename', onPressed: () => log.add('rename')),
  CarbonMenuItem(label: 'Duplicate', onPressed: () => log.add('duplicate')),
  const CarbonMenuDivider(),
  CarbonMenuItem(
    label: 'Remove',
    kind: CarbonMenuItemKind.danger,
    onPressed: () => log.add('remove'),
  ),
];

Widget _pad(Widget child) => Align(
  alignment: AlignmentDirectional.topStart,
  child: Padding(padding: const EdgeInsets.all(40), child: child),
);

Future<void> _pump(
  WidgetTester tester,
  Widget child, {
  CarbonThemeData? theme,
  TextDirection dir = TextDirection.ltr,
  double textScale = 1,
}) => pumpCarbon(
  tester,
  _pad(child),
  theme: theme,
  dir: dir,
  textScale: textScale,
  size: const Size(800, 600),
);

Future<void> _settle(WidgetTester tester) async {
  await tester.pump();
  await tester.pump();
}

bool _hasFocus(WidgetTester tester, String label) =>
    Focus.of(tester.element(find.text(label))).hasPrimaryFocus;

void main() {
  group('CarbonMenuButton', () {
    testWidgets('opens on tap, flips the chevron and reports expanded', (
      tester,
    ) async {
      final log = <String>[];
      final handle = tester.ensureSemantics();
      await _pump(
        tester,
        CarbonMenuButton(label: 'Actions', entries: _entries(log)),
      );
      expect(
        tester.getSemantics(find.text('Actions')),
        isSemantics(
          label: 'Actions',
          isButton: true,
          hasExpandedState: true,
          isExpanded: false,
        ),
      );
      await tester.tap(find.text('Actions'));
      await _settle(tester);
      expect(find.text('Rename'), findsOneWidget);
      expect(
        tester.getSemantics(find.text('Actions')),
        isSemantics(
          label: 'Actions',
          hasExpandedState: true,
          isExpanded: true,
        ),
      );
      // The open menu is named after its trigger.
      expect(find.bySemanticsLabel('Actions'), findsNWidgets(2));
      await tester.tap(find.text('Actions'));
      await _settle(tester);
      expect(find.text('Rename'), findsNothing);
      handle.dispose();
    });

    testWidgets('the trigger and the menu can carry different names', (
      tester,
    ) async {
      final handle = tester.ensureSemantics();
      await _pump(
        tester,
        CarbonMenuButton(
          label: 'Laptop',
          triggerSemanticLabel: 'Machine: Laptop, change',
          semanticLabel: 'Machines',
          entries: _entries(<String>[]),
        ),
      );
      expect(
        tester.getSemantics(find.text('Laptop')),
        isSemantics(label: 'Machine: Laptop, change', isButton: true),
      );
      await tester.tap(find.text('Laptop'));
      await _settle(tester);
      expect(find.bySemanticsLabel('Machines'), findsOneWidget);
      handle.dispose();
    });

    testWidgets('keyboard: Enter opens, Escape closes and restores focus', (
      tester,
    ) async {
      final node = FocusNode();
      addTearDown(node.dispose);
      await _pump(
        tester,
        CarbonMenuButton(
          label: 'Actions',
          focusNode: node,
          entries: _entries(<String>[]),
        ),
      );
      node.requestFocus();
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await _settle(tester);
      expect(find.text('Rename'), findsOneWidget);
      expect(_hasFocus(tester, 'Rename'), isTrue);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await _settle(tester);
      expect(find.text('Rename'), findsNothing);
      expect(node.hasPrimaryFocus, isTrue);
    });

    testWidgets('mouse open still returns focus to the trigger on close', (
      tester,
    ) async {
      final node = FocusNode();
      addTearDown(node.dispose);
      await _pump(
        tester,
        CarbonMenuButton(
          label: 'Actions',
          focusNode: node,
          entries: _entries(<String>[]),
        ),
      );
      expect(node.hasFocus, isFalse);
      await tester.tap(find.text('Actions'));
      await _settle(tester);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await _settle(tester);
      expect(node.hasPrimaryFocus, isTrue);
    });

    testWidgets('disabled trigger is inert', (tester) async {
      await _pump(
        tester,
        CarbonMenuButton(
          label: 'Actions',
          enabled: false,
          entries: _entries(<String>[]),
        ),
      );
      await tester.tap(find.text('Actions'));
      await _settle(tester);
      expect(find.text('Rename'), findsNothing);
    });

    testWidgets('outside tap closes; dismissal is reported', (tester) async {
      final reasons = <CarbonPopupDismissReason>[];
      await _pump(
        tester,
        CarbonMenuButton(
          label: 'Actions',
          entries: _entries(<String>[]),
          onDismissed: reasons.add,
        ),
      );
      await tester.tap(find.text('Actions'));
      await _settle(tester);
      await tester.tapAt(const Offset(700, 500));
      await _settle(tester);
      expect(find.text('Rename'), findsNothing);
      expect(reasons, [CarbonPopupDismissReason.outsideTap]);
    });

    testWidgets('trigger height is 32 compact, 48 touch, and ghost/tertiary work', (
      tester,
    ) async {
      await _pump(
        tester,
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            CarbonMenuButton(label: 'One', entries: _entries(<String>[])),
            CarbonMenuButton(
              label: 'Two',
              kind: CarbonButtonKind.tertiary,
              entries: _entries(<String>[]),
            ),
            CarbonMenuButton(
              label: 'Three',
              kind: CarbonButtonKind.ghost,
              entries: _entries(<String>[]),
            ),
          ],
        ),
      );
      Size sizeOf(String label) => tester.getSize(
        find.ancestor(of: find.text(label), matching: find.byType(CarbonButton)).first,
      );
      expect(sizeOf('One').height, 32);
      expect(sizeOf('Two').height, 32);
      await setCarbonTheme(tester, CarbonThemeData(density: CarbonDensity.touch));
      expect(sizeOf('Three').height, greaterThanOrEqualTo(48));
    });

    testWidgets('theme switch while open keeps the menu and its focus', (
      tester,
    ) async {
      await _pump(
        tester,
        CarbonMenuButton(label: 'Actions', entries: _entries(<String>[])),
      );
      await tester.tap(find.text('Actions'));
      await _settle(tester);
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pump();
      expect(_hasFocus(tester, 'Duplicate'), isTrue);
      await setCarbonTheme(
        tester,
        CarbonThemeData(scheme: CarbonThemeScheme.gray90, density: CarbonDensity.touch),
      );
      await tester.pump();
      expect(find.text('Duplicate'), findsOneWidget);
      expect(_hasFocus(tester, 'Duplicate'), isTrue);
    });

    testWidgets('unmounting the button while open closes the menu', (
      tester,
    ) async {
      await _pump(
        tester,
        CarbonMenuButton(label: 'Actions', entries: _entries(<String>[])),
      );
      await tester.tap(find.text('Actions'));
      await _settle(tester);
      await _pump(tester, const SizedBox());
      await _settle(tester);
      expect(find.text('Rename'), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('replacing the supplied focus node keeps working', (tester) async {
      final a = FocusNode();
      final b = FocusNode();
      addTearDown(a.dispose);
      addTearDown(b.dispose);
      Widget build(FocusNode n) =>
          CarbonMenuButton(label: 'Actions', focusNode: n, entries: _entries(<String>[]));
      await _pump(tester, build(a));
      await _pump(tester, build(b));
      await tester.tap(find.text('Actions'));
      await _settle(tester);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await _settle(tester);
      expect(b.hasPrimaryFocus, isTrue);
    });
  });

  group('CarbonOverflowMenu', () {
    testWidgets('has the localized default name, ghost footprint 32 / 48', (
      tester,
    ) async {
      final handle = tester.ensureSemantics();
      await _pump(tester, CarbonOverflowMenu(entries: _entries(<String>[])));
      expect(find.bySemanticsLabel('Options'), findsOneWidget);
      final trigger = find.byType(CarbonButton);
      expect(tester.getSize(trigger), const Size(32, 32));
      await setCarbonTheme(tester, CarbonThemeData(density: CarbonDensity.touch));
      expect(tester.getSize(trigger), const Size(48, 48));
      handle.dispose();
    });

    group('badge', () {
      Widget menu({int? count, CarbonBadgeTone? tone, bool enabled = true}) =>
          CarbonOverflowMenu(
            entries: _entries(<String>[]),
            semanticLabel: 'Session options',
            enabled: enabled,
            badgeCount: count,
            badgeTone: tone ?? CarbonBadgeTone.error,
          );

      Finder dot() => find.descendant(
        of: find.byType(CarbonButton),
        matching: find.byWidgetPredicate(
          (w) =>
              w is SizedBox &&
              w.width == CarbonSpacing.spacing03 &&
              w.height == CarbonSpacing.spacing03,
        ),
      );

      testWidgets('no badge by default; a dot at 0 leaves the footprint', (
        tester,
      ) async {
        await _pump(tester, menu());
        final before = tester.getSize(find.byType(CarbonButton));
        expect(dot(), findsNothing);
        await _pump(tester, menu(count: 0));
        expect(dot(), findsOneWidget);
        expect(tester.getSize(find.byType(CarbonButton)), before);
      });

      testWidgets('a count paints in the trigger corner and is announced', (
        tester,
      ) async {
        final handle = tester.ensureSemantics();
        await _pump(tester, menu(count: 3));
        expect(find.text('3'), findsOneWidget);
        final box = tester.getRect(find.byType(CarbonButton));
        final pill = tester.getRect(
          find
              .ancestor(of: find.text('3'), matching: find.byType(DecoratedBox))
              .first,
        );
        expect(pill.top - box.top, CarbonSpacing.spacing02);
        expect(box.right - pill.right, CarbonSpacing.spacing02);
        expect(find.bySemanticsLabel('Session options, 3'), findsOneWidget);
        handle.dispose();
      });

      testWidgets('tone picks the fill', (tester) async {
        final colors = CarbonThemeData().colors;
        Color fillOf(WidgetTester t) =>
            (t
                    .widget<DecoratedBox>(
                      find
                          .ancestor(
                            of: find.text('2'),
                            matching: find.byType(DecoratedBox),
                          )
                          .first,
                    )
                    .decoration
                as BoxDecoration)
            .color!;
        await _pump(tester, menu(count: 2));
        expect(fillOf(tester), colors.supportError);
        await _pump(tester, menu(count: 2, tone: CarbonBadgeTone.brand));
        expect(fillOf(tester), colors.backgroundBrand);
      });

      testWidgets('a disabled trigger shows no badge', (tester) async {
        await _pump(tester, menu(count: 2));
        expect(find.text('2'), findsOneWidget);
        await _pump(tester, menu(count: 2, enabled: false));
        expect(find.text('2'), findsNothing);
      });

      testWidgets('the badge still opens the menu', (tester) async {
        await _pump(tester, menu(count: 0));
        expect(dot(), findsOneWidget);
        await tester.tap(find.byType(CarbonButton));
        await _settle(tester);
        expect(find.text('Rename'), findsOneWidget);
      });
    });

    testWidgets('custom name and horizontal glyph', (tester) async {
      final handle = tester.ensureSemantics();
      await _pump(
        tester,
        CarbonOverflowMenu(
          horizontal: true,
          semanticLabel: 'Row actions',
          entries: _entries(<String>[]),
        ),
      );
      expect(find.bySemanticsLabel('Row actions'), findsOneWidget);
      handle.dispose();
    });

    testWidgets('the menu aligns to the trigger end edge', (tester) async {
      await _pump(
        tester,
        Align(
          alignment: Alignment.topRight,
          child: CarbonOverflowMenu(entries: _entries(<String>[])),
        ),
      );
      await tester.tap(find.byType(CarbonButton));
      await _settle(tester);
      final trigger = tester.getRect(find.byType(CarbonButton));
      final menu = tester.getRect(find.bySemanticsLabel('Options').first);
      expect(menu.right, closeTo(trigger.right, 1));
    });

    testWidgets('a danger item callback can push a modal after the menu closed', (
      tester,
    ) async {
      final trigger = FocusNode();
      addTearDown(trigger.dispose);
      final harness = await pumpCarbon(
        tester,
        _pad(
          Builder(
            builder: (context) => CarbonOverflowMenu(
              focusNode: trigger,
              entries: <CarbonMenuEntry>[
                CarbonMenuItem(
                  label: 'Remove',
                  kind: CarbonMenuItemKind.danger,
                  onPressed: () {
                    // The menu must be closed and focus restored by now.
                    expect(trigger.hasPrimaryFocus, isTrue);
                    expect(find.text('Remove'), findsOneWidget,
                        reason: 'overlay entry leaves with the next frame');
                    Navigator.of(context).push(
                      PageRouteBuilder<void>(
                        opaque: false,
                        transitionDuration: Duration.zero,
                        reverseTransitionDuration: Duration.zero,
                        pageBuilder: (context, _, _) =>
                            const Center(child: Text('Confirm removal')),
                      ),
                    );
                  },
                ),
              ],
            ),
          ),
        ),
        size: const Size(800, 600),
      );
      await tester.tap(find.byType(CarbonButton));
      await _settle(tester);
      await tester.tap(find.text('Remove'));
      await _settle(tester);
      expect(find.text('Confirm removal'), findsOneWidget);
      expect(find.text('Remove'), findsNothing);
      expect(tester.takeException(), isNull);

      harness.navigatorKey.currentState!.pop();
      await _settle(tester);
      expect(find.text('Confirm removal'), findsNothing);
      expect(trigger.hasPrimaryFocus, isTrue);
    });

    testWidgets('the same works from the keyboard', (tester) async {
      final trigger = FocusNode();
      addTearDown(trigger.dispose);
      await pumpCarbon(
        tester,
        _pad(
          Builder(
            builder: (context) => CarbonOverflowMenu(
              focusNode: trigger,
              entries: <CarbonMenuEntry>[
                CarbonMenuItem(
                  label: 'Remove',
                  onPressed: () => Navigator.of(context).push(
                    PageRouteBuilder<void>(
                      transitionDuration: Duration.zero,
                      pageBuilder: (context, _, _) =>
                          const Center(child: Text('Dialog')),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
        size: const Size(800, 600),
      );
      trigger.requestFocus();
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.space);
      await _settle(tester);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await _settle(tester);
      expect(find.text('Dialog'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('RTL aligns the menu end edge (left) to the trigger and extends toward the start', (
      tester,
    ) async {
      await _pump(
        tester,
        Align(
          alignment: Alignment.topLeft,
          child: CarbonOverflowMenu(entries: _entries(<String>[])),
        ),
        dir: TextDirection.rtl,
      );
      await tester.tap(find.byType(CarbonButton));
      await _settle(tester);
      final trigger = tester.getRect(find.byType(CarbonButton));
      final item = tester.getRect(
        find.ancestor(of: find.text('Rename'), matching: find.byType(CarbonInteraction)).first,
      );
      // End alignment in RTL puts the menu's left edge on the trigger's left.
      expect(item.left, closeTo(trigger.left, 1));
    });
  });

  group('CarbonSplitButton', () {
    testWidgets('action and trigger are independent controls', (tester) async {
      final log = <String>[];
      var primary = 0;
      await _pump(
        tester,
        CarbonSplitButton(
          label: 'Run',
          onPressed: () => primary++,
          entries: _entries(log),
        ),
      );
      await tester.tap(find.text('Run'));
      await _settle(tester);
      expect(primary, 1);
      expect(find.text('Rename'), findsNothing, reason: 'action never opens the menu');

    });

    testWidgets('trigger opens the menu without firing the action', (tester) async {
      var primary = 0;
      final handle = tester.ensureSemantics();
      await _pump(
        tester,
        CarbonSplitButton(
          label: 'Run',
          onPressed: () => primary++,
          entries: _entries(<String>[]),
        ),
      );
      await tester.tap(find.bySemanticsLabel('Open menu'));
      await _settle(tester);
      expect(primary, 0);
      expect(find.text('Rename'), findsOneWidget);
      expect(
        tester.getSemantics(find.bySemanticsLabel('Open menu')),
        isSemantics(label: 'Open menu', hasExpandedState: true, isExpanded: true),
      );
      await tester.tap(find.text('Duplicate'));
      await _settle(tester);
      expect(primary, 0);
      handle.dispose();
    });

    testWidgets('both controls take focus separately and Enter activates only the focused one', (
      tester,
    ) async {
      var primary = 0;
      final action = FocusNode();
      final trigger = FocusNode();
      addTearDown(action.dispose);
      addTearDown(trigger.dispose);
      await _pump(
        tester,
        CarbonSplitButton(
          label: 'Run',
          focusNode: action,
          triggerFocusNode: trigger,
          onPressed: () => primary++,
          entries: _entries(<String>[]),
        ),
      );
      action.requestFocus();
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await _settle(tester);
      expect(primary, 1);
      expect(find.text('Rename'), findsNothing);

      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
      expect(trigger.hasPrimaryFocus, isTrue);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await _settle(tester);
      expect(primary, 1);
      expect(find.text('Rename'), findsOneWidget);

      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await _settle(tester);
      expect(trigger.hasPrimaryFocus, isTrue);
    });

    testWidgets('a disabled action leaves the menu usable and vice versa', (
      tester,
    ) async {
      await _pump(
        tester,
        Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            CarbonSplitButton(label: 'First', onPressed: null, entries: _entries(<String>[])),
            CarbonSplitButton(
              label: 'Second',
              onPressed: () {},
              menuEnabled: false,
              entries: _entries(<String>[]),
            ),
          ],
        ),
      );
      final triggers = find.byType(CarbonButton);
      // First action is the first CarbonButton, its trigger the second, etc.
      await tester.tap(triggers.at(1));
      await _settle(tester);
      expect(find.text('Rename'), findsOneWidget);
      await tester.tapAt(const Offset(700, 500));
      await _settle(tester);
      await tester.tap(triggers.at(3));
      await _settle(tester);
      expect(find.text('Rename'), findsNothing);
    });

    testWidgets('targets are 32 compact and at least 48 touch, trigger square', (
      tester,
    ) async {
      await _pump(
        tester,
        CarbonSplitButton(label: 'Run', onPressed: () {}, entries: _entries(<String>[])),
      );
      Size trigger() => tester.getSize(find.byType(CarbonButton).at(1));
      expect(trigger(), const Size(32, 32));
      await setCarbonTheme(tester, CarbonThemeData(density: CarbonDensity.touch));
      expect(trigger().width, greaterThanOrEqualTo(48));
      expect(trigger().height, greaterThanOrEqualTo(48));
      expect(tester.getSize(find.byType(CarbonButton).first).height, greaterThanOrEqualTo(48));
    });

    testWidgets('long label wraps at 200% text without overflow', (tester) async {
      await _pump(
        tester,
        SizedBox(
          width: 240,
          child: CarbonSplitButton(
            label: 'Run the whole workspace test suite',
            onPressed: () {},
            entries: _entries(<String>[]),
          ),
        ),
        textScale: 2,
      );
      expect(tester.takeException(), isNull);
    });

    group('expand, busy and trailing label', () {
      testWidgets('defaults keep the capped, shrink-wrapped layout', (tester) async {
        await _pump(
          tester,
          CarbonSplitButton(label: 'Run', onPressed: () {}, entries: _entries(<String>[])),
        );
        expect(tester.getSize(find.byType(CarbonSplitButton)).width, lessThan(240));
      });

      testWidgets('expand fills the width and the menu is as wide as the control', (
        tester,
      ) async {
        await _pump(
          tester,
          SizedBox(
            width: 400,
            child: CarbonSplitButton(
              label: 'Commit',
              expand: true,
              onPressed: () {},
              entries: _entries(<String>[]),
            ),
          ),
        );
        final control = tester.getRect(find.byType(CarbonSplitButton));
        expect(control.width, 400);
        await tester.tap(find.byType(CarbonButton).at(1));
        await _settle(tester);
        final item = tester.getRect(find.text('Rename'));
        expect(item.left, greaterThanOrEqualTo(control.left));
        expect(item.right, lessThanOrEqualTo(control.right));
        // The item row spans the whole control: its label is at the start edge
        // of a 400 px panel, not of a 160 px one anchored under the trigger.
        expect(item.left, lessThan(control.left + 60));
      });

      testWidgets('busy disables the trigger, closes the menu and keeps the label', (
        tester,
      ) async {
        Widget build(bool busy) => SizedBox(
          width: 400,
          child: CarbonSplitButton(
            label: 'Commit',
            trailingLabel: '3',
            expand: true,
            busy: busy,
            onPressed: () {},
            entries: _entries(<String>[]),
          ),
        );
        await _pump(tester, build(false));
        await tester.tap(find.byType(CarbonButton).at(1));
        await _settle(tester);
        expect(find.text('Rename'), findsOneWidget);
        await _pump(tester, build(true));
        await _settle(tester);
        expect(find.text('Rename'), findsNothing);
        expect(find.byType(CarbonSpinner), findsOneWidget);
        expect(find.text('Commit'), findsOneWidget);
        expect(tester.widget<CarbonButton>(find.byType(CarbonButton).at(1)).onPressed, isNull);
        await tester.tap(find.byType(CarbonButton).at(1));
        await _settle(tester);
        expect(find.text('Rename'), findsNothing);
      });

      testWidgets('trailing label sits at the end of the action and in its name', (
        tester,
      ) async {
        final handle = tester.ensureSemantics();
        await _pump(
          tester,
          SizedBox(
            width: 400,
            child: CarbonSplitButton(
              label: 'Commit',
              trailingLabel: '3 files',
              expand: true,
              onPressed: () {},
              entries: _entries(<String>[]),
            ),
          ),
        );
        final label = tester.getRect(find.text('Commit'));
        final trailing = tester.getRect(find.text('3 files'));
        expect(trailing.left, greaterThan(label.right));
        expect(find.bySemanticsLabel('Commit, 3 files'), findsOneWidget);
        handle.dispose();
      });
    });

    testWidgets('a short label under the width floor keeps the count at the action end', (
      tester,
    ) async {
      await _pump(
        tester,
        Align(
          alignment: Alignment.topLeft,
          child: CarbonSplitButton(
            label: 'Run',
            trailingLabel: '3',
            onPressed: () {},
            entries: _entries(<String>[]),
          ),
        ),
      );
      final action = tester.getRect(find.byType(CarbonButton).at(0));
      final trailing = tester.getRect(find.text('3'));
      expect(trailing.right, greaterThan(action.right - 24));
    });

    testWidgets('menu aligns to the end edge of the whole control', (tester) async {
      await _pump(
        tester,
        Align(
          alignment: Alignment.topRight,
          child: CarbonSplitButton(label: 'Run', onPressed: () {}, entries: _entries(<String>[])),
        ),
      );
      await tester.tap(find.byType(CarbonButton).at(1));
      await _settle(tester);
      final split = tester.getRect(find.byType(CarbonSplitButton));
      final item = tester.getRect(
        find.ancestor(of: find.text('Rename'), matching: find.byType(CarbonInteraction)).first,
      );
      expect(item.right, closeTo(split.right, 1));
    });
  });

  group('maxLines', () {
    testWidgets('reaches the trigger button', (tester) async {
      await _pump(
        tester,
        SizedBox(
          width: 200,
          child: CarbonMenuButton(
            label: 'A rather long menu button label that must not wrap',
            maxLines: 1,
            entries: _entries(<String>[]),
          ),
        ),
      );
      expect(tester.takeException(), isNull);
      expect(tester.widget<CarbonButton>(find.byType(CarbonButton)).maxLines, 1);
    });
  });

  group('preferAbove', () {
    Widget bottom(Widget child) => Align(
      alignment: AlignmentDirectional.bottomStart,
      child: Padding(padding: const EdgeInsets.all(40), child: child),
    );

    testWidgets('CarbonMenuButton opens above its trigger', (tester) async {
      await pumpCarbon(
        tester,
        bottom(
          CarbonMenuButton(
            label: 'Actions',
            preferAbove: true,
            entries: _entries(<String>[]),
          ),
        ),
        size: const Size(800, 600),
      );
      await tester.tap(find.text('Actions'));
      await _settle(tester);
      expect(
        tester.getRect(find.text('Rename')).bottom,
        lessThanOrEqualTo(tester.getRect(find.byType(CarbonButton)).top),
      );
    });

    testWidgets('CarbonOverflowMenu opens above its trigger', (tester) async {
      await pumpCarbon(
        tester,
        bottom(
          CarbonOverflowMenu(preferAbove: true, entries: _entries(<String>[])),
        ),
        size: const Size(800, 600),
      );
      await tester.tap(find.byType(CarbonButton));
      await _settle(tester);
      expect(
        tester.getRect(find.text('Rename')).bottom,
        lessThanOrEqualTo(tester.getRect(find.byType(CarbonButton)).top),
      );
    });

    testWidgets('a top-anchored trigger opens below unless asked', (
      tester,
    ) async {
      await _pump(
        tester,
        CarbonMenuButton(label: 'Actions', entries: _entries(<String>[])),
      );
      await tester.tap(find.text('Actions'));
      await _settle(tester);
      expect(
        tester.getRect(find.text('Rename')).top,
        greaterThanOrEqualTo(tester.getRect(find.byType(CarbonButton)).bottom),
      );
    });
  });

  group('CarbonOverflowMenu.icon', () {
    testWidgets('replaces the dots', (tester) async {
      await _pump(
        tester,
        CarbonOverflowMenu(
          icon: const CarbonIcon(CarbonIcons.terminal),
          entries: _entries(<String>[]),
        ),
      );
      final icons = tester
          .widgetList<CarbonIcon>(find.byType(CarbonIcon))
          .map((i) => i.icon)
          .toList();
      expect(icons, contains(CarbonIcons.terminal));
      expect(icons, isNot(contains(CarbonIcons.overflowMenuVertical)));
    });
  });

  group('CarbonMenuRadioGroup descriptions', () {
    testWidgets('draw in the hint slot and are announced', (tester) async {
      final handle = tester.ensureSemantics();
      await _pump(
        tester,
        CarbonMenuButton(
          label: 'Project',
          entries: <CarbonMenuEntry>[
            CarbonMenuRadioGroup<String>(
              value: 'a',
              onChanged: (_) {},
              options: const <CarbonOption<String>>[
                CarbonOption(value: 'a', label: 'Alpha', description: 'Running'),
                CarbonOption(value: 'b', label: 'Bravo'),
              ],
            ),
          ],
        ),
      );
      await tester.tap(find.text('Project'));
      await _settle(tester);
      expect(find.text('Running'), findsOneWidget);
      expect(tester.getSemantics(find.text('Alpha')).hint, 'Running');
      handle.dispose();
    });
  });

  group('neutral', () {
    testWidgets('reaches the trigger it draws', (tester) async {
      await _pump(
        tester,
        CarbonMenuButton(
          label: 'Value',
          kind: CarbonButtonKind.ghost,
          neutral: true,
          entries: _entries(<String>[]),
        ),
      );
      expect(
        tester.widget<CarbonButton>(find.byType(CarbonButton)).neutral,
        isTrue,
      );
      expect(
        tester.widget<Text>(find.text('Value')).style?.color,
        CarbonThemeData().colors.textPrimary,
      );
    });

    test('is rejected for a kind other than ghost', () {
      expect(
        () => CarbonMenuButton(
          label: 'Value',
          neutral: true,
          entries: const <CarbonMenuEntry>[],
        ),
        throwsAssertionError,
      );
    });
  });
}
