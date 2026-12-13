import 'dart:async';

import 'package:antgrid/connection/supervisor_state.dart';
import 'package:antgrid/project/project_session.dart';
import 'package:antgrid/services/pending_reply.dart';
import 'package:antgrid/services/remote_call.dart';
import 'package:antgrid/storage/cached_sessions_store.dart';
import 'package:antgrid_relay_client/antgrid_relay_client.dart';
import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/fake_agent_transport.dart';
import '../helpers/prefs_test_mock.dart';

/// Holds every send until the test lets it through, so a test can sit between
/// the call and the transport's acceptance of it.
class _GatedTransport extends FakeAgentTransport {
  // Lazy: a completer made outside a fakeAsync zone schedules its callbacks on
  // the real microtask queue, which fake time never flushes.
  late final gate = Completer<void>();

  @override
  Future<SendOutcome> trySend(
    Map<String, dynamic> message, {
    String channel = 'control',
  }) async {
    await gate.future;
    return super.trySend(message, channel: channel);
  }
}

const _msg = {'type': 'thing:do', 'requestId': 'r1'};

void main() {
  late CachedSessionsStore cache;

  setUp(() async {
    useInMemoryPrefs();
    cache = await CachedSessionsStore.open();
  });

  ProjectSession build(
    FakeAgentTransport t, {
    Stream<SupervisorStatus?>? machineStatus,
  }) => ProjectSession(
    projectId: 'p',
    transport: t,
    mode: ProjectSessionMode.local,
    cachedSessionsStore: cache,
    onClose: t.dispose,
    machineStatus: machineStatus,
  );

  group('RemoteResultX', () {
    test('offersRetry is true for no-answer and refusal only', () {
      expect(const RemoteNoAnswer<int>().offersRetry, isTrue);
      expect(RemoteRefused<int>(StateError('x')).offersRetry, isTrue);
      expect(const RemoteConfirmed<int>(1).offersRetry, isFalse);
      expect(const RemoteNotSent<int>().offersRetry, isFalse);
      expect(const RemoteLostAfterSend<int>().offersRetry, isFalse);
    });

    test('valueOrThrow maps each outcome to its exception', () {
      expect(const RemoteConfirmed<int>(4).valueOrThrow(), 4);
      expect(
        () => const RemoteNotSent<int>(
          blocked: BlockReason.licenseExpired,
        ).valueOrThrow(),
        throwsA(
          isA<NotConnectedException>().having(
            (e) => e.blocked,
            'blocked',
            BlockReason.licenseExpired,
          ),
        ),
      );
      expect(
        () => const RemoteNoAnswer<int>().valueOrThrow(),
        throwsA(isA<TimeoutException>()),
      );
      final own = TimeoutException('session reply timed out');
      expect(
        () => RemoteNoAnswer<int>(error: own).valueOrThrow(),
        throwsA(same(own)),
      );
      expect(
        () => const RemoteLostAfterSend<int>().valueOrThrow(),
        throwsA(isA<SessionDownException>()),
      );
      final refusal = StateError('no');
      expect(
        () => RemoteRefused<int>(refusal).valueOrThrow(),
        throwsA(same(refusal)),
      );
    });

    test('a not-sent failure is a SessionDownException for banner suppression',
        () {
      expect(
        () => const RemoteNotSent<int>().valueOrThrow(),
        throwsA(isA<SessionDownException>()),
      );
    });
  });

  group('RemoteCall.message', () {
    test('confirms with the routed reply', () async {
      final t = FakeAgentTransport();
      final session = build(t);
      addTearDown(session.close);
      PendingReply<int>? reply;

      final future = RemoteCall(session).message<int>(
        message: _msg,
        register: (r) => reply = r,
        deadline: const Duration(seconds: 5),
      );
      await Future<void>.delayed(Duration.zero);
      reply!.complete(9);

      final result = await future;
      expect((result as RemoteConfirmed<int>).value, 9);
      expect(t.sent.last['type'], 'thing:do');
    });

    test('stamps the checkout on a checkout-variable message', () async {
      final t = FakeAgentTransport();
      final session = build(t);
      addTearDown(session.close);
      PendingReply<int>? reply;

      final future = RemoteCall(session).message<int>(
        message: {'type': 'file:read', 'path': 'a'},
        checkoutId: 'wt-1',
        register: (r) => reply = r,
        deadline: const Duration(seconds: 5),
      );
      await Future<void>.delayed(Duration.zero);
      reply!.complete(1);
      await future;

      expect(t.sent.last['checkoutId'], 'wt-1');
    });

    test('not connected with no connectWait is NotSent and sends nothing',
        () async {
      final t = FakeAgentTransport()..setEstablishedQuietly(false);
      final session = build(t);
      addTearDown(session.close);
      var registered = false;

      final result = await RemoteCall(session).message<int>(
        message: _msg,
        register: (_) => registered = true,
        deadline: const Duration(seconds: 5),
      );

      expect(result, isA<RemoteNotSent<int>>());
      expect(registered, isFalse);
      expect(t.sent.where((m) => m['type'] == 'thing:do'), isEmpty);
    });

    test('a refused send is NotSent and the reply is abandoned', () async {
      final t = FakeAgentTransport()..forcedSendOutcome = SendOutcome.failed;
      final session = build(t);
      addTearDown(session.close);
      var abandoned = 0;

      final result = await RemoteCall(session).message<int>(
        message: _msg,
        register: (_) {},
        deadline: const Duration(seconds: 5),
        onAbandon: () => abandoned++,
      );

      expect(result, isA<RemoteNotSent<int>>());
      expect(abandoned, 1);
    });

    test('the deadline starts at acceptance, not at the call', () {
      final t = _GatedTransport();
      final session = build(t);
      RemoteResult<int>? result;
      fakeAsync((async) {
        unawaited(
          RemoteCall(session)
              .message<int>(
                message: _msg,
                register: (_) {},
                deadline: const Duration(seconds: 10),
              )
              .then((r) => result = r),
        );
        // Eight seconds go by before the transport takes the frame.
        async.elapse(const Duration(seconds: 8));
        t.gate.complete();
        async.flushMicrotasks();
        // Nine more is past ten from the call, but not from acceptance.
        async.elapse(const Duration(seconds: 9));
        expect(result, isNull);

        async.elapse(const Duration(seconds: 2));
        expect(result, isA<RemoteNoAnswer<int>>());
      });
      addTearDown(session.close);
    });

    test('a send never accepted is NoAnswer after one deadline', () {
      final t = _GatedTransport();
      final session = build(t);
      final own = TimeoutException('session reply timed out');
      RemoteResult<int>? result;
      var abandoned = 0;
      var timeouts = 0;
      fakeAsync((async) {
        unawaited(
          RemoteCall(session)
              .message<int>(
                message: _msg,
                register: (_) {},
                deadline: const Duration(seconds: 10),
                onAbandon: () => abandoned++,
                onTimeout: () => timeouts++,
                timeoutError: () => own,
              )
              .then((r) => result = r),
        );
        async.elapse(const Duration(seconds: 9));
        expect(result, isNull);
        async.elapse(const Duration(seconds: 2));
      });
      addTearDown(session.close);

      expect((result as RemoteNoAnswer<int>).error, same(own));
      expect(t.noAnswerNotes, 1);
      expect(abandoned, 1);
      expect(timeouts, 1);
    });

    test('a teardown failing the reply with a service error is LostAfterSend',
        () async {
      final t = FakeAgentTransport();
      final session = build(t);
      PendingReply<int>? reply;
      // A service's dispose fails its own replies with its own error before
      // the session's down failure reaches them.
      final sub = session.downEvents.listen(
        (_) => reply?.fail(StateError('FileService disposed')),
      );
      addTearDown(sub.cancel);

      final future = RemoteCall(session).message<int>(
        message: _msg,
        register: (r) => reply = r,
        deadline: const Duration(seconds: 5),
      );
      await Future<void>.delayed(Duration.zero);
      await session.close();

      expect(await future, isA<RemoteLostAfterSend<int>>());
    });

    test('a timeout keeps the site error and probes the stream', () {
      final t = FakeAgentTransport();
      final session = build(t);
      final own = TimeoutException('session reply timed out');
      RemoteResult<int>? result;
      fakeAsync((async) {
        unawaited(
          RemoteCall(session)
              .message<int>(
                message: _msg,
                register: (_) {},
                deadline: const Duration(seconds: 10),
                timeoutError: () => own,
              )
              .then((r) => result = r),
        );
        async.elapse(const Duration(seconds: 11));
      });
      addTearDown(session.close);

      expect((result as RemoteNoAnswer<int>).error, same(own));
      expect(t.noAnswerNotes, 1);
    });

    test('a site error that is not a TimeoutException is still a no-answer',
        () {
      final t = FakeAgentTransport();
      final session = build(t);
      RemoteResult<int>? result;
      var timeouts = 0;
      fakeAsync((async) {
        unawaited(
          RemoteCall(session)
              .message<int>(
                message: _msg,
                register: (_) {},
                deadline: const Duration(seconds: 10),
                timeoutError: () => StateError('typed timeout'),
                onTimeout: () => timeouts++,
              )
              .then((r) => result = r),
        );
        async.elapse(const Duration(seconds: 11));
      });
      addTearDown(session.close);

      expect(result, isA<RemoteNoAnswer<int>>());
      expect(timeouts, 1);
    });

    test('a long deadline does not probe the stream', () {
      final t = FakeAgentTransport();
      final session = build(t);
      RemoteResult<int>? result;
      fakeAsync((async) {
        unawaited(
          RemoteCall(session)
              .message<int>(
                message: _msg,
                register: (_) {},
                deadline: const Duration(seconds: 90),
              )
              .then((r) => result = r),
        );
        async.elapse(const Duration(seconds: 91));
      });
      addTearDown(session.close);

      expect(result, isA<RemoteNoAnswer<int>>());
      expect(t.noAnswerNotes, 0);
    });

    test('a drop after acceptance is LostAfterSend', () async {
      final t = FakeAgentTransport();
      final session = build(t);
      addTearDown(session.close);

      final future = RemoteCall(session).message<int>(
        message: _msg,
        register: (_) {},
        deadline: const Duration(seconds: 5),
      );
      await Future<void>.delayed(Duration.zero);
      t.emitState(TransportState.disconnected);

      expect(await future, isA<RemoteLostAfterSend<int>>());
    });

    test('a drop before acceptance is NotSent', () async {
      final t = _GatedTransport();
      final session = build(t);
      addTearDown(session.close);

      final future = RemoteCall(session).message<int>(
        message: _msg,
        register: (_) {},
        deadline: const Duration(seconds: 5),
      );
      await Future<void>.delayed(Duration.zero);
      t.setEstablishedQuietly(false);
      t.emitState(TransportState.disconnected);
      t.gate.complete();

      expect(await future, isA<RemoteNotSent<int>>());
    });

    test('an error the router fails the reply with is Refused', () async {
      final t = FakeAgentTransport();
      final session = build(t);
      addTearDown(session.close);
      PendingReply<int>? reply;
      final refusal = StateError('agent said no');

      final future = RemoteCall(session).message<int>(
        message: _msg,
        register: (r) => reply = r,
        deadline: const Duration(seconds: 5),
      );
      await Future<void>.delayed(Duration.zero);
      reply!.fail(refusal);

      final result = await future;
      expect((result as RemoteRefused<int>).error, same(refusal));
    });

    test('connectWait resolves on up and then sends', () async {
      final t = FakeAgentTransport()..setEstablishedQuietly(false);
      final session = build(t);
      addTearDown(session.close);
      PendingReply<int>? reply;

      final future = RemoteCall(session).message<int>(
        message: _msg,
        register: (r) => reply = r,
        deadline: const Duration(seconds: 5),
        connectWait: kUserActionConnectWait,
      );
      await Future<void>.delayed(Duration.zero);
      expect(t.sent.where((m) => m['type'] == 'thing:do'), isEmpty);
      t.setEstablishedQuietly(true);
      await Future<void>.delayed(Duration.zero);
      reply!.complete(3);

      expect((await future as RemoteConfirmed<int>).value, 3);
    });

    test('connectWait that runs out is NotSent', () {
      final t = FakeAgentTransport()..setEstablishedQuietly(false);
      final session = build(t);
      RemoteResult<int>? result;
      fakeAsync((async) {
        unawaited(
          RemoteCall(session)
              .message<int>(
                message: _msg,
                register: (_) {},
                deadline: const Duration(seconds: 5),
                connectWait: kUserActionConnectWait,
              )
              .then((r) => result = r),
        );
        async.elapse(const Duration(seconds: 19));
        expect(result, isNull);
        async.elapse(const Duration(seconds: 2));
      });
      addTearDown(session.close);

      expect(result, isA<RemoteNotSent<int>>());
      expect(t.sent.where((m) => m['type'] == 'thing:do'), isEmpty);
    });

    test('a blocked machine returns at once with the reason', () async {
      final t = FakeAgentTransport()..setEstablishedQuietly(false);
      final status = StreamController<SupervisorStatus?>.broadcast();
      addTearDown(status.close);
      final session = build(t, machineStatus: status.stream);
      addTearDown(session.close);

      final future = RemoteCall(session).message<int>(
        message: _msg,
        register: (_) {},
        deadline: const Duration(seconds: 5),
        connectWait: kUserActionConnectWait,
      );
      await Future<void>.delayed(Duration.zero);
      status.add(const Blocked(BlockReason.deviceRevoked));

      final result = await future;
      expect(
        (result as RemoteNotSent<int>).blocked,
        BlockReason.deviceRevoked,
      );
    });

    test('a session closed during connectWait is NotSent', () async {
      final t = FakeAgentTransport()..setEstablishedQuietly(false);
      final session = build(t);

      final future = RemoteCall(session).message<int>(
        message: _msg,
        register: (_) {},
        deadline: const Duration(seconds: 5),
        connectWait: kUserActionConnectWait,
      );
      await Future<void>.delayed(Duration.zero);
      await session.close();

      expect(await future, isA<RemoteNotSent<int>>());
    });
  });

  group('RemoteCall.latched', () {
    test('confirms when the latch completes', () async {
      final t = FakeAgentTransport();
      final session = build(t);
      addTearDown(session.close);
      final done = Completer<void>();

      final future = RemoteCall(session).latched(
        message: _msg,
        done: done.future,
        deadline: const Duration(seconds: 5),
      );
      await Future<void>.delayed(Duration.zero);
      done.complete();

      expect(await future, isA<RemoteConfirmed<void>>());
    });

    test('a latch that errors is Refused', () async {
      final t = FakeAgentTransport();
      final session = build(t);
      addTearDown(session.close);
      final done = Completer<void>();
      final refusal = StateError('no');

      final future = RemoteCall(session).latched(
        message: _msg,
        done: done.future,
        deadline: const Duration(seconds: 5),
      );
      await Future<void>.delayed(Duration.zero);
      done.completeError(refusal);

      expect(((await future) as RemoteRefused<void>).error, same(refusal));
    });

    test('a latch failed by a session drop after acceptance is LostAfterSend',
        () async {
      final t = FakeAgentTransport();
      final session = build(t);
      addTearDown(session.close);
      final done = Completer<void>();

      final future = RemoteCall(session).latched(
        message: _msg,
        done: done.future,
        deadline: const Duration(seconds: 5),
      );
      await Future<void>.delayed(Duration.zero);
      done.completeError(const SessionDownException());

      expect(await future, isA<RemoteLostAfterSend<void>>());
    });

    test('a latch failed by a drop before acceptance is NotSent when the send '
        'is then refused', () async {
      final t = _GatedTransport();
      final session = build(t);
      addTearDown(session.close);
      final done = Completer<void>();

      final future = RemoteCall(session).latched(
        message: _msg,
        done: done.future,
        deadline: const Duration(seconds: 5),
      );
      await Future<void>.delayed(Duration.zero);
      done.completeError(const SessionDownException());
      await Future<void>.delayed(Duration.zero);
      t.forcedSendOutcome = SendOutcome.notConnected;
      t.gate.complete();

      expect(await future, isA<RemoteNotSent<void>>());
    });

    test('a latch its service fails on a drop before acceptance is NotSent '
        'when the send is then refused', () async {
      final t = _GatedTransport();
      final session = build(t);
      addTearDown(session.close);
      final done = Completer<void>();

      final future = RemoteCall(session).latched(
        message: _msg,
        done: done.future,
        deadline: const Duration(seconds: 5),
      );
      await Future<void>.delayed(Duration.zero);
      t.setEstablishedQuietly(false);
      t.emitState(TransportState.disconnected);
      await Future<void>.delayed(Duration.zero);
      done.completeError(StateError('service disposed'));
      await Future<void>.delayed(Duration.zero);
      t.gate.complete();

      expect(await future, isA<RemoteNotSent<void>>());
    });

    test('a latch its service fails on a drop before acceptance is '
        'LostAfterSend when the send is then accepted', () async {
      final t = _GatedTransport();
      final session = build(t);
      addTearDown(session.close);
      final done = Completer<void>();

      final future = RemoteCall(session).latched(
        message: _msg,
        done: done.future,
        deadline: const Duration(seconds: 5),
      );
      await Future<void>.delayed(Duration.zero);
      t.emitState(TransportState.disconnected);
      await Future<void>.delayed(Duration.zero);
      done.completeError(StateError('service disposed'));
      await Future<void>.delayed(Duration.zero);
      t.gate.complete();

      expect(await future, isA<RemoteLostAfterSend<void>>());
    });

    test('a latch failed by a timeout is NoAnswer', () async {
      final t = FakeAgentTransport();
      final session = build(t);
      addTearDown(session.close);
      final done = Completer<void>();

      final future = RemoteCall(session).latched(
        message: _msg,
        done: done.future,
        deadline: const Duration(seconds: 5),
      );
      await Future<void>.delayed(Duration.zero);
      done.completeError(TimeoutException('slow'));

      expect(await future, isA<RemoteNoAnswer<void>>());
    });

    test('the deadline starts at acceptance and ends as NoAnswer', () {
      final t = _GatedTransport();
      final session = build(t);
      final done = Completer<void>();
      RemoteResult<void>? result;
      fakeAsync((async) {
        unawaited(
          RemoteCall(session)
              .latched(
                message: _msg,
                done: done.future,
                deadline: const Duration(seconds: 10),
              )
              .then((r) => result = r),
        );
        async.elapse(const Duration(seconds: 8));
        t.gate.complete();
        async.flushMicrotasks();
        async.elapse(const Duration(seconds: 9));
        expect(result, isNull);
        async.elapse(const Duration(seconds: 2));
        // Inside fake time: the result must not wait on the call's cleanup,
        // whose subscription cancel settles on the real microtask queue.
        expect(result, isA<RemoteNoAnswer<void>>());
      });
      addTearDown(session.close);

      expect(t.noAnswerNotes, 1);
    });

    test('a send never accepted is NoAnswer after one deadline', () {
      final t = _GatedTransport();
      final session = build(t);
      final done = Completer<void>();
      RemoteResult<void>? result;
      fakeAsync((async) {
        unawaited(
          RemoteCall(session)
              .latched(
                message: _msg,
                done: done.future,
                deadline: const Duration(seconds: 10),
              )
              .then((r) => result = r),
        );
        async.elapse(const Duration(seconds: 9));
        expect(result, isNull);
        async.elapse(const Duration(seconds: 2));
        // Inside fake time: the result must not wait on the call's cleanup,
        // whose subscription cancel settles on the real microtask queue.
        expect(result, isA<RemoteNoAnswer<void>>());
      });
      addTearDown(session.close);

      expect(t.noAnswerNotes, 1);
    });

    test('a done failed after an early NotSent is not an unhandled error',
        () async {
      final t = FakeAgentTransport()..setEstablishedQuietly(false);
      final session = build(t);
      addTearDown(session.close);
      final done = Completer<void>();

      final result = await RemoteCall(session).latched(
        message: _msg,
        done: done.future,
        deadline: const Duration(seconds: 5),
      );
      done.completeError(StateError('service disposed'));
      await Future<void>.delayed(Duration.zero);

      expect(result, isA<RemoteNotSent<void>>());
    });

    test('a drop after acceptance is LostAfterSend', () async {
      final t = FakeAgentTransport();
      final session = build(t);
      addTearDown(session.close);
      final done = Completer<void>();

      final future = RemoteCall(session).latched(
        message: _msg,
        done: done.future,
        deadline: const Duration(seconds: 5),
      );
      await Future<void>.delayed(Duration.zero);
      t.emitState(TransportState.disconnected);

      expect(await future, isA<RemoteLostAfterSend<void>>());
    });

    test('a drop before acceptance is NotSent', () async {
      final t = _GatedTransport();
      final session = build(t);
      addTearDown(session.close);
      final done = Completer<void>();

      final future = RemoteCall(session).latched(
        message: _msg,
        done: done.future,
        deadline: const Duration(seconds: 5),
      );
      await Future<void>.delayed(Duration.zero);
      t.setEstablishedQuietly(false);
      t.emitState(TransportState.disconnected);
      t.gate.complete();

      expect(await future, isA<RemoteNotSent<void>>());
    });

    test('not connected is NotSent without sending', () async {
      final t = FakeAgentTransport()..setEstablishedQuietly(false);
      final session = build(t);
      addTearDown(session.close);

      final result = await RemoteCall(session).latched(
        message: _msg,
        done: Completer<void>().future,
        deadline: const Duration(seconds: 5),
      );

      expect(result, isA<RemoteNotSent<void>>());
      expect(t.sent.where((m) => m['type'] == 'thing:do'), isEmpty);
    });

    test('a refused send is NotSent', () async {
      final t = FakeAgentTransport()..forcedSendOutcome = SendOutcome.tooLarge;
      final session = build(t);
      addTearDown(session.close);

      final result = await RemoteCall(session).latched(
        message: _msg,
        done: Completer<void>().future,
        deadline: const Duration(seconds: 5),
      );

      expect(result, isA<RemoteNotSent<void>>());
    });

    test('a closed session during connectWait is NotSent', () async {
      final t = FakeAgentTransport()..setEstablishedQuietly(false);
      final session = build(t);

      final future = RemoteCall(session).latched(
        message: _msg,
        done: Completer<void>().future,
        deadline: const Duration(seconds: 5),
        connectWait: kUserActionConnectWait,
      );
      await Future<void>.delayed(Duration.zero);
      await session.close();

      expect(await future, isA<RemoteNotSent<void>>());
    });
  });

  group('RemoteCall.request', () {
    test('confirms and forwards every routing option', () async {
      final t = FakeAgentTransport()
        ..requestHandler = (_, _) => {'ok': 1};
      final session = build(t);
      addTearDown(session.close);

      final result = await RemoteCall(session).request(
        'thing.get',
        params: {'a': 1},
        deadline: RpcDeadline.heavy,
        viaOwnStream: true,
        idempotencyKey: 'k1',
      );

      expect((result as RemoteConfirmed<Map<String, dynamic>>).value, {
        'ok': 1,
      });
      expect(t.requests.single.timeout, RpcDeadline.heavy);
      expect(t.requestOptions.single.viaOwnStream, isTrue);
      expect(t.requestOptions.single.idempotencyKey, 'k1');
    });

    test('classifies each failure kind', () async {
      final t = FakeAgentTransport();
      final session = build(t);
      addTearDown(session.close);
      final call = RemoteCall(session);

      Future<RemoteResult<Map<String, dynamic>>> failWith(Object e) {
        t.requestHandler = (_, _) => throw e;
        return call.request('m');
      }

      expect(
        await failWith(RpcException('E_NOT_CONNECTED', 'x')),
        isA<RemoteNotSent<Map<String, dynamic>>>(),
      );
      expect(
        await failWith(RpcException('E_TIMEOUT', 'x')),
        isA<RemoteNoAnswer<Map<String, dynamic>>>(),
      );
      expect(
        await failWith(RpcException('E_SESSION_DOWN', 'x')),
        isA<RemoteLostAfterSend<Map<String, dynamic>>>(),
      );
      final refused = await failWith(RpcException('E_BAD_PARAMS', 'x'));
      expect(refused, isA<RemoteRefused<Map<String, dynamic>>>());
      expect(refused.offersRetry, isTrue);
    });

    test('a no-answer leaves probing to the transport', () async {
      final t = FakeAgentTransport()
        ..requestHandler = (_, _) => throw RpcException('E_TIMEOUT', 'x');
      final session = build(t);
      addTearDown(session.close);
      final call = RemoteCall(session);

      expect(await call.request('m'), isA<RemoteNoAnswer<Object?>>());
      await call.request('m', deadline: const Duration(seconds: 20));
      await call.request('m', viaOwnStream: true);
      await call.request('m', deadline: RpcDeadline.long);

      expect(t.noAnswerNotes, 0);
    });

    test('not connected is NotSent and issues no request', () async {
      final t = FakeAgentTransport()..setEstablishedQuietly(false);
      final session = build(t);
      addTearDown(session.close);

      final result = await RemoteCall(session).request('m');

      expect(result, isA<RemoteNotSent<Map<String, dynamic>>>());
      expect(t.requests, isEmpty);
    });

    test('connectWait resolves on up', () async {
      final t = FakeAgentTransport()
        ..setEstablishedQuietly(false)
        ..requestHandler = (_, _) => {'ok': true};
      final session = build(t);
      addTearDown(session.close);

      final future = RemoteCall(session).request(
        'm',
        connectWait: kUserActionConnectWait,
      );
      await Future<void>.delayed(Duration.zero);
      expect(t.requests, isEmpty);
      t.setEstablishedQuietly(true);

      expect(await future, isA<RemoteConfirmed<Map<String, dynamic>>>());
    });
  });

  group('remoteRequest', () {
    test('confirms on an established transport', () async {
      final t = FakeAgentTransport()
        ..requestHandler = (_, _) => {'n': 2};

      final result = await remoteRequest(t, 'm', idempotencyKey: 'k');

      expect((result as RemoteConfirmed<Map<String, dynamic>>).value['n'], 2);
      expect(t.requestOptions.single.idempotencyKey, 'k');
    });

    test('not established with no connectWait is NotSent', () async {
      final t = FakeAgentTransport()..setEstablishedQuietly(false);

      final result = await remoteRequest(t, 'm');

      expect(result, isA<RemoteNotSent<Map<String, dynamic>>>());
      expect(t.requests, isEmpty);
    });

    test('connectWait resolves when the transport establishes', () async {
      final t = FakeAgentTransport()
        ..setEstablishedQuietly(false)
        ..requestHandler = (_, _) => {'n': 1};

      final future = remoteRequest(t, 'm', connectWait: kUserActionConnectWait);
      await Future<void>.delayed(Duration.zero);
      t.setEstablishedQuietly(true);

      expect(await future, isA<RemoteConfirmed<Map<String, dynamic>>>());
    });

    test('connectWait that runs out is NotSent', () {
      final t = FakeAgentTransport()..setEstablishedQuietly(false);
      RemoteResult<Map<String, dynamic>>? result;
      fakeAsync((async) {
        unawaited(
          remoteRequest(
            t,
            'm',
            connectWait: kUserActionConnectWait,
          ).then((r) => result = r),
        );
        async.elapse(const Duration(seconds: 21));
      });

      expect(result, isA<RemoteNotSent<Map<String, dynamic>>>());
    });

    test('a wait watching machine status hands back its result in fake time',
        () {
      final t = FakeAgentTransport()..setEstablishedQuietly(false);
      RemoteResult<Map<String, dynamic>>? result;
      fakeAsync((async) {
        final status = StreamController<SupervisorStatus?>.broadcast();
        unawaited(
          remoteRequest(
            t,
            'm',
            connectWait: kUserActionConnectWait,
            machineStatus: status.stream,
          ).then((r) => result = r),
        );
        async.elapse(const Duration(seconds: 21));
        expect(result, isA<RemoteNotSent<Map<String, dynamic>>>());
        unawaited(status.close());
      });
    });

    test('a blocked machine returns at once with the reason', () async {
      final t = FakeAgentTransport()..setEstablishedQuietly(false);
      final status = StreamController<SupervisorStatus?>.broadcast();
      addTearDown(status.close);

      final future = remoteRequest(
        t,
        'm',
        connectWait: kUserActionConnectWait,
        machineStatus: status.stream,
      );
      await Future<void>.delayed(Duration.zero);
      status.add(const Blocked(BlockReason.licenseExpired));

      final result = await future;
      expect(
        (result as RemoteNotSent<Map<String, dynamic>>).blocked,
        BlockReason.licenseExpired,
      );
    });

    test('a transport disposed while waiting is NotSent', () async {
      final t = FakeAgentTransport()..setEstablishedQuietly(false);

      final future = remoteRequest(t, 'm', connectWait: kUserActionConnectWait);
      await Future<void>.delayed(Duration.zero);
      await t.dispose();

      expect(await future, isA<RemoteNotSent<Map<String, dynamic>>>());
    });

    test('a control-plane no-answer is reported, never probed', () async {
      final t = FakeAgentTransport()
        ..requestHandler = (_, _) => throw RpcException('E_TIMEOUT', 'x');

      final result = await remoteRequest(t, 'm');

      expect(result, isA<RemoteNoAnswer<Map<String, dynamic>>>());
      expect(t.noAnswerNotes, 0);
    });
  });
}
