// Every user-facing Lead string. Canvas wording is verbatim; change it only
// with the design canvas. The app never shows a bridge error `message`: codes map here.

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
const String kLeadChatBeingRemoved = 'That lead chat is being removed.';
const String kLeadStepInOnComputer = 'Step in on your computer.';
const String kLeadStoreWriteFailing = "Couldn't save the lead's tasks. Retrying.";
const String kLeadTaskBusy =
    'Antgrid is still working on this task. Try again in a moment.';
const String kLeadDisabled = 'The lead is turned off on this computer.';
const String kLeadTaskFull =
    'This task has too much to go on. Start a new task for the rest.';
const String kLeadNothingToMerge = 'This work is already on the base branch.';
const String kLeadRequestRefused = "The lead couldn't do that.";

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
  'UNKNOWN_QUESTION' ||
  'UNKNOWN_LANDING' => kLeadGone,
  'TASK_NOT_DRAFT' => kLeadTaskAlreadyStarted,
  'TASK_FINISHED' || 'GOAL_FINISHED' => kLeadAlreadyFinished,
  'TASK_NOT_ACTIVE' => kLeadTaskNotRunning,
  'LEAD_NOT_OPEN' => kLeadNotRunning,
  'NOTHING_TO_MERGE' => kLeadNothingToMerge,
  'APPROVE_ONCE_ONLY' => kLeadApproveOnceOnly,
  'LEAD_STORE_UNREADABLE' => kLeadStoreUnreadable,
  'ANSWER_IS_OPTION_NUMBER' => kLeadQuestionPickOption,
  'BASE_NOT_FOUND' => kLeadBaseGone,
  'BASE_REQUIRED' => kLeadBaseRequired,
  'UNKNOWN_DECISION' => kLeadDecisionGone,
  'PLAN_NOT_WAITING' => 'That plan changed. Look at the newest one.',
  'PLAN_QUESTION_OPEN' => 'Answer the question first.',
  'BACKLOG_FULL' => 'The backlog is full. Drop some items first.',
  'NEEDS_OK' => 'Review the change first.',
  'DRAFT_CHANGED' => 'This changed since you looked. Review it again.',
  'BRANCH_EXISTS' =>
    'A branch with that name already exists. Pick it under Change, or ask for another name.',
  'BRANCH_NAME_INVALID' => "Git can't use that branch name. Ask for another.",
  'NO_REMOTE' => 'This project has no remote to push to.',
  'LANDING_MOVED' =>
    'That branch was changed outside Antgrid. Check it before opening a pull request.',
  'LANDING_NOT_READY' => 'Work is still landing on that branch.',
  'LANDING_PUBLISHED' => 'That branch already has a pull request.',
  _ => kLeadRequestRefused,
};

const String kLeadGone = "That's no longer there.";
const String kLeadTaskAlreadyStarted = 'That task has already started.';
const String kLeadAlreadyFinished = "That's already finished.";
const String kLeadTaskNotRunning = "That task isn't running.";
const String kLeadNotRunning = "The lead isn't running.";
const String kLeadApproveOnceOnly = 'This one can only be approved once.';
const String kLeadStoreUnreadable = "The lead's data couldn't be read.";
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
const String kLeadReply = 'Reply';
const String kLeadPause = 'Pause';
const String kLeadResume = 'Resume';
const String kLeadDeny = 'Deny';
const String kLeadOpenItsTerminal = 'Open its terminal';

// ---- Confirm ---------------------------------------------------------------

const String kLeadConfirmIntro =
    "Here's how I read it. Nothing runs until you press Start.";
const String kLeadConfirmGoalsHeading =
    'What you asked for · the task is done when each goal has proof';
const String kLeadAddGoal = '+ Add a goal';
const String kLeadAddGoalAria = 'Add a goal';

/// "Edit goal {i}" for the inline goal field's accessible name.
String leadEditGoalAria(int i) => 'Edit goal $i';
const String kLeadAllowedCommandsHeading =
    'Commands allowed without asking · from your words';
const String kLeadConfirmReplyHint = 'Or reply to change anything';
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

const String kLeadClosedChat = 'This lead is closed. Its chat stays readable.';
const String kLeadComposerPlaceholderDesktop =
    'Message the lead · type # to pick a task';
const String kLeadComposerPlaceholderPhone = 'Message the lead';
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

String leadFirstWordsQuote(String firstWords) => '“$firstWords…”';
String leadWaitsOn(String goalRef) => 'Waits on $goalRef';
String leadAddedFromWords(String time, {String? after}) => after == null
    ? 'Added $time from your words'
    : 'Added $time from your words · after $after';

