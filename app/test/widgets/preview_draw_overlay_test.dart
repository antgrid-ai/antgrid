import 'dart:convert';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:antgrid/design/ab_carbon.dart';
import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter_test/flutter_test.dart';
import 'package:antgrid/design/theme_presets.dart';
import 'package:antgrid/widgets/preview_draw_overlay.dart';

// A valid 8x8 opaque PNG — small enough to inline, real enough to decode.
final Uint8List _kTinyPng = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAgAAAAICAIAAABLbSncAAAAEUlEQVR4nGMQkdPAihiGlgQA'
  'xkAWgVkQE9kAAAAASUVORK5CYII=',
);

/// Polls [condition] in real time via [WidgetTester.runAsync] — image decode
/// and `Picture.toImage` are real engine work off the fake test clock, so
/// plain `pump()`/`pumpAndSettle()` never observes them finishing.
Future<void> _waitUntil(
  WidgetTester tester,
  bool Function() condition, {
  int maxAttempts = 60,
}) async {
  for (var i = 0; i < maxAttempts; i++) {
    if (condition()) return;
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
    await tester.pump();
  }
  // Let the final `expect` in the caller report the real failure instead of
  // this helper doing it blind.
}

/// What the overlay reported back through its callbacks.
class _Reported {
  bool closed = false;
  Uint8List? sent;
  int captures = 0;
}

