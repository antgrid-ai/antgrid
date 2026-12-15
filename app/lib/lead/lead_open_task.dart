import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../providers/sessions.dart';
import '../widgets/lead/lead_backlog_panel.dart' show showLeadBacklogSheet;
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

/// Shows the backlog: the phone's sheet, or the desktop panel in the same slot
/// a task panel uses.
void openLeadBacklog(
  BuildContext context,
  WidgetRef ref,
  String sessionId,
) {
  if (leadIsPhone(context)) {
    showLeadBacklogSheet(context, sessionId: sessionId);
    return;
  }
  // Cleared first for the same reason as a task: an equal value would not
  // reveal a pane the user hid.
  final panel = ref.read(leadBacklogPanelProvider.notifier);
  panel.set(null);
  panel.set(sessionId);
}

/// What the desktop slot over the workspace tabs holds.
sealed class LeadSlot {
  const LeadSlot();
}

final class LeadSlotTask extends LeadSlot {
  const LeadSlotTask(this.target);
  final LeadPanelTarget target;
}

final class LeadSlotBacklog extends LeadSlot {
  const LeadSlotBacklog(this.sessionId);
  final String sessionId;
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

/// The Lead chat whose desktop backlog panel is on screen.
final leadBacklogPanelShownProvider = Provider<String?>((ref) {
  final sessionId = ref.watch(leadBacklogPanelProvider);
  if (sessionId == null) return null;
  return _chatIsShowing(ref, sessionId) ? sessionId : null;
});

/// The single desktop panel slot: a task or the backlog, never both.
final leadPanelSlotProvider = Provider<LeadSlot?>((ref) {
  final task = ref.watch(leadTaskPanelShownProvider);
  if (task != null) return LeadSlotTask(task);
  final backlog = ref.watch(leadBacklogPanelShownProvider);
  return backlog == null ? null : LeadSlotBacklog(backlog);
});

/// Whether a Lead panel is covering the workspace tabs.
final leadWorkspaceCoveredProvider = Provider<bool>(
  (ref) => ref.watch(leadPanelSlotProvider) != null,
);
