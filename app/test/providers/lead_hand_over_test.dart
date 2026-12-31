import 'package:antgrid/models/lead_state.dart';
import 'package:antgrid/providers/lead.dart';
import 'package:antgrid/providers/lead_hand_over.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../lead/lead_fixtures.dart';

Map<String, Object?> _handOver(
  String step, {
  String sessionId = 's1',
  Map<String, Object?>? failed,
}) => {
  'sessionId': sessionId,
  'name': 'Login fix',
  'tool': 'claude-code',
  'step': step,
  'since': 3,
  'failed': ?failed,
};

LeadStateModel _state(Map<String, Object?> handOver, {String? taskState}) =>
    leadStateFixture(
      tasks: [
        {
          ...leadTaskJson('t1', state: taskState ?? 'working'),
          'handOver': handOver,
        },
      ],
    );

Future<LeadTaskModel?> _waitingOn(LeadStateModel state, String sessionId) async {
  final c = ProviderContainer(
    overrides: [
      leadStateProvider('p').overrideWith((ref) => Stream.value(state)),
    ],
  );
  addTearDown(c.dispose);
  final provider = leadHandOverTaskProvider((
    entryId: 'p',
    sessionId: sessionId,
  ));
  final sub = c.listen(provider, (_, _) {});
  addTearDown(sub.close);
  await c.read(leadStateProvider('p').future);
  return sub.read();
}

void main() {
  test('the attached session is kept per entry until it is cleared', () {
    final c = ProviderContainer();
    addTearDown(c.dispose);
    c.read(leadAttachedSessionProvider('a').notifier).attach('s1', 'Login fix');
    expect(c.read(leadAttachedSessionProvider('a')), (
      sessionId: 's1',
      name: 'Login fix',
    ));
    expect(c.read(leadAttachedSessionProvider('b')), isNull);
    c.read(leadAttachedSessionProvider('a').notifier).clear();
    expect(c.read(leadAttachedSessionProvider('a')), isNull);
  });

  test('a task waiting to take a session is found by the session', () async {
    for (final step in ['waiting', 'restarting']) {
      final found = await _waitingOn(_state(_handOver(step)), 's1');
      expect(found?.id, 't1', reason: step);
    }
    final failed = _handOver(
      'planned',
      failed: {'code': 'HAND_OVER_FAILED', 'message': 'no'},
    );
    final found = await _waitingOn(_state(failed), 's1');
    expect(found?.handOver?.failed?.code, 'HAND_OVER_FAILED');
    expect(await _waitingOn(_state(_handOver('waiting')), 'other'), isNull);
  });

  test('nothing waits once the task stopped or the session was taken', () async {
    for (final step in ['planned', 'running', 'released', 'later_step']) {
      expect(await _waitingOn(_state(_handOver(step)), 's1'), isNull,
          reason: step);
    }
    for (final state in ['paused', 'done', 'cancelled']) {
      expect(
        await _waitingOn(
          _state(_handOver('waiting'), taskState: state),
          's1',
        ),
        isNull,
        reason: state,
      );
    }
  });

  test('a step this app does not know keeps the task', () {
    final task = _state(_handOver('later_step')).taskById('t1')!;
    expect(task.handOver?.step, LeadHandOverStep.unknown);
  });

  test('a draft, its detail, the agent and the message carry the hand over', () {
    final draft = LeadTaskModel.fromJson({
      ...leadDraftDetail('d'),
      'handOver': _handOver('planned'),
    })!;
    expect(draft.handOver?.sessionId, 's1');
    expect(draft.draft?.handOver?.name, 'Login fix');
    final worker = LeadWorkerModel.fromJson({
      ...leadWorkerJson(),
      'handedOver': true,
    })!;
    expect(worker.handedOver, isTrue);
    final message = LeadUserMessageModel.fromJson({
      ...leadUserMessageJson('m1'),
      'handOver': {'sessionId': 's1', 'name': 'Login fix'},
    })!;
    expect(message.handOver, (sessionId: 's1', name: 'Login fix'));
  });
}
