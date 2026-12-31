import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/widgets.dart';

import '../../lead/lead_strings.dart';
import '../../models/lead_state.dart';

double _dotSize(CarbonThemeData t) => t.typography.body.fontSize! * 0.6;

/// A status icon holds a sign inside, so it is drawn larger than a dot.
const double _kStatusScale = 1.6;

/// The state mark of a Lead task: a dot or ring for the live states, an icon
/// for the finished ones. An unknown state draws as working so a newer
/// bridge's task still reads as live.
class LeadGlyph extends StatelessWidget {
  const LeadGlyph({
    super.key,
    required this.state,
    this.size,
    this.semanticLabel,
  });

  /// The mark of [task], named by its own state word.
  LeadGlyph.task(LeadTaskModel task, {super.key, this.size})
    : state = task.state,
      semanticLabel = leadTaskStateWord(task);

  final LeadTaskState state;

  /// Diameter of a dot or ring; icons follow the surrounding IconTheme.
  final double? size;

  /// Read out in place of the task state's word, for a mark that stands for
  /// something other than a task.
  final String? semanticLabel;

  /// Ring thickness.
  static const double _ring = 1.5;

  @override
  Widget build(BuildContext context) {
    final t = CarbonTheme.of(context);
    final c = t.colors;
    final d = size ?? _dotSize(t);

    Widget dot(Color color) => SizedBox.square(
      dimension: d,
      child: DecoratedBox(
        decoration: BoxDecoration(shape: BoxShape.circle, color: color),
      ),
    );
    Widget ring(Color color) => SizedBox.square(
      dimension: d,
      child: DecoratedBox(
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          border: Border.all(color: color, width: _ring),
        ),
      ),
    );

    final Widget mark = switch (state) {
      LeadTaskState.working || LeadTaskState.unknown => dot(c.supportInfo),
      // A different shape from the working dot, not just a different colour:
      // yellow on a light surface is under 3:1, and this is the state the
      // user most needs to spot.
      LeadTaskState.needsYou => CarbonStatusIcon(
        CarbonStatusKind.warning,
        size: d * _kStatusScale,
      ),
      LeadTaskState.done => CarbonIcon(
        CarbonIcons.checkmarkFilled,
        color: c.supportSuccess,
      ),
      LeadTaskState.queued ||
      LeadTaskState.draft ||
      LeadTaskState.paused => ring(c.iconSecondary),
      LeadTaskState.cancelled => CarbonIcon(
        CarbonIcons.close,
        color: c.iconSecondary,
      ),
      LeadTaskState.inControl => ring(c.supportInfo),
    };
    return Semantics(
      label: semanticLabel ?? leadStateWord(state),
      child: mark,
    );
  }
}

/// The mark of a task whose hand over failed, which no task state says.
class LeadFailedGlyph extends StatelessWidget {
  const LeadFailedGlyph({super.key});

  @override
  Widget build(BuildContext context) => CarbonStatusIcon(
    CarbonStatusKind.error,
    size: _dotSize(CarbonTheme.of(context)) * _kStatusScale,
    semanticLabel: kLeadStateFailed,
  );
}

/// The mark of a closed task. A plain grey check, so finished work the user
/// has dealt with does not compete with the green tick of work to review.
class LeadClosedGlyph extends StatelessWidget {
  const LeadClosedGlyph({super.key, required this.cancelled});

  final bool cancelled;

  @override
  Widget build(BuildContext context) => Semantics(
    label: cancelled ? kLeadStateCancelled : kLeadStateDone,
    child: CarbonIcon(
      cancelled ? CarbonIcons.close : CarbonIcons.checkmark,
      color: CarbonTheme.of(context).colors.iconSecondary,
    ),
  );
}
