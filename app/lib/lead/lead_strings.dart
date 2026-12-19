// Every user-facing Lead string. Canvas wording is verbatim; change it only
// with the design canvas. The app never shows a bridge error `message`: codes map here.

import '../models/device_stats.dart' show formatBytes;
import '../models/lead_open_cards.dart';
import '../models/lead_state.dart';

const String kLeadStateQueued = 'Queued';
const String kLeadStateWorking = 'Working';
const String kLeadStateNeedsYou = 'Needs you';
const String kLeadStateInControl = "You're in control";
const String kLeadStatePaused = 'Paused';
const String kLeadStateDone = 'Done';
const String kLeadStateCancelled = 'Cancelled';

/// State word for a task; '' for a draft. An unknown state reads as Working so
/// a newer bridge's task still shows as live.
String leadStateWord(LeadTaskState s) => switch (s) {
  LeadTaskState.draft => '',
  LeadTaskState.queued => kLeadStateQueued,
  LeadTaskState.working => kLeadStateWorking,
  LeadTaskState.needsYou => kLeadStateNeedsYou,
  LeadTaskState.inControl => kLeadStateInControl,
  LeadTaskState.paused => kLeadStatePaused,
  LeadTaskState.done => kLeadStateDone,
  LeadTaskState.cancelled => kLeadStateCancelled,
  LeadTaskState.unknown => kLeadStateWorking,
};

const String kLeadCouldNotReach = "Couldn't reach your computer.";
const String kLeadChatBeingRemoved = 'That orchestrator chat is being removed.';
const String kLeadStepInOnComputer = 'Step in on your computer.';
const String kLeadStoreWriteFailing = "Couldn't save the orchestrator's tasks. Retrying.";
const String kLeadTaskBusy =
    'Antgrid is still working on this task. Try again in a moment.';
const String kLeadDisabled = 'The orchestrator is turned off on this computer.';
const String kLeadTaskFull =
    'This task has too much to go on. Start a new task for the rest.';
const String kLeadRequestRefused = "The orchestrator couldn't do that.";

/// Maps a `lead:result` error code to what the user reads; the bridge's
/// message is never shown. ALREADY_ANSWERED never reaches here because the
/// request helper stays silent for it.
String leadErrorText(String? code) => switch (code) {
  'LEAD_ROW_LOCKED' || 'LEAD_REMOTE_PROMPT' => kLeadStepInOnComputer,
  'TASK_BUSY' => kLeadTaskBusy,
  'LEAD_DISABLED' => kLeadDisabled,
  'TASK_FULL' => kLeadTaskFull,
  'UNKNOWN_TASK' ||
  'UNKNOWN_GOAL' ||
  'UNKNOWN_WORKER' ||
  'UNKNOWN_APPROVAL' ||
  'UNKNOWN_MESSAGE' ||
  'UNKNOWN_QUESTION' => kLeadGone,
  'TASK_NOT_DRAFT' => kLeadTaskAlreadyStarted,
  'TASK_FINISHED' || 'GOAL_FINISHED' => kLeadAlreadyFinished,
  'TASK_NOT_ACTIVE' => kLeadTaskNotRunning,
  'LEAD_NOT_OPEN' => kLeadNotRunning,
  'LEAD_STORE_UNREADABLE' => kLeadStoreUnreadable,
  'ANSWER_IS_OPTION_NUMBER' => kLeadQuestionPickOption,
  'BASE_NOT_FOUND' => kLeadBaseGone,
  'BASE_REQUIRED' => kLeadBaseRequired,
  'UNKNOWN_DECISION' => kLeadDecisionGone,
  'PLAN_NOT_WAITING' => 'That plan changed. Look at the newest one.',
  'PLAN_QUESTION_OPEN' => 'Answer the question first.',
  'TODOS_FULL' => 'The to-do list is full. Drop some to-dos first.',
  'NEEDS_OK' => 'Review the change first.',
  'DRAFT_CHANGED' => 'This changed since you looked. Review it again.',
  'BRANCH_EXISTS' =>
    'A branch with that name already exists. Pick it under Change, or ask for another name.',
  'BRANCH_NAME_INVALID' => "Git can't use that branch name. Ask for another.",
  'EVIDENCE_REQUIRED' => kLeadEvidenceRequired,
  'EVIDENCE_NOT_IN_REPORT' => kLeadEvidenceNotInReport,
  'EVIDENCE_NOT_ALLOWED' => kLeadEvidenceNotAllowed,
  'EVIDENCE_NOT_FOUND' => kLeadEvidenceNotFound,
  'EVIDENCE_TOO_LARGE' => kLeadEvidenceTooLarge,
  'NO_BRANCH_TASK' => kLeadNoBranchTask,
  'LEAD_SAME_TOOL' => 'The orchestrator already runs on that tool.',
  'LEAD_NOT_CAPABLE' ||
  'LEAD_VENDOR_UNKNOWN' => "That tool can't be the orchestrator on this computer.",
  _ => kLeadRequestRefused,
};

const String kLeadGone = "That's no longer there.";
const String kLeadTaskAlreadyStarted = 'That task has already started.';
const String kLeadAlreadyFinished = "That's already finished.";
const String kLeadTaskNotRunning = "That task isn't running.";
const String kLeadNotRunning = "The orchestrator isn't running.";
const String kLeadStoreUnreadable = "The orchestrator's data couldn't be read.";
const String kLeadReset = 'Reset';

// ---- Shared words ----------------------------------------------------------

const String kLeadNewTask = 'New task';
const String kLeadRename = 'Rename';
const String kLeadEdit = 'Edit';
const String kLeadRemove = 'Remove';
const String kLeadCancel = 'Cancel';
const String kLeadStart = 'Start';
const String kLeadRetry = 'Retry';
const String kLeadMerge = 'Merge';

/// A task can carry several merge goals, so the target tells them apart.
String leadMergeLabel(String? into) =>
    into == null || into.isEmpty ? kLeadMerge : '$kLeadMerge into $into';
