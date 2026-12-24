import 'dart:io';

import 'package:antgrid/project/project_session.dart';
import 'package:antgrid/services/pending_reply.dart';
import 'package:antgrid_relay_client/antgrid_relay_client.dart'
    show SendOutcome, TransportState;
import 'package:antgrid/services/lead_service.dart';
import 'package:antgrid/services/remote_call.dart';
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

  test('an lead:state frame replaces the cached state', () async {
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

  test('a request that cannot be sent fails at once, unretried', () {
    fakeAsync((async) {
      final (t, service) = _fakeZoneService(async);
      t.forcedSendOutcome = SendOutcome.notConnected;
      Object? error;
      service.request(LeadActionKind.close).then((_) {}, onError: (Object e) {
        error = e;
      });
      async.flushMicrotasks();
      expect(error, isA<NotConnectedException>());
      expect(_requests(t), isEmpty);
      async.elapse(const Duration(seconds: 30));
      expect(_requests(t), isEmpty);
    });
  });

  test('the reply deadline starts only once the send is accepted', () {
    fakeAsync((async) {
      final (t, service) = _fakeZoneService(async);
      t.setEstablishedQuietly(false);
      Object? error;
      bool? ok;
      service.request(LeadActionKind.close).then(
        (r) {
          ok = r.ok;
        },
        onError: (Object e) {
          error = e;
        },
      );
      async.elapse(kUserActionConnectWait - const Duration(seconds: 1));
      expect(_requests(t), isEmpty);
      t.setEstablishedQuietly(true);
      async.flushMicrotasks();
      expect(_requests(t), hasLength(1));
      async.elapse(kLeadRequestTimeout - const Duration(seconds: 1));
      expect(_requests(t), hasLength(1));
      t.emit('lead:result', _result(_requests(t).single['requestId'] as String));
      async.flushMicrotasks();
      expect(error, isNull);
      expect(ok, isTrue);
    });
  });

  test('a user request waits for the machine only up to the connect wait', () {
    fakeAsync((async) {
      final (t, service) = _fakeZoneService(async);
      t.setEstablishedQuietly(false);
      Object? error;
      service.request(LeadActionKind.close).then((_) {}, onError: (Object e) {
        error = e;
      });
      async.elapse(kUserActionConnectWait);
      async.flushMicrotasks();
      expect(error, isA<NotConnectedException>());
      expect(_requests(t), isEmpty);
    });
  });

  test('a retry that cannot be sent still reads as no answer', () {
    fakeAsync((async) {
      final (t, service) = _fakeZoneService(async);
      Object? error;
      service.request(LeadActionKind.close).then((_) {}, onError: (Object e) {
        error = e;
      });
      async.flushMicrotasks();
      expect(_requests(t), hasLength(1));
      t.forcedSendOutcome = SendOutcome.notConnected;
      async.elapse(kLeadRequestTimeout);
      async.flushMicrotasks();
      expect(error, isA<LeadRequestTimeout>());
      expect(_requests(t), hasLength(1));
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

  // The chat and the Tasks tab each hold the lease, and a phone swiping between
  // them disposes one only after the other has taken it.
  test('the view stays held until its last holder lets go', () {
    fakeAsync((async) {
      final (t, service) = _fakeZoneService(async);
      final chat = Object();
      final tasks = Object();
      List<Object?> sentVisible() => [
        for (final m in _requests(t, 'view')) (m['action'] as Map)['visible'],
      ];
      service.setViewVisible(true, holder: chat);
      service.setViewVisible(true, holder: tasks);
      service.setViewVisible(false, holder: chat);
      async.flushMicrotasks();
      expect(sentVisible(), [true]);
      async.elapse(const Duration(seconds: 60));
      async.flushMicrotasks();
      expect(_viewIds(t), hasLength(2), reason: 'still refreshed');
      service.setViewVisible(false, holder: tasks);
      async.flushMicrotasks();
      expect(sentVisible().last, isFalse);
      final after = _viewIds(t).length;
      async.elapse(const Duration(minutes: 5));
      async.flushMicrotasks();
      expect(_viewIds(t), hasLength(after));
    });
  });

  test('a view lease is not held for a connection and is re-sent on up', () {
    fakeAsync((async) {
      final (t, service) = _fakeZoneService(async);
      t.setEstablishedQuietly(false);
      service.setViewVisible(true);
      async.flushMicrotasks();
      expect(_viewIds(t), isEmpty);
      t.setEstablishedQuietly(true);
      async.flushMicrotasks();
      expect(_viewIds(t), hasLength(1));
      expect((_requests(t, 'view').single['action'] as Map)['visible'], isTrue);
      service.setViewVisible(false);
      async.flushMicrotasks();
      t.setEstablishedQuietly(false);
      t.setEstablishedQuietly(true);
      async.flushMicrotasks();
      expect(
        [for (final m in _requests(t, 'view')) (m['action'] as Map)['visible']],
        [true, false],
      );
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