// ---- Approval card ---------------------------------------------------------

const String kLeadApproveTitle = 'Approve once · Approve for this task';
const String kLeadApproveOptionsAria = 'Approve options';
const String kLeadApprovePhoneAria = 'Approve: once, or for this task';
const String kLeadApproveMenu = 'Approve ▾';
const String kLeadApproveOnce = 'Approve once';
const String kLeadApproveForTask = 'Approve for this task';
const String kLeadApprovalDefaultQuestion = 'An agent wants to run a command.';
const String kLeadFirstApprovalLine =
    "It wants to run a command you haven't allowed.";
const String kLeadApprovalWhere = "Runs in this task's own copy";
const String kLeadBlocksMerge = 'Blocks the merge.';
const String kLeadApprovalLock =
    "Only these buttons approve it. A chat message can't.";

String leadApprovalHeader(String task, String goalTitle) =>
    'Needs you · $task › $goalTitle';
String leadSince(String time) => 'since $time';
String leadApprovalWhereTouches(String touches) =>
    "Runs in this task's own copy · $touches";
String leadBlocksText(String text) => 'Blocks $text.';
String leadBlocksTask(String task) => 'Blocks $task.';

// ---- Needs-you cards -------------------------------------------------------

const String kLeadStuckTitle = 'Stuck a second time';
const String kLeadStuckBody =
    'The lead changed course and the task still made no progress, so it stopped and is asking you.';
const String kLeadStuckHintLabel =
    "The lead's suggested hint (edit before sending)";
const String kLeadStepInButton = 'Step in';
const String kLeadStopTask = 'Stop task';
const String kLeadSendHint = 'Send hint';
const String kLeadDropGoal = 'Drop this goal';

String leadStuckBlocks(List<String> goalRefs) =>
    'Blocks ${leadJoinAnd(goalRefs)}. Your other tasks keep working.';

const String kLeadRunawayTitle = 'The lead was paused';
const String kLeadRunawayAria = 'The lead paused itself';
const String kLeadSeeMessages = 'See messages';
const String kLeadLetItContinue = 'Let it continue';

String leadRunawayBody(int count, String task) =>
    'I paused the lead: $count messages in 2 minutes on $task. That looks like a loop.';
String leadRunawayWaits(String task) =>
    '$task finishes its current step, then waits. Your other tasks keep working.';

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

String leadBlocksTaskOthers(String task) =>
    'Blocks $task. Your other tasks keep working.';

const String kLeadNoProofTitle = 'Marked done without proof';
const String kLeadNoProofNote =
    "Mark done anyway closes it without proof. The task's summary will say so.";
const String kLeadMarkDoneAnyway = 'Mark done anyway';
const String kLeadAskForProof = 'Ask for proof';

String leadNoProofBody(String goalRef, String sha7) =>
    "The lead says $goalRef is done, but there's no test result since its last commit ($sha7).";
String leadNoProofStaysOpen(String goalRef, {required bool hasMerge}) =>
    hasMerge
    ? '${leadGoalRefCap(goalRef)} stays open, and the merge waits for it.'
    : '${leadGoalRefCap(goalRef)} stays open.';

const String kLeadNeedsYouLead = 'Needs you · the lead';
const String kLeadStoppedTitle = 'The lead stopped';
const String kLeadStoppedBody =
    "The lead's agent exited. Your tasks, goals and approvals are kept.";
const String kLeadStoppedNote =
    'Your tasks finish their current step, then wait. Nothing new starts until the lead is back.';
const String kLeadSeeWhatsRunning = "See what's running";
const String kLeadRestartLead = 'Restart lead';
const String kLeadCloseLead = 'Close lead';

/// Body for a stopped lead whose `detail.reason` says why it cannot restart;
/// null for a reason this app does not know, so the plain body shows.
String? leadStoppedReasonBody(String? reason, String tool) => switch (reason) {
  'LEAD_VENDOR_UNKNOWN' =>
    "This computer doesn't have the lead's agent ($tool) anymore. Your tasks are kept.",
  'LEAD_NOT_CAPABLE' =>
    "$tool can't be the lead on this computer anymore. Your tasks are kept.",
  _ => null,
};

String leadBaseBlockedTitle(String task) => "Can't merge $task yet";
const String kLeadBaseBlockedPartial =
    'Your project folder may be half-updated. Check it before you retry.';

