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
      'LEAD_NOT_OPEN': "The lead isn't running.",
      'APPROVE_ONCE_ONLY': 'This one can only be approved once.',
      'LEAD_STORE_UNREADABLE': "The lead's data couldn't be read.",
      'ANSWER_IS_OPTION_NUMBER': 'Pick that option instead of typing its number.',
      'BASE_NOT_FOUND': 'That branch no longer exists. Pick another one.',
      'BASE_REQUIRED': 'Pick the branch this task merges into.',
    };
    table.forEach((code, text) => expect(leadErrorText(code), text));
    expect(leadErrorText('SOMETHING_ELSE'), "The lead couldn't do that.");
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

  test('base_blocked bodies cover every reason', () {
    String body(String r) =>
        leadBaseBlockedBody(r, base: 'development', path: 'C:/other');
    expect(
      body('BASE_DIRTY'),
      'Your project folder has uncommitted changes. Commit or stash them, then retry.',
    );
    expect(
      body('BASE_MOVED'),
      'development changed while merging. Retry to merge again.',
    );
    expect(
      body('BASE_CHECKED_OUT_ELSEWHERE'),
      'development is checked out in another folder (C:/other). Switch it there, then retry.',
    );
    expect(
      body('NOT_FAST_FORWARD'),
      'development has new commits. The lead will bring them in first.',
    );
    expect(
      body('INTEGRATE_FAILED'),
      "Git couldn't merge it. Retry, or check the project folder.",
    );
    expect(body('INTERRUPTED'), 'Antgrid closed while merging. Retry to finish.');
    expect(body('busy'), 'Git is busy in your project folder. Retry in a moment.');
    expect(
      body('git_settings_changed'),
      "A test run changed this copy's Git settings or hooks. Check them, then retry.",
    );
    expect(
      body('final_check_failed'),
      'Tests failed on development after the merge. The lead will fix it forward.',
    );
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
    expect(leadErrorText('UNKNOWN_LANDING'), kLeadGone);
    expect(leadErrorText('UNKNOWN_QUESTION'), kLeadGone);
    expect(leadErrorText('PLAN_NOT_WAITING'), 'That plan changed. Look at the newest one.');
    expect(leadErrorText('PLAN_QUESTION_OPEN'), 'Answer the question first.');
    expect(leadErrorText('BACKLOG_FULL'), 'The backlog is full. Drop some items first.');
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
    expect(leadErrorText('NO_REMOTE'), 'This project has no remote to push to.');
    expect(
      leadErrorText('LANDING_MOVED'),
      'That branch was changed outside Antgrid. Check it before opening a pull request.',
    );
    expect(leadErrorText('LANDING_NOT_READY'), 'Work is still landing on that branch.');
    expect(leadErrorText('LANDING_PUBLISHED'), 'That branch already has a pull request.');
    expect(leadErrorText('PUBLISH_TASK'), 'This task only opens the pull request.');
  });

  test('leadStripCollapsed says task once and counts what is up next', () {
    expect(leadStripCollapsed(1, 0, phone: false), '1 task ▸');
    expect(leadStripCollapsed(3, 0, phone: false), '3 tasks ▸');
    expect(leadStripCollapsed(1, 0, phone: true, upNext: 2), '1 task · 2 up next ▾');
    expect(
      leadStripCollapsed(3, 1, phone: false, open: true, upNext: 4),
      '3 tasks · 1 needs you · 4 up next ▾',
    );
    expect(leadStripCollapsed(3, 2, phone: true), '3 tasks · 2 need you ▾');
  });

  test('toggles, counts and summaries read as the canvas does', () {
    expect(leadUpNextToggle(3, open: true), '3 up next ▾');
    expect(leadUpNextToggle(3, open: false), '3 up next ▸');
    expect(leadDroppedToggle(2, open: true), 'Dropped · 2 ▾');
    expect(leadDecisionsCount(1), '1 decision');
    expect(leadDecisionsCount(2), '2 decisions');
    expect(leadPlanConfirmed('10:30', 1), 'You confirmed it at 10:30 · 1 question answered');
    expect(leadPlanConfirmed('10:30', 2), 'You confirmed it at 10:30 · 2 questions answered');
    expect(leadHandOffSummary(1, 'main'), '1 task landed on main');
    expect(leadHandOffSummary(2, 'main'), '2 tasks landed on main');
    expect(leadUnavailableTitle(null), 'Lead unavailable');
    expect(leadUnavailableTitle('14:00'), 'Lead unavailable · resets 14:00');
    expect(leadRecommendedLabel('Yes'), 'Yes (recommended)');
    expect(kLeadLandsOnPrefix, 'Lands on ');
    expect(kLeadLandsOnLabel, 'Lands on');
  });

  test('backlog sub line varies with file and form factor', () {
    expect(
      leadBacklogSub(file: 'plan.md', time: 'today', running: 1, upNext: 2),
      'From plan.md, imported today · 1 running · 2 up next',
    );
    expect(
      leadBacklogSub(file: 'plan.md', time: 'today', running: 1, upNext: 2, phone: true),
      'From plan.md · 1 running · 2 up next',
    );
    expect(leadBacklogSub(running: 0, upNext: 5), '0 running · 5 up next');
    expect(leadUpNextHeading(2), 'Up next · 2 · drag to reorder');
    expect(leadUpNextHeading(2, phone: true), 'Up next · 2 · hold ⋮⋮ to reorder');
  });

  test('plan, dropped and next-up lines handle their optional parts', () {
    expect(leadPlanHeading(null), 'Backlog');
    expect(leadPlanHeading('plan.md'), 'Backlog from plan.md');
    expect(leadPlanQuestions(1, 'A'), 'One question · A');
    expect(leadPlanQuestions(3, 'A'), '3 questions');
    expect(leadDroppedRow('T', '10:00'), 'T · dropped by you, 10:00');
    expect(
      leadDroppedRow('T', '10:00', leadReason: 'dup'),
      "T · dropped by you, 10:00 · Lead's suggestion: dup",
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

  test('stuck and first-run copy', () {
    expect(
      kLeadStuckBody,
      'The lead changed course and the task still made no progress, so it stopped and is asking you.',
    );
    expect(
      kLeadFirstRunSub,
      'The lead decides what gets done and checks it. Its agents plan and make the changes.',
    );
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

  test('worker modes read Ask, Auto and Full access with a help line each', () {
    expect(
      [for (final m in LeadWorkerMode.values) leadWorkerModeLabel(m)],
      ['Ask', 'Auto', 'Full access'],
    );
    for (final m in LeadWorkerMode.values) {
      expect(leadWorkerModeHelp(m), isNotEmpty);
    }
    expect(leadMergeInto('development'), 'Merge into development');
  });

  test('worker mode help does not promise publishing asks for every agent', () {
    for (final m in [LeadWorkerMode.auto, LeadWorkerMode.full]) {
      final help = leadWorkerModeHelp(m);
      expect(help, contains('Claude asks before publishing'));
      expect(help, contains('Codex'));
      expect(help, isNot(contains('publishing still asks')));
    }
  });

  test('merge refusals read as plain sentences', () {
    expect(leadErrorText('NOTHING_TO_MERGE'), 'This work is already on the base branch.');
    expect(leadErrorText('LEAD_NOT_OPEN'), kLeadNotRunning);
  });
}
