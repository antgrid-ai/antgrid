import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../design/app_toast.dart';
import '../../lead/lead_request_ui.dart';
import '../../lead/lead_status_bar_strings.dart' show leadStatusToReview;
import '../../lead/lead_strings.dart';
import '../../lead/open_lead.dart';
import '../../models/agent_work_status.dart';
import '../../models/lead_state.dart';
import '../../models/lead_tasks_view.dart';
import '../../providers/lead.dart';
import '../../providers/lead_sidebar.dart';
import '../../providers/open_target_session.dart'
    show openTargetAndFocusSession;
import '../../providers/providers.dart' show warmServiceFor;
import '../../providers/visible_surface.dart' show requestAgentPage;
import '../../services/app_settings_service.dart' show sidebarGroupByProvider, SidebarGroupBy;
import '../../services/lead_service.dart';
import '../../util/detached.dart';
import '../carbon_status_dot.dart';
import '../lead/lead_close_dialog.dart';
import '../lead/lead_glyph.dart';
import '../lead/lead_status_bar.dart' show leadTasksRequestProvider;
import 'sidebar_section_header.dart';

/// A status dot is 8px on a pointer and 10px on touch, where the row grows.
const double _touchDotSize = 10;

/// Which Lead rows are open, keyed by entry id. Explicit choices only: a Lead
/// row the user never touched stays folded.
final _leadRowExpansionProvider =
    NotifierProvider<_LeadRowExpansion, Map<String, bool>>(
      _LeadRowExpansion.new,
    );

typedef _Notify = ({bool done, bool exited});

/// How the review link reaches the Lead chat; a seam for tests.
final leadReviewOpenerProvider = Provider<OpenLeadSession>(
  (ref) => openTargetAndFocusSession,
);

/// The muted kinds, as wire names, once [kind] is set to notify or not and
/// the other kind keeps its current state.
@visibleForTesting
List<String> leadQuietKindsAfter(
  ({bool done, bool exited}) now,
  LeadQuietPushKind kind,
  bool on,
) {
  bool notifies(LeadQuietPushKind k) => k == kind
      ? on
      : switch (k) {
          LeadQuietPushKind.done => now.done,
          LeadQuietPushKind.workerExited => now.exited,
        };
  return [
    for (final k in LeadQuietPushKind.values)
      if (!notifies(k)) k.wire,
  ];
}

class _LeadRowExpansion extends Notifier<Map<String, bool>> {
  @override
  Map<String, bool> build() => const {};

  void set(String entryId, bool open) => state = {...state, entryId: open};
}

/// LEADS: one row per warm project Lead on each machine (By date grouping
/// only; By project shows the Lead inside its project).
class SidebarLeads extends ConsumerWidget {
  const SidebarLeads({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final rows = ref.watch(leadRowsProvider);
    final byDate = ref.watch(sidebarGroupByProvider) == SidebarGroupBy.date;
    if (rows.isEmpty || !byDate) return const SizedBox.shrink();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        const SidebarSectionHeader(label: kLeadSectionLabel),
        for (final r in rows)
          SidebarLeadRow(key: ValueKey('lead:${r.entryId}'), row: r),
        // The next header takes no space above its band.
        const SizedBox(height: CarbonSpacing.spacing03),
      ],
    );
  }
}

/// One Lead row plus its expandable task children. Also mounted as the first
/// child of a project in By project grouping, with [inProject] true.
class SidebarLeadRow extends ConsumerStatefulWidget {
  const SidebarLeadRow({super.key, required this.row, this.inProject = false});

  final LeadSidebarRow row;
  final bool inProject;

  @override
  ConsumerState<SidebarLeadRow> createState() => _SidebarLeadRowState();
}

class _SidebarLeadRowState extends ConsumerState<SidebarLeadRow> {
  // Held while the actions menu is up: the pointer leaves the row for the
  // overlay, and the actions would hide under their own menu.
  bool _latched = false;

  void _setLatched(bool v) {
    if (!mounted || _latched == v) return;
    setState(() => _latched = v);
  }

