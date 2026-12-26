import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/services.dart' show LogicalKeyboardKey, TextInputAction;
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../analytics/events.dart';
import '../constants/breakpoints.dart';
import '../design/ab_carbon.dart';
import '../models/ab_message.dart' show GitCommitFileEntry, GitLogEntry;
import '../models/file_tree_models.dart';
import '../models/git_primary_action.dart';
import '../models/git_status_index.dart';
import '../models/git_sync_state.dart';
import '../navigation/back_intent.dart';
import '../providers/analytics.dart';
import '../providers/demo_mode.dart';
import '../providers/git_swipe_peek_seen.dart';
import '../providers/providers.dart';
import '../providers/visible_surface.dart';
import '../services/file_service.dart';
import '../util/detached.dart';
import '../util/relative_time.dart';
import '../widgets/copy_path.dart';
import '../widgets/diff_viewer.dart';
import '../widgets/workspace_tab_bar.dart';
import 'ab_status_helpers.dart' show caughtErrorCopy;
import 'carbon_confirm.dart';
import 'carbon_empty_state.dart';
import 'carbon_status_dot.dart';
import 'git_change_list.dart';
import 'git_new_files_confirm.dart';
import 'git_sync_failure_handoff.dart';
import 'send_capture_to_agent.dart';

part 'git_panel_actions.dart';
part 'git_panel_groups.dart';
part 'git_panel_history.dart';

/// Standalone git-changes panel extracted from FileExplorerScreen.
///
/// Wide enough, the column docks beside the diff/file viewer with the header
/// and composer on top and the Changes list and commit History as two foldable
/// sections. On a narrow touch screen the header stays on top, Changes and
/// History become a switch, and the composer docks at the bottom; the viewer
/// replaces the column while a file is open. A narrow mouse window keeps the
/// stacked column.
class GitPanel extends ConsumerStatefulWidget {
  const GitPanel({super.key});

  @override
  ConsumerState<GitPanel> createState() => _GitPanelState();
}

class _GitPanelState extends ConsumerState<GitPanel> {
  /// One commit-message draft per [FileService]. The panel is rebuilt with the
  /// newly focused project's service on a project switch rather than
  /// remounted, so a single controller would carry a half-written message into
  /// another repository — and clearing it instead would lose the draft the
  /// user comes back for.
  final _drafts = <FileService, TextEditingController>{};
  final _draftFocus = FocusNode();

  /// Pure view state, so it lives here rather than in [GitPaneState] the way
  /// `historyCollapsed` does: nothing outside this widget reads it.
  bool _stagedCollapsed = false;
  bool _changesCollapsed = false;

  @override
  void initState() {
    super.initState();
    // Fire the view event once per mount — build() can run many times per frame
    // and must stay side-effect free.
    ref.read(analyticsServiceProvider)?.track(AnalyticsEvents.gitViewed);
  }

  @override
  void dispose() {
    for (final draft in _drafts.values) {
      draft.dispose();
    }
    _draftFocus.dispose();
    super.dispose();
  }

  /// The box empties only once the commit lands: a hook or git refusal leaves
  /// the message for the retry. Text typed while it was in flight is a new
  /// message and survives either way.
  Future<bool> _runCommit(
    TextEditingController draft,
    Future<bool> Function(String message) send,
    String message,
  ) async {
    final committed = await send(message);
    if (committed && mounted && draft.text.trim() == message) draft.clear();
    return committed;
  }

  @override
  Widget build(BuildContext context) {
    // The one scope for everything below, loading and error included, so the
    // panel never changes theme as data arrives.
    return AbCarbonScope(child: _PanelSurface(child: _buildContent(context)));
  }