const String kLeadReply = 'Reply';
const String kLeadPause = 'Pause';
const String kLeadResume = 'Resume';
const String kLeadDeny = 'Deny';
const String kLeadOpenItsTerminal = 'Open its terminal';

// ---- Confirm ---------------------------------------------------------------

const String kLeadConfirmGoalsHeading = 'Goals';
const String kLeadAddGoal = '+ Add a goal';
const String kLeadAddGoalAria = 'Add a goal';

/// "Edit goal {i}" for the inline goal field's accessible name.
String leadEditGoalAria(int i) => 'Edit goal $i';
String leadDecisionsToggle(int n, {required bool open}) =>
    '$n ${n == 1 ? 'decision' : 'decisions'} ${open ? '▾' : '▸'}';
const String kLeadDetails = 'Details ▸';

/// "{i} · {title} “{quote}”"; the quote is left off when there is none.
String leadGoalRow(int i, String title, String? quote) =>
    quote == null || quote.isEmpty
    ? '$i · $title'
    : '$i · $title “$quote”';

String leadOnlyAfterGoals(String list) => 'Only after goals $list are done';

String leadCompactGoals(int m, String firstTitle) =>
    '$m ${m == 1 ? 'goal' : 'goals'} · $firstTitle';

// ---- Lead chat -------------------------------------------------------------

const String kLeadClosedChat = 'This orchestrator is closed.';
const String kLeadComposerPlaceholder = 'Message the orchestrator';

/// Only while a task can take a message, so `#` is offered when it works.
const String kLeadComposerPlaceholderTasks = 'Message the orchestrator · # picks a task';
const String kLeadRemoveTaskAria = 'Remove task';
const String kLeadWrongTask = 'Wrong task?';
const String kLeadMakeSeparateTask = 'Make it a separate task';
const String kLeadMakePartOfAnother = 'Make it part of another task';

String leadTargetChip(String task) => '→ $task ×';
String leadPickerRow(String task, String stateWord) => '$task · $stateWord';
String leadCardNote(String time, String preview) =>
    '+ from you · $time · $preview';

// ---- Task card, strip, panel -----------------------------------------------

const String kLeadQueuedSlot = 'Queued · Starts when a slot frees up';
const String kLeadOpenTasksAria = 'Open tasks';
const String kLeadTasksAria = 'Tasks';
const String kLeadNeedsYouPinnedAria = 'Needs you, pinned';
const String kLeadGoalsAria = 'Goals';
const String kLeadMoreAria = 'More';
const String kLeadTaskMenuAria =
    "Task menu: Rename, Move up, Cancel task, Show how it's done";
const String kLeadClosePanelAria = 'Close task panel';
const String kLeadAnswerIt = 'Answer it';
const String kLeadStepInArrow = 'Step in ▸';
const String kLeadAddToTask = 'Add to this task…';
const String kLeadMoreProofSafeguards = 'More ▸ Proof · Safeguards';
const String kLeadMoveUp = 'Move up';
const String kLeadCancelTask = 'Cancel task';
const String kLeadShowHowItsDone = "Show how it's done";

String leadCardTitle(String title, int n, int m) => '$title · $n of $m';
String leadNowLine(String now, String ago) => 'Now: $now · $ago';
String leadNeedsYouCard(String question) => 'Needs you: $question';
String leadDoneCardTitle(int n, int m) => 'Done · $n of $m';
String leadFoldedDone(String title, String? summary) =>
    summary == null || summary.isEmpty
    ? '$title · Done'
    : '$title · Done · $summary';
String leadQueuedStarts(String dependency) =>
    'Queued · Starts when $dependency finishes';

String leadChip(String short, int n, int m) => '$short $n/$m';
String leadChipQueued(String short) => '$short Queued';
String leadChipDone(String short) => '$short Done';
String leadChipNeedsYouTitle(String task) => '$task · needs you';

/// Collapsed strip label. The arrow points where the list goes: down from the
/// phone's top strip, right-then-down on desktop.
String leadStripCollapsed(
  int n,
  int needsYou, {
  required bool phone,
  bool open = false,
  int upNext = 0,
}) {
  final arrow = phone ? (open ? '▴' : '▾') : (open ? '▾' : '▸');
  final tasks = n == 1 ? 'task' : 'tasks';
  final queued = upNext > 0 ? ' · $upNext up next' : '';
  if (needsYou == 0) return '$n $tasks$queued $arrow';
  final verb = needsYou == 1 ? 'needs' : 'need';
  return '$n $tasks · $needsYou $verb you$queued $arrow';
}

String leadDoneToggle(int n, {required bool open}) =>
    '$n done ${open ? '▾' : '▸'}';

String leadDoneStripRow(String task, String time, String? summary) =>
    summary == null || summary.isEmpty
    ? '$task · Done $time ▸'
    : '$task · Done $time · $summary ▸';

String leadWaitsOn(String goalRef) => 'Waits on $goalRef';

// ---- Approval card ---------------------------------------------------------

const String kLeadApproveOnce = 'Approve once';
const String kLeadApprovalDefaultQuestion = 'An agent is asking to go ahead.';
const String kLeadApprovalLeadQuestion = 'The orchestrator is asking to go ahead.';
const String kLeadApprovalWhereLead = 'Runs in the project folder';
const String kLeadBlocksMerge = 'Blocks the merge.';

String leadApprovalHeader(String task, String goalTitle) =>
    'Needs you · $task › $goalTitle';
String leadSince(String time) => 'since $time';
String leadBlocksTask(String task) => 'Blocks $task.';

// ---- Needs-you cards -------------------------------------------------------

const String kLeadStopTask = 'Stop task';

const String kLeadHandToFresh = 'Hand to a fresh agent';
const String kLeadRestart = 'Restart';

String leadWorkerStoppedTitle(String goal) => '$goal stopped unexpectedly';

