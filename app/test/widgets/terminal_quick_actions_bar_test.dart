import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:antgrid/design/ab_carbon.dart';
import 'package:antgrid/design/ab_theme.dart';
import 'package:antgrid/widgets/terminal_modifier_keys.dart';
import 'package:antgrid/widgets/terminal_quick_actions_bar.dart';

Widget _harness({
  VoidCallback? onZoomOut,
  VoidCallback? onZoomIn,
  VoidCallback? onZoomReset,
  TerminalModifierLatch? latch,
  void Function(String)? onSendInput,
  bool composeOpen = false,
  VoidCallback? onToggleCompose,
  VoidCallback? onDirectInput,
}) {
  final modifiers = latch ?? TerminalModifierLatch();
  return MaterialApp(
    debugShowCheckedModeBanner: false,
    theme: buildAbTheme(),
    home: Scaffold(
      body: Align(
        alignment: Alignment.bottomCenter,
        child: SizedBox(
          width: 412, // typical phone logical width
          child: AbCarbonScope(
            child: TerminalQuickActionsBar(
              onPick: (_) async => null,
              onPicked: (_) async {},
              uploadBusy: false,
              onUploadError: (_) {},
              onSendInput: onSendInput ?? (_) {},
              onZoomOut: onZoomOut ?? () {},
              onZoomIn: onZoomIn ?? () {},
              onZoomReset: onZoomReset ?? () {},
              modifiers: modifiers,
              onToggleModifier: modifiers.toggle,
              composeOpen: composeOpen,
              onToggleCompose: onToggleCompose ?? () {},
              onDirectInput: onDirectInput ?? () {},
            ),
          ),
        ),
      ),
    ),
  );
}

Finder _key(String label) => find.byWidgetPredicate(
  (w) => w is CarbonInteraction && w.label == label,
);

