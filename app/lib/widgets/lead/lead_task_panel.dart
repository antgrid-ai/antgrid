import 'dart:async';

import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/services.dart'
    show LogicalKeyboardKey, TextCapitalization, TextInputAction;
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../lead/lead_open_task.dart' show openLeadTodos;
import '../../lead/lead_strings.dart';
import '../../lead/lead_tasks_strings.dart';
import '../../lead/lead_time.dart';
import '../../lead/lead_ui_api.dart';
import '../../models/lead_state.dart';
import '../../models/lead_tasks_view.dart';
import '../../providers/now_ticker.dart';
import '../../providers/sessions.dart' show activeSessionProvider;
import '../../util/external_url.dart';
import '../../util/relative_time.dart';
import '../carbon_bottom_sheet.dart';
import '../carbon_confirm.dart';
import '../carbon_disclosure_button.dart';
import 'lead_approval_card.dart';
import 'lead_decision_list.dart';
import 'lead_evidence_rows.dart';
import 'lead_glyph.dart';
import 'lead_issue_link.dart';
import 'lead_panel_focus.dart';
import 'lead_pause_task_dialog.dart';
import 'lead_selectable.dart';
import 'lead_task_ledger.dart' show showLeadHowItsDone;

TextStyle _body(CarbonThemeData t, {Color? color}) =>
    t.typography.body.copyWith(color: color ?? t.colors.textPrimary);

TextStyle _mono(CarbonThemeData t, {Color? color}) =>
    t.typography.code.copyWith(color: color ?? t.colors.textSecondary);

/// One task in full: its goals, what it is doing now, and the controls for it.
/// Desktop shows it beside the chat; the phone presents it as a sheet.
class LeadTaskPanel extends ConsumerStatefulWidget {
  const LeadTaskPanel({
    super.key,
    required this.taskId,
    required this.onClose,
    required this.onAnswer,
    required this.sheet,
    this.onStepIn,
    this.onBack,
  });

  final String taskId;
  final VoidCallback onClose;

  /// Set when the Tasks list is under this panel: returns to it. Escape and a
  /// task that leaves the state go back too, rather than closing both.
  final VoidCallback? onBack;

  /// Called with the approval id. The desktop reveals the pinned card; the
  /// phone sheet closes itself first because that card is behind it.
  final void Function(String approvalId) onAnswer;

  /// Presented as the phone's sheet rather than filling a desktop column.
  final bool sheet;

  /// Null hides every Step in control.
  final void Function(String workerSessionId)? onStepIn;

  @override
  ConsumerState<LeadTaskPanel> createState() => _LeadTaskPanelState();
}

class _LeadTaskPanelState extends ConsumerState<LeadTaskPanel> {
  final TextEditingController _add = TextEditingController();
  final TextEditingController _rename = TextEditingController();
  final GlobalKey _reopenKey = GlobalKey();
  bool _renaming = false;
  bool _adding = false;
  bool _closing = false;
  bool _doneOpen = false;
  bool _decisionsOpen = false;
  bool _closeScheduled = false;
  final Map<String, GlobalKey> _goalKeys = {};

  final FocusNode _panelFocus = FocusNode(
    debugLabel: 'lead task panel',
    skipTraversal: true,
  );
  final FocusNode _renameFocus = FocusNode();
  bool _renameHadFocus = false;
  late final LeadPanelFocusHandoff _handoff = LeadPanelFocusHandoff(
    _panelFocus,
  );

  @override
  void initState() {
    super.initState();
    _renameFocus.addListener(_onRenameFocus);
    if (widget.sheet) return;
    // A keyboard user opened this from a card or chip in the other pane, so
    // focus moves in, and goes back to where it came from on close.
    _handoff.enter(isMounted: () => mounted);
  }

  void _onRenameFocus() {
    if (_renameFocus.hasFocus) {
      _renameHadFocus = true;
    } else if (_renameHadFocus && _renaming) {
      _cancelRename();
    }
  }

  void _cancelRename() {
    _renameHadFocus = false;
    if (mounted) setState(() => _renaming = false);
  }