  Widget _buildContent(BuildContext context) {
    final fileService = serviceWhenReady(ref, fileServiceProvider);
    if (fileService == null) {
      return const Center(child: CarbonLoading(size: CarbonLoadingSize.small, message: 'Loading changes…'));
    }
    final draft = _drafts.putIfAbsent(fileService, TextEditingController.new);
    final panel = _PanelContext(
      fileService: fileService,
      draft: draft,
      runCommit: (send, message) => _runCommit(draft, send, message),
      draftFocus: _draftFocus,
      stagedCollapsed: _stagedCollapsed,
      changesCollapsed: _changesCollapsed,
      onToggleStaged: () =>
          setState(() => _stagedCollapsed = !_stagedCollapsed),
      onToggleChanges: () =>
          setState(() => _changesCollapsed = !_changesCollapsed),
    );
    final treeStateAsync = ref.watch(fileTreeStateProvider);
    final counts = treeStateAsync.value?.gitStatus ?? GitStatusIndex.empty;
    final git = treeStateAsync.value?.git;
    // watch, not the `ref.read` in [_backFromViewer]: the `active` flag has to
    // be recomputed when this tab goes on or off screen.
    final onScreen =
        ref.watch(visibleWorkspaceViewProvider) == WorkspaceView.git;
    _maybeLoadHistory(fileService);

    // Loading/error keep the same header and composer so the panel chrome doesn't jump
    // when data arrives; the data case lays out its own sections because only
    // it knows the active layout (see _GitPanelBody).
    return BackHandler(
      priority: BackPriority.gitViewer,
      active: onScreen && git?.diffPath != null,
      onBack: _backFromViewer,
      child: treeStateAsync.when(
        loading: () => _GitPanelScaffold(
          panel: panel,
          counts: counts,
          git: git ?? GitPaneState.empty,
          body: const Center(child: CarbonLoading(size: CarbonLoadingSize.small, message: 'Loading changes…')),
        ),
        error: (error, _) => _GitPanelScaffold(
          panel: panel,
          counts: counts,
          git: git ?? GitPaneState.empty,
          body: CarbonEmptyState(
            heading: "Couldn't load changes",
            body: caughtErrorCopy(error, 'Try again in a moment.'),
            error: true,
          ),
        ),
        data: (state) =>
            _GitPanelBody(state: state, panel: panel, counts: counts),
      ),
    );
  }

  /// History has no consumer besides this panel — unlike the file tree or
  /// sync state, both shown elsewhere too — so it is fetched lazily here
  /// rather than eagerly for every `FileService` construction, which would
  /// cost every project session a `git:log` round trip whether or not its Git
  /// tab is ever opened.
  ///
  /// [FileService.claimHistoryLoad] (not a local flag) is what makes this
  /// safe to call on every build: build() itself must stay free of the
  /// [FileService.loadHistory] send (and the reply-timeout timer it arms), so
  /// the actual call is deferred to a post-frame callback — and a widget can
  /// legitimately build more than once before that callback runs and the
  /// resulting `loadingMore` state change comes back around. The claim is
  /// what keeps that window from firing the send twice.
  void _maybeLoadHistory(FileService? fileService) {
    if (fileService == null) return;
    if (!fileService.claimHistoryLoad()) return;
    // Deliberately NOT guarded on `mounted`: the claim is one-way for the
    // SERVICE's lifetime, and the service outlives this panel. Skipping the
    // send because the panel unmounted inside the frame (a view switch, a
    // session switch) spends the claim with nothing sent, and history then
    // sits on its "Loading history…" placeholder forever — that is exactly
    // the state a service which never asked reports, and nothing asks again.
    // `loadHistory` touches no BuildContext; a disposed service drops it.
    WidgetsBinding.instance.addPostFrameCallback(
      (_) => fileService.loadHistory(),
    );
  }

  /// Closes the open diff, back to the changes list.
  bool _backFromViewer() {
    if (ref.read(visibleWorkspaceViewProvider) != WorkspaceView.git) {
      return false;
    }
    final git = ref.read(fileTreeStateProvider).value?.git;
    if (git == null) return false;
    // Runs outside build(): the façade throws while the session is unresolved.
    // Checkout-scoped to match the service this panel was BUILT with — the
    // main-checkout façade would close the diff of a tree that is not the one
    // on screen in an isolated session, so the press would report itself
    // handled while nothing moved.
    final service = focusedCheckoutServiceOrNull(
      ref.container,
      (s) => s.fileService,
    );
    if (service == null || git.diffPath == null) return false;
    service.clearDiff();
    return true;
  }
}

/// Narrow AND touch: a narrow mouse window keeps the stacked desktop column,
/// whose composer sits under the header, because the phone dock is a thumb
/// affordance and a mouse user gains nothing from the Changes/History switch.
bool _useCompactLayout(double width, bool touch) =>
    width < kCompactBreakpoint && touch;

