import 'dart:io';

import 'package:antgrid/project/project_session.dart';
import 'package:antgrid/services/pending_reply.dart';
import 'package:antgrid_relay_client/antgrid_relay_client.dart' show TransportState;
import 'package:antgrid/services/lead_service.dart';
import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/fake_agent_transport.dart';
import '../helpers/fake_project_session.dart';
import '../helpers/prefs_test_mock.dart';
import '../lead/lead_fixtures.dart';

List<Map<String, dynamic>> _requests(FakeAgentTransport t, [String? kind]) => [
  for (final m in t.sent)
    if (m['type'] == 'lead:request' &&
        (kind == null || (m['action'] as Map)['kind'] == kind))
      m,
];

/// Built inside the fake zone: stream delivery runs in the zone that created
/// the transport and listened, so the whole chain has to live there for a
/// timed test to see frames at all.
(FakeAgentTransport, LeadService) _fakeZoneService(FakeAsync async) {
  final t = FakeAgentTransport();
  ProjectSession? session;
  newFakeProjectSession(t).then((s) => session = s);
  async.flushMicrotasks();
  return (t, LeadService.fromSession(session!));
}

Set<Object?> _viewIds(FakeAgentTransport t) => {
  for (final m in _requests(t, 'view')) m['requestId'],
};

