import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'package:antgrid/lead/lead_strings.dart';
import 'package:antgrid/lead/lead_tasks_strings.dart';
import 'package:antgrid/models/lead_state.dart';
import 'package:antgrid/models/lead_tasks_view.dart';

import 'lead_fixtures.dart';

void main() {
  test('goal progress says what it counts', () {
    expect(leadPanelStatus('Needs you', 1, 3), 'Needs you · 1 of 3 goals done');
    expect(leadPanelStatus('Working', 0, 1), 'Working · 0 of 1 goal done');
    expect(leadStateWord(LeadTaskState.done), 'Ready for review');
  });

  test('leadErrorText maps the codes the app shows', () {
    expect(leadErrorText('LEAD_ROW_LOCKED'), kLeadRowLocked);
    expect(leadErrorText('TASK_BUSY'), kLeadTaskBusy);
    expect(leadErrorText('LEAD_DISABLED'), kLeadDisabled);
    expect(leadErrorText('TASK_FULL'), kLeadTaskFull);
    expect(leadErrorText(null), kLeadRequestRefused);
    expect(leadErrorText('SOMETHING_NEW'), kLeadRequestRefused);
  });

  test('every hand over refusal has its own words', () {
    final contracts = File('../bridge/src/lead/contracts.ts').readAsStringSync();
    final codes = [
      for (final m in RegExp(r'(HAND_OVER_[A-Z_]+):').allMatches(contracts))
        m.group(1)!,
    ];
    expect(codes, isNotEmpty);
    for (final code in [...codes, 'TOOL_NOT_WORKER_CAPABLE']) {
      expect(leadErrorText(code), isNot(kLeadRequestRefused), reason: code);
    }
  });

  test('the attached line names the worker mode only when it is known', () {
    expect(
      leadHandOverAttached(LeadWorkerMode.auto),
      contains(kLeadWorkerModeAuto),
    );
    expect(leadHandOverAttached(null), isNot(contains(kLeadWorkerModeAuto)));
  });

  test('an answered task says so', () {
    LeadTaskModel task(int? answeredAt) => LeadTaskModel.fromJson(
      leadTaskJson('a', state: 'done', noBranch: true, answeredAt: answeredAt),
    )!;
    expect(leadTaskStateWord(task(1)), 'Answered');
    expect(leadTaskStateWord(task(null)), 'Ready for review');
    expect(leadErrorText('ANSWER_NOT_FOUND'), kLeadAnswerNotFound);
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
  });

  test('leadCut keeps 200 characters', () {
    final long = 'x' * 250;
    final cut = leadCut(long, 200);
    expect(cut.length, 201);
    expect(cut.endsWith('…'), isTrue);
    expect(leadCut('short', 200), 'short');
  });

  test('toggles, counts and summaries read as the canvas does', () {
    expect(leadDecisionsCount(1), '1 decision');
    expect(leadDecisionsCount(2), '2 decisions');
    expect(leadPlanConfirmed('10:30', 1), 'You confirmed it at 10:30 · 1 question answered');
    expect(leadPlanConfirmed('10:30', 2), 'You confirmed it at 10:30 · 2 questions answered');
    expect(leadUnavailableTitle(null), 'Orchestrator unavailable');
    expect(leadUnavailableTitle('14:00'), 'Orchestrator unavailable · resets 14:00');
    expect(leadRecommendedLabel('Yes'), 'Yes (recommended)');
  });

  test('to-do sub line names only the imported file', () {
    expect(
      leadTodosSub(file: 'plan.md', time: 'today'),
      'From plan.md, imported today',
    );
    expect(leadTodosSub(file: 'plan.md', time: 'today', phone: true), 'From plan.md');
    expect(leadTodosSub(), isNull);
  });

  test('control labels carry no typed disclosure glyphs', () {
    final labels = [
      leadDecisionsToggle(2),
      kLeadDetails,
      kLeadStepIn,
      kLeadMoreProofSafeguards,
      kLeadMoreExpanded,
      leadDoneToggle(1),
      kLeadHowItsDoneHidden,
      leadRoutineToggle(1),
      leadDecisionsLink(here: 1, project: 2),
      for (final g in LeadTaskGroup.values) leadGroupHeader(g, 2),
      kLeadOpenTasks,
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

  test('Orchestrators screen cells drop the part they do not have', () {
    expect(leadsLeadCell('Working', 'Codex'), 'Working · Codex');
    expect(leadsLeadCell('No orchestrator', null), 'No orchestrator');
    expect(leadsTasksCell(3, 0), '3');
    expect(leadsTasksCell(3, 1), '3 · 1 waiting on you');
  });

  test('leadRowCount says open work, else what to review, and drafts', () {
    String? c(int open, int toReview, int drafts) =>
        leadRowCount(open: open, toReview: toReview, drafts: drafts);
    expect(c(2, 0, 0), '2 open');
    expect(c(2, 3, 0), '2 open');
    expect(c(1, 0, 3), '1 open · 3 drafts');
    expect(c(0, 0, 1), '1 draft');
    expect(c(0, 2, 0), '2 to review');
    expect(c(0, 2, 1), '2 to review · 1 draft');
    expect(c(0, 0, 0), isNull);
    expect(
      leadRowCount(open: 0, toReview: 0, drafts: 0, answered: 2),
      '2 answered',
    );
    expect(
      leadRowCount(open: 1, toReview: 0, drafts: 0, answered: 2),
      '1 open',
    );
  });

  test('a panel approval line has no goal label when the request has no goal', () {
    expect(leadPanelApprovalLine(null, 'Run it?'), 'Run it?');
    expect(leadPanelApprovalLine('Merge', 'Run it?'), 'Merge · Run it?');
  });

  test('the close preview says what goes and what stays', () {
    String? line(int r, int b, int u, int n) => leadDeletionText(
      action: 'Mark done',
      removable: r,
      branchesKept: b,
      uncommitted: u,
      notOnBranch: n,
    );
    expect(line(0, 0, 0, 0), isNull);
    const one =
        "Mark done deletes this task's copy, including files git ignores, "
        'such as .env.';
    String many(int n) => one.replaceFirst('copy', '$n copies');
    expect(line(1, 1, 0, 0), '$one The branch is kept.');
    expect(line(1, 0, 0, 0), '$one Its branch is merged, so it is deleted too.');
    expect(line(2, 2, 0, 0), '${many(2)} Their branches are kept.');
    expect(
      line(2, 0, 0, 0),
      '${many(2)} Their branches are merged, so they are deleted too.',
    );
    expect(
      line(2, 1, 0, 0),
      '${many(2)} 1 branch is kept. The other is merged, so it is deleted too.',
    );
    expect(
      line(4, 2, 0, 0),
      '${many(4)} 2 branches are kept. The other 2 are merged, so they are '
      'deleted too.',
    );
    expect(line(0, 0, 1, 0), '1 copy has uncommitted changes and is kept.');
    expect(line(0, 0, 2, 0), '2 copies have uncommitted changes and are kept.');
    expect(line(0, 0, 0, 1), '1 copy is not on a branch and is kept.');
    expect(
      line(2, 2, 1, 1),
      '${many(2)} Their branches are kept. '
      '1 copy has uncommitted changes and is kept. '
      '1 copy is not on a branch and is kept.',
    );
  });

  test('cleanup labels read in days, and never', () {
    expect(leadCleanupTrigger(LeadCleanupAfter.oneDay), 'Mark done after 1 day');
    expect(leadCleanupTrigger(LeadCleanupAfter.fiveDays), 'Mark done after 5 days');
    expect(leadCleanupTrigger(LeadCleanupAfter.never), 'Never mark done');
    expect(
      [for (final a in LeadCleanupAfter.options) leadCleanupOption(a)],
      ['1 day', '3 days', '5 days', 'Never'],
    );
    expect(
      leadMarkedDoneAfter('Dec 29'),
      'Marked done automatically after Dec 29',
    );
  });

  test('a ready row says what came of it', () {
    String line(String? result, {int m = 3}) =>
        leadReadyRowLine(result: result, n: m, m: m);
    expect(line(null), '3 of 3 goals done');
    expect(line(''), '3 of 3 goals done');
    expect(line(null, m: 0), '');
    expect(line('Timeout raised to 30s'), 'Timeout raised to 30s');
  });

  test('a ready row knows when its result already says where', () {
    expect(leadReadyRowSays('PR #397 open into main', LeadWorkPlace.pullRequest), isTrue);
    expect(leadReadyRowSays('Opened a pull request', LeadWorkPlace.pullRequest), isTrue);
    expect(leadReadyRowSays('Improved the login', LeadWorkPlace.pullRequest), isFalse);
    expect(leadReadyRowSays('Merged as 32506fef', LeadWorkPlace.merged), isTrue);
    expect(leadReadyRowSays('PR #397 pushed', LeadWorkPlace.merged), isFalse);
    expect(leadReadyRowSays('Merged, on its branch', LeadWorkPlace.branch), isFalse);
  });

  test('a finished task says where it merged and names its pull request', () {
    expect(leadReviewStatus('Ready for review', const []), 'Ready for review');
    expect(
      leadReviewStatus('Ready for review', const ['main']),
      'Ready for review · Merged into main',
    );
    expect(leadPrLabel('https://github.com/o/r/pull/41'), 'PR #41');
    expect(leadPrLabel('https://example.com/change/9'), 'Open pull request');
  });

  test('a wait on a task that is gone does not promise it will end', () {
    expect(
      leadWaitLine(const LeadWaitTaskGone('Fix login')),
      'Waited on Fix login, which was cancelled',
    );
    expect(
      leadWaitLine(const LeadWaitTaskGone(null)),
      'Waited on a task that was cancelled or removed',
    );
  });

  test('a done record says who closed it, and claims only what it holds', () {
    LeadDoneRecord r({
      String state = 'done',
      String? by = 'user',
      List<String> branches = const ['fix/a'],
      bool noBranch = false,
    }) => LeadDoneRecord.fromJson(
      leadDoneRecordJson(
        'x',
        state: state,
        closedBy: by,
        branches: branches,
        noBranch: noBranch,
      ),
    )!;
    expect(leadDoneRecordStatus(r()), 'Done · 3 of 3 goals done');
    expect(
      leadDoneRecordStatus(r(state: 'cancelled')),
      'Cancelled · 3 of 3 goals done',
    );
    expect(leadDoneRowLabel(r(), 'Dec 23'), 'Done Dec 23');
    expect(
      leadDoneRowLabel(r(by: 'timer'), 'Dec 21'),
      'Done automatically Dec 21',
    );
    // A cancelled task the timer cleared was still cancelled, not done.
    expect(
      leadDoneRowLabel(r(state: 'cancelled', by: 'timer'), 'Dec 20'),
      'Cancelled Dec 20',
    );
    const at = 'Dec 24 at 10:42';
    expect(leadDoneRecordWhen(r(), at), 'Marked done by you $at');
    expect(
      leadDoneRecordWhen(r(by: 'timer'), at),
      'Marked done automatically $at',
    );
    expect(leadDoneRecordWhen(r(by: null), at), 'Done $at');
    expect(leadDoneRecordWhen(r(state: 'cancelled'), at), 'Cancelled $at');
    expect(
      leadDoneCarryOn(r()),
      "This task's copy was deleted. To carry on, ask the orchestrator for a "
      'new task from this branch.',
    );
    for (final none in [r(branches: const []), r(noBranch: true)]) {
      expect(
        leadDoneCarryOn(none),
        'To carry on, ask the orchestrator for a new task.',
      );
    }
    expect(leadMergedInto(['main']), 'Merged into main');
  });

  test('a session of the user\'s own is never called a deleted copy', () {
    for (final (flag, state) in [
      ('handedOver', 'done'),
      ('takenBack', 'cancelled'),
    ]) {
      final record = LeadDoneRecord.fromJson({
        ...leadDoneRecordJson('x', state: state, branches: const ['fix/a']),
        flag: true,
      })!;
      expect(leadDoneCarryOn(record), leadDoneAsk(record), reason: flag);
      expect(
        leadDoneCarryOn(record.withCopiesKept(1)),
        isNot(leadDoneAsk(record)),
        reason: flag,
      );
      expect(
        leadDoneCarryOn(record.withCopiesKept(1), copiesKept: 0),
        leadDoneAsk(record),
        reason: flag,
      );
    }
  });

  test('a done record never says a copy that was kept is gone', () {
    LeadDoneRecord r(int kept, List<String> branches) => LeadDoneRecord.fromJson(
      {
        ...leadDoneRecordJson('x', branches: branches),
        'copiesKept': kept,
      },
    )!;
    expect(
      leadDoneCarryOn(r(1, ['fix/a'])),
      '1 copy of this task was kept. To carry on, ask the orchestrator for a '
      'new task from this branch.',
    );
    expect(
      leadDoneCarryOn(r(2, ['fix/a', 'fix/b', 'fix/c'])),
      '2 copies of this task were kept. To carry on, ask the orchestrator for '
      'a new task from one of these branches.',
    );
    // A copy on a detached commit is kept with no branch to name.
    expect(
      leadDoneCarryOn(r(1, const [])),
      '1 copy of this task was kept. To carry on, ask the orchestrator for a '
      'new task.',
    );
  });

  test('the no-proof card names the goal and what it expects', () {
    expect(
      leadNoProofBody('Show a clear message', 'a passing test'),
      "“Show a clear message” is not backed up by the agent's report. It should show: a passing test",
    );
    expect(
      leadNoProofBody('Show a clear message', null),
      "“Show a clear message” is not backed up by the agent's report.",
    );
    expect(
      leadNoProofBody(null, null),
      "The goal is not backed up by the agent's report.",
    );
  });

  test('the branch line says not merged only when that is known', () {
    expect(
      leadBranchStays(['fix/a'], unmerged: true),
      'The branch fix/a stays as it is, not merged.',
    );
    expect(
      leadBranchStays(['fix/a'], unmerged: false),
      'The branch fix/a stays as it is.',
    );
  });

  test('merge goals name their target; agent branches name their task', () {
    expect(leadMergeLabel(null), kLeadMerge);
    expect(leadMergeLabel('main'), 'Merge into main');
    expect(leadAgentBranchLabel('orchestrator/a', 'Fix it'), 'orchestrator/a · Fix it');
  });
}
