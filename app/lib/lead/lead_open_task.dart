import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../providers/sessions.dart';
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

/// The desktop panel target while it is on screen. The target is kept when the
/// user leaves the chat, so it counts only while its own Lead chat is the
/// active session.
final leadTaskPanelShownProvider = Provider<LeadPanelTarget?>((ref) {
  final target = ref.watch(leadPanelTaskProvider);
  if (target == null) return null;
  final active = ref.watch(activeSessionProvider.select((s) => s?.id));
  if (active != target.sessionId) return null;
  if (ref.watch(leadChatModeProvider(active!)) != LeadChatMode.current) {
    return null;
  }
  return target;
});
