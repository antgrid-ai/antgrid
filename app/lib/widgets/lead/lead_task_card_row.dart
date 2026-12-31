import 'dart:async';

import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../lead/lead_strings.dart';
import '../../lead/lead_tasks_strings.dart';
import '../../lead/lead_time.dart';
import '../../lead/lead_ui_api.dart';
import '../../models/lead_state.dart';
import '../../models/lead_tasks_view.dart';
import '../../providers/agent_transport.dart'
    show selectedRegistrationIdProvider;
import '../../providers/lead_hand_over.dart';
import '../../providers/now_ticker.dart';
import '../../util/relative_time.dart';
import '../carbon_diff_stat.dart';
import 'lead_done_rows.dart' show LeadClosedRow;
import 'lead_glyph.dart';
import 'lead_hand_over_status.dart';
import 'lead_row_press.dart';

/// "Lead · HH:mm": the byline of a row the lead writes into its own chat.
String leadByline(int? at) =>
    at == null ? 'Orchestrator' : 'Orchestrator · ${clockTime(leadTime(at))}';

enum LeadTaskRowKind { card, ready, cancelled }

/// A task in the Tasks tab: a tile while it is live, a row once it is ready for
/// review, answered or cancelled.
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
    return switch (kind) {
      LeadTaskRowKind.card => _CardTile(
        task: task,
        state: state,
        onOpenTask: onOpenTask,
        onReply: onReply,
      ),
      LeadTaskRowKind.ready => _ReadyRow(task: task, onOpenTask: onOpenTask),
      LeadTaskRowKind.cancelled => _cancelled(ref),
    };
  }

  Widget _cancelled(WidgetRef ref) {
    final now = ref.watch(nowMinuteProvider).value ?? DateTime.now();
    final at = task.finishedAt == null ? null : leadTime(task.finishedAt!);
    return LeadClosedRow(
      title: task.title,
      cancelled: true,
      label: task.handOver?.takenBack ?? false
          ? (at == null
                ? kLeadHandOverTakenBack
                : leadTakenBackOn(leadInlineDay(at, now)))
          : at == null
          ? kLeadStateCancelled
          : leadCancelledOn(leadInlineDay(at, now)),
      day: at == null ? '' : leadDayLabel(at, now),
      onPressed: () => onOpenTask(task.id),
    );
  }
}

TextStyle _body(CarbonThemeData t, {Color? color}) =>
    t.typography.body.copyWith(color: color ?? t.colors.textPrimary);

TextStyle _mono(CarbonThemeData t, {Color? color}) =>
    t.typography.code.copyWith(color: color ?? t.colors.textSecondary);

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
    item == null ? kLeadApprovalDefaultQuestion : leadNeedsYouTitle(item, task),
  );
}

