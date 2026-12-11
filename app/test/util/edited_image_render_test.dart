import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:antgrid/util/edited_image_render.dart';
import 'package:antgrid/widgets/markup/markup_marks.dart';

import 'edited_image_fixtures.dart';

const _blue = ui.Color(0xFF3366CC);
const _red = ui.Color(0xFFFF0000);

PreviewDrawMark _rect(ui.Offset a, ui.Offset b) => PreviewDrawMark(
  tool: PreviewDrawTool.rect,
  color: _red,
  points: [a, b],
);

Future<EditRenderPng> _png(EditRender r) async {
  expect(r, isA<EditRenderPng>());
  return r as EditRenderPng;
}

bool _isRed(List<int> p) => p[0] > 240 && p[1] < 20 && p[2] < 20 && p[3] == 255;

bool _isBlue(List<int> p) => (p[0] - 0x33).abs() < 6 && (p[2] - 0xCC).abs() < 6;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('crop gives the exact output dimensions', () async {
    final source = await solidPng(400, 300, _blue);
    final out = await _png(
      await renderEditedImage(
        source: source,
        sourceSize: const ui.Size(400, 300),
        cropSrcPx: const ui.Rect.fromLTWH(100, 50, 200, 100),
        markSpace: const ui.Size(200, 100),
        marks: [_rect(const ui.Offset(10, 10), const ui.Offset(50, 50))],
      ),
    );
    expect((out.width, out.height), (200, 100));
    final decoded = await decodePng(out.bytes);
    expect((decoded.width, decoded.height), (200, 100));
  });

  test('a crop alone, with no marks, still re-renders', () async {
    final source = await solidPng(400, 300, _blue);
    final out = await _png(
      await renderEditedImage(
        source: source,
        sourceSize: const ui.Size(400, 300),
        cropSrcPx: const ui.Rect.fromLTWH(0, 0, 100, 300),
      ),
    );
    expect((out.width, out.height), (100, 300));
  });

  test('a rect mark lands on the mapped output pixel', () async {
    final source = await solidPng(400, 300, _blue);
    // The canvas showed the 200x100 crop at half size (100x50), so marks
    // are in that space and are drawn at 2x.
    final out = await _png(
      await renderEditedImage(
        source: source,
        sourceSize: const ui.Size(400, 300),
        cropSrcPx: const ui.Rect.fromLTWH(100, 100, 200, 100),
        markSpace: const ui.Size(100, 50),
        marks: [_rect(const ui.Offset(10, 10), const ui.Offset(40, 30))],
      ),
    );
    final px = await decodePng(out.bytes);
    // Left edge of the rect sits at x = 20 (stroke 6 wide: 17..23).
    expect(_isRed(px.at(20, 40)), isTrue, reason: '${px.at(20, 40)}');
    // Just outside the stroke and inside the rect stay source blue.
    expect(_isBlue(px.at(10, 40)), isTrue, reason: '${px.at(10, 40)}');
    expect(_isBlue(px.at(50, 40)), isTrue, reason: '${px.at(50, 40)}');
  });

  test('a note placed at the bottom-right corner is moved inside the image '
      'as a solid card', () async {
    final source = await solidPng(400, 300, _blue);
    final out = await _png(
      await renderEditedImage(
        source: source,
        sourceSize: const ui.Size(400, 300),
        cropSrcPx: const ui.Rect.fromLTWH(0, 0, 400, 300),
        markSpace: const ui.Size(200, 150),
        marks: [
          PreviewDrawMark(
            tool: PreviewDrawTool.note,
            color: _red,
            points: const [ui.Offset(195, 145)],
            text: 'edge',
          ),
        ],
      ),
    );
    final px = await decodePng(out.bytes);
    // Left of the tap point: drawn there only because the card was shifted
    // back inside, and in the pen colour itself rather than a tint of it.
    expect(_isRed(px.at(380, 290)), isTrue, reason: '${px.at(380, 290)}');
    // The card's right edge is the image's, outlined in dark ink, which
    // reads better than light ink on pure red.
    final edge = px.at(399, 290);
    expect(edge[0] < 40 && edge[1] < 40 && edge[2] < 40, isTrue,
        reason: '$edge');
  });

  test('marks outside the crop are clipped away', () async {
    final source = await solidPng(400, 300, _blue);
    final out = await _png(
      await renderEditedImage(
        source: source,
        sourceSize: const ui.Size(400, 300),
        cropSrcPx: const ui.Rect.fromLTWH(100, 100, 100, 100),
        markSpace: const ui.Size(100, 100),
        marks: [
          // A filled-looking heavy stroke entirely off the canvas, plus one
          // that straddles the left edge.
          _rect(const ui.Offset(-80, -80), const ui.Offset(-30, -30)),
          _rect(const ui.Offset(-40, 40), const ui.Offset(30, 60)),
        ],
      ),
    );
    expect((out.width, out.height), (100, 100));
    final px = await decodePng(out.bytes);
    expect(_isBlue(px.at(0, 0)), isTrue);
    expect(_isBlue(px.at(99, 99)), isTrue);
    // The straddling rect's right edge (x = 30) is inside and drawn.
    expect(_isRed(px.at(30, 50)), isTrue, reason: '${px.at(30, 50)}');
  });

  test('no crop and no marks is unchanged, without decoding', () async {
    // Garbage bytes would fail a decode, so this also proves none happens.
    final r = await renderEditedImage(
      source: Uint8List.fromList([1, 2, 3]),
      sourceSize: const ui.Size(400, 300),
    );
    expect(r, isA<EditRenderUnchanged>());
  });

  test('a crop covering the whole image with no marks is unchanged', () async {
    final r = await renderEditedImage(
      source: Uint8List.fromList([1, 2, 3]),
      sourceSize: const ui.Size(400, 300),
      cropSrcPx: const ui.Rect.fromLTWH(0, 0, 400, 300),
    );
    expect(r, isA<EditRenderUnchanged>());
  });

  test('an image over the edge cap comes out at the cap, same aspect',
      () async {
    final source = await solidPng(400, 300, _blue);
    final out = await _png(
      await renderEditedImage(
        source: source,
        sourceSize: const ui.Size(400, 300),
        marks: [_rect(const ui.Offset(10, 10), const ui.Offset(50, 50))],
        markSpace: const ui.Size(400, 300),
        maxEdge: 100,
      ),
    );
    expect((out.width, out.height), (100, 75));
  });

  test('undecodable source reports failure rather than throwing', () async {
    final r = await renderEditedImage(
      source: Uint8List.fromList([1, 2, 3]),
      sourceSize: const ui.Size(400, 300),
      cropSrcPx: const ui.Rect.fromLTWH(0, 0, 100, 100),
    );
    expect(r, isA<EditRenderFailed>());
  });

  test('a decode budget below the source still maps the crop correctly',
      () async {
    // Left half blue, right half red; budget forces a half-size decode.
    final source = await paintedPng(400, 300, (canvas) {
      canvas.drawRect(
        const ui.Rect.fromLTWH(0, 0, 400, 300),
        ui.Paint()..color = _blue,
      );
      canvas.drawRect(
        const ui.Rect.fromLTWH(200, 0, 200, 300),
        ui.Paint()..color = _red,
      );
    });
    final out = await _png(
      await renderEditedImage(
        source: source,
        sourceSize: const ui.Size(400, 300),
        cropSrcPx: const ui.Rect.fromLTWH(150, 100, 100, 100),
        maxDecodePixels: 30000,
      ),
    );
    expect((out.width, out.height), (100, 100));
    final px = await decodePng(out.bytes);
    expect(_isBlue(px.at(25, 50)), isTrue, reason: '${px.at(25, 50)}');
    expect(_isRed(px.at(75, 50)), isTrue, reason: '${px.at(75, 50)}');
  });

  test('a transparent PNG keeps alpha 0 away from marks', () async {
    final source = await paintedPng(100, 100, (_) {});
    final out = await _png(
      await renderEditedImage(
        source: source,
        sourceSize: const ui.Size(100, 100),
        cropSrcPx: const ui.Rect.fromLTWH(10, 10, 80, 80),
        markSpace: const ui.Size(80, 80),
        marks: [_rect(const ui.Offset(30, 30), const ui.Offset(50, 50))],
      ),
    );
    final px = await decodePng(out.bytes);
    expect(px.at(2, 2)[3], 0);
    expect(_isRed(px.at(30, 40)), isTrue, reason: '${px.at(30, 40)}');
  });

  group('editedDecodeWidth', () {
    test('keeps a 48 MP source with a small crop under the budget', () {
      const budget = 24000000;
      final w = editedDecodeWidth(
        srcW: 8000,
        srcH: 6000,
        // A 200x200 crop is output at full scale.
        outputScale: 1.0,
        maxDecodePixels: budget,
      );
      final h = (w * 6000 / 8000).ceil();
      expect(w, lessThan(8000));
      expect(w * h, lessThanOrEqualTo(budget));
    });

    test('follows the output scale when that is already smaller', () {
      expect(
        editedDecodeWidth(
          srcW: 4000,
          srcH: 3000,
          outputScale: 0.5,
          maxDecodePixels: 24000000,
        ),
        2000,
      );
    });

    test('never decodes larger than the source', () {
      expect(
        editedDecodeWidth(
          srcW: 100,
          srcH: 100,
          outputScale: 1.0,
          maxDecodePixels: 24000000,
        ),
        100,
      );
    });
  });

  test('an EXIF-rotated JPEG is cropped and marked in oriented space',
      () async {
    final source = exifRotatedJpeg();
    // Oriented size is 8x16 (see exifRotatedJpeg): black top half, white
    // bottom half. A mark at the oriented top-left must land top-left.
    final out = await _png(
      await renderEditedImage(
        source: source,
        sourceSize: const ui.Size(8, 16),
        markSpace: const ui.Size(8, 16),
        marks: [
          PreviewDrawMark(
            tool: PreviewDrawTool.line,
            color: _red,
            points: const [ui.Offset(1, 1), ui.Offset(6, 1)],
          ),
        ],
      ),
    );
    expect((out.width, out.height), (8, 16));
    final px = await decodePng(out.bytes);
    expect(_isRed(px.at(3, 1)), isTrue, reason: '${px.at(3, 1)}');
    // Orientation was applied to the pixels, not just the size.
    expect(px.at(6, 5)[0], lessThan(30), reason: 'top half should be black');
    expect(px.at(6, 12)[0], greaterThan(225), reason: 'bottom half white');
    expect(px.at(3, 12).take(3).every((c) => c > 225), isTrue);
  });
}
