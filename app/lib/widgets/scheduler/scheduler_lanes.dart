import 'dart:math' as math;

import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/widgets.dart';

import '../../models/scheduler.dart';
import 'scheduler_format.dart';

/// The bridge pages `upcoming` at this size, so a full page means "at least".
const _upcomingPage = 48;

/// Totals for the next 24 hours across every enabled schedule, not just the
/// lanes that fit in the strip.
({int runs, bool capped, SchedulerLane? next}) schedulerHorizonSummary(
  Iterable<AgentSchedule> schedules,
  DateTime now,
) {
  final all = schedulerLanes(schedules, now, max: 1 << 30).lanes;
  return (
    runs: all.fold(0, (sum, lane) => sum + lane.dots.length),
    capped: all.any((lane) => lane.schedule.upcoming.length >= _upcomingPage),
    next: all.firstOrNull,
  );
}

/// "Next 24 hours" strip: one lane per schedule, a dot per occurrence.
class SchedulerLaneStrip extends StatelessWidget {
  const SchedulerLaneStrip({
    super.key,
    required this.schedules,
    required this.now,
    required this.viewerZone,
  });

  final List<AgentSchedule> schedules;
  final DateTime now;
  final String viewerZone;

  static const _labelWidth = 168.0;
  static const _laneHeight = 22.0;
  static const _axisHeight = 16.0;
  static const _dense = 12;
  static const _dot = 8.0;
  static const _denseDot = 6.0;
  static const _horizon = Duration(hours: 24);

  double _fraction(DateTime t) =>
      t.difference(now).inMilliseconds / _horizon.inMilliseconds;

  List<({double at, String label})> _ticks() {
    final ticks = <({double at, String label})>[];
    const step = Duration(minutes: 15);
    var t = DateTime.fromMillisecondsSinceEpoch(
      (now.millisecondsSinceEpoch ~/ step.inMilliseconds + 1) *
          step.inMilliseconds,
      isUtc: true,
    );
    final end = now.add(_horizon);
    while (t.isBefore(end)) {
      final clock = schedulerClock(t, viewerZone);
      if (const {'06:00', '12:00', '18:00'}.contains(clock)) {
        ticks.add((at: _fraction(t), label: clock));
      }
      t = t.add(step);
    }
    return ticks;
  }

