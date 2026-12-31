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

/// A card's content above its buttons. Given a bounded height, as in the
/// pinned stack, the content scrolls and the buttons stay in view: a tall
/// question otherwise left its Next or Send below the fold. Unbounded, as in a
/// panel that scrolls as a whole, the two simply stack.
class LeadCardScroll extends StatelessWidget {
  const LeadCardScroll({super.key, required this.content, this.footer});

  final List<Widget> content;
  final List<Widget>? footer;

  @override
  Widget build(BuildContext context) {
    final footer = this.footer ?? const <Widget>[];
    return LayoutBuilder(
      builder: (context, box) {
        final content = Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: this.content,
        );
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            if (box.hasBoundedHeight)
              Flexible(child: SingleChildScrollView(child: content))
            else
              content,
            ...footer,
          ],
        );
      },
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

  /// The decision whose request is running.
  LeadApprovalDecision? _sending;

  LeadApprovalModel get approval => widget.approval;
  LeadTaskModel? get task => widget.task;
  bool get inPanel => widget.inPanel;

  @override
  void didUpdateWidget(LeadApprovalCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.approval.id != widget.approval.id) {
      _denying = false;
      _sending = null;
    }
  }

  Future<void> _answer(
    LeadApprovalDecision decision, {
    String? note,
  }) async {
    if (_sending != null) return;
    final actions = LeadActions.of(context, ref);
    final id = approval.id;
    setState(() => _sending = decision);
    try {
      await actions.answerApproval(id, decision, note: note);
    } finally {
      if (mounted && approval.id == id) setState(() => _sending = null);
    }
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
    final workerId = approval.workerId;
    final inFolder =
        workerId != null &&
        ref.watch(
          focusedLeadStateProvider.select(
            (s) => s?.workerBySession(workerId)?.inProjectFolder ?? false,
          ),
        );
    // A task's own copy is the usual place, so only the others are named.
    final String? where = owner == null
        ? kLeadApprovalWhereLead
        : owner.noBranch || inFolder
        ? kLeadNoBranchApproval
        : null;
    final place = [?where, ?blocks].join(phone ? '. ' : '\n');

    final secondary = ty.body.copyWith(color: c.textSecondary);

    final deny = CarbonButton(
      label: kLeadDeny,
      kind: CarbonButtonKind.secondary,
      expand: phone,
      onPressed: _sending != null
          ? null
          : () => setState(() => _denying = true),
    );
    final approve = CarbonButton(
      label: kLeadApproveOnce,
      kind: CarbonButtonKind.primary,
      expand: phone,
      busy: _sending == LeadApprovalDecision.approveOnce,
      onPressed: _sending == LeadApprovalDecision.deny
          ? null
          : () => unawaited(_answer(LeadApprovalDecision.approveOnce)),
    );

    return Semantics(
      container: true,
      explicitChildNodes: true,
      label: leadNeedsYouCard(question),
      child: LeadCardTile(
        child: LeadCardScroll(
          content: [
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
          ],
          footer: [
            const SizedBox(height: CarbonSpacing.spacing04),
            if (_denying)
              DenyReasonForm(
                stacked: phone,
                busy: _sending == LeadApprovalDecision.deny,
                onCancel: () => setState(() => _denying = false),
                onDeny: (note) => unawaited(
                  _answer(LeadApprovalDecision.deny, note: note),
                ),
              )
            else if (phone)
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(child: approve),
                  const SizedBox(width: CarbonSpacing.spacing03),
                  Expanded(child: deny),
                ],
              )
            else
              Align(
                alignment: AlignmentDirectional.centerStart,
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    approve,
                    const SizedBox(width: CarbonSpacing.spacing03),
                    deny,
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }
}
