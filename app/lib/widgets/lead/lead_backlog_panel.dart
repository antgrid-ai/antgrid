import 'dart:async';
import 'dart:ui' show PathMetric;

import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/services.dart'
    show LogicalKeyboardKey;
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../lead/lead_open_task.dart' show openLeadTask;
import '../../lead/lead_strings.dart';
import '../../lead/lead_time.dart';
import '../../lead/lead_ui_api.dart';
import '../../models/lead_state.dart';
import '../../providers/now_ticker.dart';
import '../../util/relative_time.dart';
import '../carbon_bottom_sheet.dart';
import 'lead_decision_list.dart';
import 'lead_panel_focus.dart';

/// The widest the desktop column gets.
const double kLeadBacklogColumnWidth = 440;

/// The wire's label for a plan made from chat messages rather than a file.
const String _chatSourceLabel = 'Chat';

TextStyle _body(CarbonThemeData t, {Color? color}) =>
    t.typography.body.copyWith(color: color ?? t.colors.textPrimary);

TextStyle _helper(CarbonThemeData t) =>
    t.typography.helper.copyWith(color: t.colors.textHelper);

TextStyle _mono(CarbonThemeData t, {Color? color}) =>
    t.typography.code.copyWith(color: color ?? t.colors.textPrimary);

/// Running work and the queue behind it: what is up next and in what order,
/// what the lead suggests, what was dropped, and the decisions that hold for
/// every task. Desktop shows it over the workspace tabs; the phone presents
/// it as a sheet.
class LeadBacklogPanel extends ConsumerStatefulWidget {
  const LeadBacklogPanel({
    super.key,
    required this.sessionId,
    required this.sheet,
    required this.onClose,
  });

  final String sessionId;

  /// Presented as the phone's sheet rather than a desktop column.
  final bool sheet;
  final VoidCallback onClose;

  @override
  ConsumerState<LeadBacklogPanel> createState() => _LeadBacklogPanelState();
}

class _LeadBacklogPanelState extends ConsumerState<LeadBacklogPanel> {
  final FocusNode _panelFocus = FocusNode(
    debugLabel: 'lead backlog panel',
    skipTraversal: true,
  );
  final Set<String> _reviewing = {};
  bool _droppedOpen = false;
  bool _suggestionsOpen = false;
  late final LeadPanelFocusHandoff _handoff = LeadPanelFocusHandoff(
    _panelFocus,
  );

  @override
  void initState() {
    super.initState();
    if (widget.sheet) return;
    // A keyboard user opened this from the chat, so focus moves in and goes
    // back to where it came from on close.
    _handoff.enter(isMounted: () => mounted);
  }

  @override
  void dispose() {
    _handoff.leave();
    _panelFocus.dispose();
    super.dispose();
  }

  void _openTask(String taskId) {
    if (widget.sheet) {
      // The sheet's own context is gone once it pops, so the navigator's is
      // the one the task sheet is shown from.
      final navigator = Navigator.of(context);
      widget.onClose();
      openLeadTask(
        navigator.context,
        ref,
        sessionId: widget.sessionId,
        taskId: taskId,
      );
      return;
    }
    openLeadTask(context, ref, sessionId: widget.sessionId, taskId: taskId);
  }

  void _toggleReview(String id) => setState(() {
    if (!_reviewing.remove(id)) _reviewing.add(id);
  });

  static bool _running(LeadTaskModel t) =>
      t.state == LeadTaskState.working ||
      t.state == LeadTaskState.needsYou ||
      t.state == LeadTaskState.inControl;