  @override
  void dispose() {
    _handoff.leave();
    _renameFocus.removeListener(_onRenameFocus);
    _renameFocus.dispose();
    _panelFocus.dispose();
    _add.dispose();
    _rename.dispose();
    super.dispose();
  }

  GlobalKey _goalKey(String id) => _goalKeys.putIfAbsent(id, GlobalKey.new);

  void _revealGoal(String id) {
    final target = _goalKeys[id]?.currentContext;
    if (target != null) Scrollable.ensureVisible(target);
  }

  void _scheduleClose() {
    if (_closeScheduled) return;
    _closeScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) (widget.onBack ?? widget.onClose)();
    });
  }

  Future<void> _submitRename(LeadTaskModel task) async {
    final title = _rename.text.trim();
    _renameHadFocus = false;
    setState(() => _renaming = false);
    if (title.isEmpty || title == task.title) return;
    await LeadActions.of(context, ref).renameTask(task.id, title);
  }

  Future<void> _cancelTask(LeadTaskModel task) async {
    final actions = LeadActions.of(context, ref);
    final outcome = await actions.cancelTask(task.id, confirmed: false);
    if (!mounted) return;
    if (outcome is! LeadOk || outcome.result['needsConfirm'] != true) return;
    final commits = outcome.result['commits'];
    final branches = outcome.result['branches'];
    final go = await showCarbonConfirm(
      context,
      title: leadCancelConfirmTitle(task.title),
      body: leadCancelConfirmBody(
        commits is num ? commits.toInt() : 0,
        _branchNames(branches),
        base: (outcome.result['base'] as String?) ?? task.baseBranch,
      ),
      confirmLabel: kLeadCancelTask,
      cancelLabel: kLeadKeepWorking,
      danger: true,
    );
    if (!mounted || !go) return;
    await actions.cancelTask(task.id, confirmed: true);
  }

  /// Pausing asks for an optional reason first; resuming needs nothing.
  Future<void> _pauseOrResume(LeadTaskModel task) async {
    final actions = LeadActions.of(context, ref);
    if (task.state == LeadTaskState.paused) {
      await actions.resumeTask(task.id);
      return;
    }
    final choice = await showLeadPauseTaskDialog(
      context,
      taskTitle: task.title,
    );
    if (choice == null || !mounted) return;
    await actions.pauseTask(task.id, waitingOn: choice.waitingOn);
  }

  Future<void> _addToTask(LeadTaskModel task) async {
    final text = _add.text.trim();
    if (text.isEmpty || _adding) return;
    final actions = LeadActions.of(context, ref);
    setState(() => _adding = true);
    final outcome = await actions.addToTask(task.id, text);
    if (!mounted) return;
    setState(() => _adding = false);
    if (outcome is LeadOk) _add.clear();
  }

  Future<void> _closeTask(LeadTaskModel task) async {
    if (_closing) return;
    final actions = LeadActions.of(context, ref);
    setState(() => _closing = true);
    await actions.closeTask(task.id);
    if (mounted) setState(() => _closing = false);
  }

  void _reopenMenu(LeadTaskModel task) {
    final box = _reopenKey.currentContext?.findRenderObject();
    if (box is! RenderBox || !box.attached) return;
    final actions = LeadActions.of(context, ref);
    final at = box.localToGlobal(Offset(0, box.size.height));
    showCarbonMenuAt(context, at, [
      for (final g in task.goals)
        if (g.state == LeadGoalState.done)
          CarbonMenuItem(
            label: g.title,
            onPressed: () => unawaited(actions.reopenGoal(g.id)),
          ),
    ]);
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(focusedLeadStateProvider);
    final task = state?.taskById(widget.taskId);
    // A reconnect briefly yields no state at all; closing then would drop the
    // panel under a user who is reading or typing in it.
    if (state == null) {
      return const Center(
        child: CarbonLoading(size: CarbonLoadingSize.small),
      );
    }
    if (task == null) {
      _scheduleClose();
      return const SizedBox.shrink();
    }
    final t = CarbonTheme.of(context);
    final c = t.colors;
    final phone = widget.sheet;
    final detailAsync = ref.watch(focusedLeadTaskDetailProvider(task.id));
    final detail = detailAsync.value;
    final now = ref.watch(nowMinuteProvider).value ?? DateTime.now();
    final finished = leadTaskFinished(task);
    final done = task.state == LeadTaskState.done;

    final allGoals = detail?.goals ?? task.goals;
    final liveGoals = [
      for (final g in allGoals)
        if (g.state != LeadGoalState.dropped) g,
    ];
    // A goal the lead swapped for another stays visible, struck through, so
    // the swap can be followed; any other dropped goal is gone.
    final listedGoals = [
      for (final g in allGoals)
        if (g.state != LeadGoalState.dropped || g.replacedBy != null) g,
    ];
    final waitReason = leadWaitReason(state, task);
    final sessionWorker = leadWorkerForTask(state, task.id);
    final decisionsLive = state.liveFor(task.id);
    final decisionsEnded = state.endedFor(task.id);
    final projectLive = state.projectLive;
    final goalById = {for (final g in liveGoals) g.id: g};
    final approvals = [
      for (final a in state.approvals)
        if (a.taskId == task.id && a.state == LeadApprovalState.open) a,
    ];

    final bar = _TopBar(
      task: task,
      state: state,
      finished: finished,
      renaming: _renaming,
      renameController: _rename,
      renameFocus: _renameFocus,
      onCancelRename: _cancelRename,
      phone: phone,
      onSubmitRename: () => unawaited(_submitRename(task)),
      onStartRename: () {
        _rename.text = task.title;
        setState(() => _renaming = true);
      },
      onPauseResume: () => unawaited(_pauseOrResume(task)),
      onMoveUp: () =>
          unawaited(LeadActions.of(context, ref).moveUp(task.id)),
      onHowItsDone: () => unawaited(
        showLeadHowItsDone(context, taskIds: [task.id]),
      ),
      onCancel: () => unawaited(_cancelTask(task)),
      onClose: widget.onClose,
      onBack: widget.onBack,
    );

    final statusLine = done
        ? leadPanelDoneStatus(
            task.n,
            task.m,
            (detail?.finishedAt ?? task.finishedAt) == null
                ? null
                : clockTime(leadTime((detail?.finishedAt ?? task.finishedAt)!)),
          )
        : leadPanelStatus(leadStateWord(task.state), task.n, task.m);

    final workers = [
      for (final w in state.workers)
        if (w.taskId == task.id) w,
    ];

    Widget goalTrailing(LeadGoalModel g) {
      final secondary = _body(t, color: c.textSecondary);
      switch (g.state) {
        case LeadGoalState.done:
          final line = g.proofLine;
          return line == null || line.isEmpty
              ? const SizedBox.shrink()
              : Text(line, style: _mono(t));
        case LeadGoalState.active:
          LeadWorkerModel? worker;
          for (final w in workers) {
            if (w.running) {
              worker = w;
              break;
            }
          }
          if (worker != null && worker.inControl) {
            final held = worker;
            return Wrap(
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: CarbonSpacing.spacing04,
              children: [
                Text(kLeadStateInControl, style: secondary),
                CarbonLink(
                  label: kLeadReturn,
                  size: CarbonLinkSize.small,
                  button: true,
                  onPressed: () => unawaited(
                    LeadActions.of(context, ref).returnToLead(held.sessionId),
                  ),
                ),
              ],
            );
          }
          final held = task.questionWithLead;
          // The held question is the task's newest; only the goal whose agent
          // asked it is waiting on the lead.
          if (held != null &&
              ((held.goalId != null && held.goalId == g.id) ||
                  (held.workerId != null &&
                      worker?.sessionId == held.workerId))) {
            return Wrap(
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: CarbonSpacing.spacing04,
              children: [
                Text(kLeadStateLeadReadingQuestion, style: secondary),
                CarbonLink(
                  label: kLeadAnswerItYourself,
                  size: CarbonLinkSize.small,
                  button: true,
                  onPressed: () => unawaited(
                    LeadActions.of(context, ref).takeQuestion(held.id),
                  ),
                ),
              ],
            );
          }
          final waitingForAnswer = state.needsYou.any(
            (n) =>
                n.kind == LeadNeedsYouKind.workerQuestion &&
                n.resolvedAt == null &&
                (worker != null ? n.workerId == worker.sessionId : n.goalId == g.id),
          );
          final onStepIn = widget.onStepIn;
          return Wrap(
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: CarbonSpacing.spacing04,
            children: [
              if (waitingForAnswer)
                Text(kLeadStateWaitingForYou, style: secondary),
              if (onStepIn != null && worker != null)
                if (phone) ...[
                  // The answer is given from the card on the phone, so
                  // pointing at the computer would mislead.
                  if (!waitingForAnswer)
                    Text(kLeadStepInOnComputer, style: secondary),
                ] else
                  CarbonLink(
                    label: kLeadStepIn,
                    icon: const CarbonIcon(CarbonIcons.arrowRight),
                    size: CarbonLinkSize.small,
                    onPressed: () => onStepIn(worker!.sessionId),
                  ),
            ],
          );
        case LeadGoalState.open:
          LeadGoalModel? waiting;
          for (final id in g.dependsOn) {
            final d = goalById[id];
            if (d != null && d.state != LeadGoalState.done) {
              waiting = d;
              break;
            }
          }
          if (waiting == null && g.isMerge) {
            for (final o in liveGoals) {
              if (o.id != g.id &&
                  !o.isMerge &&
                  o.state != LeadGoalState.done) {
                waiting = o;
                break;
              }
            }
          }
          return waiting == null
              ? const SizedBox.shrink()
              : Text(leadWaitsOn(waiting.ref), style: secondary);
        case LeadGoalState.dropped:
        case LeadGoalState.unknown:
          return const SizedBox.shrink();
      }
    }

    final goalByIdAll = {for (final g in allGoals) g.id: g};

    Widget goalRow(LeadGoalModel g) {
      final markState = switch (g.state) {
        LeadGoalState.done => LeadTaskState.done,
        LeadGoalState.active => LeadTaskState.working,
        _ => LeadTaskState.queued,
      };
      final replacedBy = g.state == LeadGoalState.dropped
          ? goalByIdAll[g.replacedBy]
          : null;
      final struck = g.state == LeadGoalState.dropped;
      final row = Padding(
        padding: const EdgeInsets.symmetric(
          vertical: CarbonSpacing.spacing03,
          horizontal: CarbonSpacing.spacing03,
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.only(top: CarbonSpacing.spacing02),
              child: LeadGlyph(state: markState),
            ),
            const SizedBox(width: CarbonSpacing.spacing04),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    g.title,
                    style: struck
                        ? _body(t, color: c.textSecondary).copyWith(
                            decoration: TextDecoration.lineThrough,
                          )
                        : _body(t),
                  ),
                  if (struck && replacedBy != null)
                    CarbonLink(
                      label: leadReplacedBy(replacedBy.title),
                      size: CarbonLinkSize.small,
                      button: true,
                      onPressed: () => _revealGoal(replacedBy.id),
                    ),
                  if (g.assumed != null && g.assumed!.isNotEmpty)
                    Text(
                      leadAssumed(g.assumed!),
                      style: t.typography.helper.copyWith(
                        color: c.textHelper,
                      ),
                    ),
                  goalTrailing(g),
                  if (g.needsEvidence &&
                      (g.state == LeadGoalState.open ||
                          g.state == LeadGoalState.active))
                    Text(
                      kLeadNeedsFile,
                      style: t.typography.helper.copyWith(
                        color: c.textHelper,
                      ),
                    ),
                  if (g.state == LeadGoalState.done)
                    LeadEvidenceRows(taskId: task.id, goal: g),
                ],
              ),
            ),
          ],
        ),
      );
      return KeyedSubtree(
        key: _goalKey(g.id),
        child: phone && g.state == LeadGoalState.active
            ? ColoredBox(color: c.layerSelected01, child: row)
            : row,
      );
    }

    final doneGoals = [
      for (final g in liveGoals)
        if (g.state == LeadGoalState.done) g,
    ];
    final shownGoals = phone && !_doneOpen
        ? [
            for (final g in listedGoals)
              if (g.state != LeadGoalState.done) g,
          ]
        : listedGoals;

    final askedLabel = task.asked == 0
        ? null
        : leadAskedLabel(leadTime(task.asked), now);

    final body = Padding(
      padding: const EdgeInsets.all(CarbonSpacing.spacing05),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          if (task.noBranch) ...[
            Text(
              kLeadNoBranchTag,
              style: t.typography.helper.copyWith(color: c.textHelper),
            ),
            const SizedBox(height: CarbonSpacing.spacing02),
          ],
          if (task.link != null) ...[
            LeadIssueLink(link: task.link!),
            const SizedBox(height: CarbonSpacing.spacing03),
          ],
          if (askedLabel != null || task.areas.isNotEmpty) ...[
            if (phone)
              Text(
                [?askedLabel, ...task.areas].join(' · '),
                style: _body(t, color: c.textSecondary),
              )
            else
              Wrap(
                crossAxisAlignment: WrapCrossAlignment.center,
                spacing: CarbonSpacing.spacing03,
                runSpacing: CarbonSpacing.spacing02,
                children: [
                  if (askedLabel != null)
                    Text(askedLabel, style: _body(t, color: c.textSecondary)),
                  for (final a in task.areas)
                    CarbonTag(
                      label: a,
                      size: CarbonTagSize.small,
                      color: CarbonTagColor.gray,
                    ),
                ],
              ),
            const SizedBox(height: CarbonSpacing.spacing04),
          ],
          // A working task's goal glyphs already say how far it is.
          if (task.state != LeadTaskState.working)
            Text(statusLine, style: _body(t)),
          if (waitReason != null && waitReason is! LeadWaitPaused)
            Text(
              leadWaitLine(waitReason),
              style: _body(t, color: c.textSecondary),
            ),
          if (sessionWorker != null)
            Align(
              alignment: Alignment.centerLeft,
              child: CarbonLink(
                label: kLeadOpenSession,
                size: phone ? CarbonLinkSize.medium : CarbonLinkSize.small,
                button: true,
                onPressed: () {
                  // Closed first: the sheet covers the session it opens.
                  if (widget.sheet) widget.onClose();
                  openLeadWorkerSession(ref, sessionWorker.sessionId);
                },
              ),
            ),
          if (!done && !finished && task.now != null)
            Text(
              leadNowLine(
                task.now!.text,
                leadAgo(leadTime(task.now!.at), now),
              ),
              style: _body(t, color: c.textSecondary),
            ),
          if (task.wake != null && leadTaskActive(task)) ...[
            Wrap(
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: CarbonSpacing.spacing04,
              children: [
                Text(
                  leadWakeLine(
                    dayAwareTime(leadTime(task.wake!.dueAt), now: now),
                  ),
                  style: _body(t, color: c.textSecondary),
                ),
                CarbonLink(
                  label: kLeadCancelWake,
                  semanticLabel: kLeadCancelWakeAria,
                  size: CarbonLinkSize.small,
                  button: true,
                  onPressed: () => unawaited(
                    LeadActions.of(context, ref).cancelWake(task.id),
                  ),
                ),
              ],
            ),
            if (task.wake!.note.isNotEmpty)
              LeadSelectable(
                child: Text(
                  task.wake!.note,
                  style: _body(t, color: c.textSecondary),
                ),
              ),
          ],
          if (approvals.isNotEmpty) ...[
            const SizedBox(height: CarbonSpacing.spacing04),
            for (final a in approvals)
              Padding(
                padding: const EdgeInsets.only(
                  bottom: CarbonSpacing.spacing03,
                ),
                child: phone
                    ? LeadApprovalCard(
                        approval: a,
                        task: task,
                        inPanel: true,
                      )
                    : Row(
                        children: [
                          Expanded(
                            child: Text(
                              leadPanelApprovalLine(
                                _approvalGoal(a, goalById),
                                kLeadApprovalDefaultQuestion,
                              ),
                              style: _body(t),
                            ),
                          ),
                          const SizedBox(width: CarbonSpacing.spacing03),
                          CarbonLink(
                            label: kLeadAnswerIt,
                            size: CarbonLinkSize.small,
                            onPressed: () => widget.onAnswer(a.id),
                          ),
                        ],
                      ),
              ),
          ],
          const SizedBox(height: CarbonSpacing.spacing04),
          Semantics(
            container: true,
            label: kLeadGoalsAria,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              children: [
                if (phone && doneGoals.isNotEmpty)
                  Align(
                    alignment: Alignment.centerLeft,
                    child: CarbonDisclosureButton(
                      label: leadDoneToggle(doneGoals.length),
                      open: _doneOpen,
                      onPressed: () => setState(() => _doneOpen = !_doneOpen),
                    ),
                  ),
                for (final g in shownGoals) goalRow(g),
              ],
            ),
          ),
          if (decisionsLive.isNotEmpty ||
              decisionsEnded.isNotEmpty ||
              projectLive.isNotEmpty) ...[
            const SizedBox(height: CarbonSpacing.spacing04),
            Semantics(
              container: true,
              label: kLeadDecisionsAria,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Align(
                    alignment: Alignment.centerLeft,
                    child: CarbonDisclosureButton(
                      label: leadDecisionsLink(
                        here: decisionsLive.length,
                        project: projectLive.length,
                      ),
                      size: CarbonButtonSize.small,
                      open: _decisionsOpen,
                      onPressed: () =>
                          setState(() => _decisionsOpen = !_decisionsOpen),
                    ),
                  ),
                  if (_decisionsOpen &&
                      (decisionsLive.isNotEmpty || decisionsEnded.isNotEmpty))
                    LeadDecisionList(
                      live: decisionsLive,
                      ended: decisionsEnded,
                      mode: LeadDecisionListMode.task,
                    ),
                  if (_decisionsOpen && projectLive.isNotEmpty)
                    Align(
                      alignment: Alignment.centerLeft,
                      child: CarbonLink(
                        label: leadDecisionsFromProject(projectLive.length),
                        size: CarbonLinkSize.small,
                        button: true,
                        onPressed: () {
                          final session = ref.read(activeSessionProvider);
                          if (session != null) {
                            openLeadTodos(context, ref, session.id);
                          }
                        },
                      ),
                    ),
                ],
              ),
            ),
          ],
          if (detailAsync.hasError && detail == null) ...[
            const SizedBox(height: CarbonSpacing.spacing02),
            Text(
              kLeadCouldNotReach,
              style: t.typography.helper.copyWith(color: c.textHelper),
            ),
          ],
          if (done) ...[
            const SizedBox(height: CarbonSpacing.spacing04),
            _DoneBranch(task: task, state: state),
            Wrap(
              spacing: CarbonSpacing.spacing05,
              children: [
                // A project-folder task leaves no branch of its own, so
                // there is no diff to open.
                if (!task.noBranch)
                  CarbonLink(
                    label: kLeadOpenTheDiff,
                    size: CarbonLinkSize.small,
                    onPressed: () => openLeadTaskDiff(ref, state, task.id),
                  ),
              ],
            ),
          ],
          if (!finished) ...[
            const SizedBox(height: CarbonSpacing.spacing04),
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: CarbonTextInput(
                    controller: _add,
                    placeholder: kLeadAddToTask,
                    semanticLabel: kLeadAddToTaskAria,
                    maxLines: 4,
                    minLines: 1,
                    textCapitalization: TextCapitalization.sentences,
                  ),
                ),
                const SizedBox(width: CarbonSpacing.spacing03),
                CarbonButton.iconOnly(
                  icon: const CarbonIcon(CarbonIcons.send),
                  semanticLabel: kLeadAddToTaskAria,
                  kind: CarbonButtonKind.ghost,
                  onPressed: _adding ? null : () => unawaited(_addToTask(task)),
                ),
              ],
            ),
          ],
          if (finished) ...[
            const SizedBox(height: CarbonSpacing.spacing04),
            Wrap(
              spacing: CarbonSpacing.spacing03,
              runSpacing: CarbonSpacing.spacing03,
              children: [
                if (done)
                  KeyedSubtree(
                    key: _reopenKey,
                    child: CarbonButton(
                      label: kLeadReopenGoal,
                      kind: CarbonButtonKind.secondary,
                      onPressed: doneGoals.isEmpty
                          ? null
                          : () => _reopenMenu(task),
                    ),
                  ),
                CarbonButton(
                  label: kLeadCloseTask,
                  kind: CarbonButtonKind.primary,
                  onPressed: _closing ? null : () => unawaited(_closeTask(task)),
                ),
              ],
            ),
            if (task.closesAt != null)
              Padding(
                padding: const EdgeInsets.only(top: CarbonSpacing.spacing03),
                child: Text(
                  leadClosesOn(leadCloseDay(leadTime(task.closesAt!), now)),
                  style: t.typography.helper.copyWith(color: c.textHelper),
                ),
              ),
            _ClosePreview(task: task, state: state),
          ],
        ],
      ),
    );

    final panel = Semantics(
      container: true,
      label: leadTaskAria(task.title),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          bar,
          Flexible(child: SingleChildScrollView(child: body)),
        ],
      ),
    );
    if (phone) return ColoredBox(color: c.layer01, child: panel);
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.escape):
            widget.onBack ?? widget.onClose,
      },
      child: Focus(focusNode: _panelFocus, child: panel),
    );
  }

  static List<String> _branchNames(Object? raw) => switch (raw) {
    final List<Object?> l => [
      for (final b in l)
        if (b is String) b,
    ],
    final String b when b.isNotEmpty => [b],
    _ => const [],
  };

  /// Null for a worker's own request, which belongs to no goal.
  static String? _approvalGoal(
    LeadApprovalModel a,
    Map<String, LeadGoalModel> goals,
  ) {
    final g = a.goalId == null ? null : goals[a.goalId];
    if (g == null) return null;
    return g.isMerge ? leadMergeLabel(g.into) : g.title;
  }
}