/// The body split around the command the worker was running, which renders in
/// mono: `lead` + `during` + `tail`.
({String lead, String? during, String tail}) leadWorkerExitParts(
  int? code,
  String? during,
) {
  if (code == null) {
    return (
      lead: 'It stopped unexpectedly.',
      during: null,
      tail: ' Its work is kept.',
    );
  }
  if (during == null || during.isEmpty) {
    return (
      lead: 'It stopped with exit $code.',
      during: null,
      tail: ' Its work is kept.',
    );
  }
  return (
    lead: 'It stopped with exit $code during ',
    during: during,
    tail: '. Its work is kept.',
  );
}

String leadWorkerExitBody(int? code, String? during) {
  final p = leadWorkerExitParts(code, during);
  return '${p.lead}${p.during ?? ''}${p.tail}';
}


const String kLeadNoProofTitle = 'Marked done without proof';
const String kLeadNoProofNote =
    "Mark done anyway closes it without proof. The task's summary will say so.";
const String kLeadMarkDoneAnyway = 'Mark done anyway';
const String kLeadAskForProof = 'Ask for proof';

String leadNoProofBody(String goalRef, String? expects) =>
    expects == null || expects.isEmpty
    ? "The orchestrator says $goalRef is done, but the agent's report doesn't back it up."
    : "The orchestrator says $goalRef is done, but the agent's report doesn't say $expects.";
String leadNoProofStaysOpen(String goalRef) =>
    '${leadGoalRefCap(goalRef)} stays open.';

const String kLeadNeedsYouLead = 'Needs you · the orchestrator';
const String kLeadStoppedTitle = 'The orchestrator stopped';
const String kLeadStoppedNote =
    "Your tasks finish their current step, then wait until it's back.";
const String kLeadSeeWhatsRunning = "See what's running";
const String kLeadRestartLead = 'Restart orchestrator';
const String kLeadCloseLead = 'Close orchestrator';

/// Body for a stopped lead whose `detail.reason` says why it cannot restart;
/// null for a reason this app does not know, so the plain body shows.
String? leadStoppedReasonBody(String? reason, String tool) => switch (reason) {
  'LEAD_VENDOR_UNKNOWN' =>
    "This computer doesn't have the orchestrator's agent ($tool) anymore. Your tasks are kept.",
  'LEAD_NOT_CAPABLE' =>
    "$tool can't be the orchestrator on this computer anymore. Your tasks are kept.",
  _ => null,
};



String leadCleanupHeldTitle(String task) => "Couldn't clean up $task";

// ---- Cancel confirmation ---------------------------------------------------

const String kLeadKeepWorking = 'Keep working';

String leadCancelConfirmTitle(String task) => 'Cancel $task?';

String leadCancelConfirmBody(
  int commits,
  List<String> branches, {
  String? base,
}) {
  final n = commits == 1 ? '1 commit' : '$commits commits';
  final where = branches.length > 1
      ? 'on branches ${leadJoinAnd(branches)}'
      : branches.length == 1
      ? 'on branch ${branches.first}'
      : '';
  final unmerged = base == null ? "aren't merged" : "aren't on $base";
  return where.isEmpty
      ? 'It has $n that $unmerged.'
      : 'It has $n that $unmerged. They stay $where.';
}

// ---- Ledger ----------------------------------------------------------------

const String kLeadLedger = 'Ledger';
const String kLeadProofHeading = 'Proof';
const String kLeadProofCaption = 'what each goal needs to count as done';
const String kLeadLedgerOpen = 'Open ▸';
const String kLeadNeedsReport =
    "needs the agent's findings, quoted from its output";
const String kLeadNeedsPullRequest =
    "needs the pull request's link, quoted from the agent's report";
const String kLeadSafeguardsHeading = 'Safeguards';
const String kLeadSafeguardsCaption = 'only the ones that changed something';
const String kLeadSafeguardSaved = 'A copy was saved first.';
const String kLeadUndoUntilNextCommit = 'Undo · until its next commit';
const String kLeadHowItsDoneIntro =
    'The orchestrator picked these agents. You never need to manage them.';
const String kLeadHowItsDoneHidden =
    "These sessions stay out of your session list. Turn on “Show orchestrator's sessions” in the SESSIONS ▾ menu to list them.";

String leadNeedsReportOf(String expects) =>
    "needs the agent's report to say $expects";
String leadNeedsMerge(String base) =>
    "needs the agent's report to confirm the merge into $base";
String leadRoutineToggle(int n) => '$n routine ▸';
String leadOwnCopy(String branch) => 'its own copy · $branch';

// ---- Done card -------------------------------------------------------------

const String kLeadReview = 'Review';
const String kLeadCloseTask = 'Close task';
const String kLeadReopenGoal = 'Reopen a goal';
const String kLeadUnmergedKept = 'Unmerged work is kept.';
/// Header line of the Done card.
String leadDoneHeader(String task) => '$task is done.';

String leadDoneOnBranch(String branch) => 'The work is on $branch';
/// "The work is on {branch} · {area} · {area}"; either half may be absent.
String leadDoneWhere(String? branch, List<String> areas) => [
  if (branch != null) leadDoneOnBranch(branch),
  ...areas,
].join(' · ');

/// What closing the task cleans up, from `close_preview`.
String leadClosePreviewLine(int removable) => switch (removable) {
  <= 0 => kLeadUnmergedKept,
  1 => 'Cleans up 1 copy. $kLeadUnmergedKept',
  _ => 'Cleans up $removable copies. $kLeadUnmergedKept',
};

// ---- Developer setting -----------------------------------------------------

const String kLeadRawTranscriptTitle = "Show the orchestrator's raw transcript";
const String kLeadRawTranscriptCaption =
    'For diagnosing the orchestrator. Shows the messages and tool calls its chat normally hides.';

// ---- Helpers ---------------------------------------------------------------

