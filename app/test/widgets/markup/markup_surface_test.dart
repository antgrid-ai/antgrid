import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:antgrid/design/ab_carbon.dart';
import 'package:antgrid/design/theme_presets.dart';
import 'package:antgrid/widgets/markup/markup_marks.dart';
import 'package:antgrid/widgets/markup/markup_surface.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

const _kSpace = Size(400, 600);

Finder get _canvas => find.byKey(const ValueKey('markup-canvas'));

Finder get _marksPaint => find.byWidgetPredicate(
  (w) =>
      w is CustomPaint && w.painter?.runtimeType.toString() == '_MarksPainter',
);

Widget _host(MarkupController controller, double width, {Size? markSpace}) {
  return MaterialApp(
    theme: ThemeData.dark().copyWith(
      extensions: <ThemeExtension<dynamic>>[kDefaultPalette],
    ),
    home: Scaffold(
      body: Align(
        alignment: Alignment.topLeft,
        child: AbCarbonScope(
          child: SizedBox(
            width: width,
            height: width * 1.5,
            child: MarkupSurface(controller: controller, markSpace: markSpace),
          ),
        ),
      ),
    ),
  );
}

class _Raster {
  _Raster(this.width, this.height, this._rgba);

  final int width;
  final int height;
  final ByteData _rgba;

  int alphaAt(int x, int y) {
    if (x < 0 || y < 0 || x >= width || y >= height) return 0;
    return _rgba.getUint8((y * width + x) * 4 + 3);
  }

  /// The strongest alpha within [radius] pixels of ([x], [y]): a thin
  /// anti-aliased stroke rarely lands exactly on a rounded sample point.
  int maxAlphaNear(double x, double y, {int radius = 2}) {
    var best = 0;
    for (var dy = -radius; dy <= radius; dy++) {
      for (var dx = -radius; dx <= radius; dx++) {
        final a = alphaAt(x.round() + dx, y.round() + dy);
        if (a > best) best = a;
      }
    }
    return best;
  }
}

/// Runs the mounted marks painter against its own box and reads back what it
/// drew.
Future<_Raster> _rasterize(WidgetTester tester) async {
  final paint = tester.widget<CustomPaint>(_marksPaint);
  final size = tester.getSize(_marksPaint);
  return (await tester.runAsync(() async {
    final recorder = ui.PictureRecorder();
    paint.painter!.paint(Canvas(recorder), size);
    final picture = recorder.endRecording();
    final image = await picture.toImage(size.width.ceil(), size.height.ceil());
    final data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
    final raster = _Raster(image.width, image.height, data!);
    image.dispose();
    picture.dispose();
    return raster;
  }))!;
}