  @override
  Widget build(BuildContext context) {
    final t = CarbonTheme.of(context);
    final colors = t.colors;
    final level = CarbonLayer.of(context);
    final built = schedulerLanes(schedules, now);
    if (built.lanes.isEmpty) return const SizedBox.shrink();
    final summary = schedulerHorizonSummary(schedules, now);
    final next = summary.next;
    final midnight = schedulerNextMidnight(now, viewerZone);
    final midnightAt = _fraction(midnight);
    final ticks = _ticks();
    final mono = t.typography.code.copyWith(color: colors.textSecondary);
    // Touch density's code role is taller than the compact axis; size the
    // axis to its own labels so they never sit on the first lane.
    final axisHeight = math.max(
      _axisHeight,
      (mono.fontSize! * (mono.height ?? 1)).ceilToDouble(),
    );

    // Label positions follow the clock, so an hour tick can land on "now" or
    // past the right edge. Place by priority ("now", the day, then hours) and
    // drop a label that would touch one already placed; its grid line stays.
    // Clamping into the axis still leaves each label over its own line.
    Widget axis(double width) {
      final base = DefaultTextStyle.of(context).style;
      final direction = Directionality.of(context);
      final scaler = MediaQuery.textScalerOf(context);
      final placed = <({double left, double right, String text, TextStyle style})>[];
      void place(String text, TextStyle style, {double? centre}) {
        final painter = TextPainter(
          text: TextSpan(text: text, style: base.merge(style)),
          textDirection: direction,
          textScaler: scaler,
          maxLines: 1,
        )..layout();
        final w = painter.width;
        painter.dispose();
        final double left = centre == null
            ? 0.0
            : (centre - w / 2).clamp(0.0, math.max(0.0, width - w));
        const gap = CarbonSpacing.spacing03;
        if (placed.any((p) => left < p.right + gap && left + w + gap > p.left)) {
          return;
        }
        placed.add((left: left, right: left + w, text: text, style: style));
      }

      place('now', mono);
      place(
        schedulerWeekday(midnight, viewerZone),
        mono.copyWith(color: colors.textPrimary),
        centre: midnightAt * width,
      );
      for (final tick in ticks) {
        place(tick.label, mono, centre: tick.at * width);
      }
      return SizedBox(
        height: axisHeight,
        child: Stack(
          clipBehavior: Clip.none,
          children: [
            for (final p in placed)
              Positioned(left: p.left, child: Text(p.text, style: p.style)),
          ],
        ),
      );
    }

    Widget grid(double width) => Stack(
      children: [
        for (final tick in ticks)
          Positioned(
            left: tick.at * width,
            top: 0,
            bottom: 0,
            child: Container(width: 1, color: t.borderSubtle(level)),
          ),
        Positioned(
          left: midnightAt * width,
          top: 0,
          bottom: 0,
          child: Container(width: 1, color: t.borderStrong(level)),
        ),
      ],
    );

    Widget lane(SchedulerLane lane, double width) {
      final dense = lane.dots.length > _dense;
      final size = dense ? _denseDot : _dot;
      final color = dense
          ? colors.iconSecondary.withValues(alpha: 0.55)
          : colors.supportInfo;
      return Row(
        children: [
          SizedBox(
            width: _labelWidth,
            child: Text(
              lane.schedule.name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: t.typography.label.copyWith(color: colors.textSecondary),
            ),
          ),
          const SizedBox(width: CarbonSpacing.spacing04),
          SizedBox(
            width: width,
            height: _laneHeight,
            child: DecoratedBox(
              decoration: BoxDecoration(
                border: Border(top: BorderSide(color: t.borderSubtle(level))),
              ),
              child: Stack(
                children: [
                  Positioned.fill(child: grid(width)),
                  for (final dot in lane.dots)
                    Positioned(
                      left: _fraction(dot) * width - size / 2,
                      top: (_laneHeight - size) / 2,
                      child: CarbonTooltip(
                        message:
                            '${schedulerWeekday(dot, viewerZone)} ${schedulerClock(dot, viewerZone)}',
                        child: Container(
                          width: size,
                          height: size,
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            color: color,
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ],
      );
    }

    final strong = t.typography.label.copyWith(color: colors.textPrimary);
    final soft = t.typography.label.copyWith(color: colors.textSecondary);
    return CarbonLayerSurface(
      padding: const EdgeInsets.symmetric(
        horizontal: CarbonSpacing.spacing05,
        vertical: CarbonSpacing.spacing04,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        spacing: CarbonSpacing.spacing03,
        children: [
          Row(
            spacing: CarbonSpacing.spacing04,
            children: [
              Text(
                'Next 24 hours',
                style: t.typography.heading.copyWith(
                  color: colors.textPrimary,
                ),
              ),
              Expanded(
                child: Text.rich(
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  TextSpan(
                    style: soft,
                    children: [
                      TextSpan(
                        text: '${summary.runs}${summary.capped ? '+' : ''}',
                        style: t.typography.code.copyWith(
                          color: colors.textPrimary,
                        ),
                      ),
                      const TextSpan(text: ' runs'),
                      if (next != null) ...[
                        const TextSpan(text: ' · next '),
                        TextSpan(text: next.schedule.name, style: strong),
                        const TextSpan(text: ' '),
                        TextSpan(
                          text: schedulerRelative(next.dots.first, now),
                          style: t.typography.code.copyWith(
                            color: colors.textPrimary,
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
              Text('Times in $viewerZone', style: soft),
            ],
          ),
          LayoutBuilder(
            builder: (context, constraints) {
              final width =
                  (constraints.maxWidth - _labelWidth - CarbonSpacing.spacing04).clamp(
                    0.0,
                    double.infinity,
                  );
              return Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Padding(
                    padding: const EdgeInsets.only(
                      left: _labelWidth + CarbonSpacing.spacing04,
                    ),
                    child: SizedBox(width: width, child: axis(width)),
                  ),
                  for (final l in built.lanes) lane(l, width),
                  if (built.more > 0)
                    Padding(
                      padding: const EdgeInsets.only(top: CarbonSpacing.spacing02),
                      child: Text('+${built.more} more', style: soft),
                    ),
                ],
              );
            },
          ),
        ],
      ),
    );
  }
}