/// 'A' / 'A and B' / 'A, B and C'.
String leadJoinAnd(List<String> items) => switch (items.length) {
  0 => '',
  1 => items.first,
  2 => '${items[0]} and ${items[1]}',
  _ => '${items.sublist(0, items.length - 1).join(', ')} and ${items.last}',
};

/// [ref] with its first character upper-cased, for the start of a sentence.
String leadGoalRefCap(String ref) =>
    ref.isEmpty ? ref : '${ref[0].toUpperCase()}${ref.substring(1)}';

/// [s] cut to [max] characters with "…" appended when it was cut.
String leadCut(String s, int max) =>
    s.length <= max ? s : '${s.substring(0, max)}…';

// ---- Task panel and ledger -------------------------------------------------

const String kLeadClosePanelAriaPhone = "Close, back to the orchestrator's chat";
const String kLeadTaskMenuAriaPhone =
    "Task menu: rename, move up, cancel task, show how it's done";
const String kLeadAddToTaskAria = 'Add to this task';
const String kLeadOpenTheDiff = 'Open the diff';
const String kLeadMoreExpanded = 'More ▾';
const String kLeadUndo = 'Undo';
const String kLeadUntilNextCommit = '· until its next commit';

String leadTaskAria(String title) => 'Task: $title';
String leadPanelStatus(String word, int n, int m) => '$word · $n of $m';
String leadPanelDoneStatus(int n, int m, String? time) =>
    time == null ? 'Done · $n of $m' : 'Done · $n of $m · $time';
String leadPanelApprovalLine(String? goal, String question) =>
    goal == null ? question : '$goal · $question';
String leadProofNeedsLine(String title, String needs) => '$title · $needs';
String leadSafeguardLine(String time, String? goal, String description) =>
    goal == null || goal.isEmpty
    ? '$time · $description'
    : '$time · $goal · $description';

// ---- Leads screen ----------------------------------------------------------

const String kLeadsNav = 'Orchestrators';
const String kLeadsHeading = 'Orchestrators';
const String kLeadsSub =
    'One orchestrator per project. It turns what you ask into tasks, hands them to agents and checks what they report.';
const String kLeadsColProject = 'Project';
const String kLeadsColLead = 'Orchestrator';
const String kLeadsColTasks = 'Tasks';
const String kLeadsNoLead = 'No orchestrator';
const String kLeadsOpen = 'Open';
String leadsStartWith(String tool) => 'Start with $tool';
const String kLeadsChooseTool = 'Choose the orchestrator tool';
String leadsLeadCell(String state, String? tool) =>
    tool == null || tool.isEmpty ? state : '$state · $tool';
String leadsTasksCell(int tasks, int needsYou) =>
    needsYou == 0 ? '$tasks' : '$tasks · $needsYou waiting on you';
const String kLeadsNoProjects = 'No projects on this machine yet.';
const String kLeadsMachineOffline = 'Connect this machine to see its orchestrators.';
const String kLeadsMachineUnsupported =
    "This machine's Antgrid can't run an orchestrator. Update it to use orchestrators.";
const String kLeadsNoMachine = 'Connect a machine to start an orchestrator.';
const String kLeadStateStopped = 'Stopped';
const String kLeadPickerGroupCan = 'Orchestrator runs on';
const String kLeadPickerGroupCannot = "Can't be the orchestrator";
const String kLeadUnavailableNotYet =
    'Not available as the orchestrator yet. The orchestrator can still use it for the work.';
const String kLeadUnavailableNoReadOnly =
    "Can't be the orchestrator: its read-only setup couldn't be confirmed. The orchestrator can still use it for the work.";

// ---- A new Lead's chat -----------------------------------------------------

const String kLeadReadyHeading = 'The orchestrator is ready';
const String kLeadReadyBody =
    'Tell it what you want done. It drafts tasks with goals for you to confirm, and nothing starts until you do.';
const String kLeadSuggestionLeft = "What's left to do here?";
const String kLeadSuggestionIssues = 'Suggest tasks from the open issues';
const String kLeadConcurrencyField = 'Agents at once';

// ---- Switching the Lead's tool ---------------------------------------------

const String kLeadSwitchGroup = 'Switch the orchestrator to';
String leadSwitchItem(String tool) => '$tool…';
String leadSwitchTitle(String tool) => 'Switch this orchestrator to $tool?';
String leadSwitchBody(String tool) =>
    '$tool continues in a new chat; this one moves to past chats.';
const String kLeadSwitchLosesPermission =
    'The permission request it is waiting on is dropped.';
String leadSwitchConfirm(String tool) => 'Switch to $tool';
const String kLeadSwitchCancel = 'Cancel';
String leadSwitchedFrom(String tool) => 'Took over from $tool';
const String kLeadEarlierConversation = 'Earlier conversation';

// ---- Sidebar ---------------------------------------------------------------

String leadNeedsYouTaskRow(String task, String question) => '$task · $question';
String leadNeedsYouLeadRow(String project, String question) =>
    '$project orchestrator · $question';
const String kLeadSectionLabel = 'Orchestrators';
String leadRowTasks(int n) => n == 1 ? '1 task' : '$n tasks';
String leadRowDone(int n) => n == 1 ? 'Done · 1 task' : 'Done · $n tasks';
String _leadDrafts(int n) => n == 1 ? '1 draft' : '$n drafts';

/// The sidebar row's count: tasks (or Done) and the drafts waiting on the user.
String leadRowCount({
  required int tasks,
  required int drafts,
  required bool finished,
}) {
  final taskText = finished ? leadRowDone(tasks) : leadRowTasks(tasks);
  if (drafts == 0) return taskText;
  if (tasks == 0) return _leadDrafts(drafts);
  return '$taskText · ${_leadDrafts(drafts)}';
}
const String kLeadRowNeedsYouTitle = 'A task needs you';
const String kLeadMenuOpen = 'Open orchestrator';
const String kLeadMenuPause = 'Pause the orchestrator';
const String kLeadMenuResume = 'Resume the orchestrator';
const String kLeadMenuClose = 'Close orchestrator';
String leadCloseTitle(String project) =>
    project.isEmpty ? 'Close this orchestrator?' : 'Close the $project orchestrator?';