void main() {
  testWidgets('renders pinned keyboard toggle + scrolling actions', (
    tester,
  ) async {
    await tester.pumpWidget(_harness());
    await tester.pumpAndSettle();

    // Closed, the toggle shows the "raise" affordance (up-chevron). The upload
    // button is the only CarbonButton, and there is no separate compose key.
    expect(find.bySemanticsLabel('Show keyboard'), findsOneWidget);
    expect(find.bySemanticsLabel('Hide keyboard'), findsNothing);
    expect(find.bySemanticsLabel('Compose multi-line input'), findsNothing);
    expect(find.byType(CarbonButton), findsNWidgets(1));
    expect(find.text('Esc'), findsOneWidget);
    expect(find.text('Ctrl'), findsOneWidget);
    expect(find.text('Alt'), findsOneWidget);
    expect(find.text('Shift'), findsOneWidget);
  });

  testWidgets('keys are touch-target tall and as wide as their content', (
    tester,
  ) async {
    await tester.pumpWidget(_harness());
    await tester.pumpAndSettle();

    // The default android test platform resolves touch density.
    const target = 44.0;
    expect(
      tester.getSize(find.byType(TerminalQuickActionsBar)).height,
      target + CarbonBorders.hairline,
    );
    for (final label in ['Enter', 'Up', 'Down', 'Left', 'Right']) {
      final size = tester.getSize(_key(label));
      expect(size.height, target, reason: label);
      expect(size.width, target, reason: label);
    }
    final keyboard = tester.getSize(_key('Show keyboard'));
    expect(keyboard, const Size(target, target));
    for (final label in ['Esc', 'Tab', 'Ctrl', 'Alt', 'Shift']) {
      final size = tester.getSize(_key(label));
      expect(size.height, target, reason: label);
      expect(size.width, greaterThanOrEqualTo(target), reason: label);
    }
    // Content-sized: the longest label is wider than the shortest.
    expect(
      tester.getSize(_key('Shift')).width,
      greaterThan(tester.getSize(_key('Alt')).width),
    );
  });

  testWidgets('arming a modifier does not change the bar height', (
    tester,
  ) async {
    final latch = TerminalModifierLatch();
    await tester.pumpWidget(_harness(latch: latch));
    await tester.pumpAndSettle();
    final rest = tester.getSize(find.byType(TerminalQuickActionsBar)).height;

    await tester.tap(find.text('Ctrl'));
    await tester.pump();
    expect(latch.value.ctrl, isTrue);
    expect(tester.getSize(find.byType(TerminalQuickActionsBar)).height, rest);
  });

  testWidgets('an armed modifier wears the interactive fill', (tester) async {
    final latch = TerminalModifierLatch();
    await tester.pumpWidget(_harness(latch: latch));
    await tester.pumpAndSettle();
    final colors = CarbonTheme.of(tester.element(find.text('Ctrl'))).colors;

    Color? fillOf(String label) => tester
        .widget<Container>(
          find.descendant(
            of: _key(label),
            matching: find.byType(Container),
          ),
        )
        .color;

    expect(fillOf('Ctrl'), colors.layer01);
    await tester.tap(find.text('Ctrl'));
    await tester.pump();
    expect(fillOf('Ctrl'), colors.interactive);
    expect(fillOf('Alt'), colors.layer01);
  });

  testWidgets('has no dedicated Ctrl+C key', (tester) async {
    await tester.pumpWidget(_harness());
    await tester.pumpAndSettle();

    expect(find.text('Ctrl+C'), findsNothing);
  });

  // A tap and a long press on the one pinned key are two different
  // instruments: the box, or the raw keyboard on the terminal.
  testWidgets('long-pressing the keyboard key asks for direct input, a tap '
      'does not', (tester) async {
    var toggles = 0;
    var direct = 0;
    await tester.pumpWidget(
      _harness(
        onToggleCompose: () => toggles++,
        onDirectInput: () => direct++,
      ),
    );
    await tester.pumpAndSettle();

    await tester.longPress(_key('Show keyboard'));
    await tester.pumpAndSettle();
    expect(direct, 1);
    expect(toggles, 0);

    await tester.tap(_key('Show keyboard'));
    await tester.pumpAndSettle();
    expect(direct, 1);
    expect(toggles, 1);
  });

  testWidgets('the keyboard key toggles the prompt box and follows its state', (
    tester,
  ) async {
    var toggles = 0;
    await tester.pumpWidget(_harness(onToggleCompose: () => toggles++));
    await tester.pumpAndSettle();

    await tester.tap(_key('Show keyboard'));
    expect(toggles, 1);

    await tester.pumpWidget(
      _harness(composeOpen: true, onToggleCompose: () => toggles++),
    );
    await tester.pumpAndSettle();
    expect(_key('Hide keyboard'), findsOneWidget);
    expect(_key('Show keyboard'), findsNothing);
    await tester.tap(_key('Hide keyboard'));
    expect(toggles, 2);
  });

  testWidgets('an armed modifier applies to the next bar key, then releases', (
    tester,
  ) async {
    final latch = TerminalModifierLatch();
    final sent = <String>[];
    await tester.pumpWidget(
      _harness(latch: latch, onSendInput: (d) => sent.add(latch.apply(d))),
    );
    await tester.pumpAndSettle();

    await tester.ensureVisible(find.text('Shift'));
    await tester.tap(find.text('Shift'));
    await tester.pump();
    expect(latch.value.shift, isTrue);

    await tester.ensureVisible(find.text('Tab'));
    await tester.tap(find.text('Tab'));
    await tester.pump();
    expect(sent, ['\x1b[Z']);
    expect(latch.value.isEmpty, isTrue);
  });

  testWidgets('zoom keys step out/in and long-press resets', (tester) async {
    var out = 0;
    var zin = 0;
    var reset = 0;
    await tester.pumpWidget(
      _harness(
        onZoomOut: () => out++,
        onZoomIn: () => zin++,
        onZoomReset: () => reset++,
      ),
    );
    await tester.pumpAndSettle();

    final zoomOut = find.bySemanticsLabel('Decrease terminal text size');
    final zoomIn = find.bySemanticsLabel('Increase terminal text size');
    expect(zoomOut, findsOneWidget);
    expect(zoomIn, findsOneWidget);

    // The zoom keys sit at the end of the scrolling strip.
    await tester.ensureVisible(zoomIn);
    await tester.pump();
    await tester.tap(zoomOut);
    await tester.tap(zoomIn);
    await tester.pump();
    expect(out, 1);
    expect(zin, 1);

    await tester.longPress(zoomIn);
    await tester.pump();
    expect(reset, 1);
    // Long-press must not also fire the step it is layered on.
    expect(zin, 1);
  });
}
