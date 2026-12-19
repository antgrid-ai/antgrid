import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../lead/lead_strings.dart';
import '../../lead/lead_time.dart';
import '../../lead/lead_ui_api.dart';
import '../../models/lead_state.dart';
import '../../util/relative_time.dart';
import 'lead_decisions_panel.dart'
    show leadHasPanelDecisions, leadPanelDecisionCount;
import 'lead_glyph.dart';
import 'lead_worker_settings.dart';

/// Active tasks at which the desktop strip stops drawing one chip each.
const int kLeadStripCollapseAt = 5;

/// The project's tasks as one strip: a chip per active task on desktop, a
/// single count header on the phone. What needs the user sorts first so it is
/// the chip they see when the strip is crowded.
class LeadTaskStrip extends ConsumerStatefulWidget {
  const LeadTaskStrip({
    super.key,
    required this.state,
    required this.phone,
    required this.onOpenTask,
    required this.onOpenTodos,
    this.todosOpen = false,
    required this.onOpenDecisions,
    this.decisionsOpen = false,
  });

  final LeadStateModel state;
  final bool phone;
  final void Function(String taskId) onOpenTask;

  /// Opens the to-do list: the desktop panel or the phone's sheet.
  final VoidCallback onOpenTodos;

  /// The desktop to-do panel is showing, so its pill reads as pressed.
  final bool todosOpen;

  /// Opens the project's decisions: the desktop panel or the phone's sheet.
  final VoidCallback onOpenDecisions;

  /// The desktop Decisions panel is showing, so its pill reads as pressed.
  final bool decisionsOpen;

  @override
  ConsumerState<LeadTaskStrip> createState() => _LeadTaskStripState();
}

class _LeadTaskStripState extends ConsumerState<LeadTaskStrip> {
  bool _listOpen = false;
  bool _doneOpen = false;

  /// How many decisions the Decisions entry counts, or null when there are
  /// none to show; set at the top of each build.
  int? _decisions;

  static int _rank(LeadTaskState s) => switch (s) {
    LeadTaskState.needsYou => 0,
    LeadTaskState.inControl => 1,
    LeadTaskState.paused => 3,
    LeadTaskState.queued => 4,
    _ => 2,
  };

  List<LeadTaskModel> _active() {
    final tasks = widget.state.tasks.where(leadTaskActive).toList();
    tasks.sort((a, b) {
      final byState = _rank(a.state).compareTo(_rank(b.state));
      return byState != 0 ? byState : a.order.compareTo(b.order);
    });
    return tasks;
  }

  List<LeadTaskModel> _finished() {
    final tasks = widget.state.tasks.where(leadTaskFinished).toList();
    tasks.sort((a, b) => a.order.compareTo(b.order));
    return tasks;
  }

  @override
  Widget build(BuildContext context) {
    final active = _active();
    final finished = _finished();
    final todos = widget.state.todos;
    final upNext = todos.upNext.length;
    final hasTodos =
        upNext > 0 ||
        todos.suggestions.isNotEmpty ||
        todos.waitingPlan != null;
    final hasDecisions = leadHasPanelDecisions(widget.state);
    _decisions = hasDecisions ? leadPanelDecisionCount(widget.state) : null;
    if (active.isEmpty && finished.isEmpty && !hasTodos && !hasDecisions) {
      return const SizedBox.shrink();
    }

    final needsYou = active
        .where((t) => t.state == LeadTaskState.needsYou)
        .length;
    final total = active.length + finished.length;

    return Semantics(
      container: true,
      label: kLeadTasksAria,
      child: widget.phone
          ? _phone(
              context,
              active,
              finished,
              total,
              needsYou,
              upNext,
              hasTodos,
            )
          : _withSettings(
              LayoutBuilder(
                builder: (context, box) => _desktop(
                  context,
                  box.maxWidth,
                  active,
                  finished,
                  total,
                  needsYou,
                  upNext,
                  hasTodos,
                ),
              ),
            ),
    );
  }

