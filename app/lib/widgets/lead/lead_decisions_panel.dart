import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/widgets.dart';

import '../../lead/lead_strings.dart';
import '../../models/lead_state.dart';
import 'lead_decision_list.dart';

/// The tasks that have live decisions of their own, in task order.
List<LeadTaskModel> _tasksWithDecisions(LeadStateModel s) => [
  for (final t in s.tasks)
    if (s.liveFor(t.id).isNotEmpty) t,
];

/// How many decisions the Decisions panel lists, live ones only.
int leadPanelDecisionCount(LeadStateModel s) =>
    s.projectLive.length +
    s.leadLive.length +
    s.unused.length +
    _tasksWithDecisions(s).fold(0, (n, t) => n + s.liveFor(t.id).length);

/// Whether the Decisions panel has anything to show, ended ones included.
bool leadHasPanelDecisions(LeadStateModel s) =>
    leadPanelDecisionCount(s) > 0 ||
    s.projectEnded.isNotEmpty ||
    s.leadEnded.isNotEmpty;

/// Every decision in one place: those for every task, how the lead reports,
/// each task's own, and those not on a task yet. A task's own decisions show
/// in its task panel too. The Tasks panel supplies the chrome, scrolling and
/// close.
class LeadDecisionsBody extends StatelessWidget {
  const LeadDecisionsBody({
    super.key,
    required this.state,
    required this.sessionId,
    required this.sheet,
  });

  final LeadStateModel state;
  final String sessionId;
  final bool sheet;

  @override
  Widget build(BuildContext context) {
    final t = CarbonTheme.of(context);
    final empty = t.typography.body.copyWith(color: t.colors.textSecondary);
    return Padding(
      padding: const EdgeInsets.all(CarbonSpacing.spacing05),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          _heading(t, leadProjectDecisionsTitle(state.projectLive.length)),
          if (state.projectLive.isEmpty && state.projectEnded.isEmpty)
            Text(kLeadProjectDecisionsEmpty, style: empty)
          else
            LeadDecisionList(
              live: state.projectLive,
              ended: state.projectEnded,
              mode: LeadDecisionListMode.project,
            ),
          const SizedBox(height: CarbonSpacing.spacing05),
          _heading(t, leadReportingDecisionsTitle(state.leadLive.length)),
          if (state.leadLive.isEmpty && state.leadEnded.isEmpty)
            Text(kLeadReportingDecisionsEmpty, style: empty)
          else
            LeadDecisionList(
              live: state.leadLive,
              ended: state.leadEnded,
              mode: LeadDecisionListMode.lead,
            ),
          for (final task in _tasksWithDecisions(state)) ...[
            const SizedBox(height: CarbonSpacing.spacing05),
            _heading(
              t,
              leadTaskDecisionsTitle(task.title, state.liveFor(task.id).length),
            ),
            LeadDecisionList(
              live: state.liveFor(task.id),
              ended: state.endedFor(task.id),
              mode: LeadDecisionListMode.task,
            ),
          ],
          if (state.unused.isNotEmpty) ...[
            const SizedBox(height: CarbonSpacing.spacing05),
            _heading(t, leadUnusedDecisionsTitle(state.unused.length)),
            LeadDecisionList(
              live: state.unused,
              mode: LeadDecisionListMode.unused,
            ),
          ],
        ],
      ),
    );
  }

  Widget _heading(CarbonThemeData t, String text) => Padding(
    padding: const EdgeInsets.only(bottom: CarbonSpacing.spacing03),
    child: Semantics(
      header: true,
      child: Text(
        text,
        style: t.typography.label.copyWith(color: t.colors.textSecondary),
      ),
    ),
  );
}
