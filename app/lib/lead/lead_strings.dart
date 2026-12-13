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
const String kLeadStepInOnComputer = 'Step in on your computer.';
const String kLeadStoreWriteFailing = "Couldn't save the lead's tasks. Retrying.";
const String kLeadTaskBusy =
    'Antgrid is still working on this task. Try again in a moment.';
const String kLeadDisabled = 'The lead is turned off on this computer.';
const String kLeadTaskFull =
    'This task has too much to go on. Start a new task for the rest.';
const String kLeadRequestRefused = "The lead couldn't do that.";

/// Maps a `lead:result` error code to what the user reads; the bridge's
/// message is never shown. ALREADY_ANSWERED never reaches here because the
/// request helper stays silent for it.
String leadErrorText(String? code) => switch (code) {
  'LEAD_ROW_LOCKED' || 'LEAD_REMOTE_PROMPT' => kLeadStepInOnComputer,
  'TASK_BUSY' => kLeadTaskBusy,
  'LEAD_DISABLED' => kLeadDisabled,
  'TASK_FULL' => kLeadTaskFull,
  _ => kLeadRequestRefused,
};
