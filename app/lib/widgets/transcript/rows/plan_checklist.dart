import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/widgets.dart';

import '../../../models/agent_event.dart';
import '../selection/block_source.dart';
import '../selection/transcript_selection_scope.dart';
import '../transcript_carbon_kit.dart';
import '../transcript_rows.dart';

/// Live plan checklist: header shows completed of total, each entry gets a
/// status icon (done / in progress / not started) and struck-through text once
/// done. Only valid inside an `AbCarbonScope`.
class PlanChecklist extends StatelessWidget {
  final PlanRowData data;
  final int rowIndex;
  const PlanChecklist({super.key, required this.data, required this.rowIndex});

  @override
  Widget build(BuildContext context) {
    final theme = CarbonTheme.of(context);
    final entries = data.item.entries ?? const [];
    final done = entries.where((e) => e.status == 'completed').length;
    return Padding(
      padding: const EdgeInsets.symmetric(
        horizontal: CarbonSpacing.spacing03,
        vertical: CarbonSpacing.spacing02,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Plan · $done of ${entries.length} done',
            style: theme.typography.label.copyWith(
              color: theme.colors.textSecondary,
            ),
          ),
          const SizedBox(height: CarbonSpacing.spacing02),
          SelectableBlock(
            order: rowIndex * 1000,
            sourceBuilder: () => planSource(entries),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [for (final e in entries) _entry(context, e)],
            ),
          ),
        ],
      ),
    );
  }

  Widget _entry(BuildContext context, PlanEntry e) {
    final theme = CarbonTheme.of(context);
    final completed = e.status == 'completed';
    return ConstrainedBox(
      constraints: const BoxConstraints(minHeight: CarbonSpacing.spacing06),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Centres the 16px icon on the first line of the 24px minimum row.
          Padding(
            padding: const EdgeInsets.only(top: CarbonSpacing.spacing02),
            child: TranscriptPlanStatusIcon(e.status),
          ),
          const SizedBox(width: CarbonSpacing.spacing03),
          Expanded(
            child: Padding(
              padding: const EdgeInsets.symmetric(
                vertical: CarbonSpacing.spacing01,
              ),
              child: Text(
                e.text,
                style: theme.typography.body.copyWith(
                  color: completed
                      ? theme.colors.textHelper
                      : theme.colors.textPrimary,
                  decoration: completed ? TextDecoration.lineThrough : null,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
