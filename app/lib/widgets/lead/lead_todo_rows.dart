import 'dart:async';
import 'dart:ui' show PathMetric;

import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../lead/lead_strings.dart';
import '../../lead/lead_time.dart';
import '../../lead/lead_ui_api.dart';
import '../../models/lead_state.dart';
import '../../util/relative_time.dart';
import 'lead_issue_link.dart';
import 'lead_stop_line.dart';

TextStyle _body(CarbonThemeData t, {Color? color}) =>
    t.typography.body.copyWith(color: color ?? t.colors.textPrimary);

TextStyle _helper(CarbonThemeData t) =>
    t.typography.helper.copyWith(color: t.colors.textHelper);

TextStyle _mono(CarbonThemeData t, {Color? color}) =>
    t.typography.code.copyWith(color: color ?? t.colors.textPrimary);

/// The "Up next" rows of the Tasks tab: where the items were imported from, the
/// Keep going switch and the queue, which can be reordered.
///
/// Which items are open for review is the caller's, so it outlives a fold of
/// the group.
class LeadUpNextSection extends ConsumerWidget {
  const LeadUpNextSection({
    super.key,
    required this.todos,
    required this.reviewing,
    required this.onReview,
    required this.onReviewDone,
  });

  final LeadTodosModel todos;
  final Set<String> reviewing;
  final ValueChanged<String> onReview;
  final ValueChanged<String> onReviewDone;

  LeadPlanHeaderModel? get _importPlan {
    LeadPlanHeaderModel? newest;
    for (final p in todos.plans) {
      if (p.status != LeadPlanStatus.confirmed) continue;
      if (newest == null || p.at >= newest.at) newest = p;
    }
    return newest;
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = CarbonTheme.of(context);
    final c = t.colors;
    final phone = leadIsPhone(context);
    final items = todos.upNext;
    final plan = _importPlan;
    final sub = leadTodosSub(
      file: plan == null ? null : leadPlanSourceName(plan),
      time: plan == null ? null : clockTime(leadTime(plan.at)),
      phone: phone,
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (sub != null) ...[
          Text(sub, style: _body(t, color: c.textSecondary)),
          const SizedBox(height: CarbonSpacing.spacing03),
        ],
        _keepGoing(context, ref, phone),
        const SizedBox(height: CarbonSpacing.spacing03),
        ReorderableList(
          shrinkWrap: true,
          primary: false,
          physics: const NeverScrollableScrollPhysics(),
          itemCount: items.length,
          onReorderItem: (from, to) {
            if (to == from) return;
            unawaited(
              LeadActions.of(context, ref).todoMove(items[from].id, to + 1),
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
            reviewing: reviewing.contains(items[i].id),
            onReview: () => onReview(items[i].id),
            onReviewDone: () => onReviewDone(items[i].id),
          ),
        ),
      ],
    );
  }

  Widget _keepGoing(BuildContext context, WidgetRef ref, bool phone) {
    final t = CarbonTheme.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        CarbonToggle(
          labelText: kLeadKeepGoing,
          hideStateText: true,
          value: todos.keepGoing,
          onChanged: (on) =>
              unawaited(LeadActions.of(context, ref).setKeepGoing(on)),
        ),
        const SizedBox(height: CarbonSpacing.spacing02),
        Text(
          phone ? kLeadKeepGoingHelpPhone : kLeadKeepGoingHelp,
          style: _helper(t),
        ),
        if (todos.keepGoing && todos.keepGoingWaits)
          Text(
            kLeadKeepGoingWaits,
            style: _body(t, color: t.colors.textSecondary),
          ),
      ],
    );
  }
}

/// The "Suggested" rows of the Tasks tab.
class LeadSuggestedSection extends StatelessWidget {
  const LeadSuggestedSection({super.key, required this.items});

  final List<LeadTodoItemModel> items;

  @override
  Widget build(BuildContext context) {
    final phone = leadIsPhone(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        for (final s in items) _SuggestionTile(key: ValueKey(s.id), item: s, phone: phone),
      ],
    );
  }
}

/// The "Dropped" rows of the Tasks tab: what was dropped, and what an import
/// left out.
class LeadDroppedSection extends StatelessWidget {
  const LeadDroppedSection({super.key, required this.todos});