  Future<void> _togglePause(
    BuildContext context,
    ProviderContainer container,
    String kind,
  ) async {
    final service = await warmServiceFor(
      container,
      widget.row.entryId,
      (s) => s.leadService,
    );
    if (!context.mounted) return;
    if (service == null) {
      showAppToast(context, kLeadCouldNotReach, kind: ToastKind.error);
      return;
    }
    await leadRequestOrToast(context, service, kind);
  }

  /// The bridge takes the whole muted set. No optimistic tick: it moves when
  /// the bridge echoes the change.
  Future<void> _setNotify(
    BuildContext context,
    ProviderContainer container,
    _Notify now,
    LeadQuietPushKind kind,
    bool on,
  ) async {
    final service = await warmServiceFor(
      container,
      widget.row.entryId,
      (s) => s.leadService,
    );
    if (!context.mounted) return;
    if (service == null) {
      showAppToast(context, kLeadCouldNotReach, kind: ToastKind.error);
      return;
    }
    await leadRequestOrToast(context, service, LeadActionKind.setQuietPushes, {
      'kinds': leadQuietKindsAfter(now, kind, on),
    });
  }

  /// Opens the Lead chat on its Tasks tab, where what waits for review is.
  Future<void> _openReview(
    BuildContext context,
    ProviderContainer container,
  ) async {
    final entryId = widget.row.entryId;
    final advertised = widget.row.summary.sessionId;
    final opened = await openLeadChat(
      context,
      container,
      entryId: entryId,
      sessionId: advertised,
      openSession: container.read(leadReviewOpenerProvider),
    );
    if (!opened) return;
    final lead = container.read(leadStateProvider(entryId)).value?.lead;
    final sessionId = advertised ?? lead?.sessionId;
    // The advert can be older than the state: a chat that closed or was
    // replaced since has no Tasks tab to answer the request.
    if (sessionId == null ||
        (lead != null &&
            (lead.sessionId != sessionId ||
                lead.status == LeadRunStatus.closed))) {
      return;
    }
    // Only the mounted chat answers the request.
    requestAgentPage(container);
    container.read(leadTasksRequestProvider.notifier).set(sessionId);
  }

