import 'dart:async';

import 'package:antgrid_relay_client/antgrid_relay_client.dart';
import 'package:test/test.dart';

/// A [BufferedAgentTransport] whose send is scripted, so the request path is
/// exercised without a socket.
class _Transport extends BufferedAgentTransport {
  final List<Map<String, dynamic>> sentFrames = [];
  final List<RequestFailure> failures = [];
  Future<SendOutcome> Function(Map<String, dynamic> frame)? script;

  @override
  bool get isLocal => false;

  @override
  Future<void> connect() async => setState(TransportState.connected);

  void disconnect() => setState(TransportState.disconnected);

  @override
  Future<void> send(
    Map<String, dynamic> message, {
    String channel = 'control',
  }) async {
    sentFrames.add(message);
  }

  @override
  Future<SendOutcome> trySend(
    Map<String, dynamic> message, {
    String channel = 'control',
  }) async {
    sentFrames.add(message);
    final s = script;
    return s == null ? SendOutcome.accepted : s(message);
  }

  @override
  void noteRequestFailed(RequestFailure failure) => failures.add(failure);

  void reply(String requestId, Map<String, dynamic> result) {
    dispatchDecoded({
      'type': 'response',
      'requestId': requestId,
      'ok': true,
      'result': result,
    }, 'control');
  }

  @override
  Future<void> dispose() async {
    failAllPending();
    clearHydrators();
    await outbound.close();
    await stateController.close();
  }
}

/// Keeps the base [BufferedAgentTransport.trySend].
class _Plain extends BufferedAgentTransport {
  final List<Map<String, dynamic>> sentFrames = [];
  bool failSend = false;

  @override
  bool get isLocal => false;

  @override
  Future<void> connect() async => setState(TransportState.connected);

  @override
  Future<void> send(
    Map<String, dynamic> message, {
    String channel = 'control',
  }) async {
    if (failSend) throw StateError('closed');
    sentFrames.add(message);
  }

  @override
  Future<void> dispose() async {
    clearHydrators();
    await outbound.close();
    await stateController.close();
  }
}

/// A transport whose request throws a fixed non-RPC error.
class _Throwing extends _Transport {
  _Throwing(this.error);
  final Object error;

  @override
  Future<Map<String, dynamic>> request(
    String method, {
    Map<String, dynamic>? params,
    Duration timeout = RpcDeadline.fast,
    bool viaOwnStream = false,
    String? idempotencyKey,
  }) async => throw error;
}

Future<void> _tick() => Future<void>.delayed(Duration.zero);