String _statusLine(
  LeadTaskModel task,
  LeadStateModel state,
  DateTime now,
) => switch (task.state) {
  // A finished task draws as a card only while something on it needs the user.
  LeadTaskState.needsYou ||
  LeadTaskState.done => _needsYouLine(task, state),
  LeadTaskState.queued || LeadTaskState.paused => leadWaitLine(
    leadWaitReason(state, task)!,
  ),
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
    final entryId = ref.watch(selectedRegistrationIdProvider);
    final handOver =
        leadHandOverShown(task) && task.state == LeadTaskState.working
        ? task.handOver
        : null;
    final phase = entryId == null || handOver == null
        ? null
        : leadHandOverPhase(ref, entryId, handOver);
    final status = entryId == null || handOver == null
        ? _statusLine(task, state, now)
        : leadHandOverLine(ref, entryId, handOver);
    final wake = _wakeLine(task, now);

    return LeadLinkRow(
      onPressed: () => onOpenTask(task.id),
      label: task.title,
      builder: (context, fill, child) => DecoratedBox(
        decoration: BoxDecoration(
          color: fill ?? c.layer01,
          border: Border.all(color: c.borderSubtle01),
        ),
        child: child,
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
                switch (phase) {
                  LeadHandOverPhase.failed => const LeadFailedGlyph(),
                  LeadHandOverPhase.answer => const LeadGlyph(
                    state: LeadTaskState.needsYou,
                  ),
                  LeadHandOverPhase.paused => const LeadGlyph(
                    state: LeadTaskState.queued,
                  ),
                  _ => LeadGlyph.task(task),
                },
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
                if (task.state != LeadTaskState.queued &&
                    leadTaskTakesMessages(task)) ...[
                  const SizedBox(width: CarbonSpacing.spacing03),
                  LeadRowLink(
                    child: CarbonLink(
                      label: kLeadReply,
                      size: CarbonLinkSize.small,
                      onPressed: () => onReply(task.id),
                    ),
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
                  LeadRowLink(
                    child: CarbonLink(
                      label: kLeadCancelWake,
                      semanticLabel: kLeadCancelWakeAria,
                      size: CarbonLinkSize.small,
                      button: true,
                      onPressed: () => unawaited(
                        LeadActions.of(context, ref).cancelWake(task.id),
                      ),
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

class _ReadyRow extends ConsumerWidget {
  const _ReadyRow({required this.task, required this.onOpenTask});

  final LeadTaskModel task;
  final void Function(String taskId) onOpenTask;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = CarbonTheme.of(context);
    final c = t.colors;
    final now = ref.watch(nowMinuteProvider).value ?? DateTime.now();
    final finished = task.finishedAt;
    final closes = task.closesAt;
    final day = finished == null ? null : leadDayLabel(leadTime(finished), now);
    final line = leadReadyRowLine(
      result: task.doneSummary,
      n: task.n,
      m: task.m,
    );
    final where = leadReadyRowWhere(task.workPlace);
    final said = leadReadyRowSays(line, task.workPlace);
    final changes = task.changes;
    final stat = changes == null || changes.files == 0
        ? null
        : FittedBox(
            fit: BoxFit.scaleDown,
            alignment: AlignmentDirectional.centerStart,
            child: CarbonDiffStat(
              additions: changes.additions,
              deletions: changes.deletions,
            ),
          );
    final closing = closes != null && leadClosesToday(leadTime(closes), now)
        ? leadMarkedDoneAfter('today')
        : null;
    void open() => onOpenTask(task.id);

    final dayText = day == null
        ? null
        : Text(
            day,
            maxLines: 1,
            textAlign: TextAlign.end,
            style: t.typography.helper.copyWith(color: c.textSecondary),
          );
    final quiet = t.typography.helper.copyWith(color: c.textSecondary);
    final scaler = MediaQuery.textScalerOf(context);
    return LeadLinkRow(
      onPressed: open,
      label: [
        task.title,
        // An answered row's place is its state.
        if (!task.isAnswered) kLeadStateReady,
        if (line.isNotEmpty) line,
        if (!said) where,
        if (stat != null &&
            (changes!.additions > 0 || changes.deletions > 0))
          CarbonDiffStat.describe(changes.additions, changes.deletions),
        ?closing,
        ?day,
      ].join(', '),
      excludeChildSemantics: true,
      bleeds: true,
      builder: (context, _, child) => DecoratedBox(
        decoration: BoxDecoration(
          border: Border(
            bottom: BorderSide(color: t.borderSubtle(CarbonLayer.of(context))),
          ),
        ),
        child: child,
      ),
      child: ConstrainedBox(
        constraints: BoxConstraints(minHeight: t.controlHeight),
        child: Padding(
          padding: EdgeInsets.symmetric(
            vertical: t.isTouch
                ? CarbonSpacing.spacing04
                : CarbonSpacing.spacing03,
          ),
          child: LayoutBuilder(
            builder: (context, constraints) {
              // Columns only where the title keeps room beside them.
              final columns =
                  !t.isTouch && constraints.maxWidth >= scaler.scale(560);
              // The size of the change needs more room for a column of its
              // own, and goes under the result until there is some.
              final sized =
                  columns && constraints.maxWidth >= scaler.scale(672);
              final beside = sized ? null : stat;
              // Apart from the result, whose length must not cut the close.
              final under = [
                if (!columns && !said && stat == null) where,
                ?closing,
              ].join(' · ');
              return Row(
                // Lines that wrap keep their marks by the title.
                crossAxisAlignment: columns
                    ? CrossAxisAlignment.center
                    : CrossAxisAlignment.start,
                children: [
                  LeadGlyph.task(task),
                  const SizedBox(width: CarbonSpacing.spacing03),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          task.title,
                          maxLines: t.isTouch ? 2 : 1,
                          overflow: TextOverflow.ellipsis,
                          style: _body(t),
                        ),
                        if (line.isNotEmpty)
                          Text(
                            line,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: quiet,
                          ),
                        if (beside != null)
                          Wrap(
                            crossAxisAlignment: WrapCrossAlignment.center,
                            spacing: CarbonSpacing.spacing03,
                            children: [
                              if (!columns && !said) Text(where, style: quiet),
                              beside,
                            ],
                          ),
                        if (under.isNotEmpty) Text(under, style: quiet),
                      ],
                    ),
                  ),
                  if (columns) ...[
                    const SizedBox(width: CarbonSpacing.spacing04),
                    SizedBox(
                      width: scaler.scale(128),
                      child: Text(where, style: quiet),
                    ),
                  ],
                  if (sized) ...[
                    const SizedBox(width: CarbonSpacing.spacing04),
                    SizedBox(
                      width: scaler.scale(96),
                      child: stat,
                    ),
                  ],
                  if (!t.isTouch) ...[
                    const SizedBox(width: CarbonSpacing.spacing04),
                    LeadRowLink(
                      child: CarbonLink(label: kLeadReview, onPressed: open),
                    ),
                  ],
                  if (dayText != null) ...[
                    const SizedBox(width: CarbonSpacing.spacing04),
                    if (t.isTouch)
                      dayText
                    else
                      // A fixed column keeps the links under each other.
                      ConstrainedBox(
                        constraints: BoxConstraints(minWidth: scaler.scale(88)),
                        child: dayText,
                      ),
                  ],
                ],
              );
            },
          ),
        ),
      ),
    );
  }
}
