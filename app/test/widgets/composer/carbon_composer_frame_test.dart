import 'package:antgrid/design/ab_carbon.dart';
import 'package:antgrid/widgets/composer/carbon_composer_frame.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

Future<void> _pump(
  WidgetTester tester,
  FocusNode node, {
  bool enabled = true,
}) => tester.pumpWidget(
  MaterialApp(
    home: Scaffold(
      body: AbCarbonScope(
        child: Center(
          child: CarbonComposerFrame(
            focusNode: node,
            enabled: enabled,
            child: Focus(
              focusNode: node,
              child: const SizedBox(width: 200, height: 80),
            ),
          ),
        ),
      ),
    ),
  ),
);

Color _border(WidgetTester tester) {
  final container = tester.widget<Container>(
    find.descendant(
      of: find.byType(CarbonComposerFrame),
      matching: find.byType(Container),
    ).first,
  );
  final deco = container.foregroundDecoration! as BoxDecoration;
  return (deco.border! as Border).top.color;
}

Future<TestGesture> _hover(WidgetTester tester) async {
  final gesture = await tester.createGesture(kind: PointerDeviceKind.mouse);
  addTearDown(gesture.removePointer);
  await gesture.addPointer(location: Offset.zero);
  await gesture.moveTo(tester.getCenter(find.byType(CarbonComposerFrame)));
  await tester.pump();
  return gesture;
}

void main() {
  testWidgets('hover strengthens the border only while enabled', (
    tester,
  ) async {
    final node = FocusNode(canRequestFocus: false);
    addTearDown(node.dispose);

    await _pump(tester, node);
    final rest = _border(tester);
    await _hover(tester);
    expect(_border(tester), isNot(rest));

    await _pump(tester, node, enabled: false);
    expect(_border(tester), rest);
  });

  testWidgets('a tap on the frame focuses the prompt', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    final node = FocusNode();
    addTearDown(node.dispose);
    await _pump(tester, node);
    expect(node.hasFocus, isFalse);

    await tester.tapAt(
      tester.getTopLeft(find.byType(CarbonComposerFrame)) + const Offset(2, 2),
    );
    await tester.pump();
    expect(node.hasFocus, isTrue);
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets('a tap on a disabled frame does not take focus', (tester) async {
    final node = FocusNode();
    addTearDown(node.dispose);
    await _pump(tester, node, enabled: false);

    await tester.tapAt(tester.getCenter(find.byType(CarbonComposerFrame)));
    await tester.pump();
    expect(node.hasFocus, isFalse);
  });
}