const String kLeadCloseBody = 'Stops its agents and keeps their work.';
const String kLeadCloseKeep = 'Keep it';
const String kLeadCloseConfirm = 'Close orchestrator';
String leadKept(String task, List<String> branches) =>
    'Kept: $task on ${leadJoinAnd(branches)}';
const String kLeadKeptNothing = 'Nothing unmerged was left.';
const String kLeadGroupByDate = 'By date';
const String kLeadGroupByProject = 'By project';
const String kLeadShowSessions = "Show orchestrator's sessions";
String leadForTask(String task) => '· for $task';
// The task title is known only while the project is warm.
const String kLeadForTaskUnknown = '· for an orchestrator task';
const String kLeadProjectMenuNewSession = 'New session';
const String kLeadProjectMenuOpenLead = 'Open orchestrator';
const String kLeadProjectMenuReveal = 'Reveal in folder';
const String kLeadRowLeadLabel = 'Orchestrator';

// ---- Pause menu ------------------------------------------------------------

const String kLeadPauseMenu = 'Pause';
const String kLeadPauseMenuTitle = 'Pause the orchestrator, or stop all work';
const String kLeadPauseMenuPhoneLabel =
    'Pause menu: pause the orchestrator or stop all work';
const String kLeadStopAll = 'Stop all work';

// ---- Step in ---------------------------------------------------------------

const String kLeadBreadcrumbSeparator = ' › ';
String leadBreadcrumbProject(String project) => '$project orchestrator';
String leadStepInOwnCopy(String tool) => '$tool · its own copy';
String leadInControl(String goal) =>
    "You're in control of $goal · The orchestrator waits until you return.";
const String kLeadReturn = 'Return to orchestrator';
const String kLeadStepIn = 'Step in';
String leadStepInPlaceholder(String tool) => 'Message $tool in this copy';
String leadStepInFolderPlaceholder(String tool) =>
    'Message $tool in your project folder';

// ---- Worker questions ------------------------------------------------------

const String kLeadQuestionTitle = 'The agent asks';
const String kLeadQuestionRowTitle = 'Question from the agent';
const String kLeadQuestionSend = 'Send';
const String kLeadQuestionOtherHint = 'Or answer in your own words';
const String kLeadQuestionAnswerHint = 'Your answer';
const String kLeadQuestionPickAny = 'Pick any that apply';
String kLeadQuestionMore(int n) => n == 1
    ? 'And 1 more option in its terminal.'
    : 'And $n more options in its terminal.';
const String kLeadQuestionPickOption =
    'Pick that option instead of typing its number.';
const String kLeadStateWaitingForYou = 'Waiting for your answer';
const String kLeadPlainQuestionTitle = 'The agent needs your choice';
const String kLeadPlainQuestionRowTitle = 'A choice for you';
String leadRecommendedLabel(String label) => '$label (recommended)';
const String kLeadSeeAgentsQuestion = "See the agent's question";
const String kLeadHideAgentsQuestion = "Hide the agent's question";
const String kLeadStateLeadReadingQuestion =
    'The agent asked a question · the orchestrator is reading it';
const String kLeadAnswerItYourself = 'Answer it yourself';
const String kLeadSeeQuestion = 'See question';
const String kLeadQuestionWentToYou =
    "The orchestrator did not answer, so this is the agent's question as asked.";
String _possessive(String name) =>
    name.endsWith('s') ? "$name'" : "$name's";
String leadAnsweredLine(String task, String summary, String basis) =>
    'Answered ${_possessive(task)} agent: $summary ($basis)';
String leadAnsweredItsCall(String task) =>
    'Answered ${_possessive(task)} agent: its call, within your decisions';
String leadBasisYourWords(String t) => 'your words $t';
String leadBasisGoal(String g) => 'goal: $g';
String leadBasisDecision(String t) => 'your decision $t';

// ---- Worker failed ---------------------------------------------------------

String leadWorkerFailedTitle(String agent, String? reason) => reason == 'sign_in'
    ? "$agent can't sign in"
    : '$agent keeps failing';
String leadWorkerFailedBody(String agent, String? reason) => reason == 'sign_in'
    ? 'Its last two turns failed to sign in. Sign in to $agent on your computer, then press Retry.'
    : 'Its last two turns ended with an error. Open its terminal to see more, then press Retry.';
String leadWorkerFailedNote(String? reason) => reason == 'sign_in'
    ? 'The orchestrator sends it nothing until you press Retry.'
    : 'The orchestrator may try again or hand the task to a fresh agent.';
const String kLeadAnAgent = 'The agent';

// ---- Base branch -----------------------------------------------------------

const String kLeadLandsOnPrefix = 'Lands on ';
const String kLeadWorksFromPrefix = 'Works from ';
const String kLeadChangeBase = 'Change';
const String kLeadLandsOnLabel = 'Lands on';
const String kLeadWorksFromLabel = 'Works from';
const String kLeadNoBaseReportOnly = 'Works from the checked-out commit';
const String kLeadBaseRequired = 'Pick the branch this task merges into.';
const String kLeadBaseGone = 'That branch no longer exists. Pick another one.';
const String kLeadBranchesUnavailable = "Couldn't read the branches.";
const String kLeadNoBranches = 'No branches';
String leadAgentBranchLabel(String branch, String taskTitle) =>
    '$branch · $taskTitle';

// ---- Step in ---------------------------------------------------------------

const String kLeadWaitsForYou = 'The orchestrator now waits for you';

// ---- Decisions -------------------------------------------------------------

String leadDecisionNotedTask(String task, String text) =>
    'Noted for $task: $text';