  LeadPlanHeaderModel? _importPlan(LeadBacklogModel backlog) {
    LeadPlanHeaderModel? newest;
    for (final p in backlog.plans) {
      if (p.status != LeadPlanStatus.confirmed) continue;
      if (newest == null || p.at >= newest.at) newest = p;
    }
    return newest;
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(focusedLeadStateProvider);
    // A reconnect briefly yields no state; keeping the shell avoids closing
    // the panel under someone reading it.
    if (state == null) {
      return const Center(
        child: CarbonLoading(size: CarbonLoadingSize.small),
      );
    }
    final t = CarbonTheme.of(context);
    final c = t.colors;
    final phone = widget.sheet;
    final backlog = state.backlog;
    final upNext = backlog.upNext;
    final running = [
      for (final task in state.tasks)
        if (_running(task)) task,
    ]..sort((a, b) => a.order.compareTo(b.order));
    final plan = _importPlan(backlog);
    final planFile = plan == null || plan.sourceLabel == _chatSourceLabel
        ? null
        : plan.sourceLabel;
    final now = ref.watch(nowMinuteProvider).value ?? DateTime.now();

    final sub = leadBacklogSub(
      file: planFile,
      time: plan == null ? null : clockTime(leadTime(plan.at)),
      running: running.length,
      upNext: upNext.length,
      phone: phone,
    );

    final suggestions = backlog.suggestions;
    final droppedCount = backlog.droppedCount + backlog.leftOut.length;
    final projectLive = state.projectLive;
    final unused = state.unused;

    final body = Padding(
      padding: const EdgeInsets.all(CarbonSpacing.spacing05),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          _keepGoing(context, backlog, phone),
          if (running.isNotEmpty) ...[
            const SizedBox(height: CarbonSpacing.spacing05),
            _heading(t, leadBacklogRunning(running.length)),
            for (final task in running) _runningRow(context, task, now, phone),
          ],
          if (upNext.isNotEmpty) ...[
            const SizedBox(height: CarbonSpacing.spacing05),
            _heading(t, leadUpNextHeading(upNext.length, phone: phone)),
            _upNextList(context, upNext, phone),
          ],
          if (suggestions.isNotEmpty) ...[
            const SizedBox(height: CarbonSpacing.spacing05),
            _suggestions(context, suggestions, phone),
          ],
          if (droppedCount > 0) ...[
            const SizedBox(height: CarbonSpacing.spacing04),
            _dropped(context, backlog, droppedCount),
          ],
          const SizedBox(height: CarbonSpacing.spacing05),
          _heading(t, leadProjectDecisionsTitle(projectLive.length)),
          if (projectLive.isEmpty && state.projectEnded.isEmpty)
            Text(kLeadProjectDecisionsEmpty, style: _body(t, color: c.textSecondary))
          else
            LeadDecisionList(
              live: projectLive,
              ended: state.projectEnded,
              mode: LeadDecisionListMode.project,
            ),
          if (unused.isNotEmpty) ...[
            const SizedBox(height: CarbonSpacing.spacing04),
            _heading(t, leadUnusedDecisionsTitle(unused.length)),
            LeadDecisionList(live: unused, mode: LeadDecisionListMode.unused),
          ],
          const SizedBox(height: CarbonSpacing.spacing05),
          Text(kLeadBacklogFooter, style: _helper(t)),
        ],
      ),
    );

    final panel = Semantics(
      container: true,
      label: kLeadBacklogTitle,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: phone ? MainAxisSize.min : MainAxisSize.max,
        children: [
          _header(context, sub, phone),
          Flexible(child: SingleChildScrollView(child: body)),
        ],
      ),
    );
    if (phone) return ColoredBox(color: c.layer01, child: panel);
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.escape): widget.onClose,
      },
      child: Focus(
        focusNode: _panelFocus,
        child: Align(
          alignment: AlignmentDirectional.topStart,
          child: ConstrainedBox(
            constraints: const BoxConstraints(
              maxWidth: kLeadBacklogColumnWidth,
            ),
            child: panel,
          ),
        ),
      ),
    );
  }

  Widget _heading(CarbonThemeData t, String text) => Padding(
    padding: const EdgeInsets.only(bottom: CarbonSpacing.spacing03),
    child: Semantics(
      header: true,
      child: Text(
        text,
        style: t.typography.label.copyWith(color: t.colors.textSecondary),
      ),
    ),
  );

  Widget _header(BuildContext context, String sub, bool phone) {
    final t = CarbonTheme.of(context);
    return Padding(
      padding: const EdgeInsets.only(
        left: CarbonSpacing.spacing05,
        top: CarbonSpacing.spacing03,
        bottom: CarbonSpacing.spacing03,
        right: CarbonSpacing.spacing03,
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: Padding(
              padding: const EdgeInsets.only(top: CarbonSpacing.spacing03),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Semantics(
                    header: true,
                    child: Text(
                      kLeadBacklogTitle,
                      style: t.typography.heading.copyWith(
                        color: t.colors.textPrimary,
                      ),
                    ),
                  ),
                  Text(sub, style: _body(t, color: t.colors.textSecondary)),
                ],
              ),
            ),
          ),
          CarbonButton.iconOnly(
            icon: const CarbonIcon(CarbonIcons.close),
            semanticLabel: kLeadCloseBacklogAria,
            kind: CarbonButtonKind.ghost,
            onPressed: widget.onClose,
          ),
        ],
      ),
    );
  }

  Widget _keepGoing(
    BuildContext context,
    LeadBacklogModel backlog,
    bool phone,
  ) {
    final t = CarbonTheme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        CarbonToggle(
          labelText: kLeadKeepGoing,
          hideStateText: true,
          value: backlog.keepGoing,
          onChanged: (on) =>
              unawaited(LeadActions.of(context, ref).setKeepGoing(on)),
        ),
        const SizedBox(height: CarbonSpacing.spacing02),
        Text(
          phone ? kLeadKeepGoingHelpPhone : kLeadKeepGoingHelp,
          style: _helper(t),
        ),
        if (backlog.keepGoing && backlog.keepGoingWaits)
          Text(
            kLeadKeepGoingWaits,
            style: _body(t, color: t.colors.textSecondary),
          ),
      ],
    );
  }

  Widget _runningRow(
    BuildContext context,
    LeadTaskModel task,
    DateTime now,
    bool phone,
  ) {
    final t = CarbonTheme.of(context);
    final c = t.colors;
    final nowText = task.now == null
        ? null
        : phone
        ? leadRunningPhone(task.now!.text)
        : leadNowLine(task.now!.text, leadAgo(leadTime(task.now!.at), now));
    return Padding(
      padding: const EdgeInsets.only(bottom: CarbonSpacing.spacing04),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text.rich(
                  TextSpan(
                    style: _body(t),
                    children: [
                      TextSpan(text: '${task.title} '),
                      TextSpan(
                        text: '${task.n}/${task.m}',
                        style: _mono(t, color: c.textSecondary),
                      ),
                    ],
                  ),
                ),
                if (nowText != null)
                  Text(nowText, style: _body(t, color: c.textSecondary)),
              ],
            ),
          ),
          const SizedBox(width: CarbonSpacing.spacing03),
          CarbonLink(
            label: kLeadOpenArrow,
            button: true,
            onPressed: () => _openTask(task.id),
          ),
        ],
      ),
    );
  }

  Widget _upNextList(
    BuildContext context,
    List<LeadBacklogItemModel> items,
    bool phone,
  ) {
    final t = CarbonTheme.of(context);
    final c = t.colors;
    return ReorderableList(
      shrinkWrap: true,
      physics: const NeverScrollableScrollPhysics(),
      itemCount: items.length,
      onReorderItem: (from, to) {
        if (to == from) return;
        unawaited(
          LeadActions.of(context, ref).backlogMove(items[from].id, to + 1),
        );
      },
      proxyDecorator: (child, index, animation) => DecoratedBox(
        decoration: BoxDecoration(
          color: c.layer02,
          border: Border.all(color: c.focus),
        ),
        child: child,
      ),
      itemBuilder: (context, i) => _UpNextRow(
        key: ValueKey(items[i].id),
        item: items[i],
        index: i,
        count: items.length,
        phone: phone,
        reviewing: _reviewing.contains(items[i].id),
        onReview: () => _toggleReview(items[i].id),
        onReviewDone: () => setState(() => _reviewing.remove(items[i].id)),
      ),
    );
  }

  Widget _suggestions(
    BuildContext context,
    List<LeadBacklogItemModel> suggestions,
    bool phone,
  ) {
    final t = CarbonTheme.of(context);
    final collapsed = phone && !_suggestionsOpen;
    if (phone) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: ConstrainedBox(
              constraints: BoxConstraints(minHeight: t.touchTarget),
              child: Center(
                widthFactor: 1,
                child: CarbonLink(
                  label: collapsed
                      ? leadSuggestsCollapsed(suggestions.length)
                      : leadSuggestsHeading(suggestions.length),
                  button: true,
                  expanded: !collapsed,
                  onPressed: () =>
                      setState(() => _suggestionsOpen = !_suggestionsOpen),
                ),
              ),
            ),
          ),
          if (!collapsed)
            for (final s in suggestions) _SuggestionTile(item: s, phone: true),
        ],
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        _heading(t, leadSuggestsHeading(suggestions.length)),
        for (final s in suggestions) _SuggestionTile(item: s, phone: false),
      ],
    );
  }

  Widget _dropped(BuildContext context, LeadBacklogModel backlog, int count) {
    final t = CarbonTheme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        Align(
          alignment: AlignmentDirectional.centerStart,
          child: CarbonLink(
            label: leadDroppedToggle(count, open: _droppedOpen),
            button: true,
            expanded: _droppedOpen,
            onPressed: () => setState(() => _droppedOpen = !_droppedOpen),
          ),
        ),
        if (_droppedOpen) ...[
          for (final d in backlog.dropped)
            Padding(
              padding: const EdgeInsets.only(top: CarbonSpacing.spacing02),
              child: Text(
                leadDroppedRow(
                  d.title,
                  clockTime(leadTime(d.at)),
                  byYou: d.by == 'user',
                  reason: d.by == 'user' ? null : d.reason,
                  leadReason: d.leadSuggested,
                ),
                style: _body(t, color: t.colors.textSecondary),
              ),
            ),
          for (final l in backlog.leftOut)
            Padding(
              padding: const EdgeInsets.only(top: CarbonSpacing.spacing02),
              child: Text(
                leadLeftOutAtImport(l.text, l.why),
                style: _body(t, color: t.colors.textSecondary),
              ),
            ),
        ],
      ],
    );
  }
}

