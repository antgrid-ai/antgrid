import 'dart:math' as math;

import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/gestures.dart' show DragStartBehavior;
import 'package:flutter/widgets.dart';

/// The eight places a crop rect can be grabbed by, besides its body.
enum _Grab {
  topLeft('Crop top-left', -1, -1),
  top('Crop top', 0, -1),
  topRight('Crop top-right', 1, -1),
  right('Crop right', 1, 0),
  bottomRight('Crop bottom-right', 1, 1),
  bottom('Crop bottom', 0, 1),
  bottomLeft('Crop bottom-left', -1, 1),
  left('Crop left', -1, 0);

  const _Grab(this.label, this.ax, this.ay);

  final String label;

  /// Which edges the handle moves: -1 the low edge, 1 the high edge, 0 neither.
  final int ax;
  final int ay;

  bool get isCorner => ax != 0 && ay != 0;

  Offset pointOn(Rect r) =>
      Offset(r.center.dx + ax * r.width / 2, r.center.dy + ay * r.height / 2);
}

/// The crop rectangle over a still image: eight handles, a draggable body, a
/// dimmed surround and a rule-of-thirds grid while a drag is in progress.
///
/// Fills whatever it is given and draws the image's [canvas] (where the whole
/// image sits, in this widget's own coordinates) inside it. The widget is
/// larger than the canvas on purpose: a handle's touch target is centred on
/// the crop's edge, so on an edge of the image half of it hangs outside the
/// canvas, and a target outside its parent's bounds is never hit.
///
/// [crop] is in source pixels, so a resize or rotation of the host moves
/// nothing; every drag is reported through [onChanged] in the same unit.
class CropFrame extends StatefulWidget {
  const CropFrame({
    super.key,
    required this.sourceSize,
    required this.canvas,
    required this.crop,
    required this.onChanged,
  });

  /// The oriented size of the image, in pixels.
  final Size sourceSize;

  final Rect canvas;
  final Rect crop;
  final ValueChanged<Rect> onChanged;

  /// Key of a handle's touch target, for hosts and tests that look for it.
  static Key handleKey(String name) => ValueKey('crop-handle-$name');

  /// Key of the draggable body of the crop rect.
  static const Key bodyKey = ValueKey('crop-body');

  /// The handle names accepted by [handleKey], in the enum's order.
  static List<String> get handleNames => [for (final g in _Grab.values) g.name];

  @override
  State<CropFrame> createState() => _CropFrameState();
}

class _CropFrameState extends State<CropFrame> {
  _Grab? _grab;
  bool _dragging = false;
  Offset _startPointer = Offset.zero;
  Rect _startLocal = Rect.zero;

  double get _scale => widget.canvas.width / widget.sourceSize.width;

  Rect _toLocal(Rect src) {
    final c = widget.canvas;
    final s = _scale;
    return Rect.fromLTRB(
      c.left + src.left * s,
      c.top + src.top * s,
      c.left + src.right * s,
      c.top + src.bottom * s,
    );
  }

  Rect _toSource(Rect local) {
    final c = widget.canvas;
    final s = _scale;
    final w = widget.sourceSize.width;
    final h = widget.sourceSize.height;
    double clampTo(double v, double max) => math.max(0.0, math.min(max, v));
    return Rect.fromLTRB(
      clampTo((local.left - c.left) / s, w),
      clampTo((local.top - c.top) / s, h),
      clampTo((local.right - c.left) / s, w),
      clampTo((local.bottom - c.top) / s, h),
    );
  }

  void _start(_Grab? grab, Offset global) {
    setState(() {
      _grab = grab;
      _dragging = true;
      _startPointer = global;
      _startLocal = _toLocal(widget.crop);
    });
  }

  void _update(Offset global, double target) {
    if (!_dragging) return;
    final delta = global - _startPointer;
    final c = widget.canvas;
    final base = _startLocal;
    // Never smaller than one touch target, or its handles would sit on top of
    // each other; and never larger than the canvas allows, for an image that
    // is itself thinner than a target.
    final minW = math.min(target, c.width);
    final minH = math.min(target, c.height);
    double between(double v, double lo, double hi) =>
        math.max(lo, math.min(hi, v));

    var l = base.left;
    var t = base.top;
    var r = base.right;
    var b = base.bottom;
    final grab = _grab;
    if (grab == null) {
      final dx = between(delta.dx, c.left - l, c.right - r);
      final dy = between(delta.dy, c.top - t, c.bottom - b);
      l += dx;
      r += dx;
      t += dy;
      b += dy;
    } else {
      if (grab.ax < 0) l = between(base.left + delta.dx, c.left, r - minW);
      if (grab.ax > 0) r = between(base.right + delta.dx, l + minW, c.right);
      if (grab.ay < 0) t = between(base.top + delta.dy, c.top, b - minH);
      if (grab.ay > 0) b = between(base.bottom + delta.dy, t + minH, c.bottom);
    }
    widget.onChanged(_toSource(Rect.fromLTRB(l, t, r, b)));
  }

