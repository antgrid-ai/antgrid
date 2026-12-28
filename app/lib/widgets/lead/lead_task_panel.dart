import 'dart:async';

import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/services.dart'
    show LogicalKeyboardKey, TextCapitalization, TextInputAction;
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../lead/lead_drafts.dart';
import '../../lead/lead_open_task.dart' show openLeadDecisions;
import '../../lead/lead_strings.dart';
import '../../lead/lead_tasks_strings.dart';
import '../../lead/lead_time.dart';
import '../../lead/lead_ui_api.dart';
import '../../models/lead_state.dart';
import '../../models/lead_tasks_view.dart';
import '../../providers/lead_answer.dart';
import '../../providers/lead_done.dart';
import '../../providers/now_ticker.dart';
import '../../util/relative_time.dart';
import '../carbon_confirm.dart';
import '../carbon_disclosure_button.dart';
import '../composer/composer_summary.dart' show measureTextWidth;
import 'lead_answer_section.dart';
import 'lead_approval_card.dart';
import 'lead_decision_list.dart';
import 'lead_done_page.dart';
import 'lead_evidence_rows.dart';
import 'lead_glyph.dart';
import 'lead_issue_link.dart';
import 'lead_mark_done_dialog.dart';
import 'lead_pause_task_dialog.dart';
import 'lead_selectable.dart';
import 'lead_stop_line.dart';
import 'lead_task_ledger.dart' show showLeadHowItsDone;

TextStyle _body(CarbonThemeData t, {Color? color}) =>
    t.typography.body.copyWith(color: color ?? t.colors.textPrimary);

TextStyle _mono(CarbonThemeData t, {Color? color}) =>
    t.typography.code.copyWith(color: color ?? t.colors.textSecondary);

/// Why the Lead itself changed [g], or null. A swapped goal has none of its
/// own: its successor says why, and what it still carries is an earlier reason.
String? _goalChange(LeadGoalModel g) {
  final why = g.changedBecause;
  if (why == null || why.isEmpty) return null;
  if (g.state == LeadGoalState.dropped) {
    return g.replacedBy == null ? leadGoalDropped(why) : null;
  }
  return g.replaces == null ? leadGoalAdded(why) : leadGoalChanged(why);
}

/// One task in full: its goals, what it is doing now, and the controls for it;
/// or, once it is closed, what the done record keeps of it. It shows in the
/// Tasks tab, over the list.
class LeadTaskPanel extends ConsumerStatefulWidget {
  const LeadTaskPanel({
    super.key,
    required this.sessionId,
    required this.taskId,
    required this.onBack,
    required this.onAnswer,
    this.onStepIn,
    this.focusNode,
  });

  /// The Lead chat whose Tasks tab this is in.
  final String sessionId;
  final String taskId;

  /// Returns to the list; Escape and a task that leaves the state do too.
  final VoidCallback onBack;

  /// Called with the approval id; the card to answer is in the chat.
  final void Function(String approvalId) onAnswer;

  /// Null hides every Step in control.
  final void Function(String workerSessionId)? onStepIn;

  /// Lets the tab move keyboard focus onto the page.
  final FocusNode? focusNode;

  @override
  ConsumerState<LeadTaskPanel> createState() => _LeadTaskPanelState();
}

class _LeadTaskPanelState extends ConsumerState<LeadTaskPanel> {
  late final LeadDrafts _drafts = ref.read(leadDraftsProvider);
  late final TextEditingController _add = TextEditingController(
    text: _drafts.messageFor(widget.sessionId, widget.taskId),
  );
  final TextEditingController _rename = TextEditingController();
  final GlobalKey _reopenKey = GlobalKey();
  bool _renaming = false;
  bool _adding = false;
  bool _closing = false;
  bool _doneOpen = false;
  bool _decisionsOpen = false;
  bool _backScheduled = false;

  /// The task's title while it was still in the state, so its page keeps a
  /// heading while the record of its close loads.
  ({String taskId, String title})? _lastTitle;

  /// What the page was last built from. A reconnect briefly yields no state,
  /// and dropping the page then would lose the reader's place in it.
  LeadStateModel? _lastState;
  LeadTaskDetailModel? _lastDetail;

  /// The last answered preview. A change on the task asks again, and dropping
  /// the text meanwhile would move the buttons under the pointer.
  ({String taskId, LeadClosePreviewView view})? _lastPreview;
  final Map<String, GlobalKey> _goalKeys = {};