/// A scope paints no background of its own, so the panel supplies the page
/// colour the Carbon layers sit on.
class _PanelSurface extends StatelessWidget {
  const _PanelSurface({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    return ColoredBox(
      color: CarbonTheme.of(context).colors.background,
      child: child,
    );
  }
}

/// What [_GitPanelState] owns and every branch of the panel threads through:
/// the service, the commit draft, and the two change groups' folds.
class _PanelContext {
  const _PanelContext({
    required this.fileService,
    required this.draft,
    required this.runCommit,
    required this.draftFocus,
    required this.stagedCollapsed,
    required this.changesCollapsed,
    required this.onToggleStaged,
    required this.onToggleChanges,
  });

  final FileService fileService;
  final TextEditingController draft;
  final Future<bool> Function(
    Future<bool> Function(String message) send,
    String message,
  )
  runCommit;
  final FocusNode draftFocus;
  final bool stagedCollapsed;
  final bool changesCollapsed;
  final VoidCallback onToggleStaged;
  final VoidCallback onToggleChanges;
}

/// Where the scaffold puts the composer. [none] is for the compact data
/// column, whose switcher owns the dock itself.
enum _ComposerSlot { top, bottom, none }

/// The panel chrome: the header and composer over a body, so the bar is already
/// in place when the data branch takes over.
///
/// A null [composer] follows the layout, which is what the loading and error
/// states want: on a phone the composer is already in the bottom dock, so it
/// does not jump from top to bottom when data arrives.
class _GitPanelScaffold extends StatelessWidget {
  const _GitPanelScaffold({
    required this.panel,
    required this.counts,
    required this.body,
    this.composer,
    this.git = GitPaneState.empty,
  });

  final _PanelContext panel;
  final GitStatusIndex counts;
  final Widget body;
  final _ComposerSlot? composer;
  final GitPaneState git;

  @override
  Widget build(BuildContext context) {
    final slot = composer;
    if (slot != null) return _column(slot);
    return LayoutBuilder(
      builder: (context, constraints) => _column(
        _useCompactLayout(
              constraints.maxWidth,
              CarbonTheme.of(context).isTouch,
            )
            ? _ComposerSlot.bottom
            : _ComposerSlot.top,
      ),
    );
  }

  Widget _column(_ComposerSlot slot) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _GitHeader(panel: panel, counts: counts, git: git),
        if (slot == _ComposerSlot.top)
          _GitComposer(panel: panel, counts: counts, git: git),
        if (git.lastSyncFailure case final failure?)
          _SyncFailureStrip(
            failure: failure,
            git: git,
            fileService: panel.fileService,
          ),
        Expanded(child: body),
        if (slot == _ComposerSlot.bottom)
          Padding(
            padding: const EdgeInsets.only(top: CarbonSpacing.spacing03),
            child: _GitComposer(panel: panel, counts: counts, git: git),
          ),
      ],
    );
  }
}

/// The strip a failed push or pull leaves behind, and the one tap that hands
/// it to the agent.
///
/// It persists rather than auto-dismissing: the toast that already fired says
/// what happened, and this says what can be done about it — which is worth
/// nothing if it disappears while the user is still reading the toast. It
/// leaves once the report reaches the agent, or when the user dismisses it.
class _SyncFailureStrip extends ConsumerWidget {
  const _SyncFailureStrip({
    required this.failure,
    required this.git,
    required this.fileService,
  });

  final GitSyncFailure failure;
  final GitPaneState git;
  final FileService fileService;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // The sample project refuses every push and pull. Its toast already says
    // why; a red "failed" strip offering to send the agent after it would
    // present a sample with no remote as a broken one.
    if (ref.watch(demoModeProvider)) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(
        left: CarbonSpacing.spacing04,
        right: CarbonSpacing.spacing04,
        bottom: CarbonSpacing.spacing03,
      ),
      child: CarbonNotification(
        kind: CarbonNotificationKind.error,
        title: '${failure.op.label} failed',
        subtitle: failure.message,
        closeLabel: 'Dismiss',
        onClose: () => fileService.dismissSyncFailure(failure),
        action: failure.warrantsAgent
            ? CarbonNotificationAction(
                label: 'Ask agent to fix',
                // A tap handler discards the future it starts, so a rejection
                // inside the dialog or the send would reach
                // `PlatformDispatcher.onError` as a fatal with no in-app
                // frames.
                onPressed: () => detached(
                  'GitPanel',
                  'hand sync failure to agent',
                  () => _handOff(context, ref),
                ),
              )
            : null,
      ),
    );
  }

  Future<void> _handOff(BuildContext context, WidgetRef ref) async {
    // Read the entries here rather than holding them on the strip: the dialog
    // stays open indefinitely, and what the agent should be told about the
    // working tree is what it holds when the message is composed.
    final entries =
        ref.read(fileTreeStateProvider).value?.gitFileEntries ?? const [];
    final handedOff = await offerSyncFailureToAgent(
      context: context,
      container: ref.container,
      failure: failure,
      sync: git.sync,
      changed: entries,
    );
    if (handedOff) fileService.dismissSyncFailure(failure);
  }
}

