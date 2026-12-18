import 'dart:async';

import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../lead/lead_strings.dart';
import '../../lead/lead_time.dart';
import '../../lead/lead_ui_api.dart';
import '../../models/lead_state.dart';
import '../../util/relative_time.dart';
import '../transcript/deny_reason_form.dart';
import 'lead_selectable.dart';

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

/// A request to run a command, from a worker or from the Lead itself, pinned
/// above the composer. Only its buttons answer it: the bridge ignores any chat
/// message as an approval.
class LeadApprovalCard extends ConsumerStatefulWidget {
  const LeadApprovalCard({
    super.key,
    required this.approval,
    required this.task,
    this.inPanel = false,
  });

  final LeadApprovalModel approval;
  /// Null for the Lead's own request, which belongs to no task.
  final LeadTaskModel? task;

  /// Inside the task panel the task is already known, so the header drops it.
  final bool inPanel;

  @override
  ConsumerState<LeadApprovalCard> createState() => _LeadApprovalCardState();
}

class _LeadApprovalCardState extends ConsumerState<LeadApprovalCard> {
  /// Deny was tapped; the card asks for an optional reason.
  bool _denying = false;

  LeadApprovalModel get approval => widget.approval;
  LeadTaskModel? get task => widget.task;
  bool get inPanel => widget.inPanel;

  @override
  void didUpdateWidget(LeadApprovalCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.approval.id != widget.approval.id) _denying = false;
  }

  Future<void> _answer(
    LeadApprovalDecision decision, {
    String? note,
  }) async {
    await LeadActions.of(context, ref)
        .answerApproval(approval.id, decision, note: note);
  }

  LeadGoalModel? get _goal {
    final id = approval.goalId;
    final owner = task;
    if (id == null || owner == null) return null;
    for (final g in owner.goals) {
      if (g.id == id) return g;
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final theme = CarbonTheme.of(context);
    final c = theme.colors;
    final ty = theme.typography;
    final phone = leadIsPhone(context);
    final goal = _goal;
    final onMerge = goal?.isMerge ?? false;
    final goalTitle = goal == null ? null : (onMerge ? leadMergeLabel(goal.into) : goal.title);
    final since = leadSince(clockTime(leadTime(approval.createdAt)));
    final question = task == null
        ? kLeadApprovalLeadQuestion
        : kLeadApprovalDefaultQuestion;

    final owner = task;
    final header = inPanel
        ? (goalTitle == null ? since : '$goalTitle · $since')
        : owner == null
        ? kLeadNeedsYouLead
        : goalTitle == null
        ? '$kLeadStateNeedsYou · ${owner.title}'
        : leadApprovalHeader(owner.title, goalTitle);

    final String? blocks = owner == null
        ? null
        : onMerge
        ? kLeadBlocksMerge
        : leadBlocksTask(owner.title);
    // A task's own copy is the usual place, so only the others are named.
    final String? where = owner == null
        ? kLeadApprovalWhereLead
        : owner.noBranch
        ? kLeadNoBranchApproval
        : null;
    final place = [?where, ?blocks].join(phone ? '. ' : '\n');

    final secondary = ty.body.copyWith(color: c.textSecondary);

    final deny = CarbonButton(
      label: kLeadDeny,
      kind: CarbonButtonKind.secondary,
      expand: phone,
      onPressed: () => setState(() => _denying = true),
    );
    final approve = CarbonButton(
      label: kLeadApproveOnce,
      kind: CarbonButtonKind.primary,
      expand: phone,
      onPressed: () => unawaited(_answer(LeadApprovalDecision.approveOnce)),
    );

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
                if (!inPanel) ...[
                  const SizedBox(width: CarbonSpacing.spacing03),
                  Text(since, style: ty.label.copyWith(color: c.textSecondary)),
                ],
              ],
            ),
            const SizedBox(height: CarbonSpacing.spacing03),
            Text(question, style: ty.heading.copyWith(color: c.textPrimary)),
            const SizedBox(height: CarbonSpacing.spacing03),
            LeadSelectable(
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
            if (place.isNotEmpty) ...[
              const SizedBox(height: CarbonSpacing.spacing03),
              Text(place, style: secondary),
            ],
            const SizedBox(height: CarbonSpacing.spacing04),
            if (_denying)
              DenyReasonForm(
                stacked: phone,
                onCancel: () => setState(() => _denying = false),
                onDeny: (note) => unawaited(
                  _answer(LeadApprovalDecision.deny, note: note),
                ),
              )
            else if (phone)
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
