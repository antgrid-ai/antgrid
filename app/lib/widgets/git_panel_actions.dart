part of 'git_panel.dart';

/// The top row of the column: which branch this is, the ahead count when it is
/// not already the primary action, and Refresh.
class _GitHeader extends StatelessWidget {
  const _GitHeader({
    required this.panel,
    required this.counts,
    required this.git,
  });

  final _PanelContext panel;
  final GitStatusIndex counts;
  final GitPaneState git;

  FileService get _fileService => panel.fileService;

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
    final theme = CarbonTheme.of(context);
    final colors = theme.colors;
    final sync = git.sync;
    final branch = sync.branch;
    final primary = resolveGitPrimaryAction(
      counts: counts,
      sync: sync,
      committing: git.committing,
      syncing: git.syncing,
    );
    Widget? ahead;
    if (gitHeaderShowsAhead(sync, primary)) {
      final label =
          '${sync.ahead} commit${sync.ahead == 1 ? '' : 's'} not pushed';
      // A count, not a control: pushing is the split button's job, and a
      // second push target here would bypass its busy and behind gating.
      final count = Semantics(
        label: label,
        excludeSemantics: true,
        child: Padding(
          padding: const EdgeInsets.symmetric(
            horizontal: CarbonSpacing.spacing03,
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              CarbonIcon(CarbonIcons.arrowUp, color: colors.iconSecondary),
              const SizedBox(width: CarbonSpacing.spacing02),
              Text(
                '${sync.ahead}',
                style: theme.typography.code.copyWith(
                  color: colors.textSecondary,
                ),
              ),
            ],
          ),
        ),
      );
      ahead = theme.isTouch
          ? count
          : CarbonTooltip(
              message: label,
              excludeFromSemantics: true,
              child: count,
            );
    }
    return ConstrainedBox(
      constraints: BoxConstraints(minHeight: theme.minTarget),
      child: Padding(
        padding: const EdgeInsetsDirectional.only(
          start: CarbonSpacing.spacing05,
          end: CarbonSpacing.spacing02,
        ),
        child: Row(
          children: [
            CarbonIcon(CarbonIcons.branch, color: colors.iconSecondary),
            const SizedBox(width: CarbonSpacing.spacing03),
            Expanded(
              child: branch == null
                  ? const SizedBox.shrink()
                  : Align(
                      alignment: AlignmentDirectional.centerStart,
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
            ),
            ?ahead,
            GitIconAction(
              icon: CarbonIcons.renew,
              label: 'Refresh',
              onPressed: _refresh,
            ),
          ],
        ),
      ),
    );
  }
}

/// The commit box and the one split button that acts on it.
///
/// A conflict notice sits above the box, not down in the tree: a conflict is
/// why Commit is dead, and a user who cannot see one without scrolling reads
/// that button as broken.
class _GitComposer extends StatelessWidget {
  const _GitComposer({
    required this.panel,
    required this.counts,
    required this.git,
    this.showMessage = true,
    this.onNeedMessage,
  });

  final _PanelContext panel;
  final GitStatusIndex counts;
  final GitPaneState git;

  /// False on the phone's History tab, where the dock is the button alone.
  final bool showMessage;

  /// Where an empty-message commit sends the user when the box is not on
  /// screen; defaults to focusing it.
  final VoidCallback? onNeedMessage;

  FileService get _fileService => panel.fileService;

  GitPrimaryAction get _primary => resolveGitPrimaryAction(
    counts: counts,
    sync: git.sync,
    committing: git.committing,
    syncing: git.syncing,
  );

  void _activatePrimary(BuildContext context) {
    final primary = _primary;
    if (!primary.enabled) return;
    switch (primary.kind) {
      case GitPrimaryKind.commit:
      case GitPrimaryKind.commitAll:
        _commitFlow(context, thenPush: false);
      case GitPrimaryKind.publish:
      case GitPrimaryKind.push:
        _fileService.push();
      case GitPrimaryKind.pull:
        _fileService.pull();
      case GitPrimaryKind.commitBlocked:
        break;
    }
  }

  void _runMenu(BuildContext context, GitMenuCommand command) {
    switch (command) {
      case GitMenuCommand.push:
      case GitMenuCommand.publish:
        _fileService.push();
      case GitMenuCommand.pull:
        _fileService.pull();
      case GitMenuCommand.stageAll:
        detached(
          'GitPanel',
          'stage all confirm',
          () => _stageAllWithConfirm(context, counts.unstaged, _fileService),
        );
      case GitMenuCommand.commitAndPush:
        _commitFlow(context, thenPush: true);
    }
  }

