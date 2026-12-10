part of 'git_panel.dart';

/// The History section's scrollable commit list, in its own [Expanded] slot
/// under [_GitHistorySectionHeader]. Each commit can expand in place to a
/// file list (more than one at once — see [GitHistoryState]); the list itself
/// paginates via [FileService.loadMoreHistory] as the user scrolls near its
/// end, the same "ask for more before you hit the wall" margin a fling can
/// cover in one frame.
class _HistoryList extends StatefulWidget {
  const _HistoryList({required this.git, required this.fileService});

  final GitPaneState git;
  final FileService fileService;

  @override
  State<_HistoryList> createState() => _HistoryListState();
}

class _HistoryListState extends State<_HistoryList> {
  final _scrollController = ScrollController();

  @override
  void initState() {
    super.initState();
    _scrollController.addListener(_onScroll);
  }

  @override
  void dispose() {
    _scrollController.removeListener(_onScroll);
    _scrollController.dispose();
    super.dispose();
  }

  void _onScroll() {
    if (!_scrollController.hasClients) return;
    final position = _scrollController.position;
    if (position.pixels >= position.maxScrollExtent - 400) {
      widget.fileService.loadMoreHistory();
    }
  }

  @override
  Widget build(BuildContext context) {
    final history = widget.git.history;
    if (history.initialLoad && history.commits.isEmpty) {
      return const Center(child: CarbonLoading(size: CarbonLoadingSize.small, message: 'Loading history…'));
    }
    if (history.error != null && history.commits.isEmpty) {
      return CarbonEmptyState(
        heading: 'Could not load history',
        body: history.error,
        error: true,
        action: CarbonButton(
          label: 'Retry',
          kind: CarbonButtonKind.tertiary,
          onPressed: widget.fileService.loadHistory,
        ),
      );
    }
    if (history.commits.isEmpty) {
      return const CarbonEmptyState(
        heading: 'No commits yet',
        icon: CarbonIcons.commit,
      );
    }

    return CarbonPullToRefresh(
      onRefresh: () async {
        widget.fileService.loadHistory();
        await Future.delayed(const Duration(milliseconds: 500));
      },
      child: CustomScrollView(
        controller: _scrollController,
        slivers: [
          CarbonContainedListSliver(
            label: null,
            variant: CarbonContainedListVariant.disclosed,
            itemCount: history.commits.length,
            itemBuilder: (context, index) {
              final commit = history.commits[index];
              final expanded = history.expandedShas.contains(commit.sha);
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  _CommitHeaderRow(
                    commit: commit,
                    expanded: expanded,
                    onTap: () =>
                        widget.fileService.toggleCommitExpanded(commit.sha),
                  ),
                  if (expanded)
                    _CommitFilesSection(
                      sha: commit.sha,
                      files: history.filesBySha[commit.sha],
                      loading: history.filesLoadingShas.contains(commit.sha),
                      error: history.filesErrorBySha[commit.sha],
                      openPath: widget.git.diffCommitSha == commit.sha
                          ? widget.git.diffPath
                          : null,
                      fileService: widget.fileService,
                    ),
                ],
              );
            },
          ),
          SliverToBoxAdapter(
            child: _HistoryFooter(
              history: history,
              fileService: widget.fileService,
            ),
          ),
        ],
      ),
    );
  }
}

/// The trailing row of the history list: a spinner while the next page loads,
/// a retry affordance if it failed, "No more commits" once [hasMore] is
/// false, or nothing while there's more to scroll to but nothing is loading
/// yet.
class _HistoryFooter extends StatelessWidget {
  const _HistoryFooter({required this.history, required this.fileService});

  final GitHistoryState history;
  final FileService fileService;

