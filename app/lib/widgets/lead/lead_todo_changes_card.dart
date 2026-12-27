import 'dart:async';

import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../lead/lead_open_task.dart' show openLeadTasks;
import '../../lead/lead_primary.dart';
import '../../lead/lead_strings.dart';
import '../../lead/lead_time.dart';
import '../../lead/lead_ui_api.dart';
import '../../models/lead_state.dart';
import '../../models/lead_tasks_view.dart';
import '../../util/relative_time.dart';
import 'lead_todo_rows.dart' show LeadNeedsOkStatus;

/// What finishing a task changed in the to-do list, and why, with the next item
/// offered to start.
class LeadTodosChangesCard extends ConsumerStatefulWidget {
  const LeadTodosChangesCard({
    super.key,
    required this.changeSet,
    required this.state,
    this.holdsPrimary = true,
  });

  final LeadChangeSetModel changeSet;
  final LeadStateModel state;

  /// False draws the buttons a step quieter, because something else on screen
  /// holds the chat's one primary button.
  final bool holdsPrimary;

  @override
  ConsumerState<LeadTodosChangesCard> createState() =>
      _LeadTodosChangesCardState();
}

class _LeadTodosChangesCardState
    extends ConsumerState<LeadTodosChangesCard> {
  bool _busy = false;

  Future<void> _run(Future<LeadOutcome> Function(LeadActions a) send) async {
    if (_busy) return;
    final actions = LeadActions.of(context, ref);
    setState(() => _busy = true);
    await send(actions);
    if (mounted) setState(() => _busy = false);
  }

  static bool _shown(LeadChangeKind k) => switch (k) {
    LeadChangeKind.ready ||
    LeadChangeKind.moved ||
    LeadChangeKind.suggested ||
    LeadChangeKind.started ||
    LeadChangeKind.scopeProposed ||
    LeadChangeKind.splitProposed ||
    LeadChangeKind.mergeProposed ||
    LeadChangeKind.dropProposed => true,
    _ => false,
  };

  String? _taskTitle(String? taskId) {
    if (taskId == null) return null;
    return widget.state.taskById(taskId)?.title ?? widget.state.todoById(taskId)?.title;
  }

  @override
  Widget build(BuildContext context) {
    final t = CarbonTheme.of(context);
    final c = t.colors;
    final set = widget.changeSet;
    final changes = [
      for (final l in set.changes)
        if (_shown(l.kind)) l,
    ];
    final finished = _taskTitle(set.finishedTaskId);
    final next = set.nextUpTaskId;
    final offer = leadNextUpOffer(widget.state, set);
    final nextStarted = set.nextUp == LeadNextUp.started && next != null;
    if (changes.isEmpty && offer == null && !nextStarted) {
      return const SizedBox.shrink();
    }

    return DecoratedBox(
      decoration: BoxDecoration(
        color: c.layer01,
        border: Border.all(color: c.borderSubtle01),
      ),
      child: Padding(
        padding: const EdgeInsets.all(CarbonSpacing.spacing04),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            Semantics(
              header: true,
              child: Text(
                leadTodosChanges(changes.length),
                style: t.typography.heading.copyWith(color: c.textPrimary),
              ),
            ),
            if (finished != null)
              Text(
                leadTodosChangesSub(finished),
                style: t.typography.body.copyWith(color: c.textSecondary),
              ),
            if (changes.isNotEmpty) const SizedBox(height: CarbonSpacing.spacing03),
            for (final l in changes) _changeRow(context, l),
            if (offer != null) _nextUp(context, offer, finished),
            if (nextStarted)
              Padding(
                padding: const EdgeInsets.only(top: CarbonSpacing.spacing03),
                child: Text(
                  leadStartedItem(_taskTitle(next) ?? ''),
                  style: t.typography.body.copyWith(color: c.textPrimary),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _changeRow(BuildContext context, LeadChangeLine l) {
    final t = CarbonTheme.of(context);
    final c = t.colors;
    final item = widget.state.todoById(l.taskId);
    final (tag, color) = switch (l.kind) {
      LeadChangeKind.ready => (kLeadChangeReady, CarbonTagColor.green),
      LeadChangeKind.moved => (kLeadChangeMovedUp, CarbonTagColor.blue),
      LeadChangeKind.suggested => (
        kLeadChangeLeadSuggests,
        CarbonTagColor.purple,
      ),
      LeadChangeKind.started => (kLeadChangeStarted, CarbonTagColor.gray),
      _ => (kLeadSourceNeedsOk, null),
    };
    final title = l.title.isEmpty ? (item?.title ?? '') : l.title;
    final text = l.kind == LeadChangeKind.moved && item != null
        ? leadMovedRow(title, item.position)
        : title;
    final isSuggestion =
        l.kind == LeadChangeKind.suggested && (item?.suggested ?? false);
    final needsOk = color == null && item?.needsOkReason != null;
    final sessionId = widget.state.lead?.sessionId;

    return Padding(
      padding: const EdgeInsets.only(bottom: CarbonSpacing.spacing03),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (color == null)
            const LeadNeedsOkStatus()
          else
            CarbonTag(label: tag, color: color, size: CarbonTagSize.small),
          const SizedBox(width: CarbonSpacing.spacing03),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  text,
                  style: t.typography.body.copyWith(color: c.textPrimary),
                ),
                if (l.why != null && l.why!.isNotEmpty)
                  Text(
                    l.why!,
                    style: t.typography.body.copyWith(color: c.textSecondary),
                  ),
                if (isSuggestion || (needsOk && sessionId != null))
                  Wrap(
                    spacing: CarbonSpacing.spacing04,
                    children: [
                      if (isSuggestion) ...[
                        CarbonLink(
                          label: kLeadAdd,
                          size: CarbonLinkSize.small,
                          button: true,
                          onPressed: _busy
                              ? null
                              : () => unawaited(
                                  _run((a) => a.suggestionAdd(l.taskId)),
                                ),
                        ),
                        CarbonLink(
                          label: kLeadDismiss,
                          size: CarbonLinkSize.small,
                          button: true,
                          onPressed: _busy
                              ? null
                              : () => unawaited(
                                  _run((a) => a.suggestionDismiss(l.taskId)),
                                ),
                        ),
                      ],
                      if (needsOk && sessionId != null)
                        CarbonLink(
                          label: kLeadReview,
                          size: CarbonLinkSize.small,
                          button: true,
                          onPressed: () => openLeadTasks(
                            context,
                            ref,
                            sessionId,
                            group: LeadTaskGroup.upNext,
                          ),
                        ),
                    ],
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _nextUp(
    BuildContext context,
    LeadTodoItemModel item,
    String? finished,
  ) {
    final t = CarbonTheme.of(context);
    final c = t.colors;
    final set = widget.changeSet;
    final waited =
        finished != null &&
        (set.finishedTaskId != null &&
                item.afterTaskIds.contains(set.finishedTaskId) ||
            set.changes.any(
              (l) => l.kind == LeadChangeKind.ready && l.taskId == item.id,
            ));
    final phone = leadIsPhone(context);

    final start = CarbonButton(
      label: kLeadStartTask,
      kind: leadButtonKind(
        CarbonButtonKind.primary,
        holdsPrimary: widget.holdsPrimary,
      ),
      expand: phone,
      onPressed: _busy
          ? null
          : () => unawaited(_run((a) => a.startTask(item.id, digest: item.digest))),
    );
    final notNow = CarbonButton(
      label: kLeadNotNow,
      kind: leadButtonKind(
        CarbonButtonKind.secondary,
        holdsPrimary: widget.holdsPrimary,
      ),
      expand: phone,
      onPressed: _busy
          ? null
          : () => unawaited(_run((a) => a.nextUpNotNow(set.id))),
    );

    return Padding(
      padding: const EdgeInsets.only(top: CarbonSpacing.spacing03),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            kLeadNextUp,
            style: t.typography.label.copyWith(color: c.textSecondary),
          ),
          Text(
            item.title,
            style: t.typography.heading.copyWith(color: c.textPrimary),
          ),
          Text(
            leadNextUpReason(
              waited ? finished : null,
              clockTime(leadTime(item.confirmedAt ?? set.at)),
            ),
            style: t.typography.body.copyWith(color: c.textSecondary),
          ),
          const SizedBox(height: CarbonSpacing.spacing03),
          if (phone) ...[
            start,
            const SizedBox(height: CarbonSpacing.spacing03),
            notNow,
          ] else
            Wrap(
              spacing: CarbonSpacing.spacing03,
              runSpacing: CarbonSpacing.spacing03,
              children: [start, notNow],
            ),
          if (!widget.state.todos.keepGoing) ...[
            const SizedBox(height: CarbonSpacing.spacing03),
            Wrap(
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: CarbonSpacing.spacing03,
              children: [
                Text(
                  kLeadDontAsk,
                  style: t.typography.helper.copyWith(color: c.textHelper),
                ),
                CarbonLink(
                  label: kLeadTurnOnKeepGoing,
                  size: CarbonLinkSize.small,
                  button: true,
                  onPressed: () => unawaited(
                    LeadActions.of(context, ref).setKeepGoing(true),
                  ),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}
