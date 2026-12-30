import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../lead/lead_open_task.dart' show showLeadChat;
import '../../lead/lead_strings.dart';
import '../../lead/lead_tasks_tab.dart';
import '../../lead/lead_ui_api.dart';
import '../../models/workspace_view.dart';
import '../../navigation/back_intent.dart';
import '../../providers/sessions.dart' show activeSessionIdProvider;
import '../../providers/visible_surface.dart';
import 'lead_decisions_panel.dart' show LeadDecisionsBody;
import 'lead_diff_page.dart';
import 'lead_task_panel.dart';
import 'lead_tasks_body.dart';

/// The workspace's Tasks tab for the Lead chat in view: the Tasks and
/// Decisions lists, with an opened task over them.
class LeadTasksTabView extends ConsumerWidget {
  const LeadTasksTabView({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final sessionId = ref.watch(activeSessionIdProvider);
    // The panel keeps every tab mounted, in every session.
    final offered = ref.watch(
      visibleWorkspaceViewsProvider.select(
        (views) => views.contains(WorkspaceView.tasks),
      ),
    );
    if (sessionId == null || !offered) return const SizedBox.shrink();
    return LeadViewLease(
      view: WorkspaceView.tasks,
      // Keyed so unsent text and scroll never cross sessions.
      child: _SessionTasks(key: ValueKey(sessionId), sessionId: sessionId),
    );
  }
}

class _SessionTasks extends ConsumerStatefulWidget {
  const _SessionTasks({super.key, required this.sessionId});

  final String sessionId;

  @override
  ConsumerState<_SessionTasks> createState() => _SessionTasksState();
}

class _SessionTasksState extends ConsumerState<_SessionTasks> {
  final FocusNode _tabFocus = FocusNode(
    debugLabel: 'lead tasks tab',
    skipTraversal: true,
  );
  final FocusNode _listFocus = FocusNode(
    debugLabel: 'lead tasks list',
    skipTraversal: true,
    canRequestFocus: false,
  );
  final FocusNode _taskFocus = FocusNode(
    debugLabel: 'lead task page',
    skipTraversal: true,
  );

  final FocusNode _fileFocus = FocusNode(
    debugLabel: 'lead diff page',
    skipTraversal: true,
  );

  /// On the row of the file opened last, so closing its diff returns there.
  final FocusNode _fileRowFocus = FocusNode(debugLabel: 'lead changed file');

  /// Where scroll views inside a side look for an offset. Without a bucket of
  /// their own they would restore, and overwrite, the side's.
  final PageStorageBucket _nested = PageStorageBucket();

  /// The row that had focus when its task was opened.
  FocusNode? _origin;

  /// Focus was asked for and has not moved in yet.
  bool _focusWanted = false;

  @override
  void dispose() {
    _tabFocus.dispose();
    _listFocus.dispose();
    _taskFocus.dispose();
    _fileFocus.dispose();
    _fileRowFocus.dispose();
    super.dispose();
  }

  bool get _onScreen =>
      ref.read(visibleWorkspaceViewProvider) == WorkspaceView.tasks;

