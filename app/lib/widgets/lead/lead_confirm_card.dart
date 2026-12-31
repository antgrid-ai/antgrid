import 'dart:async';

import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/gestures.dart' show HitTestResult;
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../lead/lead_primary.dart';
import '../../lead/lead_strings.dart';
import '../../lead/lead_ui_api.dart';
import '../../models/lead_state.dart';
import '../carbon_disclosure_button.dart';
import 'lead_decision_list.dart';
import 'lead_stop_line.dart';
import 'lead_task_card_row.dart' show leadByline;
import 'lead_worker_settings.dart';

/// The draft task as the lead read it: what it will do, with every goal the
/// user can still change before pressing Start.
///
/// Reads everything from the draft the frame carries, so it never asks the
/// bridge for the task.
class LeadConfirmCard extends ConsumerStatefulWidget {
  const LeadConfirmCard({
    super.key,
    required this.task,
    required this.full,
    this.holdsPrimary = true,
  });

  /// A draft: [LeadTaskModel.draft] is non-null.
  final LeadTaskModel task;

  /// False draws the compact card, which expands to the full one in place.
  final bool full;

  /// False draws the buttons a step quieter, because something else on screen
  /// holds the chat's one primary button.
  final bool holdsPrimary;

  @override
  ConsumerState<LeadConfirmCard> createState() => _LeadConfirmCardState();
}

class _LeadConfirmCardState extends ConsumerState<LeadConfirmCard> {
  late bool _expanded = widget.full;
  bool _busy = false;
  bool _starting = false;
  bool _discarding = false;
  bool _renaming = false;
  bool _addingGoal = false;
  bool _decisionsOpen = false;
  String? _editingGoalId;
  bool _pickingBase = false;
  List<String>? _branches;
  Map<String, ({String title, bool running})> _branchOwners = const {};
  bool _branchesLoading = false;
  bool _branchesFailed = false;
  int _basePicks = 0;

  @override
  void didUpdateWidget(LeadConfirmCard old) {
    super.didUpdateWidget(old);
    if (widget.full && !old.full) _expanded = true;
  }

  /// Runs one request with every button disabled until it answers. The result
  /// is dropped when the card went away meanwhile.
  Future<bool> _run(
    Future<LeadOutcome> Function(LeadActions a) send,
  ) async {
    if (_busy) return false;
    final actions = LeadActions.of(context, ref);
    setState(() => _busy = true);
    final outcome = await send(actions);
    if (!mounted) return false;
    setState(() => _busy = false);
    return outcome is LeadOk;
  }

  Future<void> _rename(String text) async {
    final title = text.trim();
    final draft = widget.task.draft;
    if (title.isEmpty || draft == null || title == draft.title) {
      setState(() => _renaming = false);
      return;
    }
    final ok = await _run((a) => a.editDraft(widget.task.id, title: title));
    if (ok && mounted) setState(() => _renaming = false);
  }

  Future<void> _editGoal(LeadGoalModel g, String text) async {
    final title = text.trim();
    if (title.isEmpty || title == g.title) {
      setState(() => _editingGoalId = null);
      return;
    }
    final ok = await _run(
      (a) => a.editDraft(
        widget.task.id,
        goalEdits: [(goalId: g.id, title: title)],
      ),
    );
    if (ok && mounted) setState(() => _editingGoalId = null);
  }

  Future<void> _addGoal(String text) async {
    final goal = text.trim();
    if (goal.isEmpty) {
      setState(() => _addingGoal = false);
      return;
    }
    final ok = await _run((a) => a.addGoal(widget.task.id, goal));
    if (ok && mounted) setState(() => _addingGoal = false);
  }