/// What one source of an item reads as, and the tag colour that goes with it.
({String label, CarbonTagColor color}) _sourceTag(LeadBacklogItemModel i) =>
    switch (i.source) {
      LeadBacklogSource.agent => (
        label: kLeadSourceAgentFound,
        color: CarbonTagColor.teal,
      ),
      LeadBacklogSource.lead => (
        label: kLeadSourceLeadSuggested,
        color: CarbonTagColor.purple,
      ),
      _ => (
        label: i.fromFile == null || i.fromFile!.isEmpty
            ? kLeadSourceYou
            : leadSourceYouFile(i.fromFile!),
        color: CarbonTagColor.gray,
      ),
    };

/// The line under an item's title: its order note, what it waits on, where an
/// agent found it, and why it needs the owner's OK.
String _metaLine(LeadBacklogItemModel i) => [
  if (i.needsOkReason != null && i.needsOkReason!.isNotEmpty)
    i.needsOkReason!,
  if (i.orderNote != null && i.orderNote!.isNotEmpty) i.orderNote!,
  if (i.waitsOn != null && i.waitsOn!.isNotEmpty) leadAfterTask(i.waitsOn!),
  if (i.foundInTitle != null && i.foundInTitle!.isNotEmpty)
    leadFoundIn(i.foundInTitle!),
].join(' · ');