  Widget _phone(
    BuildContext context,
    List<LeadTaskModel> active,
    List<LeadTaskModel> finished,
    int total,
    int needsYou,
    int upNext,
    bool hasTodos,
  ) {
    final t = CarbonTheme.of(context);
    // With no tasks the list would hold only the to-do and decisions rows, so
    // those are the header.
    if (total == 0) {
      return Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (hasTodos) _todosRow(context, upNext),
          ?_decisionsRow(context),
        ],
      );
    }
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _header(
          t,
          leadStripCollapsed(total, needsYou, upNext: upNext),
          // The phone's list opens downward from a top strip.
          icon: _listOpen ? CarbonIcons.chevronUp : CarbonIcons.chevronDown,
        ),
        if (_listOpen)
          _capped(context, [
            for (final task in [...active, ...finished])
              _listRow(context, task),
            if (hasTodos) _todosRow(context, upNext),
            ?_decisionsRow(context),
            if (leadHasStartedTask(widget.state))
              const Align(
                alignment: AlignmentDirectional.centerStart,
                child: LeadWorkerSettings(),
              ),
          ]),
      ],
    );
  }

  /// The workers' settings close the strip's line once a task has started;
  /// before that they sit on the drafts. The chips measure what is left.
  Widget _withSettings(Widget strip) {
    if (!leadHasStartedTask(widget.state)) return strip;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(child: strip),
        const SizedBox(width: _gap),
        const LeadWorkerSettings(),
      ],
    );
  }

  Widget _desktop(
    BuildContext context,
    double width,
    List<LeadTaskModel> active,
    List<LeadTaskModel> finished,
    int total,
    int needsYou,
    int upNext,
    bool hasTodos,
  ) {
    final t = CarbonTheme.of(context);
    final collapse =
        active.length >= kLeadStripCollapseAt ||
        _chipsWidth(
          context,
          active,
          finished,
          upNext: upNext,
          hasTodos: hasTodos,
        ) >
        width;

    if (collapse) {
      final label = leadStripCollapsed(total, needsYou, upNext: upNext);
      return Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _header(
            t,
            label,
            icon: _listOpen
                ? CarbonIcons.chevronDown
                : CarbonIcons.chevronRight,
          ),
          if (_listOpen)
            _capped(context, [
              for (final task in [...active, ...finished])
                _listRow(context, task),
              if (hasTodos) _todosRow(context, upNext),
              ?_decisionsRow(context),
            ]),
        ],
      );
    }

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SizedBox(
          height: t.controlHeight,
          child: Row(
            children: [
              for (final task in active) ...[
                _chip(context, task),
                const SizedBox(width: _gap),
              ],
              if (hasTodos)
                _pill(
                  context,
                  leadUpNextToggle(upNext),
                  pressed: widget.todosOpen,
                  onPressed: _toggleTodos,
                ),
              if (_decisions case final n?)
                _pill(
                  context,
                  leadDecisionsRow(n),
                  pressed: widget.decisionsOpen,
                  onPressed: _toggleDecisions,
                ),
              if (finished.isNotEmpty)
                _pill(
                  context,
                  leadDoneToggle(finished.length),
                  open: _doneOpen,
                  onPressed: () => setState(() => _doneOpen = !_doneOpen),
                ),
            ],
          ),
        ),
        if (_doneOpen)
          _capped(context, [
            for (final task in finished) _doneRow(context, task),
          ]),
      ],
    );
  }

  void _toggleTodos() {
    if (widget.todosOpen) {
      ref.read(leadTodosPanelProvider.notifier).set(null);
    } else {
      widget.onOpenTodos();
    }
  }

  void _toggleDecisions() {
    if (widget.decisionsOpen) {
      ref.read(leadDecisionsPanelProvider.notifier).set(null);
    } else {
      widget.onOpenDecisions();
    }
  }

  /// A long task list scrolls inside a share of the space that is really
  /// there, so it cannot push the transcript and composer out of the column.
  Widget _capped(BuildContext context, List<Widget> rows) {
    final mq = MediaQuery.of(context);
    final room = mq.size.height - mq.viewInsets.bottom;
    return ConstrainedBox(
      constraints: BoxConstraints(maxHeight: room * 0.4),
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: rows,
        ),
      ),
    );
  }

  Color? _fill(CarbonThemeData t, CarbonInteractionState s, Color? rest) =>
      s.pressed
      ? t.colors.layerActive01
      : s.hovered
      ? t.colors.layerHover01
      : rest;

  static const double _gap = CarbonSpacing.spacing03;
  static const double _padX = CarbonSpacing.spacing04;

  TextStyle _chipStyle(CarbonThemeData t) =>
      (t.isTouch ? t.typography.body : t.typography.label).copyWith(
        color: t.colors.textPrimary,
      );

  /// A chip's name and progress, the progress in mono so "1/3" columns line up.
  InlineSpan _chipSpan(CarbonThemeData t, LeadTaskModel task) {
    final style = _chipStyle(t);
    if (task.state == LeadTaskState.queued) {
      return TextSpan(text: leadChipQueued(task.short), style: style);
    }
    return TextSpan(
      style: style,
      children: [
        TextSpan(text: '${task.short} '),
        TextSpan(
          text: '${task.n}/${task.m}',
          style: t.typography.code.copyWith(color: t.colors.textPrimary),
        ),
      ],
    );
  }

  /// What the chips would take on one line. Measured because the label widths
  /// are arbitrary; a row that overflowed would clip the task that needs you.
  double _chipsWidth(
    BuildContext context,
    List<LeadTaskModel> active,
    List<LeadTaskModel> finished, {
    required int upNext,
    required bool hasTodos,
  }) {
    final t = CarbonTheme.of(context);
    final scaler = MediaQuery.textScalerOf(context);
    double textWidth(InlineSpan span) {
      final p = TextPainter(
        text: span,
        textDirection: TextDirection.ltr,
        textScaler: scaler,
        maxLines: 1,
      )..layout();
      final w = p.width;
      p.dispose();
      return w;
    }

    final glyph = t.typography.body.fontSize! * 0.6;
    final chevron = _gap + t.iconSize;
    var sum = 0.0;
    for (final task in active) {
      sum += _padX * 2 + glyph + _gap + textWidth(_chipSpan(t, task)) + _gap;
    }
    if (hasTodos) {
      sum +=
          _padX * 2 +
          textWidth(
            TextSpan(text: leadUpNextToggle(upNext), style: _chipStyle(t)),
          ) +
          chevron +
          _gap;
    }
    if (_decisions case final n?) {
      sum +=
          _padX * 2 +
          textWidth(TextSpan(text: leadDecisionsRow(n), style: _chipStyle(t))) +
          chevron +
          _gap;
    }
    if (finished.isNotEmpty) {
      sum +=
          _padX * 2 +
          textWidth(
            TextSpan(
              text: leadDoneToggle(finished.length),
              style: _chipStyle(t),
            ),
          ) +
          chevron;
    }
    return sum;
  }

  Widget _chip(BuildContext context, LeadTaskModel task) {
    final t = CarbonTheme.of(context);
    final word = leadStateWord(task.state).toLowerCase();
    return CarbonTooltip(
      message: '${task.title} · $word',
      child: CarbonInteraction(
        label: '${task.short}, $word',
        onPressed: () => widget.onOpenTask(task.id),
        builder: (context, s, _) => _surface(
          t,
          s,
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              LeadGlyph(state: task.state),
              const SizedBox(width: _gap),
              Text.rich(_chipSpan(t, task), maxLines: 1),
            ],
          ),
        ),
      ),
    );
  }

  Widget _pill(
    BuildContext context,
    String label, {
    required VoidCallback onPressed,
    bool pressed = false,
    bool? open,
  }) {
    final t = CarbonTheme.of(context);
    final isOpen = open ?? pressed;
    return Semantics(
      toggled: pressed,
      child: CarbonInteraction(
        label: label,
        onPressed: onPressed,
        builder: (context, s, _) => _surface(
          t,
          s,
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(label, maxLines: 1, style: _chipStyle(t)),
              const SizedBox(width: _gap),
              CarbonIcon(
                isOpen ? CarbonIcons.chevronDown : CarbonIcons.chevronRight,
              ),
            ],
          ),
          selected: pressed,
        ),
      ),
    );
  }

  Widget _surface(
    CarbonThemeData t,
    CarbonInteractionState s,
    Widget child, {
    bool selected = false,
  }) => CarbonFocusRing(
        visible: s.focusVisible,
        child: ConstrainedBox(
          constraints: BoxConstraints(minHeight: t.controlHeight),
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: _fill(
                t,
                s,
                selected ? t.colors.layerSelected01 : t.colors.layer01,
              ),
            ),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: _padX),
              child: Center(widthFactor: 1, child: child),
            ),
          ),
        ),
      );

  Widget _header(
    CarbonThemeData t,
    String label, {
    required CarbonIcons icon,
  }) => Align(
    alignment: AlignmentDirectional.centerStart,
    child: ConstrainedBox(
      constraints: BoxConstraints(minHeight: t.controlHeight),
      child: Center(
        widthFactor: 1,
        child: CarbonLink(
          label: label,
          icon: CarbonIcon(icon),
          button: true,
          expanded: _listOpen,
          onPressed: () => setState(() => _listOpen = !_listOpen),
        ),
      ),
    ),
  );

  /// The to-do list is reached from the task list where the desktop pill and the
  /// phone header have no room for a second target.
  Widget _todosRow(BuildContext context, int upNext) =>
      _openRow(context, leadUpNextToggle(upNext), widget.onOpenTodos);

  /// Under the to-do row, for the same reason; null with no decisions.
  Widget? _decisionsRow(BuildContext context) => switch (_decisions) {
    final n? => _openRow(context, leadDecisionsRow(n), widget.onOpenDecisions),
    null => null,
  };

  Widget _openRow(BuildContext context, String label, VoidCallback onPressed) {
    final t = CarbonTheme.of(context);
    return CarbonInteraction(
      label: label,
      onPressed: onPressed,
      builder: (context, s, _) => CarbonFocusRing(
        visible: s.focusVisible,
        child: ConstrainedBox(
          constraints: BoxConstraints(minHeight: t.controlHeight),
          child: DecoratedBox(
            decoration: BoxDecoration(color: _fill(t, s, null)),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: _padX),
              child: _withChevron(
                Text(label, maxLines: 1, style: _chipStyle(t)),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _withChevron(Widget text, {Color? color}) => Row(
    children: [
      Flexible(child: text),
      const SizedBox(width: _gap),
      CarbonIcon(CarbonIcons.chevronRight, color: color),
    ],
  );

  Widget _listRow(BuildContext context, LeadTaskModel task) {
    final t = CarbonTheme.of(context);
    final style = _chipStyle(t);
    final right = switch (task.state) {
      LeadTaskState.working ||
      LeadTaskState.unknown => '${task.n} of ${task.m}',
      _ => leadStateWord(task.state),
    };
    return CarbonInteraction(
      label: '${task.title}, $right',
      onPressed: () => widget.onOpenTask(task.id),
      builder: (context, s, _) => CarbonFocusRing(
        visible: s.focusVisible,
        child: ConstrainedBox(
          constraints: BoxConstraints(minHeight: t.controlHeight),
          child: DecoratedBox(
            decoration: BoxDecoration(color: _fill(t, s, null)),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: _padX),
              child: Row(
                children: [
                  LeadGlyph(state: task.state),
                  const SizedBox(width: _gap),
                  Expanded(
                    child: Text(
                      task.title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: style,
                    ),
                  ),
                  const SizedBox(width: _gap),
                  Text(
                    right,
                    maxLines: 1,
                    style: style.copyWith(color: t.colors.textSecondary),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _doneRow(BuildContext context, LeadTaskModel task) {
    final t = CarbonTheme.of(context);
    final label = task.state == LeadTaskState.cancelled
        ? '${task.title} · $kLeadStateCancelled'
        : leadDoneStripRow(
            task.title,
            clockTime(
              leadTime(task.finishedAt ?? task.lastActivityAt ?? task.asked),
            ),
            task.doneSummary,
          );
    return CarbonInteraction(
      label: label,
      onPressed: () => widget.onOpenTask(task.id),
      builder: (context, s, _) => CarbonFocusRing(
        visible: s.focusVisible,
        child: ConstrainedBox(
          constraints: BoxConstraints(minHeight: t.controlHeight),
          child: DecoratedBox(
            decoration: BoxDecoration(color: _fill(t, s, null)),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: _padX),
              child: _withChevron(
                Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: _chipStyle(t).copyWith(color: t.colors.textSecondary),
                ),
                color: t.colors.iconSecondary,
              ),
            ),
          ),
        ),
      ),
    );
  }
}
