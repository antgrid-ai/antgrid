import '../models/git_sync_state.dart';
import '../models/lead_state.dart';
import 'lead_strings.dart';
import 'lead_ui_api.dart' show LeadBaseGit;

enum LeadDonePushKind { none, local, push, publish, pushed }

/// What the Done card offers for a merge.
///
/// A merge only counts as pushed when the checked-out branch IS the base and
/// is level with its upstream; a merge made while another branch is checked
/// out says nothing about the base's remote state, so it stays "local".
({LeadDonePushKind kind, bool busy, String? busyLabel}) leadDonePush({
  required LeadIntegrationModel? integration,
  required String base,
  required LeadBaseGit? git,
}) {
  if (integration?.state != 'merged') {
    return (kind: LeadDonePushKind.none, busy: false, busyLabel: null);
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

  return (kind: kind(git), busy: busy, busyLabel: label);
}
