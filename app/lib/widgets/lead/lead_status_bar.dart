import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../lead/lead_open_task.dart';
import '../../lead/lead_status_bar_strings.dart';
import '../../lead/lead_strings.dart'
    show kLeadDecisionsTitle, kLeadOpenTasksAria;
import '../../models/lead_open_cards.dart' show leadPinnedCardCount;
import '../../models/lead_state.dart';
import '../../models/lead_tasks_view.dart';
import 'lead_decisions_panel.dart' show leadPanelDecisionCount;

const Key kLeadStatusAccentKey = ValueKey('lead-status-accent');

/// The bar under the chat that counts open work and opens the Tasks panel.
/// Hidden when nothing is open, so a quiet project has no chrome.
class LeadStatusBar extends ConsumerWidget {
  const LeadStatusBar({
    super.key,
    required this.state,
    required this.sessionId,
    required this.phone,
    required this.needsYouAside,
    this.onShowNeedsYou,
  });

  final LeadStateModel state;
  final String sessionId;
  final bool phone;

  /// The need-you cards are off screen (folded, or in the phone's sheet), so
  /// the need-you count becomes the button that brings them back.
  final bool needsYouAside;
  final VoidCallback? onShowNeedsYou;

  static const double _gap = CarbonSpacing.spacing03;
  static const double _padX = CarbonSpacing.spacing04;
  static const double _accentWidth = 3;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final view = leadTasksView(state);
    final todos = state.todos;
    final upNext = todos.upNext.length;
    final hasTodos =
        upNext > 0 || todos.suggestions.isNotEmpty || todos.waitingPlan != null;
    final liveDecisions = leadPanelDecisionCount(state);
    // Null hides the chip: the panel would have nothing to list, ended included.
    final decisions =
        liveDecisions > 0 ||
            state.projectEnded.isNotEmpty ||
            state.leadEnded.isNotEmpty
        ? liveDecisions
        : null;
    final pinned = leadPinnedCardCount(state);
    final aside = needsYouAside && pinned > 0 && onShowNeedsYou != null;
    // A card held for the Lead is in the stack but not in the bridge's count;
    // folded away, the bar is still its only way back.
    final open = view.hasOpenWork || aside;
    // The chips are the chat's only way to to-dos and decisions, so they keep
    // the bar up even when no task is open.
    if (!open && !hasTodos && decisions == null) {
      return const SizedBox.shrink();
    }

    final t = CarbonTheme.of(context);
    final height = phone ? t.touchTarget : t.controlHeight;
    final style = (t.isTouch ? t.typography.body : t.typography.label).copyWith(
      color: t.colors.textPrimary,
    );

    final status = state.lead?.status;
    final paused =
        status == LeadRunStatus.paused || status == LeadRunStatus.stopped;
    final needYou = view.needsYouCards;
    final parts = [
      if (paused) kLeadStatusPaused,
      // Aside, the need-you count is its own control beside these parts.
      if (!aside && needYou > 0) leadStatusNeedYou(needYou),
      if (view.working > 0) leadStatusWorking(view.working),
      if (view.waiting > 0) leadStatusWaiting(view.waiting),
    ];

    Widget fill(
      CarbonInteractionState s,
      Widget child, {
      bool main = false,
      bool centered = false,
    }) => CarbonFocusRing(
          visible: s.focusVisible,
          child: ConstrainedBox(
            constraints: BoxConstraints(minHeight: height),
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: s.pressed
                    ? t.colors.layerActive01
                    : s.hovered
                    ? t.colors.layerHover01
                    : t.colors.layer01,
              ),
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: _padX),
                child: Align(
                  alignment: centered
                      ? Alignment.center
                      : AlignmentDirectional.centerStart,
                  widthFactor: main || centered ? null : 1,
                  child: child,
                ),
              ),
            ),
          ),
        );

    Widget chip(String label, VoidCallback onPressed) => CarbonInteraction(
      label: label,
      onPressed: onPressed,
      builder: (context, s, _) => fill(
        s,
        Text(label, maxLines: 1, style: style),
        centered: phone,
      ),
    );

    final summary = parts.join(kLeadStatusSeparator);
    final countsButton = CarbonInteraction(
      label: summary.isEmpty ? kLeadOpenTasksAria : summary,
      onPressed: () => openLeadTasks(context, ref, sessionId),
      builder: (context, s, _) => fill(
        s,
        Text(
          summary,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: style,
        ),
        main: true,
      ),
    );
    final linkStyle = style.copyWith(color: t.colors.linkPrimary);
    final showNeedYou = CarbonInteraction(
      label: leadStatusShowNeedYouAria(pinned),
      onPressed: onShowNeedsYou,
      builder: (context, s, _) => fill(
        s,
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            CarbonIcon(CarbonIcons.chevronUp, color: t.colors.linkPrimary),
            const SizedBox(width: CarbonSpacing.spacing02),
            Text(leadStatusNeedYou(pinned), maxLines: 1, style: linkStyle),
          ],
        ),
      ),
    );
    // The edge says the most urgent thing open at a glance; waiting is never
    // urgent, so it stays neutral.
    final accent = needYou > 0 || aside
        ? t.colors.supportWarning
        : view.working > 0
        ? t.colors.supportInfo
        : t.colors.borderStrong01;
    // Its own strip beside the cells, not a border under them: each cell paints
    // an opaque fill over its whole box.
    final counts = Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ColoredBox(
          key: kLeadStatusAccentKey,
          color: accent,
          child: const SizedBox(width: _accentWidth),
        ),
        if (aside) ...[
          showNeedYou,
          ColoredBox(
            color: t.colors.borderSubtle01,
            child: const SizedBox(width: 1),
          ),
        ],
        Expanded(child: countsButton),
      ],
    );
    final chips = [
      if (hasTodos)
        chip(
          leadStatusTodos(upNext),
          () => openLeadTodos(context, ref, sessionId),
        ),
      if (decisions != null)
        chip(
          decisions > 0
              ? leadStatusDecisions(decisions)
              : kLeadDecisionsTitle,
          () => openLeadDecisions(context, ref, sessionId),
        ),
    ];
    Widget chipHalves() => Row(
      children: [
        for (var i = 0; i < chips.length; i++) ...[
          if (i > 0) const SizedBox(width: CarbonSpacing.spacing01),
          Expanded(child: chips[i]),
        ],
      ],
    );

    // A phone is too narrow for the counts and the chips on one line, and the
    // counts are what the bar is for, so the chips take a line of their own.
    final stacked = phone && open && chips.isNotEmpty;
    return Semantics(
      container: true,
      label: kLeadOpenTasksAria,
      child: stacked
          ? Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                SizedBox(height: height, child: counts),
                const SizedBox(height: CarbonSpacing.spacing01),
                SizedBox(height: height, child: chipHalves()),
              ],
            )
          : SizedBox(
              height: height,
              child: phone && !open
                  ? chipHalves()
                  : Row(
                      children: [
                        if (open)
                          Expanded(child: counts)
                        else
                          const Spacer(),
                        for (final c in chips) ...[const SizedBox(width: _gap), c],
                      ],
                    ),
            ),
    );
  }
}
