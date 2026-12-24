import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/widgets.dart';

import '../../lead/lead_strings.dart';
import '../../models/lead_state.dart';
import 'lead_decision_list.dart';

/// How many decisions the Tasks tab's Decisions side lists, live ones only. A
/// task's own decision counts only while its task is in the state, as that list
/// shows it.
int leadPanelDecisionCount(LeadStateModel s) {
  final taskIds = {for (final t in s.tasks) t.id};
  var n = 0;
  for (final d in s.decisions) {
    if (!d.isLive) continue;
    if (d.scope == LeadDecisionScope.project ||
        d.scope == LeadDecisionScope.lead ||
        (d.scope == LeadDecisionScope.task &&
            (d.taskId == null || taskIds.contains(d.taskId)))) {
      n++;
    }
  }
  return n;
}

/// Every decision in one place: those for every task, how the lead reports,
/// each task's own, and those not on a task yet. A task's own decisions show
/// in its task page too. The Tasks tab supplies the chrome and scrolling.
class LeadDecisionsBody extends StatelessWidget {
  const LeadDecisionsBody({super.key, required this.state});

  final LeadStateModel state;

  @override
  Widget build(BuildContext context) {
    final t = CarbonTheme.of(context);
    final empty = t.typography.body.copyWith(color: t.colors.textSecondary);
    final live = <String, List<LeadDecisionModel>>{};
    final ended = <String, List<LeadDecisionModel>>{};
    for (final d in state.decisions) {
      final id = d.taskId;
      if (d.scope != LeadDecisionScope.task || id == null) continue;
      (d.isLive ? live : ended).putIfAbsent(id, () => []).add(d);
    }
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
          for (final task in state.tasks)
            if (live[task.id] case final own?) ...[
              const SizedBox(height: CarbonSpacing.spacing05),
              _heading(t, leadTaskDecisionsTitle(task.title, own.length)),
              LeadDecisionList(
                live: own,
                ended: ended[task.id] ?? const [],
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