  final LeadTodosModel todos;

  @override
  Widget build(BuildContext context) {
    final t = CarbonTheme.of(context);
    final style = _body(t, color: t.colors.textSecondary);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        for (final d in todos.dropped)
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
              style: style,
            ),
          ),
        for (final l in todos.leftOut)
          Padding(
            padding: const EdgeInsets.only(top: CarbonSpacing.spacing02),
            child: Text(leadLeftOutAtImport(l.text, l.why), style: style),
          ),
      ],
    );
  }
}

/// The tag for an item someone else added; the owner's own items carry none.
({String label, CarbonTagColor color})? _sourceTag(LeadTodoItemModel i) =>
    switch (i.source) {
      LeadTodosSource.agent => (
        label: kLeadSourceAgentFound,
        color: CarbonTagColor.teal,
      ),
      LeadTodosSource.lead => (
        label: kLeadSourceLeadSuggested,
        color: CarbonTagColor.purple,
      ),
      _ => null,
    };

/// The line under an item's title: its order note, what it waits on, where an
/// agent found it, and why it needs the owner's OK.
String _metaLine(LeadTodoItemModel i) => [
  if (i.needsOkReason != null && i.needsOkReason!.isNotEmpty)
    i.needsOkReason!,
  if (i.orderNote != null && i.orderNote!.isNotEmpty) i.orderNote!,
  if (i.waitsOn != null && i.waitsOn!.isNotEmpty) leadAfterTask(i.waitsOn!),
  if (i.foundInTitle != null && i.foundInTitle!.isNotEmpty)
    leadFoundIn(i.foundInTitle!),
].join(' · ');

/// The phone has no room for a tag, so its one line names the source too.
String _phoneMetaLine(LeadTodoItemModel i) {
  String? present(String? s) => s == null || s.isEmpty ? null : s;
  final reason = i.needsOkReason;
  if (reason != null) return leadNeedsOkReason(reason);
  final waitsOn = present(i.waitsOn);
  final agent = i.source == LeadTodosSource.agent;
  if (agent && i.ready && waitsOn == null && present(i.orderNote) == null) {
    return kLeadAgentFoundReady;
  }
  return [
    ?_sourceTag(i)?.label,
    ?present(i.orderNote),
    if (waitsOn != null) leadAfterTask(waitsOn),
    if (present(i.foundInTitle) case final found?) leadFoundIn(found),
  ].join(' · ');
}

/// Needs the owner's OK: unconfirmed, or changed by the lead since.
bool _needsReview(LeadTodoItemModel i) =>
    i.needsOkReason != null || i.confirmedAt == null;

/// A status, not a tag: Carbon's tag colours have no yellow, and a warning is
/// drawn as the status icon followed by plain words.
class LeadNeedsOkStatus extends StatelessWidget {
  const LeadNeedsOkStatus({super.key});

  @override
  Widget build(BuildContext context) {
    final t = CarbonTheme.of(context);
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        const CarbonStatusIcon(CarbonStatusKind.warning),
        const SizedBox(width: CarbonSpacing.spacing02),
        Flexible(
          child: Text(
            kLeadSourceNeedsOk,
            style: t.typography.body.copyWith(color: t.colors.textPrimary),
          ),
        ),
      ],
    );
  }
}

class _UpNextRow extends ConsumerStatefulWidget {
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

  final LeadTodoItemModel item;
  final int index;
  final int count;
  final bool phone;
  final bool reviewing;
  final VoidCallback onReview;
  final VoidCallback onReviewDone;

  @override
  ConsumerState<_UpNextRow> createState() => _UpNextRowState();
}

class _UpNextRowState extends ConsumerState<_UpNextRow> {
  bool _starting = false;

  LeadTodoItemModel get item => widget.item;
  int get index => widget.index;
  int get count => widget.count;
  bool get phone => widget.phone;
  bool get reviewing => widget.reviewing;
  VoidCallback get onReview => widget.onReview;
  VoidCallback get onReviewDone => widget.onReviewDone;

  Future<void> _start() async {
    if (_starting) return;
    final actions = LeadActions.of(context, ref);
    setState(() => _starting = true);
    await actions.startTask(item.id, digest: item.digest);
    if (mounted) setState(() => _starting = false);
  }

