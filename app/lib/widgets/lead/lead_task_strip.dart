import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../lead/lead_strings.dart';
import '../../lead/lead_time.dart';
import '../../lead/lead_ui_api.dart';
import '../../models/lead_state.dart';
import '../../util/relative_time.dart';
import 'lead_glyph.dart';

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
    required this.onOpenBacklog,
    this.backlogOpen = false,
  });

  final LeadStateModel state;
  final bool phone;
  final void Function(String taskId) onOpenTask;

  /// Opens the backlog: the desktop panel or the phone's sheet.
  final VoidCallback onOpenBacklog;

  /// The desktop backlog panel is showing, so its pill reads as pressed.
  final bool backlogOpen;

  @override
  ConsumerState<LeadTaskStrip> createState() => _LeadTaskStripState();
}

class _LeadTaskStripState extends ConsumerState<LeadTaskStrip> {
  bool _listOpen = false;
  bool _doneOpen = false;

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
    final backlog = widget.state.backlog;
    final upNext = backlog.upNext.length;
    final hasBacklog =
        upNext > 0 ||
        backlog.suggestions.isNotEmpty ||
        backlog.waitingPlan != null;
    if (active.isEmpty && finished.isEmpty && !hasBacklog) {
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
              hasBacklog,
            )
          : LayoutBuilder(
              builder: (context, box) => _desktop(
                context,
                box.maxWidth,
                active,
                finished,
                total,
                needsYou,
                upNext,
                hasBacklog,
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
    bool hasBacklog,
  ) {
    final t = CarbonTheme.of(context);
    // With no tasks the list would hold only the backlog row, so the header is
    // that row.
    if (total == 0) return _backlogRow(context, upNext);
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _header(
          t,
          leadStripCollapsed(
            total,
            needsYou,
            phone: true,
            open: _listOpen,
            upNext: upNext,
          ),
        ),
        if (_listOpen)
          _capped(context, [
            for (final task in [...active, ...finished])
              _listRow(context, task),
            if (hasBacklog) _backlogRow(context, upNext),
          ]),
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
    bool hasBacklog,
  ) {
    final t = CarbonTheme.of(context);
    final collapse =
        active.length >= kLeadStripCollapseAt ||
        _chipsWidth(
          context,
          active,
          finished,
          upNext: upNext,
          hasBacklog: hasBacklog,
        ) >
        width;

    if (collapse) {
      final label = leadStripCollapsed(
        total,
        needsYou,
        phone: false,
        open: _listOpen,
        upNext: upNext,
      );
      return Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          _header(t, label),
          if (_listOpen)
            _capped(context, [
              for (final task in [...active, ...finished])
                _listRow(context, task),
              if (hasBacklog) _backlogRow(context, upNext),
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
              if (hasBacklog)
                _pill(
                  context,
                  leadUpNextToggle(upNext, open: widget.backlogOpen),
                  pressed: widget.backlogOpen,
                  onPressed: _toggleBacklog,
                ),
              if (finished.isNotEmpty)
                _pill(
                  context,
                  leadDoneToggle(finished.length, open: _doneOpen),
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

  void _toggleBacklog() {
    if (widget.backlogOpen) {
      ref.read(leadBacklogPanelProvider.notifier).set(null);
    } else {
      widget.onOpenBacklog();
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
    required bool hasBacklog,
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
    var sum = 0.0;
    for (final task in active) {
      sum += _padX * 2 + glyph + _gap + textWidth(_chipSpan(t, task)) + _gap;
    }
    if (hasBacklog) {
      sum +=
          _padX * 2 +
          textWidth(
            TextSpan(
              text: leadUpNextToggle(upNext, open: true),
              style: _chipStyle(t),
            ),
          ) +
          _gap;
    }
    if (finished.isNotEmpty) {
      sum +=
          _padX * 2 +
          textWidth(
            TextSpan(
              text: leadDoneToggle(finished.length, open: false),
              style: _chipStyle(t),
            ),
          );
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
  }) {
    final t = CarbonTheme.of(context);
    return Semantics(
      toggled: pressed,
      child: CarbonInteraction(
        label: label,
        onPressed: onPressed,
        builder: (context, s, _) => _surface(
          t,
          s,
          Text(label, maxLines: 1, style: _chipStyle(t)),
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

  Widget _header(CarbonThemeData t, String label) => Align(
    alignment: AlignmentDirectional.centerStart,
    child: ConstrainedBox(
      constraints: BoxConstraints(minHeight: t.controlHeight),
      child: Center(
        widthFactor: 1,
        child: CarbonLink(
          label: label,
          button: true,
          expanded: _listOpen,
          onPressed: () => setState(() => _listOpen = !_listOpen),
        ),
      ),
    ),
  );

  /// The backlog is reached from the task list where the desktop pill and the
  /// phone header have no room for a second target.
  Widget _backlogRow(BuildContext context, int upNext) {
    final t = CarbonTheme.of(context);
    final label = leadUpNextToggle(upNext, open: false);
    return CarbonInteraction(
      label: label,
      onPressed: widget.onOpenBacklog,
      builder: (context, s, _) => CarbonFocusRing(
        visible: s.focusVisible,
        child: ConstrainedBox(
          constraints: BoxConstraints(minHeight: t.controlHeight),
          child: DecoratedBox(
            decoration: BoxDecoration(color: _fill(t, s, null)),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: _padX),
              child: Align(
                alignment: AlignmentDirectional.centerStart,
                child: Text(label, maxLines: 1, style: _chipStyle(t)),
              ),
            ),
          ),
        ),
      ),
    );
  }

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
        ? '${task.title} · $kLeadStateCancelled ▸'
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
              child: Align(
                alignment: AlignmentDirectional.centerStart,
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: _chipStyle(t).copyWith(color: t.colors.textSecondary),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
