// Every user-facing Lead string. Canvas wording is verbatim; change it only
// with the design canvas. The app never shows a bridge error `message`: codes map here.

import '../models/device_stats.dart' show formatBytes;
import '../models/lead_state.dart';
import '../widgets/carbon_diff_stat.dart' show CarbonDiffStat;
import 'custom_instructions.dart' show kCustomInstructionsMax;
import 'lead_status_bar_strings.dart'
    show leadStatusAnswered, leadStatusToReview;

const String kLeadStateQueued = 'Queued';
const String kLeadStateWorking = 'Working';
const String kLeadStateNeedsYou = 'Needs you';
const String kLeadStateInControl = "You're in control";
const String kLeadStatePaused = 'Paused';
const String kLeadStateReady = 'Ready for review';
const String kLeadStateAnswered = 'Answered';
const String kLeadStateDone = 'Done';
const String kLeadStateCancelled = 'Cancelled';
const String kLeadStateFailed = 'Failed';

/// State word for a task; '' for a draft. A finished task is only "Done" once
/// the user or the timer marked it so, and then it is no longer a task here but
/// a row of the done record. An unknown state reads as Working so
/// a newer bridge's task still shows as live.
String leadStateWord(LeadTaskState s) => switch (s) {
  LeadTaskState.draft => '',
  LeadTaskState.queued => kLeadStateQueued,
  LeadTaskState.working => kLeadStateWorking,
  LeadTaskState.needsYou => kLeadStateNeedsYou,
  LeadTaskState.inControl => kLeadStateInControl,
  LeadTaskState.paused => kLeadStatePaused,
  LeadTaskState.done => kLeadStateReady,
  LeadTaskState.cancelled => kLeadStateCancelled,
  LeadTaskState.unknown => kLeadStateWorking,
};

/// [leadStateWord], except that a task finished with an answer says so.
String leadTaskStateWord(LeadTaskModel t) =>
    t.isAnswered ? kLeadStateAnswered : leadStateWord(t.state);

/// State word for a goal, which is done as soon as it is proven: only a task
/// waits for review.
String leadGoalStateWord(LeadGoalState s) => switch (s) {
  LeadGoalState.done => kLeadStateDone,
  LeadGoalState.active => kLeadStateWorking,
  LeadGoalState.dropped => 'Dropped',
  LeadGoalState.open || LeadGoalState.unknown => 'Not done',
};

const String kLeadCouldNotReach = "Couldn't reach your computer.";
const String kLeadChatBeingRemoved = 'That orchestrator chat is being removed.';
const String kLeadRowLocked =
    "The orchestrator runs this session, so it can't be changed here.";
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
  'LEAD_ROW_LOCKED' => kLeadRowLocked,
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
  'ANSWER_NOT_FOUND' => kLeadAnswerNotFound,
  'CHANGES_NOT_FOUND' => kLeadChangesNotFound,
  'CHANGES_GONE' => kLeadChangesGone,
  'CHANGES_FAILED' => kLeadChangesFailed,
  'NO_BRANCH_TASK' => kLeadNoBranchTask,
  'COPY_NOT_FOUND' => kLeadGone,
  'COPY_NOT_OWNED' => "That copy isn't this task's to remove.",
  'COPY_IN_USE' => 'A session on this copy is still open.',
  'COPY_CHANGED' => 'This copy changed since you looked. Check it again.',
  'COPY_HELD' => 'Another program is using this copy. Close it, then try again.',
  'LEAD_SAME_TOOL' => 'The orchestrator already runs on that tool.',
  'LEAD_TURN_OPEN' => kLeadCompactDisabled,
  'LEAD_CANNOT_COMPACT' => kLeadCannotCompact,
  'LEAD_NOT_CAPABLE' ||
  'LEAD_VENDOR_UNKNOWN' => "That tool can't be the orchestrator on this computer.",
  'TOOL_NOT_WORKER_CAPABLE' => "That tool can't work for the orchestrator.",
  'HAND_OVER_NO_SESSION' => 'That session is no longer there.',
  'HAND_OVER_NO_CONVERSATION' => "This session's conversation couldn't be found.",
  'HAND_OVER_SESSION_BUSY' => 'That session is busy. Try again in a moment.',
  'HAND_OVER_TAKEN' => 'The orchestrator already has that session.',
  'HAND_OVER_NOT_WAITING' => "That session isn't waiting to be handed over.",
  'HAND_OVER_FAILED' => "The session couldn't be restarted in chat.",
  _ => kLeadRequestRefused,
};

const String kLeadGone = "That's no longer there.";
const String kLeadRemovalUnanswered =
    "Your computer hasn't answered yet. It may still be removing the copy.";
const String kLeadTaskAlreadyStarted = 'That task has already started.';
const String kLeadAlreadyFinished = "That's already finished.";
const String kLeadTaskNotRunning = "That task isn't running.";
const String kLeadNotRunning = "The orchestrator isn't running.";
const String kLeadStoreUnreadable = "The orchestrator's data couldn't be read.";
const String kLeadReset = 'Reset orchestrator data';
const String kLeadResetConfirm = 'Reset';
const String kLeadResetBody =
    'The orchestrator starts again with no tasks. The old file is kept on the '
    'computer.';

