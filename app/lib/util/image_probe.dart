import 'dart:typed_data';
import 'dart:ui' as ui;

/// Reads the size an image will have once decoded, without decoding pixels.
///
/// The engine's descriptor reports the EXIF-ORIENTED size and its decoder
/// rotates the pixels to match (`BuiltinSkiaCodecImageGenerator` in
/// `lib/ui/painting/image_generator.cc`), so the answer here is the same space
/// a crop rectangle and the rendered output are measured in; no EXIF parsing
/// is needed on our side.
///
/// Returns null for bytes the engine cannot decode and for animated images:
/// flattening those to one frame would silently drop the animation.
Future<ui.Size?> probeEditableImage(Uint8List bytes) async {
  if (bytes.isEmpty) return null;
  ui.ImmutableBuffer? buffer;
  ui.ImageDescriptor? descriptor;
  ui.Codec? codec;
  try {
    buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
    descriptor = await ui.ImageDescriptor.encoded(buffer);
    if (descriptor.width <= 0 || descriptor.height <= 0) return null;
    // Creating the codec reads the frame count from the container; no frame
    // is decoded until getNextFrame is called.
    codec = await descriptor.instantiateCodec();
    if (codec.frameCount != 1) return null;
    return ui.Size(descriptor.width.toDouble(), descriptor.height.toDouble());
  } on Object {
    return null;
  } finally {
    codec?.dispose();
    descriptor?.dispose();
    buffer?.dispose();
  }
}
