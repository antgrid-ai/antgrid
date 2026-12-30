import 'lead_open_cards.dart';
import 'lead_state.dart';

/// The sections of the Tasks tab, in the order it lists them.
///
/// [upNext], [suggested] and [dropped] hold to-dos, which are not tasks yet and
/// come from the frame's to-do list. [closed] holds the frame's cancelled
/// tasks; the rest of that section comes from the done record.
enum LeadTaskGroup {
  needsYou,
  working,
  waiting,
  upNext,
  ready,
  research,
  suggested,
  closed,
  dropped,
}

/// Why a waiting task is not running, as a fact the row can state.
sealed class LeadWaitReason {
  const LeadWaitReason();
}

/// Every slot is taken.
final class LeadWaitSlot extends LeadWaitReason {
  const LeadWaitSlot(this.used, this.limit);
  final int used;
  final int limit;
}

/// Waits on another task: a queued task's unfinished dependency, or the task a
/// paused task was told to wait for.
final class LeadWaitTask extends LeadWaitReason {
  const LeadWaitTask(this.taskId, this.title);
  final String taskId;
  final String title;
}

/// Waits on a task that was cancelled or removed, so the wait cannot end by
/// itself. [title] is null when the frame no longer carries that task.
final class LeadWaitTaskGone extends LeadWaitReason {
  const LeadWaitTaskGone(this.title);
  final String? title;
}

/// The Lead's own words for why a paused task waits.
final class LeadWaitDeclared extends LeadWaitReason {
  const LeadWaitDeclared(this.text);
  final String text;
}

/// The orchestrator is not running, so nothing queued starts.
final class LeadWaitOrchestratorPaused extends LeadWaitReason {
  const LeadWaitOrchestratorPaused();
}

/// Paused with no reason declared.
final class LeadWaitPaused extends LeadWaitReason {
  const LeadWaitPaused();
}

/// The group a task belongs to, or null when it has none: a draft is a to-do,
/// listed from the to-do list, and an unknown state is not shown. A finished task the
/// user still has to answer something on is theirs to answer first.
LeadTaskGroup? leadTaskGroupOf(LeadTaskModel t) => switch (t.state) {
  LeadTaskState.needsYou => LeadTaskGroup.needsYou,
  LeadTaskState.working ||
  LeadTaskState.inControl => LeadTaskGroup.working,
  LeadTaskState.queued || LeadTaskState.paused => LeadTaskGroup.waiting,
  LeadTaskState.done when t.needsYouIds.isNotEmpty => LeadTaskGroup.needsYou,
  LeadTaskState.done =>
    t.isAnswered ? LeadTaskGroup.research : LeadTaskGroup.ready,
  LeadTaskState.cancelled => LeadTaskGroup.closed,
  LeadTaskState.draft || LeadTaskState.unknown => null,
};

/// Why [t] waits, or null when it is not a waiting task. There is deliberately
/// no idle or stuck reason: a running task is never second-guessed here.
LeadWaitReason? leadWaitReason(LeadStateModel s, LeadTaskModel t) {
  final gone = t.waitGone;
  switch (t.state) {
    // The bridge keeps cancelled and removed tasks that the frame leaves out,
    // so its word goes before anything worked out here.
    case LeadTaskState.paused || LeadTaskState.queued when gone != null:
      return LeadWaitTaskGone(gone.title);
    case LeadTaskState.paused:
      final on = t.waitingOnTaskId;
      final target = on == null ? null : _waitTarget(s, on);
      if (target != null) return target;
      final text = t.waitingOn;
      if (text != null && text.trim().isNotEmpty) return LeadWaitDeclared(text);
      return const LeadWaitPaused();
    case LeadTaskState.queued:
      LeadWaitTask? unfinished;
      var missing = false;
      for (final id in t.afterTaskIds) {
        if (s.taskById(id)?.state == LeadTaskState.done) continue;
        switch (_waitTarget(s, id)) {
          // Said before any unfinished one: that ends by itself, this does not.
          case final LeadWaitTaskGone gone:
            return gone;
          case final LeadWaitTask w:
            unfinished ??= w;
          default:
            missing = true;
        }
      }
      if (unfinished != null) return unfinished;
      final lead = s.lead;
      if (lead == null || lead.status != LeadRunStatus.running) {
        return const LeadWaitOrchestratorPaused();
      }
      // A task that left the frame was closed as done or as cancelled, and the
      // frame does not say which. The bridge starts a queued task the moment a
      // slot is free, so a free slot means that task was not done.
      if (missing && lead.slotsUsed < lead.concurrency) {
        return const LeadWaitTaskGone(null);
      }
      return LeadWaitSlot(lead.slotsUsed, lead.concurrency);
    default:
      return null;
  }
}