/// Where a finished task's work is: its branch and, when one was opened, the
/// pull request.
class _DoneBranch extends StatelessWidget {
  const _DoneBranch({required this.task, required this.state});

  final LeadTaskModel task;
  final LeadStateModel state;

  String? _branch() {
    final own = task.newBranch;
    if (own != null && own.isNotEmpty) return own;
    for (final w in state.workers) {
      if (w.taskId == task.id && w.branch != null && w.branch!.isNotEmpty) {
        return w.branch;
      }
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final branch = _branch();
    final prUrl = task.pr?.url;
    final uri = prUrl == null ? null : Uri.tryParse(prUrl);
    final openable = uri != null && (uri.scheme == 'https' || uri.scheme == 'http');
    if (branch == null && task.areas.isEmpty && !openable) {
      return const SizedBox.shrink();
    }
    final t = CarbonTheme.of(context);
    return Padding(
      padding: const EdgeInsets.only(bottom: CarbonSpacing.spacing03),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          if (branch != null || task.areas.isNotEmpty)
            Text(
              leadDoneWhere(branch, task.areas),
              style: _body(t, color: t.colors.textSecondary),
            ),
          if (openable)
            CarbonLink(
              label: kLeadOpenPr,
              size: CarbonLinkSize.small,
              onPressed: () => unawaited(openExternalUrl(context, prUrl!)),
            ),
        ],
      ),
    );
  }
}