// ---- Shared words ----------------------------------------------------------

const String kLeadNewTask = 'New task';
const String kLeadRename = 'Rename';
const String kLeadTaskTitleField = 'Task title';
const String kLeadNewGoalField = 'New goal';
String leadGoalFieldLabel(int i) => 'Goal $i';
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
String leadDecisionsToggle(int n) => '$n ${n == 1 ? 'decision' : 'decisions'}';
const String kLeadDetails = 'Details';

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
const String kLeadOpenCurrent = 'Open current orchestrator';
const String kLeadComposerPlaceholder = 'Message the orchestrator';

/// Only while a task can take a message, so `#` is offered when it works.
const String kLeadComposerPlaceholderTasks = 'Message the orchestrator · # picks a task';
const String kLeadRemoveTaskAria = 'Remove task';
const String kLeadChangeTask = 'Change task';
const String kLeadMakeSeparateTask = 'Make it a separate task';
const String kLeadMakePartOfAnother = 'Make it part of another task';

String leadTargetChip(String task) => '→ $task ×';
String leadPickerRow(String task, String stateWord) => '$task · $stateWord';
String leadCardNote(String time, String preview) =>
    '+ from you · $time · $preview';

// ---- Task card and panel ---------------------------------------------------

const String kLeadOpenTasksAria = 'Open tasks';
const String kLeadTasksAria = 'Tasks';
const String kLeadNeedsYouPinnedAria = 'Needs you, pinned';
const String kLeadGoalsAria = 'Goals';
const String kLeadMoreAria = 'More';
const String kLeadTaskMenuAria =
    "Task menu: Rename, Move up, Cancel task, Show how it's done";
const String kLeadBackToTasks = 'Back to tasks';
const String kLeadAnswerIt = 'Answer it';
const String kLeadAddToTask = 'Add to this task…';
const String kLeadMoreProofSafeguards = 'More · Proof · Safeguards';
const String kLeadMoveUp = 'Move up';
const String kLeadCancelTask = 'Cancel task';
const String kLeadShowHowItsDone = "Show how it's done";

String leadCardTitle(String title, int n, int m) => '$title · $n of $m';
String leadNowLine(String now, String ago) => 'Now: $now · $ago';
String leadNeedsYouCard(String question) => 'Needs you: $question';

String leadChip(String short, int n, int m) => '$short $n/$m';
String leadChipNeedsYouTitle(String task) => '$task · needs you';


String leadDoneToggle(int n) => '$n done';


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
  String? during, {
  required bool hasTerminal,
}) {
  final next = hasTerminal ? ' Open its terminal to see why.' : '';
  if (during == null || during.isEmpty) {
    return (lead: 'Its work is kept.', during: null, tail: next);
  }
  return (
    lead: 'It stopped during ',
    during: during,
    tail: '. Its work is kept.$next',
  );
}


const String kLeadNoProofTitle = 'No proof for this goal';
const String kLeadNoProofNote =
    "Accept without proof counts the goal as done. The task's summary will say so.";
const String kLeadAcceptWithoutProof = 'Accept without proof';
const String kLeadKeepWaitingForProof = 'Keep waiting for proof';

/// Either half is null when the frame left the goal out to stay in its size.
String leadNoProofBody(String? goalTitle, String? expects) {
  final goal = goalTitle == null || goalTitle.isEmpty
      ? 'The goal'
      : leadQuoted(goalTitle);
  return expects == null || expects.isEmpty
      ? "$goal is not backed up by the agent's report."
      : "$goal is not backed up by the agent's report. It should show: $expects";
}

String leadNoProofBlocker(String blocker) => 'What is in the way: $blocker';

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