/// The compact layout's bar while a diff replaces the column: the way back,
/// and which file this is.
class _CompactViewerBar extends StatelessWidget {
  const _CompactViewerBar({required this.path, required this.onBack});

  final String path;
  final VoidCallback onBack;

  @override
  Widget build(BuildContext context) {
    final theme = CarbonTheme.of(context);
    return ConstrainedBox(
      constraints: BoxConstraints(minHeight: theme.minTarget),
      child: Padding(
        padding: const EdgeInsets.only(right: CarbonSpacing.spacing04),
        child: Row(
          children: [
            GitIconAction(
              icon: CarbonIcons.arrowLeft,
              label: 'Back to changed files',
              onPressed: onBack,
            ),
            const SizedBox(width: CarbonSpacing.spacing03),
            Expanded(
              child: Text(
                path,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.typography.code.copyWith(
                  color: theme.colors.textSecondary,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _VerticalDivider extends StatelessWidget {
  const _VerticalDivider();

  @override
  Widget build(BuildContext context) {
    final theme = CarbonTheme.of(context);
    return SizedBox(
      width: CarbonBorders.hairline,
      // A childless ColoredBox takes its smallest constraint, and a Row's
      // cross axis is loose: unsized, the rule is zero tall.
      height: double.infinity,
      child: ColoredBox(color: theme.borderSubtle(CarbonLayer.of(context))),
    );
  }
}

class _GitPanelBody extends ConsumerWidget {
  const _GitPanelBody({
    required this.state,
    required this.panel,
    required this.counts,
  });

  final FileTreeState state;
  final _PanelContext panel;

  /// Read off the index rather than re-derived: the [LayoutBuilder] below
  /// re-runs on every resize.
  final GitStatusIndex counts;

  FileService get fileService => panel.fileService;

  /// Docked width of the column beside the viewer.
  static const double _columnWidth = 300; // non-ladder: design spec

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final touch = CarbonTheme.of(context).isTouch;
    // A loading or failed flag counts as seen, so a slow read never plays the
    // hint late.
    final peek =
        touch &&
        ref.watch(visibleWorkspaceViewProvider) == WorkspaceView.git &&
        counts.hasChanges &&
        ref.watch(gitSwipePeekSeenProvider).value == false;
    return LayoutBuilder(
      builder: (context, constraints) {
        final showSideBySide = constraints.maxWidth >= kCompactBreakpoint;
        final git = state.git;

        if (showSideBySide) {
          return Row(
            children: [
              SizedBox(
                width: _columnWidth,
                child: _buildColumn(context, ref, peek: peek),
              ),
              const _VerticalDivider(),
              Expanded(child: _buildContentArea(context, ref)),
            ],
          );
        }

        // Narrow: the viewer replaces the column while a diff is open. A
        // loaded diff's own header carries the path and the way back; the bar
        // stands in only while there is no header to carry them.
        if (git.diffPath case final diffPath?) {
          final viewer = _buildDiffViewer(ref, closeAsBack: true);
          if (viewer != null) return viewer;
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _CompactViewerBar(path: diffPath, onBack: fileService.clearDiff),
              Expanded(child: _buildContentArea(context, ref)),
            ],
          );
        }
        return _useCompactLayout(constraints.maxWidth, touch)
            ? _buildCompactColumn(context, ref, peek: peek)
            : _buildColumn(context, ref, peek: peek);
      },
    );
  }

  /// The phone counterpart to [_buildColumn]: the header, then a Changes ⇄
  /// History switch with each tab getting the full height, then the composer
  /// docked at the bottom where the thumb is. A phone's short column left the
  /// 3:2 stack showing a commit or two in a scroll region nested under the
  /// tree's own, fighting it for the gesture.
  Widget _buildCompactColumn(
    BuildContext context,
    WidgetRef ref, {
    required bool peek,
  }) {
    final git = state.git;
    return _GitPanelScaffold(
      panel: panel,
      counts: counts,
      git: git,
      composer: _ComposerSlot.none,
      // Mounted with or without changes, so the change count crossing zero
      // keeps the chosen tab and History's scroll position.
      body: _ChangesHistorySwitcher(
        hasChanges: counts.hasChanges,
        changedCount: counts.changedCount,
        changes: (onScreen) => counts.hasChanges
            ? _buildChangeGroups(context, ref, peek: peek && onScreen)
            : const SizedBox.shrink(),
        history: _HistoryList(git: git, fileService: fileService),
        dock: (tab, showChanges) => Padding(
          padding: const EdgeInsets.only(top: CarbonSpacing.spacing03),
          child: _GitComposer(
            panel: panel,
            counts: counts,
            git: git,
            showMessage: tab == _GitCompactTab.changes,
            // The box lives on Changes: land there, then focus once it has
            // been built.
            onNeedMessage: () {
              showChanges();
              WidgetsBinding.instance.addPostFrameCallback(
                (_) => panel.draftFocus.requestFocus(),
              );
            },
          ),
        ),
      ),
    );
  }

  /// The header and composer, then Changes over History. With both sections open they
  /// split the column 3:2 and scroll independently, so seeing what changed and
  /// seeing how it got there never costs a tap to switch between. A folded
  /// section shrinks to its header and the open one takes the rest; folding
  /// History leaves its header bottom-anchored under the tree.
  ///
  /// With no working-tree changes the Changes section is dropped entirely
  /// rather than showing an empty tree, and History attaches directly under
  /// the header and composer.
  Widget _buildColumn(
    BuildContext context,
    WidgetRef ref, {
    required bool peek,
  }) {
    final git = state.git;
    final hasChanges = counts.hasChanges;
    final changesOpen = hasChanges && _anyChangeGroupOpen;
    final historyOpen = !git.historyCollapsed;

    return _GitPanelScaffold(
      panel: panel,
      counts: counts,
      git: git,
      // The column is a fixed 300 wide beside the viewer, so the scaffold's own
      // width test would read it as narrow and dock the composer at the bottom.
      composer: _ComposerSlot.top,
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (hasChanges) ...[
            if (changesOpen)
              Expanded(
                flex: historyOpen ? 3 : 1,
                child: _buildChangeGroups(context, ref, peek: peek),
              )
            else
              _buildChangeGroups(context, ref, peek: peek),
          ],
          Padding(
            padding: EdgeInsets.only(
              top: hasChanges
                  ? CarbonSpacing.spacing05
                  : CarbonSpacing.spacing03,
            ),
            child: _GitHistorySectionHeader(
              fileService: fileService,
              history: git.history,
              collapsed: !historyOpen,
            ),
          ),
          if (historyOpen) ...[
            Expanded(
              flex: changesOpen ? 2 : 1,
              child: _HistoryList(git: git, fileService: fileService),
            ),
          ] else if (!changesOpen)
            const Spacer(),
        ],
      ),
    );
  }

  bool get _anyChangeGroupOpen =>
      (counts.staged.entries.isNotEmpty && !panel.stagedCollapsed) ||
      (counts.unstaged.entries.isNotEmpty && !panel.changesCollapsed);

  /// VS Code's two groups, Staged over Changes, each shown only while
  /// it holds something; a partially staged file is listed in both. A row
  /// alone cannot say which side it is on — touch rows carry no Stage/Unstage
  /// buttons, and desktop's appear only on hover — so the group is what says.
  ///
  /// Both groups share ONE scroll, headers included: a scroll region per group
  /// left each a sliver of a short column, and a swipe landing in the wrong
  /// one. With every group folded this is headers only, and must not be placed
  /// in an [Expanded] ([_anyChangeGroupOpen]).
  ///
  /// Keyed per group: when Staged appears ahead of Changes, matching by slot
  /// would hand it Changes' list state.
  Widget _buildChangeGroups(
    BuildContext context,
    WidgetRef ref, {
    required bool peek,
  }) {
    final staged = counts.staged;
    final unstaged = counts.unstaged;
    final groups = [
      if (staged.entries.isNotEmpty)
        (
          header: _StagedGroupHeader(
            staged: staged,
            fileService: fileService,
            expanded: !panel.stagedCollapsed,
            onToggle: panel.onToggleStaged,
          ),
          key: 'staged',
          index: staged,
          open: !panel.stagedCollapsed,
        ),
      if (unstaged.entries.isNotEmpty)
        (
          header: _UnstagedGroupHeader(
            unstaged: unstaged,
            fileService: fileService,
            expanded: !panel.changesCollapsed,
            onToggle: panel.onToggleChanges,
          ),
          key: 'changes',
          index: unstaged,
          open: !panel.changesCollapsed,
        ),
    ];
    if (!groups.any((g) => g.open)) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final (i, group) in groups.indexed)
            KeyedSubtree(
              key: ValueKey('${group.key}-header'),
              child: Padding(
                padding: EdgeInsets.only(
                  top: i == 0 ? CarbonSpacing.spacing03 : CarbonSpacing.spacing04,
                ),
                child: group.header,
              ),
            ),
        ],
      );
    }
    // The hint belongs on the first row the user can see.
    final peekKey = peek ? groups.firstWhere((g) => g.open).key : null;
    return CarbonPullToRefresh(
      onRefresh: () async {
        fileService.requestFullTree();
        await Future.delayed(const Duration(milliseconds: 500));
      },
      // A row whose tray is open slides out from under the finger the moment
      // the list moves; nothing else in the app can close it from here.
      child: NotificationListener<ScrollNotification>(
        onNotification: (_) {
          closeOpenGitSwipeTray();
          return false;
        },
        child: CustomScrollView(
          slivers: [
            for (final (i, group) in groups.indexed) ...[
              SliverToBoxAdapter(
                key: ValueKey('${group.key}-sep'),
                child: SizedBox(
                  height: i == 0
                      ? CarbonSpacing.spacing03
                      : CarbonSpacing.spacing04,
                ),
              ),
              SliverToBoxAdapter(
                key: ValueKey('${group.key}-header'),
                child: group.header,
              ),
              if (group.open)
                _buildFileList(
                  context,
                  group.index,
                  key: ValueKey('${group.key}-list'),
                  staged: group.key == 'staged',
                  peek: group.key == peekKey,
                  onPeeked: () => detached(
                    'GitPanel',
                    'remember swipe hint',
                    () => ref.read(gitSwipePeekSeenProvider.notifier).markSeen(),
                  ),
                ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildFileList(
    BuildContext context,
    GitStatusIndex gitStatus, {
    required Key key,
    required bool staged,
    required bool peek,
    required VoidCallback onPeeked,
  }) {
    return GitChangeGroupSliver(
      key: key,
      index: gitStatus,
      peekFirstRow: peek,
      onPeeked: onPeeked,
      selectedPath: state.git.diffPath,
      onOpen: fileService.requestDiff,
      onStage: (path) => fileService.stageFiles([path]),
      onUnstage: (path) => fileService.unstageFiles([path]),
      onDiscard: (path) => detached(
        'GitPanel',
        'discard confirm',
        () => _confirmDiscard(context, path, staged: staged),
      ),
      onResolve: (path) => detached(
        'GitPanel',
        'resolve confirm',
        () => _confirmResolve(context, path),
      ),
    );
  }

  /// Marking a conflict resolved is `git add` on the file — the same command
  /// the Stage button runs, asked as a different question because it means
  /// something different and cannot be taken back: `git reset` afterwards
  /// leaves a plain modified file, it does not restore the unmerged stages.
  ///
  /// The question is skipped for a conflict the bridge has already scanned and
  /// found free of markers ([GitFileStatusEntry.conflictResolved]) — the user
  /// has done the work, and VS Code stages that one without asking for the same
  /// reason. Anything the bridge could not be sure about reports unresolved, so
  /// the unknown case still asks.
  Future<void> _confirmResolve(BuildContext context, String path) async {
    final entries = state.gitStatus.byPath[path] ?? const [];
    if (entries.isNotEmpty && !entries.any((e) => e.isUnresolvedConflict)) {
      fileService.stageFiles([path]);
      return;
    }
    // A delete racing an edit has no marker block to remove, so "check for
    // markers" is the wrong instruction: what staging keeps is whatever is on
    // disk, and choosing the deletion means deleting the file first.
    final deletionConflict = entries.any(
      (e) =>
          e.conflictKind == 'deletedByUs' ||
          e.conflictKind == 'deletedByThem' ||
          e.conflictKind == 'bothDeleted',
    );
    final confirmed = await showCarbonConfirm(
      context,
      title: 'Mark as resolved?',
      body: deletionConflict
          ? 'One side of the merge deleted "$path" while the other changed it. '
                'Marking it resolved keeps exactly what is on disk now — delete '
                'the file first if the deletion is what you want.'
          : 'Mark "$path" as resolved? Open it first and make sure no conflict '
                'markers (<<<<<<<) are left — git will commit whatever the file '
                'holds now.',
      confirmLabel: 'Mark resolved',
    );
    if (confirmed) fileService.stageFiles([path]);
  }

  /// Scoped to the group the row sits in, as that group's bulk action is: a
  /// Changes row restores the file from the index, so whatever is staged
  /// survives; a Staged row reverts all the way to HEAD.
  Future<void> _confirmDiscard(
    BuildContext context,
    String path, {
    required bool staged,
  }) async {
    // Read the per-entry list, not the deduped `gitFileStatuses` map: a path
    // with BOTH a staged and an unstaged change collapses to one letter there,
    // which cannot answer the question the copy below turns on.
    final entries = state.gitStatus.byPath[path] ?? const [];
    final hasStaged = entries.any((e) => e.staged);
    final hasUnstaged = entries.any((e) => !e.staged);
    // Nothing to restore the file to — discarding it means deleting it. From
    // Changes that is an untracked file (an added one restores from the
    // index); from Staged it is one added since HEAD.
    final isNew = staged
        ? entries.any((e) => e.status == 'A' && e.staged)
        : entries.any((e) => e.status == 'U' && !e.staged);
    final String body;
    if (isNew) {
      body = 'Permanently delete the new file "$path"? This cannot be undone.';
    } else if (!staged) {
      body = hasStaged
          ? 'Discard the unstaged changes to "$path"? Its staged changes are '
                'kept. This cannot be undone.'
          : 'Discard all changes to "$path"? This cannot be undone.';
    } else {
      body = hasUnstaged
          ? 'Revert "$path" to the last commit? Its unstaged changes are '
                'discarded too. This cannot be undone.'
          : 'Revert "$path" to the last commit? This cannot be undone.';
    }
    final confirmed = await showCarbonConfirm(
      context,
      title: isNew
          ? 'Delete file'
          : staged
          ? 'Revert changes'
          : 'Discard changes',
      body: body,
      confirmLabel: isNew
          ? 'Delete'
          : staged
          ? 'Revert'
          : 'Discard',
      danger: true,
    );
    if (confirmed) fileService.discard([path], includeStaged: staged);
  }

  Widget _buildContentArea(BuildContext context, WidgetRef ref) {
    final git = state.git;
    final theme = CarbonTheme.of(context);
    final message = theme.typography.body.copyWith(
      color: theme.colors.textSecondary,
    );
    if (git.diffPath != null) {
      if (git.diffLoading) {
        return const Center(child: CarbonLoading(size: CarbonLoadingSize.small));
      }
      if (git.diffFailed) {
        return CarbonEmptyState(
          error: true,
          heading: "Couldn't load this diff",
          body: 'Check that the machine is connected, then try again.',
          action: CarbonButton(
            label: 'Retry',
            kind: CarbonButtonKind.tertiary,
            onPressed: () => switch (git.diffCommitSha) {
              final sha? => fileService.requestCommitDiff(sha, git.diffPath!),
              null => fileService.requestDiff(git.diffPath!),
            },
          ),
        );
      }
      final viewer = _buildDiffViewer(ref);
      if (viewer != null) return viewer;
      return Center(child: Text('No changes', style: message));
    }

    return Center(child: Text('Select a file to view', style: message));
  }

  /// The open diff, or null while there is none loaded to show.
  Widget? _buildDiffViewer(WidgetRef ref, {bool closeAsBack = false}) {
    final git = state.git;
    final diffPath = git.diffPath;
    final diffContent = git.diffContent;
    if (diffPath == null || git.diffLoading || diffContent == null) {
      return null;
    }
    // A commit-scoped diff's status letter comes from that commit's own file
    // list, never `state.gitFileStatuses` — the working tree's status for the
    // same path (or none at all) describes a different change.
    final commitSha = git.diffCommitSha;
    final gitStatus = commitSha == null
        ? state.gitFileStatuses[diffPath]
        : git.history.filesBySha[commitSha]
              ?.where((f) => f.path == diffPath)
              .firstOrNull
              ?.status;
    return DiffViewer(
      path: diffPath,
      gitStatus: gitStatus,
      diff: diffContent,
      additions: git.diffAdditions ?? 0,
      deletions: git.diffDeletions ?? 0,
      // The file opens where files live, and that tab comes forward with it;
      // the diff stays put for the way back to Git.
      onViewFile: () {
        revealWorkspaceView(ref, WorkspaceView.files);
        fileService.selectFile(diffPath);
      },
      onClose: () => fileService.clearDiff(),
      closeAsBack: closeAsBack,
      onSendToAgent: (context, message) => sendCaptureToAgent(
        context: context,
        container: ref.container,
        text: message,
      ),
    );
  }
}

enum _GitCompactTab { changes, history }

/// An [IndexedStack], not a rebuild-on-switch: both tabs stay mounted so
/// flipping back keeps each list's scroll position and expanded commits.
class _ChangesHistorySwitcher extends StatefulWidget {
  const _ChangesHistorySwitcher({
    required this.hasChanges,
    required this.changedCount,
    required this.changes,
    required this.history,
    required this.dock,
  });

  /// Without changes there is nothing to switch to: the toggle hides and
  /// History takes the column.
  final bool hasChanges;
  final int changedCount;

  /// Told whether Changes is the visible tab, which the swipe hint needs: an
  /// [IndexedStack] keeps the hidden tab mounted, so mounting is no signal.
  final Widget Function(bool onScreen) changes;
  final Widget history;

  /// Below the tabs, so the commit controls stay under the thumb on either.
  final Widget Function(_GitCompactTab tab, VoidCallback showChanges) dock;

  @override
  State<_ChangesHistorySwitcher> createState() =>
      _ChangesHistorySwitcherState();
}

class _ChangesHistorySwitcherState extends State<_ChangesHistorySwitcher> {
  // Changes is what there is to act on, so it is where the tab lands.
  late _GitCompactTab _tab = widget.hasChanges
      ? _GitCompactTab.changes
      : _GitCompactTab.history;

  @override
  void didUpdateWidget(_ChangesHistorySwitcher oldWidget) {
    super.didUpdateWidget(oldWidget);
    // The one move the user did not make: Changes is gone, so History shows,
    // and stays shown when changes reappear rather than yanking them back.
    if (oldWidget.hasChanges && !widget.hasChanges) {
      _tab = _GitCompactTab.history;
    }
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (widget.hasChanges) ...[
          Padding(
            padding: const EdgeInsets.symmetric(
              horizontal: CarbonSpacing.spacing04,
              vertical: CarbonSpacing.spacing03,
            ),
            child: CarbonContentSwitcher<_GitCompactTab>(
              size: CarbonContentSwitcherSize.small,
              expand: true,
              semanticLabel: 'Changes or history',
              options: [
                CarbonOption(
                  value: _GitCompactTab.changes,
                  label: 'Changes ${widget.changedCount}',
                ),
                const CarbonOption(
                  value: _GitCompactTab.history,
                  label: 'History',
                ),
              ],
              value: _tab,
              onChanged: (value) => setState(() => _tab = value),
            ),
          ),
        ],
        Expanded(
          // Keyed so the toggle row coming and going never re-parents History.
          key: const ValueKey('git-compact-body'),
          child: IndexedStack(
            index: _tab.index,
            children: [
              widget.changes(_tab == _GitCompactTab.changes),
              widget.history,
            ],
          ),
        ),
        widget.dock(
          _tab,
          () => setState(() => _tab = _GitCompactTab.changes),
        ),
      ],
    );
  }
}