class _ClosePreview extends ConsumerWidget {
  const _ClosePreview({required this.task, required this.state});

  final LeadTaskModel task;
  final LeadStateModel state;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final preview = ref
        .watch(
          leadClosePreviewProvider((
            taskId: task.id,
            workerSig: leadWorkerSig(state, task.id),
          )),
        )
        .value;
    if (preview == null) return const SizedBox.shrink();
    final line = leadClosePreviewLine(
      removable: preview.removable,
      branchesKept: preview.branchesKept.length,
      uncommitted: preview.keptFor(LeadCopyKeptReason.uncommitted),
      notOnBranch: preview.keptFor(LeadCopyKeptReason.noBranch),
    );
    if (line == null) return const SizedBox.shrink();
    final t = CarbonTheme.of(context);
    return Padding(
      padding: const EdgeInsets.only(top: CarbonSpacing.spacing03),
      child: Text(
        line,
        style: t.typography.helper.copyWith(color: t.colors.textHelper),
      ),
    );
  }
}

class _TopBar extends StatelessWidget {
  const _TopBar({
    required this.task,
    required this.state,
    required this.finished,
    required this.renaming,
    required this.renameController,
    required this.renameFocus,
    required this.onCancelRename,
    required this.phone,
    required this.onSubmitRename,
    required this.onStartRename,
    required this.onPauseResume,
    required this.onMoveUp,
    required this.onHowItsDone,
    required this.onCancel,
    required this.onClose,
    required this.onBack,
  });

