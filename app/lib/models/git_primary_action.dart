import 'package:flutter/foundation.dart' show immutable;

import 'git_status_index.dart';
import 'git_sync_state.dart';

enum GitPrimaryKind { commitBlocked, commit, commitAll, publish, pull, push }

/// The one action the Git tab's split button leads with.
@immutable
class GitPrimaryAction {
  const GitPrimaryAction({
    required this.kind,
    required this.label,
    required this.enabled,
    this.count,
  });

  final GitPrimaryKind kind;
  final int? count;
  final String label;
  final bool enabled;

  bool get commits =>
      kind == GitPrimaryKind.commit || kind == GitPrimaryKind.commitAll;

  @override
  bool operator ==(Object other) =>
      other is GitPrimaryAction &&
      other.kind == kind &&
      other.count == count &&
      other.label == label &&
      other.enabled == enabled;

  @override
  int get hashCode => Object.hash(kind, count, label, enabled);
}

String? _busyLabel(
  GitSyncState sync,
  bool committing,
  GitSyncOp? syncing,
) {
  if (committing) return 'Committing…';
  return switch (syncing) {
    GitSyncOp.push => sync.hasUpstream ? 'Pushing…' : 'Publishing…',
    GitSyncOp.pull => 'Pulling…',
    null => null,
  };
}

/// Precedence: a conflict blocks everything, then local changes, then what the
/// branch owes the remote. Null means there is nothing to offer.
GitPrimaryAction? resolveGitPrimaryAction({
  required GitStatusIndex counts,
  required GitSyncState sync,
  required bool committing,
  required GitSyncOp? syncing,
}) {
  final busy = committing || syncing != null;
  final busyLabel = _busyLabel(sync, committing, syncing);

  GitPrimaryAction make(GitPrimaryKind kind, String label, [int? count]) =>
      GitPrimaryAction(
        kind: kind,
        count: count,
        label: busyLabel ?? label,
        enabled: !busy,
      );

  if (counts.conflictPaths.isNotEmpty) {
    return GitPrimaryAction(
      kind: GitPrimaryKind.commitBlocked,
      label: busyLabel ?? 'Commit',
      enabled: false,
    );
  }
  if (counts.hasChanges) {
    final staged = counts.staged.changedCount;
    if (staged > 0) {
      return make(GitPrimaryKind.commit, 'Commit $staged', staged);
    }
    final all = counts.unstaged.changedCount;
    return make(GitPrimaryKind.commitAll, 'Commit all $all', all);
  }
  if (!sync.hasUpstream && sync.canPublish) {
    return make(GitPrimaryKind.publish, 'Publish branch');
  }
  if (sync.hasUpstream && sync.behind > 0) {
    return make(GitPrimaryKind.pull, 'Pull ${sync.behind}', sync.behind);
  }
  if (sync.hasUpstream && sync.ahead > 0) {
    return make(GitPrimaryKind.push, 'Push ${sync.ahead}', sync.ahead);
  }
  if (busy) {
    final kind = committing
        ? GitPrimaryKind.commit
        : (syncing == GitSyncOp.pull
              ? GitPrimaryKind.pull
              : GitPrimaryKind.push);
    return GitPrimaryAction(kind: kind, label: busyLabel!, enabled: false);
  }
  return null;
}

/// The header's ahead arrow duplicates the primary when that is already Push.
bool gitHeaderShowsAhead(GitSyncState sync, GitPrimaryAction? primary) =>
    sync.hasUpstream &&
    sync.ahead > 0 &&
    primary?.kind != GitPrimaryKind.push;

/// Git rejects a push from a branch that is behind its upstream.
bool gitHeaderPushEnabled(GitSyncState sync, {required bool busy}) =>
    !busy && sync.behind == 0;

enum GitMenuCommand { push, pull, commitAndPush, stageAll, publish }

@immutable
class GitMenuOption {
  const GitMenuOption({
    required this.command,
    required this.label,
    required this.enabled,
    this.disabledReason,
  });

  final GitMenuCommand command;
  final String label;
  final bool enabled;
  final String? disabledReason;
}

/// Always all five, in a fixed order, so the menu does not shuffle under the
/// pointer as state changes.
List<GitMenuOption> resolveGitMenu({
  required GitStatusIndex counts,
  required GitSyncState sync,
  required bool committing,
  required GitSyncOp? syncing,
}) {
  final busy = committing || syncing != null;
  final primary = resolveGitPrimaryAction(
    counts: counts,
    sync: sync,
    committing: committing,
    syncing: syncing,
  );
  const busyReason = 'Another git action is running';

  GitMenuOption option(
    GitMenuCommand command,
    String label,
    bool enabled,
    String? Function() reason, {
    bool gateOnBusy = true,
    bool gateOnCommitting = false,
  }) {
    if ((gateOnBusy && busy) || (gateOnCommitting && committing)) {
      return GitMenuOption(
        command: command,
        label: label,
        enabled: false,
        disabledReason: busyReason,
      );
    }
    return GitMenuOption(
      command: command,
      label: label,
      enabled: enabled,
      disabledReason: enabled ? null : reason(),
    );
  }

  final hasBranch = sync.branch != null;
  final commitKind =
      primary != null &&
      (primary.kind == GitPrimaryKind.commit ||
          primary.kind == GitPrimaryKind.commitAll);

  return [
    option(
      GitMenuCommand.push,
      'Push',
      sync.hasUpstream && sync.ahead > 0 && sync.behind == 0,
      () {
        if (!hasBranch) return 'Not on a branch';
        if (!sync.hasUpstream) return 'Publish the branch first';
        if (sync.behind > 0) return 'Pull first';
        return 'Nothing to push';
      },
    ),
    option(GitMenuCommand.pull, 'Pull', sync.hasUpstream && sync.behind > 0, () {
      if (!hasBranch) return 'Not on a branch';
      if (!sync.hasUpstream) return 'Publish the branch first';
      return 'Nothing to pull';
    }),
    option(
      GitMenuCommand.commitAndPush,
      'Commit and push',
      commitKind &&
          (sync.hasUpstream || sync.canPublish) &&
          sync.behind == 0,
      () {
        if (counts.conflictPaths.isNotEmpty) return 'Resolve conflicts first';
        if (!counts.hasChanges) return 'Nothing to commit';
        if (!hasBranch) return 'Not on a branch';
        if (!sync.hasRemote) return 'No remote to push to';
        return 'Pull first';
      },
    ),
    option(
      GitMenuCommand.stageAll,
      'Stage all',
      counts.unstaged.unstagedPaths.isNotEmpty,
      () => 'Nothing to stage',
      gateOnBusy: false,
      // A concurrent stage of the same set is indistinguishable from
      // commitPaths' own stage-result, so Stage all waits out a commit.
      gateOnCommitting: true,
    ),
    option(GitMenuCommand.publish, 'Publish branch', sync.canPublish, () {
      if (sync.hasUpstream) return 'Already published';
      if (!sync.hasRemote) return 'No remote';
      return 'Not on a branch';
    }),
  ];
}