/// The phone has no room for a tag, so its one line names the source too.
String _phoneMetaLine(LeadBacklogItemModel i) {
  String? present(String? s) => s == null || s.isEmpty ? null : s;
  final reason = i.needsOkReason;
  if (reason != null) return leadNeedsOkReason(reason);
  final waitsOn = present(i.waitsOn);
  final agent = i.source == LeadBacklogSource.agent;
  final lead = i.source == LeadBacklogSource.lead;
  if (!agent && !lead && waitsOn != null) return leadYouAfter(waitsOn);
  if (agent && i.ready && waitsOn == null && present(i.orderNote) == null) {
    return kLeadAgentFoundReady;
  }
  return [
    agent || lead ? _sourceTag(i).label : kLeadSourceYou,
    ?present(i.orderNote),
    if (waitsOn != null) leadAfterTask(waitsOn),
    if (present(i.foundInTitle) case final found?) leadFoundIn(found),
  ].join(' · ');
}

/// Needs the owner's OK: unconfirmed, or changed by the lead since.
bool _needsReview(LeadBacklogItemModel i) =>
    i.needsOkReason != null || i.confirmedAt == null;

/// A tag in the warning hue; Carbon's tag colours have no yellow.
class LeadNeedsOkTag extends StatelessWidget {
  const LeadNeedsOkTag({super.key});

