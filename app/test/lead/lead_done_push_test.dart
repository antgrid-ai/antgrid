import 'package:antgrid/lead/lead_done_push.dart';
import 'package:antgrid/lead/lead_strings.dart';
import 'package:antgrid/lead/lead_ui_api.dart';
import 'package:antgrid/models/git_sync_state.dart';
import 'package:antgrid/models/lead_state.dart';
import 'package:flutter_test/flutter_test.dart';

const _merged = LeadIntegrationModel(state: 'merged');

LeadBaseGit _git({
  String? branch = 'development',
  int ahead = 0,
  int behind = 0,
  bool hasUpstream = true,
  bool hasRemote = true,
  GitSyncOp? syncing,
  bool committing = false,
}) => (
  sync: GitSyncState(
    branch: branch,
    ahead: ahead,
    behind: behind,
    hasUpstream: hasUpstream,
    hasRemote: hasRemote,
  ),
  syncing: syncing,
  committing: committing,
);

LeadDonePushKind _kind(LeadIntegrationModel? i, LeadBaseGit? g) =>
    leadDonePush(integration: i, base: 'development', git: g).kind;

void main() {
  test('nothing to offer until a merge happened', () {
    expect(_kind(null, _git()), LeadDonePushKind.none);
    expect(
      _kind(const LeadIntegrationModel(state: 'running'), _git()),
      LeadDonePushKind.none,
    );
  });

  test('without git state, or on another branch, the merge is local', () {
    expect(_kind(_merged, null), LeadDonePushKind.local);
    expect(
      _kind(_merged, _git(branch: 'feature', ahead: 2)),
      LeadDonePushKind.local,
    );
  });

  test('push, publish, pushed and diverged', () {
    expect(_kind(_merged, _git(ahead: 2)), LeadDonePushKind.push);
    expect(_kind(_merged, _git(ahead: 2, behind: 1)), LeadDonePushKind.local);
    expect(_kind(_merged, _git(hasUpstream: false)), LeadDonePushKind.publish);
    expect(_kind(_merged, _git()), LeadDonePushKind.pushed);
  });

  test('a push in flight is busy and named by what it does', () {
    final push = leadDonePush(
      integration: _merged,
      base: 'development',
      git: _git(ahead: 1, syncing: GitSyncOp.push),
    );
    expect(push.busy, isTrue);
    expect(push.busyLabel, kLeadPushing);
    final publish = leadDonePush(
      integration: _merged,
      base: 'development',
      git: _git(hasUpstream: false, syncing: GitSyncOp.push),
    );
    expect(publish.busyLabel, kLeadPublishing);
  });

  test('a pull or a commit is busy without a push label', () {
    final pull = leadDonePush(
      integration: _merged,
      base: 'development',
      git: _git(ahead: 1, syncing: GitSyncOp.pull),
    );
    expect(pull.busy, isTrue);
    expect(pull.busyLabel, isNull);
    expect(
      leadDonePush(
        integration: _merged,
        base: 'development',
        git: _git(committing: true),
      ).busy,
      isTrue,
    );
  });

  test('a merge into a landing branch names the branch and offers no push', () {
    final landing = LeadLandingModel.fromJson({
      'id': 'l1',
      'branch': 'landing/one',
      'from': 'development',
      'state': 'open',
      'remote': null,
      'taskIds': ['t1'],
      'landedCount': 1,
    })!;
    final r = leadDonePush(
      integration: _merged,
      base: 'development',
      git: _git(ahead: 2),
      landingId: 'l1',
      landings: [landing],
    );
    expect(r.kind, LeadDonePushKind.landing);
    expect(r.landedBranch, 'landing/one');
    expect(r.busy, isFalse);
  });

  test('a landing that left the frame is named by the task base', () {
    final r = leadDonePush(
      integration: _merged,
      base: 'landing/one',
      git: _git(ahead: 2),
      landingId: 'gone',
    );
    expect(r.kind, LeadDonePushKind.landing);
    expect(r.landedBranch, 'landing/one');
  });

  test('a landing with no branch name to show falls back to the base rule', () {
    final r = leadDonePush(
      integration: _merged,
      base: '',
      git: null,
      landingId: 'gone',
    );
    expect(r.kind, LeadDonePushKind.local);
    expect(r.landedBranch, isNull);
  });

  test('an unmerged task with a landing offers nothing', () {
    final r = leadDonePush(
      integration: const LeadIntegrationModel(state: 'running'),
      base: 'development',
      git: _git(),
      landingId: 'l1',
    );
    expect(r.kind, LeadDonePushKind.none);
  });
}
