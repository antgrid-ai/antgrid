import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/lead_tasks_view.dart';
import '../models/workspace_view.dart';
import '../providers/visible_surface.dart';
import 'lead_tasks_tab.dart';

/// Shows a task in full in the workspace's Tasks tab.
void openLeadTask(
  BuildContext context,
  WidgetRef ref, {
  required String sessionId,
  required String taskId,
}) {
  ref
      .read(leadTasksTabProvider(sessionId).notifier)
      .openTask(taskId, takeFocus: true);
  _showTab(context, ref);
}

/// Shows the Tasks tab's list, scrolled to [group] when one is named.
void openLeadTasks(
  BuildContext context,
  WidgetRef ref,
  String sessionId, {
  LeadTaskGroup? group,
}) {
  ref
      .read(leadTasksTabProvider(sessionId).notifier)
      .showList(jumpTo: group, takeFocus: true);
  _showTab(context, ref);
}

/// Shows the project's decisions: the Tasks tab on its Decisions side.
void openLeadDecisions(BuildContext context, WidgetRef ref, String sessionId) {
  ref
      .read(leadTasksTabProvider(sessionId).notifier)
      .showList(side: LeadTasksSide.decisions, takeFocus: true);
  _showTab(context, ref);
}

void _showTab(BuildContext context, WidgetRef ref) {
  // The phone's needs-you sheet covers the page the tab is on.
  Navigator.maybeOf(context)?.popUntil((route) => route.isFirst);
  // A navigation to this chat asks for the transcript; drained after this, it
  // would swipe the phone back off the tab.
  ref.read(pendingAgentPageProvider.notifier).set(null);
  revealWorkspaceView(ref, WorkspaceView.tasks);
}

/// Brings the chat back into view from the Tasks tab, which covers it on a
/// phone and in an expanded desktop panel.
void showLeadChat(WidgetRef ref) => requestAgentPage(ref.container);
