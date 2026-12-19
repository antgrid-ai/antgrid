import 'package:flutter_test/flutter_test.dart';

import 'package:antgrid/lead/lead_strings.dart';
import 'package:antgrid/models/lead_state.dart';

void main() {
  test('leadErrorText maps the codes the app shows', () {
    expect(leadErrorText('LEAD_ROW_LOCKED'), kLeadStepInOnComputer);
    expect(leadErrorText('LEAD_REMOTE_PROMPT'), kLeadStepInOnComputer);
    expect(leadErrorText('TASK_BUSY'), kLeadTaskBusy);
    expect(leadErrorText('LEAD_DISABLED'), kLeadDisabled);
    expect(leadErrorText('TASK_FULL'), kLeadTaskFull);
    expect(leadErrorText(null), kLeadRequestRefused);
    expect(leadErrorText('SOMETHING_NEW'), kLeadRequestRefused);
  });

  test('state words are the canvas words', () {
    expect(leadStateWord(LeadTaskState.queued), 'Queued');
    expect(leadStateWord(LeadTaskState.working), 'Working');
    expect(leadStateWord(LeadTaskState.needsYou), 'Needs you');
    expect(leadStateWord(LeadTaskState.inControl), "You're in control");
    expect(leadStateWord(LeadTaskState.paused), 'Paused');
    expect(leadStateWord(LeadTaskState.done), 'Done');
    expect(leadStateWord(LeadTaskState.cancelled), 'Cancelled');
    expect(leadStateWord(LeadTaskState.draft), '');
    expect(leadStateWord(LeadTaskState.unknown), 'Working');
  });

  test('error codes map to fixed text and never echo a message', () {
    const table = {
      'UNKNOWN_TASK': "That's no longer there.",
      'UNKNOWN_GOAL': "That's no longer there.",
      'UNKNOWN_WORKER': "That's no longer there.",
      'UNKNOWN_APPROVAL': "That's no longer there.",
      'UNKNOWN_MESSAGE': "That's no longer there.",
      'TASK_NOT_DRAFT': 'That task has already started.',
      'TASK_FINISHED': "That's already finished.",
      'GOAL_FINISHED': "That's already finished.",
      'TASK_NOT_ACTIVE': "That task isn't running.",
      'LEAD_NOT_OPEN': "The orchestrator isn't running.",
      'LEAD_STORE_UNREADABLE': "The orchestrator's data couldn't be read.",
      'ANSWER_IS_OPTION_NUMBER': 'Pick that option instead of typing its number.',
      'BASE_NOT_FOUND': 'That branch no longer exists. Pick another one.',
      'BASE_REQUIRED': 'Pick the branch this task merges into.',
    };
    table.forEach((code, text) => expect(leadErrorText(code), text));
    expect(leadErrorText('SOMETHING_ELSE'), "The orchestrator couldn't do that.");
  });

  test('leadCancelConfirmBody without a base says the commits are not merged', () {
    expect(
      leadCancelConfirmBody(2, ['x'], base: null),
      "It has 2 commits that aren't merged. They stay on branch x.",
    );
    expect(
      leadCancelConfirmBody(1, [], base: 'main'),
      "It has 1 commit that aren't on main.",
    );
  });

  test('leadJoinAnd joins one, two and three', () {
    expect(leadJoinAnd(['the toggle']), 'the toggle');
    expect(leadJoinAnd(['the toggle', 'the merge']), 'the toggle and the merge');
    expect(leadJoinAnd(['a', 'b', 'c']), 'a, b and c');
    expect(leadGoalRefCap('the toggle'), 'The toggle');
  });

  test('leadCut keeps 200 characters', () {
    final long = 'x' * 250;
    final cut = leadCut(long, 200);
    expect(cut.length, 201);
    expect(cut.endsWith('…'), isTrue);
    expect(leadCut('short', 200), 'short');
  });

  test('new error codes map to their copy', () {
    expect(leadErrorText('UNKNOWN_DECISION'), kLeadDecisionGone);
    expect(leadErrorText('UNKNOWN_QUESTION'), kLeadGone);
    expect(leadErrorText('PLAN_NOT_WAITING'), 'That plan changed. Look at the newest one.');
    expect(leadErrorText('PLAN_QUESTION_OPEN'), 'Answer the question first.');
    expect(leadErrorText('TODOS_FULL'), 'The to-do list is full. Drop some to-dos first.');
    expect(leadErrorText('NEEDS_OK'), 'Review the change first.');
    expect(
      leadErrorText('DRAFT_CHANGED'),
      'This changed since you looked. Review it again.',
    );
    expect(
      leadErrorText('BRANCH_EXISTS'),
      'A branch with that name already exists. Pick it under Change, or ask for another name.',
    );
    expect(
      leadErrorText('BRANCH_NAME_INVALID'),
      "Git can't use that branch name. Ask for another.",
    );
  });

  test('leadStripCollapsed says task once and counts what is up next', () {
    expect(leadStripCollapsed(1, 0), '1 task');
    expect(leadStripCollapsed(3, 0), '3 tasks');
    expect(leadStripCollapsed(1, 0, upNext: 2), '1 task · 2 up next');
    expect(
      leadStripCollapsed(3, 1, upNext: 4),
      '3 tasks · 1 needs you · 4 up next',
    );
    expect(leadStripCollapsed(3, 2), '3 tasks · 2 need you');
  });

  test('toggles, counts and summaries read as the canvas does', () {
    expect(leadUpNextToggle(3), '3 up next');
    expect(leadDroppedToggle(2), 'Dropped · 2');
    expect(leadDecisionsCount(1), '1 decision');
    expect(leadDecisionsCount(2), '2 decisions');
    expect(leadPlanConfirmed('10:30', 1), 'You confirmed it at 10:30 · 1 question answered');
    expect(leadPlanConfirmed('10:30', 2), 'You confirmed it at 10:30 · 2 questions answered');
    expect(leadUnavailableTitle(null), 'Orchestrator unavailable');
    expect(leadUnavailableTitle('14:00'), 'Orchestrator unavailable · resets 14:00');
    expect(leadRecommendedLabel('Yes'), 'Yes (recommended)');
    expect(kLeadLandsOnPrefix, 'Lands on ');
    expect(kLeadLandsOnLabel, 'Lands on');
  });

  test('to-do sub line names only the imported file', () {
    expect(
      leadTodosSub(file: 'plan.md', time: 'today'),
      'From plan.md, imported today',
    );
    expect(leadTodosSub(file: 'plan.md', time: 'today', phone: true), 'From plan.md');
    expect(leadTodosSub(), isNull);
    expect(leadUpNextHeading(2), 'Up next · 2');
    expect(leadSuggestsHeading(1), 'Orchestrator suggests · 1');
  });

  test('the decisions entry counts live decisions', () {
    expect(leadDecisionsRow(0), 'Decisions');
    expect(leadDecisionsRow(3), 'Decisions · 3');
  });

  test('control labels carry no typed disclosure glyphs', () {
    final labels = [
      leadDecisionsToggle(2),
      kLeadDetails,
      kLeadStepInArrow,
      kLeadMoreProofSafeguards,
      kLeadMoreExpanded,
      leadStripCollapsed(3, 1, upNext: 2),
      leadDoneToggle(1),
      leadDoneStripRow('T', '11:02', 'ok'),
      kLeadLedgerOpen,
      kLeadHowItsDoneHidden,
      leadRoutineToggle(1),
      leadDecisionsLink(here: 1, project: 2),
      leadDecisionsRow(2),
      leadUpNextToggle(2),
      kLeadOpenArrow,
      leadDroppedToggle(2),
      kLeadOpenTodos,
      kLeadTurnOnKeepGoing,
    ];
    for (final l in labels) {
      expect(l, isNot(matches(RegExp('[▸▾▴]'))), reason: l);
    }
  });

  test('plan, dropped and next-up lines handle their optional parts', () {
    expect(leadPlanHeading(null), 'To-do');
    expect(leadPlanHeading('plan.md'), 'To-do from plan.md');
    expect(leadPlanQuestions(1, 'A'), 'One question · A');
    expect(leadPlanQuestions(3, 'A'), '3 questions');
    expect(leadDroppedRow('T', '10:00'), 'T · dropped by you, 10:00');
    expect(
      leadDroppedRow('T', '10:00', leadReason: 'dup'),
      "T · dropped by you, 10:00 · Orchestrator's suggestion: dup",
    );
    expect(
      leadDroppedRow('T', '10:00', byYou: false, reason: 'Its message moved'),
      'T · dropped, 10:00 · Its message moved',
    );
    expect(leadDroppedRow('T', '10:00', byYou: false), 'T · dropped, 10:00');
    expect(
      leadNextUpReason('A', '10:00'),
      'Ready now: A was the only thing it waited on. You confirmed it at 10:00.',
    );
    expect(leadNextUpReason(null, '10:00'), 'Ready now. You confirmed it at 10:00.');
  });

  test('a task name ending in s takes a bare apostrophe', () {
    expect(
      leadAnsweredItsCall('Export logs'),
      "Answered Export logs' agent: its call, within your decisions",
    );
    expect(
      leadAnsweredLine('Log export', 'keep it', 'your words 09:40'),
      "Answered Log export's agent: keep it (your words 09:40)",
    );
  });

  test('Orchestrators screen and switch copy', () {
    expect(leadErrorText('LEAD_SAME_TOOL'), 'The orchestrator already runs on that tool.');
    expect(leadErrorText('LEAD_NOT_CAPABLE'), "That tool can't be the orchestrator on this computer.");
    expect(leadsStartWith('Claude'), 'Start with Claude');
    expect(leadsLeadCell('Working', 'Codex'), 'Working · Codex');
    expect(leadsLeadCell('No orchestrator', null), 'No orchestrator');
    expect(leadsTasksCell(3, 0), '3');
    expect(leadsTasksCell(3, 1), '3 · 1 waiting on you');
    expect(
      leadSwitchBody('Codex'),
      'Codex continues in a new chat; this one moves to past chats.',
    );
    expect(leadSwitchTitle('Codex'), 'Switch this orchestrator to Codex?');
    expect(leadSwitchConfirm('Codex'), 'Switch to Codex');
  });

  test('leadRowCount joins tasks and drafts', () {
    String c(int tasks, int drafts, {bool finished = false}) =>
        leadRowCount(tasks: tasks, drafts: drafts, finished: finished);
    expect(c(2, 0), '2 tasks');
    expect(c(2, 1), '2 tasks · 1 draft');
    expect(c(1, 3), '1 task · 3 drafts');
    expect(c(0, 1), '1 draft');
    expect(c(0, 2), '2 drafts');
    expect(c(1, 0, finished: true), 'Done · 1 task');
    expect(c(3, 1, finished: true), 'Done · 3 tasks · 1 draft');
  });

  test('worker modes read Auto, Default and Full (YOLO) with a help line each', () {
    expect(
      [for (final m in LeadWorkerMode.values) leadWorkerModeLabel(m)],
      ['Auto', 'Default', 'Full (YOLO)'],
    );
    for (final m in LeadWorkerMode.values) {
      expect(leadWorkerModeHelp(m), isNotEmpty);
    }
  });

  test('worker mode help promises no Antgrid check', () {
    for (final m in LeadWorkerMode.values) {
      final help = leadWorkerModeHelp(m);
      expect(help, isNot(contains('Antgrid')));
      expect(help, isNot(contains('publish')));
    }
  });

  test('refusals read as plain sentences', () {
    expect(leadErrorText('LEAD_NOT_OPEN'), kLeadNotRunning);
    expect(leadErrorText('NOTHING_TO_MERGE'), kLeadRequestRefused);
  });

  test('the done card names the branch and the pull request link', () {
    expect(leadDoneHeader('Rate limit'), 'Rate limit is done.');
    expect(leadDoneOnBranch('feat/x'), 'The work is on feat/x');
    expect(kLeadOpenPr, 'Open pull request');
  });

  test('a panel approval line has no goal label when the request has no goal', () {
    expect(leadPanelApprovalLine(null, 'Run it?'), 'Run it?');
    expect(leadPanelApprovalLine('Merge', 'Run it?'), 'Merge · Run it?');
  });

  test('the new-branch note says the branch is made when the agent starts', () {
    final note = leadPlanNewBranchNote(2, 'feat/x', 'main');
    expect(note, contains('when its agent starts'));
    expect(note, isNot(contains('press OK')));
  });

  test('merge goals name their target; agent branches name their task', () {
    expect(leadMergeLabel(null), kLeadMerge);
    expect(leadMergeLabel('main'), 'Merge into main');
    expect(leadAgentBranchLabel('orchestrator/a', 'Fix it'), 'orchestrator/a · Fix it');
  });
}
