part of 'git_panel.dart';

/// Staged Changes' one bulk action, Unstage All. Never destructive: the
/// working tree keeps every edit, so it asks nothing first.
class _StagedGroupHeader extends StatelessWidget {
  const _StagedGroupHeader({
    required this.staged,
    required this.fileService,
    required this.expanded,
    required this.onToggle,
  });

  final GitStatusIndex staged;
  final FileService fileService;
  final bool expanded;
  final VoidCallback onToggle;

  @override
  Widget build(BuildContext context) {
    return GitSectionHeader(
      label: 'Staged changes',
      count: '${staged.changedCount}',
      expanded: expanded,
      onToggle: onToggle,
      actions: [
        GitIconAction(
          icon: CarbonIcons.subtract,
          label: 'Unstage all changes',
          onPressed: () =>
              fileService.unstageFiles(staged.byPath.keys.toList()),
        ),
      ],
    );
  }
}

/// Changes' bulk actions, in VS Code's order and vocabulary: Discard All,
/// then Stage All.
///
/// Only Discard All is ever disabled: a group of nothing but conflicts has
/// nothing safe to discard, and is exactly where Stage All is the way out.
/// Stage All is disabled only while a commit runs: its own stage-result is
/// matched by file set, so a second stage of that set would be mistaken for it.
class _UnstagedGroupHeader extends StatelessWidget {
  const _UnstagedGroupHeader({
    required this.unstaged,
    required this.fileService,
    required this.expanded,
    required this.onToggle,
  });

  /// This group's half of the status — its paths are what both actions take.
  final GitStatusIndex unstaged;
  final FileService fileService;
  final bool expanded;
  final VoidCallback onToggle;

  /// Working-tree changes only, as VS Code's Discard All in this group does:
  /// the bridge restores each path from the index, so whatever is staged
  /// survives, and an untracked file is deleted.
  Future<void> _discardAll(BuildContext context) async {
    final paths = unstaged.revertablePaths;
    if (paths.isEmpty) return;
    final count = paths.length;
    final confirmed = await showCarbonConfirm(
      context,
      title: 'Discard all changes',
      body:
          'Discard the unstaged changes in $count file${count == 1 ? '' : 's'}? '
          'New files are deleted; staged changes are kept. '
          'This cannot be undone.',
      confirmLabel: 'Discard all',
      danger: true,
    );
    if (confirmed) fileService.discard(paths);
  }

  @override
  Widget build(BuildContext context) {
    return GitSectionHeader(
      label: 'Changes',
      count: '${unstaged.changedCount}',
      expanded: expanded,
      onToggle: onToggle,
      actions: [
        GitIconAction(
          icon: CarbonIcons.undo,
          label: 'Discard all changes',
          onPressed: unstaged.revertablePaths.isEmpty
              ? null
              : () => detached(
                  'GitPanel',
                  'discard all confirm',
                  () => _discardAll(context),
                ),
        ),
        GitIconAction(
          icon: CarbonIcons.add,
          label: 'Stage all changes',
          onPressed: fileService.currentState.git.committing
              ? null
              : () => detached(
                  'GitPanel',
                  'stage all confirm',
                  () => _stageAllWithConfirm(context, unstaged, fileService),
                ),
        ),
      ],
    );
  }
}

/// Stage All, with the question VS Code asks before the same thing: an
/// unresolved conflict is staged only on the user's word, because staging IS
/// the resolution and a later `git reset` gives back a plain modified file
/// rather than the unmerged stages. Cancelling stages NOTHING — the pressed
/// action was "stage all of it", and quietly staging most of it instead is a
/// different action nobody asked for.
///
/// A conflict with no markers left is not asked about, the same split VS
/// Code makes: the everyday "I fixed them all, now stage" stays one tap.
Future<void> _stageAllWithConfirm(
  BuildContext context,
  GitStatusIndex unstaged,
  FileService fileService,
) async {
  final paths = unstaged.unstagedPaths;
  if (paths.isEmpty) return;
  final unresolved = unstaged.unresolvedConflictPaths;
  if (unresolved.isNotEmpty) {
    final confirmed = await showCarbonConfirm(
      context,
      title: 'Stage merge conflicts',
      body: unresolved.length == 1
          ? 'Stage all changes? "${unresolved.first}" is still an unresolved '
                'merge conflict — staging it marks it resolved, and git will '
                'commit whatever the file holds now.'
          : 'Stage all changes? ${unresolved.length} of them are still '
                'unresolved merge conflicts — staging one marks it resolved, '
                'and git will commit whatever the file holds now.',
      confirmLabel: 'Stage all',
    );
    if (!confirmed) return;
  }
  fileService.stageFiles(paths);
}

/// The History section's header — its fold, and Collapse all for commits
/// expanded in the list. No bulk "expand all": expanding a commit fetches its
/// file list, so expanding every loaded commit at once would fire one request
/// per row for a list the user hasn't scrolled to yet.
class _GitHistorySectionHeader extends StatelessWidget {
  const _GitHistorySectionHeader({
    required this.fileService,
    required this.history,
    required this.collapsed,
    required this.onToggleCollapsed,
  });

  final FileService fileService;
  final GitHistoryState history;

  /// Whether the WHOLE section is folded shut — see
  /// [GitPaneState.historyCollapsed]. Distinct from
  /// [GitHistoryState.expandedShas], which folds individual commits within an
  /// already-visible list — "Collapse all" below acts on that, not on this.
  final bool collapsed;

  /// Null where History already has the whole column to itself (the compact
  /// tab, or no working-tree changes there): folding it would hand the space
  /// to nothing.
  final VoidCallback? onToggleCollapsed;

  @override
  Widget build(BuildContext context) {
    return GitSectionHeader(
      label: 'History',
      expanded: !collapsed,
      onToggle: onToggleCollapsed,
      actions: [
        if (!collapsed && history.expandedShas.isNotEmpty)
          GitIconAction(
            icon: CarbonIcons.collapseAll,
            label: 'Collapse all',
            onPressed: fileService.collapseAllHistory,
          ),
      ],
    );
  }
}
