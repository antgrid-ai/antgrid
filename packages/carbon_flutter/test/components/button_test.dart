import 'dart:ui' show Tristate;

import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/harness.dart';

const Key _btn = Key('btn');

Widget _host(Widget child, {double width = 400}) => Align(
  alignment: AlignmentDirectional.topStart,
  child: SizedBox(width: width, child: child),
);

Widget _aligned(Widget child) =>
    Align(alignment: AlignmentDirectional.topStart, child: child);

Color? _fill(WidgetTester tester) {
  final box = tester.widget<DecoratedBox>(
    find
        .descendant(of: find.byKey(_btn), matching: find.byType(DecoratedBox))
        .first,
  );
  return (box.decoration as BoxDecoration).color;
}

Finder inside(Key key) => find.descendant(
  of: find.byKey(key),
  matching: find.byType(CarbonIcon),
);

void main() {
  group('sizing', () {
    testWidgets('default height follows density', (tester) async {
      final harness = await pumpCarbon(
        tester,
        _aligned(CarbonButton(key: _btn, label: 'Save', onPressed: () {})),
      );
      expect(tester.getSize(find.byKey(_btn)).height, 32);
      await harness.setDensity(tester, CarbonDensity.touch);
      expect(tester.getSize(find.byKey(_btn)).height, 48);
    });

    testWidgets('explicit sizes in compact, touch floor holds', (tester) async {
      Widget tree(CarbonButtonSize s) => _aligned(
        CarbonButton(key: _btn, label: 'Save', size: s, onPressed: () {}),
      );
      for (final (size, expected) in [
        (CarbonButtonSize.small, 32.0),
        (CarbonButtonSize.medium, 40.0),
        (CarbonButtonSize.large, 48.0),
        (CarbonButtonSize.extraLarge, 64.0),
      ]) {
        await pumpCarbon(tester, tree(size));
        expect(tester.getSize(find.byKey(_btn)).height, expected, reason: '$size');
      }
      final touch = CarbonThemeData(density: CarbonDensity.touch);
      for (final (size, expected) in [
        (CarbonButtonSize.small, 48.0),
        (CarbonButtonSize.medium, 48.0),
        (CarbonButtonSize.large, 48.0),
        (CarbonButtonSize.extraLarge, 64.0),
      ]) {
        await pumpCarbon(tester, tree(size), theme: touch);
        expect(tester.getSize(find.byKey(_btn)).height, expected, reason: '$size');
      }
    });

    testWidgets('icon-only is square at each density', (tester) async {
      final harness = await pumpCarbon(
        tester,
        _aligned(
          CarbonButton.iconOnly(
            key: _btn,
            icon: const CarbonIcon(CarbonIcons.add),
            semanticLabel: 'Add',
            onPressed: () {},
          ),
        ),
      );
      expect(tester.getSize(find.byKey(_btn)), const Size(32, 32));
      await harness.setDensity(tester, CarbonDensity.touch);
      expect(tester.getSize(find.byKey(_btn)), const Size(48, 48));
    });

    testWidgets('extraSmall is 24 square in compact, floored to 48 on touch', (
      tester,
    ) async {
      final harness = await pumpCarbon(
        tester,
        _aligned(
          CarbonOverflowMenu(
            key: _btn,
            size: CarbonButtonSize.extraSmall,
            entries: const <CarbonMenuEntry>[CarbonMenuItem(label: 'Open')],
          ),
        ),
      );
      expect(tester.getSize(find.byKey(_btn)), const Size(24, 24));
      await harness.setDensity(tester, CarbonDensity.touch);
      expect(tester.getSize(find.byKey(_btn)), const Size(48, 48));
    });

    testWidgets('large text grows a wrapped label instead of clipping', (
      tester,
    ) async {
      await pumpCarbon(
        tester,
        _host(
          CarbonButton(
            key: _btn,
            label: 'A rather long button label that must wrap',
            onPressed: () {},
          ),
          width: 160,
        ),
        textScale: 2,
      );
      expect(tester.takeException(), isNull);
      expect(tester.getSize(find.byKey(_btn)).height, greaterThan(64));
      expect(tester.getSize(find.byKey(_btn)).width, lessThanOrEqualTo(160));
    });

    testWidgets('expand fills the width with the icon at the end', (
      tester,
    ) async {
      await pumpCarbon(
        tester,
        _host(
          CarbonButton(
            key: _btn,
            label: 'Next',
            icon: const CarbonIcon(CarbonIcons.arrowRight, key: Key('icon')),
            expand: true,
            onPressed: () {},
          ),
          width: 300,
        ),
      );
      final box = tester.getRect(find.byKey(_btn));
      expect(box.width, 300);
      final icon = tester.getRect(find.byKey(const Key('icon')));
      expect(box.right - icon.right, 16);
    });

    testWidgets('icon trails the label and mirrors sides in RTL', (
      tester,
    ) async {
      Widget tree() => _host(
        CarbonButton(
          key: _btn,
          label: 'Next',
          icon: const CarbonIcon(CarbonIcons.arrowRight, key: Key('icon')),
          onPressed: () {},
        ),
      );
      await pumpCarbon(tester, tree());
      expect(
        tester.getCenter(find.byKey(const Key('icon'))).dx,
        greaterThan(tester.getCenter(find.text('Next')).dx),
      );
      await pumpCarbon(tester, tree(), dir: TextDirection.rtl);
      expect(
        tester.getCenter(find.byKey(const Key('icon'))).dx,
        lessThan(tester.getCenter(find.text('Next')).dx),
      );
    });
  });

  group('activation', () {
    testWidgets('tap, Enter and Space each activate once', (tester) async {
      var count = 0;
      final node = FocusNode();
      addTearDown(node.dispose);
      await pumpCarbon(
        tester,
        _aligned(
          CarbonButton(
            key: _btn,
            label: 'Save',
            focusNode: node,
            onPressed: () => count++,
          ),
        ),
      );
      await tester.tap(find.byKey(_btn));
      expect(count, 1);
      node.requestFocus();
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      expect(count, 2);
      await tester.sendKeyEvent(LogicalKeyboardKey.space);
      expect(count, 3);
    });

    testWidgets('two taps call twice and one double-tap gesture never more', (
      tester,
    ) async {
      var count = 0;
      await pumpCarbon(
        tester,
        _aligned(
          CarbonButton(key: _btn, label: 'Save', onPressed: () => count++),
        ),
      );
      await tester.tap(find.byKey(_btn));
      await tester.pump(const Duration(milliseconds: 40));
      await tester.tap(find.byKey(_btn));
      await tester.pump(const Duration(milliseconds: 500));
      expect(count, 2);
    });

    testWidgets('a pointer dragged away does not activate', (tester) async {
      var count = 0;
      await pumpCarbon(
        tester,
        _aligned(
          CarbonButton(key: _btn, label: 'Save', onPressed: () => count++),
        ),
      );
      final gesture = await tester.startGesture(
        tester.getCenter(find.byKey(_btn)),
      );
      await gesture.moveBy(const Offset(0, 300));
      await gesture.up();
      await tester.pump();
      expect(count, 0);
    });

    testWidgets('disabled is inert, not focusable and reads disabled', (
      tester,
    ) async {
      final handle = tester.ensureSemantics();
      final node = FocusNode();
      addTearDown(node.dispose);
      await pumpCarbon(
        tester,
        _aligned(CarbonButton(key: _btn, label: 'Save', focusNode: node)),
      );
      node.requestFocus();
      await tester.pump();
      expect(node.hasFocus, isFalse);
      await tester.tap(find.byKey(_btn), warnIfMissed: false);
      expect(
        tester.getSemantics(find.byKey(_btn)),
        matchesSemantics(
          label: 'Save',
          isButton: true,
          hasEnabledState: true,
          isEnabled: false,
        ),
      );
      handle.dispose();
    });

    testWidgets('disabled uses the disabled fill', (tester) async {
      final theme = CarbonThemeData();
      await pumpCarbon(
        tester,
        _aligned(CarbonButton(key: _btn, label: 'Save')),
        theme: theme,
      );
      expect(_fill(tester), theme.colors.buttonDisabled);
      await pumpCarbon(
        tester,
        _aligned(CarbonButton(key: _btn, label: 'Save', onPressed: () {})),
        theme: theme,
      );
      expect(_fill(tester), theme.colors.buttonPrimary);
    });

    testWidgets('semantics: enabled button exposes label and tap', (
      tester,
    ) async {
      final handle = tester.ensureSemantics();
      await pumpCarbon(
        tester,
        _aligned(CarbonButton(key: _btn, label: 'Save', onPressed: () {})),
      );
      expect(
        tester.getSemantics(find.byKey(_btn)),
        matchesSemantics(
          label: 'Save',
          isButton: true,
          hasEnabledState: true,
          isEnabled: true,
          isFocusable: true,
          hasTapAction: true,
          hasFocusAction: true,
        ),
      );
      handle.dispose();
    });

    testWidgets('icon-only exposes its semantic label', (tester) async {
      final handle = tester.ensureSemantics();
      await pumpCarbon(
        tester,
        _aligned(
          CarbonButton.iconOnly(
            key: _btn,
            icon: const CarbonIcon(CarbonIcons.trashCan),
            semanticLabel: 'Delete file',
            onPressed: () {},
          ),
        ),
      );
      expect(find.bySemanticsLabel('Delete file'), findsOneWidget);
      handle.dispose();
    });
  });

  group('busy', () {
    testWidgets('blocks tap and keys but keeps focus', (tester) async {
      var count = 0;
      final node = FocusNode();
      addTearDown(node.dispose);
      Widget tree(bool busy) => _aligned(
        CarbonButton(
          key: _btn,
          label: 'Save',
          busy: busy,
          focusNode: node,
          onPressed: () => count++,
        ),
      );
      await pumpCarbon(tester, tree(false));
      node.requestFocus();
      await tester.pump();
      await pumpCarbon(tester, tree(true));
      expect(node.hasFocus, isTrue);
      await tester.tap(find.byKey(_btn));
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.sendKeyEvent(LogicalKeyboardKey.space);
      await tester.pump(const Duration(milliseconds: 100));
      expect(count, 0);
      await pumpCarbon(tester, tree(false));
      await tester.tap(find.byKey(_btn));
      expect(count, 1);
    });

    testWidgets('keeps its footprint for text, icon and icon-only', (
      tester,
    ) async {
      final builders = <Widget Function(bool)>[
        (busy) => _aligned(
          CarbonButton(key: _btn, label: 'Save changes', busy: busy, onPressed: () {}),
        ),
        (busy) => _aligned(
          CarbonButton(
            key: _btn,
            label: 'Save changes',
            icon: const CarbonIcon(CarbonIcons.checkmark),
            busy: busy,
            onPressed: () {},
          ),
        ),
        (busy) => _aligned(
          CarbonButton.iconOnly(
            key: _btn,
            icon: const CarbonIcon(CarbonIcons.add),
            semanticLabel: 'Add',
            busy: busy,
            onPressed: () {},
          ),
        ),
      ];
      for (final build in builders) {
        await pumpCarbon(tester, build(false));
        final idle = tester.getSize(find.byKey(_btn));
        await pumpCarbon(tester, build(true));
        expect(tester.getSize(find.byKey(_btn)), idle);
        expect(find.byType(CarbonSpinner), findsOneWidget);
        await pumpCarbon(tester, build(false));
        expect(find.byType(CarbonSpinner), findsNothing);
      }
    });

    testWidgets('announces the localized loading string', (tester) async {
      final handle = tester.ensureSemantics();
      await pumpCarbon(
        tester,
        _aligned(
          CarbonButton(key: _btn, label: 'Save', busy: true, onPressed: () {}),
        ),
      );
      expect(
        tester.getSemantics(find.byKey(_btn)),
        matchesSemantics(
          label: 'Save',
          value: 'Loading',
          isButton: true,
          hasEnabledState: true,
          isEnabled: true,
          isFocusable: true,
          hasTapAction: true,
          hasFocusAction: true,
        ),
      );
      handle.dispose();
    });

    testWidgets('busy at 200% text does not overflow', (tester) async {
      await pumpCarbon(
        tester,
        _host(
          CarbonButton(
            key: _btn,
            label: 'Save changes to the project',
            icon: const CarbonIcon(CarbonIcons.checkmark),
            busy: true,
            onPressed: () {},
          ),
          width: 220,
        ),
        textScale: 2,
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('busy spinner stops under reduced motion', (tester) async {
      await pumpCarbon(
        tester,
        _aligned(
          CarbonButton(key: _btn, label: 'Save', busy: true, onPressed: () {}),
        ),
        reduceMotion: true,
      );
      await tester.pump(const Duration(milliseconds: 100));
      expect(tester.binding.transientCallbackCount, 0);
    });
  });

  group('kinds and states', () {
    testWidgets('every kind renders enabled, disabled and busy', (
      tester,
    ) async {
      for (final kind in CarbonButtonKind.values) {
        for (final scheme in CarbonThemeScheme.values) {
          for (final (enabled, busy) in [(true, false), (false, false), (true, true)]) {
            await pumpCarbon(
              tester,
              _aligned(
                CarbonButton(
                  key: _btn,
                  label: 'Action',
                  kind: kind,
                  busy: busy,
                  icon: const CarbonIcon(CarbonIcons.add),
                  onPressed: enabled ? () {} : null,
                ),
              ),
              theme: CarbonThemeData(scheme: scheme),
            );
            await tester.pump(const Duration(milliseconds: 20));
            expect(tester.takeException(), isNull, reason: '$kind $scheme');
          }
        }
      }
    });

    testWidgets('filled kinds use their role colors and react to hover/press', (
      tester,
    ) async {
      final theme = CarbonThemeData();
      final c = theme.colors;
      await pumpCarbon(
        tester,
        _aligned(
          CarbonButton(
            key: _btn,
            label: 'Go',
            kind: CarbonButtonKind.secondary,
            onPressed: () {},
          ),
        ),
        theme: theme,
      );
      expect(_fill(tester), c.buttonSecondary);
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      addTearDown(mouse.removePointer);
      await mouse.addPointer(location: Offset.zero);
      await mouse.moveTo(tester.getCenter(find.byKey(_btn)));
      await tester.pump();
      expect(_fill(tester), c.buttonSecondaryHover);
      await mouse.down(tester.getCenter(find.byKey(_btn)));
      await tester.pump();
      expect(_fill(tester), c.buttonSecondaryActive);
      await mouse.up();
    });

    testWidgets('tertiary is outlined at rest and fills on hover', (
      tester,
    ) async {
      final theme = CarbonThemeData();
      await pumpCarbon(
        tester,
        _aligned(
          CarbonButton(
            key: _btn,
            label: 'Go',
            kind: CarbonButtonKind.tertiary,
            onPressed: () {},
          ),
        ),
        theme: theme,
      );
      expect(_fill(tester)!.a, 0);
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      addTearDown(mouse.removePointer);
      await mouse.addPointer(location: tester.getCenter(find.byKey(_btn)));
      await tester.pump();
      expect(_fill(tester), theme.colors.buttonTertiaryHover);
    });

    testWidgets('keyboard focus shows the ring, mouse focus does not', (
      tester,
    ) async {
      FocusManager.instance.highlightStrategy =
          FocusHighlightStrategy.alwaysTraditional;
      addTearDown(
        () => FocusManager.instance.highlightStrategy =
            FocusHighlightStrategy.automatic,
      );
      final node = FocusNode();
      addTearDown(node.dispose);
      await pumpCarbon(
        tester,
        _aligned(
          CarbonButton(
            key: _btn,
            label: 'Save',
            focusNode: node,
            onPressed: () {},
          ),
        ),
      );
      bool ring() => tester
          .widgetList<CustomPaint>(
            find.descendant(
              of: find.byKey(_btn),
              matching: find.byType(CustomPaint),
            ),
          )
          .any((p) => p.foregroundPainter != null);
      expect(ring(), isFalse);
      node.requestFocus();
      await tester.pump();
      expect(ring(), isTrue);
    });
  });

  group('expanded', () {
    for (final open in [true, false]) {
      testWidgets('expanded: $open is announced', (tester) async {
        final handle = tester.ensureSemantics();
        await pumpCarbon(
          tester,
          _aligned(
            CarbonButton(
              key: _btn,
              label: 'Details',
              expanded: open,
              onPressed: () {},
            ),
          ),
        );
        expect(
          tester.getSemantics(find.byKey(_btn)),
          matchesSemantics(
            label: 'Details',
            isButton: true,
            hasEnabledState: true,
            isEnabled: true,
            isFocusable: true,
            hasTapAction: true,
            hasFocusAction: true,
            hasExpandedState: true,
            isExpanded: open,
          ),
        );
        handle.dispose();
      });
    }

    testWidgets('null says nothing about expansion', (tester) async {
      final handle = tester.ensureSemantics();
      await pumpCarbon(
        tester,
        _aligned(CarbonButton(key: _btn, label: 'Details', onPressed: () {})),
      );
      expect(
        tester.getSemantics(find.byKey(_btn)),
        matchesSemantics(
          label: 'Details',
          isButton: true,
          hasEnabledState: true,
          isEnabled: true,
          isFocusable: true,
          hasTapAction: true,
          hasFocusAction: true,
        ),
      );
      handle.dispose();
    });

    testWidgets('an icon-only button can disclose too', (tester) async {
      final handle = tester.ensureSemantics();
      await pumpCarbon(
        tester,
        _aligned(
          CarbonButton.iconOnly(
            key: _btn,
            icon: const CarbonIcon(CarbonIcons.close),
            semanticLabel: 'Toggle',
            expanded: true,
            onPressed: () {},
          ),
        ),
      );
      expect(
        tester.getSemantics(find.bySemanticsLabel('Toggle')),
        matchesSemantics(
          label: 'Toggle',
          isButton: true,
          hasEnabledState: true,
          isEnabled: true,
          isFocusable: true,
          hasTapAction: true,
          hasFocusAction: true,
          hasExpandedState: true,
          isExpanded: true,
        ),
      );
      handle.dispose();
    });
  });

  group('lifecycle', () {
    testWidgets('density and theme switches keep focus', (tester) async {
      final node = FocusNode();
      addTearDown(node.dispose);
      final harness = await pumpCarbon(
        tester,
        _aligned(
          CarbonButton(key: _btn, label: 'Save', focusNode: node, onPressed: () {}),
        ),
      );
      node.requestFocus();
      await tester.pump();
      await harness.setDensity(tester, CarbonDensity.touch);
      await harness.setTheme(
        tester,
        CarbonThemeData(
          scheme: CarbonThemeScheme.gray90,
          density: CarbonDensity.touch,
        ),
      );
      expect(node.hasFocus, isTrue);
    });

    testWidgets('focus node replacement moves focus handling', (tester) async {
      final a = FocusNode();
      final b = FocusNode();
      addTearDown(a.dispose);
      addTearDown(b.dispose);
      Widget tree(FocusNode n) => _aligned(
        CarbonButton(key: _btn, label: 'Save', focusNode: n, onPressed: () {}),
      );
      await pumpCarbon(tester, tree(a));
      await pumpCarbon(tester, tree(b));
      b.requestFocus();
      await tester.pump();
      expect(b.hasFocus, isTrue);
      var count = 0;
      await pumpCarbon(
        tester,
        _aligned(
          CarbonButton(
            key: _btn,
            label: 'Save',
            focusNode: b,
            onPressed: () => count++,
          ),
        ),
      );
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      expect(count, 1);
    });

    testWidgets('repeated mount and unmount is clean', (tester) async {
      for (var i = 0; i < 4; i++) {
        await pumpCarbon(
          tester,
          _aligned(
            CarbonButton(key: _btn, label: 'Save', busy: i.isEven, onPressed: () {}),
          ),
        );
        await pumpCarbon(tester, _aligned(const SizedBox()));
      }
      expect(tester.takeException(), isNull);
      expect(tester.binding.transientCallbackCount, 0);
    });
  });

  group('CarbonButtonSet', () {
    Widget set({
      CarbonButtonSetAlignment alignment = CarbonButtonSetAlignment.end,
      List<VoidCallback?>? taps,
    }) => CarbonButtonSet(
      alignment: alignment,
      children: [
        CarbonButton(
          key: const Key('cancel'),
          label: 'Cancel',
          kind: CarbonButtonKind.secondary,
          onPressed: taps?[0] ?? () {},
        ),
        CarbonButton(
          key: const Key('ok'),
          label: 'Confirm',
          onPressed: taps?[1] ?? () {},
        ),
      ],
    );

    testWidgets('end alignment keeps natural widths at the end', (
      tester,
    ) async {
      await pumpCarbon(tester, _host(set(), width: 500));
      final cancel = tester.getRect(find.byKey(const Key('cancel')));
      final ok = tester.getRect(find.byKey(const Key('ok')));
      expect(cancel.top, ok.top);
      expect(cancel.right + 1, ok.left);
      expect(ok.right, 500);
      expect(cancel.height, ok.height);
      expect(tester.getSize(find.byType(CarbonButtonSet)).width, 500);
    });

    testWidgets('fill shares the width equally', (tester) async {
      await pumpCarbon(
        tester,
        _host(set(alignment: CarbonButtonSetAlignment.fill), width: 401),
      );
      final cancel = tester.getRect(find.byKey(const Key('cancel')));
      final ok = tester.getRect(find.byKey(const Key('ok')));
      expect(cancel.width, ok.width);
      expect(cancel.left, 0);
      expect(ok.right, 401);
    });

    testWidgets('stacks with the last button on top when narrow', (
      tester,
    ) async {
      await pumpCarbon(
        tester,
        _host(set(alignment: CarbonButtonSetAlignment.fill), width: 120),
      );
      final cancel = tester.getRect(find.byKey(const Key('cancel')));
      final ok = tester.getRect(find.byKey(const Key('ok')));
      expect(ok.top, lessThan(cancel.top));
      expect(ok.width, 120);
      expect(cancel.width, 120);
      expect(tester.takeException(), isNull);
    });

    testWidgets('stacks at 200% text instead of clipping labels', (
      tester,
    ) async {
      await pumpCarbon(tester, _host(set(), width: 260), textScale: 2);
      final cancel = tester.getRect(find.byKey(const Key('cancel')));
      final ok = tester.getRect(find.byKey(const Key('ok')));
      expect(cancel.top, isNot(ok.top));
      expect(tester.takeException(), isNull);
    });

    testWidgets('RTL mirrors the row and keeps buttons tappable', (
      tester,
    ) async {
      var cancelTaps = 0;
      var okTaps = 0;
      await pumpCarbon(
        tester,
        _host(
          set(taps: [() => cancelTaps++, () => okTaps++]),
          width: 500,
        ),
        dir: TextDirection.rtl,
      );
      final origin = tester.getTopLeft(find.byType(CarbonButtonSet));
      final cancel = tester
          .getRect(find.byKey(const Key('cancel')))
          .shift(-origin);
      final ok = tester.getRect(find.byKey(const Key('ok'))).shift(-origin);
      expect(ok.left, 0);
      expect(cancel.left, greaterThan(ok.left));
      await tester.tap(find.byKey(const Key('cancel')));
      await tester.tap(find.byKey(const Key('ok')));
      expect([cancelTaps, okTaps], [1, 1]);
    });

    testWidgets('both buttons tap independently in a row and stacked', (
      tester,
    ) async {
      var a = 0;
      var b = 0;
      for (final w in [500.0, 100.0]) {
        await pumpCarbon(
          tester,
          _host(set(taps: [() => a++, () => b++]), width: w),
        );
        await tester.tap(find.byKey(const Key('cancel')));
        await tester.tap(find.byKey(const Key('ok')));
      }
      expect([a, b], [2, 2]);
    });

    testWidgets('unbounded width shrink-wraps', (tester) async {
      await pumpCarbon(
        tester,
        _aligned(
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: set(),
          ),
        ),
      );
      expect(tester.takeException(), isNull);
      final cancel = tester.getRect(find.byKey(const Key('cancel')));
      final ok = tester.getRect(find.byKey(const Key('ok')));
      expect(ok.left, cancel.right + 1);
    });
  });

  testWidgets('leading sits before the label inside the button', (
    tester,
  ) async {
    final handle = tester.ensureSemantics();
    await pumpCarbon(
      tester,
      Align(
        alignment: AlignmentDirectional.topStart,
        child: CarbonButton(
          key: _btn,
          label: 'Laptop',
          kind: CarbonButtonKind.ghost,
          leading: const SizedBox.square(
            key: ValueKey('dot'),
            dimension: 8,
          ),
          onPressed: () {},
        ),
      ),
    );
    final button = tester.getRect(find.byKey(_btn));
    final dot = tester.getRect(find.byKey(const ValueKey('dot')));
    expect(button.contains(dot.center), isTrue);
    expect(dot.right, lessThan(tester.getRect(find.text('Laptop')).left));
    expect(
      tester.getSemantics(find.byKey(_btn)),
      isSemantics(label: 'Laptop', isButton: true),
    );
    handle.dispose();
  });

  group('content', () {
    const iconKey = ValueKey('glyph');
    Widget button(CarbonButtonContent content, {bool expand = true}) {
      final b = CarbonButton(
        key: _btn,
        label: 'Password',
        kind: CarbonButtonKind.tertiary,
        content: content,
        expand: expand,
        icon: const SizedBox.square(key: iconKey, dimension: 16),
        onPressed: () {},
      );
      // A tight 200 px host would stretch the button whatever `expand` says,
      // so the shrink-to-content case must size from its own content.
      return expand ? _host(b, width: 200) : _aligned(b);
    }

    testWidgets('centered puts the icon before the label, the pair centred', (
      tester,
    ) async {
      await pumpCarbon(tester, button(CarbonButtonContent.centered));
      final box = tester.getRect(find.byKey(_btn));
      final icon = tester.getRect(find.byKey(iconKey));
      final label = tester.getRect(find.text('Password'));
      expect(icon.right, lessThan(label.left));
      expect(label.left - icon.right, CarbonSpacing.spacing03);
      expect(
        (icon.left - box.left) - (box.right - label.right),
        closeTo(0, 0.5),
      );
    });

    testWidgets('centered pads 8 px when the pair fills the button', (
      tester,
    ) async {
      await pumpCarbon(
        tester,
        button(CarbonButtonContent.centered, expand: false),
      );
      final box = tester.getRect(find.byKey(_btn));
      expect(
        tester.getRect(find.byKey(iconKey)).left - box.left,
        CarbonSpacing.spacing03,
      );
      expect(
        box.right - tester.getRect(find.text('Password')).right,
        CarbonSpacing.spacing03,
      );
    });

    testWidgets('standard keeps the label first and the icon at the end', (
      tester,
    ) async {
      await pumpCarbon(tester, button(CarbonButtonContent.standard));
      final box = tester.getRect(find.byKey(_btn));
      final icon = tester.getRect(find.byKey(iconKey));
      expect(tester.getRect(find.text('Password')).right, lessThan(icon.left));
      expect(box.right - icon.right, CarbonSpacing.spacing05);
    });
  });

  group('neutral', () {
    Color? labelColor(WidgetTester tester) =>
        tester.widget<Text>(find.text('Value')).style?.color;

    testWidgets('ghost label is textPrimary at rest and on hover', (
      tester,
    ) async {
      final c = CarbonThemeData().colors;
      await pumpCarbon(
        tester,
        _aligned(
          CarbonButton(
            key: _btn,
            label: 'Value',
            kind: CarbonButtonKind.ghost,
            neutral: true,
            onPressed: () {},
          ),
        ),
      );
      expect(labelColor(tester), c.textPrimary);
      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      addTearDown(mouse.removePointer);
      await mouse.addPointer(location: Offset.zero);
      await mouse.moveTo(tester.getCenter(find.byKey(_btn)));
      await tester.pump();
      expect(labelColor(tester), c.textPrimary);
      expect(_fill(tester), c.backgroundHover);
    });

    testWidgets('a plain ghost label still uses the link colour', (
      tester,
    ) async {
      final c = CarbonThemeData().colors;
      await pumpCarbon(
        tester,
        _aligned(
          CarbonButton(
            key: _btn,
            label: 'Value',
            kind: CarbonButtonKind.ghost,
            onPressed: () {},
          ),
        ),
      );
      expect(labelColor(tester), c.linkPrimary);
    });

    test('is rejected for a kind other than ghost', () {
      expect(
        () => CarbonButton(label: 'Value', neutral: true, onPressed: () {}),
        throwsAssertionError,
      );
    });
  });

  group('maxLines', () {
    int lines(WidgetTester tester) {
      final text = tester.renderObject<RenderParagraph>(
        find.descendant(of: find.byKey(_btn), matching: find.byType(RichText)).first,
      );
      final boxes = text.getBoxesForSelection(
        TextSelection(
          baseOffset: 0,
          extentOffset: text.text.toPlainText().length,
        ),
      );
      return boxes.map((b) => b.top.round()).toSet().length;
    }

    testWidgets('clamps a long label to one line with an ellipsis', (
      tester,
    ) async {
      await pumpCarbon(
        tester,
        _host(
          CarbonButton(
            key: _btn,
            label: 'A rather long button label that must not wrap',
            maxLines: 1,
            onPressed: () {},
          ),
          width: 160,
        ),
      );
      expect(tester.takeException(), isNull);
      expect(lines(tester), 1);
      final text = tester.widget<Text>(
        find.descendant(of: find.byKey(_btn), matching: find.byType(Text)).first,
      );
      expect(text.overflow, TextOverflow.ellipsis);
      expect(tester.getSize(find.byKey(_btn)).width, lessThanOrEqualTo(160));
    });

    testWidgets('default still wraps', (tester) async {
      await pumpCarbon(
        tester,
        _host(
          CarbonButton(
            key: _btn,
            label: 'A rather long button label that must wrap',
            onPressed: () {},
          ),
          width: 160,
        ),
      );
      expect(lines(tester), greaterThan(1));
    });
  });

  group('icon button selected', () {
    Widget button({bool? selected, VoidCallback? onPressed}) => _aligned(
      CarbonButton.iconOnly(
        key: _btn,
        icon: const CarbonIcon(CarbonIcons.settings),
        semanticLabel: 'Settings',
        selected: selected,
        onPressed: onPressed ?? () {},
      ),
    );

    testWidgets('selected fills with background-selected, hover deepens it', (
      tester,
    ) async {
      final colors = CarbonThemeData().colors;
      await pumpCarbon(tester, button(selected: false));
      expect(_fill(tester), isNot(colors.backgroundSelected));
      await pumpCarbon(tester, button(selected: true));
      expect(_fill(tester), colors.backgroundSelected);

      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: const Offset(900, 500));
      addTearDown(mouse.removePointer);
      await mouse.moveTo(tester.getCenter(find.byKey(_btn)));
      await tester.pump();
      expect(_fill(tester), colors.backgroundSelectedHover);
    });

    testWidgets('selecting does not change the footprint', (tester) async {
      await pumpCarbon(tester, button(selected: false));
      final before = tester.getSize(find.byKey(_btn));
      await pumpCarbon(tester, button(selected: true));
      expect(tester.getSize(find.byKey(_btn)), before);
    });

    testWidgets('announces the toggled state only when it is a toggle', (
      tester,
    ) async {
      final handle = tester.ensureSemantics();
      for (final (selected, expected) in [
        (true, Tristate.isTrue),
        (false, Tristate.isFalse),
        (null, Tristate.none),
      ]) {
        await pumpCarbon(tester, button(selected: selected));
        expect(
          tester.getSemantics(inside(_btn)).flagsCollection.isToggled,
          expected,
          reason: '$selected',
        );
      }
      handle.dispose();
    });
  });

  group('trailing label', () {
    Widget button({bool busy = false, String? trailing = '3'}) => _aligned(
      CarbonButton(
        key: _btn,
        label: 'Commit',
        trailingLabel: trailing,
        busy: busy,
        onPressed: () {},
      ),
    );

    testWidgets('draws after the label in the label style and folds into the name', (
      tester,
    ) async {
      final handle = tester.ensureSemantics();
      await pumpCarbon(tester, button());
      final label = tester.getRect(find.text('Commit'));
      final trailing = tester.getRect(find.text('3'));
      expect(trailing.left, greaterThan(label.right));
      final a = tester.widget<Text>(find.text('Commit')).style!;
      final b = tester.widget<Text>(find.text('3')).style!;
      expect(b.color, a.color);
      expect(b.fontSize, a.fontSize);
      expect(find.bySemanticsLabel('Commit, 3'), findsOneWidget);
      handle.dispose();
    });

    testWidgets('busy shows the spinner, keeps the label and the footprint', (
      tester,
    ) async {
      await pumpCarbon(tester, button());
      final before = tester.getSize(find.byKey(_btn));
      await pumpCarbon(tester, button(busy: true));
      expect(find.byType(CarbonSpinner), findsOneWidget);
      expect(find.text('Commit'), findsOneWidget);
      expect(tester.getSize(find.byKey(_btn)).width, before.width);
    });

    testWidgets('null trailing label changes nothing', (tester) async {
      final handle = tester.ensureSemantics();
      await pumpCarbon(tester, button(trailing: null));
      expect(find.bySemanticsLabel('Commit'), findsOneWidget);
      handle.dispose();
    });
  });

  group('icon button badge', () {
    Widget button({int? count, bool disabled = false}) => _aligned(
      CarbonButton.iconOnly(
        key: _btn,
        icon: const CarbonIcon(CarbonIcons.notification),
        semanticLabel: 'Open ports',
        badgeCount: count,
        onPressed: disabled ? null : () {},
      ),
    );

    testWidgets('paints the number without changing the layout box', (
      tester,
    ) async {
      await pumpCarbon(tester, button());
      final before = tester.getSize(find.byKey(_btn));
      expect(find.text('2'), findsNothing);
      await pumpCarbon(tester, button(count: 2));
      expect(find.text('2'), findsOneWidget);
      expect(tester.getSize(find.byKey(_btn)), before);
      await pumpCarbon(tester, button(count: 1234));
      expect(find.text('999+'), findsOneWidget);
      expect(tester.getSize(find.byKey(_btn)), before);
    });

    testWidgets('zero shows a dot with no text', (tester) async {
      await pumpCarbon(tester, button());
      final before = tester.getSize(find.byKey(_btn));
      await pumpCarbon(tester, button(count: 0));
      expect(
        find.descendant(of: find.byKey(_btn), matching: find.text('0')),
        findsNothing,
      );
      expect(tester.getSize(find.byKey(_btn)), before);
      final dot = find.descendant(
        of: find.byKey(_btn),
        matching: find.byWidgetPredicate(
          (w) =>
              w is SizedBox &&
              w.width == CarbonSpacing.spacing03 &&
              w.height == CarbonSpacing.spacing03,
        ),
      );
      expect(dot, findsOneWidget);
    });

    testWidgets('folds a positive count into the accessible name', (
      tester,
    ) async {
      final handle = tester.ensureSemantics();
      await pumpCarbon(tester, button(count: 2));
      expect(tester.getSemantics(inside(_btn)).label, 'Open ports, 2');
      await pumpCarbon(tester, button(count: 0));
      expect(tester.getSemantics(inside(_btn)).label, 'Open ports');
      await pumpCarbon(tester, button());
      expect(tester.getSemantics(inside(_btn)).label, 'Open ports');
      handle.dispose();
    });

    testWidgets('a disabled button shows and announces no badge', (
      tester,
    ) async {
      final handle = tester.ensureSemantics();
      await pumpCarbon(tester, button(count: 2, disabled: true));
      expect(find.text('2'), findsNothing);
      expect(tester.getSemantics(inside(_btn)).label, 'Open ports');
      handle.dispose();
    });

    testWidgets('sits in the button corner', (tester) async {
      await pumpCarbon(tester, button(count: 2));
      final box = tester.getRect(find.byKey(_btn));
      final pill = tester.getRect(
        find
            .ancestor(of: find.text('2'), matching: find.byType(DecoratedBox))
            .first,
      );
      expect(pill.top - box.top, CarbonSpacing.spacing02);
      expect(box.right - pill.right, CarbonSpacing.spacing02);
    });

    testWidgets('tone picks the fill; error by default', (tester) async {
      Color fill() => (tester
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
      final colors = CarbonThemeData().colors;
      await pumpCarbon(tester, button(count: 2));
      expect(fill(), colors.supportError);
      await pumpCarbon(
        tester,
        _aligned(
          CarbonButton.iconOnly(
            key: _btn,
            icon: const CarbonIcon(CarbonIcons.notification),
            semanticLabel: 'Open ports',
            badgeCount: 2,
            badgeTone: CarbonBadgeTone.brand,
            onPressed: () {},
          ),
        ),
      );
      expect(fill(), colors.backgroundBrand);
    });

    testWidgets('a badge never takes the tap', (tester) async {
      var taps = 0;
      await pumpCarbon(
        tester,
        _aligned(
          CarbonButton.iconOnly(
            key: _btn,
            icon: const CarbonIcon(CarbonIcons.notification),
            semanticLabel: 'Open ports',
            badgeCount: 3,
            onPressed: () => taps++,
          ),
        ),
      );
      await tester.tap(find.text('3'));
      expect(taps, 1);
    });
  });

  group('disabled button with a tooltip', () {
    const tip = 'Nothing to commit';

    Widget host({
      required bool focusable,
      FocusNode? node,
      bool iconOnly = false,
    }) => Center(
      child: CarbonTooltip(
        message: tip,
        showDelay: Duration.zero,
        child: iconOnly
            ? CarbonButton.iconOnly(
                key: _btn,
                icon: const CarbonIcon(CarbonIcons.settings),
                semanticLabel: 'Settings',
                focusNode: node,
                focusableWhenDisabled: focusable,
              )
            : CarbonButton(
                key: _btn,
                label: 'Commit',
                focusNode: node,
                focusableWhenDisabled: focusable,
              ),
      ),
    );

    setUp(() {
      FocusManager.instance.highlightStrategy =
          FocusHighlightStrategy.alwaysTraditional;
    });
    tearDown(() {
      FocusManager.instance.highlightStrategy =
          FocusHighlightStrategy.automatic;
    });

    for (final iconOnly in [false, true]) {
      testWidgets('hover shows the reason (iconOnly: $iconOnly)', (
        tester,
      ) async {
        await pumpCarbon(tester, host(focusable: false, iconOnly: iconOnly));
        final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
        await mouse.addPointer(location: const Offset(1, 1));
        addTearDown(mouse.removePointer);
        await mouse.moveTo(tester.getCenter(find.byKey(_btn)));
        await tester.pump();
        await tester.pump();
        expect(find.text(tip), findsOneWidget);
      });
    }

    testWidgets('keyboard focus shows the reason when focusable', (
      tester,
    ) async {
      final node = FocusNode();
      addTearDown(node.dispose);
      await pumpCarbon(tester, host(focusable: true, node: node));
      node.requestFocus();
      await tester.pump();
      await tester.pump();
      expect(node.hasFocus, isTrue);
      expect(find.text(tip), findsOneWidget);
    });

    testWidgets('without the opt-in a disabled button cannot be focused', (
      tester,
    ) async {
      final node = FocusNode();
      addTearDown(node.dispose);
      await pumpCarbon(tester, host(focusable: false, node: node));
      node.requestFocus();
      await tester.pump();
      await tester.pump();
      expect(node.hasFocus, isFalse);
      expect(find.text(tip), findsNothing);
    });

    testWidgets('long press shows the reason', (tester) async {
      await pumpCarbon(tester, host(focusable: false));
      await tester.longPress(find.byKey(_btn));
      await tester.pump();
      expect(find.text(tip), findsOneWidget);
    });

    testWidgets('stays disabled and inert while focusable', (tester) async {
      final handle = tester.ensureSemantics();
      final node = FocusNode();
      addTearDown(node.dispose);
      var activations = 0;
      await pumpCarbon(
        tester,
        Actions(
          actions: {
            ActivateIntent: CallbackAction<ActivateIntent>(
              onInvoke: (_) {
                activations++;
                return null;
              },
            ),
          },
          child: host(focusable: true, node: node),
        ),
      );
      node.requestFocus();
      await tester.pump();
      expect(node.hasFocus, isTrue);
      await tester.tap(find.byKey(_btn));
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.sendKeyEvent(LogicalKeyboardKey.space);
      expect(activations, 0);
      final data = tester.getSemantics(find.text('Commit')).getSemanticsData();
      expect(data.flagsCollection.isEnabled, Tristate.isFalse);
      expect(data.hasAction(SemanticsAction.tap), isFalse);
      handle.dispose();
    });
  });

  group('flushStart', () {
    Widget column(VoidCallback onPressed) => Padding(
      padding: const EdgeInsets.all(40),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text('Message'),
          CarbonButton(
            key: _btn,
            label: 'Retry',
            kind: CarbonButtonKind.ghost,
            flushStart: true,
            onPressed: onPressed,
          ),
        ],
      ),
    );

    testWidgets('the label lines up with the text above it, and the shifted '
        'button still takes the tap', (tester) async {
      var taps = 0;
      await pumpCarbon(tester, _host(column(() => taps++)));
      expect(
        tester.getTopLeft(find.text('Retry')).dx,
        tester.getTopLeft(find.text('Message')).dx,
      );
      await tester.tapAt(tester.getCenter(find.text('Retry')));
      expect(taps, 1);
    });

    testWidgets('right to left it lines up with the text on the right', (
      tester,
    ) async {
      await pumpCarbon(
        tester,
        _host(column(() {})),
        dir: TextDirection.rtl,
      );
      expect(
        tester.getTopRight(find.text('Retry')).dx,
        tester.getTopRight(find.text('Message')).dx,
      );
    });
  });
}
