import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../lead/lead_open_task.dart' show openLeadTask;
import '../../lead/lead_tasks_strings.dart';
import '../../lead/lead_ui_api.dart';
import '../../models/lead_state.dart';
import '../../models/lead_tasks_view.dart';
import 'lead_task_card_row.dart';
import 'lead_worker_settings.dart';

/// The Tasks tab: the project's tasks grouped by what they need.
class LeadTasksBody extends ConsumerStatefulWidget {
  const LeadTasksBody({
    super.key,
    required this.state,
    required this.sessionId,
    required this.sheet,
  });

  final LeadStateModel state;
  final String sessionId;
  final bool sheet;

  @override
  ConsumerState<LeadTasksBody> createState() => _LeadTasksBodyState();
}

class _LeadTasksBodyState extends ConsumerState<LeadTasksBody> {
  // Finished work is history, so only it starts folded.
  final Set<LeadTaskGroup> _folded = {LeadTaskGroup.closed};

  @override
  Widget build(BuildContext context) {
    final t = CarbonTheme.of(context);
    final view = leadTasksView(widget.state);
    final shown = [
      for (final g in LeadTaskGroup.values)
        if (view.count(g) > 0) g,
    ];
    if (shown.isEmpty) {
      return Padding(
        padding: const EdgeInsets.all(CarbonSpacing.spacing05),
        child: Text(
          kLeadTasksEmpty,
          style: t.typography.body.copyWith(color: t.colors.textSecondary),
        ),
      );
    }
    return Padding(
      padding: const EdgeInsets.all(CarbonSpacing.spacing05),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          // Top of the tab so a long task list cannot bury them.
          const LeadWorkerSettings(),
          for (final g in shown) ...[
            _header(g, view.count(g)),
            if (!_folded.contains(g))
              for (final task in view.groups[g]!)
                Padding(
                  padding: const EdgeInsets.only(
                    bottom: CarbonSpacing.spacing03,
                  ),
                  child: LeadTaskCardRow(
                    task: task,
                    kind: g == LeadTaskGroup.closed
                        ? LeadTaskRowKind.folded
                        : LeadTaskRowKind.card,
                    state: widget.state,
                    onOpenTask: (id) => openLeadTask(
                      context,
                      ref,
                      sessionId: widget.sessionId,
                      taskId: id,
                    ),
                    onReply: (id) => ref
                        .read(
                          leadComposerTargetProvider(widget.sessionId).notifier,
                        )
                        .set(id),
                  ),
                ),
            const SizedBox(height: CarbonSpacing.spacing03),
          ],
        ],
      ),
    );
  }

  Widget _header(LeadTaskGroup g, int count) {
    final t = CarbonTheme.of(context);
    final open = !_folded.contains(g);
    final label = leadGroupHeader(g, count);
    return CarbonInteraction(
      label: label,
      expanded: open,
      excludeChildSemantics: true,
      onPressed: () => setState(() {
        if (!_folded.remove(g)) _folded.add(g);
      }),
      builder: (context, s, _) => CarbonFocusRing(
        visible: s.focusVisible,
        child: ConstrainedBox(
          constraints: BoxConstraints(minHeight: t.controlHeight),
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: s.hovered ? t.colors.layerHover01 : null,
            ),
            child: Row(
              children: [
                CarbonIcon(
                  open ? CarbonIcons.chevronDown : CarbonIcons.chevronRight,
                  color: t.colors.iconPrimary,
                ),
                const SizedBox(width: CarbonSpacing.spacing03),
                Flexible(
                  child: Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: t.typography.heading.copyWith(
                      color: t.colors.textPrimary,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
