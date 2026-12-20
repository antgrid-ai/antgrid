import 'package:flutter/foundation.dart';

import 'lead_state.dart';

/// What kind of card the user has not answered yet.
enum LeadOpenCardKind {
  /// A worker's or the Lead's request to run a command.
  approval,

  /// A question an agent put to the user.
  workerQuestion,

  /// A question the Lead asked the user.
  leadQuestion,

  /// Any other row that needs the user's decision (a stopped worker, a goal
  /// marked done without proof, a held cleanup, a cancel to confirm, ...).
  needsYou,
}

/// What a card holds up, so a line can say it without guessing.
enum LeadHolds {
  /// A named goal of the card's task.
  goal,

  /// The task as a whole, no single goal.
  task,

  /// The Lead itself: the card belongs to no task.
  lead,
}

/// One card that waits on the user.
@immutable
class LeadOpenCard {
  const LeadOpenCard({
    required this.kind,
    this.needsYouKind,
    this.needsYouId,
    this.approvalId,
    this.taskId,
    this.workerId,
    required this.since,
    this.prompt,
    required this.holds,
    this.goalTitle,
  });

  final LeadOpenCardKind kind;

  /// Set when the card is a needs-you row, including the ones that mirror an
  /// approval or carry a question.
  final LeadNeedsYouKind? needsYouKind;
  final String? needsYouId;
  final String? approvalId;

  /// Null for a card about the Lead itself.
  final String? taskId;
  final String? workerId;
  final int since;

  /// The agent's or the Lead's own words, as they should be read; null when the
  /// card has none and the strings supply wording for its kind.
  final String? prompt;
  final LeadHolds holds;

  /// Set when [holds] is [LeadHolds.goal].
  final String? goalTitle;

  /// Stable across state frames for the same card, so a tap can name it and a
  /// widget can match it later. An approval mirrored by a needs-you row is one
  /// card and keeps the approval's key.
  String get key => approvalId != null
      ? 'approval:$approvalId'
      : 'needs_you:${needsYouId ?? '$taskId:$since'}';
}

/// The open cards of one task, or of the Lead itself when [taskId] is null.
@immutable
class LeadOpenCardGroup {
  const LeadOpenCardGroup({
    required this.taskId,
    required this.title,
    required this.cards,
  });

  final String? taskId;

  /// The task's title; empty for the Lead's own group.
  final String title;

  /// Newest first.
  final List<LeadOpenCard> cards;

  int get count => cards.length;
}

