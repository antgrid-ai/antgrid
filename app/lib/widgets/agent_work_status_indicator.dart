import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/widgets.dart';

import '../models/agent_work_status.dart';

/// The Carbon glyph for each work status. Only statuses that want something
/// from the user carry a loud colour, and `done` is the same idle grey as a
/// session that never ran: once the agent is finished and the answer has been
/// seen there is nothing to act on, so it reads as idle rather than as an
/// outcome. `unread` fills the gap that leaves: an answer not yet come back to.
CarbonIconIndicatorKind agentWorkStatusIndicatorKind(AgentWorkStatus status) =>
    switch (status) {
      AgentWorkStatus.working => CarbonIconIndicatorKind.inProgress,
      AgentWorkStatus.attention => CarbonIconIndicatorKind.cautionMinor,
      AgentWorkStatus.error => CarbonIconIndicatorKind.failed,
      AgentWorkStatus.unread => CarbonIconIndicatorKind.normal,
      AgentWorkStatus.done => CarbonIconIndicatorKind.notStarted,
    };

/// The Carbon support colour for a status dot drawn by hand on an agent mark,
/// where a full indicator glyph does not fit.
///
/// Every status has a dot, so this never returns null today; the type leaves
/// room for a status that shows none.
/// [agentWorkStatusDotHollow] says which dot is drawn as a ring.
Color? agentWorkStatusDotColor(CarbonThemeData t, AgentWorkStatus s) =>
    CarbonIconIndicator.colorOf(t, agentWorkStatusIndicatorKind(s));

/// Only `done` is a ring, so it stays distinguishable from the live states
/// without relying on its grey.
bool agentWorkStatusDotHollow(AgentWorkStatus s) => s == AgentWorkStatus.done;

/// Whether this status is a CALL TO ACTION — something the user has to come
/// and do — as opposed to a report of what the agent is up to.
///
/// The narrow set every ROLLUP surface is limited to. A rollup speaks for rows
/// that are off screen, so it may only say "one of these wants you"; `working`
/// and `done` are the agent's own business and belong to the row itself, where
/// there is somewhere to look. One predicate so a project rollup and a machine
/// rollup cannot come to disagree about the same status.
bool agentWorkStatusNeedsUser(AgentWorkStatus status) =>
    status != AgentWorkStatus.done && status != AgentWorkStatus.working;

/// A glyph-only indicator for a work status, named by [semanticLabel] as its
/// tooltip and accessible name.
class CarbonAgentWorkStatusIndicator extends StatelessWidget {
  const CarbonAgentWorkStatusIndicator({
    super.key,
    required this.status,
    required this.semanticLabel,
  });

  final AgentWorkStatus status;
  final String semanticLabel;

  @override
  Widget build(BuildContext context) => CarbonIconIndicator(
    kind: agentWorkStatusIndicatorKind(status),
    label: semanticLabel,
    compact: true,
  );
}