  /// Runs before the rebuild, while focus is still where the user left it.
  void _onTabChanged(LeadTasksTabState? previous, LeadTasksTabState next) {
    final before = previous?.taskId;
    if (next.taskId == before) {
      if (next.fileId == previous?.fileId) return;
      if (next.fileId == null) {
        _returnFocus(next, _fileRowFocus, orElse: _taskFocus);
      } else {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          // Held already by the Next file that was pressed.
          if (mounted && _onScreen && !_fileFocus.hasFocus) {
            _fileFocus.requestFocus();
          }
        });
      }
      return;
    }
    if (next.taskId != null) {
      final focused = FocusManager.instance.primaryFocus;
      _origin =
          before == null &&
              focused != null &&
              focused.ancestors.contains(_listFocus)
          ? focused
          : null;
      return;
    }
    _returnFocus(next, _origin, orElse: _tabFocus);
  }

  /// Moves focus from a page that closes to the [row] it was opened from, or to
  /// [orElse] when that row is gone.
  void _returnFocus(
    LeadTasksTabState next,
    FocusNode? row, {
    required FocusNode orElse,
  }) {
    // A request brings its own focus move, and a page that closes while the
    // user is typing elsewhere must not take them away from it.
    final held = _taskFocus.hasFocus || _fileFocus.hasFocus;
    if (next.takeFocus || !held || leadIsPhone(context)) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_onScreen) return;
      final rowContext = row?.context;
      if (row == null ||
          rowContext == null ||
          !rowContext.mounted ||
          row.parent == null ||
          !row.canRequestFocus) {
        orElse.requestFocus();
        return;
      }
      row.requestFocus();
      // Scrolls only when the row is out of view.
      for (final policy in [
        ScrollPositionAlignmentPolicy.keepVisibleAtStart,
        ScrollPositionAlignmentPolicy.keepVisibleAtEnd,
      ]) {
        Scrollable.ensureVisible(rowContext, alignmentPolicy: policy);
      }
    });
  }

  /// Acts on the one-time requests in [built], once the frame that shows them
  /// is out.
  void _settle(LeadTasksTabState built) {
    if (!mounted) return;
    final provider = leadTasksTabProvider(widget.sessionId);
    final tab = ref.read(provider);
    // A newer request has a frame of its own coming.
    if (tab != built) return;
    if (tab.takeFocus && !leadIsPhone(context)) _focusWanted = true;
    if (tab.takeFocus || tab.jumpTo != null) {
      ref.read(provider.notifier).consume();
    }
    if (_focusWanted && _onScreen) {
      _focusWanted = false;
      (tab.taskId == null ? _tabFocus : _taskFocus).requestFocus();
    }
  }

  bool _back() {
    final provider = leadTasksTabProvider(widget.sessionId);
    final tab = ref.read(provider);
    if (!_onScreen || tab.taskId == null) return false;
    final notifier = ref.read(provider.notifier);
    tab.fileId == null ? notifier.closeTask() : notifier.closeFile();
    return true;
  }

  @override
  Widget build(BuildContext context) {
    final provider = leadTasksTabProvider(widget.sessionId);
    ref.listen(provider, _onTabChanged);
    final tab = ref.watch(provider);
    final state = ref.watch(focusedLeadStateProvider);
    final onScreen =
        ref.watch(visibleWorkspaceViewProvider) == WorkspaceView.tasks;
    final taskId = tab.taskId;
    final fileId = taskId == null ? null : tab.fileId;

    // Without a state the list is not built, so the requests wait for it.
    if (state != null &&
        (tab.takeFocus || tab.jumpTo != null || (_focusWanted && onScreen))) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _settle(tab));
    }

    final Widget list;
    if (state == null) {
      list = Center(
        child: CarbonLoading(size: CarbonLoadingSize.small, active: onScreen),
      );
    } else {
      list = Semantics(
        container: true,
        label: kLeadTasksAria,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _switcher(context, tab.side),
            Expanded(
              child: Focus(
                focusNode: _listFocus,
                includeSemantics: false,
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    _side(
                      LeadTasksSide.tasks,
                      tab.side,
                      LeadTasksBody(state: state, sessionId: widget.sessionId),
                    ),
                    _side(
                      LeadTasksSide.decisions,
                      tab.side,
                      LeadDecisionsBody(state: state),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      );
    }

    return BackHandler(
      priority: BackPriority.leadTask,
      active: onScreen && taskId != null,
      onBack: _back,
      child: Focus(
        focusNode: _tabFocus,
        includeSemantics: false,
        // One stable shape, so opening a task never re-parents the list.
        child: Stack(
          fit: StackFit.expand,
          children: [
            _layer(hidden: taskId != null, child: list),
            // Kept under the diff, so it comes back scrolled, unfolded and
            // with its drafts.
            if (taskId != null)
              _layer(
                hidden: fileId != null,
                child: TickerMode(
                  // One task's unsent message or open rename must never act on
                  // the next task shown here.
                  key: ValueKey(taskId),
                  enabled: onScreen,
                  child: LeadTaskPanel(
                    sessionId: widget.sessionId,
                    taskId: taskId,
                    openFileId: fileId,
                    fileRowFocus: _fileRowFocus,
                    focusNode: _taskFocus,
                    onBack: () => ref.read(provider.notifier).closeTask(),
                    onAnswer: (id) {
                      ref.read(leadRevealApprovalProvider.notifier).set(id);
                      showLeadChat(ref);
                    },
                  ),
                ),
              ),
            if (taskId != null && fileId != null)
              TickerMode(
                enabled: onScreen,
                child: LeadDiffPage(
                  sessionId: widget.sessionId,
                  taskId: taskId,
                  fileId: fileId,
                  focusNode: _fileFocus,
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _switcher(BuildContext context, LeadTasksSide side) {
    final phone = leadIsPhone(context);
    return Padding(
      padding: const EdgeInsets.symmetric(
        horizontal: CarbonSpacing.spacing05,
        vertical: CarbonSpacing.spacing03,
      ),
      child: Align(
        alignment: AlignmentDirectional.centerStart,
        child: CarbonContentSwitcher<LeadTasksSide>(
          size: CarbonContentSwitcherSize.small,
          expand: phone,
          semanticLabel: kLeadTasksAria,
          options: const [
            CarbonOption(value: LeadTasksSide.tasks, label: kLeadTasksAria),
            CarbonOption(
              value: LeadTasksSide.decisions,
              label: kLeadDecisionsTitle,
            ),
          ],
          value: side,
          onChanged: (value) => ref
              .read(leadTasksTabProvider(widget.sessionId).notifier)
              .showList(side: value),
        ),
      ),
    );
  }

  /// Each side has a scroll view of its own, so each keeps its own offset.
  Widget _side(LeadTasksSide side, LeadTasksSide shown, Widget body) => _layer(
    hidden: side != shown,
    child: SingleChildScrollView(
      // Restores the offset after a reconnect or a visit to another session.
      key: PageStorageKey<String>(
        'lead-tasks:${widget.sessionId}:${side.name}',
      ),
      child: PageStorage(bucket: _nested, child: body),
    ),
  );

  /// Keeps [child] and its state while something else shows in its place.
  Widget _layer({required bool hidden, required Widget child}) => Offstage(
    offstage: hidden,
    // Offstage only stops painting and hit-testing; without this it would
    // still take Tab focus and keystrokes.
    child: ExcludeFocus(
      excluding: hidden,
      child: TickerMode(enabled: !hidden, child: child),
    ),
  );
}
