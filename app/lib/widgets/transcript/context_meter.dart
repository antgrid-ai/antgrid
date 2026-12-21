import 'dart:math' as math;

import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/widgets.dart';

import '../../models/agent_event.dart';
import 'format.dart';

/// Small circular gauge showing context-window usage. Renders once capacity is
/// known; occupancy fills in with the first usage frame. The token breakdown
/// is a tooltip: the meter has no choices to offer, so a menu would be an
/// empty promise. A session that does offer commands beside the reading
/// (`ComposerOverride.contextActions`) shows `ContextMeterMenu` instead.
class ContextMeter extends StatelessWidget {
  const ContextMeter({super.key, required this.usage, this.bare = false});

  final AgentUsage usage;

  /// Just the gauge and percent, for a meter inside a larger tap target: no
  /// tooltip to fight that target for the tap, no minimum height of its own,
  /// and the percent takes the gauge's colour once usage is high enough to
  /// warn about, since nothing else beside it does.
  final bool bare;

  /// The tokens the context window currently holds, or null while capacity
  /// is known and occupancy is not.
  ///
  /// `total` accumulates across every API round-trip in the session (codex
  /// sums each tool-call round-trip's full resent context), so it isn't the
  /// current occupancy. `last` is the most recent turn's context size and is
  /// what codex's own status bar keys off of; `total` is the fallback for
  /// drivers (opencode) that only ever report that field.
  static AgentTokenUsage activeOf(AgentUsage usage) => usage.last ?? usage.total;

  /// Whether the meter shows at all: a non-positive window cannot produce a
  /// meaningful finite fraction.
  static bool shows(AgentUsage usage) => _window(usage) != null;

  static int? _window(AgentUsage usage) {
    final window = usage.contextWindow;
    return window == null || window <= 0 ? null : window;
  }

  /// The share of the window in use, or null while occupancy is unknown.
  static double? _fraction(AgentUsage usage) {
    final window = _window(usage);
    final used = activeOf(usage).totalTokens;
    if (window == null || used == null) return null;
    return (used / window).clamp(0.0, 1.0);
  }

  /// "92.0k of 200.0k tokens", or the window alone while occupancy is unknown.
  /// A zero count is unknown too: a window always holds the system prompt.
  /// Null when the meter is hidden.
  static String? tokensLine(AgentUsage usage) {
    final window = _window(usage);
    if (window == null) return null;
    final used = activeOf(usage).totalTokens;
    if (used == null || used <= 0) return '${formatTokens(window)} tokens';
    return '${formatTokens(used)} of ${formatTokens(window)} tokens';
  }

  /// The head of the meter's menu: "92.0k / 200.0k tokens · 108.0k free", or
  /// the window alone while occupancy is unknown.
  static String readingLine(AgentUsage usage) {
    final window = _window(usage);
    final used = activeOf(usage).totalTokens;
    if (window == null) return '';
    if (used == null || used <= 0) return '${formatTokens(window)} tokens';
    return '${formatTokens(used)} / ${formatTokens(window)} tokens · '
        '${formatTokens(math.max(0, window - used))} free';
  }

  /// One line for a summary: "46% · 92.0k of 200.0k tokens". Null when the meter
  /// is hidden.
  static String? describe(AgentUsage usage) {
    final tokens = tokensLine(usage);
    final fraction = _fraction(usage);
    if (tokens == null || fraction == null) return tokens;
    return '${(fraction * 100).round()}% · $tokens';
  }

  // Fixed in both densities: a gauge that stays small beside the code-role
  // percent rather than growing with the touch icon size.
  static const double _size = 16;

  @override
  Widget build(BuildContext context) {
    final window = _window(usage);
    if (window == null) return const SizedBox.shrink();
    final active = activeOf(usage);
    final used = active.totalTokens;
    // Capacity can arrive before occupancy. Keep the meter visible but avoid
    // presenting unknown usage as a false zero percent.
    final fraction = _fraction(usage);
    final t = CarbonTheme.of(context);
    final percentLabel = fraction == null
        ? '–%'
        : '${(fraction * 100).round()}%';
    final painter = MeterPainter(
      fraction: fraction ?? 0.0,
      colors: t.colors,
      track: t.borderSubtle(CarbonLayer.of(context)),
    );
    final gauge = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        SizedBox(
          width: _size,
          height: _size,
          child: CustomPaint(painter: painter),
        ),
        const SizedBox(width: CarbonSpacing.spacing02),
        Text(
          percentLabel,
          style: t.typography.code.copyWith(
            color: used == null
                ? t.colors.textHelper
                : bare && painter.warns
                ? painter.color
                : t.colors.textSecondary,
          ),
        ),
      ],
    );
    if (bare) return gauge;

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
          child: gauge,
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

  /// True once usage is high enough for the gauge to leave its neutral colour.
  bool get warns => fraction > 0.5;

  Color get color {
    if (fraction > 0.9) return colors.supportError;
    if (warns) return colors.supportWarning;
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
