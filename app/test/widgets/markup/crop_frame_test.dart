import 'package:antgrid/design/ab_carbon.dart';
import 'package:antgrid/design/ab_theme.dart';
import 'package:antgrid/widgets/markup/crop_frame.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

const _canvas = Rect.fromLTWH(50, 50, 300, 200);
const _source = Size(600, 400);

Future<ValueNotifier<Rect>> _pump(WidgetTester tester, Rect start) async {
  final crop = ValueNotifier<Rect>(start);
  addTearDown(crop.dispose);
  await tester.pumpWidget(
    MaterialApp(
      theme: ThemeData.dark().copyWith(
        extensions: <ThemeExtension<dynamic>>[kDefaultPalette],
      ),
      home: Scaffold(
        body: Align(
          alignment: Alignment.topLeft,
          child: AbCarbonScope(
            child: SizedBox(
              width: 400,
              height: 300,
              child: ValueListenableBuilder<Rect>(
                valueListenable: crop,
                builder: (_, value, _) => CropFrame(
                  sourceSize: _source,
                  canvas: _canvas,
                  crop: value,
                  onChanged: (r) => crop.value = r,
                ),
              ),
            ),
          ),
        ),
      ),
    ),
  );
  return crop;
}

Future<void> _drag(WidgetTester tester, Key key, Offset by) async {
  await tester.drag(find.byKey(key), by);
  await tester.pump();
}

void main() {
  testWidgets('a focused handle moves with the arrows and clamps like a drag', (
    tester,
  ) async {
    final crop = await _pump(tester, const Rect.fromLTRB(100, 100, 400, 300));
    Focus.of(
      tester.element(find.byKey(CropFrame.handleKey('topLeft'))),
    ).requestFocus();
    await tester.pump();

    // 8 canvas pixels at half a canvas pixel per source pixel.
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await tester.pump();
    expect(crop.value.left, 116);

    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    for (var i = 0; i < 10; i++) {
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
      await tester.pump();
    }
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    expect(crop.value.top, 0);
    expect(crop.value.bottomRight, const Offset(400, 300));
  });

  testWidgets('the focused body moves the whole crop', (tester) async {
    final crop = await _pump(tester, const Rect.fromLTRB(100, 100, 400, 300));
    Focus.of(tester.element(find.byKey(CropFrame.bodyKey))).requestFocus();
    await tester.pump();

    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pump();

    expect(crop.value, const Rect.fromLTRB(100, 116, 400, 316));
  });

  testWidgets('a corner dragged past the canvas stops at its edge', (
    tester,
  ) async {
    final crop = await _pump(tester, const Rect.fromLTRB(100, 100, 400, 300));

    await _drag(tester, CropFrame.handleKey('topLeft'), const Offset(-500, -500));

    expect(crop.value.topLeft, Offset.zero);
    expect(crop.value.bottomRight, const Offset(400, 300));
  });

  testWidgets('the crop never shrinks below one touch target', (tester) async {
    final crop = await _pump(tester, const Rect.fromLTRB(0, 0, 300, 200));

    await _drag(
      tester,
      CropFrame.handleKey('bottomRight'),
      const Offset(-1000, -1000),
    );

    // 44 logical pixels at half a canvas pixel per source pixel.
    expect(crop.value.width, 88);
    expect(crop.value.height, 88);
    // Too short a side for a middle handle that clears its corners.
    expect(find.byKey(CropFrame.handleKey('top')), findsNothing);
    expect(find.byKey(CropFrame.handleKey('left')), findsNothing);
    expect(find.byKey(CropFrame.handleKey('topLeft')), findsOneWidget);
  });

  testWidgets('dragging inside moves the crop and keeps it on the image', (
    tester,
  ) async {
    final crop = await _pump(tester, const Rect.fromLTRB(100, 100, 300, 250));

    await _drag(tester, CropFrame.bodyKey, const Offset(2000, 2000));

    expect(crop.value.size, const Size(200, 150));
    expect(crop.value.right, 600);
    expect(crop.value.bottom, 400);
  });

  testWidgets('every handle target is a full touch target', (tester) async {
    await _pump(tester, const Rect.fromLTRB(0, 0, 600, 400));

    for (final name in CropFrame.handleNames) {
      final rect = tester.getRect(find.byKey(CropFrame.handleKey(name)));
      expect(rect.size, const Size(44, 44), reason: name);
    }
  });
}