  final FocusNode _renameFocus = FocusNode();
  bool _renameHadFocus = false;

  @override
  void initState() {
    super.initState();
    _add.addListener(
      () => _drafts.setMessage(widget.sessionId, widget.taskId, _add.text),
    );
    _renameFocus.addListener(_onRenameFocus);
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
    _renameFocus.removeListener(_onRenameFocus);
    _renameFocus.dispose();
    _add.dispose();
    _rename.dispose();
    super.dispose();
  }

  GlobalKey _goalKey(String id) => _goalKeys.putIfAbsent(id, GlobalKey.new);

  void _revealGoal(String id) {
    final target = _goalKeys[id]?.currentContext;
    if (target != null) Scrollable.ensureVisible(target);
  }

  void _scheduleBack() {
    if (_backScheduled) return;
    _backScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) widget.onBack();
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

  Future<void> _sendMessage(LeadTaskModel task) async {
    final text = _add.text.trim();
    if (text.isEmpty || _adding) return;
    final actions = LeadActions.of(context, ref);
    setState(() => _adding = true);
    final outcome = await actions.messageTask(task, text);
    // The page may have gone while it sent, and its draft must go with it.
    if (outcome is LeadOk &&
        _drafts.messageFor(widget.sessionId, task.id).trim() == text) {
      _drafts.setMessage(widget.sessionId, task.id, '');
    }
    if (!mounted) return;
    setState(() => _adding = false);
    if (outcome is LeadOk) _add.clear();
  }

  /// Closes the task, asking first only when that would drop something the
  /// user has not answered.
  Future<void> _closeTask(LeadStateModel state, LeadTaskModel task) async {
    if (_closing) return;
    final actions = LeadActions.of(context, ref);
    final container = ref.container;
    setState(() => _closing = true);
    try {
      final (:asks, :preview) = await leadCloseAsks(container, state, task.id);
      if (asks.isNotEmpty) {
        if (!mounted) return;
        final go = await showLeadMarkDoneDialog(
          context,
          state: state,
          task: task,
          asks: asks,
          preview: preview ?? _lastPreview?.view,
        );
        if (!go) return;
      }
      await actions.closeTask(task.id);
    } finally {
      if (mounted) setState(() => _closing = false);
    }
  }

