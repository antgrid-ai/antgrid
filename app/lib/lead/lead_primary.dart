import 'package:carbon_flutter/carbon_flutter.dart' show CarbonButtonKind;

import '../models/lead_open_cards.dart' show leadPinnedCardCount;
import '../models/lead_state.dart';
import 'lead_ui_api.dart' show leadNeedsYouFolded;

/// What holds the Lead chat's one primary button. Carbon allows one per
/// screen, and several cards can wait for the user at once.
enum LeadPrimaryHolder {
  /// The pinned needs-you stack, which shows one card at a time.
  pinned,

  /// The waiting chat card nearest the composer.
  chatCard,

  /// The composer's Send key.
  composer,
}

LeadPrimaryHolder leadPrimaryHolder(
  LeadStateModel state, {
  required bool pinnedShown,
}) {
  if (pinnedShown) return LeadPrimaryHolder.pinned;
  return _chatCardWaits(state)
      ? LeadPrimaryHolder.chatCard
      : LeadPrimaryHolder.composer;
}

/// Whether the needs-you cards are on screen with the chat. The phone keeps
/// them in a modal sheet, which has a primary of its own.
bool leadPinnedShown(
  LeadStateModel state,
  Set<String> foldedIds, {
  required bool phone,
}) =>
    !phone &&
    leadPinnedCardCount(state) > 0 &&
    !leadNeedsYouFolded(foldedIds, state);

bool _chatCardWaits(LeadStateModel s) =>
    s.tasks.any(leadDraftWaits) ||
    s.todos.plans.any(leadPlanWaits) ||
    s.todos.changeSets.any((c) => leadNextUpOffer(s, c) != null) ||
    s.needsYou.any((n) => leadCancelConfirmTask(s, n) != null);

bool leadDraftWaits(LeadTaskModel task) =>
    task.state == LeadTaskState.draft && task.draft != null;

bool leadPlanWaits(LeadPlanHeaderModel plan) => switch (plan.status) {
  LeadPlanStatus.waiting || LeadPlanStatus.unknown => true,
  LeadPlanStatus.confirmed || LeadPlanStatus.replaced => false,
};

/// The item [set] offers to start next; null when it offers none.
LeadTodoItemModel? leadNextUpOffer(LeadStateModel s, LeadChangeSetModel set) {
  final id = set.nextUpTaskId;
  if (set.nextUp != LeadNextUp.offered || id == null) return null;
  return s.todoById(id);
}

typedef LeadChangeCard = ({
  List<LeadChangeLine> lines,
  LeadTodoItemModel? offer,
  bool nextStarted,
});

/// What a change set's card draws; null when it would draw nothing.
LeadChangeCard? leadChangeCard(LeadStateModel s, LeadChangeSetModel set) {
  final lines = [
    for (final l in set.changes)
      if (_changeShown(l.kind)) l,
  ];
  final offer = leadNextUpOffer(s, set);
  final nextStarted =
      set.nextUp == LeadNextUp.started && set.nextUpTaskId != null;
  if (lines.isEmpty && offer == null && !nextStarted) return null;
  return (lines: lines, offer: offer, nextStarted: nextStarted);
}

bool _changeShown(LeadChangeKind kind) => switch (kind) {
  LeadChangeKind.ready ||
  LeadChangeKind.moved ||
  LeadChangeKind.suggested ||
  LeadChangeKind.started ||
  LeadChangeKind.scopeProposed ||
  LeadChangeKind.splitProposed ||
  LeadChangeKind.mergeProposed ||
  LeadChangeKind.dropProposed => true,
  _ => false,
};

/// What a line of a change set's card still asks of the user.
enum LeadChangeAsk { suggestion, needsOk }

LeadChangeAsk? leadChangeAsk(LeadStateModel s, LeadChangeLine l) {
  final item = s.todoById(l.taskId);
  if (item == null) return null;
  return switch (l.kind) {
    LeadChangeKind.suggested when item.suggested => LeadChangeAsk.suggestion,
    LeadChangeKind.scopeProposed ||
    LeadChangeKind.splitProposed ||
    LeadChangeKind.mergeProposed ||
    LeadChangeKind.dropProposed when item.needsOkReason != null =>
      LeadChangeAsk.needsOk,
    _ => null,
  };
}

/// Whether [card] still offers the user something to decide.
bool leadChangeCardNeedsUser(LeadStateModel s, LeadChangeCard card) =>
    card.offer != null || card.lines.any((l) => leadChangeAsk(s, l) != null);

/// The task whose cancel [n] asks about in the chat; null for any other row.
LeadTaskModel? leadCancelConfirmTask(LeadStateModel s, LeadNeedsYouModel n) {
  final id = n.taskId;
  if (n.kind != LeadNeedsYouKind.cancelConfirm || id == null) return null;
  return s.taskById(id);
}

/// [kind] as drawn by a card or key that does or does not hold the primary.
/// The steps go together: a secondary may not stand without a primary.
CarbonButtonKind leadButtonKind(
  CarbonButtonKind kind, {
  required bool holdsPrimary,
}) => holdsPrimary
    ? kind
    : switch (kind) {
        CarbonButtonKind.primary => CarbonButtonKind.tertiary,
        CarbonButtonKind.secondary => CarbonButtonKind.ghost,
        CarbonButtonKind.danger => CarbonButtonKind.dangerTertiary,
        _ => kind,
      };
