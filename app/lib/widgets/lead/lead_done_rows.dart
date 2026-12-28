import 'dart:async';

import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../lead/lead_strings.dart';
import '../../lead/lead_tasks_strings.dart';
import '../../lead/lead_time.dart';
import '../../models/lead_state.dart';
import '../../models/lead_tasks_view.dart';
import '../../providers/lead_done.dart';
import 'lead_glyph.dart';

/// One line for a task that is done or cancelled.
class LeadClosedRow extends StatelessWidget {
  const LeadClosedRow({
    super.key,
    required this.title,
    required this.cancelled,
    required this.label,
    required this.day,
    required this.onPressed,
  });

  final String title;
  final bool cancelled;

  /// How and when it closed: "Done automatically Dec 21".
  final String label;

  /// Only when, which is all a phone has room for; [label] is still announced.
  final String day;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final t = CarbonTheme.of(context);
    final c = t.colors;
    final when = t.isTouch ? day : label;
    return CarbonInteraction(
      onPressed: onPressed,
      label: [title, if (label.isNotEmpty) label].join(', '),
      excludeChildSemantics: true,
      builder: (context, interaction, child) => CarbonFocusRing(
        visible: interaction.focusVisible,
        child: ColoredBox(
          color: interaction.hovered
              ? t.layerHover(CarbonLayer.of(context))
              : const Color(0x00000000),
          child: child,
        ),
      ),
      child: ConstrainedBox(
        constraints: BoxConstraints(minHeight: t.controlHeight),
        child: Row(
          children: [
            LeadClosedGlyph(cancelled: cancelled),
            const SizedBox(width: CarbonSpacing.spacing03),
            Expanded(
              child: Text(
                title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: t.typography.body.copyWith(color: c.textSecondary),
              ),
            ),
            if (when.isNotEmpty) ...[
              const SizedBox(width: CarbonSpacing.spacing04),
              Text(
                when,
                maxLines: 1,
                style: t.typography.helper.copyWith(color: c.textSecondary),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// The done record's rows, a page at a time. Mounting this loads the first
/// page, so it belongs in the tree only while its group is unfolded.
class LeadDoneRows extends ConsumerWidget {
  const LeadDoneRows({
    super.key,
    required this.state,
    required this.now,
    required this.onOpenTask,
  });

  final LeadStateModel state;
  final DateTime now;
  final void Function(String taskId) onOpenTask;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = CarbonTheme.of(context);
    final log = ref.watch(leadDoneLogProvider);
    final notifier = ref.read(leadDoneLogProvider.notifier);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        for (final r in leadDoneRowsToShow(state, log.rows))
          LeadClosedRow(
            key: ValueKey(r.id),
            title: r.title,
            cancelled: r.cancelled,
            label: leadDoneRowLabel(r, leadInlineDay(leadTime(r.closedAt), now)),
            day: leadDayLabel(leadTime(r.closedAt), now),
            onPressed: () => onOpenTask(r.id),
          ),
        if (log.failed)
          CarbonInlineLoading(
            status: CarbonInlineLoadingStatus.error,
            description: kLeadDoneLoadFailed,
            retryLabel: kLeadRetry,
            onRetry: () => unawaited(notifier.retry()),
          )
        else if (log.nextCount > 0 || log.loading)
          ConstrainedBox(
            constraints: BoxConstraints(minHeight: t.controlHeight),
            child: Padding(
              // Lines up with the titles, past the glyph.
              padding: EdgeInsetsDirectional.only(
                start: t.iconSize + CarbonSpacing.spacing03,
              ),
              child: Row(
                spacing: CarbonSpacing.spacing04,
                children: [
                  if (log.nextCount > 0)
                    CarbonLink(
                      label: leadShowMore(log.nextCount),
                      button: true,
                      onPressed: () => unawaited(notifier.loadMore()),
                    ),
                  if (log.loading)
                    const CarbonLoading(size: CarbonLoadingSize.small),
                ],
              ),
            ),
          ),
      ],
    );
  }
}