/// [reason] is the code the computer reports for a copy it could not remove.
String leadCleanupHeldBody(String? reason) => switch (reason) {
  'WORKTREE_MISSING' =>
    "The task's copy isn't where it should be. Press Retry to check again.",
  _ =>
    "The task's copy couldn't be removed. Close any program or terminal "
        'using it, then press Retry.',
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
    "These sessions stay out of your session list. Turn on “Show orchestrator's sessions” in the Sessions menu to list them.";

String leadNeedsReportOf(String expects) =>
    "needs the agent's report to say $expects";
String leadNeedsMerge(String base) =>
    "needs the agent's report to confirm the merge into $base";
String leadRoutineToggle(int n) => '$n routine';
String leadOwnCopy(String branch) => 'its own copy · $branch';

// ---- Finished task ---------------------------------------------------------

const String kLeadReview = 'Review';
const String kLeadMarkDone = 'Mark done';
const String kLeadRemoveCopy = 'Remove copy';
const String kLeadRemoveFromList = 'Remove from list';
const String kLeadAskOnFinished = 'Ask for a change, a merge or a pull request';
const String kLeadReopenGoal = 'Reopen a goal';

String leadDoneOnBranch(String branch) => 'The work is on $branch';

/// What pressing [action] (the button's own label) deletes and keeps, from
/// `close_preview`. Null when it touches no copy: a task in the project
/// folder, or one with no agents.
String? leadDeletionText({
  required String action,
  required int removable,
  required int branchesKept,
  required int uncommitted,
  required int notOnBranch,
}) {
  final parts = [
    if (removable > 0) _leadDeletes(action, removable, branchesKept),
    if (uncommitted == 1) '1 copy has uncommitted changes and is kept.',
    if (uncommitted > 1)
      '$uncommitted copies have uncommitted changes and are kept.',
    if (notOnBranch == 1) '1 copy is not on a branch and is kept.',
    if (notOnBranch > 1) '$notOnBranch copies are not on a branch and are kept.',
  ];
  return parts.isEmpty ? null : parts.join(' ');
}

/// Each copy that goes has its own branch, and the bridge deletes that branch
/// only when it is merged, so a branch that is not kept was merged.
String _leadDeletes(String action, int copies, int kept) {
  final what = copies == 1 ? "this task's copy" : "this task's $copies copies";
  final deletes =
      '$action deletes $what, including files git ignores, such as .env.';
  final merged = copies - kept;
  final String branches;
  if (merged <= 0) {
    branches = copies == 1 ? 'The branch is kept.' : 'Their branches are kept.';
  } else if (kept <= 0) {
    branches = copies == 1
        ? 'Its branch is merged, so it is deleted too.'
        : 'Their branches are merged, so they are deleted too.';
  } else {
    final keeps = kept == 1 ? '1 branch is kept' : '$kept branches are kept';
    branches = merged == 1
        ? '$keeps. The other is merged, so it is deleted too.'
        : '$keeps. The other $merged are merged, so they are deleted too.';
  }
  return '$deletes $branches';
}

/// [day] is "today" or a date such as "Dec 28". "After", because the bridge
/// marks it at its next check past that moment.
String leadMarkedDoneAfter(String day) => 'Marked done automatically after $day';

/// The same moment for a cancelled task, which is never "done".
String leadCopyRemovedAfter(String day) =>
    'Its copy is removed automatically after $day';

/// [at] is "today at 09:12" or "Dec 22 at 09:12".
String leadFinishedAt(String at) => 'Finished $at';

const String kLeadPrOpened = 'PR opened';

/// The second line of a "Ready for review" or "Research" row: what came of the
/// task, or how far it got when nothing says that.
String leadReadyRowLine({
  required String? result,
  required int n,
  required int m,
}) => result != null && result.isNotEmpty
    ? result
    : m > 0
    ? _goalsDone(n, m)
    : '';

String leadReadyRowWhere(LeadWorkPlace place) => switch (place) {
  LeadWorkPlace.pullRequest => kLeadPrOpened,
  LeadWorkPlace.merged => kLeadMerged,
  LeadWorkPlace.nothingChanged => kLeadNoChanges,
  LeadWorkPlace.answer => kLeadStateAnswered,
  LeadWorkPlace.projectFolder => kLeadNoBranchTag,
  LeadWorkPlace.branch => kLeadOnItsBranch,
};

/// Whether [line], a row's own result, already tells of the pull request or
/// the merge that [place] stands for.
bool leadReadyRowSays(String line, LeadWorkPlace place) => switch (place) {
  LeadWorkPlace.pullRequest => RegExp(
    r'\b(PR|pull request)\b',
    caseSensitive: false,
  ).hasMatch(line),
  LeadWorkPlace.merged => RegExp(
    r'\bmerged\b',
    caseSensitive: false,
  ).hasMatch(line),
  _ => false,
};

const String kLeadMerged = 'Merged';
const String kLeadOnItsBranch = 'On its branch';

/// "Mark done without answering?", for whichever button closes the task.
String leadCloseAskTitle(String action) => '$action without answering?';

String leadAskQuestions(String task, int n) => n == 1
    ? '$task still has an open question:'
    : '$task still has $n open questions:';
String leadAskApprovals(String task) => '$task is waiting for your approval:';
String leadAskMessages(String task, int n) => n == 1
    ? '$task has a message the orchestrator has not handled:'
    : '$task has $n messages the orchestrator has not handled:';
String leadQuoted(String text) => '“$text”';

/// [unmerged] only when the work is known not to have landed.
String leadBranchStays(List<String> branches, {required bool unmerged}) {
  final one = branches.length == 1;
  final names = leadJoinAnd(branches);
  final stays = one
      ? 'The branch $names stays as it is'
      : 'The branches $names stay as they are';
  return unmerged ? '$stays, not merged.' : '$stays.';
}

// ---- Answer ----------------------------------------------------------------

const String kLeadAnswerHeading = 'Answer';
const String kLeadAnswerNotFound = 'This report is no longer on your computer.';
const String kLeadAnswersDropped =
    'Older reports were left out to save space.';
const String kLeadAnswerEndCut = 'The rest of this report was too long to keep.';

// ---- Finished task ---------------------------------------------------------

const String kLeadResultHeading = 'Result';
const String kLeadShowFullReport = 'Show full report';
const String kLeadShowLess = 'Show less';
const String kLeadLeftOpenHeading = 'Left open by the agent';
const String kLeadNotVerified = 'Not verified';
const String kLeadNotDone = 'Not done';
const String kLeadGoalsHeading = 'Goals';
const String kLeadFollowUp = 'Follow up';

/// "Ready for review · Merged into main"; [word] alone when nothing merged.
String leadReviewStatus(String word, List<String> mergedInto) =>
    mergedInto.isEmpty ? word : '$word · ${leadMergedInto(mergedInto)}';
String leadOnBranch(String branch) => 'on $branch';

// ---- Changed files ---------------------------------------------------------

const String kLeadChangedFilesHeading = 'Changed files';
// Not "No changes": the agent may have edited files and left them uncommitted.
const String kLeadNoChanges = 'No committed changes';
const String kLeadChangesNotFound =
    'The list of changed files is no longer on your computer.';
const String kLeadFileLeftChanges =
    "This file is no longer among the task's changes.";
const String kLeadChangesGone =
    'Git no longer has these commits, so their changes can’t be shown.';
const String kLeadChangesFailed = "Git couldn't read these changes.";
const String kLeadChangesLoading = 'Loading changed files…';
const String kLeadDiffLoading = 'Loading changes…';

String leadShowMoreFiles(int n) =>
    n == 1 ? 'Show 1 more file' : 'Show $n more files';
String leadFilesNotListed(int n) => n == 1
    ? '1 more changed file is not listed.'
    : '$n more changed files are not listed.';
String leadRenamedFrom(String path) => 'Renamed from $path';

const String kLeadBackToTask = 'Back to task';
const String kLeadNextFile = 'Next file';
String leadFileOf(int i, int n) => 'File $i of $n';
String leadDiffAria(String name) => 'Changes to $name';
const String kLeadFileBinary = 'Binary';
const String kLeadDiffCut =
    'This diff is too long to show in full. The rest is left out.';
const String kLeadDiffRenamedOnly = 'Renamed, with nothing changed in it';
const String kLeadDiffNoLines = 'No lines changed in this file';

// ---- Done record -----------------------------------------------------------

/// "Done · 3 of 3 goals done" / "Cancelled · 1 of 3 goals done".
String leadDoneRecordStatus(LeadDoneRecord r) {
  final word = r.takenBack
      ? kLeadHandOverTakenBack
      : r.cancelled
      ? kLeadStateCancelled
      : kLeadStateDone;
  return r.m > 0 ? leadPanelStatus(word, r.n, r.m) : word;
}

/// A row's right label: "Done Dec 23", "Done automatically Dec 21",
/// "Cancelled Dec 20". [day] is mid-sentence, so "today" stays lower case.
String leadDoneRowLabel(LeadDoneRecord r, String day) =>
    r.takenBack || r.cancelled
    ? leadEndedOn(day, takenBack: r.takenBack)
    : r.closedBy == LeadClosedBy.timer
    ? 'Done automatically $day'
    : 'Done $day';

/// When a task ended without being done; just how it ended while [day] is
/// unknown.
String leadEndedOn(String? day, {required bool takenBack}) => [
  takenBack ? kLeadHandOverTakenBack : kLeadStateCancelled,
  ?day,
].join(' ');

/// The page's line on who closed the task and when; [at] is "Dec 24 at 10:42".
String leadDoneRecordWhen(LeadDoneRecord r, String at) =>
    r.takenBack || r.cancelled
    ? leadEndedOn(at, takenBack: r.takenBack)
    : switch (r.closedBy) {
        LeadClosedBy.user => 'Marked done by you $at',
        LeadClosedBy.timer => 'Marked done automatically $at',
        null => 'Done $at',
      };

String leadMergedInto(List<String> branches) =>
    'Merged into ${leadJoinAnd(branches)}';

String leadDoneAsk(LeadDoneRecord r) {
  const ask = 'To carry on, ask the orchestrator for a new task';
  if (r.noBranch || r.changedNothing) return '$ask.';
  return switch (r.branches.length) {
    0 => '$ask.',
    1 => '$ask from this branch.',
    _ => '$ask from one of these branches.',
  };
}

/// What became of the copy, and how to carry on. A record with no branch does
/// not show whether a copy was deleted, so that one does not claim it, and a
/// session the user handed over never had a copy to delete.
/// [copiesKept] is newer than the record's own count.
String leadDoneCarryOn(LeadDoneRecord r, {int? copiesKept}) {
  final carryOn = leadDoneAsk(r);
  if (r.noBranch) return carryOn;
  final kept = copiesKept ?? r.copiesKept;
  if (kept == 1) return '1 copy of this task was kept. $carryOn';
  if (kept > 1) return '$kept copies of this task were kept. $carryOn';
  if (r.handedOver || r.takenBack) return carryOn;
  return switch (r.branches.length) {
    0 => carryOn,
    1 => "This task's copy was deleted. $carryOn",
    _ => "This task's copies were deleted. $carryOn",
  };
}

// ---- Kept copies -----------------------------------------------------------

/// [one] when the task has only this copy.
String leadKeptCopyWhy(LeadKeptCopy c, {required bool one}) {
  final kept = '${one ? "This task's copy" : 'This copy'} was kept because';
  final files = switch (c.changedFiles) {
    null => 'uncommitted changes',
    1 => '1 file with uncommitted changes',
    final n => '$n files with uncommitted changes',
  };
  return switch (c.reason) {
    LeadKeptCopyReason.uncommitted => '$kept it has $files.',
    LeadKeptCopyReason.noBranch =>
      c.looseCommit != null
          ? '$kept its latest commit is not on any branch.'
          : "$kept its latest commit is not on this task's branch.",
    LeadKeptCopyReason.unowned =>
      '$kept it belongs to another task or was made outside this one.',
    LeadKeptCopyReason.unreadable =>
      'Antgrid could not read this copy, so it was kept.',
    LeadKeptCopyReason.missing => "This copy's folder is missing.",
    LeadKeptCopyReason.held =>
      'Another program was using this copy, so it could not be removed. '
          'Antgrid keeps trying.',
    LeadKeptCopyReason.free =>
      'Nothing in this copy would be lost. Antgrid removes it by itself.',
    LeadKeptCopyReason.unknown => one
        ? "This task's copy was kept."
        : 'This copy was kept.',
  };
}

const String kLeadKeptCopyInUse = 'A session on it is still open.';

/// A button's spoken name when the task has several copies.
String leadRemoveCopyOn(String branch) => '$kLeadRemoveCopy on $branch';

/// [several] puts the folder in the text, to say which copy goes.
String leadRemoveCopyBody(LeadKeptCopy c, {required bool several}) {
  final loose = c.looseCommit;
  final files = switch (c.changedFiles) {
    null when c.reason == LeadKeptCopyReason.uncommitted =>
      'The uncommitted changes are lost for good.',
    // A newer bridge's reason may mean that the folder has changes.
    null when c.reason == LeadKeptCopyReason.unknown =>
      'Any uncommitted changes in it are lost for good.',
    null => null,
    1 => 'The changes in 1 file are lost for good.',
    final n => 'The changes in $n files are lost for good.',
  };
  final keepsBranch =
      c.reason == LeadKeptCopyReason.uncommitted ||
      c.reason == LeadKeptCopyReason.noBranch;
  return [
    if (c.reason == LeadKeptCopyReason.missing)
      "This copy's folder is already missing. This removes what is left of the copy."
    else
      "This deletes the copy's folder, including files git ignores, such as .env.",
    ?files,
    if (c.reason == LeadKeptCopyReason.unreadable)
      'Antgrid could not read this copy, so it cannot tell what would be lost.',
    if (loose != null)
      'Its latest commit ${loose.length > 8 ? loose.substring(0, 8) : loose} '
          'is on no branch, so its commits can be lost.',
    // Not that the branch stays: it may have been renamed or deleted already.
    if (c.branch != null && keepsBranch) 'No branch is deleted.',
    if (several) 'Folder: ${c.path}',
  ].join(' ');
}

const String kLeadRemoveCopyTitle = 'Remove this copy?';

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

/// [s] cut to [max] characters with "…" appended when it was cut.
String leadCut(String s, int max) =>
    s.length <= max ? s : '${s.substring(0, max)}…';

// ---- Task panel and ledger -------------------------------------------------

const String kLeadTaskMenuAriaPhone =
    "Task menu: rename, move up, cancel task, show how it's done";
const String kLeadAddToTaskAria = 'Add to this task';
const String kLeadMoreExpanded = 'More';
const String kLeadUndo = 'Undo';
const String kLeadUntilNextCommit = '· until its next commit';

String leadTaskAria(String title) => 'Task: $title';
/// Goal progress says what it counts: it sits beside a state word such as
/// "Needs you", where a bare "1 of 3" reads as things waiting.
String _goalsDone(int n, int m) =>
    m == 1 ? '$n of 1 goal done' : '$n of $m goals done';
String leadPanelStatus(String word, int n, int m) => '$word · ${_goalsDone(n, m)}';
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
String leadsStartWith(String tool) => 'Start with $tool';
const String kLeadsMoreStartOptions = 'More start options';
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
const String kLeadUnavailableNotYet =
    'Not available as the orchestrator yet. The orchestrator can still use it for the work.';
const String kLeadUnavailableNoReadOnly =
    "Can't be the orchestrator: its read-only setup couldn't be confirmed. The orchestrator can still use it for the work.";

// ---- Custom instructions ---------------------------------------------------

const String kCustomInstructions = 'Custom instructions';
const String kCustomInstructionsRowEmpty =
    'Say once how you like to work, for every project on this machine.';
const String kCustomInstructionsRowFailed = "Couldn't read them.";
const String kCustomInstructionsReading = 'Reading your custom instructions';
const String kCustomInstructionsIntro =
    'The orchestrator reads this in every project on this machine. What you say in a chat wins over it.';
const String kCustomInstructionsField = 'In your words';
const String kCustomInstructionsLimits =
    "It doesn't start work, or approve a merge, push or pull request.";
const String kCustomInstructionsExample =
    'For example: talk big changes through first, review after each piece, one pull request at the end.';
String customInstructionsCount(int n) =>
    '${CarbonDiffStat.formatCount(n)}/${CarbonDiffStat.formatCount(kCustomInstructionsMax)}';
String customInstructionsOver(int n) => n == 1
    ? '1 character over the limit. Shorten it to save.'
    : '${CarbonDiffStat.formatCount(n)} characters over the limit. Shorten it to save.';
const String kCustomInstructionsSaved = 'Custom instructions saved';
const String kCustomInstructionsUnsupported =
    "This machine's Antgrid can't keep custom instructions. Update it to use them.";
const String kCustomInstructionsDiscard = 'Discard changes';
const String kCustomInstructionsDiscardBody = "What you wrote isn't saved yet.";
const String kCustomInstructionsKeepEditing = 'Keep editing';
const String kCustomInstructionsChangedTitle = 'Changed somewhere else';
const String kCustomInstructionsChangedBody =
    'A new version was saved while you were editing. Choose the one to keep.';
const String kCustomInstructionsTheirs = 'Saved version';
const String kCustomInstructionsTheirsEmpty = 'The saved version is empty.';
const String kCustomInstructionsMine = 'Your version';
const String kCustomInstructionsUseTheirs = 'Use saved version';
const String kCustomInstructionsKeepMine = 'Keep your version';

// [machine] opens a sentence in the ones below: "Studio PC", "This computer".
String customInstructionsOffline(String machine) =>
    "$machine isn't connected. You can save when it's back.";
String customInstructionsConnecting(String machine) =>
    "$machine is still connecting. You can save once it's connected.";
String customInstructionsNotConnected(String machine) =>
    "$machine isn't connected. Connect it to see your custom instructions.";
String customInstructionsNoAnswer(String machine) =>
    "$machine didn't answer. Try again.";
String customInstructionsSaveNoAnswer(String machine) =>
    "$machine didn't answer, so your text may not be saved. Try again.";
String customInstructionsUnreadable(String machine) =>
    "$machine couldn't read its saved custom instructions. Try again.";
String customInstructionsSaveUnreadable(String machine) =>
    "$machine couldn't read its saved version, so yours wasn't saved over it. Try again.";
String customInstructionsForbidden(String machine) =>
    "Remote access is off on $machine, or this device isn't allowed there.";
const String kCustomInstructionsReadFailed =
    "Couldn't read your custom instructions. Try again.";
const String kCustomInstructionsSaveFailed =
    "Couldn't save your custom instructions. Try again.";

// In the orchestrator's chat, where it was given them.
const String kCustomInstructionsGiven = 'Read your custom instructions';
const String kCustomInstructionsGivenChanged =
    'Read your changed custom instructions';
const String kCustomInstructionsNowEmpty = 'Custom instructions are now empty';
const String kCustomInstructionsView = 'View';
const String kCustomInstructionsViewAria = 'View custom instructions';

// ---- A new Lead's chat -----------------------------------------------------

const String kLeadReadyHeading = 'The orchestrator is ready';
const String kLeadReadyBody =
    'Ask a question or say what you want done. It starts the work you ask for and leaves the rest as drafts for you to start.';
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

// ---- Context: compact or start fresh ---------------------------------------

const String kLeadCompactContext = 'Compact context';
const String kLeadStartFreshItem = 'Start fresh…';
const String kLeadCompactDisabled = 'Available once its turn ends';
const String kLeadCannotCompact = "Couldn't compact the context.";
const String kLeadCompacting = 'Compacting context…';
const String kLeadStartFreshTitle = 'Start this orchestrator fresh?';
String leadStartFreshBody(String tool) =>
    '$tool continues in a new chat; this one moves to past chats. Tasks, '
    'to-dos, decisions and cards stay. Anything only discussed here is '
    'forgotten.';
const String kLeadStartFreshStopsTurn = 'Its current turn stops.';
const String kLeadStartFreshConfirm = 'Start fresh';
const String kLeadStartedFresh = 'Started fresh';
const String kLeadPreviousChat = 'Previous chat';
const String kLeadStoppedTurn = 'You stopped this turn.';

// ---- Sidebar ---------------------------------------------------------------

String leadNeedsYouTaskRow(String task, String question) => '$task · $question';
String leadNeedsYouLeadRow(String project, String question) =>
    '$project orchestrator · $question';
const String kLeadSectionLabel = 'Orchestrators';
String leadRowOpen(int n) => '$n open';
String leadRowDrafts(int n) => n == 1 ? '1 draft' : '$n drafts';

/// The sidebar row's count: open tasks, else what waits for review, and the
/// drafts waiting on the user. Finished work beside open work is left out, and
/// answers show only when nothing else does.
String? leadRowCount({
  required int open,
  required int toReview,
  required int drafts,
  int answered = 0,
}) {
  final parts = [
    if (open > 0)
      leadRowOpen(open)
    else if (toReview > 0)
      leadStatusToReview(toReview),
    if (drafts > 0) leadRowDrafts(drafts),
  ];
  if (parts.isNotEmpty) return parts.join(' · ');
  return answered > 0 ? leadStatusAnswered(answered) : null;
}
const String kLeadRowNoOpenTasks = 'No open tasks';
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
/// For a session of the user's own, which may have no copy of its own.
String leadMessagePlaceholder(String tool) => 'Message $tool';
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
const String kLeadDecisionEveryProject = 'For every project…';
const String kLeadDecisionUndoneTag = 'Undone';
const String kLeadDecisionRemovedTag = 'Removed';
const String kLeadDecisionReplacedTag = 'Replaced';
String leadDecisionReplacedBy(String t) => 'Replaced by: $t';
String leadDecisionWhy(String q) => 'Why: “$q”';
/// The task panel's one decisions link: "Decisions · 1 here, 2 from the
/// project".
String leadDecisionsLink({required int here, required int project}) {
  final parts = [
    if (here > 0) '$here here',
    if (project > 0) '$project from the project',
  ];
  final counts = parts.isEmpty ? '' : ' · ${parts.join(', ')}';
  return 'Decisions$counts';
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
String leadTaskDecisionsTitle(String task, int n) => 'Only for $task · $n';
const String kLeadDecisionsTitle = 'Decisions';
const String kLeadDecisionMenuAria = 'Decision options';
const String kLeadDecisionGone = 'That decision is no longer there.';

// ---- Triage and lead questions ---------------------------------------------

// Each is followed by the task's name.
const String kLeadTriageMoreFor = 'More for';
const String kLeadTriageSentTo = 'Sent to';
const String kLeadTriageNewGoalOn = 'New goal on';
const String kLeadTriageNewTask = 'New task:';
String leadTriageNewTasks(int n) => '$n new tasks';
const String kLeadTryAgain = 'Try again';
const String kLeadMakeThisATask = 'Make this a task';
String leadAddThisTo(String s) => 'Add this to $s';
String leadAssumed(String t) => 'Assumed: $t';
const String kLeadTryAgainDone =
    'The orchestrator will read your message again';
const String kLeadAskTitle = 'The orchestrator asks';
const String kLeadAskRowTitle = 'Question from the orchestrator';
String leadQuestionOfN(int i, int n) => 'Question $i of $n';
const String kLeadAskSend = 'Send answers';
const String kLeadAskNote =
    'Your answer counts as your own words. Only the work that depends on it waits.';
String leadAnswerTo(String q) => 'Answer to: $q';
String leadReplacedBy(String t) => 'Replaced by $t';
String leadGoalAdded(String why) => 'Added: $why';
String leadGoalChanged(String why) => 'Changed: $why';
String leadGoalDropped(String why) => 'Dropped: $why';
const String kLeadStopCheck = 'Stops here to check';
const String kLeadStopUser = 'Stops here for your OK';
String leadStopRemovedAria(String line) => 'Removed: $line';

// ---- To-do ---------------------------------------------------------------

/// Null with no [file]: the section headings already carry the counts. The
/// phone also drops the import time.
String? leadTodosSub({String? file, String? time, bool phone = false}) {
  if (file == null || file.isEmpty) return null;
  if (phone || time == null) return 'From $file';
  return 'From $file, imported $time';
}

const String kLeadKeepGoing = 'Keep going';
const String kLeadKeepGoingHelp =
    'Start confirmed items in order. Stops when something needs you.';
const String kLeadKeepGoingHelpPhone = 'Start confirmed items in order';
const String kLeadKeepGoingWaits = 'Keep going waits for you';
const String kLeadSourceAgentFound = 'Agent found';
const String kLeadSourceLeadSuggested = 'Orchestrator suggested';
const String kLeadSourceNeedsOk = 'Needs your OK';
String leadAfterTask(String t) => 'After $t';
String leadFoundIn(String t) => 'Found in $t';
String leadNeedsOkReason(String r) => 'Needs your OK · $r';
const String kLeadAgentFoundReady = 'Agent found · ready';
const String kLeadTodoConfirm = 'Confirm';
const String kLeadKeepAsIs = 'Keep as it was';
String leadMoreFor(String t) => 'More for $t';
const String kLeadMoveToTop = 'Move to top';
const String kLeadMoveDown = 'Move down';
const String kLeadDrop = 'Drop';
const String kLeadAdd = 'Add';
const String kLeadDismiss = 'Dismiss';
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
const String kLeadStartTask = 'Start task';
const String kLeadPlanChangeHint = 'To change something, reply in the chat.';
String leadPlanConfirmedHeading(String? file, int n) =>
    file == null || file.isEmpty
    ? 'To-do · $n items'
    : 'To-do from $file · $n items';
String leadPlanConfirmed(String time, int q) =>
    'You confirmed it at $time · $q ${q == 1 ? 'question' : 'questions'} answered';
const String kLeadOpenTasks = 'Open Tasks';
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
String leadStartedItem(String t) => 'Started $t';
const String kLeadNotNow = 'Not now';
const String kLeadDontAsk = "Don't ask each time?";
const String kLeadTurnOnKeepGoing = 'Turn on keep going';

// ---- New branches and pull requests ---------------------------------------

const String kLeadLandsOnNewPrefix = 'Works on new branch ';
const String kLeadFromSep = ' · from ';
const String kLeadOpenPr = 'Open pull request';

/// The pull request by its number, where the address gives one.
String leadPrLabel(String url) {
  final number = RegExp(r'/pull/(\d+)').firstMatch(url)?.group(1);
  return number == null ? kLeadOpenPr : 'PR #$number';
}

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

// ---- When finished tasks are marked done ------------------------------------

/// The menu's announced name.
const String kLeadCleanupField = 'Mark finished tasks done';
const String kLeadCleanupNever = 'Never';
const String kLeadCleanupNeverTrigger = 'Never mark done';

String leadCleanupDays(int days) => days == 1 ? '1 day' : '$days days';

/// A menu option: "1 day", "3 days", "5 days", "Never".
String leadCleanupOption(LeadCleanupAfter a) => switch (a.days) {
  null => kLeadCleanupNever,
  final int d => leadCleanupDays(d),
};

/// The trigger: "Mark done after 5 days", or "Never mark done".
String leadCleanupTrigger(LeadCleanupAfter a) => switch (a.days) {
  null => kLeadCleanupNeverTrigger,
  final int d => 'Mark done after ${leadCleanupDays(d)}',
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
const String kLeadNotifyDone = 'When a task finishes';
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

// ---- Hand over -----------------------------------------------------------------

const String kLeadHandOverMenu = 'Hand over to orchestrator';
const String kLeadTakeBackMenu = 'Take back';
const String kLeadTakeBackTitle = 'Take back?';
const String kLeadTakingBack = 'Taking back…';

/// Why the hand over is disabled.
const String kLeadHandOverNoConversation = 'No conversation yet';
String leadHandOverAlreadyOn(String taskTitle) => 'Already on “$taskTitle”';

/// Under the attached session; [mode] is unknown until the project sends one.
String leadHandOverAttached(LeadWorkerMode? mode) => mode == null
    ? 'Restarts in chat. Files and conversation stay.'
    : 'Restarts in chat and runs in ${leadWorkerModeLabel(mode)}. '
          'Files and conversation stay.';
const String kLeadHandOverRemoveAria = 'Remove session';
const String kLeadHandOverPlaceholder = 'What should it do next?';

/// On a project with no orchestrator, while [name] waits for one.
String leadHandOverStartFirst(String name) =>
    'Start an orchestrator to hand over “$name”';

/// On a sent message that handed a session over.
String leadHandOverNote(String name) => 'Hand over: $name';

// In the session itself, which says nothing else about a hand over.
const String kLeadHandOverWaitingReply =
    'Handing over to the orchestrator when this reply ends';
const String kLeadHandOverWaitingAnswer =
    'Answer this to hand over to the orchestrator';
const String kLeadHandOverWaiting = 'Waiting to hand over to the orchestrator';

// Outside it, so the session is named.
String leadHandOverWaitingReplyIn(String name) =>
    'Waiting for the current reply in $name';
String leadHandOverWaitingAnswerIn(String name) =>
    'Waiting for your answer in $name';
String leadHandOverWaitingFor(String name) => 'Waiting to take over $name';

const String kLeadHandOverAnswer = 'Answer';
const String kLeadHandOverRestarting = 'Restarting in chat';

// A failed hand over shows why (leadErrorText), then where the session stands.
const String kLeadHandOverSessionRunning = 'The session is still running.';
const String kLeadHandOverSessionStopped = 'The session is stopped.';

const String kLeadHandOverTakeNow = 'Take it now';
const String kLeadHandOverTakeNowTitle = 'Take it now?';
const String kLeadHandOverTakeNowReplyBody = 'The current reply is cut off.';
const String kLeadHandOverTakeNowQuestionBody = 'The open question is dropped.';

const String kLeadHandOverCancel = 'Cancel hand over';
const String kLeadHandOverCancelled = 'Hand over cancelled';
const String kLeadHandOverCancelledBody = 'The task is paused.';

/// Taking a session back from an unfinished task ends that task.
const String kLeadTakeBackCancelsTask =
    "The task is cancelled and can't be resumed.";
const String kLeadTakeBackStepInInstead =
    'To type to the agent and keep the task, use $kLeadStepIn in the session.';

const String kLeadHandOverTakenBack = 'You took this back';

const String kLeadHandOverHide = 'Hide';

/// On the card of a task that will continue a session of the user's.
String leadHandOverDraft(String name) => 'Continues “$name” where it is';