/// Body for a `base_blocked` card by `detail.reason`. An unknown reason reads
/// as the generic merge failure so a newer bridge's reason still shows a body.
String leadBaseBlockedBody(
  String? reason, {
  String base = 'the base branch',
  String path = 'another folder',
}) => switch (reason) {
  'BASE_DIRTY' =>
    'Your project folder has uncommitted changes. Commit or stash them, then retry.',
  'BASE_MOVED' => '$base changed while merging. Retry to merge again.',
  'BASE_CHECKED_OUT_ELSEWHERE' =>
    '$base is checked out in another folder ($path). Switch it there, then retry.',
  'NOT_FAST_FORWARD' =>
      '$base has new commits. The lead will bring them in first.',
  'INTEGRATE_FAILED' =>
    "Git couldn't merge it. Retry, or check the project folder.",
  'INTERRUPTED' => 'Antgrid closed while merging. Retry to finish.',
  'busy' => 'Git is busy in your project folder. Retry in a moment.',
  'git_settings_changed' =>
    "A test run changed this copy's Git settings or hooks. Check them, then retry.",
  'final_check_failed' =>
    'Tests failed on $base after the merge. The lead will fix it forward.',
  _ => "Git couldn't merge it. Retry, or check the project folder.",
};

String leadFinalCheckBlockedTitle(String task) =>
    "Couldn't run the final check for $task";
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
    'The lead picked these agents. You never need to manage them.';
const String kLeadHowItsDoneHidden =
    "These sessions stay out of your session list. Turn on “Show lead's sessions” in the SESSIONS ▾ menu to list them.";

String leadLedgerMerge(String question) => 'Merge · $question';
String leadProofRun(String sha7, String time) =>
    'Run by Antgrid at $sha7, $time. Marked stale if it commits again.';
String leadNeedsCommand(String command) =>
    'needs $command to pass at its latest commit';
String leadNeedsMerge(String base) =>
    'needs a merge commit on $base and a passing final check';
String leadRoutineToggle(int n) => '$n routine ▸';
String leadSafeguardHeld(String goal) =>
    "$goal · held a command you haven't allowed and asked you";
String leadOwnCopy(String branch) => 'its own copy · $branch';

// ---- Done card -------------------------------------------------------------

const String kLeadReview = 'Review';
const String kLeadCloseTask = 'Close task';
const String kLeadAllowedRerun = 'your allowed commands, rerun after the merge';
const String kLeadCheckItYourself = 'Check it yourself ▸';
const String kLeadReopenGoal = 'Reopen a goal';
const String kLeadUnmergedKept = 'Unmerged work is kept.';
String leadMergeInto(String base) =>
    base.isEmpty ? 'Merge' : 'Merge into $base';
const String kLeadMerging = 'Merging…';

/// Header line of the Done card; the merge sentence is left out when the task
/// had no merge goal.
String leadDoneHeader(
  String task,
  int m, {
  required bool merged,
  String base = 'development',
}) => merged
    ? "$task is done: all $m goals passed, it's merged into $base, and tests pass after the merge."
    : '$task is done: all $m goals passed.';

String leadDoneFinalCheckTitle(String base, String time) =>
    'Tests pass on $base after the merge · $time';
String leadDoneCommandLine(String command, String summary) =>
    '$command $summary';
String leadAtSha(String sha7) => 'at $sha7';
String leadMergeCommit(String sha7, String base) =>
    'merge commit $sha7 on $base';
String leadChanged(List<String> areas) => 'Changed: ${areas.join(' · ')}';

/// What closing the task cleans up, from `close_preview`.
String leadClosePreviewLine(int removable) => switch (removable) {
  <= 0 => kLeadUnmergedKept,
  1 => 'Cleans up 1 copy. $kLeadUnmergedKept',
  _ => 'Cleans up $removable copies. $kLeadUnmergedKept',
};

// ---- Developer setting -----------------------------------------------------

const String kLeadRawTranscriptTitle = "Show the lead's raw transcript";
const String kLeadRawTranscriptCaption =
    'For diagnosing the lead. Shows the messages and tool calls its chat normally hides.';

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

const String kLeadClosePanelAriaPhone = "Close, back to the lead's chat";
const String kLeadTaskMenuAriaPhone =
    "Task menu: rename, move up, cancel task, show how it's done";
const String kLeadAddToTaskAria = 'Add to this task';
const String kLeadOpenTheDiff = 'Open the diff';
const String kLeadMoreExpanded = 'More ▾';
const String kLeadUndo = 'Undo';
const String kLeadUntilNextCommit = '· until its next commit';
const String kLeadEvidenceTitle = 'Evidence';
const String kLeadAfterTheMerge = 'the merge';

