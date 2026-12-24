import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../lead/lead_open_task.dart' show openLeadTask;
import '../../lead/lead_tasks_strings.dart';
import '../../lead/lead_ui_api.dart';
import '../../models/lead_state.dart';
import '../../models/lead_tasks_view.dart';
import '../../providers/now_ticker.dart';
import 'lead_done_rows.dart';
import 'lead_task_card_row.dart';
import 'lead_worker_settings.dart';

/// The groups the user folded in one Lead chat's Tasks tab. Finished work is
/// history, so only it starts folded.
///
/// Held outside the widget because a task opened on the desktop takes the
/// list's place: without this, Back from a done task would land on the folded
/// group and drop the pages loaded in it. [LeadWorkspaceCover] keeps it alive
/// for as long as the list is the thing beneath.
final leadTasksFoldedProvider = NotifierProvider.autoDispose
    .family<LeadTasksFolded, Set<LeadTaskGroup>, String>(
      (_) => LeadTasksFolded(),
    );

class LeadTasksFolded extends Notifier<Set<LeadTaskGroup>> {
  @override
  Set<LeadTaskGroup> build() => const {LeadTaskGroup.closed};

  void toggle(LeadTaskGroup g) =>
      state = state.contains(g) ? state.difference({g}) : {...state, g};
}

/// The Tasks tab: the project's tasks grouped by what they need.
class LeadTasksBody extends ConsumerWidget {
  const LeadTasksBody({
    super.key,
    required this.state,
    required this.sessionId,
  });

  final LeadStateModel state;
  final String sessionId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = CarbonTheme.of(context);
    final view = leadTasksView(state);
    final folded = ref.watch(leadTasksFoldedProvider(sessionId));
    int count(LeadTaskGroup g) => g == LeadTaskGroup.closed
        ? leadClosedCount(state, view)
        : view.count(g);
    final shown = [
      for (final g in LeadTaskGroup.values)
        if (count(g) > 0) g,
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
            _header(context, ref, g, count(g), open: !folded.contains(g)),
            if (!folded.contains(g)) ..._rows(context, ref, g, view.groups[g]!),
            const SizedBox(height: CarbonSpacing.spacing05),
          ],
        ],
      ),
    );
  }

  List<Widget> _rows(
    BuildContext context,
    WidgetRef ref,
    LeadTaskGroup g,
    List<LeadTaskModel> tasks,
  ) {
    void open(String id) =>
        openLeadTask(context, ref, sessionId: sessionId, taskId: id);
    final kind = switch (g) {
      LeadTaskGroup.ready => LeadTaskRowKind.ready,
      LeadTaskGroup.closed => LeadTaskRowKind.cancelled,
      _ => LeadTaskRowKind.card,
    };
    return [
      for (final (i, task) in tasks.indexed) ...[
        if (i > 0 && kind == LeadTaskRowKind.card)
          const SizedBox(height: CarbonSpacing.spacing03),
        LeadTaskCardRow(
          task: task,
          kind: kind,
          state: state,
          onOpenTask: open,
          onReply: (id) =>
              ref.read(leadComposerTargetProvider(sessionId).notifier).set(id),
        ),
      ],
      if (g == LeadTaskGroup.closed && (state.doneCount ?? 0) > 0)
        LeadDoneRows(
          state: state,
          now: ref.watch(nowMinuteProvider).value ?? DateTime.now(),
          onOpenTask: open,
        ),
    ];
  }

  Widget _header(
    BuildContext context,
    WidgetRef ref,
    LeadTaskGroup g,
    int count, {
    required bool open,
  }) {
    final t = CarbonTheme.of(context);
    final label = leadGroupHeader(g, count);
    return CarbonInteraction(
      label: label,
      expanded: open,
      excludeChildSemantics: true,
      onPressed: () =>
          ref.read(leadTasksFoldedProvider(sessionId).notifier).toggle(g),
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
