import '../models/git_sync_state.dart';
import '../models/lead_state.dart';
import 'lead_strings.dart';
import 'lead_ui_api.dart' show LeadBaseGit;

enum LeadDonePushKind { none, local, push, publish, pushed, landing }

typedef LeadDonePush = ({
  LeadDonePushKind kind,
  bool busy,
  String? busyLabel,
  String? landedBranch,
});

/// What the Done card offers for a merge.
///
/// A merge only counts as pushed when the checked-out branch IS the base and
/// is level with its upstream; a merge made while another branch is checked
/// out says nothing about the base's remote state, so it stays "local".
///
/// A merge into a landing branch has nothing to push from here: the branch
/// goes out with the landing's pull request, so the card names it instead. A
/// task's base IS its landing's branch, which names it when the landing has
/// left the frame.
LeadDonePush leadDonePush({
  required LeadIntegrationModel? integration,
  required String base,
  required LeadBaseGit? git,
  String? landingId,
  List<LeadLandingModel> landings = const [],
}) {
  if (integration?.state != 'merged') {
    return (
      kind: LeadDonePushKind.none,
      busy: false,
      busyLabel: null,
      landedBranch: null,
    );
  }
  if (landingId != null) {
    String? branch = base.isEmpty ? null : base;
    for (final l in landings) {
      if (l.id == landingId) branch = l.branch;
    }
    if (branch != null) {
      return (
        kind: LeadDonePushKind.landing,
        busy: false,
        busyLabel: null,
        landedBranch: branch,
      );
    }
  }
  final busy = git != null && (git.syncing != null || git.committing);
  final label = git != null && git.syncing == GitSyncOp.push
      ? (git.sync.hasUpstream ? kLeadPushing : kLeadPublishing)
      : null;
  LeadDonePushKind kind(LeadBaseGit? g) {
    if (g == null || g.sync.branch != base) return LeadDonePushKind.local;
    final sync = g.sync;
    if (sync.hasUpstream && sync.ahead == 0) return LeadDonePushKind.pushed;
    if (sync.hasUpstream && sync.ahead > 0 && sync.behind == 0) {
      return LeadDonePushKind.push;
    }
    if (!sync.hasUpstream && sync.canPublish) return LeadDonePushKind.publish;
    return LeadDonePushKind.local;
  }

  return (
    kind: kind(git),
    busy: busy,
    busyLabel: label,
    landedBranch: null,
  );
}
