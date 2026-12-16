import 'dart:async';

import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../lead/lead_strings.dart';
import '../../lead/lead_time.dart';
import '../../lead/lead_ui_api.dart';
import '../../models/lead_state.dart';
import '../../providers/now_ticker.dart';
import '../../util/external_url.dart';
import '../../util/relative_time.dart';
import 'lead_glyph.dart';
import 'lead_issue_link.dart';

/// "Lead · HH:mm": the byline of a row the lead writes into its own chat.
String leadByline(int? at) =>
    at == null ? 'Lead' : 'Lead · ${clockTime(leadTime(at))}';

enum LeadTaskRowKind { card, folded }

/// A task in the lead's chat: a tile while it is live, one line once it is
/// done or cancelled.
class LeadTaskCardRow extends ConsumerWidget {
  const LeadTaskCardRow({
    super.key,
    required this.task,
    required this.kind,
    required this.state,
    required this.onOpenTask,
    required this.onReply,
  });

  final LeadTaskModel task;
  final LeadTaskRowKind kind;

  /// Where dependency titles, approvals, needs-you items and the user's
  /// messages come from.
  final LeadStateModel state;
  final void Function(String taskId) onOpenTask;
  final void Function(String taskId) onReply;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return kind == LeadTaskRowKind.folded
        ? _FoldedRow(task: task, onOpenTask: onOpenTask)
        : _CardTile(
            task: task,
            state: state,
            onOpenTask: onOpenTask,
            onReply: onReply,
          );
  }
}

TextStyle _body(CarbonThemeData t, {Color? color}) =>
    t.typography.body.copyWith(color: color ?? t.colors.textPrimary);

TextStyle _mono(CarbonThemeData t, {Color? color}) =>
    t.typography.code.copyWith(color: color ?? t.colors.textSecondary);

/// The needs-you item's card title, for the status line of a task that has no
/// open approval to quote.
String _needsYouTitle(LeadNeedsYouModel n, LeadTaskModel task) {
  final goalTitle = task.goals
      .where((g) => g.id == n.goalId)
      .map((g) => g.title)
      .firstOrNull;
  return switch (n.kind) {
    LeadNeedsYouKind.workerExited => leadWorkerStoppedTitle(
      goalTitle ?? task.title,
    ),
    LeadNeedsYouKind.noProof => kLeadNoProofTitle,
    LeadNeedsYouKind.leadStopped => kLeadStoppedTitle,
    LeadNeedsYouKind.cancelConfirm => leadCancelConfirmTitle(task.title),
    LeadNeedsYouKind.cleanupHeld => leadCleanupHeldTitle(task.title),
    LeadNeedsYouKind.approval ||
    LeadNeedsYouKind.unknown => kLeadApprovalDefaultQuestion,
    LeadNeedsYouKind.workerQuestion =>
      n.plain != null ? kLeadPlainQuestionRowTitle : kLeadQuestionRowTitle,
    LeadNeedsYouKind.leadQuestion => kLeadAskRowTitle,
    // A lead outage has no task, so no task row ever shows it.
    LeadNeedsYouKind.leadUnavailable => leadUnavailableTitle(null),
    LeadNeedsYouKind.workerFailed => leadWorkerFailedTitle(
      switch (n.detail['agent']) {
        final String a when a.isNotEmpty => a,
        _ => kLeadAnAgent,
      },
      switch (n.detail['reason']) {
        final String r => r,
        _ => null,
      },
    ),
  };
}

/// What a task that needs you needs: the oldest open approval's question, else
/// the oldest needs-you item's title.
String _needsYouLine(LeadTaskModel task, LeadStateModel state) {
  LeadApprovalModel? approval;
  for (final a in state.approvals) {
    if (a.taskId != task.id || a.state != LeadApprovalState.open) continue;
    if (approval == null || a.createdAt < approval.createdAt) approval = a;
  }
  if (approval != null) {
    return leadNeedsYouCard(kLeadApprovalDefaultQuestion);
  }
  LeadNeedsYouModel? item;
  for (final n in state.needsYou) {
    if (!task.needsYouIds.contains(n.id)) continue;
    if (item == null || n.since < item.since) item = n;
  }
  return leadNeedsYouCard(
    item == null ? kLeadApprovalDefaultQuestion : _needsYouTitle(item, task),
  );
}