  LeadClosePreviewView? _preview(LeadStateModel state, String taskId) {
    final answer = ref.watch(
      leadClosePreviewProvider(leadClosePreviewKey(state, taskId)),
    );
    final view = answer.value;
    if (view != null) _lastPreview = (taskId: taskId, view: view);
    if (answer.isLoading && _lastPreview?.taskId == taskId) {
      return _lastPreview!.view;
    }
    return view;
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
    final live = ref.watch(focusedLeadStateProvider);
    final state = live ?? _lastState;
    if (state == null) {
      return const Center(
        child: CarbonLoading(size: CarbonLoadingSize.small),
      );
    }
    _lastState = state;
    final task = state.taskById(widget.taskId);
    if (task == null) return _closedTask();
    _lastTitle = (taskId: task.id, title: task.title);
    final t = CarbonTheme.of(context);
    final c = t.colors;
    final phone = leadIsPhone(context);
    final detailAsync = ref.watch(focusedLeadTaskDetailProvider(task.id));
    final held = _lastDetail?.id == task.id ? _lastDetail : null;
    final detail =
        detailAsync.value ??
        (live == null || detailAsync.isLoading ? held : null);
    _lastDetail = detail;
    final now = ref.watch(nowMinuteProvider).value ?? DateTime.now();
    final finished = leadTaskFinished(task);
    final done = task.state == LeadTaskState.done;
    final preview = finished ? _preview(state, task.id) : null;
    final answer = task.hasAnswer
        ? ref.watch(leadAnswerProvider(task.id))
        : null;

    final allGoals = detail?.goals ?? task.goals;
    final liveGoals = [
      for (final g in allGoals)
        if (g.state != LeadGoalState.dropped) g,
    ];
    // A goal the lead swapped for another stays visible, struck through, so
    // the swap can be followed, and so does one the lead dropped for its own
    // reason, which the user is told nowhere else; any other dropped goal is
    // gone.
    final listedGoals = [
      for (final g in allGoals)
        if (g.state != LeadGoalState.dropped ||
            g.replacedBy != null ||
            _goalChange(g) != null)
          g,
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
      onBack: widget.onBack,
    );

    final statusLine = leadPanelStatus(
      leadTaskStateWord(task),
      task.n,
      task.m,
    );

    final workers = [
      for (final w in state.workers)
        if (w.taskId == task.id) w,
    ];

    Widget goalTrailing(LeadGoalModel g) {
      final secondary = _body(t, color: c.textSecondary);
      switch (g.state) {
        case LeadGoalState.done:
          final line = g.proofLine;
          // The line sums up what the answer says in full. That the user waived
          // the proof is in no answer.
          return line == null ||
                  line.isEmpty ||
                  (!g.waived &&
                      answer != null &&
                      leadAnswerCovers(answer, goal: g.title))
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
      final change = _goalChange(g);
      final row = Padding(
        padding: EdgeInsets.symmetric(
          vertical: CarbonSpacing.spacing03,
          // Inset for the active goal's fill; a finished task has none.
          horizontal: finished ? 0 : CarbonSpacing.spacing03,
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.only(top: CarbonSpacing.spacing02),
              child: LeadGlyph(
                state: markState,
                semanticLabel: leadGoalStateWord(g.state),
              ),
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
                  if (change != null)
                    Text(
                      change,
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
    // The goals are what a finished task is reviewed by, so they stay open.
    final foldDone = phone && !done;
    bool folded(LeadGoalModel g) =>
        foldDone && !_doneOpen && g.state == LeadGoalState.done;

    final openSession = sessionWorker == null
        ? null
        : CarbonLink(
            label: kLeadOpenSession,
            size: phone ? CarbonLinkSize.medium : CarbonLinkSize.small,
            button: true,
            onPressed: () =>
                openLeadWorkerSession(ref, sessionWorker.sessionId),
          );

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
          if (!finished && (askedLabel != null || task.areas.isNotEmpty)) ...[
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
          if (finished) ...[
            LeadStatusHeading(
              glyph: LeadGlyph.task(task),
              text: statusLine,
            ),
            if (task.finishedAt case final at?)
              Padding(
                padding: const EdgeInsets.only(top: CarbonSpacing.spacing02),
                child: Text(
                  (done ? leadFinishedAt : leadCancelledOn)(
                    leadDayAt(leadTime(at), now),
                  ),
                  style: _body(t, color: c.textSecondary),
                ),
              ),
          ] else if (task.state != LeadTaskState.working)
            Text(statusLine, style: _body(t)),
          if (waitReason != null && waitReason is! LeadWaitPaused)
            Text(
              leadWaitLine(waitReason),
              style: _body(t, color: c.textSecondary),
            ),
          if (!done) ?openSession,
          if (!finished && task.now != null)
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
          if (task.hasAnswer) ...[
            const SizedBox(height: CarbonSpacing.spacing06),
            LeadAnswerSection(
              taskId: task.id,
              goals: [for (final g in allGoals) g.title],
            ),
            const SizedBox(height: CarbonSpacing.spacing03),
          ],
          const SizedBox(height: CarbonSpacing.spacing04),
          Semantics(
            container: true,
            label: kLeadGoalsAria,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              children: [
                if (foldDone && doneGoals.isNotEmpty)
                  Align(
                    alignment: Alignment.centerLeft,
                    child: CarbonDisclosureButton(
                      label: leadDoneToggle(doneGoals.length),
                      open: _doneOpen,
                      onPressed: () => setState(() => _doneOpen = !_doneOpen),
                    ),
                  ),
                for (final g in listedGoals) ...[
                  if (!folded(g)) goalRow(g),
                  // Outlives the fold of its goal: the task waits here
                  // exactly once that goal is done.
                  if (leadStopAfter(allGoals, g) case final stop? when !finished)
                    LeadStopLine(stop: stop),
                ],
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
                        onPressed: () =>
                            openLeadDecisions(context, ref, widget.sessionId),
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
                    onPressed: () => openLeadTaskDiff(ref, state, task.id),
                  ),
                ?openSession,
              ],
            ),
          ],
          if (leadTaskTakesMessages(task)) ...[
            const SizedBox(height: CarbonSpacing.spacing04),
            Row(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                Expanded(
                  child: CarbonTextInput(
                    controller: _add,
                    label: done ? kLeadFollowUpField : kLeadAddToTaskAria,
                    placeholder: done && !task.isAnswered
                        ? kLeadAskOnFinished
                        : null,
                    maxLines: 4,
                    minLines: 1,
                    textCapitalization: TextCapitalization.sentences,
                  ),
                ),
                const SizedBox(width: CarbonSpacing.spacing03),
                CarbonButton.iconOnly(
                  icon: const CarbonIcon(CarbonIcons.send),
                  semanticLabel: done ? kLeadQuestionSend : kLeadAddToTaskAria,
                  kind: CarbonButtonKind.ghost,
                  onPressed: _adding
                      ? null
                      : () => unawaited(_sendMessage(task)),
                ),
              ],
            ),
          ],
          if (finished) ...[
            const LeadPageRule(),
            _CloseActions(
              label: leadCloseLabel(task, preview),
              deletes: preview == null
                  ? null
                  : leadClosePreviewText(task, preview),
              closesLine: leadClosesLine(task, preview, now),
              fill: phone,
              onClose: _closing
                  ? null
                  : () => unawaited(_closeTask(state, task)),
              reopenKey: _reopenKey,
              reopens: done,
              onReopen: doneGoals.isEmpty ? null : () => _reopenMenu(task),
            ),
          ],
        ],
      ),
    );

    return _shell(title: task.title, bar: bar, body: body);
  }

