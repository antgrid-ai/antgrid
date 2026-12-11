import 'dart:math' as math;

import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/widgets.dart';

/// What a tap or drag on the preview lays down.
enum PreviewDrawTool { pen, line, rect, ellipse, note }

/// One annotation, in the LIVE overlay's logical coordinates — the same space
/// the page is being displayed in, so a mark is stored exactly where the user
/// put it relative to what they were looking at. [paintPreviewMarks] is what
/// maps that into the captured screenshot's pixels at send time.
class PreviewDrawMark {
  PreviewDrawMark({
    required this.tool,
    required this.color,
    List<Offset>? points,
    this.text = '',
    this.noteStyle,
  }) : points = points ?? <Offset>[];

  final PreviewDrawTool tool;
  final Color color;

  /// Freehand: every sampled point. Line/rect/ellipse: exactly the two
  /// corners of the drag. Note: the single anchor it was placed at.
  final List<Offset> points;

  String text;

  /// Note only: the Carbon type style the card was composed in, stored on the
  /// mark so [compositePreviewMarks] flattens the same face the user saw
  /// without needing a theme.
  final TextStyle? noteStyle;
}

/// Stroke weight for every mark, in overlay-logical pixels. One weight, not a
/// picker: this is "circle the broken bit and send it", and a second row of
/// controls buys nothing an agent can read out of the result.
const double kPreviewDrawStrokeWidth = 3.0;

/// The face for a note mark: Carbon's large heading at semibold, whose size
/// (16 compact, 20 touch) is large enough to survive being scaled into a
/// full-resolution screenshot and read back by whoever opens the PNG.
TextStyle previewDrawNoteStyle(CarbonThemeData theme) =>
    theme.typography.headingLarge.copyWith(fontWeight: FontWeight.w600);

final TextStyle _kFallbackNoteStyle = previewDrawNoteStyle(
  CarbonThemeData.forBrightness(Brightness.dark),
);

/// A note wraps rather than running edge to edge, so it reads as a card and
/// not a banner across the screenshot.
const double kPreviewDrawNoteMaxWidth = 240.0;

const double kPreviewDrawNotePadding = CarbonSpacing.spacing03;

/// Paints [marks] onto [canvas], scaling from overlay-logical coordinates to
/// whatever space the canvas is in. Shared by the on-screen painter (scale 1)
/// and the offscreen compositor in [compositePreviewMarks] (scale = captured
/// pixels per logical pixel), which is what guarantees the PNG the agent
/// receives is the drawing the user actually saw.
///
/// [bounds] is the drawable area in the canvas's own pixels. A note is kept
/// inside it: one placed near the right or bottom edge would otherwise be cut
/// off in the image the agent reads.
void paintPreviewMarks(
  Canvas canvas,
  List<PreviewDrawMark> marks,
  double scale, {
  required Size bounds,
}) {
  for (final mark in marks) {
    if (mark.points.isEmpty) continue;
    final paint = Paint()
      ..color = mark.color
      ..strokeWidth = kPreviewDrawStrokeWidth * scale
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round
      ..style = PaintingStyle.stroke;
    switch (mark.tool) {
      case PreviewDrawTool.pen:
        // A tap that never moved is still a mark the user made — draw it as
        // the dot it looks like rather than dropping it for having one point.
        if (mark.points.length == 1) {
          canvas.drawCircle(
            mark.points.first * scale,
            kPreviewDrawStrokeWidth * scale / 2,
            Paint()..color = mark.color,
          );
          break;
        }
        final path = Path()
          ..moveTo(mark.points.first.dx * scale, mark.points.first.dy * scale);
        for (final point in mark.points.skip(1)) {
          path.lineTo(point.dx * scale, point.dy * scale);
        }
        canvas.drawPath(path, paint);
      case PreviewDrawTool.line:
        if (mark.points.length < 2) break;
        canvas.drawLine(
          mark.points.first * scale,
          mark.points.last * scale,
          paint,
        );
      case PreviewDrawTool.rect:
        if (mark.points.length < 2) break;
        canvas.drawRect(_scaledBounds(mark, scale), paint);
      case PreviewDrawTool.ellipse:
        if (mark.points.length < 2) break;
        canvas.drawOval(_scaledBounds(mark, scale), paint);
      case PreviewDrawTool.note:
        if (mark.text.isEmpty) break;
        _paintNote(canvas, mark, scale, bounds);
    }
  }
}

/// A solid card in the pen colour with text in whichever of Carbon's darkest
/// and lightest text colours reads better on it. Pen-coloured text over a
/// screenshot (code, photos, another tint) all but disappears; a solid card
/// reads on any image and still says "an annotation left here".
void _paintNote(Canvas canvas, PreviewDrawMark mark, double scale, Size bounds) {
  final base = mark.noteStyle ?? _kFallbackNoteStyle;
  final ink = _noteInkOn(mark.color);
  final pad = kPreviewDrawNotePadding * scale;
  final fits = bounds.width > pad * 2;
  final painter = TextPainter(
    text: TextSpan(
      text: mark.text,
      style: base.copyWith(fontSize: base.fontSize! * scale, color: ink),
    ),
    textDirection: TextDirection.ltr,
  )..layout(
      maxWidth: fits
          ? math.min(kPreviewDrawNoteMaxWidth * scale, bounds.width - pad * 2)
          : kPreviewDrawNoteMaxWidth * scale,
    );
  final size = Size(painter.width + pad * 2, painter.height + pad * 2);
  final anchor = mark.points.first * scale;
  final card = Rect.fromLTWH(
    fits ? anchor.dx.clamp(0.0, math.max(0.0, bounds.width - size.width)) : anchor.dx,
    bounds.height > 0
        ? anchor.dy.clamp(0.0, math.max(0.0, bounds.height - size.height))
        : anchor.dy,
    size.width,
    size.height,
  );
  canvas.drawRect(card, Paint()..color = mark.color);
  canvas.drawRect(
    card,
    Paint()
      ..color = ink
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.5 * scale,
  );
  painter.paint(canvas, card.topLeft + Offset(pad, pad));
}

/// The text colour for a note card filled with [fill].
Color _noteInkOn(Color fill) {
  final dark = CarbonColors.white.textPrimary;
  final light = CarbonColors.gray100.textPrimary;
  return CarbonContrast.contrastRatio(dark, fill) >=
          CarbonContrast.contrastRatio(light, fill)
      ? dark
      : light;
}

Rect _scaledBounds(PreviewDrawMark mark, double scale) =>
    Rect.fromPoints(mark.points.first * scale, mark.points.last * scale);