String _statusLine(
  LeadTaskModel task,
  LeadStateModel state,
  DateTime now,
) => switch (task.state) {
  LeadTaskState.needsYou => _needsYouLine(task, state),
  LeadTaskState.queued => () {
    final dep = task.afterTaskIds
        .map(state.taskById)
        .nonNulls
        .where((t) => t.state != LeadTaskState.done)
        .map((t) => t.title)
        .firstOrNull;
    return dep == null ? kLeadQueuedSlot : leadQueuedStarts(dep);
  }(),
  LeadTaskState.paused => kLeadStatePaused,
  LeadTaskState.inControl => kLeadStateInControl,
  _ =>
    task.questionWithLead != null
        ? kLeadStateLeadReadingQuestion
        : task.now == null
        ? kLeadStateWorking
        : leadNowLine(task.now!.text, leadAgo(leadTime(task.now!.at), now)),
};

String? _wakeLine(LeadTaskModel task, DateTime now) {
  final wake = task.wake;
  if (wake == null || !leadTaskActive(task)) return null;
  return leadWakeLine(dayAwareTime(leadTime(wake.dueAt), now: now));
}

/// The newest chat message bound to the task that is not the one that created
/// it, or null: later words get a one-line note on the card.
LeadUserMessageModel? _laterMessage(LeadTaskModel task, LeadStateModel state) {
  LeadUserMessageModel? newest;
  for (final m in state.userMessages) {
    if (m.taskId != task.id || m.via != 'chat') continue;
    if (m.id == task.firstMessageId) continue;
    if (newest == null || m.at >= newest.at) newest = m;
  }
  return newest;
}

class _CardTile extends ConsumerWidget {
  const _CardTile({
    required this.task,
    required this.state,
    required this.onOpenTask,
    required this.onReply,
  });

  final LeadTaskModel task;
  final LeadStateModel state;
  final void Function(String taskId) onOpenTask;
  final void Function(String taskId) onReply;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = CarbonTheme.of(context);
    final c = t.colors;
    final now = ref.watch(nowMinuteProvider).value ?? DateTime.now();
    final note = _laterMessage(task, state);
    final status = _statusLine(task, state, now);
    final wake = _wakeLine(task, now);