String leadTaskAria(String title) => 'Task: $title';
String leadPanelStatus(String word, int n, int m) => '$word · $n of $m';
String leadPanelDoneStatus(int n, int m, String? time) =>
    time == null ? 'Done · $n of $m' : 'Done · $n of $m · $time';
String leadPanelApprovalLine(String goal, String question) =>
    '$goal · $question';
String leadProofNeedsLine(String title, String needs) => '$title · $needs';
String leadSafeguardLine(String time, String? goal, String description) =>
    goal == null || goal.isEmpty
    ? '$time · $description'
    : '$time · $goal · $description';
String leadExitCode(int? code) => code == null ? 'no exit code' : 'exit $code';

// ---- First run -------------------------------------------------------------

const String kLeadTabSession = 'Session';
const String kLeadTabLead = 'Lead';
const String kLeadFirstRunHeading = 'What should get done?';
const String kLeadFirstRunSub =
    'The lead decides what gets done and checks it. Its agents plan and make the changes.';
String leadPickerTool(String tool) => 'Lead: $tool';
String leadPickerConcurrency(int n) => '$n at a time';
const String kLeadFirstRunPlaceholder =
    'e.g. add a dark mode setting, keep the tests passing, then merge';
const String kLeadSuggestionTests = 'Fix the failing tests, then merge';
const String kLeadSuggestionReview = 'Review the recent commits and list the risks';
const String kLeadSuggestionExplain = 'Explain how this project is put together';
const String kLeadShowGoals = 'Show me the goals';
const String kLeadPickerGroupCan = 'Lead runs on';
const String kLeadPickerGroupCannot = "Can't be the lead";
const String kLeadUnavailableNotYet =
    'Not available as the lead yet. The lead can still use it for the work.';
const String kLeadUnavailableNoReadOnly =
    "Can't be locked to read-only, so it can't be the lead. The lead can still use it for the work.";
const String kLeadOnePerProject = 'One per project.';

// ---- Sidebar ---------------------------------------------------------------

String leadNeedsYouTaskRow(String task, String question) => '$task · $question';
String leadNeedsYouLeadRow(String project, String question) =>
    '$project lead · $question';
const String kLeadSectionLabel = 'LEADS';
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
const String kLeadMenuOpen = 'Open lead';
const String kLeadMenuPause = 'Pause the lead';
const String kLeadMenuResume = 'Resume the lead';
const String kLeadMenuClose = 'Close lead';
String leadCloseTitle(String project) => 'Close the $project lead?';
const String kLeadCloseBody =
    'Closing a lead stops its sessions, keeps their work, and lists what was kept.';
const String kLeadCloseKeep = 'Keep it';
const String kLeadCloseConfirm = 'Close lead';
String leadKept(String task, List<String> branches) =>
    'Kept: $task on ${leadJoinAnd(branches)}';
const String kLeadKeptNothing = 'Nothing unmerged was left.';
const String kLeadGroupByDate = 'By date';
const String kLeadGroupByProject = 'By project';
const String kLeadShowSessions = "Show lead's sessions";
String leadForTask(String task) => '· for $task';
// The task title is known only while the project is warm.
const String kLeadForTaskUnknown = '· for a lead task';
const String kLeadProjectMenuNewSession = 'New session';
const String kLeadProjectMenuOpenLead = 'Open lead';
const String kLeadProjectMenuReveal = 'Reveal in folder';
const String kLeadRowLeadLabel = 'Lead';

// ---- Pause menu ------------------------------------------------------------

const String kLeadPauseMenu = 'Pause';
const String kLeadPauseMenuTitle = 'Pause the lead, or stop all work';
const String kLeadPauseMenuPhoneLabel =
    'Pause menu: pause the lead or stop all work';
const String kLeadStopAll = 'Stop all work';

// ---- Step in ---------------------------------------------------------------

const String kLeadBreadcrumbSeparator = ' › ';
String leadBreadcrumbProject(String project) => '$project lead';
String leadStepInOwnCopy(String tool) => '$tool · its own copy';
String leadInControl(String goal) =>
    "You're in control of $goal · The lead waits until you return.";
const String kLeadReturn = 'Return to lead';
const String kLeadStepIn = 'Step in';
String leadStepInPlaceholder(String tool) => 'Message $tool in this copy';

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
    'The agent asked a question · the lead is reading it';
