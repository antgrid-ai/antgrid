import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../providers/sessions.dart';
import '../widgets/lead/lead_tasks_panel.dart' show showLeadTasksSheet;
import '../widgets/lead/lead_todos_panel.dart' show showLeadTodosSheet;
import '../widgets/lead/lead_task_panel.dart' show showLeadTaskSheet;
import 'lead_ui_api.dart';

/// Shows a task in full: the phone's sheet, or the desktop panel that covers
/// the workspace tabs.
void openLeadTask(
  BuildContext context,
  WidgetRef ref, {
  required String sessionId,
  required String taskId,
}) {
  if (leadIsPhone(context)) {
    showLeadTaskSheet(context, taskId: taskId);
    return;
  }
  // Cleared first: the shell reveals its context pane when the target
  // changes, and re-opening the same task after the user hid the pane would
  // otherwise be an equal value that notifies nobody.
  final panel = ref.read(leadPanelTaskProvider.notifier);
  panel.set(null);
  panel.set((sessionId: sessionId, taskId: taskId));
}

/// Shows the to-do list: the phone's sheet, or the desktop panel in the same slot
/// a task panel uses.
void openLeadTodos(
  BuildContext context,
  WidgetRef ref,
  String sessionId,
) {
  if (leadIsPhone(context)) {
    showLeadTodosSheet(context, sessionId: sessionId);
    return;
  }
  // Cleared first for the same reason as a task: an equal value would not
  // reveal a pane the user hid.
  final panel = ref.read(leadTodosPanelProvider.notifier);
  panel.set(null);
  panel.set(sessionId);
}

/// Shows the Tasks panel on [tab]: the phone's sheet, or the desktop panel in
/// the same slot a task panel uses.
void openLeadTasks(
  BuildContext context,
  WidgetRef ref,
  String sessionId, {
  LeadTasksTab tab = LeadTasksTab.tasks,
}) {
  if (leadIsPhone(context)) {
    showLeadTasksSheet(context, sessionId: sessionId, tab: tab);
    return;
  }
  // Cleared first for the same reason as a task: an equal value would not
  // reveal a pane the user hid.
  final panel = ref.read(leadTasksPanelProvider.notifier);
  panel.set(null);
  panel.set((sessionId: sessionId, tab: tab));
}

/// Shows the project's decisions: the Tasks panel on its Decisions tab.
void openLeadDecisions(
  BuildContext context,
  WidgetRef ref,
  String sessionId,
) => openLeadTasks(context, ref, sessionId, tab: LeadTasksTab.decisions);

/// What the desktop slot over the workspace tabs holds.
sealed class LeadSlot {
  const LeadSlot();
}

final class LeadSlotTask extends LeadSlot {
  const LeadSlotTask(this.target);
  final LeadPanelTarget target;
}

final class LeadSlotTodos extends LeadSlot {
  const LeadSlotTodos(this.sessionId);
  final String sessionId;
}

final class LeadSlotTasks extends LeadSlot {
  const LeadSlotTasks(this.sessionId, this.tab);
  final String sessionId;
  final LeadTasksTab tab;
}

/// Whether [sessionId] is the active Lead chat in its current-chat mode. A
/// panel selection is kept when the user leaves the chat, so it counts only
/// while its own chat is on screen.
bool _chatIsShowing(Ref ref, String sessionId) {
  final active = ref.watch(activeSessionProvider.select((s) => s?.id));
  if (active != sessionId) return false;
  return ref.watch(leadChatModeProvider(active!)) == LeadChatMode.current;
}

/// The desktop task panel target while it is on screen.
final leadTaskPanelShownProvider = Provider<LeadPanelTarget?>((ref) {
  final target = ref.watch(leadPanelTaskProvider);
  if (target == null) return null;
  return _chatIsShowing(ref, target.sessionId) ? target : null;
});

/// The Lead chat whose desktop to-do panel is on screen.
final leadTodosPanelShownProvider = Provider<String?>((ref) {
  final sessionId = ref.watch(leadTodosPanelProvider);
  if (sessionId == null) return null;
  return _chatIsShowing(ref, sessionId) ? sessionId : null;
});

/// The desktop Tasks panel target while it is on screen.
final leadTasksPanelShownProvider = Provider<LeadTasksPanelTarget?>((ref) {
  final target = ref.watch(leadTasksPanelProvider);
  if (target == null) return null;
  return _chatIsShowing(ref, target.sessionId) ? target : null;
});

/// The single desktop panel slot: a task, the to-do list or the Tasks panel,
/// one at a time.
final leadPanelSlotProvider = Provider<LeadSlot?>((ref) {
  final task = ref.watch(leadTaskPanelShownProvider);
  if (task != null) return LeadSlotTask(task);
  final todos = ref.watch(leadTodosPanelShownProvider);
  if (todos != null) return LeadSlotTodos(todos);
  final tasks = ref.watch(leadTasksPanelShownProvider);
  return tasks == null ? null : LeadSlotTasks(tasks.sessionId, tasks.tab);
});

/// Whether a Lead panel is covering the workspace tabs.
final leadWorkspaceCoveredProvider = Provider<bool>(
  (ref) => ref.watch(leadPanelSlotProvider) != null,
);