    return CarbonInteraction(
      onPressed: () => onOpenTask(task.id),
      label: task.title,
      builder: (context, interaction, child) => CarbonFocusRing(
        visible: interaction.focusVisible,
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: interaction.hovered ? t.layerHover(CarbonLayer.of(context)) : c.layer01,
            border: Border.all(color: c.borderSubtle01),
          ),
          child: child,
        ),
      ),
      child: Padding(
        padding: const EdgeInsets.all(CarbonSpacing.spacing04),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                LeadGlyph(state: task.state),
                const SizedBox(width: CarbonSpacing.spacing03),
                Expanded(
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Flexible(
                          child: Text(
                            task.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: t.typography.heading.copyWith(
                              color: c.textPrimary,
                            ),
                          ),
                        ),
                        const SizedBox(width: CarbonSpacing.spacing03),
                        Text(
                          '${task.n} of ${task.m}',
                          maxLines: 1,
                          style: _mono(t),
                        ),
                        if (!t.isTouch && task.areas.isNotEmpty)
                          Flexible(
                            child: Padding(
                              padding: const EdgeInsets.only(
                                left: CarbonSpacing.spacing02,
                              ),
                              child: Wrap(
                                spacing: CarbonSpacing.spacing02,
                                runSpacing: CarbonSpacing.spacing02,
                                children: [
                                  for (final a in task.areas)
                                    CarbonTag(
                                      label: a,
                                      size: CarbonTagSize.small,
                                      color: CarbonTagColor.gray,
                                    ),
                                ],
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
                if (task.state != LeadTaskState.queued) ...[
                  const SizedBox(width: CarbonSpacing.spacing03),
                  CarbonLink(
                    label: kLeadReply,
                    size: CarbonLinkSize.small,
                    onPressed: () => onReply(task.id),
                  ),
                ],
              ],
            ),
            if (t.isTouch && task.areas.isNotEmpty) ...[
              const SizedBox(height: CarbonSpacing.spacing02),
              Text(
                task.areas.join(' · '),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: _body(t, color: c.textSecondary),
              ),
            ],
            const SizedBox(height: CarbonSpacing.spacing02),
            Text(
              status,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: _body(t, color: c.textSecondary),
            ),
            if (task.state == LeadTaskState.paused &&
                task.waitingOn != null &&
                task.waitingOn!.isNotEmpty) ...[
              const SizedBox(height: CarbonSpacing.spacing02),
              Text(
                leadWaitingOnLine(task.waitingOn!),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: _body(t, color: c.textSecondary),
              ),
            ],
            if (wake != null) ...[
              const SizedBox(height: CarbonSpacing.spacing02),
              Row(
                children: [
                  Flexible(
                    child: Text(
                      wake,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: _body(t, color: c.textSecondary),
                    ),
                  ),
                  const SizedBox(width: CarbonSpacing.spacing03),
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
            ],
            if (note != null) ...[
              const SizedBox(height: CarbonSpacing.spacing02),
              Text(
                leadCardNote(clockTime(leadTime(note.at)), note.preview),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: t.typography.helper.copyWith(color: c.textHelper),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _FoldedRow extends StatelessWidget {
  const _FoldedRow({required this.task, required this.onOpenTask});

  final LeadTaskModel task;
  final void Function(String taskId) onOpenTask;

  @override
  Widget build(BuildContext context) {
    final t = CarbonTheme.of(context);
    final c = t.colors;
    final at = task.finishedAt ?? task.lastActivityAt;
    final label = task.state == LeadTaskState.cancelled
        ? '${task.title} · $kLeadStateCancelled'
        : leadFoldedDone(task.title, task.doneSummary);

    return CarbonInteraction(
      onPressed: () => onOpenTask(task.id),
      label: label,
      builder: (context, interaction, child) => CarbonFocusRing(
        visible: interaction.focusVisible,
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: interaction.hovered
                ? t.layerHover(CarbonLayer.of(context))
                : null,
          ),
          child: child,
        ),
      ),
      child: SizedBox(
        height: t.controlHeight,
        child: Row(
          children: [
            LeadGlyph(state: task.state),
            const SizedBox(width: CarbonSpacing.spacing03),
            Expanded(
              child: Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: _body(t, color: c.textSecondary),
              ),
            ),
            const SizedBox(width: CarbonSpacing.spacing03),
            CarbonLink(
              label: kLeadReview,
              size: CarbonLinkSize.small,
              onPressed: () => onOpenTask(task.id),
            ),
            if (at != null) ...[
              const SizedBox(width: CarbonSpacing.spacing04),
              Text(
                clockTime(leadTime(at)),
                maxLines: 1,
                style: t.typography.helper.copyWith(color: c.textHelper),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

/// The report the lead writes when a task finishes: what it did, which branch
/// holds the work, the pull request when one was opened, and the buttons to
/// review it or close it.
class LeadDoneCard extends ConsumerStatefulWidget {
  const LeadDoneCard({
    super.key,
    required this.task,
    required this.state,
    required this.onOpenTask,
    required this.onClose,
    this.openUrl = openExternalUrl,
  });

  final LeadTaskModel task;
  final LeadStateModel state;
  final void Function(String taskId) onOpenTask;
  final Future<void> Function(String taskId) onClose;

  /// Replaceable so a test can see which address would open.
  final Future<void> Function(BuildContext context, String url) openUrl;

  @override
  ConsumerState<LeadDoneCard> createState() => _LeadDoneCardState();
}

class _LeadDoneCardState extends ConsumerState<LeadDoneCard> {
  bool _closing = false;

  Future<void> _close() async {
    if (_closing) return;
    setState(() => _closing = true);
    try {
      await widget.onClose(widget.task.id);
    } finally {
      if (mounted) setState(() => _closing = false);
    }
  }

  /// The task's own new branch, else the branch its worker runs on.
  String? _branch() {
    final own = widget.task.newBranch;
    if (own != null && own.isNotEmpty) return own;
    for (final w in widget.state.workers) {
      if (w.taskId == widget.task.id && w.branch != null && w.branch!.isNotEmpty) {
        return w.branch;
      }
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final task = widget.task;
    final t = CarbonTheme.of(context);
    final c = t.colors;
    final branch = _branch();
    final summary = task.doneSummary;
    final prUrl = task.pr?.url;
    final prUri = prUrl == null ? null : Uri.tryParse(prUrl);
    final prOpenable = prUri != null && (prUri.scheme == 'https' || prUri.scheme == 'http');
    final preview = ref
        .watch(
          leadClosePreviewProvider((
            taskId: task.id,
            workerSig: leadWorkerSig(widget.state, task.id),
          )),
        )
        .value;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          leadByline(task.finishedAt ?? task.lastActivityAt),
          style: t.typography.label.copyWith(color: c.linkVisited),
        ),
        const SizedBox(height: CarbonSpacing.spacing02),
        Text(leadDoneHeader(task.title), style: _body(t)),
        const SizedBox(height: CarbonSpacing.spacing03),
        DecoratedBox(
          decoration: BoxDecoration(
            color: c.layer01,
            border: Border.all(color: c.borderSubtle01),
          ),
          child: Padding(
            padding: const EdgeInsets.all(CarbonSpacing.spacing04),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Row(
                  children: [
                    Flexible(
                      child: Text(
                        task.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: t.typography.heading.copyWith(
                          color: c.textPrimary,
                        ),
                      ),
                    ),
                    const SizedBox(width: CarbonSpacing.spacing03),
                    Text(
                      leadDoneCardTitle(task.n, task.m),
                      maxLines: 1,
                      style: _mono(t),
                    ),
                  ],
                ),
                if (summary != null && summary.isNotEmpty) ...[
                  const SizedBox(height: CarbonSpacing.spacing03),
                  Text(summary, style: _body(t)),
                ],
                if (task.areas.isNotEmpty) ...[
                  const SizedBox(height: CarbonSpacing.spacing02),
                  Text(
                    leadChanged(task.areas),
                    style: _body(t, color: c.textSecondary),
                  ),
                ],
                if (branch != null) ...[
                  const SizedBox(height: CarbonSpacing.spacing03),
                  Text(
                    leadDoneOnBranch(branch),
                    style: _body(t, color: c.textSecondary),
                  ),
                ],
                if (task.noBranch) ...[
                  const SizedBox(height: CarbonSpacing.spacing03),
                  Text(
                    kLeadNoBranchTag,
                    style: t.typography.helper.copyWith(color: c.textHelper),
                  ),
                ],
                if (task.link != null) ...[
                  const SizedBox(height: CarbonSpacing.spacing03),
                  LeadIssueLink(link: task.link!, open: widget.openUrl),
                ],
                if (prOpenable) ...[
                  const SizedBox(height: CarbonSpacing.spacing02),
                  Text(
                    prUri.host,
                    style: t.typography.code.copyWith(color: c.textSecondary),
                  ),
                  Align(
                    alignment: Alignment.centerLeft,
                    child: CarbonLink(
                      label: kLeadOpenPr,
                      button: true,
                      onPressed: () =>
                          unawaited(widget.openUrl(context, prUrl!)),
                    ),
                  ),
                ],
                const SizedBox(height: CarbonSpacing.spacing04),
                SizedBox(
                  width: double.infinity,
                  child: Wrap(
                    alignment: WrapAlignment.end,
                    spacing: CarbonSpacing.spacing03,
                    runSpacing: CarbonSpacing.spacing03,
                    children: [
                      CarbonButton(
                        label: kLeadReview,
                        kind: CarbonButtonKind.secondary,
                        onPressed: () => widget.onOpenTask(task.id),
                      ),
                      CarbonButton(
                        label: kLeadCloseTask,
                        kind: CarbonButtonKind.primary,
                        onPressed: _closing ? null : () => unawaited(_close()),
                      ),
                    ],
                  ),
                ),
                if (preview != null) ...[
                  const SizedBox(height: CarbonSpacing.spacing03),
                  Text(
                    leadClosePreviewLine(preview.removable),
                    style: t.typography.helper.copyWith(color: c.textHelper),
                  ),
                ],
              ],
            ),
          ),
        ),
      ],
    );
  }
}