const String kLeadAnswerItYourself = 'Answer it yourself';
const String kLeadSeeQuestion = 'See question';
const String kLeadQuestionWentToYou =
    "The lead did not answer, so this is the agent's question as asked.";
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
const String kLeadWorkerFailedNote =
    'The lead sends it nothing until you press Retry.';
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

// ---- Step in ---------------------------------------------------------------

const String kLeadWaitsForYou = 'The lead now waits for you';

// ---- Done card -------------------------------------------------------------

String leadDoneLocalMerge(String base) => 'Merged locally into $base \u00b7 not pushed';
String leadDonePushed(String base) => 'Merged into $base \u00b7 pushed';
const String kLeadPush = 'Push';
const String kLeadPublishBranch = 'Publish branch';
const String kLeadPushing = 'Pushing\u2026';
const String kLeadPublishing = 'Publishing\u2026';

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
String leadDecisionsTitle(int n) => 'Decisions · $n';
const String kLeadDecisionsAria = 'Decisions for this task';
String leadDecisionsEarlier(int n) => 'Earlier · $n';
String leadDecisionsFromProject(int n) => 'From the project · $n';
const String kLeadDecisionsOnDraft = 'Decisions';
String leadDecisionsCount(int n) => n == 1 ? '1 decision' : '$n decisions';
String leadProjectDecisionsTitle(int n) => 'Project decisions · $n';
const String kLeadProjectDecisionsEmpty =
    'None yet. Tell the lead what should hold for every task.';
String leadUnusedDecisionsTitle(int n) => 'Not on a task yet · $n';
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
String leadTriageResearch(String s) => 'Research · $s';
const String kLeadTriageAsking = 'Asking you';
const String kLeadNotThis = 'Not this';
const String kLeadMakeThisATask = 'Make this a task';
String leadAddThisTo(String s) => 'Add this to $s';
String leadAssumed(String t) => 'Assumed: $t';
const String kLeadNotThisDone = 'You said not this · the lead will re-read it';
const String kLeadAskTitle = 'The lead asks';
const String kLeadAskRowTitle = 'Question from the lead';
String leadQuestionOfN(int i, int n) => 'Question $i of $n';
const String kLeadAskSend = 'Send answers';
const String kLeadAskNote =
    'Your answer counts as your own words. Only the work that depends on it waits.';
String leadAnswerTo(String q) => 'Answer to: $q';
String leadReplacedBy(String t) => 'Replaced by $t';
const String kLeadResearchByLead = 'Research · started by the lead';
const String kLeadResearchShort = 'Research';

// ---- Backlog ---------------------------------------------------------------

String leadUpNextToggle(int n, {required bool open}) =>
    '$n up next ${open ? '▾' : '▸'}';
const String kLeadBacklogTitle = 'Backlog';

/// With no [file] the source clause is left off; the phone also drops the
/// import time.
String leadBacklogSub({
  String? file,
  String? time,
  required int running,
  required int upNext,
  bool phone = false,
}) {
  final counts = '$running running · $upNext up next';
  if (file == null || file.isEmpty) return counts;
  if (phone || time == null) return 'From $file · $counts';
  return 'From $file, imported $time · $counts';
}

const String kLeadCloseBacklogAria = 'Close backlog';
const String kLeadKeepGoing = 'Keep going';
const String kLeadKeepGoingHelp =
    'Start confirmed items in order. Stops when something needs you.';
const String kLeadKeepGoingHelpPhone = 'Start confirmed items in order';
const String kLeadKeepGoingWaits = 'Keep going waits for you';
String leadBacklogRunning(int n) => 'Running · $n';
String leadRunningPhone(String now) => 'Running · $now';
const String kLeadOpenArrow = 'Open ▸';
String leadUpNextHeading(int n, {bool phone = false}) => phone
    ? 'Up next · $n · hold ⋮⋮ to reorder'
    : 'Up next · $n · drag to reorder';