  /// Opens the picker and reads the branches then, so a card that is only
  /// looked at sends nothing.
  Future<void> _pickBase() async {
    if (_busy) return;
    final actions = LeadActions.of(context, ref);
    setState(() {
      _pickingBase = true;
      _renaming = false;
      _editingGoalId = null;
      _addingGoal = false;
      _branchesLoading = true;
      _branchesFailed = false;
    });
    final outcome = await actions.listBranches();
    if (!mounted) return;
    final list = outcome is LeadOk ? outcome.result['branches'] : null;
    final ok =
        outcome is LeadOk &&
        outcome.result['readFailed'] != true &&
        list is List &&
        list.every((b) => b is String);
    setState(() {
      _branchesLoading = false;
      _branchesFailed = !ok;
      if (ok) {
        _branches = [for (final b in list) b as String];
        _branchOwners = _agentBranchOwners(outcome.result['agentBranches']);
      }
    });
  }

  /// Branch name to the task that owns it, and whether that task's agent is
  /// still writing there (the bridge refuses such a branch as a base).
  /// Anything malformed is skipped: the branch still lists, just without its
  /// owner.
  static Map<String, ({String title, bool running})> _agentBranchOwners(
    Object? raw,
  ) {
    if (raw is! List) return const {};
    return {
      for (final e in raw)
        if (e is Map && e['branch'] is String && e['title'] is String)
          e['branch'] as String: (
            title: e['title'] as String,
            running: e['agentRunning'] == true,
          ),
    };
  }

  /// Merging tasks cannot start until the owner has picked where they merge.
  bool _needsBase(LeadTaskDetailModel draft) =>
      !_hasNoBase(draft) &&
      !widget.task.reportOnly &&
      draft.base == null;

  /// A task that continues a session stays wherever that session is.
  LeadHandOverModel? _handOver(LeadTaskDetailModel draft) =>
      draft.handOver ?? widget.task.handOver;

  /// A task in the project folder has no branch to pick or merge into.
  bool _inFolder(LeadTaskDetailModel draft) =>
      widget.task.noBranch || draft.noBranch;

  bool _hasNoBase(LeadTaskDetailModel draft) =>
      _inFolder(draft) || _handOver(draft) != null;

  Widget _baseLine(BuildContext context, LeadTaskDetailModel draft) {
    final t = CarbonTheme.of(context);
    final c = t.colors;
    final handOver = _handOver(draft);
    if (_hasNoBase(draft)) {
      return Text(
        handOver != null
            ? leadHandOverDraft(handOver.name)
            : kLeadNoBranchDraft,
        style: t.typography.body.copyWith(color: c.textSecondary),
      );
    }
    final branch = draft.base?.branch;
    if (branch == null) {
      return Text(
        widget.task.reportOnly ? kLeadNoBaseReportOnly : kLeadBaseRequired,
        style: t.typography.helper.copyWith(color: c.textHelper),
      );
    }
    final newBranch = widget.task.reportOnly ? null : draft.newBranch;
    final mono = t.typography.code.copyWith(color: c.textPrimary);
    return Text.rich(
      TextSpan(
        style: t.typography.body.copyWith(color: c.textSecondary),
        children: [
          TextSpan(
            text: widget.task.reportOnly
                ? kLeadWorksFromPrefix
                : newBranch != null
                ? kLeadLandsOnNewPrefix
                : kLeadLandsOnPrefix,
          ),
          TextSpan(text: newBranch ?? branch, style: mono),
          if (newBranch != null) ...[
            const TextSpan(text: kLeadFromSep),
            TextSpan(text: branch, style: mono),
          ],
        ],
      ),
    );
  }

  Widget _basePicker(BuildContext context, LeadTaskDetailModel draft) {
    final current = draft.base?.branch;
    final branches = _branches ?? const <String>[];
    void close() => setState(() => _pickingBase = false);
    return _PickerDismissal(
      picks: () => _basePicks,
      onDismiss: close,
      child: CallbackShortcuts(
        bindings: {const SingleActivator(LogicalKeyboardKey.escape): close},
        child: CarbonDropdown<String>(
          label: widget.task.reportOnly
              ? kLeadWorksFromLabel
              : kLeadLandsOnLabel,
          value: current,
          options: [
            if (current != null && !branches.contains(current))
              CarbonOption(value: current, label: current),
            for (final b in branches)
              CarbonOption(
                value: b,
                label: _branchOwners[b] == null
                    ? b
                    : leadAgentBranchLabel(b, _branchOwners[b]!.title),
                enabled: b == current || _branchOwners[b]?.running != true,
              ),
          ],
          loading: _branchesLoading,
          listErrorText: _branchesFailed ? kLeadBranchesUnavailable : null,
          emptyText: kLeadNoBranches,
          autofocus: true,
          onChanged: _busy
              ? null
              : (b) => unawaited(() async {
                  _basePicks++;
                  final ok = await _run(
                    (a) => a.editDraft(widget.task.id, base: b),
                  );
                  if (ok && mounted) setState(() => _pickingBase = false);
                }()),
        ),
      ),
    );
  }