  void _commitFlow(BuildContext context, {required bool thenPush}) {
    detached(
      'GitPanel',
      'commit',
      () => _runCommitFlow(context, thenPush: thenPush),
    );
  }

  /// What gets committed is staging's call when anything is staged — the VS
  /// Code contract. With nothing staged, everything unstaged is swept in, after
  /// one question when that would add files git is not tracking yet. An empty
  /// message sends the user to the box rather than letting git refuse it after
  /// the fact.
  Future<void> _runCommitFlow(
    BuildContext context, {
    required bool thenPush,
  }) async {
    final message = panel.draft.text.trim();
    if (message.isEmpty) {
      (onNeedMessage ?? panel.draftFocus.requestFocus)();
      return;
    }
    final bool ok;
    if (counts.staged.changedCount > 0) {
      ok = await panel.runCommit(_fileService.commit, message);
    } else {
      var paths = counts.unstaged.unstagedPaths.toSet().toList();
      final untracked = counts.unstaged.untrackedEntries;
      if (untracked.isNotEmpty) {
        final untrackedPaths = untracked.map((e) => e.path).toSet();
        final choice = await confirmIncludeNewFiles(
          context,
          untracked: untracked,
          hasEdits: paths.length > untrackedPaths.length,
        );
        if (choice == null || !context.mounted) return;
        if (choice == GitNewFilesChoice.editsOnly) {
          paths = [
            for (final p in paths)
              if (!untrackedPaths.contains(p)) p,
          ];
        }
      }
      // An agent may have removed a file while the dialog was open, and
      // `git add` on a path that no longer exists fails the whole stage.
      final current = _fileService.currentState.gitStatus.unstaged.unstagedPaths
          .toSet();
      paths = [
        for (final p in paths)
          if (current.contains(p)) p,
      ];
      if (paths.isEmpty) return;
      ok = await panel.runCommit(
        (m) => _fileService.commitPaths(paths, m),
        message,
      );
    }
    // No context.mounted check: the composer can unmount mid-commit (a diff
    // opening, a layout change) and push() needs no context.
    if (thenPush && ok) _fileService.push();
  }

  @override
  Widget build(BuildContext context) {
    final theme = CarbonTheme.of(context);
    final primary = _primary;
    final busy = git.committing || git.syncing != null;
    final conflicts = counts.conflictPaths.length;
    final menu = resolveGitMenu(
      counts: counts,
      sync: git.sync,
      committing: git.committing,
      syncing: git.syncing,
    );
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: CarbonSpacing.spacing04),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          if (showMessage && conflicts > 0) ...[
            _ConflictNotice(count: conflicts),
            const SizedBox(height: CarbonSpacing.spacing03),
          ],
          if (showMessage && counts.hasChanges) ...[
            _CommitMessageField(
              panel: panel,
              onSubmit: () {
                final p = _primary;
                if (p.commits && p.enabled) {
                  _activatePrimary(context);
                }
              },
            ),
            const SizedBox(height: CarbonSpacing.spacing03),
          ],
          CarbonSplitButton(
            expand: true,
            label: primary.label,
            // An empty slot while busy so kinds without a count still show the
            // spinner beside the label instead of over it.
            trailingLabel: primary.trailingLabel ?? (busy ? '' : null),
            busy: busy,
            // Non-null while busy: the button swallows presses itself, and a
            // null handler would grey it out and drop its focus.
            onPressed: primary.enabled || busy
                ? () => _activatePrimary(context)
                : null,
            entries: [
              for (final option in menu)
                CarbonMenuItem(
                  label: option.label,
                  onPressed: option.enabled
                      ? () => _runMenu(context, option.command)
                      : null,
                  disabledReason: option.disabledReason,
                ),
            ],
            menuTriggerLabel: 'More git actions',
            menuLabel: 'Git actions',
            size: theme.isTouch
                ? CarbonButtonSize.large
                : CarbonButtonSize.medium,
          ),
          const SizedBox(height: CarbonSpacing.spacing03),
        ],
      ),
    );
  }
}

/// The inline commit box. Multi-line, so Enter is a newline and Ctrl/⌘+Enter
/// commits — the binding every SCM commit box shares.
class _CommitMessageField extends StatelessWidget {
  const _CommitMessageField({required this.panel, required this.onSubmit});

  final _PanelContext panel;
  final VoidCallback onSubmit;

  @override
  Widget build(BuildContext context) {
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.enter, control: true):
            onSubmit,
        const SingleActivator(LogicalKeyboardKey.enter, meta: true): onSubmit,
      },
      child: CarbonTextInput(
        controller: panel.draft,
        focusNode: panel.draftFocus,
        variant: CarbonTextInputVariant.multiline,
        placeholder: 'Message',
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
            'Resolve to commit',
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
