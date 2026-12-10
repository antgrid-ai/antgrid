part of 'git_panel.dart';

/// The top of the column: which branch this is and where it stands against
/// its remote, the commit box, and the row that acts on both — Commit, and
/// Publish or Pull/Push beside it.
///
/// The commit box and Commit only appear while something is changed; the
/// remote action stays whenever there is a remote to act on, so a clean tree
/// still offers the push it is usually waiting for.
class _GitBranchBar extends StatelessWidget {
  const _GitBranchBar({
    required this.panel,
    required this.counts,
    required this.git,
  });

  final _PanelContext panel;
  final GitStatusIndex counts;
  final GitPaneState git;

  FileService get _fileService => panel.fileService;

  bool get _commitBlocked => counts.conflictPaths.isNotEmpty;

  bool get _canCommit =>
      !_commitBlocked &&
      counts.stagedCount > 0 &&
      !git.committing &&
      git.syncing == null;

  /// What gets committed is decided by staging, never re-asked here — the VS
  /// Code contract. An empty message sends the user to the box rather than
  /// letting git refuse it after the fact.
  void _commit() {
    if (!_canCommit) return;
    final message = panel.draft.text.trim();
    if (message.isEmpty) {
      panel.draftFocus.requestFocus();
      return;
    }
    panel.onCommit(message);
  }

  /// Re-pulls everything the panel shows: the file tree (which, server-side,
  /// forces a fresh git-status read alongside it — see the bridge's
  /// `file:tree:root:request` handler), the ahead/behind sync counts, and
  /// the commit log. One button for all three: from here they read as one
  /// picture of the repository, not three independently-stale ones.
  void _refresh() {
    _fileService.requestFullTree();
    _fileService.refreshSyncState();
    _fileService.loadHistory();
  }

  @override
  Widget build(BuildContext context) {
    final sync = git.sync;
    final syncBusy = git.syncing != null;
    // A commit and a push both move the same branch; neither may start while
    // the other runs.
    final busy = syncBusy || git.committing;
    // Reading order: the primary action is last, which is also what lands it
    // on top when the set stacks in a narrow pane.
    final actions = <Widget>[
      // A branch that has never been pushed has nothing to pull and no counts
      // to show — one action, named for what it does, matching VS Code.
      if (sync.canPublish)
        CarbonButton(
          label: syncBusy ? 'Publishing…' : 'Publish branch',
          kind: CarbonButtonKind.secondary,
          icon: const CarbonIcon(CarbonIcons.upload),
          busy: syncBusy,
          onPressed: busy ? null : _fileService.push,
        )
      else if (sync.hasUpstream) ...[
        _syncButton(
          label: 'Pull',
          icon: CarbonIcons.arrowDown,
          count: sync.behind,
          running: git.syncing == GitSyncOp.pull,
          onPressed: (busy || !sync.canPull) ? null : _fileService.pull,
        ),
        _syncButton(
          label: 'Push',
          icon: CarbonIcons.arrowUp,
          count: sync.ahead,
          running: git.syncing == GitSyncOp.push,
          onPressed: (busy || !sync.canPush) ? null : _fileService.push,
        ),
      ],
      if (counts.hasChanges) _commitButton(),
    ];

    return Padding(
      padding: const EdgeInsets.all(CarbonSpacing.spacing04),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _BranchLine(sync: sync, onRefresh: _refresh),
          if (counts.hasChanges) ...[
            const SizedBox(height: CarbonSpacing.spacing03),
            _CommitMessageField(panel: panel, onCommit: _commit),
          ],
          // Above the button it explains, not down in the tree: a conflict is
          // why Commit is dead, and a user who cannot see one without
          // scrolling reads that button as broken.
          if (_commitBlocked) ...[
            const SizedBox(height: CarbonSpacing.spacing03),
            _ConflictNotice(count: counts.conflictPaths.length),
          ],
          if (actions.isNotEmpty) ...[
            const SizedBox(height: CarbonSpacing.spacing03),
            CarbonButtonSet(
              alignment: CarbonButtonSetAlignment.fill,
              children: actions,
            ),
          ],
        ],
      ),
    );
  }

  /// Pull or Push. Both stay mounted whenever the branch tracks an upstream,
  /// even when one of them has nothing to do — a control that vanishes the
  /// moment its count reaches zero moves its neighbour under a finger already
  /// travelling toward it.
  ///
  /// The counts are as fresh as the last fetch (see [GitSyncState]), which is
  /// what Pull is for. Nothing here probes the network on its own.
  Widget _syncButton({
    required String label,
    required CarbonIcons icon,
    required int count,
    required bool running,
    required VoidCallback? onPressed,
  }) {
    return CarbonTooltip(
      message: count > 0
          ? '$label $count commit${count == 1 ? '' : 's'}'
          : label,
      child: CarbonButton(
        label: count > 0 ? '$label $count' : label,
        kind: CarbonButtonKind.secondary,
        icon: CarbonIcon(icon),
        busy: running,
        onPressed: onPressed,
        focusableWhenDisabled: true,
      ),
    );
  }

  /// Commit, refused while anything is unmerged and while nothing is staged.
  ///
  /// Git refuses an unmerged commit anyway, but only after the message has
  /// been written. Disabling here moves the refusal to before the typing, and
  /// the conflict notice above is what keeps a dead button from reading as a
  /// broken one.
  Widget _commitButton() {
    final button = CarbonButton(
      label: git.committing
          ? 'Committing…'
          : counts.stagedCount == 0
          ? 'Commit'
          : 'Commit (${counts.stagedCount})',
      icon: const CarbonIcon(CarbonIcons.commit),
      busy: git.committing,
      onPressed: _canCommit ? _commit : null,
      focusableWhenDisabled: true,
    );
    final String? why;
    if (_commitBlocked) {
      why = counts.conflictPaths.length == 1
          ? 'Resolve the merge conflict before committing'
          : 'Resolve ${counts.conflictPaths.length} merge conflicts before '
                'committing';
    } else if (counts.stagedCount == 0) {
      why = 'Stage changes to commit them';
    } else {
      why = null;
    }
    if (why == null) return button;
    return CarbonTooltip(message: why, child: button);
  }
}