String leadDecisionNotedProject(String t) => 'Noted for every task: $t';
String leadDecisionNotedUnused(String t) => 'Noted: $t';
String leadDecisionReplaced(String o, String n) => 'Replaced: $o → $n';
const String kLeadDecisionUndo = 'Undo';
const String kLeadDecisionMakeProject = 'For every task';
const String kLeadDecisionPickTask = 'Only for a task…';
const String kLeadDecisionMoveToTask = 'Move to a task…';
const String kLeadDecisionUndoneTag = 'Undone';
const String kLeadDecisionRemovedTag = 'Removed';
const String kLeadDecisionReplacedTag = 'Replaced';
String leadDecisionReplacedBy(String t) => 'Replaced by: $t';
String leadDecisionWhy(String q) => 'Why: “$q”';
/// The task panel's one decisions link: "Decisions · 1 here, 2 from the
/// project ▸".
String leadDecisionsLink({
  required int here,
  required int project,
  required bool open,
}) {
  final parts = [
    if (here > 0) '$here here',
    if (project > 0) '$project from the project',
  ];
  final counts = parts.isEmpty ? '' : ' · ${parts.join(', ')}';
  return 'Decisions$counts ${open ? '▾' : '▸'}';
}
const String kLeadDecisionsAria = 'Decisions for this task';
String leadDecisionsEarlier(int n) => 'Earlier · $n';
String leadDecisionsFromProject(int n) => 'From the project · $n';
const String kLeadDecisionsOnDraft = 'Decisions';
String leadDecisionsCount(int n) => n == 1 ? '1 decision' : '$n decisions';
String leadProjectDecisionsTitle(int n) => 'Project decisions · $n';
const String kLeadProjectDecisionsEmpty =
    'None yet. Tell the orchestrator what should hold for every task.';
String leadUnusedDecisionsTitle(int n) => 'Not on a task yet · $n';
const String kLeadDecisionsTitle = 'Decisions';
const String kLeadCloseDecisionsAria = 'Close decisions';

/// The task strip's way into the Decisions panel; the count is the live
/// decisions the panel lists.
String leadDecisionsRow(int n, {bool open = false}) =>
    '${n == 0 ? 'Decisions' : 'Decisions · $n'} ${open ? '▾' : '▸'}';
const String kLeadDecisionMenuAria = 'Decision options';
const String kLeadDecisionGone = 'That decision is no longer there.';

// ---- Triage and lead questions ---------------------------------------------

const String kLeadTriageDiscussion = 'Discussion';
String leadTriageDiscussionOn(String s) => 'Discussion · $s';
String leadTriageMoreFor(String s) => 'More for $s';
String leadTriageMoreForSent(String s) => 'More for $s · sent to its agent';
String leadTriageNewGoalOn(String s) => 'New goal on $s';
const String kLeadTriageNewTask = 'New task';
String leadTriageNewTasks(int n) => 'New tasks · $n';
const String kLeadTriageAsking = 'Asking you';
const String kLeadNotThis = 'Not this';
const String kLeadMakeThisATask = 'Make this a task';
String leadAddThisTo(String s) => 'Add this to $s';
String leadAssumed(String t) => 'Assumed: $t';
const String kLeadNotThisDone = 'You said not this · the orchestrator will re-read it';
const String kLeadAskTitle = 'The orchestrator asks';
const String kLeadAskRowTitle = 'Question from the orchestrator';
String leadQuestionOfN(int i, int n) => 'Question $i of $n';
const String kLeadAskSend = 'Send answers';
const String kLeadAskNote =
    'Your answer counts as your own words. Only the work that depends on it waits.';
String leadAnswerTo(String q) => 'Answer to: $q';
String leadReplacedBy(String t) => 'Replaced by $t';

// ---- To-do ---------------------------------------------------------------

String leadUpNextToggle(int n, {required bool open}) =>
    '$n up next ${open ? '▾' : '▸'}';
const String kLeadTodosTitle = 'To-do';

/// Null with no [file]: the section headings already carry the counts. The
/// phone also drops the import time.
String? leadTodosSub({String? file, String? time, bool phone = false}) {
  if (file == null || file.isEmpty) return null;
  if (phone || time == null) return 'From $file';
  return 'From $file, imported $time';
}

const String kLeadCloseTodosAria = 'Close to-do list';
const String kLeadKeepGoing = 'Keep going';
const String kLeadKeepGoingHelp =
    'Start confirmed items in order. Stops when something needs you.';
const String kLeadKeepGoingHelpPhone = 'Start confirmed items in order';
const String kLeadKeepGoingWaits = 'Keep going waits for you';
String leadTodosRunning(int n) => 'Running · $n';
String leadRunningPhone(String now) => 'Running · $now';
const String kLeadOpenArrow = 'Open ▸';
String leadUpNextHeading(int n) => 'Up next · $n';
const String kLeadSourceAgentFound = 'Agent found';
const String kLeadSourceLeadSuggested = 'Orchestrator suggested';
const String kLeadSourceNeedsOk = 'Needs your OK';
String leadAfterTask(String t) => 'After $t';
String leadFoundIn(String t) => 'Found in $t';
String leadNeedsOkReason(String r) => 'Needs your OK · $r';
const String kLeadAgentFoundReady = 'Agent found · ready';
const String kLeadOk = 'OK';
const String kLeadKeepAsIs = 'Keep as it was';
String leadMoreFor(String t) => 'More for $t';
const String kLeadMoveToTop = 'Move to top';
const String kLeadMoveDown = 'Move down';
const String kLeadDrop = 'Drop';
String leadSuggestsHeading(int n) => 'Orchestrator suggests · $n';
String leadSuggestsCollapsed(int n) => 'Orchestrator suggests · $n ▸';
const String kLeadAdd = 'Add';
const String kLeadDismiss = 'Dismiss';
String leadDroppedToggle(int n, {required bool open}) =>
    'Dropped · $n ${open ? '▾' : '▸'}';
String leadDroppedRow(
  String title,
  String time, {
  bool byYou = true,
  String? reason,
  String? leadReason,
}) {
  final base = byYou ? '$title · dropped by you, $time' : '$title · dropped, $time';
  final withReason = reason == null || reason.isEmpty
      ? base
      : '$base · $reason';
  return leadReason == null || leadReason.isEmpty
      ? withReason
      : "$withReason · Orchestrator's suggestion: $leadReason";
}