  /// The page of a task the state no longer carries: what the done record keeps
  /// of it, whether it was opened from there or closed while on screen.
  Widget _closedTask() {
    final record = ref.watch(leadDoneRecordProvider(widget.taskId));
    final found = record.value;
    if (found == null && !record.isLoading && !record.hasError) {
      _scheduleBack();
      // Still focusable, so the tab can tell the focus was on this page.
      return _focusable(const SizedBox.shrink());
    }
    final last = _lastTitle;
    final title =
        found?.title ?? (last?.taskId == widget.taskId ? last!.title : '');
    return _shell(
      title: title,
      bar: _PanelBar(
        onBack: widget.onBack,
        title: _PanelTitle(title),
      ),
      body: found != null
          ? LeadDoneTaskBody(record: found)
          : Padding(
              padding: const EdgeInsets.all(CarbonSpacing.spacing05),
              child: record.hasError
                  ? CarbonInlineLoading(
                      status: CarbonInlineLoadingStatus.error,
                      description: kLeadCouldNotReach,
                      retryLabel: kLeadRetry,
                      onRetry: () => unawaited(
                        ref.read(leadDoneLogProvider.notifier).retry(),
                      ),
                    )
                  : const Center(
                      child: CarbonLoading(size: CarbonLoadingSize.small),
                    ),
            ),
    );
  }

  Widget _shell({
    required String title,
    required Widget bar,
    required Widget body,
  }) => _focusable(
    Semantics(
      container: true,
      label: leadTaskAria(title),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          bar,
          Expanded(child: SingleChildScrollView(child: body)),
        ],
      ),
    ),
  );

  Widget _focusable(Widget child) => CallbackShortcuts(
    bindings: {
      const SingleActivator(LogicalKeyboardKey.escape): widget.onBack,
    },
    child: Focus(
      focusNode: widget.focusNode,
      skipTraversal: true,
      child: child,
    ),
  );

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
    final pr = LeadPrLink.forUrl(task.pr?.url);
    if (branch == null && task.areas.isEmpty && pr == null) {
      return const SizedBox.shrink();
    }
    final t = CarbonTheme.of(context);
    return Padding(
      padding: const EdgeInsets.only(bottom: CarbonSpacing.spacing02),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        spacing: CarbonSpacing.spacing02,
        children: [
          if (branch != null || task.areas.isNotEmpty)
            Text(leadDoneWhere(branch, task.areas), style: _body(t)),
          ?pr,
        ],
      ),
    );
  }
}

/// The buttons that end a finished task, under what they delete.
class _CloseActions extends StatelessWidget {
  const _CloseActions({
    required this.label,
    required this.deletes,
    required this.closesLine,
    required this.fill,
    required this.onClose,
    required this.reopenKey,
    required this.reopens,
    required this.onReopen,
  });

  final String label;

  /// Null when closing deletes nothing, or while that is not known.
  final String? deletes;
  final String? closesLine;

