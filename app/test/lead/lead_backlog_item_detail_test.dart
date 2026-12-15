// A backlog item is not in the frame's task list, so its review reads the task
// through the real provider chain rather than a stubbed detail.
import 'package:antgrid/lead/lead_ui_api.dart';
import 'package:antgrid/project/project_session_registry.dart';
import 'package:antgrid/providers/agent_transport.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/fake_agent_transport.dart';
import '../helpers/fake_project_session.dart';
import '../helpers/prefs_test_mock.dart';
import 'lead_fixtures.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(useInMemoryPrefs);

  test('focusedLeadTaskDetailProvider fetches a backlog item with get_task', () async {
    final t = FakeAgentTransport();
    final c = ProviderContainer(
      overrides: [
        projectSessionFactoryProvider.overrideWithValue(
          (ref, id) async => newFakeProjectSession(t, projectId: id),
        ),
        selectedRegistrationIdProvider.overrideWithValue('p'),
        focusedLeadSupportedProvider.overrideWithValue(true),
      ],
    );
    addTearDown(c.dispose);
    await c.read(projectSessionProvider('p').future);
    c.listen(focusedLeadStateProvider, (_, _) {});
    c.listen(focusedLeadTaskDetailProvider('b1'), (_, _) {});

    final frame = leadStateFrame([]);
    frame['backlog'] = leadBacklogJson(
      items: [leadBacklogItemJson('b1', confirmedAt: 1, digest: 'dg1')],
    );
    t.emit('lead:state', frame);
    for (var i = 0; i < 5; i++) {
      await Future<void>.delayed(Duration.zero);
    }

    final requests = [
      for (final m in t.sent)
        if (m['type'] == 'lead:request' &&
            (m['action'] as Map)['kind'] == 'get_task')
          m,
    ];
    expect(requests, hasLength(1));
    expect((requests.single['action'] as Map)['taskId'], 'b1');

    t.emit('lead:result', {
      'projectId': 'p',
      'requestId': requests.single['requestId'],
      'ok': true,
      'result': leadDraftJson(id: 'b1'),
    });
    for (var i = 0; i < 5; i++) {
      await Future<void>.delayed(Duration.zero);
    }

    final detail = c.read(focusedLeadTaskDetailProvider('b1'));
    expect(detail.value?.id, 'b1');
    expect(
      c.read(focusedLeadStateProvider)!.backlog.items.single.digest,
      'dg1',
    );
  });
}