  Widget _baseRow(BuildContext context, LeadTaskDetailModel draft) {
    if (_hasNoBase(draft)) {
      return _baseLine(context, draft);
    }
    if (_pickingBase) return _basePicker(context, draft);
    return Row(
      children: [
        Flexible(child: _baseLine(context, draft)),
        const SizedBox(width: CarbonSpacing.spacing03),
        CarbonLink(
          label: kLeadChangeBase,
          size: CarbonLinkSize.small,
          onPressed: _busy ? null : () => unawaited(_pickBase()),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final draft = widget.task.draft;
    if (draft == null) return const SizedBox.shrink();
    final t = CarbonTheme.of(context);
    final c = t.colors;
    final goals = [
      for (final g in draft.goals)
        if (g.state != LeadGoalState.dropped) g,
    ];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (_expanded) ...[
          Text(
            leadByline(draft.createdAt),
            style: t.typography.label.copyWith(color: c.linkVisited),
          ),
          const SizedBox(height: CarbonSpacing.spacing03),
        ],
        DecoratedBox(
          decoration: BoxDecoration(
            color: c.layer01,
            border: Border.all(color: c.borderSubtle01),
          ),
          child: Padding(
            padding: const EdgeInsets.all(CarbonSpacing.spacing04),
            child: _expanded
                ? _full(context, draft, goals)
                : _compact(context, draft, goals),
          ),
        ),
      ],
    );
  }

  /// Until the Lead's first task starts, the draft is where the workers'
  /// settings are decided; afterwards they sit at the top of the Tasks tab.
  Widget? _workerSettings() {
    final started = ref.watch(
      focusedLeadStateProvider.select((s) => s == null || leadHasStartedTask(s)),
    );
    if (started) return null;
    return const Padding(
      padding: EdgeInsets.only(top: CarbonSpacing.spacing03),
      child: LeadWorkerSettings(),
    );
  }

  Widget _newTaskHeader(BuildContext context) {
    final t = CarbonTheme.of(context);
    return Row(
      children: [
        Expanded(
          child: Text(
            kLeadNewTask,
            style: t.typography.label.copyWith(color: t.colors.textSecondary),
          ),
        ),
        CarbonLink(
          label: kLeadRename,
          size: CarbonLinkSize.small,
          onPressed: _busy
              ? null
              : () => setState(() {
                  _renaming = true;
                  _pickingBase = false;
                }),
        ),
      ],
    );
  }

  Widget _title(BuildContext context, LeadTaskDetailModel draft, TextStyle s) {
    if (!_renaming) return Text(draft.title, style: s);
    return _InlineEdit(
      initial: draft.title,
      maxLength: 60,
      label: kLeadTaskTitleField,
      onSubmit: (v) => unawaited(_rename(v)),
      onCancel: () => setState(() => _renaming = false),
    );
  }

  CarbonButtonKind _kind(CarbonButtonKind kind) =>
      leadButtonKind(kind, holdsPrimary: widget.holdsPrimary);

  Future<void> _start() async {
    if (_busy) return;
    setState(() => _starting = true);
    await _run(
      (a) => a.startTask(widget.task.id, digest: widget.task.digest),
    );
    if (mounted) setState(() => _starting = false);
  }

  Future<void> _discard() async {
    if (_busy) return;
    setState(() => _discarding = true);
    await _run((a) => a.discardDraft(widget.task.id));
    if (mounted) setState(() => _discarding = false);
  }

  Widget _startButton(LeadTaskDetailModel draft) => CarbonButton(
    label: kLeadStart,
    kind: _kind(CarbonButtonKind.primary),
    busy: _starting,
    onPressed: _starting || (!_busy && !_needsBase(draft))
        ? () => unawaited(_start())
        : null,
  );

  Widget _compact(
    BuildContext context,
    LeadTaskDetailModel draft,
    List<LeadGoalModel> goals,
  ) {
    final t = CarbonTheme.of(context);
    final c = t.colors;
    final first = goals.isEmpty
        ? ''
        : (goals.first.isMerge
              ? leadMergeLabel(goals.first.into)
              : goals.first.title);
    final decisions =
        ref.watch(focusedLeadStateProvider)?.liveFor(widget.task.id) ??
        const <LeadDecisionModel>[];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        _newTaskHeader(context),
        const SizedBox(height: CarbonSpacing.spacing02),
        _title(
          context,
          draft,
          t.typography.heading.copyWith(color: c.textPrimary),
        ),
        const SizedBox(height: CarbonSpacing.spacing02),
        Text(
          decisions.isEmpty
              ? leadCompactGoals(goals.length, first)
              : '${leadCompactGoals(goals.length, first)} · '
                    '${leadDecisionsCount(decisions.length)}',
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: t.typography.body.copyWith(color: c.textSecondary),
        ),
        const SizedBox(height: CarbonSpacing.spacing02),
        _baseLine(context, draft),
        ?_workerSettings(),
        const SizedBox(height: CarbonSpacing.spacing03),
        CarbonDisclosureButton(
          label: kLeadDetails,
          open: false,
          onPressed: () => setState(() => _expanded = true),
        ),
        const SizedBox(height: CarbonSpacing.spacing03),
        Wrap(
          spacing: CarbonSpacing.spacing03,
          runSpacing: CarbonSpacing.spacing03,
          children: [
            _startButton(draft),
            CarbonButton(
              label: kLeadEdit,
              kind: _kind(CarbonButtonKind.ghost),
              onPressed: () => setState(() => _expanded = true),
            ),
          ],
        ),
      ],
    );
  }

  Widget _full(
    BuildContext context,
    LeadTaskDetailModel draft,
    List<LeadGoalModel> goals,
  ) {
    final t = CarbonTheme.of(context);
    final c = t.colors;
    final indexOf = {for (var i = 0; i < goals.length; i++) goals[i].id: i + 1};
    final decisions =
        ref.watch(focusedLeadStateProvider)?.liveFor(widget.task.id) ??
        const <LeadDecisionModel>[];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        _newTaskHeader(context),
        const SizedBox(height: CarbonSpacing.spacing02),
        _title(
          context,
          draft,
          t.typography.headingLarge.copyWith(color: c.textPrimary),
        ),
        const SizedBox(height: CarbonSpacing.spacing04),
        Text(
          kLeadConfirmGoalsHeading,
          style: t.typography.label.copyWith(color: c.textSecondary),
        ),
        const SizedBox(height: CarbonSpacing.spacing02),
        for (var i = 0; i < goals.length; i++) ...[
          _goalRow(context, goals[i], i + 1, indexOf),
          if (leadStopAfter(goals, goals[i]) case final stop?)
            LeadStopLine(stop: stop),
        ],
        const SizedBox(height: CarbonSpacing.spacing02),
        if (_addingGoal)
          _InlineEdit(
            initial: '',
            maxLength: 500,
            label: kLeadNewGoalField,
            onSubmit: (v) => unawaited(_addGoal(v)),
            onCancel: () => setState(() => _addingGoal = false),
          )
        else
          Align(
            alignment: Alignment.centerLeft,
            child: CarbonLink(
              label: kLeadAddGoal,
              onPressed: _busy
                  ? null
                  : () => setState(() {
                      _addingGoal = true;
                      _pickingBase = false;
                    }),
            ),
          ),
        if (decisions.isNotEmpty) ...[
          const SizedBox(height: CarbonSpacing.spacing04),
          Align(
            alignment: Alignment.centerLeft,
            child: CarbonDisclosureButton(
              label: leadDecisionsToggle(decisions.length),
              open: _decisionsOpen,
              onPressed: () =>
                  setState(() => _decisionsOpen = !_decisionsOpen),
            ),
          ),
          if (_decisionsOpen) ...[
            const SizedBox(height: CarbonSpacing.spacing02),
            LeadDecisionList(
              live: decisions,
              mode: LeadDecisionListMode.readOnly,
            ),
          ],
        ],
        const SizedBox(height: CarbonSpacing.spacing04),
        _baseRow(context, draft),
        ?_workerSettings(),
        const SizedBox(height: CarbonSpacing.spacing04),
        SizedBox(
          width: double.infinity,
          child: Wrap(
            spacing: CarbonSpacing.spacing03,
            runSpacing: CarbonSpacing.spacing03,
            children: [
              _startButton(draft),
              CarbonButton(
                label: kLeadCancel,
                kind: _kind(CarbonButtonKind.secondary),
                busy: _discarding,
                onPressed: _discarding || !_busy
                    ? () => unawaited(_discard())
                    : null,
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _goalRow(
    BuildContext context,
    LeadGoalModel g,
    int i,
    Map<String, int> indexOf,
  ) {
    final t = CarbonTheme.of(context);
    final c = t.colors;
    final after = [
      for (final d in g.dependsOn)
        if (indexOf[d] != null) '${indexOf[d]}',
    ];
    // The user's own words stay one hover away rather than on every row.
    final quote = g.isMerge || g.quote == null || g.quote!.isEmpty
        ? null
        : '“${g.quote}”';

    final Widget text;
    if (_editingGoalId == g.id) {
      text = _InlineEdit(
        initial: g.title,
        maxLength: 60,
        label: leadGoalFieldLabel(i),
        onSubmit: (v) => unawaited(_editGoal(g, v)),
        onCancel: () => setState(() => _editingGoalId = null),
      );
    } else {
      final row = Text(
        leadGoalRow(i, g.isMerge ? leadMergeLabel(g.into) : g.title, null),
        style: t.typography.body.copyWith(color: c.textPrimary),
      );
      text = quote == null ? row : CarbonTooltip(message: quote, child: row);
    }

    return Padding(
      padding: const EdgeInsets.only(bottom: CarbonSpacing.spacing02),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Expanded(child: text),
              if (!g.isMerge && _editingGoalId != g.id) ...[
                const SizedBox(width: CarbonSpacing.spacing03),
                CarbonLink(
                  label: kLeadEdit,
                  size: CarbonLinkSize.small,
                  onPressed: _busy
                      ? null
                      : () => setState(() {
                          _editingGoalId = g.id;
                          _pickingBase = false;
                        }),
                ),
                const SizedBox(width: CarbonSpacing.spacing03),
                CarbonLink(
                  label: kLeadRemove,
                  size: CarbonLinkSize.small,
                  onPressed: _busy
                      ? null
                      : () => unawaited(
                          _run(
                            (a) => a.editDraft(
                              widget.task.id,
                              removeGoalIds: [g.id],
                            ),
                          ),
                        ),
                ),
              ],
            ],
          ),
          if (after.isNotEmpty)
            Text(
              leadOnlyAfterGoals(leadJoinAnd(after)),
              style: t.typography.helper.copyWith(color: c.textHelper),
            ),
          if (g.needsEvidence)
            Text(
              kLeadNeedsFile,
              style: t.typography.helper.copyWith(color: c.textHelper),
            ),
        ],
      ),
    );
  }
}