  @override
  Widget build(BuildContext context) {
    final t = CarbonTheme.of(context);
    return DecoratedBox(
      decoration: BoxDecoration(
        color: t.colors.notificationBackgroundWarning,
        border: Border.all(color: t.colors.supportWarning),
        borderRadius: BorderRadius.circular(CarbonSpacing.spacing05),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(
          horizontal: CarbonSpacing.spacing03,
          vertical: CarbonSpacing.spacing01,
        ),
        child: Text(
          kLeadSourceNeedsOk,
          style: t.typography.label.copyWith(color: t.colors.textPrimary),
        ),
      ),
    );
  }
}

class _UpNextRow extends ConsumerWidget {
  const _UpNextRow({
    super.key,
    required this.item,
    required this.index,
    required this.count,
    required this.phone,
    required this.reviewing,
    required this.onReview,
    required this.onReviewDone,
  });

  final LeadBacklogItemModel item;
  final int index;
  final int count;
  final bool phone;
  final bool reviewing;
  final VoidCallback onReview;
  final VoidCallback onReviewDone;

  void _menu(BuildContext anchor, BuildContext context, WidgetRef ref) {
    final box = anchor.findRenderObject();
    if (box is! RenderBox || !box.attached) return;
    final at = box.localToGlobal(Offset(0, box.size.height));
    final actions = LeadActions.of(context, ref);
    void move(int position) =>
        unawaited(actions.backlogMove(item.id, position));
    showCarbonMenuAt(context, at, [
      if (index > 0) ...[
        CarbonMenuItem(label: kLeadMoveToTop, onPressed: () => move(1)),
        CarbonMenuItem(label: kLeadMoveUp, onPressed: () => move(index)),
      ],
      if (index < count - 1)
        CarbonMenuItem(label: kLeadMoveDown, onPressed: () => move(index + 2)),
      CarbonMenuItem(
        label: kLeadDrop,
        kind: CarbonMenuItemKind.danger,
        onPressed: () => unawaited(actions.backlogDrop(item.id)),
      ),
    ], semanticLabel: leadMoreFor(item.title));
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = CarbonTheme.of(context);
    final c = t.colors;
    final review = _needsReview(item);
    final needsOk = item.needsOkReason != null;
    final tag = _sourceTag(item);
    final meta = phone ? _phoneMetaLine(item) : _metaLine(item);
    final canStart = !review && item.ready;

    final handle = SizedBox(
      width: phone ? t.touchTarget : CarbonSizes.xs,
      height: phone ? t.touchTarget : CarbonSizes.sm,
      child: Center(
        child: ExcludeSemantics(
          child: Text(
            '⋮⋮',
            style: _body(t, color: c.iconSecondary),
          ),
        ),
      ),
    );
    final dragHandle = phone
        ? ReorderableDelayedDragStartListener(index: index, child: handle)
        : ReorderableDragStartListener(index: index, child: handle);

    final actions = Builder(
      builder: (menuContext) => Wrap(
        crossAxisAlignment: WrapCrossAlignment.center,
        spacing: CarbonSpacing.spacing02,
        children: [
          if (canStart)
            CarbonButton(
              label: kLeadStart,
              kind: CarbonButtonKind.tertiary,
              size: CarbonButtonSize.small,
              onPressed: () => unawaited(
                LeadActions.of(context, ref).startTask(
                  item.id,
                  digest: item.digest,
                ),
              ),
            ),
          if (review)
            CarbonButton(
              label: kLeadReview,
              kind: CarbonButtonKind.tertiary,
              size: CarbonButtonSize.small,
              expanded: reviewing,
              onPressed: onReview,
            ),
          CarbonButton.iconOnly(
            icon: const CarbonIcon(CarbonIcons.overflowMenuVertical),
            semanticLabel: leadMoreFor(item.title),
            kind: CarbonButtonKind.ghost,
            size: CarbonButtonSize.small,
            onPressed: () => _menu(menuContext, context, ref),
          ),
        ],
      ),
    );

    final text = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(item.title, style: _body(t)),
        const SizedBox(height: CarbonSpacing.spacing02),
        if (phone)
          Text(
            meta,
            style: _helper(
              t,
            ).copyWith(color: needsOk ? c.textPrimary : c.textSecondary),
          )
        else
          Wrap(
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: CarbonSpacing.spacing03,
            runSpacing: CarbonSpacing.spacing02,
            children: [
              if (needsOk)
                const LeadNeedsOkTag()
              else
                CarbonTag(
                  label: tag.label,
                  color: tag.color,
                  size: CarbonTagSize.small,
                ),
              if (meta.isNotEmpty)
                Text(meta, style: _body(t, color: c.textSecondary)),
            ],
          ),
      ],
    );

    final row = phone
        ? Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  dragHandle,
                  SizedBox(
                    width: CarbonSpacing.spacing06,
                    child: Padding(
                      padding: const EdgeInsets.only(
                        top: CarbonSpacing.spacing04,
                      ),
                      child: Text(
                        '${index + 1}',
                        style: _mono(t, color: c.textSecondary),
                      ),
                    ),
                  ),
                  Expanded(
                    child: Padding(
                      padding: const EdgeInsets.only(
                        top: CarbonSpacing.spacing03,
                      ),
                      child: text,
                    ),
                  ),
                ],
              ),
              Padding(
                padding: EdgeInsetsDirectional.only(
                  start: t.touchTarget + CarbonSpacing.spacing06,
                ),
                child: Align(
                  alignment: AlignmentDirectional.centerStart,
                  child: actions,
                ),
              ),
            ],
          )
        : Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              dragHandle,
              SizedBox(
                width: CarbonSpacing.spacing06,
                child: Padding(
                  padding: const EdgeInsets.only(top: CarbonSpacing.spacing03),
                  child: Text(
                    '${index + 1}',
                    style: _mono(t, color: c.textSecondary),
                  ),
                ),
              ),
              Expanded(
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    vertical: CarbonSpacing.spacing03,
                  ),
                  child: text,
                ),
              ),
              const SizedBox(width: CarbonSpacing.spacing03),
              actions,
            ],
          );

    return DecoratedBox(
      decoration: BoxDecoration(
        color: needsOk ? c.notificationBackgroundWarning : null,
        border: Border(bottom: BorderSide(color: c.borderSubtle01)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          row,
          if (reviewing)
            Padding(
              padding: const EdgeInsets.only(
                left: CarbonSpacing.spacing07,
                right: CarbonSpacing.spacing03,
                bottom: CarbonSpacing.spacing04,
              ),
              child: LeadBacklogReview(item: item, onDone: onReviewDone),
            ),
        ],
      ),
    );
  }
}

