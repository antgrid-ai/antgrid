import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/lead_tasks_view.dart';

/// The two sides of the workspace's Tasks tab.
enum LeadTasksSide { tasks, decisions }

/// What one Lead chat's Tasks tab shows.
///
/// Held outside the widget because the chat, a notification and the sidebar
/// all steer the tab, and because it has to be where the user left it after a
/// visit to another session.
class LeadTasksTabState {
  const LeadTasksTabState({
    this.side = LeadTasksSide.tasks,
    this.taskId,
    this.fileId,
    this.jumpTo,
    this.takeFocus = false,
  });

  final LeadTasksSide side;

  /// The task open over the list, or null while the list shows.
  final String? taskId;

  /// The changed file of [taskId] whose diff shows over the task's page.
  final String? fileId;

  /// A group to unfold and scroll to, once.
  final LeadTaskGroup? jumpTo;

  /// The tab was asked for from outside it, so keyboard focus moves in, once.
  final bool takeFocus;

  @override
  bool operator ==(Object other) =>
      other is LeadTasksTabState &&
      other.side == side &&
      other.taskId == taskId &&
      other.fileId == fileId &&
      other.jumpTo == jumpTo &&
      other.takeFocus == takeFocus;

  @override
  int get hashCode => Object.hash(side, taskId, fileId, jumpTo, takeFocus);
}

class LeadTasksTabController extends Notifier<LeadTasksTabState> {
  @override
  LeadTasksTabState build() => const LeadTasksTabState();

  /// Shows the list on [side], closing any open task.
  void showList({
    LeadTasksSide side = LeadTasksSide.tasks,
    LeadTaskGroup? jumpTo,
    bool takeFocus = false,
  }) => state = LeadTasksTabState(
    side: side,
    jumpTo: jumpTo,
    takeFocus: takeFocus,
  );

  /// Opens a task over the list; [closeTask] returns to the same side of it.
  void openTask(String taskId, {bool takeFocus = false}) =>
      state = LeadTasksTabState(
        side: state.side,
        taskId: taskId,
        takeFocus: takeFocus,
      );

  void closeTask() => state = LeadTasksTabState(side: state.side);

  /// Shows one file of the open task's changes; [closeFile] returns to the task.
  void openFile(String fileId) {
    final taskId = state.taskId;
    if (taskId == null) return;
    state = LeadTasksTabState(side: state.side, taskId: taskId, fileId: fileId);
  }

  void closeFile() =>
      state = LeadTasksTabState(side: state.side, taskId: state.taskId);

  /// Drops the one-time requests once the tab has acted on them.
  void consume() => state = LeadTasksTabState(
    side: state.side,
    taskId: state.taskId,
    fileId: state.fileId,
  );
}

/// The Tasks tab of the Lead chat with this session id.
final leadTasksTabProvider =
    NotifierProvider.family<LeadTasksTabController, LeadTasksTabState, String>(
      (_) => LeadTasksTabController(),
    );
