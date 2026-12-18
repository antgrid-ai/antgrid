import 'package:antgrid/models/lead_advert.dart';
import 'package:antgrid/models/lead_state.dart';
import 'package:antgrid/providers/demo_mode.dart';
import 'package:antgrid/providers/lead_summary.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

const _a = LeadAdvertSummary(
  open: true,
  status: LeadRunStatus.running,
  tasks: 1,
  unfinished: 1,
  needsYou: 0,
);
const _b = LeadAdvertSummary(
  open: true,
  status: LeadRunStatus.paused,
  tasks: 2,
  unfinished: 0,
  needsYou: 0,
);

void main() {
  late ProviderContainer c;
  setUp(() => c = ProviderContainer());
  tearDown(() => c.dispose());

  LeadSummaryController ctl() => c.read(leadSummaryProvider.notifier);

  test("setMachine replaces only that machine's entries", () {
    ctl().setMachine('M.', {'M.p': _a, 'M.q': _b});
    ctl().setMachine('N.', {'N.p': _a});
    ctl().setMachine('M.', {'M.q': _a});
    expect(c.read(leadSummaryProvider), {'M.q': _a, 'N.p': _a});
  });

  test('setLocal keeps remote entries', () {
    ctl().setMachine('M.', {'M.p': _a});
    ctl().setLocal({'local1': _b});
    ctl().setLocal({'local2': _a});
    expect(c.read(leadSummaryProvider), {'M.p': _a, 'local2': _a});
    ctl().clearLocal();
    expect(c.read(leadSummaryProvider), {'M.p': _a});
    ctl().clearMachine('M.');
    expect(c.read(leadSummaryProvider), isEmpty);
  });

  test('demo mode stays empty', () {
    c.read(demoModeProvider.notifier).set(true);
    ctl().setMachine('M.', {'M.p': _a});
    ctl().setLocal({'x': _a});
    expect(c.read(leadSummaryProvider), isEmpty);
  });
}
