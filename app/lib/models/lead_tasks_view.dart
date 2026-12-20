import 'lead_open_cards.dart';
import 'lead_state.dart';

/// Where a task sits in the Tasks tab. Drafts and unknown states have no group:
/// a draft is a card in the chat, not work yet.
enum LeadTaskGroup { needsYou, working, waiting, closed }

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

/// The group a task belongs to, or null when it has none.
LeadTaskGroup? leadTaskGroupOf(LeadTaskModel t) => switch (t.state) {
  LeadTaskState.needsYou => LeadTaskGroup.needsYou,
  LeadTaskState.working ||
  LeadTaskState.inControl => LeadTaskGroup.working,
  LeadTaskState.queued || LeadTaskState.paused => LeadTaskGroup.waiting,
  LeadTaskState.done || LeadTaskState.cancelled => LeadTaskGroup.closed,
  LeadTaskState.draft || LeadTaskState.unknown => null,
};

/// Why [t] waits, or null when it is not a waiting task. There is deliberately
/// no idle or stuck reason: a running task is never second-guessed here.
LeadWaitReason? leadWaitReason(LeadStateModel s, LeadTaskModel t) {
  switch (t.state) {
    case LeadTaskState.paused:
      final on = t.waitingOnTaskId;
      final target = on == null ? null : s.taskById(on);
      if (target != null) return LeadWaitTask(target.id, target.title);
      final text = t.waitingOn;
      if (text != null && text.trim().isNotEmpty) return LeadWaitDeclared(text);
      return const LeadWaitPaused();
    case LeadTaskState.queued:
      // A dependency the frame no longer carries is closed, and only a done
      // task is ever closed out of the frame while others still wait on it.
      for (final id in t.afterTaskIds) {
        final dep = s.taskById(id);
        if (dep != null && dep.state != LeadTaskState.done) {
          return LeadWaitTask(dep.id, dep.title);
        }
      }
      final lead = s.lead;
      if (lead == null || lead.status != LeadRunStatus.running) {
        return const LeadWaitOrchestratorPaused();
      }
      return LeadWaitSlot(lead.slotsUsed, lead.concurrency);
    default:
      return null;
  }
}

/// The Tasks tab's grouping and the counts the status bar shows.
class LeadTasksView {
  const LeadTasksView({required this.groups, required this.needsYouCards});

  /// Every group is present, possibly empty. Each list is in task order; the
  /// closed one is newest-finished first.
  final Map<LeadTaskGroup, List<LeadTaskModel>> groups;

  /// Cards waiting on the user, by the pinned stack's own rule. Not the number
  /// of tasks in the needs-you group: one task can hold several cards.
  final int needsYouCards;

  int count(LeadTaskGroup g) => groups[g]?.length ?? 0;

  int get working => count(LeadTaskGroup.working);
  int get waiting => count(LeadTaskGroup.waiting);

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
  groups[LeadTaskGroup.closed]!.sort(
    (a, b) => (b.finishedAt ?? 0).compareTo(a.finishedAt ?? 0),
  );
  return LeadTasksView(
    groups: groups,
    needsYouCards: leadOpenCardCount(leadOpenCards(s)),
  );
}

/// The worker a task's "Open session" and "Open the diff" go to: a running one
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
