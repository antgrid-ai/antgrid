import 'dart:async';

import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../lead/lead_strings.dart';
import '../../lead/lead_ui_api.dart';
import '../../models/lead_state.dart';

/// The tasks a decision can be pinned to: everything not yet done or
/// cancelled.
List<LeadTaskModel> leadDecisionTargets(LeadStateModel? state) => [
  for (final t in state?.tasks ?? const <LeadTaskModel>[])
    if (!leadTaskFinished(t)) t,
];

/// Opens the list of tasks a decision can move to, below [at], and pins the
/// decision to the one picked.
void showLeadDecisionTaskMenu(
  BuildContext context,
  Offset at,
  LeadActions actions,
  LeadStateModel? state,
  String decisionId,
) {
  final tasks = leadDecisionTargets(state);
  if (tasks.isEmpty) return;
  showCarbonMenuAt(context, at, [
    for (final t in tasks)
      CarbonMenuItem(
        label: t.title,
        onPressed: () => unawaited(
          actions.setDecisionScope(decisionId, 'task', taskId: t.id),
        ),
      ),
  ]);
}

/// The one line the lead writes into its chat when a decision is recorded,
/// with the controls to widen, narrow or undo it while it still holds.
class LeadDecisionChatRow extends ConsumerStatefulWidget {
  const LeadDecisionChatRow({
    super.key,
    required this.decision,
    required this.state,
  });

  final LeadDecisionModel decision;
  final LeadStateModel state;

  @override
  ConsumerState<LeadDecisionChatRow> createState() =>
      _LeadDecisionChatRowState();
}

class _LeadDecisionChatRowState extends ConsumerState<LeadDecisionChatRow> {
  final GlobalKey _flipKey = GlobalKey();

  String _line() {
    final d = widget.decision;
    final old = d.replaces == null ? null : widget.state.decisionById(d.replaces!);
    if (old != null) return leadDecisionReplaced(old.text, d.text);
    if (d.scope == LeadDecisionScope.project) {
      return leadDecisionNotedProject(d.text);
    }
    if (d.scope == LeadDecisionScope.lead) return leadDecisionNotedLead(d.text);
    final id = d.taskId;
    final name = id == null ? null : widget.state.shortNameOf(id);
    if (name == null) return leadDecisionNotedUnused(d.text);
    return leadDecisionNotedTask(name, d.text);
  }

  String? _tag() => switch (widget.decision.state) {
    LeadDecisionState.replaced => kLeadDecisionReplacedTag,
    LeadDecisionState.undone => kLeadDecisionUndoneTag,
    LeadDecisionState.dropped => kLeadDecisionRemovedTag,
    _ => null,
  };

  void _flip() {
    final d = widget.decision;
    final actions = LeadActions.of(context, ref);
    if (d.scope == LeadDecisionScope.task && d.taskId != null) {
      unawaited(actions.setDecisionScope(d.id, 'project'));
      return;
    }
    final box = _flipKey.currentContext?.findRenderObject();
    if (box is! RenderBox || !box.attached) return;
    showLeadDecisionTaskMenu(
      context,
      box.localToGlobal(Offset(0, box.size.height)),
      actions,
      widget.state,
      d.id,
    );
  }

  @override
  Widget build(BuildContext context) {
    final t = CarbonTheme.of(context);
    final c = t.colors;
    final d = widget.decision;
    final text = Text(
      _line(),
      style: t.typography.body.copyWith(color: c.textSecondary),
    );
    final tag = _tag();
    final Widget actions;
    if (!d.isLive) {
      actions = tag == null
          ? const SizedBox.shrink()
          : Text(tag, style: t.typography.helper.copyWith(color: c.textHelper));
    } else {
      final taskScoped =
          d.scope == LeadDecisionScope.task && d.taskId != null;
      actions = Wrap(
        crossAxisAlignment: WrapCrossAlignment.center,
        spacing: CarbonSpacing.spacing05,
        children: [
          if (d.scope != LeadDecisionScope.lead)
            _TapTarget(
              key: _flipKey,
              child: CarbonLink(
                label: taskScoped
                    ? kLeadDecisionMakeProject
                    : kLeadDecisionPickTask,
                size: CarbonLinkSize.small,
                button: true,
                onPressed: _flip,
              ),
            ),
          _TapTarget(
            child: CarbonLink(
              label: kLeadDecisionUndo,
              size: CarbonLinkSize.small,
              button: true,
              onPressed: () => unawaited(
                LeadActions.of(context, ref).undoDecision(d.id),
              ),
            ),
          ),
        ],
      );
    }
    if (t.isTouch) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [text, actions],
      );
    }
    return Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        Expanded(child: text),
        const SizedBox(width: CarbonSpacing.spacing04),
        actions,
      ],
    );
  }
}

/// Gives a link on a touch screen the full tap width as well as the height
/// the link already has.
class _TapTarget extends StatelessWidget {
  const _TapTarget({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final t = CarbonTheme.of(context);
    if (!t.isTouch) return child;
    return ConstrainedBox(
      constraints: BoxConstraints(
        minWidth: t.touchTarget,
        minHeight: t.touchTarget,
      ),
      child: child,
    );
  }
}