void main() {
  late MarkupController controller;

  setUp(() => controller = MarkupController());

  group('MarkupSurface with a markSpace', () {
    testWidgets('a shape keeps its relative position when the host resizes', (
      tester,
    ) async {
      await tester.pumpWidget(_host(controller, 400, markSpace: _kSpace));
      await tester.pumpAndSettle();
      controller.setTool(PreviewDrawTool.rect);
      await tester.pump();

      await tester.dragFrom(
        tester.getTopLeft(_canvas) + const Offset(60, 90),
        const Offset(200, 160),
      );
      await tester.pumpAndSettle();

      final points = controller.marks.single.points;
      final top = points.map((p) => p.dy).reduce((a, b) => a < b ? a : b);
      final midX = (points.first.dx + points.last.dx) / 2;

      for (final width in [400.0, 300.0]) {
        await tester.pumpWidget(_host(controller, width, markSpace: _kSpace));
        await tester.pumpAndSettle();
        final raster = await _rasterize(tester);
        final scale = width / _kSpace.width;

        // The top edge sits at the same fraction of the box at every width...
        expect(
          raster.maxAlphaNear(midX * scale, top * scale),
          greaterThan(200),
          reason: 'top edge at width $width',
        );
        // ...and the rect is hollow, so a point well inside it is clear.
        expect(
          raster.maxAlphaNear(midX * scale, (top + 40) * scale),
          0,
          reason: 'inside the rect at width $width',
        );
      }
    });

    testWidgets('a drag past the edge stays inside the box at any size', (
      tester,
    ) async {
      await tester.pumpWidget(_host(controller, 300, markSpace: _kSpace));
      await tester.pumpAndSettle();

      await tester.drag(_canvas, const Offset(5000, 5000));
      await tester.pumpAndSettle();

      final points = controller.marks.single.points;
      for (final p in points) {
        expect(p.dx, inInclusiveRange(0, _kSpace.width));
        expect(p.dy, inInclusiveRange(0, _kSpace.height));
      }
      // Pinned to the box's far corner, which is the mark space's far corner.
      expect(points.last.dx, closeTo(_kSpace.width, 0.001));
      expect(points.last.dy, closeTo(_kSpace.height, 0.001));

      final raster = await _rasterize(tester);
      expect(
        raster.maxAlphaNear(raster.width - 3.0, raster.height - 3.0, radius: 3),
        greaterThan(0),
      );
    });
  });

  group('MarkupSurface without a markSpace', () {
    testWidgets('stores marks in the box pixels it was drawn in', (
      tester,
    ) async {
      await tester.pumpWidget(_host(controller, 300));
      await tester.pumpAndSettle();

      await tester.drag(_canvas, const Offset(5000, 5000));
      await tester.pumpAndSettle();

      expect(controller.marks.single.points.last.dx, closeTo(300, 0.001));
      expect(controller.marks.single.points.last.dy, closeTo(450, 0.001));
    });
  });

  group('MarkupController', () {
    tearDown(() => controller.dispose());

    PreviewDrawMark addStroke(Offset a, Offset b) {
      controller.startMark(a, const Color(0xFFFF0000));
      controller.extendMark(b);
      controller.endMark();
      return controller.marks.last;
    }

    test('an undoable clear can be undone, restoring marks and history', () {
      addStroke(const Offset(1, 1), const Offset(5, 5));
      addStroke(const Offset(2, 2), const Offset(9, 9));

      controller.clear(undoable: true);
      expect(controller.marks, isEmpty);
      expect(controller.canUndo, isTrue);

      controller.undo();
      expect(controller.marks, hasLength(2));

      // The restored marks are individually undoable again.
      controller.undo();
      expect(controller.marks, hasLength(1));
      controller.undo();
      expect(controller.marks, isEmpty);
      expect(controller.canUndo, isFalse);
    });

    test('an undone clear brings back the note being typed, not a blank one',
        () {
      addStroke(const Offset(1, 1), const Offset(5, 5));
      controller.beginNote(
        const Offset(3, 3),
        const Color(0xFFFF0000),
        const TextStyle(),
      );
      controller.noteController.text = 'look here';

      controller.clear(undoable: true);
      controller.undo();

      expect(controller.marks, hasLength(2));
      expect(controller.marks.last.text, 'look here');
    });

    test('an undone clear drops a note that was left blank', () {
      addStroke(const Offset(1, 1), const Offset(5, 5));
      controller.beginNote(
        const Offset(3, 3),
        const Color(0xFFFF0000),
        const TextStyle(),
      );

      controller.clear(undoable: true);
      controller.undo();

      expect(controller.marks, hasLength(1));
      expect(controller.marks.single.tool, isNot(PreviewDrawTool.note));
    });

    test('a plain clear is final', () {
      addStroke(const Offset(1, 1), const Offset(5, 5));

      controller.clear();

      expect(controller.marks, isEmpty);
      expect(controller.canUndo, isFalse);
    });

    test('external undo steps run in order with the marks', () {
      var undone = 0;
      addStroke(const Offset(1, 1), const Offset(5, 5));
      controller.pushUndo(() => undone++);

      controller.undo();
      expect(undone, 1);
      expect(controller.marks, hasLength(1));

      controller.undo();
      expect(controller.marks, isEmpty);
      expect(undone, 1);
    });

    test('a shape that never moved is dropped with its history step', () {
      controller.setTool(PreviewDrawTool.rect);
      controller.startMark(const Offset(3, 3), const Color(0xFFFF0000));
      controller.endMark();

      expect(controller.marks, isEmpty);
      expect(controller.canUndo, isFalse);
    });
  });
}