/// The wait on task [id] as far as the frame knows it; null when the frame
/// carries neither a task nor a to-do with that id.
LeadWaitReason? _waitTarget(LeadStateModel s, String id) {
  final task = s.taskById(id);
  if (task != null) {
    return task.state == LeadTaskState.cancelled
        ? LeadWaitTaskGone(task.title)
        : LeadWaitTask(task.id, task.title);
  }
  for (final i in s.todos.items) {
    if (i.id == id) return LeadWaitTask(i.id, i.title);
  }
  return null;
}

/// The Tasks tab's grouping and the counts the status bar shows.
class LeadTasksView {
  const LeadTasksView({
    required this.groups,
    required this.needsYouCards,
    required this.closedCount,
    required this.todos,
  });

  /// The tasks of every group, possibly none. Each list is in task order; the
  /// finished ones are newest-finished first. The to-do groups are always empty
  /// here: their rows are in [todos].
  final Map<LeadTaskGroup, List<LeadTaskModel>> groups;

  /// Cards waiting on the user, counted as the bridge counts them. Not the
  /// number of tasks in the needs-you group: one task can hold several cards.
  final int needsYouCards;

  /// How many rows "Done and cancelled" holds: the frame's cancelled tasks and
  /// every row of the bridge's record, loaded or not.
  final int closedCount;

  final LeadTodosModel todos;

  /// How many rows the tab lists under [g].
  int count(LeadTaskGroup g) => switch (g) {
    LeadTaskGroup.upNext => todos.upNext.length,
    LeadTaskGroup.suggested => todos.suggestions.length,
    LeadTaskGroup.dropped => todos.droppedCount + todos.leftOut.length,
    LeadTaskGroup.closed => closedCount,
    _ => groups[g]!.length,
  };

  int get working => count(LeadTaskGroup.working);
  int get waiting => count(LeadTaskGroup.waiting);

  /// Finished tasks the user has not marked done.
  int get toReview => count(LeadTaskGroup.ready);

  /// Tasks that ended in an answer. There is nothing to review in one.
  int get answered => count(LeadTaskGroup.research);

  /// Waiting work is open work but never needs the user, so it is not added to
  /// [needsYouCards].
  bool get hasOpenWork => needsYouCards + working + waiting > 0;
}

LeadTasksView leadTasksView(LeadStateModel s) {
  final groups = {
    for (final g in LeadTaskGroup.values) g: <LeadTaskModel>[],
  };
  final ordered = [...s.tasks]..sort((a, b) => a.order.compareTo(b.order));
  for (final t in ordered) {
    final g = leadTaskGroupOf(t);
    if (g != null) groups[g]!.add(t);
  }
  for (final g in [
    LeadTaskGroup.ready,
    LeadTaskGroup.research,
    LeadTaskGroup.closed,
  ]) {
    groups[g]!.sort((a, b) => (b.finishedAt ?? 0).compareTo(a.finishedAt ?? 0));
  }
  return LeadTasksView(
    groups: groups,
    needsYouCards: leadOpenCardCount(s),
    closedCount:
        groups[LeadTaskGroup.closed]!.length + (s.doneCount ?? 0),
    todos: s.todos,
  );
}

/// [rows] without any task the frame still carries. A page can land before the
/// frame that drops a task it lists, and one task must not show twice.
List<LeadDoneRecord> leadDoneRowsToShow(
  LeadStateModel s,
  List<LeadDoneRecord> rows,
) => [
  for (final r in rows)
    if (s.taskById(r.id) == null) r,
];

/// The question a finished task's page asks: the oldest one the orchestrator
/// still has open about it. Null when there is none.
LeadNeedsYouModel? leadTaskQuestion(LeadStateModel s, String taskId) {
  LeadNeedsYouModel? oldest;
  for (final n in s.needsYou) {
    final ask = n.ask;
    if (n.taskId != taskId ||
        n.kind != LeadNeedsYouKind.leadQuestion ||
        n.resolvedAt != null ||
        ask == null ||
        ask.withdrawnBy != null) {
      continue;
    }
    if (oldest == null || n.since < oldest.since) oldest = n;
  }
  return oldest;
}

/// The worker a task's "Open session" goes to: a running one
/// first, else the one the state lists last. Null when the task has none.
LeadWorkerModel? leadWorkerForTask(LeadStateModel s, String taskId) {
  LeadWorkerModel? pick;
  for (final w in s.workers) {
    if (w.taskId != taskId) continue;
    if (w.running) {
      pick = w;
    } else if (pick == null || !pick.running) {
      pick = w;
    }
  }
  return pick;
}
