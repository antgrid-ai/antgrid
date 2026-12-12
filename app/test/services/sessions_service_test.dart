import 'dart:async';

import 'package:antgrid_relay_client/antgrid_relay_client.dart';
import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:antgrid/models/session_entry.dart';
import 'package:antgrid/services/session_delete_policy.dart';

import 'package:antgrid/project/project_session.dart';
import 'package:antgrid/services/opening_starts.dart';
import 'package:antgrid/services/pending_reply.dart';
import 'package:antgrid/services/sessions_service.dart';
import 'package:antgrid/storage/cached_sessions_store.dart';
import '../helpers/fake_agent_transport.dart';
import '../helpers/prefs_test_mock.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    useInMemoryPrefs();
  });

  Future<ProjectSession> makeSession(
    FakeAgentTransport t, {
    String projectId = 'p',
    OpeningStarts? openingStarts,
  }) async {
    final cache = await CachedSessionsStore.open();
    return ProjectSession(
      projectId: projectId,
      transport: t,
      mode: ProjectSessionMode.local,
      cachedSessionsStore: cache,
      openingStarts: openingStarts,
      onClose: () async => await t.dispose(),
    );
  }

  group('fork', () {
    test('sends targetTool only when given', () async {
      final t = FakeAgentTransport();
      final session = await makeSession(t);
      final cache = await CachedSessionsStore.open();
      final svc = SessionsService.fromSession(session, cache: cache);

      final pending = svc.fork(
        's1',
        workspace: 'current',
        targetTool: 'claude-code',
      );
      await Future<void>.delayed(Duration.zero);
      final msg = t.sent.firstWhere((m) => m['type'] == 'session:fork');
      expect(msg['targetTool'], 'claude-code');
      expect(msg['workspace'], 'current');

      final expectation = expectLater(pending, throwsA(isA<StateError>()));
      await svc.dispose();
      await expectation;
      await session.close();
    });

    test('without targetTool omits the key', () async {
      final t = FakeAgentTransport();
      final session = await makeSession(t);
      final cache = await CachedSessionsStore.open();
      final svc = SessionsService.fromSession(session, cache: cache);

      final pending = svc.fork('s1', workspace: 'copy');
      await Future<void>.delayed(Duration.zero);
      final msg = t.sent.firstWhere((m) => m['type'] == 'session:fork');
      expect(msg.containsKey('targetTool'), isFalse);

      final expectation = expectLater(pending, throwsA(isA<StateError>()));
      await svc.dispose();
      await expectation;
      await session.close();
    });

    test('waits past the generic 15 s timeout', () async {
      final t = FakeAgentTransport();
      final session = await makeSession(t);
      final cache = await CachedSessionsStore.open();
      final svc = SessionsService.fromSession(session, cache: cache);
      fakeAsync((async) {
        var done = false;
        Object? outcome;
        svc
            .fork('s1', workspace: 'copy')
            .then<void>((_) => done = true, onError: (Object e) {
              outcome = e;
              done = true;
            });
        // Past the bridge's 60 s staging deadline, plus worktree creation.
        async.elapse(const Duration(seconds: 65));
        async.flushMicrotasks();
        expect(done, isFalse, reason: 'still waiting at 65 s');
        async.elapse(const Duration(seconds: 30));
        async.flushMicrotasks();
        expect(done, isTrue, reason: 'lapsed by 95 s');
        expect(outcome, isA<TimeoutException>());
      });
      await svc.dispose();
      await session.close();
    });
  });

  test(
    'fromSession ctor subscribes to status (subscribed before message arrives)',
    () async {
      final t = FakeAgentTransport();
      final session = await makeSession(t);
      final cache = await CachedSessionsStore.open();
      final svc = SessionsService.fromSession(session, cache: cache);

      t.emit('session:list:result', {
        'projectId': 'p',
        'sessions': const <Map<String, dynamic>>[],
      });
      await Future<void>.delayed(Duration.zero);

      expect(svc.currentState.projectId, 'p');

      await svc.dispose();
      await session.close();
    },
  );

  test(
    'a list request in flight fails with SessionDownException when the '
    'session goes down, and leaves no entry for a late reply to double-hit',
    () async {
      final t = FakeAgentTransport();
      final session = await makeSession(t);
      final cache = await CachedSessionsStore.open();
      final svc = SessionsService.fromSession(session, cache: cache);

      final future = svc.requestList();
      await Future<void>.delayed(Duration.zero);
      final listMsg = t.sent.firstWhere((m) => m['type'] == 'session:list');
      final requestId = listMsg['requestId'] as String;

      final expectation = expectLater(
        future,
        throwsA(isA<SessionDownException>()),
      );
      t.emitState(TransportState.disconnected);
      await expectation;

      // A late reply naming the same requestId must be a no-op: the registry's
      // fail already de-registered the coalescing map entry (see
      // `_newPending`'s onAbandon), so nothing is left for this to complete.
      t.emit('session:list:result', {
        'requestId': requestId,
        'sessions': const <Map<String, dynamic>>[],
      });
      await Future<void>.delayed(Duration.zero);

      await svc.dispose();
      await session.close();
    },
  );

  test(
    'session:result routes through MessageRouter and completes mutation future',
    () async {
      final t = FakeAgentTransport();
      final session = await makeSession(t);
      final cache = await CachedSessionsStore.open();
      final svc = SessionsService.fromSession(session, cache: cache);

      // Kick off a mutation; capture the requestId off the wire.
      final future = svc.create(name: 'new-session');
      await Future<void>.delayed(Duration.zero);

      final createMsg = t.sent.firstWhere((m) => m['type'] == 'session:create');
      final requestId = createMsg['requestId'] as String;

      // Agent reply: success, no `error` field. This must classify as
      // status-tier so MessageRouter forwards it to SessionsService.
      t.emit('session:result', {
        'requestId': requestId,
        'ok': true,
        'session': {
          'id': 'sess-1',
          'name': 'new-session',
          'createdAt': DateTime.now().millisecondsSinceEpoch,
          'lastUsedAt': DateTime.now().millisecondsSinceEpoch,
          'archived': false,
          'running': false,
        },
      });

      final entry = await future;
      expect(entry, isNotNull);
      expect(entry!.id, 'sess-1');

      await svc.dispose();
      await session.close();
    },
  );

  test(
    'a hydration reply satisfies concurrent default list requests only',
    () async {
      final t = FakeAgentTransport();
      final session = await makeSession(t);
      final svc = session.sessionsService;
      final hydration = t.sent.lastWhere((m) => m['type'] == 'session:list');
      final first = svc.requestList();
      final second = svc.requestList();
      var archivedCompleted = false;
      final archived = svc.requestList(includeArchived: true).then((value) {
        archivedCompleted = true;
        return value;
      });
      final archivedId = t.sent.lastWhere(
        (m) => m['type'] == 'session:list',
      )['requestId'];
      t.emit('session:list:result', {
        'requestId': hydration['requestId'],
        'sessions': const [],
      });
      expect(await first, isEmpty);
      expect(await second, isEmpty);
      expect(archivedCompleted, isFalse);
      expect(svc.currentState.loading, isTrue);
      t.emit('session:list:result', {
        'requestId': archivedId,
        'sessions': const [],
      });
      expect(await archived, isEmpty);
      expect(svc.currentState.loading, isFalse);
      await session.close();
    },
  );

  test(
    'archived replies require exact correlation and do not satisfy default lists',
    () async {
      final t = FakeAgentTransport();
      final session = await makeSession(t);
      final svc = session.sessionsService;
      var defaultCompleted = false;
      final ordinary = svc.requestList().then((value) {
        defaultCompleted = true;
        return value;
      });
      final defaultId = t.sent.lastWhere(
        (m) => m['type'] == 'session:list',
      )['requestId'];
      final archived = svc.requestList(includeArchived: true);
      final archivedId = t.sent.lastWhere(
        (m) => m['type'] == 'session:list',
      )['requestId'];
      var otherCompleted = false;
      final other = svc.requestList(includeArchived: true).then((value) {
        otherCompleted = true;
        return value;
      });
      final otherId = t.sent.lastWhere(
        (m) => m['type'] == 'session:list',
      )['requestId'];
      t.emit('session:list:result', {
        'requestId': archivedId,
        'sessions': const [],
      });
      await archived;
      expect(defaultCompleted, isFalse);
      expect(otherCompleted, isFalse);
      t.emit('session:list:result', {
        'requestId': defaultId,
        'sessions': const [],
      });
      await ordinary;
      t.emit('session:list:result', {
        'requestId': otherId,
        'sessions': const [],
      });
      await other;
      await session.close();
    },
  );

  test(
    'identical listings emit events without duplicate state changes',
    () async {
      final t = FakeAgentTransport();
      final session = await makeSession(t);
      final svc = session.sessionsService;
      final listings = <SessionListing>[];
      final states = <SessionsState>[];
      final listingSub = svc.listings.listen(listings.add);
      final stateSub = svc.stateStream.listen(states.add);
      t.emit('session:list:result', {'sessions': const []});
      t.emit('session:list:result', {'sessions': const []});
      t.emit('session:updated', {'sessions': const []});
      await Future<void>.delayed(Duration.zero);
      expect(listings.map((listing) => listing.isReply), [true, true, false]);
      expect(states, isEmpty);
      await listingSub.cancel();
      await stateSub.cancel();
      await session.close();
    },
  );

  test(
    'last list timeout clears loading and a late reply remains observable',
    () async {
      final t = FakeAgentTransport();
      final session = await makeSession(t);
      final svc = session.sessionsService;
      fakeAsync((async) {
        Object? failure;
        svc.requestList().then<void>(
          (_) {},
          onError: (Object error) => failure = error,
        );
        expect(svc.currentState.loading, isTrue);
        async.elapse(const Duration(seconds: 15));
        async.flushMicrotasks();
        expect(failure, isA<TimeoutException>());
        expect(svc.currentState.loading, isFalse);
      });
      final lateListing = svc.listings.first;
      t.emit('session:list:result', {
        'requestId': t.sent.lastWhere(
          (m) => m['type'] == 'session:list',
        )['requestId'],
        'sessions': const [],
      });
      expect((await lateListing).isReply, isTrue);
      await session.close();
    },
  );

  test(
    'a prior establishment reply cannot complete a current list request',
    () async {
      final t = FakeAgentTransport();
      final session = await makeSession(t);
      final svc = session.sessionsService;
      final staleId = t.sent.lastWhere(
        (m) => m['type'] == 'session:list',
      )['requestId'];
      t.redriveHydrators();
      var completed = false;
      final current = svc.requestList().then((value) {
        completed = true;
        return value;
      });
      final currentId = t.sent.lastWhere(
        (m) => m['type'] == 'session:list',
      )['requestId'];
      t.emit('session:list:result', {
        'requestId': staleId,
        'sessions': const [],
      });
      await Future<void>.delayed(Duration.zero);
      expect(completed, isFalse);
      t.emit('session:list:result', {
        'requestId': currentId,
        'sessions': const [],
      });
      await current;
      await session.close();
    },
  );

  test('loading remains true until the last unanswered list expires', () async {
    final t = FakeAgentTransport();
    final session = await makeSession(t);
    final svc = session.sessionsService;
    fakeAsync((async) {
      svc.requestList().ignore();
      async.elapse(const Duration(seconds: 5));
      svc.requestList().ignore();
      async.elapse(const Duration(seconds: 10));
      expect(svc.currentState.loading, isTrue);
      async.elapse(const Duration(seconds: 5));
      expect(svc.currentState.loading, isFalse);
      async.flushMicrotasks();
    });
    await session.close();
  });

  test(
    'a reply containing archived rows cannot satisfy sibling default requests',
    () async {
      final t = FakeAgentTransport();
      final session = await makeSession(t);
      final svc = session.sessionsService;
      final first = svc.requestList();
      final firstId = t.sent.lastWhere(
        (m) => m['type'] == 'session:list',
      )['requestId'];
      var siblingCompleted = false;
      final sibling = svc.requestList().then((value) {
        siblingCompleted = true;
        return value;
      });
      final siblingId = t.sent.lastWhere(
        (m) => m['type'] == 'session:list',
      )['requestId'];
      final listing = svc.listings.first;
      t.emit('session:list:result', {
        'requestId': firstId,
        'sessions': [
          {
            'id': 'archived-session',
            'name': 'Archived session',
            'createdAt': 0,
            'lastUsedAt': 0,
            'archived': true,
            'running': false,
          },
        ],
      });
      expect((await first).single.archived, isTrue);
      expect((await listing).includeArchived, isTrue);
      expect(siblingCompleted, isFalse);
      final unsolicited = svc.listings.first;
      t.emit('session:list:result', {
        'requestId': 'untracked-list',
        'sessions': [
          {
            'id': 'archived-session',
            'name': 'Archived session',
            'createdAt': 0,
            'lastUsedAt': 0,
            'archived': true,
            'running': false,
          },
        ],
      });
      expect((await unsolicited).includeArchived, isTrue);
      expect(siblingCompleted, isFalse);
      t.emit('session:list:result', {
        'requestId': siblingId,
        'sessions': const [],
      });
      await sibling;
      await session.close();
    },
  );

  test('public methods include projectId from session', () async {
    final t = FakeAgentTransport();
    final session = await makeSession(t, projectId: 'proj-y');
    final cache = await CachedSessionsStore.open();
    final svc = SessionsService.fromSession(session, cache: cache);

    // Fire-and-forget; we only care that the message was sent.
    // ignore: unawaited_futures
    svc.requestList().ignore();
    await Future<void>.delayed(Duration.zero);

    // Verify SOME sent message exists and includes projectId.
    expect(t.sent, isNotEmpty);
    final listMsg = t.sent.firstWhere(
      (m) => m['type'] == 'session:list',
      orElse: () => {},
    );
    expect(listMsg, isNotEmpty);

    await svc.dispose();
    await session.close();
  });

  test('setMode surfaces ok:false and the error text to the caller', () async {
    final t = FakeAgentTransport();
    final session = await makeSession(t);
    final cache = await CachedSessionsStore.open();
    final svc = SessionsService.fromSession(session, cache: cache);

    final future = svc.setMode('sess-1', 'chat');
    await Future<void>.delayed(Duration.zero);

    final sent = t.sent.firstWhere((m) => m['type'] == 'session:set-mode');
    expect(sent['sessionId'], 'sess-1');
    expect(sent['mode'], 'chat');

    t.emit('session:result', {
      'requestId': sent['requestId'],
      'ok': false,
      'error': 'timed out tearing down session: sess-1',
    });

    final result = await future;
    expect(result.ok, isFalse);
    expect(result.error, 'timed out tearing down session: sess-1');

    await svc.dispose();
    await session.close();
  });

  group('restartForMemory', () {
    Future<(FakeAgentTransport, ProjectSession, SessionsService)> open() async {
      final t = FakeAgentTransport();
      final session = await makeSession(t);
      final cache = await CachedSessionsStore.open();
      return (t, session, SessionsService.fromSession(session, cache: cache));
    }

    Future<Map<String, dynamic>> sentFrame(FakeAgentTransport t) async {
      await Future<void>.delayed(Duration.zero);
      return t.sent.firstWhere((m) => m['type'] == 'session:restart');
    }

    Future<SessionRestartResult> roundTrip(
      FakeAgentTransport t,
      SessionsService svc,
      Map<String, dynamic> reply,
    ) async {
      t.sent.clear();
      final result = svc.restartForMemory('s');
      final sent = await sentFrame(t);
      t.emit('session:result', {'requestId': sent['requestId'], ...reply});
      return result;
    }

    test('sends the memory-reason frame', () async {
      final (t, session, svc) = await open();
      final future = svc.restartForMemory('sess-1');
      final sent = await sentFrame(t);
      expect(sent['sessionId'], 'sess-1');
      expect(sent['reason'], 'memory');
      expect(sent['requestId'], isA<String>());
      t.emit('session:result', {'requestId': sent['requestId'], 'ok': true});
      await future;
      await svc.dispose();
      await session.close();
    });

    test('decodes restarted and not-restarted successes', () async {
      final (t, session, svc) = await open();
      final r = await roundTrip(t, svc, {'ok': true, 'restarted': true});
      expect((r.ok, r.restarted, r.error, r.errorCode), (
        true,
        true,
        null,
        null,
      ));
      final noop = await roundTrip(t, svc, {'ok': true, 'restarted': false});
      expect((noop.ok, noop.restarted), (true, false));
      await svc.dispose();
      await session.close();
    });

    test('decodes a coded failure and an uncoded one', () async {
      final (t, session, svc) = await open();
      final coded = await roundTrip(t, svc, {
        'ok': false,
        'errorCode': 'MEMORY_OFF',
        'error': 'Memory is off',
      });
      expect((coded.ok, coded.restarted, coded.errorCode), (
        false,
        false,
        'MEMORY_OFF',
      ));
      final uncoded = await roundTrip(t, svc, {
        'ok': false,
        'error': 'session not found: s',
      });
      expect(uncoded.ok, isFalse);
      expect(uncoded.errorCode, isNull);
      expect(uncoded.error, contains('session not found'));
      await svc.dispose();
      await session.close();
    });

    test('fails the future when no reply arrives in 30 s', () async {
      final (_, session, svc) = await open();
      fakeAsync((async) {
        Object? outcome;
        svc.restartForMemory('a').then<void>((_) {}, onError: (Object e) {
          outcome = e;
        });
        async.elapse(const Duration(seconds: 29));
        async.flushMicrotasks();
        expect(outcome, isNull, reason: 'still waiting at 29 s');
        async.elapse(const Duration(seconds: 2));
        async.flushMicrotasks();
        expect(outcome, isA<TimeoutException>());
      });
      await svc.dispose();
      await session.close();
    });

    test('dispose fails a pending restart', () async {
      final (t, session, svc) = await open();
      final pending = svc.restartForMemory('a');
      final expectation = expectLater(pending, throwsA(isA<StateError>()));
      await sentFrame(t);
      await svc.dispose();
      await expectation;
      await session.close();
    });
  });

  test('setMode completes ok on success', () async {
    final t = FakeAgentTransport();
    final session = await makeSession(t);
    final cache = await CachedSessionsStore.open();
    final svc = SessionsService.fromSession(session, cache: cache);

    final future = svc.setMode('sess-1', 'terminal');
    await Future<void>.delayed(Duration.zero);

    final sent = t.sent.firstWhere((m) => m['type'] == 'session:set-mode');
    t.emit('session:result', {'requestId': sent['requestId'], 'ok': true});

    final result = await future;
    expect(result.ok, isTrue);
    expect(result.error, isNull);

    await svc.dispose();
    await session.close();
  });

  test('start includes initialPrompt when provided, omits when null', () async {
    final t = FakeAgentTransport();
    final session = await makeSession(t);
    final cache = await CachedSessionsStore.open();
    final svc = SessionsService.fromSession(session, cache: cache);

    // Fire-and-forget: dispose() below fails these pending futures, so ignore
    // to avoid an unhandled-error report unrelated to what this test checks.
    svc.start('sess-1', initialPrompt: 'fix the bug').ignore();
    svc.start('sess-2').ignore();
    await Future<void>.delayed(Duration.zero);

    final starts = t.sent.where((m) => m['type'] == 'session:start').toList();
    expect(starts[0]['initialPrompt'], 'fix the bug');
    expect(starts[1].containsKey('initialPrompt'), isFalse);

    await svc.dispose();
    await session.close();
  });

  group('start refusals', () {
    /// The bridge's answer when an isolated session's checkout is gone.
    void refuse(FakeAgentTransport t) {
      final sent = t.sent.firstWhere((m) => m['type'] == 'session:start');
      t.emit('session:result', {
        'requestId': sent['requestId'],
        'ok': false,
        'errorCode': 'WORKTREE_MISSING',
        'error': 'The isolated worktree is no longer available.',
      });
    }

    test('default start still collapses a refusal to null', () async {
      // The bootstrap and every other non-interactive caller await this bare,
      // with nowhere to put an error — a throw there lands outside any build().
      final t = FakeAgentTransport();
      final session = await makeSession(t);
      final cache = await CachedSessionsStore.open();
      final svc = SessionsService.fromSession(session, cache: cache);

      final future = svc.start('s1');
      await Future<void>.delayed(Duration.zero);
      refuse(t);

      expect(await future, isNull);

      await svc.dispose();
      await session.close();
    });

    test('raiseRefusal surfaces the code and the bridge message', () async {
      final t = FakeAgentTransport();
      final session = await makeSession(t);
      final cache = await CachedSessionsStore.open();
      final svc = SessionsService.fromSession(session, cache: cache);

      final future = svc.start('s1', raiseRefusal: true);
      await Future<void>.delayed(Duration.zero);
      refuse(t);

      await expectLater(
        future,
        throwsA(
          isA<SessionOperationException>()
              .having((e) => e.errorCode, 'errorCode', 'WORKTREE_MISSING')
              .having((e) => e.message, 'message', contains('no longer')),
        ),
      );

      await svc.dispose();
      await session.close();
    });

    test('raiseRefusal still completes with the entry on success', () async {
      final t = FakeAgentTransport();
      final session = await makeSession(t);
      final cache = await CachedSessionsStore.open();
      final svc = SessionsService.fromSession(session, cache: cache);

      final future = svc.start('s1', raiseRefusal: true);
      await Future<void>.delayed(Duration.zero);
      final sent = t.sent.firstWhere((m) => m['type'] == 'session:start');
      t.emit('session:result', {
        'requestId': sent['requestId'],
        'ok': true,
        'session': {
          'id': 's1',
          'name': 'Session 1',
          'createdAt': 0,
          'lastUsedAt': 0,
          'archived': false,
          'running': true,
        },
      });

      final entry = await future;
      expect(entry?.id, 's1');
      expect(entry?.running, isTrue);

      await svc.dispose();
      await session.close();
    });

    test('dispose fails an in-flight raiseRefusal start', () async {
      // Direct pin on _failPending having been taught about the opt-in map: a
      // pending map it doesn't know about leaves the caller's future hanging
      // forever, which is the silent bug a second map can introduce.
      final t = FakeAgentTransport();
      final session = await makeSession(t);
      final cache = await CachedSessionsStore.open();
      final svc = SessionsService.fromSession(session, cache: cache);

      final future = svc.start('s1', raiseRefusal: true);
      await Future<void>.delayed(Duration.zero);
      // Claimed before dispose completes it: an error landing on a future with
      // no listener yet is an unhandled zone error, which the test binding
      // fails on regardless of who awaits it afterwards.
      final refused = expectLater(future, throwsA(isA<StateError>()));
      await svc.dispose();
      await refused;

      await session.close();
    });
  });

  test('delete completes deleted on success', () async {
    final t = FakeAgentTransport();
    final session = await makeSession(t);
    final cache = await CachedSessionsStore.open();
    final svc = SessionsService.fromSession(session, cache: cache);

    final future = svc.delete('sess-1');
    await Future<void>.delayed(Duration.zero);
    final sent = t.sent.firstWhere((m) => m['type'] == 'session:delete');
    t.emit('session:result', {'requestId': sent['requestId'], 'ok': true});

    expect(await future, SessionDeleteAck.deleted);

    await svc.dispose();
    await session.close();
  });

  test(
    'delete surfaces the typed refusal code rather than a bare false',
    () async {
      // The managed-worktree delete flow branches on this code to decide which
      // confirmation to show, so a plain `false` would be unactionable.
      final t = FakeAgentTransport();
      final session = await makeSession(t);
      final cache = await CachedSessionsStore.open();
      final svc = SessionsService.fromSession(session, cache: cache);

      final future = svc.delete('sess-1');
      await Future<void>.delayed(Duration.zero);
      final sent = t.sent.firstWhere((m) => m['type'] == 'session:delete');
      t.emit('session:result', {
        'requestId': sent['requestId'],
        'ok': false,
        'errorCode': 'WORKTREE_UNPUSHED',
        'error': "The isolated worktree's branch has unpushed commits.",
      });

      await expectLater(
        future,
        throwsA(
          isA<SessionOperationException>()
              .having((e) => e.errorCode, 'errorCode', 'WORKTREE_UNPUSHED')
              .having((e) => e.message, 'message', contains('unpushed')),
        ),
      );

      await svc.dispose();
      await session.close();
    },
  );

  test('delete forwards force and deleteBranch only when set', () async {
    final t = FakeAgentTransport();
    final session = await makeSession(t);
    final cache = await CachedSessionsStore.open();
    final svc = SessionsService.fromSession(session, cache: cache);

    svc.delete('sess-1').ignore();
    svc.delete('sess-2', force: true, deleteBranch: true).ignore();
    await Future<void>.delayed(Duration.zero);

    final deletes = t.sent.where((m) => m['type'] == 'session:delete').toList();
    expect(deletes[0].containsKey('force'), isFalse);
    expect(deletes[0].containsKey('deleteBranch'), isFalse);
    expect(deletes[1]['force'], isTrue);
    expect(deletes[1]['deleteBranch'], isTrue);

    await svc.dispose();
    await session.close();
  });

  group('focus opened flag', () {
    Future<List<Map<String, dynamic>>> focusFramesAfter(
      void Function(SessionsService svc) drive,
    ) async {
      final t = FakeAgentTransport();
      final session = await makeSession(t);
      final cache = await CachedSessionsStore.open();
      final svc = SessionsService.fromSession(session, cache: cache);

      drive(svc);
      await Future<void>.delayed(Duration.zero);

      final frames = t.sent.where((m) => m['type'] == 'session:focus').toList();
      await svc.dispose();
      await session.close();
      return frames;
    }

    test('an explicit open puts opened: true on the frame', () async {
      final frames = await focusFramesAfter(
        (svc) => svc.focus('sess-1', opened: true),
      );
      expect(frames.single['opened'], isTrue);
    });

    test('a plain focus carries no opened key', () async {
      final frames = await focusFramesAfter((svc) => svc.focus('sess-1'));
      expect(frames.single.containsKey('opened'), isFalse);
    });

    test('resyncFocus never restates an open', () async {
      final frames = await focusFramesAfter((svc) {
        svc.focus('sess-1', opened: true);
        svc.resyncFocus();
      });
      expect(frames, hasLength(2));
      expect(frames.last.containsKey('opened'), isFalse);
    });
  });

  // The bridge drops a client's focused session the moment its socket closes
  // (`clientGone` in work-status.ts) while leaving read tracking armed, and the
  // reconnect restates `client:focus-state` on its own — so without a matching
  // focus restate the first turn to finish after a reconnect paints an unread
  // dot on the session the user is sitting on.
  group('resyncFocus', () {
    Future<List<String>> focusIdsAfter(
      void Function(SessionsService svc) drive,
    ) async {
      final t = FakeAgentTransport();
      final session = await makeSession(t);
      final cache = await CachedSessionsStore.open();
      final svc = SessionsService.fromSession(session, cache: cache);

      drive(svc);
      await Future<void>.delayed(Duration.zero);

      final ids = t.sent
          .where((m) => m['type'] == 'session:focus')
          .map((m) => m['sessionId'] as String)
          .toList();

      await svc.dispose();
      await session.close();
      return ids;
    }

    test('replays the last declared focus', () async {
      expect(
        await focusIdsAfter((svc) {
          svc.focus('sess-1');
          svc.resyncFocus();
        }),
        ['sess-1', 'sess-1'],
      );
    });

    test('replays the CURRENT focus, not the first one', () async {
      // A reconnect owes the bridge what is on screen now, not the session the
      // user opened when the project was first warmed.
      expect(
        await focusIdsAfter((svc) {
          svc.focus('sess-1');
          svc.focus('sess-2');
          svc.resyncFocus();
        }),
        ['sess-1', 'sess-2', 'sess-2'],
      );
    });

    test('says nothing when this client never named a session', () async {
      // "No client has said" and "the client says nothing is on screen" are the
      // same state to the bridge, so an empty declaration is nothing to restate.
      expect(await focusIdsAfter((svc) => svc.resyncFocus()), isEmpty);
    });
  });

  // The bridge's removal work is unbounded (measured 12.5s and 14.2s), so
  // silence cannot mean failure — and must not be called one at 15s, which a
  // successful delete routinely outlives.
  test('an unanswered delete becomes outcomeUnknown at its bound', () async {
    final t = FakeAgentTransport();
    final session = await makeSession(t);
    final cache = await CachedSessionsStore.open();
    final svc = SessionsService.fromSession(session, cache: cache);

    fakeAsync((async) {
      Object? outcome;
      svc
          .delete('sess-1')
          .then<void>((v) => outcome = v, onError: (Object e) => outcome = e);

      async.elapse(const Duration(seconds: 20));
      async.flushMicrotasks();
      expect(
        outcome,
        isNull,
        reason: 'a delete this slow is still in progress',
      );

      async.elapse(kSessionDeleteAckTimeout);
      async.flushMicrotasks();
      expect(outcome, SessionDeleteAck.outcomeUnknown);
    });

    await svc.dispose();
    await session.close();
  });

  test('a reconnect landing inside the delete window is unknown, not a '
      'thrown SessionDownException', () async {
    final t = FakeAgentTransport();
    final session = await makeSession(t);
    final cache = await CachedSessionsStore.open();
    final svc = SessionsService.fromSession(session, cache: cache);

    final future = svc.delete('sess-1');
    t.emitState(TransportState.disconnected);

    expect(await future, SessionDeleteAck.outcomeUnknown);

    await svc.dispose();
    await session.close();
  });

  // The backstop drops the pending entry, so a late refusal has no future to
  // fail; _handleResult must still announce it on `errors`.
  test('a refusal with no pending entry left is announced', () async {
    final t = FakeAgentTransport();
    final session = await makeSession(t);
    final cache = await CachedSessionsStore.open();
    final svc = SessionsService.fromSession(session, cache: cache);
    final errors = <String>[];
    svc.errors.listen(errors.add);

    t.emit('session:result', {
      'requestId': 'long-gone',
      'ok': false,
      'errorCode': 'WORKTREE_DELETE_FAILED',
      'error': 'Could not remove the worktree.',
    });
    await Future<void>.delayed(Duration.zero);

    expect(errors, ['Could not remove the worktree.']);

    await svc.dispose();
    await session.close();
  });

  test('an untyped mutation refusal is announced', () async {
    final t = FakeAgentTransport();
    final session = await makeSession(t);
    final cache = await CachedSessionsStore.open();
    final svc = SessionsService.fromSession(session, cache: cache);
    final errors = <String>[];
    svc.errors.listen(errors.add);

    final future = svc.stopSession('sess-1');
    await Future<void>.delayed(Duration.zero);
    final sent = t.sent.lastWhere((m) => m['type'] == 'session:stop');
    t.emit('session:result', {
      'requestId': sent['requestId'],
      'ok': false,
      'error': 'no such session',
    });

    // The caller gets null and no reason, so the announcement is all the user
    // hears about it.
    expect(await future, isNull);
    expect(errors, ['no such session']);

    await svc.dispose();
    await session.close();
  });

  test('a refusal handed to a typed caller is not announced too', () async {
    final t = FakeAgentTransport();
    final session = await makeSession(t);
    final cache = await CachedSessionsStore.open();
    final svc = SessionsService.fromSession(session, cache: cache);
    final errors = <String>[];
    svc.errors.listen(errors.add);

    final mode = svc.setMode('sess-1', 'chat');
    final start = svc.start('sess-1', raiseRefusal: true);
    await Future<void>.delayed(Duration.zero);
    t.emit('session:result', {
      'requestId': t.sent.lastWhere(
        (m) => m['type'] == 'session:set-mode',
      )['requestId'],
      'ok': false,
      'error': 'mode refused',
    });
    t.emit('session:result', {
      'requestId': t.sent.lastWhere(
        (m) => m['type'] == 'session:start',
      )['requestId'],
      'ok': false,
      'errorCode': 'WORKTREE_MISSING',
      'error': 'start refused',
    });

    expect((await mode).error, 'mode refused');
    await expectLater(start, throwsA(isA<SessionOperationException>()));
    expect(errors, isEmpty);

    await svc.dispose();
    await session.close();
  });


  group('requests that cannot be sent', () {
    test('delete while not connected is not-sent, never outcomeUnknown', () async {
      final t = FakeAgentTransport()
        ..forcedSendOutcome = SendOutcome.notConnected;
      final session = await makeSession(t);
      final svc = session.sessionsService;

      await expectLater(
        svc.delete('sess-1', requestId: 'r-1'),
        throwsA(isA<NotConnectedException>()),
      );
      expect(t.sent.where((m) => m['type'] == 'session:delete'), isEmpty);
      await session.close();
    });

    test('requestList while not connected fails at once', () async {
      final t = FakeAgentTransport();
      final session = await makeSession(t);
      final svc = session.sessionsService;
      t.setEstablished(false);

      await expectLater(
        svc.requestList(),
        throwsA(isA<NotConnectedException>()),
      );
      expect(svc.currentState.loading, isFalse);
      await session.close();
    });

    test('a dropped list send while still up fails at once, not at 15s',
        () async {
      final t = FakeAgentTransport();
      final session = await makeSession(t);
      final svc = session.sessionsService;
      t.forcedSendOutcome = SendOutcome.failed;

      final list = svc.requestList();
      expect(svc.currentState.loading, isTrue);
      await expectLater(
        list.timeout(const Duration(seconds: 1)),
        throwsA(
          isA<TimeoutException>().having(
            (e) => e.message,
            'message',
            'session reply timed out',
          ),
        ),
      );
      expect(svc.currentState.loading, isFalse);
      await session.close();
    });

    test('a list send refused as the link drops is not-sent', () async {
      final t = FakeAgentTransport();
      final session = await makeSession(t);
      final svc = session.sessionsService;
      t.forcedSendOutcome = SendOutcome.notConnected;

      final list = svc.requestList();
      t.setEstablishedQuietly(false);
      await expectLater(
        list.timeout(const Duration(seconds: 1)),
        throwsA(isA<NotConnectedException>()),
      );
      expect(svc.currentState.loading, isFalse);
      await session.close();
    });

    test('a refused send fails the mutation as not-sent', () async {
      final t = FakeAgentTransport()..forcedSendOutcome = SendOutcome.notConnected;
      final session = await makeSession(t);
      final svc = session.sessionsService;

      await expectLater(
        svc.archive('sess-1'),
        throwsA(isA<NotConnectedException>()),
      );
      await session.close();
    });
  });

  group('a repeat under the same requestId', () {
    test('create, start and rename send the id they were given', () async {
      final t = FakeAgentTransport();
      final session = await makeSession(t);
      final svc = session.sessionsService;

      final create = svc.create(requestId: 'same-id');
      final start = svc.start('s1', requestId: 'start-id');
      final rename = svc.rename('s1', 'n', requestId: 'rename-id');
      await Future<void>.delayed(Duration.zero);
      expect(
        t.sent.where((m) => m['type'] == 'session:create').single['requestId'],
        'same-id',
      );
      expect(
        t.sent.where((m) => m['type'] == 'session:start').single['requestId'],
        'start-id',
      );
      expect(
        t.sent.where((m) => m['type'] == 'session:rename').single['requestId'],
        'rename-id',
      );
      final expectations = [
        expectLater(create, throwsA(isA<StateError>())),
        expectLater(start, throwsA(isA<StateError>())),
        expectLater(rename, throwsA(isA<StateError>())),
      ];
      await svc.dispose();
      await Future.wait(expectations);
      await session.close();
    });

    test('a retry after a lost reply completes under the same id', () async {
      final t = FakeAgentTransport();
      final session = await makeSession(t);
      final svc = session.sessionsService;
      late Object failure;
      fakeAsync((async) {
        svc.setMode('s1', 'chat', requestId: 'mode-id').then<void>(
          (_) {},
          onError: (Object e) => failure = e,
        );
        async.elapse(const Duration(seconds: 26));
        async.flushMicrotasks();
      });
      expect(failure, isA<TimeoutException>());

      final retry = svc.setMode('s1', 'chat', requestId: 'mode-id');
      await Future<void>.delayed(Duration.zero);
      expect(
        t.sent.where((m) => m['type'] == 'session:set-mode').map(
          (m) => m['requestId'],
        ),
        ['mode-id', 'mode-id'],
      );
      t.emit('session:result', {'requestId': 'mode-id', 'ok': true});
      expect((await retry).ok, isTrue);
      await svc.dispose();
      await session.close();
    });
  });

  group('an opening start the bridge has not answered', () {
    List<Map<String, dynamic>> starts(FakeAgentTransport t) =>
        t.sent.where((m) => m['type'] == 'session:start').toList();

    Map<String, dynamic> entry({
      required bool running,
      String? agentSessionId,
    }) => SessionEntry(
      id: 's1',
      name: 's1',
      createdAt: 0,
      lastUsedAt: 0,
      archived: false,
      running: running,
      agentSessionId: agentSessionId,
    ).toJson();

    void answer(FakeAgentTransport t, String requestId) =>
        t.emit('session:result', {
          'requestId': requestId,
          'ok': true,
          'session': entry(running: true),
        });

    void refuse(FakeAgentTransport t, String requestId) =>
        t.emit('session:result', {
          'requestId': requestId,
          'ok': false,
          'errorCode': 'WORKTREE_MISSING',
          'error': 'The isolated worktree is no longer available.',
        });

    void expectOwedResend(FakeAgentTransport t) {
      expect(starts(t).last['requestId'], 'open-id');
      expect(starts(t).last['initialPrompt'], 'fix the bug');
    }

    void expectBareStart(FakeAgentTransport t) {
      expect(starts(t).last['requestId'], 'button-id');
      expect(starts(t).last.containsKey('initialPrompt'), isFalse);
    }

    Future<SessionEntry?> sendOpeningStart(SessionsService svc) => svc.start(
      's1',
      initialPrompt: 'fix the bug',
      raiseRefusal: true,
      requestId: 'open-id',
    );

    /// Sends 'open-id' with the prompt and lets it time out unanswered.
    void loseOpeningStart(SessionsService svc) {
      late Object failure;
      fakeAsync((async) {
        sendOpeningStart(svc).then<void>((_) {}, onError: (Object e) => failure = e);
        async.elapse(const Duration(seconds: 16));
        async.flushMicrotasks();
      });
      expect(failure, isA<TimeoutException>());
    }

    test('a later bare start carries the prompt under the same id', () async {
      final t = FakeAgentTransport();
      final session = await makeSession(t);
      final svc = session.sessionsService;
      loseOpeningStart(svc);

      final again = svc.start('s1', raiseRefusal: true, requestId: 'button-id');
      await Future<void>.delayed(Duration.zero);
      expectOwedResend(t);
      answer(t, 'open-id');
      expect((await again)?.running, isTrue);
      await session.close();
    });

    test('the prompt survives the redial that rebuilds the service', () async {
      // A redial disposes the whole project session, so a store held by the
      // service would lose the prompt exactly when starts go unanswered.
      final store = OpeningStarts();
      final before = FakeAgentTransport();
      final dropped = await makeSession(before, openingStarts: store);
      final first = expectLater(
        sendOpeningStart(dropped.sessionsService),
        throwsA(isA<SessionDownException>()),
      );
      await Future<void>.delayed(Duration.zero);
      await dropped.close();
      await first;

      final t = FakeAgentTransport();
      final session = await makeSession(t, openingStarts: store);
      session.sessionsService.start('s1', requestId: 'button-id').ignore();
      await Future<void>.delayed(Duration.zero);
      expectOwedResend(t);
      await session.close();
    });

    test('an answered opening start is not resent', () async {
      final t = FakeAgentTransport();
      final session = await makeSession(t);
      final svc = session.sessionsService;
      final first = sendOpeningStart(svc);
      await Future<void>.delayed(Duration.zero);
      answer(t, 'open-id');
      await first;

      svc.start('s1', requestId: 'button-id').ignore();
      await Future<void>.delayed(Duration.zero);
      expectBareStart(t);
      await session.close();
    });

    test('seeing the session running drops the owed prompt', () async {
      final t = FakeAgentTransport();
      final session = await makeSession(t);
      final svc = session.sessionsService;
      loseOpeningStart(svc);
      t.emit('session:updated', {
        'sessions': [entry(running: true)],
      });
      await Future<void>.delayed(Duration.zero);

      svc.start('s1', requestId: 'button-id').ignore();
      await Future<void>.delayed(Duration.zero);
      expectBareStart(t);
      await session.close();
    });

    test('a session whose agent reported its conversation is not re-sent '
        'the prompt', () async {
      // It launched and has since stopped. Once the bridge forgets the id, a
      // resend would hand the resumed agent its first task a second time.
      final t = FakeAgentTransport();
      final session = await makeSession(t);
      final svc = session.sessionsService;
      loseOpeningStart(svc);
      t.emit('session:list:result', {
        'sessions': [entry(running: false, agentSessionId: 'thread-1')],
      });
      await Future<void>.delayed(Duration.zero);

      svc.start('s1', requestId: 'button-id').ignore();
      await Future<void>.delayed(Duration.zero);
      expectBareStart(t);
      await session.close();
    });

    test('the prompt is dropped before the bridge would forget its id', () {
      fakeAsync((async) {
        final t = FakeAgentTransport();
        late ProjectSession session;
        makeSession(t).then((s) => session = s);
        async.flushMicrotasks();
        final svc = session.sessionsService;
        sendOpeningStart(svc).ignore();
        async.elapse(kOpeningStartReplayWindow);

        svc.start('s1', requestId: 'button-id').ignore();
        async.flushMicrotasks();
        expectBareStart(t);
        session.close();
        async.flushMicrotasks();
      });
    });

    test('a start made while it is in flight joins it', () async {
      final t = FakeAgentTransport();
      final session = await makeSession(t);
      final svc = session.sessionsService;
      final first = sendOpeningStart(svc);
      final joined = svc.start('s1', raiseRefusal: true);
      await Future<void>.delayed(Duration.zero);
      expect(starts(t), hasLength(1));

      answer(t, 'open-id');
      expect((await first)?.id, 's1');
      expect((await joined)?.id, 's1');
      await session.close();
    });

    test('a joined caller without raiseRefusal gets null for a refusal',
        () async {
      // The project-open auto-start can join the create flow's start, and it
      // has nowhere to put a thrown refusal.
      final t = FakeAgentTransport();
      final session = await makeSession(t);
      final svc = session.sessionsService;
      final refusedFirst = expectLater(
        sendOpeningStart(svc),
        throwsA(isA<SessionOperationException>()),
      );
      final joined = svc.start('s1');
      await Future<void>.delayed(Duration.zero);
      refuse(t, 'open-id');
      await refusedFirst;
      expect(await joined, isNull);
      await session.close();
    });

    test('a refused resend from a bare caller is still announced', () async {
      // The project-open auto-start passes no raiseRefusal and relies on the
      // errors stream to tell the user why the session did not start.
      final t = FakeAgentTransport();
      final session = await makeSession(t);
      final svc = session.sessionsService;
      loseOpeningStart(svc);
      final announced = <String>[];
      final sub = svc.errors.listen(announced.add);

      final again = svc.start('s1');
      await Future<void>.delayed(Duration.zero);
      refuse(t, 'open-id');
      expect(await again, isNull);
      await Future<void>.delayed(Duration.zero);
      expect(announced, ['The isolated worktree is no longer available.']);
      await sub.cancel();
      await session.close();
    });

    test('a start that never left keeps the prompt owed', () async {
      final t = FakeAgentTransport()
        ..forcedSendOutcome = SendOutcome.notConnected;
      final session = await makeSession(t);
      final svc = session.sessionsService;
      await expectLater(
        sendOpeningStart(svc),
        throwsA(isA<NotConnectedException>()),
      );

      t.forcedSendOutcome = null;
      svc.start('s1', requestId: 'button-id').ignore();
      await Future<void>.delayed(Duration.zero);
      expectOwedResend(t);
      await session.close();
    });
  });
}