  @override
  Widget build(BuildContext context) {
    final theme = CarbonTheme.of(context);
    if (history.loadingMore) {
      return const Padding(
        padding: EdgeInsets.all(CarbonSpacing.spacing05),
        child: Center(
          child: CarbonInlineLoading(status: CarbonInlineLoadingStatus.active),
        ),
      );
    }
    if (history.error != null) {
      return Padding(
        padding: const EdgeInsets.all(CarbonSpacing.spacing04),
        child: CarbonInlineLoading(
          status: CarbonInlineLoadingStatus.error,
          description: history.error,
          onRetry: fileService.loadMoreHistory,
        ),
      );
    }
    if (!history.hasMore) {
      return Padding(
        padding: const EdgeInsets.all(CarbonSpacing.spacing05),
        child: Center(
          child: Text(
            'No more commits',
            style: theme.typography.helper.copyWith(
              color: theme.colors.textSecondary,
            ),
          ),
        ),
      );
    }
    return const SizedBox.shrink();
  }
}

/// One commit's row: a disclosure chevron, its subject, and the
/// author/date/sha meta line. Tapping anywhere on the row toggles the file
/// list beneath it; long-pressing (or right-clicking) opens a copy-SHA menu —
/// the touch replacement for a desktop row's spare icon buttons, which a
/// phone-width row has no room for.
class _CommitHeaderRow extends StatelessWidget {
  const _CommitHeaderRow({
    required this.commit,
    required this.expanded,
    required this.onTap,
  });

  final GitLogEntry commit;
  final bool expanded;
  final VoidCallback onTap;

  Future<void> _copy(BuildContext context, String text) async {
    if (!context.mounted) return;
    await copyTextWithToast(
      context,
      text,
      copied: 'Copied to clipboard',
      failed: 'Could not copy the SHA.',
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = CarbonTheme.of(context);
    final colors = theme.colors;
    final type = theme.typography;
    final when = DateTime.tryParse(commit.authorDate);
    final subject = Text(
      commit.subject,
      maxLines: 2,
      overflow: TextOverflow.ellipsis,
      style: type.body.copyWith(color: colors.textPrimary),
    );
    final meta = type.helper.copyWith(color: colors.textSecondary);
    final row = CarbonContainedListRow(
      title: commit.subject,
      onPressed: onTap,
      leading: CarbonIcon(
        expanded ? CarbonIcons.chevronDown : CarbonIcons.chevronRight,
        color: colors.iconSecondary,
      ),
      content: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // A commit subject clips at 2 lines; the tooltip is the only way to
          // read the rest of a longer one, matching VS Code's history hover.
          theme.isTouch
              ? subject
              : CarbonTooltip(message: commit.subject, child: subject),
          Row(
            children: [
              // Author and time share one Expanded, not a Flexible beside a
              // Spacer: two flex children split the free space evenly, the
              // author leaves its half unused, and the sha landed mid-row at a
              // spot set by the author's name length rather than at the edge.
              Expanded(
                child: Row(
                  children: [
                    Flexible(
                      child: Text(
                        commit.authorName,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: meta,
                      ),
                    ),
                    const SizedBox(width: CarbonSpacing.spacing03),
                    if (when != null)
                      // A tooltip's own long-press timer would cancel the
                      // pointer before the row's copy-SHA menu opens.
                      theme.isTouch
                          ? Text(relativeTime(when), style: meta)
                          : CarbonTooltip(
                              message: absoluteTime(when),
                              child: Text(relativeTime(when), style: meta),
                            ),
                  ],
                ),
              ),
              const SizedBox(width: CarbonSpacing.spacing03),
              Text(
                commit.shortSha,
                style: type.code.copyWith(color: colors.textSecondary),
              ),
            ],
          ),
        ],
      ),
    );
    return CarbonContextMenu(
      entries: [
        CarbonMenuGroup(
          label: commit.shortSha,
          children: [
            CarbonMenuItem(
              label: 'Copy full SHA',
              icon: const CarbonIcon(CarbonIcons.copy),
              // A void callback discards the future it starts — see
              // util/detached.dart.
              onPressed: () => detached(
                'GitPanel',
                'copy full sha',
                () => _copy(context, commit.sha),
              ),
            ),
            CarbonMenuItem(
              label: 'Copy short SHA',
              icon: const CarbonIcon(CarbonIcons.copy),
              onPressed: () => detached(
                'GitPanel',
                'copy short sha',
                () => _copy(context, commit.shortSha),
              ),
            ),
          ],
        ),
      ],
      child: row,
    );
  }
}