  /// Share the full width, as on the phone.
  final bool fill;
  final VoidCallback? onClose;

  /// Anchors the menu of goals.
  final GlobalKey reopenKey;
  final bool reopens;
  final VoidCallback? onReopen;

  @override
  Widget build(BuildContext context) {
    final t = CarbonTheme.of(context);
    final size = fill ? CarbonButtonSize.large : CarbonButtonSize.medium;
    final close = CarbonButton(
      label: label,
      size: size,
      expand: fill,
      onPressed: onClose,
    );
    final reopen = KeyedSubtree(
      key: reopenKey,
      child: CarbonButton(
        label: kLeadReopenGoal,
        kind: CarbonButtonKind.tertiary,
        size: size,
        expand: fill,
        onPressed: onReopen,
      ),
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (deletes != null) ...[
          Text(deletes!, style: _body(t, color: t.colors.textSecondary)),
          const SizedBox(height: CarbonSpacing.spacing04),
        ],
        if (!fill)
          Wrap(
            spacing: CarbonSpacing.spacing03,
            runSpacing: CarbonSpacing.spacing03,
            children: [close, if (reopens) reopen],
          )
        else if (!reopens)
          close
        else
          LayoutBuilder(
            builder: (context, constraints) =>
                _fitsBeside(context, t, constraints.maxWidth)
                ? CarbonButtonSet(
                    alignment: CarbonButtonSetAlignment.fill,
                    children: [close, reopen],
                  )
                // Not left to the set, which stacks its last button on top.
                : Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    mainAxisSize: MainAxisSize.min,
                    spacing: CarbonBorders.hairline,
                    children: [close, reopen],
                  ),
          ),
        if (closesLine != null)
          Padding(
            padding: const EdgeInsets.only(top: CarbonSpacing.spacing04),
            child: Text(
              closesLine!,
              style: t.typography.helper.copyWith(
                color: t.colors.textSecondary,
              ),
            ),
          ),
      ],
    );
  }

  /// Whether both labels fit on one line in half of [width] each.
  bool _fitsBeside(BuildContext context, CarbonThemeData t, double width) {
    final room =
        (width - CarbonBorders.hairline) / 2 - 2 * CarbonSpacing.spacing05;
    final style = DefaultTextStyle.of(context).style.merge(t.typography.control);
    return [
      label,
      kLeadReopenGoal,
    ].every((text) => measureTextWidth(context, text, style) <= room);
  }
}

/// The page's header row: the way back, the title and the task's own controls.
class _PanelBar extends StatelessWidget {
  const _PanelBar({
    required this.onBack,
    required this.title,
    this.actions = const [],
  });

  final VoidCallback onBack;
  final Widget title;
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(
      left: CarbonSpacing.spacing05,
      right: CarbonSpacing.spacing03,
      top: CarbonSpacing.spacing03,
    ),
    child: Row(
      children: [
        CarbonButton.iconOnly(
          icon: const CarbonIcon(CarbonIcons.arrowLeft),
          semanticLabel: kLeadBackToTasks,
          kind: CarbonButtonKind.ghost,
          onPressed: onBack,
        ),
        const SizedBox(width: CarbonSpacing.spacing02),
        Expanded(child: title),
        ...actions,
      ],
    ),
  );
}

class _PanelTitle extends StatelessWidget {
  const _PanelTitle(this.text);

  final String text;

  @override
  Widget build(BuildContext context) {
    final t = CarbonTheme.of(context);
    return Text(
      text,
      maxLines: 2,
      overflow: TextOverflow.ellipsis,
      style: t.typography.headingLarge.copyWith(color: t.colors.textPrimary),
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
  final VoidCallback onBack;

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
    final paused = task.state == LeadTaskState.paused;
    return _PanelBar(
      onBack: onBack,
      title: renaming
          ? CallbackShortcuts(
              bindings: {
                const SingleActivator(LogicalKeyboardKey.escape):
                    onCancelRename,
              },
              child: CarbonTextInput(
                controller: renameController,
                focusNode: renameFocus,
                label: kLeadTaskTitleField,
                autofocus: true,
                textInputAction: TextInputAction.done,
                onSubmitted: (_) => onSubmitRename(),
              ),
            )
          : _PanelTitle(task.title),
      actions: [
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
      ],
    );
  }
}
