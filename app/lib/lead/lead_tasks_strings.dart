import '../models/lead_tasks_view.dart';
import 'lead_strings.dart';

const String kLeadGroupNeedsYou = 'Needs you';
const String kLeadGroupWorking = 'Working';
const String kLeadGroupWaiting = 'Waiting';
const String kLeadGroupClosed = 'Done and cancelled';

const String kLeadTasksEmpty = 'No tasks yet.';
const String kLeadOpenSession = 'Open session';

String leadGroupTitle(LeadTaskGroup g) => switch (g) {
  LeadTaskGroup.needsYou => kLeadGroupNeedsYou,
  LeadTaskGroup.working => kLeadGroupWorking,
  LeadTaskGroup.waiting => kLeadGroupWaiting,
  LeadTaskGroup.closed => kLeadGroupClosed,
};

String leadGroupHeader(LeadTaskGroup g, int count) =>
    '${leadGroupTitle(g)} · $count';

/// The one line a waiting task shows for why it is not running. The Lead's
/// own declared text is quoted as written.
String leadWaitLine(LeadWaitReason r) => switch (r) {
  LeadWaitSlot(:final used, :final limit) =>
    'Waiting for a slot ($used of $limit in use)',
  LeadWaitTask(:final title) => 'Waits on $title',
  LeadWaitDeclared(:final text) => text,
  LeadWaitOrchestratorPaused() => 'Waiting · the orchestrator is paused',
  LeadWaitPaused() => kLeadStatePaused,
};