/// Closes the base picker on a tap outside both its field and its open list,
/// and after a tap on the list that picked nothing new.
///
/// The dropdown reports only a changed value, so re-picking the current branch
/// closes its list silently; and a tap outside closes only the list. Without
/// this, either leaves a touch user on a bare field that only Escape removes.
class _PickerDismissal extends StatefulWidget {
  const _PickerDismissal({
    required this.picks,
    required this.onDismiss,
    required this.child,
  });

  /// How many changes the dropdown has reported, so a list tap that started
  /// an edit is told apart from one that did not.
  final ValueGetter<int> picks;
  final VoidCallback onDismiss;
  final Widget child;

  @override
  State<_PickerDismissal> createState() => _PickerDismissalState();
}

class _PickerDismissalState extends State<_PickerDismissal> {
  /// The tap-region groups inside the picker. The dropdown's list lives in
  /// the overlay, outside this widget's region, but shares a group with the
  /// field, which is how a tap on it is recognised as part of the picker.
  Set<Object> _groups() {
    final groups = <Object>{};
    void visit(RenderObject o) {
      if (o is RenderTapRegion && o.groupId != null) groups.add(o.groupId!);
      o.visitChildren(visit);
    }

    final root = context.findRenderObject();
    if (root != null) visit(root);
    return groups;
  }