  void _menu(BuildContext anchor, BuildContext context, WidgetRef ref) {
    final box = anchor.findRenderObject();
    if (box is! RenderBox || !box.attached) return;
    final at = box.localToGlobal(Offset(0, box.size.height));
    final actions = LeadActions.of(context, ref);
    void move(int position) =>
        unawaited(actions.todoMove(item.id, position));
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
        onPressed: () => unawaited(actions.todoDrop(item.id)),
      ),
    ], semanticLabel: leadMoreFor(item.title));
  }

  @override
  Widget build(BuildContext context) {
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
          // Ghost: these repeat down the list, and Carbon keeps row actions
          // quiet so the task titles carry it.
          if (canStart)
            CarbonButton(
              label: kLeadStart,
              kind: CarbonButtonKind.ghost,
              size: CarbonButtonSize.small,
              busy: _starting,
              onPressed: () => unawaited(_start()),
            ),
          if (review)
            CarbonButton(
              label: kLeadReview,
              kind: CarbonButtonKind.ghost,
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

    final desktopMeta = <Widget>[
      if (needsOk)
        const LeadNeedsOkStatus()
      else if (tag != null)
        CarbonTag(
          label: tag.label,
          color: tag.color,
          size: CarbonTagSize.small,
        ),
      if (item.link != null)
        const CarbonTag(
          label: kLeadFromTracker,
          color: CarbonTagColor.gray,
          size: CarbonTagSize.small,
        ),
      if (meta.isNotEmpty) Text(meta, style: _body(t, color: c.textSecondary)),
    ];
    final text = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(item.title, style: _body(t)),
        if (phone && meta.isNotEmpty) ...[
          const SizedBox(height: CarbonSpacing.spacing02),
          Text(
            meta,
            style: _helper(
              t,
            ).copyWith(color: needsOk ? c.textPrimary : c.textSecondary),
          ),
        ] else if (!phone && desktopMeta.isNotEmpty) ...[
          const SizedBox(height: CarbonSpacing.spacing02),
          Wrap(
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: CarbonSpacing.spacing03,
            runSpacing: CarbonSpacing.spacing02,
            children: desktopMeta,
          ),
        ],
        if (item.link != null)
          LeadIssueLink(link: item.link!, showTag: phone),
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
              child: LeadTodosReview(item: item, onDone: onReviewDone),
            ),
        ],
      ),
    );
  }
}

/// One dashed tile for something the lead suggests: nothing happens until the
/// owner adds it.
class _SuggestionTile extends ConsumerStatefulWidget {
  const _SuggestionTile({
    super.key,
    required this.item,
    required this.phone,
  });

  final LeadTodoItemModel item;
  final bool phone;

  @override
  ConsumerState<_SuggestionTile> createState() => _SuggestionTileState();
}

class _SuggestionTileState extends ConsumerState<_SuggestionTile> {
  /// The button whose request is running.
  String? _sending;

  Future<void> _run(
    String button,
    Future<LeadOutcome> Function(LeadActions a) send,
  ) async {
    if (_sending != null) return;
    final actions = LeadActions.of(context, ref);
    setState(() => _sending = button);
    await send(actions);
    if (mounted) setState(() => _sending = null);
  }

