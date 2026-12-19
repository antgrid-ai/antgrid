import 'package:antgrid/providers/pending_lead_task.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('takeFor returns and clears only a matching session', () {
    final container = ProviderContainer();
    addTearDown(container.dispose);
    final ctl = container.read(pendingLeadTaskProvider.notifier);
    const task = PendingLeadTask(entryId: 'e', sessionId: 's1', taskId: 't1');

    expect(ctl.takeFor('s1'), isNull);
    ctl.set(task);
    expect(ctl.takeFor('s2'), isNull);
    expect(container.read(pendingLeadTaskProvider), task);
    expect(ctl.takeFor('s1'), task);
    expect(container.read(pendingLeadTaskProvider), isNull);
    expect(ctl.takeFor('s1'), isNull);
  });
}