Map<String, dynamic> _result(String requestId, {bool ok = true, Map? result}) =>
    {
      'projectId': 'p',
      'requestId': requestId,
      'ok': ok,
      'result': ?result,
      if (!ok) 'error': {'code': 'TASK_BUSY', 'message': 'busy'},
    };

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(useInMemoryPrefs);

  late FakeAgentTransport t;
  late ProjectSession session;
  late LeadService service;

  setUp(() async {
    t = FakeAgentTransport();
    session = await newFakeProjectSession(t);
    service = LeadService.fromSession(session);
  });
  tearDown(() async {
    await service.dispose();
  });

  test('a lead:state frame replaces the cached state', () async {
    t.emit('lead:state', leadStateFrame([leadTaskSummary('1'), leadTaskSummary('2')]));
    await Future<void>.delayed(Duration.zero);
    expect(service.currentState!.tasks, hasLength(2));
    t.emit('lead:state', leadStateFrame([leadTaskSummary('2')]));
    await Future<void>.delayed(Duration.zero);
    expect(service.currentState!.tasks.map((x) => x.id), ['2']);
  });

  test('request correlates the result by requestId', () async {
    final f = service.request(LeadActionKind.pauseLead);
    await Future<void>.delayed(Duration.zero);
    final sent = _requests(t).single;
    t.emit('lead:result', _result('other'));
    t.emit('lead:result', _result(sent['requestId'] as String));
    final r = await f;
    expect(r.ok, isTrue);
    expect((sent['action'] as Map)['kind'], 'pause_lead');
  });

  test('a timed-out request is sent again with the same requestId', () {
    fakeAsync((async) {
      final (t, service) = _fakeZoneService(async);
      bool? ok;
      service.request(LeadActionKind.say, {'text': 'hi'}).then((r) => ok = r.ok);
      async.elapse(const Duration(seconds: 15));
      async.flushMicrotasks();
      final sent = _requests(t);
      expect(sent, hasLength(2));
      expect(sent[0]['requestId'], sent[1]['requestId']);
      expect(sent[0]['action'], sent[1]['action']);
      t.emit('lead:result', _result(sent[0]['requestId'] as String));
      async.elapse(const Duration(milliseconds: 100));
      expect(ok, isTrue);
    });
  });

  test('a reply to the first send completes the retried call', () {
    fakeAsync((async) {
      final (t, service) = _fakeZoneService(async);
      var completions = 0;
      service.request(LeadActionKind.close).then((_) => completions++);
      async.elapse(const Duration(seconds: 16));
      async.flushMicrotasks();
      expect(_requests(t), hasLength(2));
      t.emit('lead:result', _result(_requests(t).first['requestId'] as String));
      async.elapse(const Duration(milliseconds: 100));
      expect(completions, 1);
    });
  });

  test('request times out with LeadRequestTimeout after the retry', () {
    fakeAsync((async) {
      final (t, service) = _fakeZoneService(async);
      Object? error;
      service.request(LeadActionKind.close).then((_) {}, onError: (Object e) {
        error = e;
      });
      async.elapse(const Duration(seconds: 30));
      async.flushMicrotasks();
      expect(_requests(t), hasLength(2));
      expect(error, isA<LeadRequestTimeout>());
    });
  });

  test('a session down is not retried', () async {
    final f = service.request(LeadActionKind.close);
    final expectation = expectLater(f, throwsA(isA<SessionDownException>()));
    await Future<void>.delayed(Duration.zero);
    t.emitState(TransportState.disconnected);
    await expectation;
    expect(_requests(t), hasLength(1));
  });

  test('a late result after the timeout is ignored', () {
    fakeAsync((async) {
      final (t, service) = _fakeZoneService(async);
      Object? error;
      service.request(LeadActionKind.close).then((_) {}, onError: (Object e) {
        error = e;
      });
      async.elapse(const Duration(seconds: 30));
      async.flushMicrotasks();
      expect(error, isA<LeadRequestTimeout>());
      t.emit('lead:result', _result(_requests(t).first['requestId'] as String));
      async.elapse(const Duration(milliseconds: 100));
    });
  });

  test('getTask parses the detail and returns null on a refusal', () async {
    final ok = service.getTask('d1');
    await Future<void>.delayed(Duration.zero);
    var id = _requests(t, 'get_task').last['requestId'] as String;
    t.emit('lead:result', _result(id, result: leadDraftDetail('d1')));
    expect((await ok)?.id, 'd1');

    final refused = service.getTask('d2');
    await Future<void>.delayed(Duration.zero);
    id = _requests(t, 'get_task').last['requestId'] as String;
    t.emit('lead:result', _result(id, ok: false));
    expect(await refused, isNull);
  });

  test('setViewVisible refreshes every 60 s and stops when hidden', () {
    fakeAsync((async) {
      final (t, service) = _fakeZoneService(async);
      service.setViewVisible(true);
      service.setViewVisible(true);
      async.flushMicrotasks();
      expect(_viewIds(t), hasLength(1));
      async.elapse(const Duration(seconds: 60));
      async.flushMicrotasks();
      expect(_viewIds(t), hasLength(2));
      service.setViewVisible(false);
      async.flushMicrotasks();
      final afterHide = _viewIds(t).length;
      async.elapse(const Duration(minutes: 5));
      async.flushMicrotasks();
      expect(_viewIds(t), hasLength(afterHide));
      expect((_requests(t, 'view').last['action'] as Map)['visible'], isFalse);
    });
  });

  test('dispose fails pending requests', () async {
    final f = service.request(LeadActionKind.close);
    final expectation = expectLater(f, throwsA(isA<SessionDownException>()));
    await Future<void>.delayed(Duration.zero);
    await service.dispose();
    await expectation;
    expect(() => service.request(LeadActionKind.close), throwsStateError);
  });

  test('LeadActionKind covers every LeadActionSchema kind', () {
    final source = File('../bridge/src/lead/contracts.ts').readAsStringSync();
    final start = source.indexOf('export const LeadActionSchema');
    expect(start, isNonNegative, reason: 'LeadActionSchema not found');
    final end = source.indexOf('export type LeadAction ', start);
    expect(end, greaterThan(start));
    final kinds = {
      for (final m in RegExp(
        r'kind:\s*z\.literal\("([a-z_]+)"\)',
      ).allMatches(source.substring(start, end)))
        m.group(1)!,
    };
    expect(kinds, isNotEmpty);
    expect(LeadActionKind.all, kinds);
  });
}
