import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../lead/lead_open_task.dart';
import '../../lead/lead_ui_api.dart';
import 'lead_decisions_panel.dart';
import 'lead_todos_panel.dart';
import 'lead_task_panel.dart';

/// Puts the lead's task, to-do or Decisions panel over the workspace tabs
/// while one is open.
///
/// The tabs stay in the tree, offstage and with tickers off, so a terminal or
/// the preview webview is not torn down just because a task was opened.
class LeadWorkspaceCover extends ConsumerWidget {
  const LeadWorkspaceCover({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final slot = ref.watch(leadPanelSlotProvider);
    final covered = slot != null;
    // One stable shape either way: a different tree for the covered state would
    // re-parent the tabs and drop their state.
    return Stack(
      fit: StackFit.expand,
      children: [
        Offstage(
          offstage: covered,
          // Offstage only stops painting and hit-testing; without this a
          // covered terminal would still take Tab focus and keystrokes.
          child: ExcludeFocus(
            excluding: covered,
            child: TickerMode(enabled: !covered, child: child),
          ),
        ),
        if (slot != null)
          Positioned.fill(
            child: switch (slot) {
              LeadSlotTask(:final target) => LeadTaskPanel(
                taskId: target.taskId,
                sheet: false,
                onClose: () =>
                    ref.read(leadPanelTaskProvider.notifier).set(null),
                onAnswer: (id) =>
                    ref.read(leadRevealApprovalProvider.notifier).set(id),
              ),
              LeadSlotTodos(:final sessionId) => LeadTodosPanel(
                sessionId: sessionId,
                sheet: false,
                onClose: () =>
                    ref.read(leadTodosPanelProvider.notifier).set(null),
              ),
              LeadSlotDecisions() => LeadDecisionsPanel(
                sheet: false,
                onClose: () =>
                    ref.read(leadDecisionsPanelProvider.notifier).set(null),
              ),
            },
          ),
      ],
    );
  }
}