/// Every card the user has not answered, grouped by task. Mirrors the bridge's
/// own count so a sidebar number and this list agree: a row held for the Lead
/// is the Lead's to read first and is not listed, and an approval that a
/// needs-you row already mirrors is listed once.
///
/// Groups are ordered by their newest card, newest first; the Lead's own group
/// takes part in that order like any task.
List<LeadOpenCardGroup> leadOpenCards(LeadStateModel state) {
  final tasks = {for (final t in state.tasks) t.id: t};
  final mirrored = {
    for (final n in state.needsYou)
      if (n.resolvedAt == null &&
          n.waitsOn != LeadWaitsOn.lead &&
          n.approvalId != null)
        n.approvalId!,
  };
  final cards = <LeadOpenCard>[];

  ({LeadHolds holds, String? goalTitle}) holdsOf(
    String? taskId,
    String? goalId,
  ) {
    if (taskId == null) return (holds: LeadHolds.lead, goalTitle: null);
    final task = tasks[taskId];
    if (goalId != null && task != null) {
      for (final g in task.goals) {
        if (g.id == goalId) return (holds: LeadHolds.goal, goalTitle: g.title);
      }
    }
    return (holds: LeadHolds.task, goalTitle: null);
  }

  LeadApprovalModel? approval(String? id) {
    if (id == null) return null;
    for (final a in state.approvals) {
      if (a.id == id) return a;
    }
    return null;
  }

  for (final n in state.needsYou) {
    if (n.resolvedAt != null || n.waitsOn == LeadWaitsOn.lead) continue;
    final a = n.kind == LeadNeedsYouKind.approval
        ? approval(n.approvalId)
        : null;
    final h = holdsOf(n.taskId, n.goalId ?? a?.goalId);
    final String? prompt;
    final LeadOpenCardKind kind;
    switch (n.kind) {
      case LeadNeedsYouKind.approval:
        kind = LeadOpenCardKind.approval;
        prompt = null;
      case LeadNeedsYouKind.workerQuestion:
        kind = LeadOpenCardKind.workerQuestion;
        prompt = _clean(n.plain?.prompt) ?? _clean(n.question?.prompt);
      case LeadNeedsYouKind.leadQuestion:
        kind = LeadOpenCardKind.leadQuestion;
        final questions = n.ask?.questions ?? const <LeadLeadQuestionItem>[];
        prompt = questions.isEmpty ? null : _clean(questions.first.text);
      default:
        kind = LeadOpenCardKind.needsYou;
        prompt = null;
    }
    cards.add(
      LeadOpenCard(
        kind: kind,
        needsYouKind: n.kind,
        needsYouId: n.id,
        approvalId: n.approvalId,
        taskId: n.taskId,
        workerId: n.workerId ?? a?.workerId,
        since: n.since,
        prompt: prompt,
        holds: h.holds,
        goalTitle: h.goalTitle,
      ),
    );
  }

  for (final a in state.approvals) {
    if (a.state != LeadApprovalState.open || mirrored.contains(a.id)) continue;
    final h = holdsOf(a.taskId, a.goalId);
    cards.add(
      LeadOpenCard(
        kind: LeadOpenCardKind.approval,
        approvalId: a.id,
        taskId: a.taskId,
        workerId: a.workerId,
        since: a.createdAt,
        prompt: null,
        holds: h.holds,
        goalTitle: h.goalTitle,
      ),
    );
  }

  final byTask = <String?, List<LeadOpenCard>>{};
  for (final c in cards) {
    byTask.putIfAbsent(c.taskId, () => []).add(c);
  }
  final groups = [
    for (final e in byTask.entries)
      LeadOpenCardGroup(
        taskId: e.key,
        title: e.key == null ? '' : (tasks[e.key]?.title ?? ''),
        cards: e.value..sort((a, b) => b.since.compareTo(a.since)),
      ),
  ]..sort((a, b) => b.cards.first.since.compareTo(a.cards.first.since));
  return groups;
}

/// Total cards waiting on the user, across every group.
int leadOpenCardCount(List<LeadOpenCardGroup> groups) =>
    groups.fold(0, (n, g) => n + g.count);

/// An approval the pinned stack can show: an orphaned worker approval has no
/// task to render it against.
bool leadApprovalPinned(LeadStateModel state, LeadApprovalModel a) =>
    a.state == LeadApprovalState.open &&
    (a.kind == LeadApprovalKind.leadPrompt ||
        state.tasks.any((t) => t.id == a.taskId));

/// A needs-you row the pinned stack shows as a card of its own. An approval
/// row is shown through its approval, and a cancel confirmation is a chat row.
bool leadNeedsYouPinned(LeadNeedsYouModel n) =>
    n.resolvedAt == null &&
    n.kind != LeadNeedsYouKind.approval &&
    n.kind != LeadNeedsYouKind.cancelConfirm &&
    n.kind != LeadNeedsYouKind.unknown;

/// The pinned stack's card count. Not [leadOpenCardCount]: that mirrors the
/// bridge's count, which includes rows the stack cannot show and leaves out
/// rows held for the Lead. A control that opens the stack must use this one,
/// or it can open an empty stack or leave a full one unreachable.
int leadPinnedCardCount(LeadStateModel state) =>
    state.approvals.where((a) => leadApprovalPinned(state, a)).length +
    state.needsYou.where(leadNeedsYouPinned).length;

String? _clean(String? text) {
  final t = text?.replaceAll(RegExp(r'\s+'), ' ').trim();
  return t == null || t.isEmpty ? null : t;
}