/// One dashed tile for something the lead suggests: nothing happens until the
/// owner adds it.
class _SuggestionTile extends ConsumerWidget {
  const _SuggestionTile({required this.item, required this.phone});

  final LeadBacklogItemModel item;
  final bool phone;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = CarbonTheme.of(context);
    final c = t.colors;
    final actions = Wrap(
      spacing: CarbonSpacing.spacing03,
      runSpacing: CarbonSpacing.spacing02,
      children: [
        CarbonButton(
          label: kLeadAdd,
          kind: CarbonButtonKind.tertiary,
          size: CarbonButtonSize.small,
          onPressed: () =>
              unawaited(LeadActions.of(context, ref).suggestionAdd(item.id)),
        ),
        CarbonButton(
          label: kLeadDismiss,
          kind: CarbonButtonKind.ghost,
          size: CarbonButtonSize.small,
          onPressed: () => unawaited(
            LeadActions.of(context, ref).suggestionDismiss(item.id),
          ),
        ),
      ],
    );
    final text = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(item.title, style: _body(t)),
        if (item.why != null && item.why!.isNotEmpty)
          Text(item.why!, style: _body(t, color: c.textSecondary)),
      ],
    );
    return Padding(
      padding: const EdgeInsets.only(bottom: CarbonSpacing.spacing03),
      child: CustomPaint(
        painter: _DashedBorderPainter(color: c.borderStrong01),
        child: Padding(
          padding: const EdgeInsets.all(CarbonSpacing.spacing04),
          child: phone
              ? Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    text,
                    const SizedBox(height: CarbonSpacing.spacing03),
                    actions,
                  ],
                )
              : Row(
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    Expanded(child: text),
                    const SizedBox(width: CarbonSpacing.spacing03),
                    actions,
                  ],
                ),
        ),
      ),
    );
  }
}