  @override
  Widget build(BuildContext context) {
    final item = widget.item;
    final phone = widget.phone;
    final t = CarbonTheme.of(context);
    final c = t.colors;
    final actions = Wrap(
      spacing: CarbonSpacing.spacing03,
      runSpacing: CarbonSpacing.spacing02,
      children: [
        CarbonButton(
          label: kLeadAdd,
          kind: CarbonButtonKind.ghost,
          size: CarbonButtonSize.small,
          busy: _sending == 'add',
          onPressed: _sending == null || _sending == 'add'
              ? () => unawaited(_run('add', (a) => a.suggestionAdd(item.id)))
              : null,
        ),
        CarbonButton(
          label: kLeadDismiss,
          kind: CarbonButtonKind.ghost,
          size: CarbonButtonSize.small,
          busy: _sending == 'dismiss',
          onPressed: _sending == null || _sending == 'dismiss'
              ? () => unawaited(
                  _run('dismiss', (a) => a.suggestionDismiss(item.id)),
                )
              : null,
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
class LeadTodosReview extends ConsumerStatefulWidget {
  const LeadTodosReview({super.key, required this.item, this.onDone});

  final LeadTodoItemModel item;

  /// Called once an OK or keep went through.
  final VoidCallback? onDone;

  @override
  ConsumerState<LeadTodosReview> createState() => _LeadTodosReviewState();
}

class _LeadTodosReviewState extends ConsumerState<LeadTodosReview> {
  /// The button whose request is running.
  String? _sending;

  bool get _busy => _sending != null;

  Future<void> _run(
    String button,
    Future<LeadOutcome> Function(LeadActions a) send,
  ) async {
    if (_busy) return;
    final actions = LeadActions.of(context, ref);
    setState(() => _sending = button);
    final outcome = await send(actions);
    if (!mounted) return;
    setState(() => _sending = null);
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
    final meta = detail.todos;
    final pending = meta?.pending;
    final why = meta?.why ?? item.why;
    final reason = meta?.needsOk?.reason ?? item.needsOkReason;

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

    final goalLines = <Widget>[];
    final proposed = pending?.goals;
    if (proposed == null) {
      for (final g in currentGoals) {
        goalLines.add(goalLine(leadPlanGoal(g.title)));
        if (leadStopAfter(currentGoals, g) case final stop?) {
          goalLines.add(LeadStopLine(stop: stop));
        }
      }
    } else {
      // In the proposed order, which is the order of work a stop divides; a
      // goal or a stop the proposal removes stays where it was.
      final kept = {for (final g in proposed) g.title};
      final rest = [...currentGoals];
      void strikeStop(LeadGoalModel g, LeadStopKind? now) {
        if (leadStopAfter(currentGoals, g) case final stop? when stop != now) {
          goalLines.add(LeadStopLine(stop: stop, removed: true));
        }
      }

      void strikeRemoved() {
        while (rest.isNotEmpty && !kept.contains(rest.first.title)) {
          final gone = rest.removeAt(0);
          goalLines.add(goalLine(leadPlanGoal(gone.title), struck: true));
          strikeStop(gone, null);
        }
      }

      strikeRemoved();
      for (final g in proposed) {
        final stop = g == proposed.last ? null : g.stop;
        goalLines.add(goalLine(leadPlanGoal(g.title)));
        final was = rest.indexWhere((o) => o.title == g.title);
        if (was >= 0) strikeStop(rest.removeAt(was), stop);
        if (stop != null) goalLines.add(LeadStopLine(stop: stop));
        strikeRemoved();
      }
    }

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
        if ((meta?.link ?? item.link) case final link?)
          Padding(
            padding: const EdgeInsets.only(bottom: CarbonSpacing.spacing03),
            child: Align(
              alignment: Alignment.centerLeft,
              child: LeadIssueLink(link: link),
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
        ...goalLines,
        const SizedBox(height: CarbonSpacing.spacing03),
        Wrap(
          spacing: CarbonSpacing.spacing03,
          runSpacing: CarbonSpacing.spacing03,
          children: [
            CarbonButton(
              label: kLeadTodoConfirm,
              kind: CarbonButtonKind.tertiary,
              size: CarbonButtonSize.small,
              busy: _sending == 'ok',
              onPressed: _sending == 'ok' || !_busy
                  ? () => unawaited(
                      _run(
                        'ok',
                        (a) => a.todoOk(item.id, digest: item.digest),
                      ),
                    )
                  : null,
            ),
            if (canKeep)
              CarbonButton(
                label: kLeadKeepAsIs,
                kind: CarbonButtonKind.ghost,
                size: CarbonButtonSize.small,
                busy: _sending == 'keep',
                onPressed: _sending == 'keep' || !_busy
                    ? () => unawaited(
                        _run('keep', (a) => a.todoKeep(item.id)),
                      )
                    : null,
              ),
            if (unconfirmed)
              CarbonButton(
                label: kLeadStart,
                kind: CarbonButtonKind.ghost,
                size: CarbonButtonSize.small,
                busy: _sending == 'start',
                onPressed: _sending == 'start' || !_busy
                    ? () => unawaited(
                        _run(
                          'start',
                          (a) => a.startTask(item.id, digest: item.digest),
                        ),
                      )
                    : null,
              ),
          ],
        ),
      ],
    );
  }
}