Future<_Reported> _pumpOverlay(
  WidgetTester tester, {
  Uint8List? screenshot,
}) async {
  final reported = _Reported();
  await tester.pumpWidget(
    MaterialApp(
      theme: ThemeData.dark().copyWith(
        extensions: <ThemeExtension<dynamic>>[kDefaultPalette],
      ),
      home: Scaffold(
        body: Center(
          child: SizedBox(
            width: 400,
            height: 600,
            child: PreviewDrawOverlay(
              captureScreenshot: () async {
                reported.captures++;
                return screenshot ?? _kTinyPng;
              },
              onClose: () => reported.closed = true,
              onSend: (bytes) => reported.sent = bytes,
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return reported;
}

Finder get _canvas => find.byKey(const ValueKey('preview-draw-canvas'));

Future<void> _drawStroke(WidgetTester tester) async {
  await tester.drag(_canvas, const Offset(40, 40));
  await tester.pumpAndSettle();
}

void main() {
  group('PreviewDrawOverlay', () {
    testWidgets('arming captures nothing — the page is only read on send', (
      tester,
    ) async {
      final reported = await _pumpOverlay(tester);

      // The whole point of drawing on the live page: no screenshot is taken
      // when the overlay comes up, so the preview never freezes or flickers.
      expect(reported.captures, 0);
      expect(find.text('Send'), findsOneWidget);
      expect(find.bySemanticsLabel('Close'), findsOneWidget);
    });

    testWidgets('closing with nothing drawn does not ask first', (
      tester,
    ) async {
      final reported = await _pumpOverlay(tester);

      await tester.tap(find.bySemanticsLabel('Close'));
      await tester.pumpAndSettle();

      expect(find.text('Discard drawing?'), findsNothing);
      expect(reported.closed, isTrue);
    });

    testWidgets('closing with marks asks, and keeps them on decline', (
      tester,
    ) async {
      final reported = await _pumpOverlay(tester);
      await _drawStroke(tester);

      await tester.tap(find.bySemanticsLabel('Close'));
      await tester.pumpAndSettle();
      expect(find.text('Discard drawing?'), findsOneWidget);

      await tester.tap(find.text('Keep drawing'));
      await tester.pumpAndSettle();
      expect(reported.closed, isFalse);

      // The mark that prompted the question survived, so closing asks again.
      await tester.tap(find.bySemanticsLabel('Close'));
      await tester.pumpAndSettle();
      expect(find.text('Discard drawing?'), findsOneWidget);
    });

    testWidgets('confirming the discard closes', (tester) async {
      final reported = await _pumpOverlay(tester);
      await _drawStroke(tester);

      await tester.tap(find.bySemanticsLabel('Close'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Discard'));
      await tester.pumpAndSettle();

      expect(reported.closed, isTrue);
      expect(reported.sent, isNull);
    });

    testWidgets('sending captures once and returns a flattened PNG', (
      tester,
    ) async {
      final reported = await _pumpOverlay(tester);
      await _drawStroke(tester);

      await tester.tap(find.text('Send'));
      await tester.pump();
      await _waitUntil(tester, () => reported.sent != null);
      await tester.pumpAndSettle();

      expect(reported.captures, 1);
      expect(reported.sent, isNotNull);
      // PNG magic bytes, and not simply the input echoed back — the marks
      // were composited onto it.
      expect(reported.sent!.sublist(0, 4), [0x89, 0x50, 0x4E, 0x47]);
      expect(reported.sent, isNot(equals(_kTinyPng)));
    });

    testWidgets(
      'dragging past the canvas edge is clamped rather than left to run off it',
      (tester) async {
        final reported = await _pumpOverlay(tester);

        // A pan keeps reporting positions for as long as the drag is held,
        // however far the pointer strays past the widget's own bounds — the
        // canvas here is 400x600 (see _pumpOverlay), so this drag runs the
        // "pointer" thousands of logical pixels past its edge, roughly where
        // a neighbouring agent panel would sit in the real layout. It must
        // resolve to a normal, finite mark rather than throwing or painting
        // outside the preview.
        await tester.drag(_canvas, const Offset(5000, 5000));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);

        await tester.tap(find.bySemanticsLabel('Close'));
        await tester.pumpAndSettle();
        expect(find.text('Discard drawing?'), findsOneWidget);

        expect(reported.closed, isFalse);
      },
    );

    testWidgets('a shape tool that never dragged leaves no mark behind', (
      tester,
    ) async {
      final reported = await _pumpOverlay(tester);

      await tester.ensureVisible(find.bySemanticsLabel('Rectangle'));
      await tester.pumpAndSettle();
      await tester.tap(find.bySemanticsLabel('Rectangle'));
      await tester.pumpAndSettle();
      // A tap, not a drag: a zero-sized rectangle is invisible, so it must
      // not count as unsaved work at close time.
      await tester.tapAt(tester.getCenter(_canvas));
      await tester.pumpAndSettle();

      await tester.tap(find.bySemanticsLabel('Close'));
      await tester.pumpAndSettle();

      expect(find.text('Discard drawing?'), findsNothing);
      expect(reported.closed, isTrue);
    });

    testWidgets('the note tool places a note where it was tapped', (
      tester,
    ) async {
      final reported = await _pumpOverlay(tester);

      await tester.ensureVisible(find.bySemanticsLabel('Note'));
      await tester.pumpAndSettle();
      await tester.tap(find.bySemanticsLabel('Note'));
      await tester.pumpAndSettle();
      await tester.tapAt(tester.getCenter(_canvas));
      await tester.pumpAndSettle();

      expect(find.byType(TextField), findsOneWidget);
      await tester.enterText(find.byType(TextField), 'broken here');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();

      // Editor gone, and the note it committed counts as work to lose.
      expect(find.byType(TextField), findsNothing);
      await tester.tap(find.bySemanticsLabel('Close'));
      await tester.pumpAndSettle();
      expect(find.text('Discard drawing?'), findsOneWidget);
      expect(reported.closed, isFalse);
    });

    testWidgets('a committed note is stored in the Carbon sans semibold face', (
      tester,
    ) async {
      await _pumpOverlay(tester);

      await tester.ensureVisible(find.bySemanticsLabel('Note'));
      await tester.pumpAndSettle();
      await tester.tap(find.bySemanticsLabel('Note'));
      await tester.pumpAndSettle();
      await tester.tapAt(tester.getCenter(_canvas));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'broken here');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();

      final painter = tester
          .widgetList<CustomPaint>(find.byType(CustomPaint))
          .map((p) => p.painter)
          .whereType<CustomPainter>()
          .firstWhere((p) => p.runtimeType.toString() == '_MarksPainter');
      final marks = (painter as dynamic).marks as List<PreviewDrawMark>;
      final style = marks.single.noteStyle!;
      // Package fonts resolve as packages/carbon_flutter/<family>.
      expect(style.fontFamily, endsWith(CarbonTypography.sansFamily));
      expect(style.fontWeight, FontWeight.w600);
      expect(
        style.fontSize,
        CarbonTheme.of(
          tester.element(
            find
                .descendant(
                  of: find.byType(AbCarbonScope),
                  matching: find.byType(CustomPaint),
                )
                .first,
          ),
        ).typography.headingLarge.fontSize,
      );
    });

    testWidgets('an empty note is dropped rather than left as a mark', (
      tester,
    ) async {
      final reported = await _pumpOverlay(tester);

      await tester.ensureVisible(find.bySemanticsLabel('Note'));
      await tester.pumpAndSettle();
      await tester.tap(find.bySemanticsLabel('Note'));
      await tester.pumpAndSettle();
      await tester.tapAt(tester.getCenter(_canvas));
      await tester.pumpAndSettle();
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await tester.pumpAndSettle();

      await tester.tap(find.bySemanticsLabel('Close'));
      await tester.pumpAndSettle();

      expect(find.text('Discard drawing?'), findsNothing);
      expect(reported.closed, isTrue);
    });

    testWidgets('canceling a note via its close button discards typed text', (
      tester,
    ) async {
      final reported = await _pumpOverlay(tester);

      await tester.ensureVisible(find.bySemanticsLabel('Note'));
      await tester.pumpAndSettle();
      await tester.tap(find.bySemanticsLabel('Note'));
      await tester.pumpAndSettle();
      await tester.tapAt(tester.getCenter(_canvas));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'never mind');

      await tester.tap(find.bySemanticsLabel('Cancel note'));
      await tester.pumpAndSettle();

      expect(find.byType(TextField), findsNothing);
      await tester.tap(find.bySemanticsLabel('Close'));
      await tester.pumpAndSettle();
      expect(find.text('Discard drawing?'), findsNothing);
      expect(reported.closed, isTrue);
    });

    testWidgets('pressing Escape while typing a note cancels it', (
      tester,
    ) async {
      final reported = await _pumpOverlay(tester);

      await tester.ensureVisible(find.bySemanticsLabel('Note'));
      await tester.pumpAndSettle();
      await tester.tap(find.bySemanticsLabel('Note'));
      await tester.pumpAndSettle();
      await tester.tapAt(tester.getCenter(_canvas));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'never mind');

      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();

      expect(find.byType(TextField), findsNothing);
      await tester.tap(find.bySemanticsLabel('Close'));
      await tester.pumpAndSettle();
      expect(find.text('Discard drawing?'), findsNothing);
      expect(reported.closed, isTrue);
    });
  });

  group('compositePreviewMarks', () {
    test('returns the screenshot untouched when nothing was drawn', () async {
      final out = await compositePreviewMarks(
        screenshot: _kTinyPng,
        marks: const [],
        overlaySize: const Size(400, 600),
      );
      expect(out, same(_kTinyPng));
    });

    test('reports failure rather than throwing on undecodable bytes', () async {
      final out = await compositePreviewMarks(
        screenshot: Uint8List.fromList([1, 2, 3]),
        marks: [
          PreviewDrawMark(
            tool: PreviewDrawTool.pen,
            color: const Color(0xFFFF0000),
            points: [Offset.zero, const Offset(10, 10)],
          ),
        ],
        overlaySize: const Size(400, 600),
      );
      expect(out, isNull);
    });

    test('lays a rect mark at the mapped output pixel', () async {
      const source = Color(0xFF0000FF);
      const markColor = Color(0xFFFF0000);
      // 100x150 overlay over a 200x300 capture: every overlay pixel is two
      // output pixels.
      final screenshot = await _solidPng(200, 300, source);
      final out = await compositePreviewMarks(
        screenshot: screenshot,
        marks: [
          PreviewDrawMark(
            tool: PreviewDrawTool.rect,
            color: markColor,
            points: const [Offset(20, 30), Offset(60, 80)],
          ),
        ],
        overlaySize: const Size(100, 150),
      );
      expect(out, isNotNull);
      final pixels = await _decodeRgba(out!);
      expect((pixels.width, pixels.height), (200, 300));

      // The rect's left edge is x = 20 * 2 = 40, drawn 6px wide around it.
      expect(pixels.at(40, 110), markColor);
      // Top edge: y = 30 * 2 = 60.
      expect(pixels.at(80, 60), markColor);
      // Just outside the stroke, and inside the unfilled rect, the source
      // survives.
      expect(pixels.at(30, 110), source);
      expect(pixels.at(80, 110), source);
      expect(pixels.at(150, 250), source);
    });
  });

  group('compositePreviewMarks notes', () {
    test('a note tapped at the corner stays inside the capture, with light '
        'ink on a dark pen', () async {
      const source = Color(0xFF00FF00);
      const pen = Color(0xFF000080);
      final screenshot = await _solidPng(200, 300, source);
      final out = await compositePreviewMarks(
        screenshot: screenshot,
        marks: [
          PreviewDrawMark(
            tool: PreviewDrawTool.note,
            color: pen,
            points: const [Offset(95, 145)],
            text: 'edge',
          ),
        ],
        overlaySize: const Size(100, 150),
      );
      final pixels = await _decodeRgba(out!);
      expect(pixels.at(150, 290), pen);
      expect(pixels.at(199, 290), CarbonColors.gray100.textPrimary);
    });
  });

  group('PreviewDrawOverlay undo and clear', () {
    Future<bool> closeAsks(WidgetTester tester) async {
      await tester.tap(find.bySemanticsLabel('Close'));
      await tester.pumpAndSettle();
      return find.text('Discard drawing?').evaluate().isNotEmpty;
    }

    testWidgets('Undo and Clear are disabled with nothing drawn', (
      tester,
    ) async {
      await _pumpOverlay(tester);

      expect(_barButton('Undo').onPressed, isNull);
      expect(_barButton('Clear').onPressed, isNull);

      await _drawStroke(tester);

      expect(_barButton('Undo').onPressed, isNotNull);
      expect(_barButton('Clear').onPressed, isNotNull);
    });

    testWidgets('the Undo button removes the last mark', (tester) async {
      final reported = await _pumpOverlay(tester);
      await _drawStroke(tester);
      await tester.drag(_canvas, const Offset(-40, 40));
      await tester.pumpAndSettle();

      await tester.tap(find.bySemanticsLabel('Undo'));
      await tester.pumpAndSettle();
      // One of the two strokes is left to lose.
      expect(await closeAsks(tester), isTrue);
      await tester.tap(find.text('Keep drawing'));
      await tester.pumpAndSettle();

      await tester.tap(find.bySemanticsLabel('Undo'));
      await tester.pumpAndSettle();
      expect(await closeAsks(tester), isFalse);
      expect(reported.closed, isTrue);
    });

    testWidgets('Clear removes every mark', (tester) async {
      final reported = await _pumpOverlay(tester);
      await _drawStroke(tester);
      await tester.drag(_canvas, const Offset(-40, 40));
      await tester.pumpAndSettle();

      await tester.tap(find.bySemanticsLabel('Clear'));
      await tester.pumpAndSettle();

      expect(_barButton('Undo').onPressed, isNull);
      expect(await closeAsks(tester), isFalse);
      expect(reported.closed, isTrue);
    });

    testWidgets(
      'Ctrl+Z undoes the last mark',
      (tester) async {
        final reported = await _pumpOverlay(tester);
        await _drawStroke(tester);

        await _chord(tester, LogicalKeyboardKey.controlLeft);

        expect(await closeAsks(tester), isFalse);
        expect(reported.closed, isTrue);
      },
      variant: TargetPlatformVariant.only(TargetPlatform.windows),
    );

    testWidgets(
      'Cmd+Z undoes the last mark',
      (tester) async {
        final reported = await _pumpOverlay(tester);
        await _drawStroke(tester);

        await _chord(tester, LogicalKeyboardKey.metaLeft);

        expect(await closeAsks(tester), isFalse);
        expect(reported.closed, isTrue);
      },
      variant: TargetPlatformVariant.only(TargetPlatform.macOS),
    );

    testWidgets(
      'Shift+Ctrl+Z leaves the marks alone',
      (tester) async {
        final reported = await _pumpOverlay(tester);
        await _drawStroke(tester);

        await _chord(
          tester,
          LogicalKeyboardKey.controlLeft,
          shift: true,
        );

        expect(await closeAsks(tester), isTrue);
        expect(reported.closed, isFalse);
      },
      variant: TargetPlatformVariant.only(TargetPlatform.windows),
    );
  });
}

CarbonButton _barButton(String label) => find
    .byWidgetPredicate((w) => w is CarbonButton && w.semanticLabel == label)
    .evaluate()
    .map((e) => e.widget as CarbonButton)
    .first;

/// Presses [modifier] (plus Shift when asked) around a Z key tap, on the
/// platform the running variant simulates.
Future<void> _chord(
  WidgetTester tester,
  LogicalKeyboardKey modifier, {
  bool shift = false,
}) async {
  final platform = defaultTargetPlatform.name.toLowerCase();
  await tester.sendKeyDownEvent(modifier, platform: platform);
  if (shift) {
    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft, platform: platform);
  }
  await tester.sendKeyEvent(LogicalKeyboardKey.keyZ, platform: platform);
  if (shift) {
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft, platform: platform);
  }
  await tester.sendKeyUpEvent(modifier, platform: platform);
  await tester.pumpAndSettle();
}

Future<Uint8List> _solidPng(int width, int height, Color color) async {
  final recorder = ui.PictureRecorder();
  Canvas(recorder).drawRect(
    Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble()),
    Paint()..color = color,
  );
  final picture = recorder.endRecording();
  final image = await picture.toImage(width, height);
  final data = await image.toByteData(format: ui.ImageByteFormat.png);
  image.dispose();
  picture.dispose();
  return data!.buffer.asUint8List();
}

class _Pixels {
  _Pixels(this.width, this.height, this._rgba);

  final int width;
  final int height;
  final ByteData _rgba;

  Color at(int x, int y) {
    final i = (y * width + x) * 4;
    return Color.fromARGB(
      _rgba.getUint8(i + 3),
      _rgba.getUint8(i),
      _rgba.getUint8(i + 1),
      _rgba.getUint8(i + 2),
    );
  }
}

Future<_Pixels> _decodeRgba(Uint8List png) async {
  final codec = await ui.instantiateImageCodec(png);
  final image = (await codec.getNextFrame()).image;
  final data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
  final pixels = _Pixels(image.width, image.height, data!);
  image.dispose();
  codec.dispose();
  return pixels;
}