class _DashedBorderPainter extends CustomPainter {
  const _DashedBorderPainter({required this.color});

  final Color color;

  static const double _dash = CarbonSpacing.spacing02;
  static const double _gap = CarbonSpacing.spacing02;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = CarbonBorders.hairline;
    final outline = Path()..addRect(Offset.zero & size);
    for (final PathMetric m in outline.computeMetrics()) {
      var at = 0.0;
      while (at < m.length) {
        canvas.drawPath(m.extractPath(at, at + _dash), paint);
        at += _dash + _gap;
      }
    }
  }

  @override
  bool shouldRepaint(_DashedBorderPainter old) => old.color != color;
}

/// What an item looked like and what the lead wants to change it to, in full,
/// so the owner's OK covers exactly what they read.
class LeadBacklogReview extends ConsumerStatefulWidget {
  const LeadBacklogReview({super.key, required this.item, this.onDone});

  final LeadBacklogItemModel item;

  /// Called once an OK or keep went through.
  final VoidCallback? onDone;

  @override
  ConsumerState<LeadBacklogReview> createState() => _LeadBacklogReviewState();
}

class _LeadBacklogReviewState extends ConsumerState<LeadBacklogReview> {
  bool _busy = false;

  Future<void> _run(Future<LeadOutcome> Function(LeadActions a) send) async {
    if (_busy) return;
    final actions = LeadActions.of(context, ref);
    setState(() => _busy = true);
    final outcome = await send(actions);
    if (!mounted) return;
    setState(() => _busy = false);
    if (outcome is LeadOk) widget.onDone?.call();
  }

