// `MachineSession.openProject` coverage: a project's native stream identity
// IS the project itself (`StreamTransport.projectId`, fixed for its
// lifetime) — there is no bridge-issued streamId, and no `{s, m}` envelope,
// on a project's own stream. Readiness-gating and snapshot-hydration coverage
// live in `machine_session_stream_binding_test.dart` and
// `machine_session_snapshot_retry_test.dart`; admission (open frame fields,
// caps, refusals, protocol breaches) is table-driven in
// `stream_admission_test.dart`. This file covers what stays unique to a
// bound project transport: reopen/supersede lifecycle, dispose racing a
// fresh open, `projectStreamEvents`, and the record-size caps.
import 'dart:async';
import 'dart:convert';

import 'package:antgrid_relay_client/antgrid_relay_client.dart';
import 'package:test/test.dart';

import 'support/fake_live_relay.dart';

void main() {
  late FakeLiveRelay relay;
  late MachineSession session;

  setUp(() async {
    relay = FakeLiveRelay();
  });

  tearDown(() async {
    await session.dispose();
    await relay.closeStreams();
  });

  /// Establishes [session] over [relay] and marks [projectId] ready via a
  /// live `stream-ready` notice, so a caller can drive `openProject`'s
  /// native-stream leg directly through [relay.openedStreams].
  Future<void> establishReady(
    String projectId, {
    Map<String, dynamic> Function(String)? projectStartMessageBuilder,
  }) async {
    session = await establishSession(
      relay,
      handshaker: FakeHandshaker(),
      projectStartMessageBuilder: projectStartMessageBuilder,
    );
    relay.injectRecord(
      encodeFromAgent(
        jsonEncode({'type': 'stream-ready', 'projectId': projectId}),
      ),
    );
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }

  /// Rejects a pending `project:start` the way the bridge would (NOT_ALLOWED,
  /// project unknown, …) — used here to settle a filler project's
  /// still-pending open before a test ends.
  void rejectStart(String projectId) {
    relay.injectRecord(
      encodeFromAgent(
        jsonEncode({
          'type': 'control:result',
          'ok': false,
          'verb': 'project:start',
          'projectId': projectId,
          'error': {'code': 'CANCELLED', 'message': 'test cleanup'},
        }),
      ),
    );
  }

  void injectReadyNotice(String projectId) => relay.injectRecord(
    encodeFromAgent(
      jsonEncode({'type': 'stream-ready', 'projectId': projectId}),
    ),
  );

  group('projectStreamEvents', () {
    test('fires open:true once bound and open:false once the peer ends the '
        'stream', () async {
      await establishReady('proj-a');
      final events = <ProjectStreamEvent>[];
      final sub = session.projectStreamEvents.listen(events.add);

      final opening = session.openProject('proj-a', {
        'type': 'project:start',
        'projectId': 'proj-a',
      });
      await Future<void>.delayed(const Duration(milliseconds: 20));
      final stream = relay.openedStreams.single;
      stream.injectStreamReady('proj-a');
      await opening;
      await Future<void>.delayed(Duration.zero);

      expect(events, [(projectId: 'proj-a', open: true)]);

      stream.end();
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(events, [
        (projectId: 'proj-a', open: true),
        (projectId: 'proj-a', open: false),
      ]);
      await sub.cancel();
    });
  });

  group('establishment epoch', () {
    // A service stamps each request with the epoch it reads when sending and
    // drops a reply whose stamp no longer matches. The epoch must therefore
    // move when the bind makes the stream usable, not when the bind's
    // snapshot answers: a request sent in between would otherwise carry the
    // old epoch and have its reply discarded as stale.
    Map<String, dynamic> snapshotRequest(FakePeerStream stream) => stream.sent
        .map((r) => jsonDecode(utf8.decode(r)) as Map<String, dynamic>)
        .lastWhere((m) => m['method'] == 'state.snapshot');

    test('moves at the bind; connect() and the snapshot reply leave it be',
        () async {
      await establishReady('proj-a');
      final opening = session.openProject('proj-a', {
        'type': 'project:start',
        'projectId': 'proj-a',
      });
      await Future<void>.delayed(const Duration(milliseconds: 20));
      final stream = relay.openedStreams.single;
      stream.injectStreamReady('proj-a');
      final transport = await opening;

      expect(transport.establishmentEpoch, 1,
          reason: 'the bind itself is the establishment');
      await transport.connect().timeout(const Duration(milliseconds: 100));

      stream.injectJson({
        'type': 'response',
        'requestId': snapshotRequest(stream)['requestId'],
        'ok': true,
        'result': {'frames': <Object>[]},
      });
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(transport.establishmentEpoch, 1);
    });

    test('a reopen moves it at the rebind, before its snapshot answers',
        () async {
      await establishReady(
        'proj-a',
        projectStartMessageBuilder: (pid) => {
          'type': 'project:start',
          'projectId': pid,
        },
      );
      final opening = session.openProject('proj-a', {
        'type': 'project:start',
        'projectId': 'proj-a',
      });
      await Future<void>.delayed(const Duration(milliseconds: 20));
      relay.openedStreams.single.injectStreamReady('proj-a');
      final transport = await opening;
      final firstEpoch = transport.establishmentEpoch;

      relay.openedStreams.single.end();
      await Future<void>.delayed(const Duration(milliseconds: 1200));
      injectReadyNotice('proj-a');
      await Future<void>.delayed(const Duration(milliseconds: 20));
      final reopened = relay.openedStreams[1];
      reopened.injectStreamReady('proj-a');
      await Future<void>.delayed(const Duration(milliseconds: 20));

      expect(transport.isProjectBound, isTrue);
      expect(snapshotRequest(reopened), isNotNull);
      expect(transport.establishmentEpoch, firstEpoch + 1,
          reason: "the rebind's snapshot is still unanswered");
    });
  });

  group('reopen', () {
    test('a stream that ends while still wanted backs off, then re-asks and '
        'rebinds the SAME transport once a fresh ready notice answers it',
        () async {
      await establishReady(
        'proj-a',
        projectStartMessageBuilder: (pid) => {
          'type': 'project:start',
          'projectId': pid,
        },
      );
      final opening = session.openProject('proj-a', {
        'type': 'project:start',
        'projectId': 'proj-a',
      });
      await Future<void>.delayed(const Duration(milliseconds: 20));
      relay.openedStreams.single.injectStreamReady('proj-a');
      final transport = await opening;

      final sentBefore = relay.sent.length;
      relay.openedStreams.single.end();
      // Well under kProjectStreamReopenInitialBackoff (1s): the reopen must
      // not have re-asked yet — it is backed off, not instant.
      await Future<void>.delayed(const Duration(milliseconds: 200));
      expect(
        relay.sent.length,
        sentBefore,
        reason: 'a mid-life end backs off; only a fresh establishment skips that',
      );
      expect(transport.isProjectBound, isFalse);

      await Future<void>.delayed(const Duration(milliseconds: 1000));
      expect(
        relay.sent.length,
        greaterThan(sentBefore),
        reason: 'the backoff elapsed — project:start is resent on its own',
      );

      relay.injectRecord(
        encodeFromAgent(
          jsonEncode({'type': 'stream-ready', 'projectId': 'proj-a'}),
        ),
      );
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(
        relay.openedStreams,
        hasLength(2),
        reason: 'the fresh ready notice lets the reopen open a new native '
            'stream — Dart cannot read a QUIC reset code, so this is never '
            'the same PeerStream as the one that ended',
      );
      relay.openedStreams[1].injectStreamReady('proj-a');
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(
        transport.isProjectBound,
        isTrue,
        reason: 'the SAME StreamTransport rebinds — a reopen never mints a '
            'new one for callers already holding a reference',
      );
    });
  });

  group('a superseded stream', () {
    test('ending after a re-establishment reopened the project leaves the '
        'new stream bound', () async {
      await establishReady(
        'proj-a',
        projectStartMessageBuilder: (pid) => {
          'type': 'project:start',
          'projectId': pid,
        },
      );
      final opening = session.openProject('proj-a', {
        'type': 'project:start',
        'projectId': 'proj-a',
      });
      await Future<void>.delayed(const Duration(milliseconds: 20));
      final first = relay.openedStreams.single;
      first.injectStreamReady('proj-a');
      final transport = await opening;

      relay.setState(
        const AppState(connectionState: RelayConnectionState.disconnected),
      );
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(transport.isProjectBound, isFalse);
      relay.setState(
        const AppState(connectionState: RelayConnectionState.authenticated),
      );
      await session.ensureEstablished();
      await Future<void>.delayed(const Duration(milliseconds: 20));
      injectReadyNotice('proj-a');
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(relay.openedStreams, hasLength(2));
      final second = relay.openedStreams[1];
      second.injectStreamReady('proj-a');
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(transport.isProjectBound, isTrue);

      // The old connection's stream only now reports its end.
      first.end();
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(transport.isProjectBound, isTrue);
    });

    test('a stream-ready arriving after the bind gave up resets that stream '
        'instead of binding it', () async {
      await establishReady(
        'proj-a',
        projectStartMessageBuilder: (pid) => {
          'type': 'project:start',
          'projectId': pid,
        },
      );
      final opening = session.openProject('proj-a', {
        'type': 'project:start',
        'projectId': 'proj-a',
      });
      await Future<void>.delayed(const Duration(milliseconds: 20));
      relay.openedStreams.single.injectStreamReady('proj-a');
      final transport = await opening;

      // The stream ends; a caller re-opening the same transport under a
      // short deadline gets a stream whose first record never comes in time.
      relay.openedStreams.single.end();
      await Future<void>.delayed(const Duration(milliseconds: 20));
      final rebinding = session.openProject('proj-a', {
        'type': 'project:start',
        'projectId': 'proj-a',
      }, timeout: const Duration(milliseconds: 200));
      await Future<void>.delayed(const Duration(milliseconds: 20));
      injectReadyNotice('proj-a');
      await expectLater(
        rebinding,
        throwsA(
          isA<ProjectBindException>().having((e) => e.code, 'code', 'E_TIMEOUT'),
        ),
      );
      expect(relay.openedStreams, hasLength(2));
      final gaveUp = relay.openedStreams[1];
      expect(gaveUp.resetCalled, isTrue);

      gaveUp.injectStreamReady('proj-a');
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(transport.isProjectBound, isFalse);
    });
  });

  group('openProject racing a dispose', () {
    test('waits out the draining transport and hands back a fresh, live one',
        () async {
      await establishReady('proj-a');
      final opening = session.openProject('proj-a', {
        'type': 'project:start',
        'projectId': 'proj-a',
      });
      await Future<void>.delayed(const Duration(milliseconds: 20));
      final first = relay.openedStreams.single;
      first.injectStreamReady('proj-a');
      final old = await opening;

      final disposing = old.dispose();
      await Future<void>.delayed(const Duration(milliseconds: 20));
      StreamTransport? fresh;
      final reopening = session.openProject('proj-a', {
        'type': 'project:start',
        'projectId': 'proj-a',
      }).then((t) => fresh = t);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(fresh, isNull, reason: 'a disposing transport is never handed out');

      first.end();
      await disposing;
      await Future<void>.delayed(const Duration(milliseconds: 20));
      injectReadyNotice('proj-a');
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(relay.openedStreams, hasLength(2));
      relay.openedStreams[1].injectStreamReady('proj-a');
      await reopening;
      expect(identical(fresh, old), isFalse);
      expect(fresh!.isProjectBound, isTrue);
      expect(identical(session.projectTransport('proj-a'), fresh), isTrue);
    });
  });

  group('disposing a bound transport', () {
    test('holds its cap slot until the bridge\'s own FIN drains the stream',
        () async {
      session = await establishSession(relay, handshaker: FakeHandshaker());
      relay.injectRecord(
        encodeFromAgent(
          jsonEncode({'type': 'stream-ready', 'projectId': 'proj-a'}),
        ),
      );
      await Future<void>.delayed(const Duration(milliseconds: 20));
      final opening = session.openProject('proj-a', {
        'type': 'project:start',
        'projectId': 'proj-a',
      });
      await Future<void>.delayed(const Duration(milliseconds: 20));
      final stream = relay.openedStreams.single;
      stream.injectStreamReady('proj-a');
      final transport = await opening;

      final fillers = <Future<StreamTransport>>[
        for (var i = 0; i < kStreamMaxProjectsPerPeer - 1; i++)
          session.openProject('proj-fill-$i', {
            'type': 'project:start',
            'projectId': 'proj-fill-$i',
          }),
      ];
      await Future<void>.delayed(const Duration(milliseconds: 20));

      final disposing = transport.dispose();
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(stream.finishCalled, isTrue);

      await expectLater(
        session.openProject('proj-overflow', {
          'type': 'project:start',
          'projectId': 'proj-overflow',
        }),
        throwsA(
          isA<ProjectBindException>().having(
            (e) => e.code,
            'code',
            'CAP_EXCEEDED',
          ),
        ),
        reason:
            'the disposed transport still counts against the cap until its '
            'records drain',
      );

      stream.end();
      await disposing;

      // The slot is free again — proj-overflow now gets far enough to wait
      // on its OWN readiness (never answered here), so it times out rather
      // than drawing CAP_EXCEEDED. That is the proof the slot freed: a still
      //-held slot would have failed CAP_EXCEEDED synchronously instead.
      await expectLater(
        session.openProject('proj-overflow', {
          'type': 'project:start',
          'projectId': 'proj-overflow',
        }, timeout: const Duration(milliseconds: 300)),
        throwsA(
          isA<ProjectBindException>().having((e) => e.code, 'code', 'E_TIMEOUT'),
        ),
      );

      // Settle the fillers before the test ends. The expectations attach
      // before the rejections land, so no filler's error goes unhandled.
      final settled = [
        for (final f in fillers)
          expectLater(f, throwsA(isA<ProjectBindException>())),
      ];
      for (var i = 0; i < kStreamMaxProjectsPerPeer - 1; i++) {
        rejectStart('proj-fill-$i');
      }
      await Future.wait(settled);
    });
  });

  group('record-size caps on a bound project stream', () {
    test(
      'the project stream is opened with '
      'maxRecordBytes: kStreamProjectBridgeRecordMaxBytes',
      () async {
        await establishReady('proj-a');
        session.openProject('proj-a', {
          'type': 'project:start',
          'projectId': 'proj-a',
        });
        await Future<void>.delayed(const Duration(milliseconds: 20));

        expect(
          relay.openedStreams.single.maxRecordBytes,
          kStreamProjectBridgeRecordMaxBytes,
        );
      },
    );

    test('a 20 MB inbound project record dispatches as one message', () async {
      await establishReady('proj-a');
      final opening = session.openProject('proj-a', {
        'type': 'project:start',
        'projectId': 'proj-a',
      });
      await Future<void>.delayed(const Duration(milliseconds: 20));
      final stream = relay.openedStreams.single;
      stream.injectStreamReady('proj-a');
      final transport = await opening;

      final seen = <Map<String, dynamic>>[];
      final sub = transport.messages.listen((m) => seen.add(m.json));
      final blob = 'a' * (20 * 1024 * 1024);
      stream.injectJson({'type': 'file:content', 'content': blob});
      await Future<void>.delayed(const Duration(milliseconds: 50));

      expect(seen, hasLength(1));
      expect(seen.single['content'], blob);
      await sub.cancel();
    });

    test(
      'a project send over kStreamProjectAppRecordMaxBytes drops '
      'message-too-large and emits MessageTooLarge',
      () async {
        await establishReady('proj-a');
        final opening = session.openProject('proj-a', {
          'type': 'project:start',
          'projectId': 'proj-a',
        });
        await Future<void>.delayed(const Duration(milliseconds: 20));
        final stream = relay.openedStreams.single;
        stream.injectStreamReady('proj-a');
        final transport = await opening;

        final tooLarge = <MessageTooLarge>[];
        final sub = session.messageTooLarge.listen(tooLarge.add);
        final blob = 'a' * (kStreamProjectAppRecordMaxBytes + 1);
        await transport.send({'type': 'git:diff', 'path': blob});
        await Future<void>.delayed(const Duration(milliseconds: 20));

        // The bind's own hydration request may share the stream; the
        // oversized verb must not.
        final sentTypes = stream.sent
            .map((b) => (jsonDecode(utf8.decode(b)) as Map)['type'])
            .toList();
        expect(sentTypes, isNot(contains('git:diff')));
        expect(tooLarge, hasLength(1));
        expect(tooLarge.single.type, 'git:diff');
        await sub.cancel();
      },
    );
  });

  group('request and send outcomes', () {
    Future<StreamTransport> bound(String pid) async {
      await establishReady(pid);
      final opening = session.openProject(pid, {
        'type': 'project:start',
        'projectId': pid,
      });
      await Future<void>.delayed(const Duration(milliseconds: 20));
      relay.openedStreams.single.injectStreamReady(pid);
      return opening;
    }

    test('a request while unbound fails E_NOT_CONNECTED in under 50 ms',
        () async {
      await establishReady('proj-a');
      final transport = (await (() async {
        final opening = session.openProject('proj-a', {
          'type': 'project:start',
          'projectId': 'proj-a',
        });
        await Future<void>.delayed(const Duration(milliseconds: 20));
        relay.openedStreams.single.injectStreamReady('proj-a');
        return opening;
      })());
      relay.openedStreams.single.end();
      await Future<void>.delayed(const Duration(milliseconds: 20));
      final sw = Stopwatch()..start();
      await expectLater(
        transport.request('m'),
        throwsA(
          isA<RpcException>().having((e) => e.code, 'code', 'E_NOT_CONNECTED'),
        ),
      );
      expect(sw.elapsedMilliseconds, lessThan(50));
      expect(await transport.trySend({'type': 'x'}), SendOutcome.notConnected);
    });

    test('session sends report their outcome', () async {
      session = MachineSession(
        relay: relay,
        machineDeviceId: 'm1',
        handshaker: FakeHandshaker(),
      )..start();
      expect(
        await session.sendOnSessionWithOutcome({'type': 'x'}, 'control'),
        SendOutcome.notConnected,
      );
      await session.ensureEstablished();
      expect(
        await session.sendOnSessionWithOutcome({'type': 'x'}, 'control'),
        SendOutcome.accepted,
      );
      expect(
        await session.sendOnSessionWithOutcome({
          'type': 'x',
          'blob': 'y' * (kStreamProjectAppRecordMaxBytes + 1),
        }, 'control'),
        SendOutcome.tooLarge,
      );
      final gate = Completer<void>();
      relay.sendGate = gate;
      final failing = session.sendOnSessionWithOutcome({'type': 'x'}, 'control');
      gate.completeError(StateError('native write failed'));
      expect(await failing, SendOutcome.failed);
    });

    test('project sends report their outcome', () async {
      final transport = await bound('proj-a');
      final stream = relay.openedStreams.single;
      expect(await transport.trySend({'type': 'x'}), SendOutcome.accepted);
      expect(
        await transport.trySend({
          'type': 'x',
          'blob': 'y' * (kStreamProjectAppRecordMaxBytes + 1),
        }),
        SendOutcome.tooLarge,
      );
      stream.failNextSend(PeerSendOutcome.backpressured);
      expect(await transport.trySend({'type': 'x'}), SendOutcome.failed);
      expect(stream.resetCalled, isTrue);
    });

    test('an unencodable project message reports failed and wedges nothing',
        () async {
      final transport = await bound('proj-a');
      final stream = relay.openedStreams.single;
      expect(
        await transport.trySend({'type': 'x', 'v': Object()}),
        SendOutcome.failed,
      );
      await transport.send({'type': 'x', 'v': Object()});
      expect(await transport.trySend({'type': 'y'}), SendOutcome.accepted);
      final types = [
        for (final r in stream.sent) (jsonDecode(utf8.decode(r)) as Map)['type'],
      ];
      expect(types, isNot(contains('x')));
      expect(types.last, 'y');
      expect(stream.resetCalled, isFalse);
    });
  });

  group('release and orphaned transports', () {
    Future<StreamTransport> open(String pid) async {
      final opening = session.openProject(pid, {
        'type': 'project:start',
        'projectId': pid,
      });
      await Future<void>.delayed(const Duration(milliseconds: 20));
      final stream = relay.openedStreams.lastWhere(
        (s) => s.open == ProjectStreamOpen(pid),
      );
      if (!(session.projectTransport(pid)?.isProjectBound ?? false)) {
        stream.injectStreamReady(pid);
      }
      return opening;
    }

    test('the last of two holders disposes only that project transport',
        () async {
      await establishReady('proj-a');
      final a = await open('proj-a');
      expect(identical(await open('proj-a'), a), isTrue);
      injectReadyNotice('proj-b');
      await Future<void>.delayed(const Duration(milliseconds: 20));
      final b = await open('proj-b');
      final aStream = relay.openedStreams.firstWhere(
        (s) => s.open == ProjectStreamOpen('proj-a'),
      );

      await a.release();
      expect(identical(session.projectTransport('proj-a'), a), isTrue);
      expect(a.isProjectBound, isTrue);
      expect(aStream.finishCalled, isFalse);

      final releasing = a.release();
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(aStream.finishCalled, isTrue);
      aStream.end();
      await releasing.timeout(const Duration(seconds: 2));

      expect(session.projectTransport('proj-a'), isNull);
      expect(identical(session.projectTransport('proj-b'), b), isTrue);
      expect(b.isProjectBound, isTrue);
      expect(session.isEstablished, isTrue);
      expect(session.control.isEstablished, isTrue);
      expect(
        await session.sendOnSessionWithOutcome({'type': 'x'}, 'control'),
        SendOutcome.accepted,
      );
    });

    test('a release while an open of the same project is in flight does not '
        'dispose', () async {
      await establishReady('proj-a');
      final opening = session.openProject('proj-a', {
        'type': 'project:start',
        'projectId': 'proj-a',
      });
      await Future<void>.delayed(const Duration(milliseconds: 20));
      final pendingTransport = session.projectTransport('proj-a')!;
      // A superseded holder gives back its hold before the open it raced
      // has handed the transport to anyone.
      await pendingTransport.release();
      relay.openedStreams.single.injectStreamReady('proj-a');
      final transport = await opening;
      expect(identical(transport, pendingTransport), isTrue);
      expect(transport.isProjectBound, isTrue);
      expect(relay.openedStreams.single.finishCalled, isFalse);
    });

    test('a release on the control transport is a no-op', () async {
      session = await establishSession(relay, handshaker: FakeHandshaker());
      final control = session.control;
      await control.release();
      expect(identical(session.control, control), isTrue);
      expect(control.isEstablished, isTrue);
    });

    test('a bind timeout leaves a transport whose dispose completes', () async {
      await establishReady('proj-a');
      final opening = session.openProject('proj-a', {
        'type': 'project:start',
        'projectId': 'proj-a',
      }, timeout: const Duration(milliseconds: 200));
      await expectLater(
        opening,
        throwsA(
          isA<ProjectBindException>().having((e) => e.code, 'code', 'E_TIMEOUT'),
        ),
      );
      await session.dispose().timeout(const Duration(seconds: 2));
    });

    test('a ready-wait timeout is a ProjectBindException', () async {
      session = await establishSession(relay, handshaker: FakeHandshaker());
      await expectLater(
        session.openProject('proj-a', {
          'type': 'project:start',
          'projectId': 'proj-a',
        }, timeout: const Duration(milliseconds: 100)),
        throwsA(
          isA<ProjectBindException>()
              .having((e) => e.code, 'code', 'E_TIMEOUT')
              .having((e) => e.message, 'message', 'project did not start in time'),
        ),
      );
    });
  });
}
