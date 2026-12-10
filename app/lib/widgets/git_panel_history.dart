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

    final sync = widget.git.sync;
    final unpushed = sync.unpushed.toSet();
    return CarbonPullToRefresh(
      onRefresh: () async {
        widget.fileService.loadHistory();
        await Future.delayed(const Duration(milliseconds: 500));
      },
      child: CustomScrollView(
        controller: _scrollController,
        slivers: [
          SliverList.builder(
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
                    unpushed: unpushed.contains(commit.sha),
                    otherAuthor: !sync.isSelf(
                      commit.authorName,
                      commit.authorEmail,
                    ),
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
/// a retry affordance if it failed, or nothing otherwise.
class _HistoryFooter extends StatelessWidget {
  const _HistoryFooter({required this.history, required this.fileService});

  final GitHistoryState history;
  final FileService fileService;

  @override
  Widget build(BuildContext context) {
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
    return const SizedBox.shrink();
  }
}

/// One commit's row: a single line (unpushed dot, subject, author tag when
/// it is not you, age) that unwraps in place when tapped, revealing the sha
/// and date beneath the subject and the file list beneath the row.
/// Long-pressing (or right-clicking) opens a copy-SHA menu, the touch
/// replacement for a desktop row's spare icon buttons.
class _CommitHeaderRow extends StatefulWidget {
  const _CommitHeaderRow({
    required this.commit,
    required this.expanded,
    required this.unpushed,
    required this.otherAuthor,
    required this.onTap,
  });

  final GitLogEntry commit;
  final bool expanded;
  final bool unpushed;
  final bool otherAuthor;
  final VoidCallback onTap;

  @override
  State<_CommitHeaderRow> createState() => _CommitHeaderRowState();
}

class _CommitHeaderRowState extends State<_CommitHeaderRow> {
  bool _hovered = false;
  bool _pressed = false;

  void _set(VoidCallback change) {
    if (mounted) setState(change);
  }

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
    final commit = widget.commit;
    final theme = CarbonTheme.of(context);
    final colors = theme.colors;
    final type = theme.typography;
    final when = DateTime.tryParse(commit.authorDate);
    final age = when == null ? null : shortAge(when);
    final dot = theme.iconSize / 2;
    final subject = Text(
      commit.subject,
      maxLines: widget.expanded ? null : 1,
      overflow: widget.expanded ? TextOverflow.visible : TextOverflow.ellipsis,
      style: type.body.copyWith(color: colors.textPrimary),
    );
    final label = [
      commit.subject,
      if (widget.unpushed) 'not pushed',
      if (widget.otherAuthor) 'by ${commit.authorName}',
      if (when != null) relativeTime(when),
    ].join(', ');

    final target = CarbonInteraction(
      onPressed: widget.onTap,
      onPressedChange: (v) => _set(() => _pressed = v),
      button: true,
      expanded: widget.expanded,
      label: label,
      excludeChildSemantics: true,
      // Padding and minimum height live in the builder so the press target is
      // the whole row.
      builder: (context, state, _) => ConstrainedBox(
        constraints: BoxConstraints(minHeight: theme.minTarget),
        child: Padding(
          padding: const EdgeInsets.symmetric(
            horizontal: CarbonSpacing.spacing05,
            vertical: CarbonSpacing.spacing02,
          ),
          child: Align(
            alignment: AlignmentDirectional.centerStart,
            child: CarbonFocusRing(
              visible: state.focusVisible,
              child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                SizedBox(
                  width: dot,
                  child: widget.unpushed
                      ? CarbonStatusDot(color: colors.supportInfo, size: dot)
                      : null,
                ),
                const SizedBox(width: CarbonSpacing.spacing03),
                // A one-line subject clips; the tooltip is the way to read the
                // rest without expanding, matching VS Code's history hover.
                Expanded(
                  child: theme.isTouch || widget.expanded
                      ? subject
                      : CarbonTooltip(message: commit.subject, child: subject),
                ),
                if (widget.otherAuthor) ...[
                  const SizedBox(width: CarbonSpacing.spacing03),
                  Flexible(
                    child: CarbonTag(
                      label: commit.authorName,
                      size: CarbonTagSize.small,
                    ),
                  ),
                ],
                if (age != null) ...[
                  const SizedBox(width: CarbonSpacing.spacing03),
                  Text(
                    age,
                    style: type.helper.copyWith(color: colors.textHelper),
                  ),
                ],
              ],
            ),
            if (widget.expanded)
              Padding(
                padding: EdgeInsetsDirectional.only(
                  start: dot + CarbonSpacing.spacing03,
                ),
                child: Text.rich(
                  TextSpan(
                    children: [
                      TextSpan(text: commit.shortSha, style: type.code),
                      if (when != null)
                        TextSpan(
                          text: ' \u00b7 ${absoluteTime(when)}',
                          style: type.helper,
                        ),
                    ],
                  ),
                  style: TextStyle(color: colors.textHelper),
                ),
              ),
          ],
        ),
            ),
          ),
        ),
      ),
    );

    final fill = _pressed
        ? colors.backgroundActive
        : _hovered
        ? colors.backgroundHover
        : colors.background.withValues(alpha: 0);

    final row = MouseRegion(
      onEnter: (_) => _set(() => _hovered = true),
      onExit: (_) => _set(() => _hovered = false),
      child: ColoredBox(
        color: fill,
        child: target,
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
              // A void callback discards the future it starts, see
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
            file: file,
            selected: file.path == openPath,
            onTap: () => fileService.requestCommitDiff(sha, file.path),
          ),
      ],
    );
  }
}

/// One file within an expanded commit, indented under its commit. Tapping it
/// opens that file's diff for this specific commit.
class _CommitFileRow extends StatelessWidget {
  const _CommitFileRow({
    required this.file,
    required this.selected,
    required this.onTap,
  });

  final GitCommitFileEntry file;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    // Name first, as the Changes list shows it: deep paths share their
    // leading folders, so cutting the end hid the one part that differs.
    final (:name, :folder) = gitPathParts(file.path);
    return GitFileRow(
      status: file.status,
      name: name,
      folder: folder,
      deleted: file.status == 'D',
      additions: file.additions,
      deletions: file.deletions,
      indent: CarbonSpacing.spacing05,
      selected: selected,
      onPressed: onTap,
      subtitle: file.oldPath,
      tooltip: file.path,
    );
  }
}
