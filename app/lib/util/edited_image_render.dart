import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';

import '../services/upload_service.dart';
import '../widgets/markup/markup_marks.dart';

/// Longest edge of an edited image. Agents downscale what they read, so more
/// pixels than this only grow the upload.
const int kEditedImageMaxEdge = 2048;

sealed class EditRender {
  const EditRender();
}

/// Nothing to apply: the caller keeps the original bytes, name and type.
class EditRenderUnchanged extends EditRender {
  const EditRenderUnchanged();
}

class EditRenderPng extends EditRender {
  const EditRenderPng(this.bytes, this.width, this.height);

  final Uint8List bytes;
  final int width;
  final int height;
}

class EditRenderFailed extends EditRender {
  const EditRenderFailed(this.reason);

  final String reason;
}

/// Width to decode [srcW] x [srcH] at so the decoded bitmap stays within
/// [maxDecodePixels]. Flutter has no region decode, so cropping a small area
/// out of a 48 MP photo still has to hold the whole bitmap; capping the
/// decode keeps that off the OOM killer. Floors so the budget is never
/// exceeded by rounding.
@visibleForTesting
int editedDecodeWidth({
  required int srcW,
  required int srcH,
  required double outputScale,
  required int maxDecodePixels,
}) {
  final budgetScale = math.sqrt(maxDecodePixels / (srcW * srcH));
  final scale = math.min(1.0, math.min(outputScale, budgetScale));
  return math.max(1, (srcW * scale).floor());
}

/// Crops [source] and flattens [marks] onto it in one pass.
///
/// [cropSrcPx] is in oriented source pixels (the size `probeEditableImage`
/// reports); null means the whole image. [markSpace] is the logical canvas
/// that displayed exactly the cropped region, so a mark at (0, 0) is the
/// crop's top-left; null means the marks are already in crop pixels.
Future<EditRender> renderEditedImage({
  required Uint8List source,
  required ui.Size sourceSize,
  ui.Rect? cropSrcPx,
  List<PreviewDrawMark> marks = const [],
  ui.Size? markSpace,
  int maxEdge = kEditedImageMaxEdge,
  int maxDecodePixels = 24000000,
}) async {
  final iw = sourceSize.width.round();
  final ih = sourceSize.height.round();
  if (iw <= 0 || ih <= 0) return const EditRenderFailed('empty source');

  final fullRect = ui.Rect.fromLTWH(0, 0, iw.toDouble(), ih.toDouble());
  final crop = cropSrcPx == null ? fullRect : cropSrcPx.intersect(fullRect);
  if (crop.width < 1 || crop.height < 1) {
    return const EditRenderFailed('empty crop');
  }
  final isFull = crop == fullRect;
  if (isFull && marks.isEmpty) return const EditRenderUnchanged();

  final k = math.min(1.0, maxEdge / math.max(crop.width, crop.height));
  final decodeW = editedDecodeWidth(
    srcW: iw,
    srcH: ih,
    outputScale: k,
    maxDecodePixels: maxDecodePixels,
  );

  ui.Codec? codec;
  ui.Image? decoded;
  ui.Image? out;
  ui.Picture? picture;
  try {
    codec = await ui.instantiateImageCodec(
      source,
      targetWidth: decodeW < iw ? decodeW : null,
    );
    decoded = (await codec.getNextFrame()).image;

    // Measured from the decoded bitmap: the engine rounds the height of a
    // scaled decode itself, so the real ratio is not exactly decodeW / iw.
    final sx = decoded.width / iw;
    final sy = decoded.height / ih;
    final left = _clampInt((crop.left * sx).round(), 0, decoded.width - 1);
    final top = _clampInt((crop.top * sy).round(), 0, decoded.height - 1);
    final right = _clampInt((crop.right * sx).round(), left + 1, decoded.width);
    final bottom = _clampInt((crop.bottom * sy).round(), top + 1, decoded.height);
    final srcRect = ui.Rect.fromLTRB(
      left.toDouble(),
      top.toDouble(),
      right.toDouble(),
      bottom.toDouble(),
    );

    final outW = math.max(1, (crop.width * k).round());
    final outH = math.max(1, (crop.height * k).round());
    final outRect = ui.Rect.fromLTWH(0, 0, outW.toDouble(), outH.toDouble());

    final recorder = ui.PictureRecorder();
    final canvas = ui.Canvas(recorder);
    // No background: a transparent source stays transparent.
    canvas.drawImageRect(
      decoded,
      srcRect,
      outRect,
      ui.Paint()..filterQuality = ui.FilterQuality.high,
    );
    if (marks.isNotEmpty) {
      final space = markSpace ?? ui.Size(crop.width, crop.height);
      if (space.width <= 0) return const EditRenderFailed('empty mark space');
      canvas.save();
      canvas.clipRect(outRect);
      paintPreviewMarks(
        canvas,
        marks,
        outW / space.width,
        bounds: outRect.size,
      );
      canvas.restore();
    }
    picture = recorder.endRecording();
    out = await picture.toImage(outW, outH);
    final data = await out.toByteData(format: ui.ImageByteFormat.png);
    if (data == null) return const EditRenderFailed('encode failed');
    final bytes = data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
    if (bytes.length > UploadService.kMaxUploadBytes) {
      return const EditRenderFailed('too large');
    }
    return EditRenderPng(bytes, outW, outH);
  } on Object catch (e) {
    return EditRenderFailed(e.toString());
  } finally {
    picture?.dispose();
    out?.dispose();
    decoded?.dispose();
    codec?.dispose();
  }
}

int _clampInt(int v, int lo, int hi) => v < lo ? lo : (v > hi ? hi : v);