  static bool _onList(Offset position, int viewId, Set<Object> groups) {
    if (groups.isEmpty) return false;
    final result = HitTestResult();
    WidgetsBinding.instance.hitTestInView(result, position, viewId);
    return result.path.any((e) {
      final target = e.target;
      return target is RenderTapRegion && groups.contains(target.groupId);
    });
  }

  void _tapOutside(PointerDownEvent down) {
    final groups = _groups();
    if (!_onList(down.position, down.viewId, groups)) {
      widget.onDismiss();
      return;
    }
    // A row commits on release, so whether this tap picked anything is known
    // only once the list has had a frame to close.
    final picks = widget.picks();
    final router = WidgetsBinding.instance.pointerRouter;
    void route(PointerEvent e) {
      if (e is! PointerUpEvent && e is! PointerCancelEvent) return;
      router.removeRoute(e.pointer, route);
      if (e is PointerCancelEvent) return;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || widget.picks() != picks) return;
        // The press point, not the release: a scroll that ends off the list
        // leaves the list open under where it started.
        if (!_onList(down.position, down.viewId, groups)) widget.onDismiss();
      });
      WidgetsBinding.instance.ensureVisualUpdate();
    }

    router.addRoute(down.pointer, route);
  }

  @override
  Widget build(BuildContext context) =>
      TapRegion(onTapOutside: _tapOutside, child: widget.child);
}

