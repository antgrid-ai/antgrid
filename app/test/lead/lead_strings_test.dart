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
}
