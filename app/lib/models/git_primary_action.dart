import 'package:flutter/foundation.dart' show immutable;

import 'git_status_index.dart';
import 'git_sync_state.dart';

/// [commitBlocked] is also the idle state: a disabled `Commit` that holds the
/// button's place when there is nothing to do.
enum GitPrimaryKind { commitBlocked, commit, commitAll, publish, pull, push }

/// The one action the Git tab's split button leads with.
@immutable
class GitPrimaryAction {
  const GitPrimaryAction({
    required this.kind,
    required this.label,
    required this.enabled,
    this.count,
    this.busy = false,
  });

  final GitPrimaryKind kind;

  /// Drawn in the button's trailing slot, not folded into [label]. Null when
  /// there is nothing to count, and while a busy label is showing.
  final int? count;
  final String label;
  final bool enabled;

  /// Whether a commit or sync is running, so the label is a busy one.
  final bool busy;

  /// An empty slot while busy, so kinds without a count still show the button's
  /// spinner beside the label instead of over it.
  String? get trailingLabel => count?.toString() ?? (busy ? '' : null);

  bool get commits =>
      kind == GitPrimaryKind.commit || kind == GitPrimaryKind.commitAll;

  @override
  bool operator ==(Object other) =>
      other is GitPrimaryAction &&
      other.kind == kind &&
      other.count == count &&
      other.label == label &&
      other.enabled == enabled &&
      other.busy == busy;

  @override
  int get hashCode => Object.hash(kind, count, label, enabled, busy);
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
/// branch owes the remote. With nothing to do the result is a disabled
/// `Commit`, so the split button keeps its place and its menu stays reachable.
GitPrimaryAction resolveGitPrimaryAction({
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
        label: busyLabel ?? label,
        count: busyLabel == null ? count : null,
        enabled: !busy,
        busy: busy,
      );

  if (counts.conflictPaths.isNotEmpty) {
    return GitPrimaryAction(
      kind: GitPrimaryKind.commitBlocked,
      label: busyLabel ?? 'Commit',
      enabled: false,
      busy: busy,
    );
  }
  if (counts.hasChanges) {
    final staged = counts.staged.changedCount;
    if (staged > 0) {
      return make(GitPrimaryKind.commit, 'Commit', staged);
    }
    final all = counts.unstaged.changedCount;
    return make(GitPrimaryKind.commitAll, 'Commit all', all);
  }
  if (!sync.hasUpstream && sync.canPublish) {
    return make(GitPrimaryKind.publish, 'Publish branch');
  }
  if (sync.hasUpstream && sync.behind > 0) {
    return make(GitPrimaryKind.pull, 'Pull', sync.behind);
  }
  if (sync.hasUpstream && sync.ahead > 0) {
    return make(GitPrimaryKind.push, 'Push', sync.ahead);
  }
  if (busy) {
    final kind = committing
        ? GitPrimaryKind.commit
        : (syncing == GitSyncOp.pull
              ? GitPrimaryKind.pull
              : GitPrimaryKind.push);
    return GitPrimaryAction(
      kind: kind,
      label: busyLabel!,
      enabled: false,
      busy: true,
    );
  }
  return const GitPrimaryAction(
    kind: GitPrimaryKind.commitBlocked,
    label: 'Commit',
    enabled: false,
  );
}

/// The header's ahead arrow duplicates the primary when that is already Push.
bool gitHeaderShowsAhead(GitSyncState sync, GitPrimaryAction primary) =>
    sync.hasUpstream &&
    sync.ahead > 0 &&
    primary.kind != GitPrimaryKind.push;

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
  const busyReason = 'Another git action is running';

  GitMenuOption option(
    GitMenuCommand command,
    String label,
    bool enabled,
    String? Function() reason, {
    bool? blocked,
  }) {
    if (blocked ?? busy) {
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
  // Mirrors the primary action's commit kinds, which no busy state changes.
  final commitKind = counts.conflictPaths.isEmpty && counts.hasChanges;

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
    option(GitMenuCommand.pull, 'Pull', sync.hasUpstream, () {
      if (!hasBranch) return 'Not on a branch';
      return 'Publish the branch first';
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
      // A concurrent stage of the same set is indistinguishable from
      // commitPaths' own stage-result, so Stage all waits out a commit.
      // Unlike the others it is not gated on a sync.
      blocked: committing,
    ),
    option(GitMenuCommand.publish, 'Publish branch', sync.canPublish, () {
      if (sync.hasUpstream) return 'Already published';
      if (!sync.hasRemote) return 'No remote';
      return 'Not on a branch';
    }),
  ];
}