String leadLeftOutAtImport(String text, String why) =>
    '$text · left out at import, $why';

// ---- Plan card -------------------------------------------------------------

String leadPlanHeading(String? file) =>
    file == null || file.isEmpty ? 'To-do' : 'To-do from $file';
String leadPlanGoal(String q) => 'Goal: “$q”';
String leadLeftOut(int n) => 'Left out · $n';
String leadLeftOutRow(String t, String w) => '“$t” · $w';
String leadPlanQuestions(int n, String task) =>
    n == 1 ? 'One question · $task' : '$n questions';
const String kLeadPlanOkNote =
    "Your OK covers these items, goals and order exactly as shown. If I later change a goal, I'll ask again.";
String leadPlanOkButton(String first) => 'OK, start $first';
const String kLeadPlanChangeHint = 'To change something, reply in the chat.';
String leadPlanConfirmedHeading(String? file, int n) =>
    file == null || file.isEmpty
    ? 'To-do · $n items'
    : 'To-do from $file · $n items';
String leadPlanConfirmed(String time, int q) =>
    'You confirmed it at $time · $q ${q == 1 ? 'question' : 'questions'} answered';
const String kLeadOpenTodos = 'Open to-do list ▸';
String leadPlanNewBranchNote(int item, String name, String from) =>
    'Item #$item is worked on a new branch, $name, made from $from when its agent starts.';

// ---- To-do changes card --------------------------------------------------

String leadTodosChanges(int n) => 'To-do changes · $n';
String leadTodosChangesSub(String task) =>
    'What finishing $task changed, and why.';
const String kLeadChangeReady = 'Ready';
const String kLeadChangeMovedUp = 'Moved up';
const String kLeadChangeLeadSuggests = 'Orchestrator suggests';
const String kLeadChangeStarted = 'Started';
String leadMovedRow(String t, int n) => '$t · now #$n';
const String kLeadNextUp = 'Next up';
String leadNextUpReason(String? dep, String time) => dep == null
    ? 'Ready now. You confirmed it at $time.'
    : 'Ready now: $dep was the only thing it waited on. You confirmed it at $time.';
String leadStartItem(String t) => 'Start $t';
String leadStartedItem(String t) => 'Started $t';
const String kLeadNotNow = 'Not now';
const String kLeadDontAsk = "Don't ask each time?";
const String kLeadTurnOnKeepGoing = 'Turn on keep going ▸';

// ---- New branches and pull requests ---------------------------------------

const String kLeadLandsOnNewPrefix = 'Works on new branch ';
const String kLeadFromSep = ' · from ';
const String kLeadOpenPr = 'Open pull request';

// ---- Lead unavailable ------------------------------------------------------

String leadWakeLine(String at) => 'Orchestrator checks back at $at';
String leadUnavailableTitle(String? resetsAt) =>
    resetsAt == null || resetsAt.isEmpty
    ? 'Orchestrator unavailable'
    : 'Orchestrator unavailable · resets $resetsAt';
const String kLeadCantSignInTitle = "The orchestrator can't sign in";
const String kLeadKeepsFailingTitle = 'The orchestrator keeps failing';
const String kLeadUnavailableBody =
    "Agents' reports wait for it until you wake it.";
String leadUnavailableBackAt(String at) =>
    "Back on its own at $at, or wake it now. Agents' reports wait for it.";
String leadSignInBody(String tool) =>
    'Sign in to $tool on this computer, then wake the orchestrator.';
const String kLeadWakeLead = 'Wake the orchestrator';
const String kLeadWaking = 'Waking the orchestrator…';

// ---- Worker permission mode ------------------------------------------------

const String kLeadWorkerModeField = 'Workers';
const String kLeadWorkerModeAuto = 'Auto';
const String kLeadWorkerModeDefault = 'Default';
const String kLeadWorkerModeFull = 'Full (YOLO)';
const String kLeadWorkerModeAutoHelp =
    'The agent decides what needs asking: Claude\'s auto mode, Codex\'s own reviewer';
const String kLeadWorkerModeDefaultHelp =
    'The agent\'s normal behaviour: Claude asks before edits and commands, Codex before leaving its sandbox. Each request appears here for you to answer';
const String kLeadWorkerModeFullHelp = 'The agent never asks';

String leadWorkerModeTrigger(String mode) => '$kLeadWorkerModeField: $mode';
String leadAtOnce(int n) => '$n at once';

String leadWorkerModeLabel(LeadWorkerMode m) => switch (m) {
  LeadWorkerMode.auto => kLeadWorkerModeAuto,
  LeadWorkerMode.standard => kLeadWorkerModeDefault,
  LeadWorkerMode.full => kLeadWorkerModeFull,
};

String leadWorkerModeHelp(LeadWorkerMode m) => switch (m) {
  LeadWorkerMode.auto => kLeadWorkerModeAutoHelp,
  LeadWorkerMode.standard => kLeadWorkerModeDefaultHelp,
  LeadWorkerMode.full => kLeadWorkerModeFullHelp,
};

// ---- First run -------------------------------------------------------------


// ---- Evidence files ----------------------------------------------------------

const String kLeadEvidenceRequired =
    'This goal needs a file that shows it is done. Ask the agent to name one in its report.';
const String kLeadEvidenceNotInReport =
    "That file isn't named in the agent's report.";
const String kLeadEvidenceNotAllowed =
    "That kind of file can't be kept as evidence.";
const String kLeadEvidenceNotFound = "That file isn't kept any more.";
const String kLeadEvidenceTooLarge =
    'That file is too large to keep. Ask the agent for a smaller one.';
const String kLeadNeedsFile = 'Needs a file';

