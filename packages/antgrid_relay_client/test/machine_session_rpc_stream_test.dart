// A call that asks for its own stream rides an `rpc` stream: one request
// record, FIN, one response record. A refusal arrives before the bridge reads
// the request, so the call is re-issued once on the project stream.
import 'dart:async';
import 'dart:convert';

import 'package:antgrid_relay_client/antgrid_relay_client.dart';
import 'package:test/test.dart';

import 'support/fake_live_relay.dart';

const _pause = Duration(milliseconds: 30);

Future<StreamTransport> openReady(
  FakeLiveRelay relay,
  MachineSession session,
  String pid,
) async {
  relay.injectRecord(
    encodeFromAgent(jsonEncode({'type': 'stream-ready', 'projectId': pid})),
  );
  await Future<void>.delayed(const Duration(milliseconds: 10));
  final opening = session.openProject(pid, {
    'type': 'project:start',
    'projectId': pid,
  });
  await Future<void>.delayed(const Duration(milliseconds: 10));
  relay.openedStreams
      .lastWhere((s) => s.open == ProjectStreamOpen(pid))
      .injectStreamReady(pid);
  return opening;
}

List<Map<String, dynamic>> requestsOn(FakePeerStream s, String method) {
  final all = [
    for (final r in s.sent) jsonDecode(utf8.decode(r)) as Map<String, dynamic>,
  ];
  return [
    for (final m in all)
      if (m['type'] == 'request' && m['method'] == method) m,
  ];
}

void respond(FakePeerStream s, Map<String, dynamic> request, Map<String, dynamic> body) =>
    s.injectJson({
      'type': 'response',
      'requestId': request['requestId'],
      ...body,
    });

Matcher rpcCode(String code) =>
    isA<RpcException>().having((e) => e.code, 'code', code);

Future<Object?> settled(Future<Object?> f) =>
    f.then<Object?>((v) => v, onError: (Object e) => e);

