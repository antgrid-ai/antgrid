import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/widgets.dart';

import '../../models/agent_event.dart';
import 'transcript_carbon_kit.dart';

/// Pinned strip above the composer listing the session's live background
/// tasks (backgrounded shells, subagents). Collapsed: one summary row with a
/// running spinner and count. Expanded: one row per task with a stop button.
/// Collapses to nothing when the list is empty (mirrors _UpdateBanner).
class BackgroundTasksStrip extends StatefulWidget {
  final List<AgentBackgroundTask> tasks;
  final void Function(AgentBackgroundTask task) onStop;
  const BackgroundTasksStrip({
    super.key,
    required this.tasks,
    required this.onStop,
  });

  @override
  State<BackgroundTasksStrip> createState() => _BackgroundTasksStripState();
}

class _BackgroundTasksStripState extends State<BackgroundTasksStrip> {
  bool _expanded = false;

  // The wire status is driver-native (running | pending | paused), which
  // TranscriptStatusIcon does not draw for the last two.
  Widget _taskLeading(String status) {
    if (status == 'running') return const TranscriptStatusIcon('running');
    final (kind, word) = switch (status) {
      'pending' => (CarbonIconIndicatorKind.pending, 'Pending'),
      'paused' => (CarbonIconIndicatorKind.incomplete, 'Paused'),
      _ => (CarbonIconIndicatorKind.unknown, status),
    };
    return SizedBox.square(
      dimension: TranscriptDisclosureRow.iconSlot,
      child: FittedBox(
        child: CarbonIconIndicator(kind: kind, label: word, compact: true),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (widget.tasks.isEmpty) return const SizedBox.shrink();
    final theme = CarbonTheme.of(context);
    final colors = theme.colors;
    final summary = theme.typography.label.copyWith(
      color: colors.textSecondary,
    );
    return DecoratedBox(
      decoration: BoxDecoration(
        color: colors.layer01,
        border: Border(top: BorderSide(color: colors.borderSubtle01)),
      ),
      child: CarbonLayer(
        level: 1,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            TranscriptDisclosureRow(
              leading: const TranscriptStatusIcon('running'),
              title: Text(
                widget.tasks.length == 1
                    ? '1 background task'
                    : '${widget.tasks.length} background tasks',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: summary,
              ),
              expanded: _expanded,
              onTap: () => setState(() => _expanded = !_expanded),
            ),
            if (_expanded)
              for (final task in widget.tasks)
                TranscriptDisclosureRow(
                  leading: _taskLeading(task.status),
                  title: Text(
                    task.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    // Only a shell's title is a command; the other kinds
                    // carry a prose description.
                    style: task.kind == 'shell'
                        ? transcriptDataStyle(context)
                        : theme.typography.label.copyWith(
                            color: colors.textPrimary,
                          ),
                  ),
                  trailing: [
                    if (task.killable)
                      CarbonButton.iconOnly(
                        icon: const CarbonIcon(CarbonIcons.stop),
                        semanticLabel: 'Stop task',
                        kind: CarbonButtonKind.ghost,
                        size: CarbonButtonSize.small,
                        onPressed: () => widget.onStop(task),
                      ),
                  ],
                ),
          ],
        ),
      ),
    );
  }
}
