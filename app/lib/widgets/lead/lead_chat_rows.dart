import 'dart:async';

import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../lead/lead_strings.dart';
import '../../lead/lead_ui_api.dart';
import '../../models/lead_state.dart';

/// The link under a user message that lets them move it to another task, or
/// split it into its own.
class LeadWrongTaskLink extends ConsumerWidget {
  const LeadWrongTaskLink({
    super.key,
    required this.userMessageId,
    required this.currentTaskId,
    required this.isNewTaskDraft,
    required this.state,
  });

  final String userMessageId;

  /// The task the message is bound to now; null while it is unbound.
  final String? currentTaskId;

  /// The message started a draft that has not been confirmed yet.
  final bool isNewTaskDraft;

  final LeadStateModel state;

  List<LeadTaskModel> _targets() =>
      [
        for (final t in state.tasks)
          if (leadTaskActive(t) && t.id != currentTaskId) t,
      ]..sort((a, b) => a.order.compareTo(b.order));

  /// The bridge only rebinds; a draft whose one message just left would be
  /// left on screen with a live Start, so it is discarded here.
  Future<void> _moveTo(LeadActions actions, String taskId) async {
    final outcome = await actions.rebindMessage(userMessageId, taskId);
    final draftId = currentTaskId;
    if (outcome is! LeadOk || !isNewTaskDraft || draftId == null) return;
    final stillUsed = state.userMessages.any(
      (m) => m.id != userMessageId && m.taskId == draftId,
    );
    if (!stillUsed) await actions.discardDraft(draftId);
  }

  void _open(BuildContext context, WidgetRef ref, List<LeadTaskModel> targets) {
    final box = context.findRenderObject();
    if (box is! RenderBox || !box.attached) return;
    final anchor = box.localToGlobal(Offset(0, box.size.height));
    final actions = LeadActions.of(context, ref);
    showCarbonMenuAt(
      context,
      anchor,
      [
        for (final t in targets)
          CarbonMenuItem(
            label: leadPickerRow(t.title, leadStateWord(t.state)),
            onPressed: () => unawaited(_moveTo(actions, t.id)),
          ),
        if (!isNewTaskDraft)
          CarbonMenuItem(
            label: kLeadMakeSeparateTask,
            onPressed: () =>
                unawaited(actions.rebindMessage(userMessageId, null)),
          ),
      ],
      semanticLabel: kLeadOpenTasksAria,
    );
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final targets = _targets();
    if (targets.isEmpty && isNewTaskDraft) return const SizedBox.shrink();
    return CarbonLink(
      size: CarbonLinkSize.small,
      label: isNewTaskDraft ? kLeadMakePartOfAnother : kLeadWrongTask,
      semanticLabel: kLeadOpenTasksAria,
      button: true,
      onPressed: () => _open(context, ref, targets),
    );
  }
}

/// The in-chat decision for a cancel the lead raised: cancelling a task with
/// unmerged commits always asks the user first.
class LeadCancelConfirmCard extends ConsumerWidget {
  const LeadCancelConfirmCard({
    super.key,
    required this.needsYou,
    required this.task,
  });

  final LeadNeedsYouModel needsYou;
  final LeadTaskModel task;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = CarbonTheme.of(context);
    final colors = theme.colors;
    final detail = needsYou.detail;
    final commits = detail['commits'];
    final branches = detail['branches'];
    final base = detail['base'];
    final body = leadCancelConfirmBody(
      commits is num ? commits.toInt() : 0,
      [
        if (branches is String)
          for (final b in branches.split(','))
            if (b.trim().isNotEmpty) b.trim(),
      ],
      base: base is String && base.isNotEmpty ? base : 'development',
    );
    final actions = LeadActions.of(context, ref);

    return DecoratedBox(
      decoration: BoxDecoration(
        color: colors.layer01,
        border: Border.all(color: colors.borderSubtle01),
      ),
      child: Padding(
        padding: const EdgeInsets.all(CarbonSpacing.spacing05),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              leadCancelConfirmTitle(task.short),
              style: theme.typography.heading.copyWith(
                color: colors.textPrimary,
              ),
            ),
            const SizedBox(height: CarbonSpacing.spacing03),
            Text(
              body,
              style: theme.typography.body.copyWith(color: colors.textSecondary),
            ),
            const SizedBox(height: CarbonSpacing.spacing05),
            Wrap(
              spacing: CarbonSpacing.spacing03,
              runSpacing: CarbonSpacing.spacing03,
              children: [
                CarbonButton(
                  kind: CarbonButtonKind.secondary,
                  label: kLeadKeepWorking,
                  onPressed: () => unawaited(
                    actions.answerNeedsYou(needsYou.id, 'keep_working'),
                  ),
                ),
                CarbonButton(
                  kind: CarbonButtonKind.danger,
                  label: kLeadCancelTask,
                  onPressed: () => unawaited(
                    actions.answerNeedsYou(needsYou.id, 'cancel_task'),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
