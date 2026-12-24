import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../lead/lead_open_task.dart';
import '../../lead/lead_ui_api.dart';
import 'lead_tasks_body.dart' show leadTasksFoldedProvider;
import 'lead_tasks_panel.dart';
import 'lead_todos_panel.dart';
import 'lead_task_panel.dart';

/// Puts the lead's task, to-do or Tasks panel over the workspace tabs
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
    final tasksShown = ref.watch(leadTasksPanelShownProvider);
    final todosShown = ref.watch(leadTodosPanelShownProvider);
    final listBeneath =
        slot is LeadSlotTask &&
        todosShown == null &&
        tasksShown?.sessionId == slot.target.sessionId;
    if (tasksShown != null) {
      // Holds the list's folds while a task covers it.
      ref.listen(leadTasksFoldedProvider(tasksShown.sessionId), (_, _) {});
    }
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
                // One task's unsent message or open rename must never act on
                // the next task shown here.
                key: ValueKey(target),
                taskId: target.taskId,
                sheet: false,
                // A task opened over the Tasks list steps back to it; the
                // list is what the slot shows once the task is cleared.
                onBack: listBeneath
                    ? () => ref.read(leadPanelTaskProvider.notifier).set(null)
                    : null,
                onClose: () {
                  ref.read(leadPanelTaskProvider.notifier).set(null);
                  ref.read(leadTasksPanelProvider.notifier).set(null);
                },
                onAnswer: (id) =>
                    ref.read(leadRevealApprovalProvider.notifier).set(id),
              ),
              LeadSlotTodos(:final sessionId) => LeadTodosPanel(
                sessionId: sessionId,
                sheet: false,
                onClose: () =>
                    ref.read(leadTodosPanelProvider.notifier).set(null),
              ),
              LeadSlotTasks(:final sessionId, :final tab) => LeadTasksPanel(
                sessionId: sessionId,
                tab: tab,
                sheet: false,
                onClose: () =>
                    ref.read(leadTasksPanelProvider.notifier).set(null),
              ),
            },
          ),
      ],
    );
  }
}
