// Project-stream health: a fast call left unanswered asks the stream itself
// with one `stream.ping` (`RpcDeadline.probe`); only an unanswered ping resets
// and reopens THAT stream, never the whole link. The control transport and
// slow calls never probe.
import 'dart:async';
import 'dart:convert';

import 'package:antgrid_relay_client/antgrid_relay_client.dart';
import 'package:test/test.dart';

import 'support/fake_live_relay.dart';

/// Marks [pid] ready, opens it, and binds it on its own fresh native stream —
/// mirrors `establishReady` in `machine_session_project_stream_test.dart`.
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

void main() {
  Future<MachineSession> establish(FakeLiveRelay relay) => establishSession(
    relay,
    handshaker: FakeHandshaker(),
    projectStartMessageBuilder: (pid) => {
      'type': 'project:start',
      'projectId': pid,
    },
  );

  const fastTimeout = Duration(milliseconds: 10);
  const probeWait = Duration(seconds: 6);

  test('one fast timeout sends one stream.ping and an answer keeps the stream',
      () async {
    final relay = FakeLiveRelay();
    final session = await establish(relay);
    final x = await openReady(relay, session, 'X');
    final streamX = relay.openedStreams.firstWhere(
      (s) => s.open == const ProjectStreamOpen('X'),
    );

    await expectLater(x.request('a', timeout: fastTimeout), throwsA(rpcCode('E_TIMEOUT')));
    await Future<void>.delayed(const Duration(milliseconds: 30));
    final pings = requestsOn(streamX, 'stream.ping');
    expect(pings, hasLength(1));
    expect(pings.single['deadlineMs'], RpcDeadline.probe.inMilliseconds);

    respond(streamX, pings.single, {'ok': true, 'result': <String, dynamic>{}});
    await Future<void>.delayed(probeWait);
    expect(streamX.resetCalled, isFalse);
    expect(x.isEstablished, isTrue);

    await session.dispose();
    await relay.closeStreams();
  });

  test('an unanswered ping resets only that project stream', () async {
    final relay = FakeLiveRelay();
    final session = await establish(relay);
    final x = await openReady(relay, session, 'X');
    final streamX = relay.openedStreams.firstWhere(
      (s) => s.open == const ProjectStreamOpen('X'),
    );
    await openReady(relay, session, 'Y');
    final streamY = relay.openedStreams.firstWhere(
      (s) => s.open == const ProjectStreamOpen('Y'),
    );
    final terminal = x.openTerminalAttachment(
      requestId: 'term-1',
      checkoutId: 'main',
      subscribe: {'type': 'terminal:subscribe', 'requestId': 'term-1'},
    );
    final tunnel = x.openTunnelTcp(connId: 'tun-1', port: 3000);
    await Future<void>.delayed(const Duration(milliseconds: 20));
    final terminalStream = relay.openedStreams.firstWhere(
      (s) => s.open is TerminalStreamOpen,
    );
    final tunnelStream = relay.openedStreams.firstWhere(
      (s) => s.open is TunnelTcpStreamOpen,
    );
    final events = <ProjectStreamEvent>[];
    final eventsSub = session.projectStreamEvents.listen(events.add);

    // Still pending when the reset fires: the reset must sweep it.
    final longLived = x.request('agent.noop', timeout: const Duration(seconds: 30));
    unawaited(longLived.then((_) {}, onError: (Object _) {}));
    await expectLater(x.request('a', timeout: fastTimeout), throwsA(rpcCode('E_TIMEOUT')));

    await expectLater(longLived, throwsA(rpcCode('E_STREAM_RESET')));
    expect(streamX.resetCalled, isTrue);
    expect(streamY.resetCalled, isFalse);
    expect(terminalStream.resetCalled, isFalse);
    expect(tunnelStream.resetCalled, isFalse);
    await Future<void>.delayed(Duration.zero);
    expect(events, contains((projectId: 'X', open: false)));
    expect(relay.closeCalled, isFalse);

    // X reopens on its own (with backoff) and re-pulls its snapshot.
    await Future<void>.delayed(const Duration(milliseconds: 1100));
    relay.injectRecord(
      encodeFromAgent(jsonEncode({'type': 'stream-ready', 'projectId': 'X'})),
    );
    await Future<void>.delayed(const Duration(milliseconds: 20));
    final reopened = relay.openedStreams.lastWhere(
      (s) => s.open == const ProjectStreamOpen('X'),
    );
    expect(identical(reopened, streamX), isFalse);
    reopened.injectStreamReady('X');
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(requestsOn(reopened, 'state.snapshot'), isNotEmpty);

    await eventsSub.cancel();
    await terminal.close();
    tunnel.abort();
    terminalStream.end();
    tunnelStream.end();
    await session.dispose();
    await relay.closeStreams();
  }, timeout: const Timeout(Duration(seconds: 60)));

  test('E_UNKNOWN_METHOD from a bridge without the ping counts as an answer',
      () async {
    final relay = FakeLiveRelay();
    final session = await establish(relay);
    final x = await openReady(relay, session, 'X');
    final streamX = relay.openedStreams.firstWhere(
      (s) => s.open == const ProjectStreamOpen('X'),
    );
    await expectLater(x.request('a', timeout: fastTimeout), throwsA(rpcCode('E_TIMEOUT')));
    await Future<void>.delayed(const Duration(milliseconds: 30));
    respond(streamX, requestsOn(streamX, 'stream.ping').single, {
      'ok': false,
      'error': {'code': 'E_UNKNOWN_METHOD', 'message': 'unknown method'},
    });
    await Future<void>.delayed(probeWait);
    expect(streamX.resetCalled, isFalse);

    await session.dispose();
    await relay.closeStreams();
  });

  test('concurrent timeouts share one probe', () async {
    final relay = FakeLiveRelay();
    final session = await establish(relay);
    final x = await openReady(relay, session, 'X');
    final streamX = relay.openedStreams.firstWhere(
      (s) => s.open == const ProjectStreamOpen('X'),
    );
    await Future.wait([
      for (final m in ['a', 'b', 'c'])
        expectLater(x.request(m, timeout: fastTimeout), throwsA(rpcCode('E_TIMEOUT'))),
    ]);
    await Future<void>.delayed(const Duration(milliseconds: 50));
    final pings = requestsOn(streamX, 'stream.ping');
    expect(pings, hasLength(1));
    respond(streamX, pings.single, {'ok': true, 'result': <String, dynamic>{}});
    await Future<void>.delayed(const Duration(milliseconds: 20));

    await session.dispose();
    await relay.closeStreams();
  });

  test('a call longer than the fast class never probes', () async {
    final relay = FakeLiveRelay();
    final session = await establish(relay);
    final x = await openReady(relay, session, 'X');
    final streamX = relay.openedStreams.firstWhere(
      (s) => s.open == const ProjectStreamOpen('X'),
    );
    await expectLater(
      x.request('heavy', timeout: RpcDeadline.fast + const Duration(milliseconds: 1)),
      throwsA(rpcCode('E_TIMEOUT')),
    );
    expect(requestsOn(streamX, 'stream.ping'), isEmpty);

    await session.dispose();
    await relay.closeStreams();
  }, timeout: const Timeout(Duration(seconds: 30)));

  test('a request failed by the stream ending does not probe', () async {
    final relay = FakeLiveRelay();
    final session = await establish(relay);
    final x = await openReady(relay, session, 'X');
    final streamX = relay.openedStreams.firstWhere(
      (s) => s.open == const ProjectStreamOpen('X'),
    );
    final pendingCall = x.request('a', timeout: const Duration(seconds: 5));
    final expectation = expectLater(pendingCall, throwsA(rpcCode('E_STREAM_RESET')));
    await Future<void>.delayed(const Duration(milliseconds: 20));
    streamX.end();
    await expectation;
    expect(requestsOn(streamX, 'stream.ping'), isEmpty);

    await session.dispose();
    await relay.closeStreams();
  });

  test('the control transport never probes or closes the link', () async {
    final relay = FakeLiveRelay();
    final session = await establishSession(relay, handshaker: FakeHandshaker());
    final control = session.control;
    for (var i = 0; i < 5; i++) {
      await expectLater(
        control.request('config:read', timeout: fastTimeout),
        throwsA(rpcCode('E_TIMEOUT')),
      );
    }
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(
      relay.sent.where((f) => f.json['method'] == 'stream.ping'),
      isEmpty,
    );
    expect(relay.closeCalled, isFalse);

    await session.dispose();
    await relay.closeStreams();
  });

  test('three no-answers reported through noteNoAnswer reset on an unanswered '
      'ping', () async {
    final relay = FakeLiveRelay();
    final session = await establish(relay);
    final x = await openReady(relay, session, 'X');
    final streamX = relay.openedStreams.firstWhere(
      (s) => s.open == const ProjectStreamOpen('X'),
    );
    for (var i = 0; i < 3; i++) {
      x.noteNoAnswer();
    }
    await Future<void>.delayed(const Duration(milliseconds: 30));
    expect(requestsOn(streamX, 'stream.ping'), hasLength(1));
    await Future<void>.delayed(probeWait);
    expect(streamX.resetCalled, isTrue);
    expect(relay.closeCalled, isFalse);

    await session.dispose();
    await relay.closeStreams();
  }, timeout: const Timeout(Duration(seconds: 30)));

  test('noteNoAnswer with an answered ping does not reset', () async {
    final relay = FakeLiveRelay();
    final session = await establish(relay);
    final x = await openReady(relay, session, 'X');
    final streamX = relay.openedStreams.firstWhere(
      (s) => s.open == const ProjectStreamOpen('X'),
    );
    for (var i = 0; i < 3; i++) {
      x.noteNoAnswer();
    }
    await Future<void>.delayed(const Duration(milliseconds: 30));
    respond(streamX, requestsOn(streamX, 'stream.ping').single, {
      'ok': true,
      'result': <String, dynamic>{},
    });
    await Future<void>.delayed(probeWait);
    expect(streamX.resetCalled, isFalse);

    await session.dispose();
    await relay.closeStreams();
  });

  test('repeated health resets back off', () async {
    final relay = FakeLiveRelay();
    final session = await establish(relay);
    final x = await openReady(relay, session, 'X');

    int projectStartsSent() => relay.sent.where((f) {
      final m = jsonDecode(decodeFromPhone(f.payload));
      return m is Map && m['type'] == 'project:start' && m['projectId'] == 'X';
    }).length;

    // Measured from the reset to the reopen's `project:start`, before any
    // ready notice is injected: a session `stream-ready` for an unbound
    // project rebinds at once (`MachineSession._markReady`), which would hide
    // the backoff timer entirely.
    Future<Duration> resetAndTimeToReopen() async {
      final before = projectStartsSent();
      x.noteNoAnswer();
      while (x.isEstablished) {
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
      final sw = Stopwatch()..start();
      while (projectStartsSent() == before) {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      sw.stop();
      relay.injectRecord(
        encodeFromAgent(jsonEncode({'type': 'stream-ready', 'projectId': 'X'})),
      );
      await Future<void>.delayed(const Duration(milliseconds: 20));
      relay.openedStreams
          .lastWhere((s) => s.open == const ProjectStreamOpen('X'))
          .injectStreamReady('X');
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(x.isEstablished, isTrue);
      return sw.elapsed;
    }

    final firstBackoff = await resetAndTimeToReopen();
    final secondBackoff = await resetAndTimeToReopen();
    expect(
      secondBackoff - firstBackoff,
      greaterThan(const Duration(milliseconds: 500)),
      reason: 'no answered RPC landed between the two resets, so the second '
          'reopen must wait longer than the first',
    );

    await session.dispose();
    await relay.closeStreams();
  }, timeout: const Timeout(Duration(seconds: 60)));

  test('a stream whose writes never complete still times out, probes and '
      'resets', () async {
    final relay = FakeLiveRelay();
    final session = await establish(relay);
    final x = await openReady(relay, session, 'X');
    final streamX = relay.openedStreams.firstWhere(
      (s) => s.open == const ProjectStreamOpen('X'),
    );
    // The bridge stopped reading: flow control holds every write open, so no
    // send is ever accepted and no reply timer would ever start.
    streamX.sendStall = Completer<void>();

    final sw = Stopwatch()..start();
    await expectLater(
      x.request('a', timeout: const Duration(milliseconds: 50)),
      throwsA(rpcCode('E_TIMEOUT')),
    );
    expect(sw.elapsed, lessThan(const Duration(seconds: 1)));
    expect(streamX.resetCalled, isFalse, reason: 'one silence is not proof');

    // The ping queues behind the stuck write; its own unaccepted send is the
    // unanswered ping.
    await Future<void>.delayed(probeWait);
    expect(streamX.resetCalled, isTrue);
    expect(x.isEstablished, isFalse);

    await session.dispose();
    await relay.closeStreams();
  }, timeout: const Timeout(Duration(seconds: 30)));
}