  void _menuOpenChanged(bool open) {
    _setLatched(open);
    // The notify ticks need this Lead's state, which a project the app has
    // not opened never sends; opening the menu is the cue to connect.
    if (open) {
      detached(
        'SidebarLeads',
        'warm lead project failed',
        () => warmServiceFor(
          ref.container,
          widget.row.entryId,
          (s) => s.leadService,
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final row = widget.row;
    final summary = row.summary;
    final t = CarbonTheme.of(context);
    final c = t.colors;
    final expanded =
        ref.watch(_leadRowExpansionProvider.select((s) => s[row.entryId])) ??
        false;
    final muted = c.textSecondary;
    final name = widget.inProject ? kLeadRowLeadLabel : row.projectName;
    // Only when nothing is open: beside open work the count of finished tasks
    // is not worth the width.
    // A closed orchestrator's chat has no Tasks tab, so there the count is
    // plain text.
    final reviewOnly =
        summary.open && summary.unfinished == 0 && summary.toReview > 0;
    final tasksText = leadRowCount(
      open: summary.unfinished,
      toReview: summary.toReview,
      drafts: summary.drafts,
      answered: summary.answered,
    );
    final needsYou = summary.needsYou > 0;
    final paused = summary.status == LeadRunStatus.paused;
    final running = summary.status == LeadRunStatus.running;
    final container = ref.container;
    final notify = ref.watch(
      leadStateProvider(row.entryId).select((s) {
        final lead = s.value?.lead;
        return lead == null
            ? null
            : (
                done: lead.notifies(LeadQuietPushKind.done),
                exited: lead.notifies(LeadQuietPushKind.workerExited),
              );
      }),
    );

    final spoken = [
      name,
      if (row.machineLabel != null) row.machineLabel!,
      tasksText,
      if (needsYou) kLeadRowNeedsYouTitle,
    ].join(', ');

    final header = CarbonSideNavMenu(
      title: spoken,
      leading: needsYou
          ? CarbonWorkStatusDot(
              status: AgentWorkStatus.attention,
              pulse: true,
              size: t.isTouch ? _touchDotSize : null,
              semanticLabel: kLeadRowNeedsYouTitle,
              hollowFill: c.background.withValues(alpha: 0),
            )
          : null,
      // The name opens the chat; the dot, count, chevron and padding still
      // expand the row, because the innermost detector wins the tap.
      content: MouseRegion(
        cursor: SystemMouseCursors.click,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () => detached(
            'SidebarLeads',
            'open lead failed',
            () => openLeadChat(context, container, entryId: row.entryId),
          ),
          // The target fills the row's height, not just the text line, so a
          // thumb anywhere in the row's height opens the chat.
          child: ConstrainedBox(
            constraints: BoxConstraints(minHeight: t.isTouch ? t.minTarget : 0),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Flexible(
                  child: Text(
                    name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                // Beside the name rather than the link: the end slot does not
                // shrink, and the two together overflow a narrow sidebar.
                if (reviewOnly && summary.drafts > 0) ...[
                  const SizedBox(width: CarbonSpacing.spacing02),
                  Flexible(
                    child: Text(
                      leadRowDrafts(summary.drafts),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: t.typography.helper.copyWith(color: muted),
                    ),
                  ),
                ],
                if (row.machineLabel != null) ...[
                  const SizedBox(width: CarbonSpacing.spacing02),
                  Flexible(
                    child: Text(
                      row.machineLabel!,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: t.typography.helper.copyWith(color: muted),
                    ),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
      // Beside the name: at the end it would sit against a slot as wide as the
      // count, and be stranded mid-row once hover swaps that for the menu.
      chevron: CarbonSideNavChevron.afterLabel,
      expanded: expanded,
      onExpandedChanged: (open) {
        ref.read(_leadRowExpansionProvider.notifier).set(row.entryId, open);
        // The bridge's project can be warm while this app has not opened it,
        // so its Lead state would never arrive and the children would wait
        // forever; an explicit expand is the user's cue to connect.
        if (open) {
          detached(
            'SidebarLeads',
            'warm lead project failed',
            () => warmServiceFor(
              ref.container,
              row.entryId,
              (s) => s.leadService,
            ),
          );
        }
      },
      // The side nav hides its marks under the hover actions unless they get a
      // slot of their own, and a link has to stay clickable.
      actionsMode: reviewOnly
          ? CarbonSideNavActions.reserved
          : CarbonSideNavActions.swap,
      trailing: [
        if (reviewOnly)
          _ReviewLink(
            label: leadStatusToReview(summary.toReview),
            semanticLabel:
                '$name, ${leadStatusToReview(summary.toReview)}',
            onPressed: () => detached(
              'SidebarLeads',
              'open lead tasks failed',
              () => _openReview(context, container),
            ),
          )
        else
          ExcludeSemantics(
            child: Text(
              tasksText,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: t.typography.helper.copyWith(color: muted),
            ),
          ),
      ],
      actions: [
        CarbonOverflowMenu(
          size: CarbonButtonSize.extraSmall,
          semanticLabel: 'Actions for ${row.projectName} orchestrator',
          onOpenChanged: _menuOpenChanged,
          entries: [
            CarbonMenuItem(
              label: kLeadMenuOpen,
              onPressed: () => detached(
                'SidebarLeads',
                'open lead failed',
                () => openLeadChat(context, container, entryId: row.entryId),
              ),
            ),
            if (running || paused)
              CarbonMenuItem(
                label: paused ? kLeadMenuResume : kLeadMenuPause,
                onPressed: () => detached(
                  'SidebarLeads',
                  'pause or resume lead failed',
                  () => _togglePause(
                    context,
                    container,
                    paused
                        ? LeadActionKind.resumeLead
                        : LeadActionKind.pauseLead,
                  ),
                ),
              ),
            if (summary.open) const CarbonMenuDivider(),
            if (summary.open && notify != null) ...[
              CarbonMenuGroup(
                label: kLeadNotifyMe,
                children: [
                  for (final (kind, label, checked) in [
                    (LeadQuietPushKind.done, kLeadNotifyDone, notify.done),
                    (
                      LeadQuietPushKind.workerExited,
                      kLeadNotifyAgentExit,
                      notify.exited,
                    ),
                  ])
                    CarbonMenuCheckItem(
                      label: label,
                      checked: checked,
                      onChanged: (on) => detached(
                        'SidebarLeads',
                        'set quiet pushes failed',
                        () => _setNotify(context, container, notify, kind, on),
                      ),
                    ),
                ],
              ),
              const CarbonMenuGroup(
                label: kLeadNotifyAlwaysNote,
                children: [],
              ),
              const CarbonMenuDivider(),
            ],
            if (summary.open)
              CarbonMenuItem(
                label: kLeadMenuClose,
                kind: CarbonMenuItemKind.danger,
                onPressed: () => detached(
                  'SidebarLeads',
                  'close lead failed',
                  () => showLeadCloseFlow(
                    context,
                    container,
                    entryId: row.entryId,
                    projectName: row.projectName,
                  ),
                ),
              ),
          ],
        ),
      ],
      keepActionsRevealed: _latched,
      children: const <Widget>[],
    );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        header,
        if (expanded)
          CarbonSideNavScope.nested(
            context: context,
            child: _LeadTaskChildren(entryId: row.entryId),
          ),
      ],
    );
  }
}

/// The "N to review" link in a Lead row's end slot. On touch the target around
/// it is the row's full height, not the line of text.
class _ReviewLink extends StatelessWidget {
  const _ReviewLink({
    required this.label,
    required this.semanticLabel,
    required this.onPressed,
  });

  final String label;
  final String semanticLabel;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final t = CarbonTheme.of(context);
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      excludeFromSemantics: true,
      onTap: onPressed,
      child: ConstrainedBox(
        constraints: BoxConstraints(
          minHeight: t.isTouch ? t.minTarget : 0,
          minWidth: t.isTouch ? t.minTarget : 0,
        ),
        child: Center(
          widthFactor: 1,
          heightFactor: 1,
          child: CarbonLink(
            label: label,
            semanticLabel: semanticLabel,
            size: CarbonLinkSize.small,
            button: true,
            onPressed: onPressed,
          ),
        ),
      ),
    );
  }
}

/// The open tasks of one Lead, as the rows under it. Finished ones stay in the
/// Tasks tab until they are closed.
class _LeadTaskChildren extends ConsumerWidget {
  const _LeadTaskChildren({required this.entryId});

  final String entryId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final state = ref.watch(leadStateProvider(entryId)).value;
    final container = ref.container;
    // The row's expand warms the project, so the first `lead:state` is on its
    // way.
    if (state == null) {
      return const Padding(
        padding: EdgeInsets.symmetric(vertical: CarbonSpacing.spacing02),
        child: CarbonInlineLoading(status: CarbonInlineLoadingStatus.active),
      );
    }
    final tasks =
        state.tasks
            .where(
              (t) =>
                  t.state != LeadTaskState.draft &&
                  !const {
                    LeadTaskGroup.ready,
                    LeadTaskGroup.research,
                    LeadTaskGroup.closed,
                  }.contains(leadTaskGroupOf(t)),
            )
            .toList()
          ..sort((a, b) => a.order.compareTo(b.order));
    if (tasks.isEmpty) {
      final t = CarbonTheme.of(context);
      return Padding(
        padding: const EdgeInsets.symmetric(
          horizontal: CarbonSpacing.spacing05,
          vertical: CarbonSpacing.spacing02,
        ),
        child: Text(
          kLeadRowNoOpenTasks,
          style: t.typography.helper.copyWith(color: t.colors.textSecondary),
        ),
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        for (final task in tasks)
          CarbonSideNavLink(
            key: ValueKey('lead-task:$entryId:${task.id}'),
            label: '${task.title}, ${leadTaskStateWord(task)}',
            leading: LeadGlyph.task(task),
            content: Text(
              task.title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
            onPressed: () => detached(
              'SidebarLeads',
              'open lead task failed',
              () => openLeadChat(
                context,
                container,
                entryId: entryId,
                taskId: task.id,
              ),
            ),
          ),
      ],
    );
  }
}