void main() {
  late _Transport transport;

  setUp(() async {
    transport = _Transport();
    await transport.connect();
  });
  tearDown(() => transport.dispose());

  Future<Object?> errorOf(Future<Object?> f) async {
    try {
      await f;
    } catch (e) {
      return e;
    }
    return null;
  }

  test('an unestablished request fails at once, without sending', () async {
    transport.disconnect();
    final watch = Stopwatch()..start();
    final error = await errorOf(transport.request('m'));
    expect(error, isA<RpcException>());
    expect((error as RpcException).code, 'E_NOT_CONNECTED');
    expect(watch.elapsedMilliseconds, lessThan(500));
    expect(transport.sentFrames, isEmpty);
    expect(transport.pending, isEmpty);
    expect(transport.failures.single.sent, isFalse);
    expect(transport.failures.single.kind, RpcFailureKind.notSent);
  });

  test('a dropped send is E_NOT_CONNECTED', () async {
    transport.script = (_) async => SendOutcome.notConnected;
    final error = await errorOf(transport.request('m'));
    expect((error as RpcException).code, 'E_NOT_CONNECTED');
    expect(transport.pending, isEmpty);
    expect(transport.failures.single.sent, isFalse);
  });

  test('an oversized send is E_REQUEST_TOO_LARGE', () async {
    transport.script = (_) async => SendOutcome.tooLarge;
    final error = await errorOf(transport.request('m'));
    expect((error as RpcException).code, 'E_REQUEST_TOO_LARGE');
    expect(transport.failures.single.kind, RpcFailureKind.notSent);
  });

  test('a failed send is E_SEND_FAILED', () async {
    transport.script = (_) async => SendOutcome.failed;
    final error = await errorOf(transport.request('m'));
    expect((error as RpcException).code, 'E_SEND_FAILED');
  });

  test('a throwing sender is E_SEND_FAILED', () async {
    final error = await errorOf(
      transport.requestVia(
        'm',
        timeout: const Duration(seconds: 1),
        sender: (_) async => throw StateError('boom'),
      ),
    );
    expect((error as RpcException).code, 'E_SEND_FAILED');
    expect(transport.pending, isEmpty);
  });

  test('the timeout starts once the send is accepted', () async {
    transport.script = (frame) async {
      await Future<void>.delayed(const Duration(milliseconds: 250));
      Timer(const Duration(milliseconds: 150), () {
        transport.reply(frame['requestId'] as String, {'ok': 1});
      });
      return SendOutcome.accepted;
    };
    // 250 ms of sending plus 150 ms of waiting exceeds the 300 ms budget, so
    // this only succeeds if the clock started at acceptance.
    final result = await transport.request(
      'm',
      timeout: const Duration(milliseconds: 300),
    );
    expect(result, {'ok': 1});
    expect(transport.failures, isEmpty);
  });

  test('a send never accepted times out after the same budget, as no answer',
      () async {
    final held = Completer<SendOutcome>();
    transport.script = (_) => held.future;
    final watch = Stopwatch()..start();
    final error = await errorOf(
      transport.request('m', timeout: const Duration(milliseconds: 60)),
    );
    expect((error as RpcException).code, 'E_TIMEOUT');
    expect(watch.elapsedMilliseconds, lessThan(1000));
    expect(transport.pending, isEmpty);
    final failure = transport.failures.single;
    expect(failure.sent, isFalse);
    expect(failure.kind, RpcFailureKind.noAnswer);
    expect(failure.requestId, transport.sentFrames.single['requestId']);
    // The send settling later changes nothing.
    held.complete(SendOutcome.accepted);
    await _tick();
    expect(transport.failures, hasLength(1));
  });

  test('an unanswered request times out and is reported as sent', () async {
    final error = await errorOf(
      transport.request('m', timeout: const Duration(milliseconds: 40)),
    );
    expect((error as RpcException).code, 'E_TIMEOUT');
    expect(transport.pending, isEmpty);
    final failure = transport.failures.single;
    expect(failure.sent, isTrue);
    expect(failure.kind, RpcFailureKind.noAnswer);
    expect(failure.method, 'm');
    expect(failure.route, 'stream');
    expect(failure.replyBytes, isNull);
  });

  test('the frame carries deadlineMs and the idempotency key', () async {
    final future = transport.request(
      'm',
      params: {'a': 1},
      timeout: const Duration(seconds: 7),
      idempotencyKey: 'key-1',
    );
    await _tick();
    final frame = transport.sentFrames.single;
    expect(frame['type'], 'request');
    expect(frame['method'], 'm');
    expect(frame['params'], {'a': 1});
    expect(frame['deadlineMs'], 7000);
    expect(frame['idempotencyKey'], 'key-1');
    expect(frame['id'], frame['requestId']);
    transport.reply(frame['requestId'] as String, const {});
    await future;
  });

  test('the idempotency key is omitted when none is given', () async {
    final future = transport.request('m');
    await _tick();
    final frame = transport.sentFrames.single;
    expect(frame.containsKey('idempotencyKey'), isFalse);
    expect(frame['deadlineMs'], 10000);
    transport.reply(frame['requestId'] as String, const {});
    await future;
  });

  test('a custom request id and sender are honoured', () async {
    Map<String, dynamic>? seen;
    final future = transport.requestVia(
      'm',
      timeout: const Duration(seconds: 1),
      requestId: 'rpc-abc-1',
      route: 'rpc',
      sender: (frame) async {
        seen = frame;
        return SendOutcome.accepted;
      },
    );
    await _tick();
    expect(seen!['requestId'], 'rpc-abc-1');
    expect(transport.pending.keys, ['rpc-abc-1']);
    transport.reply('rpc-abc-1', {'v': 2});
    expect(await future, {'v': 2});
  });

  test('a reply that races the send acceptance is returned', () async {
    final result = await transport.requestVia(
      'm',
      timeout: const Duration(seconds: 1),
      sender: (frame) async {
        transport.reply(frame['requestId'] as String, {'fast': true});
        return SendOutcome.accepted;
      },
    );
    expect(result, {'fast': true});
  });

  test(
    'failAllPending while the sender awaits fails with the right code '
    'and leaves no unhandled error',
    () async {
      final gate = Completer<SendOutcome>();
      final future = transport.requestVia(
        'm',
        timeout: const Duration(seconds: 1),
        sender: (_) => gate.future,
      );
      final outcome = errorOf(future);
      await _tick();
      transport.failAllPending(code: 'E_SESSION_DOWN', message: 'down');
      await _tick();
      gate.complete(SendOutcome.notConnected);
      final error = await outcome;
      expect((error as RpcException).code, 'E_NOT_CONNECTED');
      expect(transport.failures, hasLength(1));
      await _tick();
    },
  );

  test('failAllPending during an accepted send surfaces its code', () async {
    final gate = Completer<SendOutcome>();
    final outcome = errorOf(
      transport.requestVia(
        'm',
        timeout: const Duration(seconds: 1),
        sender: (_) => gate.future,
      ),
    );
    await _tick();
    transport.failAllPending(code: 'E_SESSION_DOWN', message: 'down');
    gate.complete(SendOutcome.accepted);
    final error = await outcome;
    expect((error as RpcException).code, 'E_SESSION_DOWN');
    final failure = transport.failures.single;
    expect(failure.sent, isTrue);
    expect(failure.kind, RpcFailureKind.lostAfterSend);
  });

  test('a bridge refusal is reported once as an application failure', () async {
    final future = transport.request('m');
    await _tick();
    final id = transport.sentFrames.single['requestId'] as String;
    transport.dispatchDecoded({
      'type': 'response',
      'requestId': id,
      'ok': false,
      'error': {'code': 'E_BAD_PARAMS', 'message': 'no'},
    }, 'control');
    final error = await errorOf(future);
    expect((error as RpcException).code, 'E_BAD_PARAMS');
    expect(transport.failures.single.kind, RpcFailureKind.application);
    expect(transport.failures.single.sent, isTrue);
  });

  group('requestWithOutcome', () {
    test('maps a dropped send to notSent', () async {
      transport.script = (_) async => SendOutcome.notConnected;
      final result = await transport.requestWithOutcome('m');
      expect(result.outcome, RemoteCommandOutcome.notSent);
    });

    test('maps a timeout to outcomeUnknown', () async {
      final result = await transport.requestWithOutcome(
        'm',
        timeout: const Duration(milliseconds: 30),
      );
      expect(result.outcome, RemoteCommandOutcome.outcomeUnknown);
    });

    test('maps a disposal during the wait to outcomeUnknown', () async {
      final future = transport.requestWithOutcome('m');
      await _tick();
      transport.failAllPending();
      final result = await future;
      expect(result.outcome, RemoteCommandOutcome.outcomeUnknown);
    });

    test('rethrows a programming error instead of calling it unknown', () async {
      final bad = _Throwing(StateError('bad cast'));
      addTearDown(bad.dispose);
      await bad.connect();
      await expectLater(
        bad.requestWithOutcome('m'),
        throwsA(isA<StateError>()),
      );
    });

    test('maps a plain timeout from a rerouted call to outcomeUnknown',
        () async {
      final slow = _Throwing(TimeoutException('own wait limit'));
      addTearDown(slow.dispose);
      await slow.connect();
      final result = await slow.requestWithOutcome('m');
      expect(result.outcome, RemoteCommandOutcome.outcomeUnknown);
    });

    test('rethrows an application refusal', () async {
      final future = transport.requestWithOutcome('m');
      await _tick();
      transport.dispatchDecoded({
        'type': 'response',
        'requestId': transport.sentFrames.single['requestId'],
        'ok': false,
        'error': {'code': 'NOT_ALLOWED', 'message': 'no'},
      }, 'control');
      await expectLater(future, throwsA(isA<RpcException>()));
    });
  });

  group('trySend default', () {
    test('is notConnected while unestablished, accepted once sent', () async {
      final plain = _Plain();
      addTearDown(plain.dispose);
      expect(await plain.trySend({'a': 1}), SendOutcome.notConnected);
      expect(plain.sentFrames, isEmpty);
      await plain.connect();
      expect(await plain.trySend({'a': 1}), SendOutcome.accepted);
      expect(plain.sentFrames, hasLength(1));
      plain.failSend = true;
      expect(await plain.trySend({'a': 2}), SendOutcome.failed);
    });
  });

  group('establishment signals', () {
    test('whenEstablished completes now when established', () async {
      await transport.whenEstablished();
    });

    test('whenEstablished completes on the next edge', () async {
      transport.disconnect();
      var done = false;
      final future = transport.whenEstablished().then((_) => done = true);
      await _tick();
      expect(done, isFalse);
      transport.setState(TransportState.connected);
      await future;
      expect(done, isTrue);
    });

    test('whenEstablished fails with E_DISPOSED on dispose', () async {
      transport.disconnect();
      final waiting = errorOf(transport.whenEstablished());
      await transport.dispose();
      expect(((await waiting) as RpcException).code, 'E_DISPOSED');
      final after = await errorOf(transport.whenEstablished());
      expect((after as RpcException).code, 'E_DISPOSED');
    });

    test('establishedChanges dedupes and closes on dispose', () async {
      final seen = <bool>[];
      final done = Completer<void>();
      transport.establishedChanges.listen(seen.add, onDone: done.complete);
      transport.disconnect();
      transport.disconnect();
      transport.noteEstablishedChanged();
      transport.setState(TransportState.connected);
      transport.noteEstablishedChanged();
      transport.setState(TransportState.error);
      await _tick();
      expect(seen, [false, true, false]);
      await transport.dispose();
      await done.future;
    });
  });
}