/// "{name} · {size}" for a kept file under a done goal.
String leadEvidenceRow(LeadEvidenceModel e) =>
    '${e.name} · ${formatBytes(e.bytes, binary: true)}';

String leadEvidenceCount(int n) => n == 1 ? '1 file' : '$n files';
const String kLeadEvidenceHeading = 'Evidence';
const String kLeadEvidenceLoading = 'Opening the file…';

// ---- Tasks in the project folder ---------------------------------------------

/// The draft card's line in place of the base branch and its picker.
const String kLeadNoBranchDraft =
    'Works in your project folder · sees your uncommitted changes · changes nothing';
const String kLeadNoBranchTag = 'Project folder';
const String kLeadNoBranchApproval = 'In your project folder';
const String kLeadNoBranchStepIn = 'Working in your project folder';
const String kLeadNoBranchTask =
    "A task in your project folder can't change code, take a branch or end in a merge or pull request.";

// ---- Tracker to-dos ----------------------------------------------------------

/// The plan heading for where a plan was read from: a file or a tracker is
/// named, chat is not.
String? leadPlanSourceName(LeadPlanHeaderModel plan) =>
    switch (plan.sourceKind) {
      LeadPlanSourceKind.file || LeadPlanSourceKind.tracker =>
        plan.sourceLabel.isEmpty ? null : plan.sourceLabel,
      LeadPlanSourceKind.chat || LeadPlanSourceKind.unknown => null,
    };

const String kLeadFromTracker = 'from tracker';
const String kLeadOpenIssue = 'Open the issue';
const String kLeadOpenIssueAria = 'Open the issue in your browser';

/// What a link row reads: the tracker's own label, else the address's host.
String leadTodoLinkText(LeadTodoLink link) {
  final label = link.label?.trim();
  if (label != null && label.isNotEmpty) return label;
  return Uri.tryParse(link.url)?.host ?? link.url;
}

// ---- Held tasks ----------------------------------------------------------------

/// The longest "waiting on" reason the bridge keeps.
const int kLeadWaitingOnMax = 120;
const String kLeadWaitingOnHint = 'Waiting on…';
const String kLeadWaitingOnOptional = 'Waiting on (optional)';
String leadWaitingOnLine(String reason) => 'Waiting on: $reason';

/// What pausing a task does, in the code's own terms: the agent is not stopped,
/// the task gives up its place (a queued task can take it), its check-back
/// stays, and the lead's messages to its agent wait.
const String kLeadPauseTaskHelp =
    "Its agent finishes what it is doing; the orchestrator's messages to it wait until you resume. A queued task can take its place.";

// ---- Wake ------------------------------------------------------------------------

const String kLeadCancelWake = 'Cancel';
const String kLeadCancelWakeAria = "Cancel the orchestrator's check-back";

// ---- Notifications ---------------------------------------------------------------

const String kLeadNotifyMe = 'Notify me';
const String kLeadNotifyDone = 'When a task is done';
const String kLeadNotifyAgentExit = 'When an agent exits';
const String kLeadNotifyAlwaysNote =
    'Approvals and questions always notify you.';

// ---- Pause and stop, as the bridge does them -----------------------------------

const String kLeadPauseLeadHelp =
    "Agents keep working. Until you resume, no new task starts and the orchestrator's messages to agents wait; questions it was holding come to you.";
const String kLeadStopAllHelp =
    'Stops every agent now and pauses the orchestrator. Their tasks are paused and keep their check-backs.';

// ---- How the lead reports ----------------------------------------------------------

String leadReportingDecisionsTitle(int n) => 'How the orchestrator reports to you · $n';
const String kLeadReportingDecisionsEmpty =
    'None yet. Tell the orchestrator what you do and don\'t want to hear about.';
String leadDecisionNotedLead(String t) => 'Noted for how I report: $t';
const String kLeadDecisionLeadScopeTag = 'How the orchestrator reports';

// ---- Waiting on you ------------------------------------------------------------------

String leadWaitingOnYouTitle(int n) => 'Waiting on you · $n';
const String kLeadWaitingOnYouAria = 'Cards waiting on you';

/// A group's heading: the task's title, or the lead for its own cards.
String leadOpenGroupTitle(LeadOpenCardGroup g) =>
    g.taskId == null ? 'The orchestrator' : (g.title.isEmpty ? 'A task' : g.title);

/// What the card says, in its own words when it has them.
String leadOpenCardPrompt(LeadOpenCard c) {
  final own = c.prompt;
  if (own != null) return own;
  return switch (c.needsYouKind) {
    LeadNeedsYouKind.approval => 'An agent wants to run a command.',
    LeadNeedsYouKind.workerQuestion => 'An agent has a question.',
    LeadNeedsYouKind.leadQuestion => 'The orchestrator has a question.',
    LeadNeedsYouKind.workerExited => 'An agent stopped unexpectedly.',
    LeadNeedsYouKind.noProof => 'A goal was marked done without proof.',
    LeadNeedsYouKind.leadStopped => 'The orchestrator stopped.',
    LeadNeedsYouKind.cancelConfirm => 'A cancel is waiting for your OK.',
    LeadNeedsYouKind.cleanupHeld => "A cleanup couldn't finish.",
    LeadNeedsYouKind.workerFailed => 'An agent keeps failing.',
    LeadNeedsYouKind.leadUnavailable => 'The orchestrator is unavailable.',
    _ => c.kind == LeadOpenCardKind.approval
        ? 'An agent wants to run a command.'
        : 'This needs your decision.',
  };
}

/// One line on what the card holds up.
String leadOpenCardHolds(LeadOpenCard c) {
  return switch (c.holds) {
    LeadHolds.goal => 'Holds up the goal “${c.goalTitle}”',
    LeadHolds.task => 'Holds up this task',
    // An open question never stops the Lead; its own permission request or a stop does.
    LeadHolds.lead => c.needsYouKind == LeadNeedsYouKind.leadQuestion
        ? 'Only the work that depends on it waits'
        : 'Holds up the orchestrator',
  };
}
