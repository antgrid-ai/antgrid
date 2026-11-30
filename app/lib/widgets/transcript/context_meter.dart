import 'dart:math' as math;

import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/widgets.dart';

import '../../models/agent_event.dart';
import 'format.dart';

/// Small circular gauge showing context-window usage. Renders once capacity is
/// known; occupancy fills in with the first usage frame. The token breakdown
/// is a tooltip: the meter has no choices to offer, so a menu would be an
/// empty promise.
class ContextMeter extends StatelessWidget {
  const ContextMeter({super.key, required this.usage});

  final AgentUsage usage;

  // Fixed in both densities: a gauge that stays small beside the code-role
  // percent rather than growing with the touch icon size.
  static const double _size = 16;

  @override
  Widget build(BuildContext context) {
    final window = usage.contextWindow;
    // A non-positive window cannot produce a meaningful finite fraction.
    if (window == null || window <= 0) return const SizedBox.shrink();
    // `total` accumulates across every API round-trip in the session (codex
    // sums each tool-call round-trip's full resent context), so it isn't the
    // current context-window occupancy. `last` is the most recent turn's
    // context size and is what codex's own status bar keys off of; fall back
    // to `total` for drivers (opencode) that only ever report that field.
    final active = usage.last ?? usage.total;
    final used = active.totalTokens;
    // Capacity can arrive before occupancy. Keep the meter visible but avoid
    // presenting unknown usage as a false zero percent.
    final fraction = used == null ? 0.0 : (used / window).clamp(0.0, 1.0);
    final t = CarbonTheme.of(context);
    final percentLabel = used == null ? '–%' : '${(fraction * 100).round()}%';

    return CarbonTooltip(
        message: _breakdown(used, window, active),
        // Touch has no hover; a tap must be able to read the breakdown.
        showOnTap: true,
        // Inside the tooltip so its message merges onto this node; outside,
        // excludeSemantics would drop the breakdown for screen readers.
        child: Semantics(
          label: percentLabel,
          excludeSemantics: true,
          child: ConstrainedBox(
          constraints: BoxConstraints(minHeight: t.minTarget),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              SizedBox(
                width: _size,
                height: _size,
                child: CustomPaint(
                  painter: MeterPainter(
                    fraction: fraction,
                    colors: t.colors,
                    track: t.borderSubtle(CarbonLayer.of(context)),
                  ),
                ),
              ),
              const SizedBox(width: CarbonSpacing.spacing02),
              Text(
                percentLabel,
                style: t.typography.code.copyWith(
                  color: used == null
                      ? t.colors.textHelper
                      : t.colors.textSecondary,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  String _breakdown(int? used, int window, AgentTokenUsage active) {
    final input = active.inputTokens;
    final output = active.outputTokens;
    final cacheRead = active.cacheReadTokens;
    return [
      '${used == null ? '—' : formatTokens(used)} / ${formatTokens(window)} tokens',
      if (input != null) 'input ${formatTokens(input)}',
      if (output != null) 'output ${formatTokens(output)}',
      if (cacheRead != null) 'cache read ${formatTokens(cacheRead)}',
      if (used != null) '${formatTokens(math.max(0, window - used))} free',
    ].join('\n');
  }
}

/// Paints the meter's background ring and progress arc. Public so tests can
/// assert the fraction->color threshold directly instead of via pixels.
class MeterPainter extends CustomPainter {
  MeterPainter({
    required this.fraction,
    required this.colors,
    required this.track,
  });

  final double fraction;
  final CarbonColors colors;

  /// The unfilled ring; passed in because the right subtle border depends on
  /// the layer the meter sits on.
  final Color track;

  Color get color {
    if (fraction > 0.9) return colors.supportError;
    if (fraction > 0.5) return colors.supportWarning;
    return colors.interactive;
  }

  // Brief-mandated literal, not a spacing/color token.
  static const double _strokeWidth = 2;

  @override
  void paint(Canvas canvas, Size size) {
    final center = size.center(Offset.zero);
    final radius = (math.min(size.width, size.height) - _strokeWidth) / 2;

    final background = Paint()
      ..color = track
      ..style = PaintingStyle.stroke
      ..strokeWidth = _strokeWidth;
    canvas.drawCircle(center, radius, background);

    final progress = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round
      ..strokeWidth = _strokeWidth;
    canvas.drawArc(
      Rect.fromCircle(center: center, radius: radius),
      -math.pi / 2,
      2 * math.pi * fraction,
      false,
      progress,
    );
  }

  @override
  bool shouldRepaint(covariant MeterPainter oldDelegate) =>
      oldDelegate.fraction != fraction ||
      oldDelegate.color != color ||
      oldDelegate.track != track;
}
