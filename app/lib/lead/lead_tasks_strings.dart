import '../models/lead_tasks_view.dart';
import 'lead_strings.dart';

const String kLeadGroupWaiting = 'Waiting';
const String kLeadGroupUpNext = 'Up next';
const String kLeadGroupResearch = 'Research';
const String kLeadGroupSuggested = 'Suggested';
const String kLeadGroupClosed = 'Done and cancelled';
const String kLeadGroupDropped = 'Dropped';
const String kLeadDoneLoadFailed = "Couldn't load the older tasks.";

const String kLeadTasksEmpty = 'No tasks yet.';
const String kLeadOpenSession = 'Open session';

String leadGroupTitle(LeadTaskGroup g) => switch (g) {
  LeadTaskGroup.needsYou => kLeadStateNeedsYou,
  LeadTaskGroup.working => kLeadStateWorking,
  LeadTaskGroup.waiting => kLeadGroupWaiting,
  LeadTaskGroup.upNext => kLeadGroupUpNext,
  LeadTaskGroup.ready => kLeadStateReady,
  LeadTaskGroup.research => kLeadGroupResearch,
  LeadTaskGroup.suggested => kLeadGroupSuggested,
  LeadTaskGroup.closed => kLeadGroupClosed,
  LeadTaskGroup.dropped => kLeadGroupDropped,
};

String leadGroupHeader(LeadTaskGroup g, int count) =>
    '${leadGroupTitle(g)} · $count';

String leadShowMore(int n) => 'Show $n more';

/// The one line a waiting task shows for why it is not running. The Lead's
/// own declared text is quoted as written.
String leadWaitLine(LeadWaitReason r) => switch (r) {
  LeadWaitSlot(:final used, :final limit) =>
    'Waiting for a slot ($used of $limit in use)',
  LeadWaitTask(:final title) => leadWaitsOn(title),
  LeadWaitTaskGone(:final title?) => 'Waited on $title, which was cancelled',
  LeadWaitTaskGone() => 'Waited on a task that was cancelled or removed',
  LeadWaitDeclared(:final text) => text,
  LeadWaitOrchestratorPaused() => 'Waiting · the orchestrator is paused',
  LeadWaitPaused() => kLeadStatePaused,
};