void main() {
  late FakeLiveRelay relay;
  late MachineSession session;
  late StreamTransport x;
  late FakePeerStream projectX;

  setUp(() async {
    relay = FakeLiveRelay();
    session = await establishSession(
      relay,
      handshaker: FakeHandshaker(),
      projectStartMessageBuilder: (pid) => {
        'type': 'project:start',
        'projectId': pid,
      },
    );
    x = await openReady(relay, session, 'X');
    projectX = relay.openedStreams.firstWhere(
      (s) => s.open == const ProjectStreamOpen('X'),
    );
  });

  tearDown(() async {
    await session.dispose();
    await relay.closeStreams();
  });

  List<FakePeerStream> rpcStreams() => [
    for (final s in relay.openedStreams)
      if (s.open is RpcStreamOpen) s,
  ];

  Future<FakePeerStream> theRpcStream() async {
    await Future<void>.delayed(_pause);
    return rpcStreams().last;
  }

  test('happy path: open frame, one request record, FIN, one response', () async {
    final call = x.request(
      'session.transcriptSnapshot',
      params: {'sessionId': 's1'},
      timeout: RpcDeadline.heavy,
      viaOwnStream: true,
      idempotencyKey: 'k-1',
    );
    final stream = await theRpcStream();
    final open = stream.open as RpcStreamOpen;
    expect(open.projectId, 'X');
    expect(open.requestId, matches(RegExp(r'^rpc-[0-9a-f]{8}-\d+$')));
    expect(open.toJson(), {
      'kind': 'rpc',
      'projectId': 'X',
      'requestId': open.requestId,
    });
    expect(stream.maxRecordBytes, kStreamRpcBridgeRecordMaxBytes);
    expect(stream.maxQueuedBytes, kStreamRpcAppRecordMaxBytes + 4);

    expect(stream.sent, hasLength(1));
    final record = jsonDecode(utf8.decode(stream.sent.single)) as Map<String, dynamic>;
    expect(record['type'], 'request');
    expect(record['requestId'], open.requestId);
    expect(record['id'], open.requestId);
    expect(record['method'], 'session.transcriptSnapshot');
    expect(record['params'], {'sessionId': 's1'});
    expect(record['deadlineMs'], RpcDeadline.heavy.inMilliseconds);
    expect(record['idempotencyKey'], 'k-1');
    expect(stream.finishCalled, isTrue);
    expect(stream.resetCalled, isFalse);
    expect(
      requestsOn(projectX, 'session.transcriptSnapshot'),
      isEmpty,
      reason: 'the project stream carries nothing of an own-stream call',
    );

    respond(stream, record, {'ok': true, 'result': {'frames': <Object>[]}});
    expect(await call, {'frames': <Object>[]});
    stream.end();
  });

  test('an old bridge\'s open-time INVALID falls back once and is remembered',
      () async {
    final first = x.request('m', viaOwnStream: true);
    final rpc = await theRpcStream();
    rpc.injectRefusal(StreamRefusedCode.invalid, 'invalid stream open frame');
    await Future<void>.delayed(_pause);
    final onProject = requestsOn(projectX, 'm');
    expect(onProject, hasLength(1), reason: 'the refused call is re-issued once');
    respond(projectX, onProject.single, {'ok': true, 'result': {'v': 1}});
    expect(await first, {'v': 1});

    final second = x.request('m', viaOwnStream: true);
    await Future<void>.delayed(_pause);
    expect(rpcStreams(), hasLength(1), reason: 'the second call opens no rpc stream');
    final again = requestsOn(projectX, 'm');
    expect(again, hasLength(2));
    respond(projectX, again.last, {'ok': true, 'result': <String, dynamic>{}});
    await second;
  });

  test('a duplicate-id INVALID falls back without being remembered', () async {
    final first = x.request('m', viaOwnStream: true);
    final rpc = await theRpcStream();
    rpc.injectRefusal(StreamRefusedCode.invalid, 'duplicate id');
    await Future<void>.delayed(_pause);
    respond(projectX, requestsOn(projectX, 'm').single, {
      'ok': true,
      'result': <String, dynamic>{},
    });
    await first;

    final second = x.request('m', viaOwnStream: true);
    await Future<void>.delayed(_pause);
    expect(rpcStreams(), hasLength(2), reason: 'the next call tries rpc again');
    final rpc2 = rpcStreams().last;
    respond(rpc2, jsonDecode(utf8.decode(rpc2.sent.single)) as Map<String, dynamic>, {
      'ok': true,
      'result': <String, dynamic>{},
    });
    await second;
  });

  test('a NOT_ALLOWED refusal falls back for this call only', () async {
    final first = x.request('m', viaOwnStream: true);
    final rpc = await theRpcStream();
    rpc.injectRefusal(StreamRefusedCode.notAllowed, 'stream kind not allowed');
    await Future<void>.delayed(_pause);
    respond(projectX, requestsOn(projectX, 'm').single, {
      'ok': true,
      'result': <String, dynamic>{},
    });
    await first;

    final second = x.request('m', viaOwnStream: true);
    await Future<void>.delayed(_pause);
    expect(rpcStreams(), hasLength(2));
    unawaited(settled(second));
  });

  test('no free slot falls back to the project stream', () async {
    final held = [
      for (var i = 0; i < kStreamMaxRpcStreamsPerPeer; i++)
        settled(x.request('held$i', viaOwnStream: true)),
    ];
    await Future<void>.delayed(_pause);
    expect(rpcStreams(), hasLength(kStreamMaxRpcStreamsPerPeer));

    final over = x.request('over', viaOwnStream: true);
    await Future<void>.delayed(_pause);
    expect(rpcStreams(), hasLength(kStreamMaxRpcStreamsPerPeer));
    respond(projectX, requestsOn(projectX, 'over').single, {
      'ok': true,
      'result': <String, dynamic>{},
    });
    await over;
    unawaited(Future.wait(held));
  });

  test('a stream that ends with no record fails E_RPC_STREAM_ENDED', () async {
    final call = x.request('m', viaOwnStream: true);
    final expectation = expectLater(call, throwsA(rpcCode('E_RPC_STREAM_ENDED')));
    final rpc = await theRpcStream();
    rpc.end();
    await expectation;
    expect(classifyRpcFailure(RpcException('E_RPC_STREAM_ENDED', '')), RpcFailureKind.lostAfterSend);
    expect(requestsOn(projectX, 'm'), isEmpty, reason: 'it may have executed');
  });

  test('a record that is not the matching response is a breach', () async {
    final call = x.request('m', viaOwnStream: true);
    final expectation = expectLater(call, throwsA(rpcCode('E_RPC_STREAM_ENDED')));
    final rpc = await theRpcStream();
    rpc.injectJson({'type': 'response', 'requestId': 'someone-else', 'ok': true});
    await expectation;
    expect(rpc.resetCalled, isTrue);
  });

  test('an application error response is the application kind', () async {
    final call = x.request('m', viaOwnStream: true);
    final expectation = expectLater(
      call,
      throwsA(
        isA<RpcException>()
            .having((e) => e.code, 'code', 'E_STALE_CURSOR')
            .having((e) => classifyRpcFailure(e), 'kind', RpcFailureKind.application),
      ),
    );
    final rpc = await theRpcStream();
    respond(rpc, jsonDecode(utf8.decode(rpc.sent.single)) as Map<String, dynamic>, {
      'ok': false,
      'error': {'code': 'E_STALE_CURSOR', 'message': 'stale'},
    });
    await expectation;
    expect(requestsOn(projectX, 'm'), isEmpty);
  });

  test('a timeout resets the rpc stream and fails E_TIMEOUT, without a probe',
      () async {
    final call = x.request(
      'm',
      timeout: const Duration(milliseconds: 100),
      viaOwnStream: true,
    );
    final expectation = expectLater(call, throwsA(rpcCode('E_TIMEOUT')));
    final rpc = await theRpcStream();
    await expectation;
    expect(rpc.resetCalled, isTrue);
    expect(requestsOn(projectX, 'stream.ping'), isEmpty);
  });

  test('the reply timer starts once the request is accepted', () async {
    // 150 ms of held open plus 120 ms of waiting exceeds the 200 ms budget,
    // so this only succeeds if the reply clock started at acceptance.
    final gate = relay.gateOpen();
    final call = x.request(
      'm',
      timeout: const Duration(milliseconds: 200),
      viaOwnStream: true,
    );
    final result = settled(call);
    await Future<void>.delayed(const Duration(milliseconds: 150));
    gate.complete();
    await Future<void>.delayed(const Duration(milliseconds: 120));
    final rpc = rpcStreams().last;
    respond(rpc, jsonDecode(utf8.decode(rpc.sent.single)) as Map<String, dynamic>, {
      'ok': true,
      'result': {'late': false},
    });
    expect(await result, {'late': false});
  });

  test('session teardown mid-call fails E_SESSION_DOWN and cancels the stream',
      () async {
    final call = x.request('m', viaOwnStream: true, timeout: const Duration(seconds: 30));
    final expectation = expectLater(call, throwsA(rpcCode('E_SESSION_DOWN')));
    final rpc = await theRpcStream();
    await relay.close();
    await expectation;
    expect(rpc.resetCalled, isTrue);
  });

  test('a project stream ending does not fail a call on its own stream',
      () async {
    final call = x.request('m', viaOwnStream: true, timeout: const Duration(seconds: 30));
    final rpc = await theRpcStream();
    projectX.end();
    await Future<void>.delayed(_pause);
    respond(rpc, jsonDecode(utf8.decode(rpc.sent.single)) as Map<String, dynamic>, {
      'ok': true,
      'result': {'v': 2},
    });
    expect(await call, {'v': 2});
  });

  test('rpc ids are unique across two project transports', () async {
    final y = await openReady(relay, session, 'Y');
    final calls = [
      settled(x.request('a', viaOwnStream: true)),
      settled(y.request('b', viaOwnStream: true)),
      settled(x.request('c', viaOwnStream: true)),
    ];
    await Future<void>.delayed(_pause);
    final ids = [for (final s in rpcStreams()) (s.open as RpcStreamOpen).requestId];
    expect(ids, hasLength(3));
    expect(ids.toSet(), hasLength(3));
    expect(ids.map((i) => i.split('-')[1]).toSet(), hasLength(1),
        reason: 'one prefix per session');
    unawaited(Future.wait(calls));
  });

  test('a request over the record cap is not sent and opens no stream', () async {
    final call = x.request(
      'm',
      params: {'blob': 'x' * (kStreamRpcAppRecordMaxBytes + 10)},
      viaOwnStream: true,
    );
    await expectLater(call, throwsA(rpcCode('E_REQUEST_TOO_LARGE')));
    expect(rpcStreams(), isEmpty);
  });

  test('an unbound project fails an own-stream call at once', () async {
    projectX.end();
    await Future<void>.delayed(_pause);
    final sw = Stopwatch()..start();
    await expectLater(
      x.request('m', viaOwnStream: true),
      throwsA(rpcCode('E_NOT_CONNECTED')),
    );
    expect(sw.elapsedMilliseconds, lessThan(50));
  });

  test('the control transport routes viaOwnStream to the session stream',
      () async {
    final control = session.control;
    final before = relay.sent.length;
    final call = settled(control.request('m', viaOwnStream: true));
    await Future<void>.delayed(_pause);
    expect(rpcStreams(), isEmpty);
    final sent = relay.sent.skip(before).map((r) => r.json).toList();
    expect(sent.where((m) => m['method'] == 'm'), hasLength(1));
    unawaited(call);
  });

  test('requestWithOutcome(viaOwnStream: true) takes the own-stream path',
      () async {
    final call = x.requestWithOutcome('m', viaOwnStream: true);
    final rpc = await theRpcStream();
    respond(rpc, jsonDecode(utf8.decode(rpc.sent.single)) as Map<String, dynamic>, {
      'ok': true,
      'result': {'v': 3},
    });
    final r = await call;
    expect(r.outcome, RemoteCommandOutcome.confirmed);
    expect(r.value, {'v': 3});
  });

  group('a bridge that writes the refusal, FINs and stops reading', () {
    test('the refusal wins over a failed request write', () async {
      final call = x.request('m', viaOwnStream: true);
      // The stream exists as soon as the call is made; its write then fails.
      relay.openedStreams.last.failNextSend(PeerSendOutcome.closed);
      await Future<void>.delayed(const Duration(milliseconds: 5));
      final rpc = rpcStreams().single;
      rpc.injectRefusal(StreamRefusedCode.invalid, 'invalid stream open frame');
      await Future<void>.delayed(_pause);
      final onProject = requestsOn(projectX, 'm');
      expect(onProject, hasLength(1));
      respond(projectX, onProject.single, {'ok': true, 'result': {'v': 4}});
      expect(await call, {'v': 4});

      unawaited(settled(x.request('m2', viaOwnStream: true)));
      await Future<void>.delayed(_pause);
      expect(rpcStreams(), hasLength(1), reason: 'remembered as unsupported');
    });

    test('no record at all within the grace falls back for this call',
        () async {
      final call = x.request('m', viaOwnStream: true);
      relay.openedStreams.last.failNextSend(PeerSendOutcome.closed);
      await Future<void>.delayed(const Duration(milliseconds: 500));
      expect(requestsOn(projectX, 'm'), isEmpty, reason: 'still reading');
      await Future<void>.delayed(const Duration(milliseconds: 2000));
      final rpc = rpcStreams().single;
      expect(rpc.resetCalled, isTrue);
      final onProject = requestsOn(projectX, 'm');
      expect(onProject, hasLength(1));
      respond(projectX, onProject.single, {'ok': true, 'result': {'v': 5}});
      expect(await call, {'v': 5});
    });

    test('the bridge ending with no record falls back before the grace',
        () async {
      final call = x.request('m', viaOwnStream: true);
      relay.openedStreams.last.failNextSend(PeerSendOutcome.closed);
      await Future<void>.delayed(const Duration(milliseconds: 5));
      rpcStreams().single.end();
      await Future<void>.delayed(_pause);
      final onProject = requestsOn(projectX, 'm');
      expect(onProject, hasLength(1));
      respond(projectX, onProject.single, {'ok': true, 'result': <String, dynamic>{}});
      await call;
    });
  });

  group('with a tap and a logger', () {
    final rows = <Map<String, Object?>>[];
    final logs = <String>[];

    setUp(() async {
      rows.clear();
      logs.clear();
      await session.dispose();
      await relay.closeStreams();
      relay = FakeLiveRelay(netTap: rows.add);
      session = await establishSession(
        relay,
        handshaker: FakeHandshaker(),
        logger: (level, message, {fields}) => logs.add('$level $message'),
      );
      x = await openReady(relay, session, 'X');
      projectX = relay.openedStreams.firstWhere(
        (s) => s.open == const ProjectStreamOpen('X'),
      );
    });

    List<Map<String, Object?>> failedRows() => [
      for (final r in rows)
        if (r['reason'] == 'request-failed') r,
    ];

    test('a failed own-stream call logs and taps one request-failed row',
        () async {
      final call = x.request('m', viaOwnStream: true);
      final expectation = expectLater(
        call,
        throwsA(rpcCode('E_RPC_STREAM_ENDED')),
      );
      await Future<void>.delayed(_pause);
      relay.openedStreams.lastWhere((s) => s.open is RpcStreamOpen).end();
      await expectation;
      expect(failedRows(), hasLength(1));
      final row = failedRows().single;
      expect(row['streamKind'], 'rpc');
      expect((row['detail'] as Map)['failure'], 'lostAfterSend');
      expect((row['detail'] as Map)['sent'], isTrue);
      expect(logs, contains('RelayLogLevel.warn request failed'));
    });

    test('a fallback that then succeeds reports no failure, only the switch',
        () async {
      relay.openStreamError = StateError('open failed');
      final unavailable = x.request('m', viaOwnStream: true);
      await Future<void>.delayed(_pause);
      respond(projectX, requestsOn(projectX, 'm').single, {
        'ok': true,
        'result': <String, dynamic>{},
      });
      await unavailable;

      final refused = x.request('n', viaOwnStream: true);
      final rpc = await theRpcStream();
      rpc.injectRefusal(StreamRefusedCode.notAllowed, 'not allowed');
      await Future<void>.delayed(_pause);
      respond(projectX, requestsOn(projectX, 'n').single, {
        'ok': true,
        'result': <String, dynamic>{},
      });
      await refused;

      expect(failedRows(), isEmpty);
      expect(logs.where((l) => l.contains('request failed')), isEmpty);
      expect(
        logs,
        contains(
          'RelayLogLevel.info rpc stream unavailable — using the project stream',
        ),
      );
      expect(
        logs,
        contains(
          'RelayLogLevel.info rpc stream refused — using the project stream',
        ),
      );
    });

    test('replyBytes belongs to the call whose error reply it measured',
        () async {
      // An error reply that lands after its call timed out describes nothing.
      final timedOut = x.request(
        'm',
        viaOwnStream: true,
        timeout: const Duration(milliseconds: 50),
      );
      await expectLater(timedOut, throwsA(rpcCode('E_TIMEOUT')));
      final lateRpc = rpcStreams().last;
      respond(lateRpc, jsonDecode(utf8.decode(lateRpc.sent.single)) as Map<String, dynamic>, {
        'ok': false,
        'error': {'code': 'E_HANDLER', 'message': 'x' * 500},
      });
      lateRpc.end();
      await Future<void>.delayed(_pause);

      final ended = x.request('m', viaOwnStream: true);
      final endedExpectation = expectLater(
        ended,
        throwsA(rpcCode('E_RPC_STREAM_ENDED')),
      );
      (await theRpcStream()).end();
      await endedExpectation;
      expect(
        (failedRows().last['detail'] as Map).containsKey('replyBytes'),
        isFalse,
      );

      final refusedApp = x.request('m', viaOwnStream: true);
      final appExpectation = expectLater(
        refusedApp,
        throwsA(rpcCode('E_STALE_CURSOR')),
      );
      final rpc = await theRpcStream();
      final request = jsonDecode(utf8.decode(rpc.sent.single)) as Map<String, dynamic>;
      final body = {
        'type': 'response',
        'requestId': request['requestId'],
        'ok': false,
        'error': {'code': 'E_STALE_CURSOR', 'message': 'stale'},
      };
      rpc.injectJson(body);
      await appExpectation;
      expect(
        (failedRows().last['detail'] as Map)['replyBytes'],
        utf8.encode(jsonEncode(body)).length,
      );
      rpc.end();
    });

    test('lifecycle taps tag every step streamKind:rpc', () async {
      final call = x.request(
        'm',
        viaOwnStream: true,
        timeout: const Duration(milliseconds: 50),
      );
      await expectLater(call, throwsA(rpcCode('E_TIMEOUT')));
      rpcStreams().single.end();
      await Future<void>.delayed(_pause);
      bool has(String reason) => rows.any(
        (e) =>
            e['kind'] == 'lifecycle' &&
            e['streamKind'] == 'rpc' &&
            e['reason'] == reason,
      );
      expect(has('stream-open'), isTrue);
      expect(has('stream-reset'), isTrue);
      expect(has('stream-ended'), isTrue);
    });
  });

  group('exchange bookkeeping', () {
    List<Future<Object?>> fill(int n, [String prefix = 'held']) => [
      for (var i = 0; i < n; i++)
        settled(
          x.request(
            '$prefix$i',
            viaOwnStream: true,
            timeout: const Duration(seconds: 30),
          ),
        ),
    ];

    /// A ninth call opens its own stream instead of falling back, which it
    /// can only do if an earlier exchange gave its slot back.
    Future<void> expectSlotFree() async {
      final before = rpcStreams().length;
      unawaited(
        settled(
          x.request(
            'next',
            viaOwnStream: true,
            timeout: const Duration(seconds: 30),
          ),
        ),
      );
      await Future<void>.delayed(_pause);
      expect(rpcStreams(), hasLength(before + 1));
      expect(requestsOn(projectX, 'next'), isEmpty);
    }

    Future<void> answerAndEnd(FakePeerStream rpc) async {
      respond(rpc, jsonDecode(utf8.decode(rpc.sent.single)) as Map<String, dynamic>, {
        'ok': true,
        'result': <String, dynamic>{},
      });
      rpc.end();
      await Future<void>.delayed(_pause);
    }

    test('a cap fallback leaves no exchange behind', () async {
      final held = fill(kStreamMaxRpcStreamsPerPeer);
      await Future<void>.delayed(_pause);
      final over = x.request('over', viaOwnStream: true);
      await Future<void>.delayed(_pause);
      respond(projectX, requestsOn(projectX, 'over').single, {
        'ok': true,
        'result': <String, dynamic>{},
      });
      await over;
      expect(x.liveRpcExchangeCount, kStreamMaxRpcStreamsPerPeer);
      for (final rpc in rpcStreams()) {
        await answerAndEnd(rpc);
      }
      await Future.wait(held);
      expect(x.liveRpcExchangeCount, 0);
    });

    test('an open failure leaves no exchange behind', () async {
      relay.openStreamError = StateError('open failed');
      final call = x.request('m', viaOwnStream: true);
      await Future<void>.delayed(_pause);
      respond(projectX, requestsOn(projectX, 'm').single, {
        'ok': true,
        'result': <String, dynamic>{},
      });
      await call;
      expect(x.liveRpcExchangeCount, 0);
    });

    test('an open that outlasts the budget times out without falling back',
        () async {
      final gate = relay.gateOpen();
      final call = x.request(
        'm',
        viaOwnStream: true,
        timeout: const Duration(milliseconds: 100),
      );
      await expectLater(call, throwsA(rpcCode('E_TIMEOUT')));
      gate.complete();
      await Future<void>.delayed(_pause);
      final rpc = rpcStreams().single;
      expect(rpc.resetCalled, isTrue);
      expect(rpc.sent, isEmpty, reason: 'cancelled before the request left');
      expect(requestsOn(projectX, 'm'), isEmpty);
      rpc.end();
      await Future<void>.delayed(_pause);
      expect(x.liveRpcExchangeCount, 0);
    });

    test('a timeout gives the slot back once the bridge half ends', () async {
      final held = fill(kStreamMaxRpcStreamsPerPeer - 1);
      final timed = x.request(
        't',
        viaOwnStream: true,
        timeout: const Duration(milliseconds: 100),
      );
      await expectLater(timed, throwsA(rpcCode('E_TIMEOUT')));
      final rpc = rpcStreams().last;
      expect(rpc.resetCalled, isTrue);

      // Still counted by the bridge until its half ends.
      final early = settled(x.request('early', viaOwnStream: true));
      await Future<void>.delayed(_pause);
      expect(requestsOn(projectX, 'early'), hasLength(1));
      unawaited(early);

      rpc.end();
      await Future<void>.delayed(_pause);
      await expectSlotFree();
      unawaited(Future.wait(held));
    });

    test('a refusal gives the slot back', () async {
      final held = fill(kStreamMaxRpcStreamsPerPeer);
      await Future<void>.delayed(_pause);
      rpcStreams().first.injectRefusal(StreamRefusedCode.notAllowed, 'no');
      await Future<void>.delayed(_pause);
      expect(requestsOn(projectX, 'held0'), hasLength(1));
      await expectSlotFree();
      expect(x.liveRpcExchangeCount, kStreamMaxRpcStreamsPerPeer);
      unawaited(Future.wait(held));
    });

    test('a breach gives the slot back once the bridge half ends', () async {
      final held = fill(kStreamMaxRpcStreamsPerPeer);
      await Future<void>.delayed(_pause);
      final breached = rpcStreams().first;
      breached.injectJson({'type': 'response', 'requestId': 'other', 'ok': true});
      await Future<void>.delayed(_pause);
      expect(breached.resetCalled, isTrue);
      expect(await held.first, rpcCode('E_RPC_STREAM_ENDED'));
      breached.end();
      await Future<void>.delayed(_pause);
      await expectSlotFree();
      unawaited(Future.wait(held));
    });

    test('the pre-acceptance grace gives the slot back', () async {
      final held = fill(kStreamMaxRpcStreamsPerPeer - 1);
      final graced = settled(
        x.request('g', viaOwnStream: true, timeout: const Duration(seconds: 30)),
      );
      relay.openedStreams.last.failNextSend(PeerSendOutcome.closed);
      await Future<void>.delayed(
        kRpcPreAcceptanceGrace + const Duration(milliseconds: 300),
      );
      final rpc = rpcStreams().last;
      expect(rpc.resetCalled, isTrue);
      expect(requestsOn(projectX, 'g'), hasLength(1));
      rpc.end();
      await Future<void>.delayed(_pause);
      await expectSlotFree();
      unawaited(graced);
      unawaited(Future.wait(held));
    });

    test('a session teardown cancels and forgets every live exchange',
        () async {
      final held = fill(kStreamMaxRpcStreamsPerPeer);
      await Future<void>.delayed(_pause);
      expect(x.liveRpcExchangeCount, kStreamMaxRpcStreamsPerPeer);
      await relay.close();
      for (final r in await Future.wait(held)) {
        expect(r, rpcCode('E_SESSION_DOWN'));
      }
      for (final rpc in rpcStreams()) {
        expect(rpc.resetCalled, isTrue);
        rpc.end();
      }
      await Future<void>.delayed(_pause);
      expect(x.liveRpcExchangeCount, 0);
    });
  });
}
