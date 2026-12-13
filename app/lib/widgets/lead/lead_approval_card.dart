import 'dart:async';

import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/material.dart' show SelectionArea;
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../lead/lead_strings.dart';
import '../../lead/lead_time.dart';
import '../../lead/lead_ui_api.dart';
import '../../models/lead_state.dart';
import '../../services/app_settings_service.dart';
import '../../util/relative_time.dart';

/// The surface every pinned Lead card sits on.
class LeadCardTile extends StatelessWidget {
  const LeadCardTile({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final c = CarbonTheme.of(context).colors;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: c.layer01,
        border: Border.all(color: c.borderSubtle01),
      ),
      child: Padding(
        padding: const EdgeInsets.all(CarbonSpacing.spacing04),
        child: child,
      ),
    );
  }
}

/// A worker's request to run a command, pinned above the composer. Only its
/// buttons answer it: the bridge ignores any chat message as an approval, so
/// the card says so next to the lock.
class LeadApprovalCard extends ConsumerWidget {
  const LeadApprovalCard({
    super.key,
    required this.approval,
    required this.task,
    required this.showFirstApprovalLine,
    this.inPanel = false,
  });

  final LeadApprovalModel approval;
  final LeadTaskModel task;

  /// Only the first approval card the app ever shows carries the extra line.
  final bool showFirstApprovalLine;

  /// Inside the task panel the task is already known, so the header drops it.
  final bool inPanel;

  // CarbonMenuButton draws its own chevron, so the label stays bare.
  static const String _approveLabel = 'Approve';

  Future<void> _answer(
    BuildContext context,
    WidgetRef ref,
    LeadApprovalDecision decision,
  ) async {
    final actions = LeadActions.of(context, ref);
    final settings = ref.read(appSettingsServiceProvider.notifier);
    final first = showFirstApprovalLine;
    final outcome = await actions.answerApproval(approval.id, decision);
    final answered =
        outcome is LeadOk ||
        (outcome is LeadRefused && outcome.code == 'ALREADY_ANSWERED');
    if (answered && first) unawaited(settings.setLeadFirstApprovalSeen());
  }

  LeadGoalModel? get _goal {
    final id = approval.goalId;
    if (id == null) return null;
    for (final g in task.goals) {
      if (g.id == id) return g;
    }
    return null;
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = CarbonTheme.of(context);
    final c = theme.colors;
    final ty = theme.typography;
    final phone = leadIsPhone(context);
    final goal = _goal;
    final onMerge = goal?.isMerge ?? false;
    final goalTitle = goal == null ? null : (onMerge ? kLeadMerge : goal.title);
    final since = leadSince(clockTime(leadTime(approval.createdAt)));
    final question = approval.question ?? kLeadApprovalDefaultQuestion;

    final header = inPanel
        ? '${goalTitle ?? kLeadMerge} · $since'
        : goalTitle == null
        ? '$kLeadStateNeedsYou · ${task.title}'
        : leadApprovalHeader(task.title, goalTitle);

    final blocks = approval.blocksText != null
        ? leadBlocksText(approval.blocksText!)
        : onMerge
        ? kLeadBlocksMerge
        : leadBlocksTask(task.title);
    final touches = approval.touches;
    final where = touches == null || touches.isEmpty
        ? kLeadApprovalWhere
        : leadApprovalWhereTouches(touches);

    final secondary = ty.body.copyWith(color: c.textSecondary);

    final deny = CarbonButton(
      label: kLeadDeny,
      kind: CarbonButtonKind.secondary,
      expand: phone,
      onPressed: () => unawaited(
        _answer(context, ref, LeadApprovalDecision.deny),
      ),
    );
    final Widget approve;
    if (approval.offersApproveForTask) {
      final menu = CarbonMenuButton(
        label: _approveLabel,
        kind: CarbonButtonKind.primary,
        semanticLabel: phone ? kLeadApprovePhoneAria : kLeadApproveOptionsAria,
        entries: [
          CarbonMenuItem(
            label: kLeadApproveOnce,
            onPressed: () => unawaited(
              _answer(context, ref, LeadApprovalDecision.approveOnce),
            ),
          ),
          CarbonMenuItem(
            label: kLeadApproveForTask,
            onPressed: () => unawaited(
              _answer(context, ref, LeadApprovalDecision.approveTask),
            ),
          ),
        ],
      );
      approve = phone
          ? menu
          : CarbonTooltip(message: kLeadApproveTitle, child: menu);
    } else {
      approve = CarbonButton(
        label: kLeadApproveOnce,
        kind: CarbonButtonKind.primary,
        expand: phone,
        onPressed: () => unawaited(
          _answer(context, ref, LeadApprovalDecision.approveOnce),
        ),
      );
    }

    return Semantics(
      container: true,
      explicitChildNodes: true,
      label: leadNeedsYouCard(question),
      child: LeadCardTile(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    header,
                    style: ty.label.copyWith(color: c.textSecondary),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                const SizedBox(width: CarbonSpacing.spacing03),
                CarbonTooltip(
                  message: kLeadApprovalLock,
                  showOnTap: phone,
                  child: Semantics(
                    label: kLeadApprovalLock,
                    child: CarbonIcon(
                      CarbonIcons.locked,
                      color: c.iconSecondary,
                    ),
                  ),
                ),
                if (!inPanel) ...[
                  const SizedBox(width: CarbonSpacing.spacing03),
                  Text(since, style: ty.label.copyWith(color: c.textSecondary)),
                ],
              ],
            ),
            const SizedBox(height: CarbonSpacing.spacing03),
            Text(question, style: ty.heading.copyWith(color: c.textPrimary)),
            if (showFirstApprovalLine) ...[
              const SizedBox(height: CarbonSpacing.spacing02),
              Text(kLeadFirstApprovalLine, style: secondary),
            ],
            const SizedBox(height: CarbonSpacing.spacing03),
            SelectionArea(
              child: DecoratedBox(
                decoration: BoxDecoration(color: c.layer02),
                child: Padding(
                  padding: const EdgeInsets.all(CarbonSpacing.spacing03),
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: Text(
                      approval.command,
                      style: ty.code.copyWith(color: c.textPrimary),
                    ),
                  ),
                ),
              ),
            ),
            if (approval.risk != null && approval.risk!.isNotEmpty) ...[
              const SizedBox(height: CarbonSpacing.spacing02),
              Text(
                approval.risk!,
                style: ty.body.copyWith(color: c.textError),
              ),
            ],
            const SizedBox(height: CarbonSpacing.spacing03),
            if (phone)
              Text('$where. $blocks', style: secondary)
            else ...[
              Text(where, style: secondary),
              Text(blocks, style: secondary),
            ],
            const SizedBox(height: CarbonSpacing.spacing04),
            if (phone)
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(child: deny),
                  const SizedBox(width: CarbonSpacing.spacing03),
                  Expanded(child: approve),
                ],
              )
            else
              Align(
                alignment: Alignment.centerRight,
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    deny,
                    const SizedBox(width: CarbonSpacing.spacing03),
                    approve,
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }
}
