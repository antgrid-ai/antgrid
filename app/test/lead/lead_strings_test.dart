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
}