  final LeadTaskModel task;
  final LeadStateModel state;
  final bool finished;
  final bool renaming;
  final TextEditingController renameController;
  final FocusNode renameFocus;
  final VoidCallback onCancelRename;
  final bool phone;
  final VoidCallback onSubmitRename;
  final VoidCallback onStartRename;
  final VoidCallback onPauseResume;
  final VoidCallback onMoveUp;
  final VoidCallback onHowItsDone;
  final VoidCallback onCancel;
  final VoidCallback onClose;
  final VoidCallback? onBack;

  bool get _first {
    for (final other in state.tasks) {
      if (other.id != task.id &&
          leadTaskActive(other) &&
          other.order < task.order) {
        return false;
      }
    }
    return true;
  }

  @override
  Widget build(BuildContext context) {
    final t = CarbonTheme.of(context);
    final c = t.colors;
    final paused = task.state == LeadTaskState.paused;
    return Padding(
      padding: const EdgeInsets.only(
        left: CarbonSpacing.spacing05,
        right: CarbonSpacing.spacing03,
        top: CarbonSpacing.spacing03,
      ),
      child: Row(
        children: [
          if (onBack != null) ...[
            CarbonButton.iconOnly(
              icon: const CarbonIcon(CarbonIcons.arrowLeft),
              semanticLabel: kLeadBackToTasks,
              kind: CarbonButtonKind.ghost,
              onPressed: onBack,
            ),
            const SizedBox(width: CarbonSpacing.spacing02),
          ],
          Expanded(
            child: renaming
                ? CallbackShortcuts(
                    bindings: {
                      const SingleActivator(LogicalKeyboardKey.escape):
                          onCancelRename,
                    },
                    child: CarbonTextInput(
                      controller: renameController,
                      focusNode: renameFocus,
                      semanticLabel: kLeadRename,
                      autofocus: true,
                      textInputAction: TextInputAction.done,
                      onSubmitted: (_) => onSubmitRename(),
                    ),
                  )
                : Text(
                    task.title,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: t.typography.headingLarge.copyWith(
                      color: c.textPrimary,
                    ),
                  ),
          ),
          if (!finished) ...[
            const SizedBox(width: CarbonSpacing.spacing03),
            CarbonButton(
              label: paused ? kLeadResume : kLeadPause,
              kind: CarbonButtonKind.ghost,
              onPressed: onPauseResume,
            ),
          ],
          CarbonOverflowMenu(
            semanticLabel: phone ? kLeadTaskMenuAriaPhone : kLeadTaskMenuAria,
            entries: [
              CarbonMenuItem(label: kLeadRename, onPressed: onStartRename),
              CarbonMenuItem(
                label: kLeadMoveUp,
                onPressed: finished || _first ? null : onMoveUp,
              ),
              CarbonMenuItem(
                label: kLeadShowHowItsDone,
                onPressed: onHowItsDone,
              ),
              if (!finished)
                CarbonMenuItem(
                  label: kLeadCancelTask,
                  kind: CarbonMenuItemKind.danger,
                  onPressed: onCancel,
                ),
            ],
          ),
          CarbonButton.iconOnly(
            icon: const CarbonIcon(CarbonIcons.close),
            semanticLabel: phone ? kLeadClosePanelAriaPhone : kLeadClosePanelAria,
            kind: CarbonButtonKind.ghost,
            onPressed: onClose,
          ),
        ],
      ),
    );
  }
}

/// Presents the task panel as the phone's sheet.
Future<void> showLeadTaskSheet(
  BuildContext context, {
  required String taskId,
}) => showCarbonModal<void>(
  context,
  presentation: const CarbonBottomSheetPresentation(),
  builder: (sheetContext) => LeadTaskPanel(
    taskId: taskId,
    sheet: true,
    onClose: () => Navigator.of(sheetContext).pop(),
    onAnswer: (_) => Navigator.of(sheetContext).pop(),
  ),
);
