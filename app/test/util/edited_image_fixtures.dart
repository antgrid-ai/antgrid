import 'dart:typed_data';
import 'dart:ui' as ui;

/// A [width]x[height] PNG painted by [paint] (drawn onto a transparent
/// canvas, so an empty callback yields a fully transparent image).
Future<Uint8List> paintedPng(
  int width,
  int height,
  void Function(ui.Canvas canvas) paint,
) async {
  final recorder = ui.PictureRecorder();
  paint(ui.Canvas(recorder));
  final picture = recorder.endRecording();
  final image = await picture.toImage(width, height);
  picture.dispose();
  final data = await image.toByteData(format: ui.ImageByteFormat.png);
  image.dispose();
  return data!.buffer.asUint8List();
}

Future<Uint8List> solidPng(int width, int height, ui.Color color) =>
    paintedPng(
      width,
      height,
      (canvas) => canvas.drawRect(
        ui.Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble()),
        ui.Paint()..color = color,
      ),
    );

/// Decodes [png] and returns its size plus a sampler for straight RGBA.
Future<({int width, int height, List<int> Function(int x, int y) at})>
    decodePng(Uint8List png) async {
  final codec = await ui.instantiateImageCodec(png);
  final image = (await codec.getNextFrame()).image;
  final data = (await image.toByteData(format: ui.ImageByteFormat.rawRgba))!;
  final w = image.width;
  final h = image.height;
  image.dispose();
  codec.dispose();
  return (
    width: w,
    height: h,
    at: (int x, int y) {
      final i = (y * w + x) * 4;
      return [
        data.getUint8(i),
        data.getUint8(i + 1),
        data.getUint8(i + 2),
        data.getUint8(i + 3),
      ];
    },
  );
}

/// The smallest GIF89a that decodes: a 1x1 image, one frame per entry of
/// [frames]. Two frames make it animated.
Uint8List twoFrameGif({int frames = 2}) {
  const header = [
    0x47, 0x49, 0x46, 0x38, 0x39, 0x61, // "GIF89a"
    0x01, 0x00, 0x01, 0x00, // 1x1 logical screen
    0x80, 0x00, 0x00, // global colour table of 2 entries, bg 0, aspect 0
    0x00, 0x00, 0x00, 0xFF, 0xFF, 0xFF, // black, white
  ];
  const frame = [
    0x21, 0xF9, 0x04, 0x00, 0x0A, 0x00, 0x00, 0x00, // graphic control, 100ms
    0x2C, 0x00, 0x00, 0x00, 0x00, 0x01, 0x00, 0x01, 0x00, 0x00, // 1x1 image
    0x02, 0x02, 0x44, 0x01, 0x00, // LZW min size 2, one pixel, end of data
  ];
  return Uint8List.fromList([
    ...header,
    for (var i = 0; i < frames; i++) ...frame,
    0x3B, // trailer
  ]);
}

/// A hand-assembled baseline JPEG, stored 16x8 grayscale: left 8x8 block
/// black, right 8x8 block white, with an EXIF APP1 saying orientation 6
/// ("rotate 90 degrees clockwise to display"). Shown upright it is 8 wide by
/// 16 tall, black on top and white on the bottom.
///
/// Every block is DC-only: quantiser 8 everywhere, so black is DC -128 and
/// white is DC 127. Both Huffman tables hold one symbol with the 1-bit code
/// '0' (DC: category 8, AC: end-of-block), giving the scan
/// 0 01111111 0 | 0 11111111 0 plus 1-padding = 3F 9F EF.
Uint8List exifRotatedJpeg() {
  const soi = [0xFF, 0xD8];
  const app1 = [
    0xFF, 0xE1, 0x00, 0x22, // APP1, length 34
    0x45, 0x78, 0x69, 0x66, 0x00, 0x00, // "Exif\0\0"
    0x4D, 0x4D, 0x00, 0x2A, 0x00, 0x00, 0x00, 0x08, // big-endian TIFF, IFD0 at 8
    0x00, 0x01, // one IFD entry
    0x01, 0x12, 0x00, 0x03, 0x00, 0x00, 0x00, 0x01, // Orientation, SHORT, 1
    0x00, 0x06, 0x00, 0x00, // value 6
    0x00, 0x00, 0x00, 0x00, // no next IFD
  ];
  final dqt = [0xFF, 0xDB, 0x00, 0x43, 0x00, ...List.filled(64, 8)];
  const sof0 = [
    0xFF, 0xC0, 0x00, 0x0B, 0x08, // baseline, 8-bit
    0x00, 0x08, 0x00, 0x10, // height 8, width 16
    0x01, 0x01, 0x11, 0x00, // one component, 1x1 sampling, quant table 0
  ];
  const dhtDc = [
    0xFF, 0xC4, 0x00, 0x14, 0x00, // DC table 0
    0x01, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, // one 1-bit code
    0x08, // symbol: category 8
  ];
  const dhtAc = [
    0xFF, 0xC4, 0x00, 0x14, 0x10, // AC table 0
    0x01, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
    0x00, // symbol: end of block
  ];
  const sos = [
    0xFF, 0xDA, 0x00, 0x08, 0x01, 0x01, 0x00, 0x00, 0x3F, 0x00, //
    0x3F, 0x9F, 0xEF, // entropy-coded data
  ];
  const eoi = [0xFF, 0xD9];
  return Uint8List.fromList([
    ...soi,
    ...app1,
    ...dqt,
    ...sof0,
    ...dhtDc,
    ...dhtAc,
    ...sos,
    ...eoi,
  ]);
}