  @override
  Widget build(BuildContext context) {
    final t = CarbonTheme.of(context);
    final c = t.colors;
    final item = widget.item;
    final detailAsync = ref.watch(focusedLeadTaskDetailProvider(item.id));
    final detail = detailAsync.value;
    if (detail == null) {
      return detailAsync.hasError
          ? Text(kLeadCouldNotReach, style: _helper(t))
          : const Align(
              alignment: AlignmentDirectional.centerStart,
              child: CarbonLoading(size: CarbonLoadingSize.small),
            );
    }
    final meta = detail.backlog;
    final pending = meta?.pending;
    final why = meta?.why ?? item.why;
    final reason = meta?.needsOk?.reason ?? item.needsOkReason;

    final goalsChange = pending?.goals != null;
    final commandsChange = pending?.commands != null;
    final pendingTitles = {
      for (final g in pending?.goals ?? const <LeadBacklogPendingGoal>[]) g.title,
    };
    final pendingCommands = {...?pending?.commands};
    final newTitle = pending?.title;
    final retitled = newTitle != null && newTitle != item.title;
    final currentGoals = [
      for (final g in detail.goals)
        if (g.state != LeadGoalState.dropped) g,
    ];

    Widget goalLine(String text, {bool struck = false}) => Padding(
      padding: const EdgeInsets.only(bottom: CarbonSpacing.spacing02),
      child: Text(
        text,
        style: _body(t, color: struck ? c.textSecondary : c.textPrimary)
            .copyWith(
              decoration: struck
                  ? TextDecoration.lineThrough
                  : TextDecoration.none,
            ),
      ),
    );

    Widget commandLine(String command, {bool struck = false}) => Padding(
      padding: const EdgeInsets.only(bottom: CarbonSpacing.spacing02),
      child: Text.rich(
        TextSpan(
          style: _body(t, color: c.textSecondary),
          children: [
            const TextSpan(text: kLeadMayRun),
            TextSpan(
              text: command,
              style: _mono(
                t,
                color: struck ? c.textSecondary : c.textPrimary,
              ).copyWith(
                decoration: struck
                    ? TextDecoration.lineThrough
                    : TextDecoration.none,
              ),
            ),
          ],
        ),
      ),
    );

    final canKeep = pending != null;
    final unconfirmed = item.confirmedAt == null && item.needsOkReason == null;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (why != null && why.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(bottom: CarbonSpacing.spacing03),
            child: Text(
              meta?.whyQuoted == true ? '“$why”' : why,
              style: _body(t, color: c.textSecondary),
            ),
          ),
        if (reason != null && reason.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(bottom: CarbonSpacing.spacing03),
            child: Text(leadNeedsOkReason(reason), style: _body(t)),
          ),
        if (pending?.dropWhy != null)
          Padding(
            padding: const EdgeInsets.only(bottom: CarbonSpacing.spacing03),
            child: Text(
              '$kLeadDrop · ${pending!.dropWhy}',
              style: _body(t),
            ),
          ),
        if (retitled) ...[
          goalLine(item.title, struck: true),
          goalLine(newTitle),
        ],
        for (final g in currentGoals)
          goalLine(
            leadPlanGoal(g.title),
            struck: goalsChange && !pendingTitles.contains(g.title),
          ),
        for (final g in pending?.goals ?? const <LeadBacklogPendingGoal>[])
          if (!currentGoals.any((o) => o.title == g.title))
            goalLine(leadPlanGoal(g.title)),
        for (final cmd in detail.allowedCommands)
          commandLine(
            cmd.command,
            struck: commandsChange && !pendingCommands.contains(cmd.command),
          ),
        for (final cmd in pending?.commands ?? const <String>[])
          if (!detail.allowedCommands.any((a) => a.command == cmd))
            commandLine(cmd),
        const SizedBox(height: CarbonSpacing.spacing03),
        Wrap(
          spacing: CarbonSpacing.spacing03,
          runSpacing: CarbonSpacing.spacing03,
          children: [
            CarbonButton(
              label: kLeadOk,
              kind: CarbonButtonKind.primary,
              size: CarbonButtonSize.small,
              onPressed: _busy
                  ? null
                  : () => unawaited(_run((a) => a.backlogOk(item.id, digest: item.digest))),
            ),
            if (canKeep)
              CarbonButton(
                label: kLeadKeepAsIs,
                kind: CarbonButtonKind.secondary,
                size: CarbonButtonSize.small,
                onPressed: _busy
                    ? null
                    : () => unawaited(_run((a) => a.backlogKeep(item.id))),
              ),
            if (unconfirmed)
              CarbonButton(
                label: kLeadStart,
                kind: CarbonButtonKind.secondary,
                size: CarbonButtonSize.small,
                onPressed: _busy
                    ? null
                    : () => unawaited(_run((a) => a.startTask(item.id, digest: item.digest))),
              ),
          ],
        ),
      ],
    );
  }
}

/// Presents the backlog as the phone's sheet.
Future<void> showLeadBacklogSheet(
  BuildContext context, {
  required String sessionId,
}) => showCarbonModal<void>(
  context,
  presentation: const CarbonBottomSheetPresentation(),
  builder: (sheetContext) => LeadBacklogPanel(
    sessionId: sessionId,
    sheet: true,
    onClose: () => Navigator.of(sheetContext).pop(),
  ),
);
