import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:antgrid/util/image_probe.dart';

import 'edited_image_fixtures.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('reports the size of a PNG', () async {
    final png = await solidPng(120, 80, const ui.Color(0xFF3366CC));
    expect(await probeEditableImage(png), const ui.Size(120, 80));
  });

  test('undecodable bytes are not editable', () async {
    expect(
      await probeEditableImage(Uint8List.fromList([1, 2, 3, 4, 5])),
      isNull,
    );
    expect(await probeEditableImage(Uint8List(0)), isNull);
  });

  test('an animated GIF is not editable', () async {
    expect(await probeEditableImage(twoFrameGif()), isNull);
  });

  test('a single-frame GIF is still editable', () async {
    expect(
      await probeEditableImage(twoFrameGif(frames: 1)),
      const ui.Size(1, 1),
    );
  });

  test('an EXIF orientation 6 JPEG reports the oriented (swapped) size',
      () async {
    // Stored 16x8, rotated 90 degrees on display.
    expect(
      await probeEditableImage(exifRotatedJpeg()),
      const ui.Size(8, 16),
    );
  });
}