/// One expanded commit's file list — loading, an error with retry, an empty
/// result (a commit with no diff, e.g. an empty merge), or the files
/// themselves. Indented under the commit row it belongs to.
class _CommitFilesSection extends StatelessWidget {
  const _CommitFilesSection({
    required this.sha,
    required this.files,
    required this.loading,
    required this.error,
    required this.openPath,
    required this.fileService,
  });

  final String sha;
  final List<GitCommitFileEntry>? files;
  final bool loading;
  final String? error;
  final String? openPath;
  final FileService fileService;

  @override
  Widget build(BuildContext context) {
    final theme = CarbonTheme.of(context);
    const inset = EdgeInsets.symmetric(
      horizontal: CarbonSpacing.spacing05,
      vertical: CarbonSpacing.spacing03,
    );
    if (loading) {
      return const Padding(
        padding: inset,
        child: CarbonInlineLoading(status: CarbonInlineLoadingStatus.active),
      );
    }
    if (error != null) {
      return Padding(
        padding: inset,
        child: CarbonInlineLoading(
          status: CarbonInlineLoadingStatus.error,
          description: error,
          onRetry: () => fileService.retryCommitFiles(sha),
        ),
      );
    }
    final entries = files ?? const <GitCommitFileEntry>[];
    if (entries.isEmpty) {
      return Padding(
        padding: inset,
        child: Text(
          'No file changes',
          style: theme.typography.helper.copyWith(
            color: theme.colors.textSecondary,
          ),
        ),
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final file in entries)
          _CommitFileRow(
            sha: sha,
            file: file,
            selected: file.path == openPath,
            onTap: () => fileService.requestCommitDiff(sha, file.path),
          ),
      ],
    );
  }
}

/// One file within an expanded commit — status letter, path, and a diff stat.
/// Tapping it opens that file's diff for this specific commit.
class _CommitFileRow extends StatelessWidget {
  const _CommitFileRow({
    required this.sha,
    required this.file,
    required this.selected,
    required this.onTap,
  });

  final String sha;
  final GitCommitFileEntry file;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = CarbonTheme.of(context);
    final colors = theme.colors;
    final type = theme.typography;
    final oldPath = file.oldPath;
    final (:name, :folder) = gitPathParts(file.path);
    // Name first, as the Changes list shows it: deep paths share their
    // leading folders, so cutting the end hid the one part that differs.
    final path = GitPathTitle(
      name: name,
      folder: folder,
      deleted: file.status == 'D',
    );
    return Padding(
      // Indented under the commit's own chevron so the file list reads as
      // nested content.
      padding: const EdgeInsets.only(left: CarbonSpacing.spacing05),
      child: CarbonContainedListRow(
        title: file.path,
        selected: selected,
        onPressed: onTap,
        leading: SizedBox(
          width: theme.iconSize,
          child: Text(
            file.status,
            textAlign: TextAlign.center,
            style: type.code.copyWith(
              color: gitStatusColor(colors, file.status),
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
        content: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  // A long path clips to the row's width with no way to read
                  // the rest of it — the hover tooltip is what VS Code's own
                  // changed-files list shows in exactly this spot.
                  theme.isTouch
                      ? path
                      : CarbonTooltip(message: file.path, child: path),
                  if (oldPath != null)
                    Text(
                      oldPath,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: type.helper.copyWith(color: colors.textSecondary),
                    ),
                ],
              ),
            ),
            if (file.additions > 0 || file.deletions > 0) ...[
              const SizedBox(width: CarbonSpacing.spacing03),
              CarbonDiffStat(
                additions: file.additions,
                deletions: file.deletions,
              ),
            ],
          ],
        ),
      ),
    );
  }
}