/// Branch name, where it stands against the remote, and Refresh.
class _BranchLine extends StatelessWidget {
  const _BranchLine({required this.sync, required this.onRefresh});

  final GitSyncState sync;
  final VoidCallback onRefresh;

  @override
  Widget build(BuildContext context) {
    final theme = CarbonTheme.of(context);
    final colors = theme.colors;
    final branch = sync.branch;
    final remote = sync.remote;
    // Null branch is both "not reported yet" and "detached"; neither is a
    // branch that could be published, so no status is claimed for it.
    final Widget? status;
    if (branch == null) {
      status = null;
    } else if (!sync.hasUpstream) {
      status = CarbonTooltip(
        message: sync.hasRemote
            ? 'Not published to the remote yet'
            : 'This repository has no remote',
        child: const CarbonTag(label: 'Local only', size: CarbonTagSize.small),
      );
    } else if (remote != null && remote.isNotEmpty) {
      status = CarbonTooltip(
        message: 'Tracking ${sync.remoteRefLabel ?? remote}',
        child: Text(
          '→ $remote',
          maxLines: 1,
          softWrap: false,
          overflow: TextOverflow.ellipsis,
          style: theme.typography.code.copyWith(color: colors.textSecondary),
        ),
      );
    } else {
      status = null;
    }
    return Row(
      children: [
        CarbonIcon(CarbonIcons.branch, color: colors.iconSecondary),
        const SizedBox(width: CarbonSpacing.spacing03),
        Expanded(
          child: Row(
            children: [
              if (branch != null)
                Flexible(
                  // The branch keeps most of a narrow row; the remote it
                  // tracks gives way first.
                  flex: 2,
                  child: CarbonTooltip(
                    message: branch,
                    child: Text(
                      branch,
                      maxLines: 1,
                      softWrap: false,
                      overflow: TextOverflow.ellipsis,
                      style: theme.typography.code.copyWith(
                        color: colors.textPrimary,
                      ),
                    ),
                  ),
                ),
              if (status != null) ...[
                const SizedBox(width: CarbonSpacing.spacing03),
                Flexible(child: status),
              ],
            ],
          ),
        ),
        GitIconAction(
          icon: CarbonIcons.renew,
          label: 'Refresh',
          onPressed: onRefresh,
        ),
      ],
    );
  }
}

/// The inline commit box. Multi-line, so Enter is a newline and Ctrl/⌘+Enter
/// commits — the binding every SCM commit box shares.
class _CommitMessageField extends StatelessWidget {
  const _CommitMessageField({required this.panel, required this.onCommit});

  final _PanelContext panel;
  final VoidCallback onCommit;

  @override
  Widget build(BuildContext context) {
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.enter, control: true):
            onCommit,
        const SingleActivator(LogicalKeyboardKey.enter, meta: true): onCommit,
      },
      child: CarbonTextInput(
        controller: panel.draft,
        focusNode: panel.draftFocus,
        variant: CarbonTextInputVariant.multiline,
        placeholder: 'Commit message',
        semanticLabel: 'Commit message',
        minLines: 2,
        maxLines: 6,
        keyboardType: TextInputType.multiline,
        textInputAction: TextInputAction.newline,
      ),
    );
  }
}

class _ConflictNotice extends StatelessWidget {
  const _ConflictNotice({required this.count});

  final int count;

  @override
  Widget build(BuildContext context) {
    final theme = CarbonTheme.of(context);
    return Row(
      children: [
        CarbonTag(
          label: count == 1 ? '1 conflict' : '$count conflicts',
          color: CarbonTagColor.red,
          size: CarbonTagSize.small,
        ),
        const SizedBox(width: CarbonSpacing.spacing03),
        Expanded(
          child: Text(
            'Resolve before committing',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: theme.typography.helper.copyWith(
              color: theme.colors.textSecondary,
            ),
          ),
        ),
      ],
    );
  }
}
