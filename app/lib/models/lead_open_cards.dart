import 'lead_state.dart';

/// Cards waiting on the user. Mirrors the bridge's own count so a sidebar
/// number and the status bar agree: a row held for the Lead is the Lead's to
/// read first and is not counted, and an approval that a needs-you row
/// already mirrors is counted once.
int leadOpenCardCount(LeadStateModel state) {
  var count = 0;
  final mirrored = <String>{};
  for (final n in state.needsYou) {
    if (n.resolvedAt != null || n.waitsOn == LeadWaitsOn.lead) continue;
    count++;
    final approvalId = n.approvalId;
    if (approvalId != null) mirrored.add(approvalId);
  }
  for (final a in state.approvals) {
    if (a.state == LeadApprovalState.open && !mirrored.contains(a.id)) count++;
  }
  return count;
}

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