  void _end() {
    if (!_dragging) return;
    setState(() {
      _dragging = false;
      _grab = null;
    });
  }

  Widget _target(Rect local, double target, _Grab grab) {
    final at = grab.pointOn(local);
    return Positioned(
      left: at.dx - target / 2,
      top: at.dy - target / 2,
      width: target,
      height: target,
      child: Semantics(
        container: true,
        label: grab.label,
        child: GestureDetector(
          key: CropFrame.handleKey(grab.name),
          behavior: HitTestBehavior.opaque,
          dragStartBehavior: DragStartBehavior.down,
          onPanStart: (d) => _start(grab, d.globalPosition),
          onPanUpdate: (d) => _update(d.globalPosition, target),
          onPanEnd: (_) => _end(),
          onPanCancel: _end,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = CarbonTheme.of(context);
    final colors = theme.colors;
    final target = theme.minTarget;
    final local = _toLocal(widget.crop);
    // A side shorter than three targets has no room for a middle handle that
    // clears both of its corners; the corners already cover that edge.
    final wideEnough = local.width >= 3 * target;
    final tallEnough = local.height >= 3 * target;
    final grabs = [
      for (final g in _Grab.values)
        if (g.isCorner ||
            (g.ax == 0 && wideEnough) ||
            (g.ay == 0 && tallEnough))
          g,
    ];
    return Stack(
      fit: StackFit.expand,
      clipBehavior: Clip.none,
      children: [
        Positioned.fill(
          child: IgnorePointer(
            child: CustomPaint(
              painter: _CropPainter(
                canvas: widget.canvas,
                crop: local,
                grid: _dragging,
                dim: colors.overlay,
                line: colors.textOnColor,
                handleOutline: colors.shadow,
                handles: [
                  for (final g in grabs)
                    if (g.isCorner) g.pointOn(local),
                ],
                edgeHandles: [
                  for (final g in grabs)
                    if (!g.isCorner) g.pointOn(local),
                ],
              ),
            ),
          ),
        ),
        Positioned.fromRect(
          rect: local,
          child: Semantics(
            container: true,
            label: 'Move crop area',
            child: GestureDetector(
              key: CropFrame.bodyKey,
              behavior: HitTestBehavior.opaque,
              dragStartBehavior: DragStartBehavior.down,
              onPanStart: (d) => _start(null, d.globalPosition),
              onPanUpdate: (d) => _update(d.globalPosition, target),
              onPanEnd: (_) => _end(),
              onPanCancel: _end,
            ),
          ),
        ),
        // Edges before corners: where two targets meet, the later child is hit
        // first, and a corner is the more specific grab.
        for (final g in grabs)
          if (!g.isCorner) _target(local, target, g),
        for (final g in grabs)
          if (g.isCorner) _target(local, target, g),
      ],
    );
  }
}

class _CropPainter extends CustomPainter {
  const _CropPainter({
    required this.canvas,
    required this.crop,
    required this.grid,
    required this.dim,
    required this.line,
    required this.handleOutline,
    required this.handles,
    required this.edgeHandles,
  });

  final Rect canvas;
  final Rect crop;
  final bool grid;
  final Color dim;
  final Color line;
  final Color handleOutline;
  final List<Offset> handles;
  final List<Offset> edgeHandles;

  @override
  void paint(Canvas c, Size size) {
    c.drawPath(
      Path()
        ..fillType = PathFillType.evenOdd
        ..addRect(canvas)
        ..addRect(crop),
      Paint()..color = dim,
    );
    if (grid) {
      final thin = Paint()
        ..color = line.withValues(alpha: 0.6)
        ..strokeWidth = CarbonBorders.hairline;
      for (var i = 1; i < 3; i++) {
        final x = crop.left + crop.width * i / 3;
        final y = crop.top + crop.height * i / 3;
        c.drawLine(Offset(x, crop.top), Offset(x, crop.bottom), thin);
        c.drawLine(Offset(crop.left, y), Offset(crop.right, y), thin);
      }
    }
    c.drawRect(
      crop,
      Paint()
        ..color = line
        ..style = PaintingStyle.stroke
        ..strokeWidth = CarbonSpacing.spacing01,
    );
    for (final p in handles) {
      _handle(c, p, CarbonSpacing.spacing04);
    }
    for (final p in edgeHandles) {
      _handle(c, p, CarbonSpacing.spacing03);
    }
  }

  void _handle(Canvas c, Offset at, double side) {
    final rect = Rect.fromCenter(center: at, width: side, height: side);
    c.drawRect(rect, Paint()..color = line);
    c.drawRect(
      rect,
      Paint()
        ..color = handleOutline
        ..style = PaintingStyle.stroke
        ..strokeWidth = CarbonBorders.hairline,
    );
  }

  @override
  bool shouldRepaint(_CropPainter old) =>
      old.canvas != canvas ||
      old.crop != crop ||
      old.grid != grid ||
      old.dim != dim ||
      old.line != line ||
      old.handleOutline != handleOutline ||
      !listEquals(old.handles, handles) ||
      !listEquals(old.edgeHandles, edgeHandles);
}
