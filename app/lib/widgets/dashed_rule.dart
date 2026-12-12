import 'dart:ui' show PathMetric;

import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/widgets.dart';

/// Dash and gap lengths come from the spacing scale so the rhythm follows the
/// density rather than a literal.
const double _kDash = CarbonSpacing.spacing02;
const double _kGap = CarbonSpacing.spacing01;

/// Strokes [path] as dashes along its length.
void _paintDashed(Canvas canvas, Path path, Paint paint) {
  for (final PathMetric metric in path.computeMetrics()) {
    var at = 0.0;
    while (at < metric.length) {
      final end = (at + _kDash).clamp(0.0, metric.length);
      canvas.drawPath(metric.extractPath(at, end), paint);
      at += _kDash + _kGap;
    }
  }
}

Paint _stroke(Color color, double width) => Paint()
  ..color = color
  ..style = PaintingStyle.stroke
  ..strokeWidth = width;

/// A dashed rectangle around [child], for a surface that invites a drop.
class DashedOutline extends StatelessWidget {
  const DashedOutline({
    super.key,
    required this.child,
    required this.color,
    this.strokeWidth = CarbonBorders.focus,
  });

  final Widget child;
  final Color color;
  final double strokeWidth;

  @override
  Widget build(BuildContext context) => CustomPaint(
    foregroundPainter: DashedOutlinePainter(color, strokeWidth),
    child: child,
  );
}

/// A dashed rule under [child], for a value that is still a default the user
/// has not chosen.
class DashedUnderline extends StatelessWidget {
  const DashedUnderline({
    super.key,
    required this.child,
    required this.color,
    this.strokeWidth = CarbonBorders.hairline,
  });

  final Widget child;
  final Color color;
  final double strokeWidth;

  @override
  Widget build(BuildContext context) => CustomPaint(
    foregroundPainter: DashedUnderlinePainter(color, strokeWidth),
    child: child,
  );
}

class DashedOutlinePainter extends CustomPainter {
  const DashedOutlinePainter(this.color, this.strokeWidth);

  final Color color;
  final double strokeWidth;

  @override
  void paint(Canvas canvas, Size size) {
    // Inset by half the stroke so the line sits inside the box instead of
    // being clipped by its parent.
    final half = strokeWidth / 2;
    final path = Path()
      ..addRect(Rect.fromLTWH(half, half, size.width - strokeWidth, size.height - strokeWidth));
    _paintDashed(canvas, path, _stroke(color, strokeWidth));
  }

  @override
  bool shouldRepaint(DashedOutlinePainter old) =>
      old.color != color || old.strokeWidth != strokeWidth;
}

class DashedUnderlinePainter extends CustomPainter {
  const DashedUnderlinePainter(this.color, this.strokeWidth);

  final Color color;
  final double strokeWidth;

  @override
  void paint(Canvas canvas, Size size) {
    final y = size.height - strokeWidth / 2;
    final path = Path()
      ..moveTo(0, y)
      ..lineTo(size.width, y);
    _paintDashed(canvas, path, _stroke(color, strokeWidth));
  }

  @override
  bool shouldRepaint(DashedUnderlinePainter old) =>
      old.color != color || old.strokeWidth != strokeWidth;
}