/// A one-line text field that submits on Enter and gives up on Escape or when
/// focus leaves it, so an abandoned edit never lingers on the card.
class _InlineEdit extends StatefulWidget {
  const _InlineEdit({
    required this.initial,
    required this.maxLength,
    required this.label,
    required this.onSubmit,
    required this.onCancel,
  });

  final String initial;
  final int maxLength;
  final String label;
  final ValueChanged<String> onSubmit;
  final VoidCallback onCancel;

  @override
  State<_InlineEdit> createState() => _InlineEditState();
}

class _InlineEditState extends State<_InlineEdit> {
  late final TextEditingController _controller = TextEditingController(
    text: widget.initial,
  );
  final FocusNode _focus = FocusNode();
  bool _hadFocus = false;
  bool _submitted = false;

  @override
  void initState() {
    super.initState();
    _focus.addListener(_onFocus);
  }

  void _onFocus() {
    if (_focus.hasFocus) {
      _hadFocus = true;
    } else if (_hadFocus && !_submitted) {
      widget.onCancel();
    }
  }

  @override
  void dispose() {
    _focus.removeListener(_onFocus);
    _focus.dispose();
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.escape): widget.onCancel,
      },
      child: CarbonTextInput(
        controller: _controller,
        focusNode: _focus,
        label: widget.label,
        maxLength: widget.maxLength,
        autofocus: true,
        textInputAction: TextInputAction.done,
        onSubmitted: (v) {
          _submitted = true;
          widget.onSubmit(v);
          _submitted = false;
        },
      ),
    );
  }
}