String leadSourceYouFile(String f) => 'You · $f';
const String kLeadSourceYou = 'You';
const String kLeadSourceAgentFound = 'Agent found';
const String kLeadSourceLeadSuggested = 'Lead suggested';
const String kLeadSourceNeedsOk = 'Needs your OK';
String leadAfterTask(String t) => 'After $t';
String leadFoundIn(String t) => 'Found in $t';
String leadYouAfter(String t) => 'You · after $t';
String leadNeedsOkReason(String r) => 'Needs your OK · $r';
const String kLeadAgentFoundReady = 'Agent found · ready';
const String kLeadOk = 'OK';
const String kLeadKeepAsIs = 'Keep as it was';
String leadMoreFor(String t) => 'More for $t';
const String kLeadMoveToTop = 'Move to top';
const String kLeadMoveDown = 'Move down';
const String kLeadDrop = 'Drop';
String leadSuggestsHeading(int n) => 'Lead suggests · $n of 3';
String leadSuggestsCollapsed(int n) => 'Lead suggests · $n ▸';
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
      : "$withReason · Lead's suggestion: $leadReason";
}

String leadLeftOutAtImport(String text, String why) =>
    '$text · left out at import, $why';
const String kLeadBacklogFooter =
    'To split, rewrite or add items, ask the Lead in the chat.';

// ---- Plan card -------------------------------------------------------------

String leadPlanHeading(String? file) =>
    file == null || file.isEmpty ? 'Backlog' : 'Backlog from $file';
String leadPlanGoal(String q) => 'Goal: “$q”';
const String kLeadMayRun = 'May run ';
String leadLeftOut(int n) => 'Left out · $n';
String leadLeftOutRow(String t, String w) => '“$t” · $w';
String leadPlanQuestions(int n, String task) =>
    n == 1 ? 'One question · $task' : '$n questions';
const String kLeadPlanOkNote =
    "Your OK covers these items, goals, order and commands exactly as shown, and starts #1. If I later change a goal or need a new command, I'll ask again.";
String leadPlanOkButton(String first) => 'OK, start $first';
const String kLeadPlanChangeHint = 'To change something, reply in the chat.';
String leadPlanConfirmedHeading(String? file, int n) =>
    file == null || file.isEmpty
    ? 'Backlog · $n items'
    : 'Backlog from $file · $n items';
String leadPlanConfirmed(String time, int q) =>
    'You confirmed it at $time · $q ${q == 1 ? 'question' : 'questions'} answered';
const String kLeadOpenBacklog = 'Open backlog ▸';
String leadPlanNewBranchNote(String list, String name, String from) =>
    'Items $list land on a new branch, $name, made from $from when you press OK. When the last one is done you can open one pull request for it.';

// ---- Backlog changes card --------------------------------------------------

String leadBacklogChanges(int n) => 'Backlog changes · $n';
String leadBacklogChangesSub(String task) =>
    'What finishing $task changed, and why.';
const String kLeadChangeReady = 'Ready';
const String kLeadChangeMovedUp = 'Moved up';
const String kLeadChangeLeadSuggests = 'Lead suggests';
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

// ---- Landings --------------------------------------------------------------

const String kLeadLandsOnNewPrefix = 'Lands on new branch ';
const String kLeadFromSep = ' · from ';
const String kLeadHandOffTitle = 'Ready to hand off';
String leadHandOffSummary(int n, String b) =>
    n == 1 ? '1 task landed on $b' : '$n tasks landed on $b';
String leadHandOffFrom(String f) => 'From $f · not pushed';
String leadHandOffHelper(String b, String r, String f) =>
    'An agent sends $b to $r and opens one pull request into $f. Nothing else is pushed.';
const String kLeadCreatePr = 'Create PR';
String leadHandOffNoRemote(String b) =>
    'This project has no remote to send $b to.';
const String kLeadOpeningPr = 'Opening pull request…';
const String kLeadPrOpened = 'Pull request opened';
const String kLeadOpenPr = 'Open pull request';
const String kLeadHandOffRetry =
    "The last try didn't finish. Press Create PR to try again.";
String leadDoneLanded(String b) => 'Landed on $b · not pushed';

// ---- Lead unavailable ------------------------------------------------------

String leadWakeLine(String at) => 'Lead checks back at $at';
String leadUnavailableTitle(String? resetsAt) =>
    resetsAt == null || resetsAt.isEmpty
    ? 'Lead unavailable'
    : 'Lead unavailable · resets $resetsAt';
const String kLeadCantSignInTitle = "The lead can't sign in";
const String kLeadKeepsFailingTitle = 'The lead keeps failing';
const String kLeadUnavailableBody =
    "Your tasks keep their place. Antgrid holds the lead's messages until you wake it.";
String leadSignInBody(String tool) =>
    'Sign in to $tool on this computer, then wake the lead.';
const String kLeadWakeLead = 'Wake the lead';
const String kLeadWaking = 'Waking the lead…';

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

const String kLeadRequestEnterHint = 'Enter to send, Shift+Enter for a new line';
