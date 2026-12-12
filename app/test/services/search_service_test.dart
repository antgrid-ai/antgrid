import 'dart:async';

import 'package:flutter_test/flutter_test.dart';

import 'package:antgrid/models/search_models.dart';
import 'package:antgrid/project/project_session.dart';
import 'package:antgrid/services/search_service.dart';
import 'package:antgrid/storage/cached_sessions_store.dart';
import 'package:antgrid_relay_client/antgrid_relay_client.dart';
import '../helpers/fake_agent_transport.dart';
import '../helpers/prefs_test_mock.dart';

/// Holds every send until [release], so a test can see what runs before the
/// transport accepts a frame.
class _HeldSendTransport extends FakeAgentTransport {
  final _gate = Completer<void>();

  void release() => _gate.complete();

  @override
  Future<SendOutcome> trySend(
    Map<String, dynamic> message, {
    String channel = 'control',
  }) async {
    await _gate.future;
    return super.trySend(message, channel: channel);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    useInMemoryPrefs();
  });

  Future<ProjectSession> newSession(
    FakeAgentTransport t, {
    String projectId = 'p',
  }) async {
    final cache = await CachedSessionsStore.open();
    return ProjectSession(
      projectId: projectId,
      transport: t,
      mode: ProjectSessionMode.local,
      cachedSessionsStore: cache,
      onClose: () async => await t.dispose(),
    );
  }

  group('SearchState', () {
    test('default state has empty values', () {
      const state = SearchState();
      expect(state.query, '');
      expect(state.caseSensitive, false);
      expect(state.regex, false);
      expect(state.wholeWord, false);
      expect(state.isSearching, false);
      expect(state.results, isEmpty);
      expect(state.totalMatches, 0);
    });

    test('copyWith updates specified fields', () {
      const state = SearchState();
      final updated = state.copyWith(
        query: 'hello',
        caseSensitive: true,
        isSearching: true,
      );
      expect(updated.query, 'hello');
      expect(updated.caseSensitive, true);
      expect(updated.isSearching, true);
      expect(updated.regex, false); // unchanged
    });

    test('copyWith with clear flags nullifies fields', () {
      final state = const SearchState().copyWith(
        currentRequestId: 'req-1',
        duration: 100,
        engine: 'ripgrep',
        error: 'test',
      );
      final cleared = state.copyWith(
        clearCurrentRequestId: true,
        clearDuration: true,
        clearEngine: true,
        clearError: true,
      );
      expect(cleared.currentRequestId, isNull);
      expect(cleared.duration, isNull);
      expect(cleared.engine, isNull);
      expect(cleared.error, isNull);
    });
  });

  group('SearchFileGroup', () {
    test('addMatches appends to existing matches', () {
      const group = SearchFileGroup(
        path: 'test.dart',
        matches: [
          SearchMatch(
            line: 1,
            column: 1,
            lineContent: 'hello',
            contextBefore: [],
            contextAfter: [],
          ),
        ],
      );
      final updated = group.addMatches([
        const SearchMatch(
          line: 5,
          column: 1,
          lineContent: 'hello again',
          contextBefore: [],
          contextAfter: [],
        ),
      ]);
      expect(updated.matches.length, 2);
      expect(updated.matches[1].line, 5);
    });
  });

  group('SearchService.fromSession', () {
    test('search() sends file:search with seeded projectId', () async {
      final t = FakeAgentTransport();
      final session = await newSession(t, projectId: 'proj-s');
      final svc = SearchService.fromSession(session);

      svc.search('foo');
      await Future<void>.delayed(Duration.zero);

      final sent = t.sent.firstWhere((m) => m['type'] == 'file:search');
      expect(sent['projectId'], 'proj-s');
      expect(sent['query'], 'foo');
      expect(sent['requestId'], isNotNull);

      await svc.dispose();
      await session.close();
    });

    test('file:search-result updates state', () async {
      final t = FakeAgentTransport();
      final session = await newSession(t);
      final svc = SearchService.fromSession(session);

      svc.search('foo');
      await Future<void>.delayed(Duration.zero);
      final reqId = svc.currentState.currentRequestId;
      expect(reqId, isNotNull);

      t.emit('file:search-result', {
        'projectId': 'p',
        'requestId': reqId,
        'matches': [
          {
            'path': 'a.txt',
            'line': 1,
            'column': 0,
            'lineContent': 'foo',
            'contextBefore': <String>[],
            'contextAfter': <String>[],
          },
        ],
      });
      await Future<void>.delayed(Duration.zero);

      expect(svc.currentState.results, hasLength(1));
      expect(svc.currentState.results.first.path, 'a.txt');

      await svc.dispose();
      await session.close();
    });

    test('file:search-done flips isSearching off', () async {
      final t = FakeAgentTransport();
      final session = await newSession(t);
      final svc = SearchService.fromSession(session);

      svc.search('foo');
      await Future<void>.delayed(Duration.zero);
      final reqId = svc.currentState.currentRequestId;

      t.emit('file:search-done', {
        'projectId': 'p',
        'requestId': reqId,
        'totalMatches': 2,
        'totalFiles': 1,
        'duration': 42,
        'engine': 'ripgrep',
      });
      await Future<void>.delayed(Duration.zero);

      expect(svc.currentState.isSearching, isFalse);
      expect(svc.currentState.totalMatches, 2);
      expect(svc.currentState.engine, 'ripgrep');

      await svc.dispose();
      await session.close();
    });

    Map<String, dynamic> hit(String path, int line) => {
      'path': path,
      'line': line,
      'column': 0,
      'lineContent': 'foo',
      'contextBefore': const <String>[],
      'contextAfter': const <String>[],
    };

    Future<void> emitResult(
      FakeAgentTransport t,
      String? reqId,
      List<Map<String, dynamic>> matches,
    ) async {
      t.emit('file:search-result', {
        'projectId': 'p',
        'requestId': reqId,
        'matches': matches,
      });
      await Future<void>.delayed(Duration.zero);
    }

    List<String> shape(SearchService svc) => [
      for (final g in svc.currentState.results)
        '${g.path}:${g.matches.map((m) => m.line).join(',')}',
    ];

    test("a batch keeps first-seen file order, each file's arrival order, "
        'and the same group object for every file it did not touch', () async {
      final t = FakeAgentTransport();
      final session = await newSession(t);
      final svc = SearchService.fromSession(session);

      svc.search('foo');
      await Future<void>.delayed(Duration.zero);
      final reqId = svc.currentState.currentRequestId;

      await emitResult(t, reqId, [
        hit('a', 1),
        hit('b', 1),
        hit('a', 2),
        hit('c', 1),
        hit('b', 2),
      ]);
      expect(shape(svc), ['a:1,2', 'b:1,2', 'c:1']);
      final bGroup = svc.currentState.results[1];

      await emitResult(t, reqId, [hit('c', 2), hit('a', 3), hit('d', 1)]);
      expect(shape(svc), ['a:1,2,3', 'b:1,2', 'c:1,2', 'd:1']);
      expect(identical(svc.currentState.results[1], bGroup), isTrue);

      await svc.dispose();
      await session.close();
    });

    test('a new search drops batches for the one it superseded and groups its '
        'own from scratch', () async {
      final t = FakeAgentTransport();
      final session = await newSession(t);
      final svc = SearchService.fromSession(session);

      svc.search('foo');
      await Future<void>.delayed(Duration.zero);
      final first = svc.currentState.currentRequestId;
      await emitResult(t, first, [hit('a', 1)]);

      svc.search('bar');
      await Future<void>.delayed(Duration.zero);
      await emitResult(t, first, [hit('a', 9)]);
      expect(svc.currentState.results, isEmpty);

      await emitResult(t, svc.currentState.currentRequestId, [hit('a', 5)]);
      expect(shape(svc), ['a:5']);

      await svc.dispose();
      await session.close();
    });

    test('dispose is idempotent', () async {
      final t = FakeAgentTransport();
      final session = await newSession(t);
      final svc = SearchService.fromSession(session);

      await svc.dispose();
      await svc.dispose(); // idempotent

      await session.close();
    });
  });

  group('SearchService idle-timeout (tier-2 streaming action)', () {
    test('a search whose reply never arrives clears isSearching after the idle '
        'window', () async {
      final t = FakeAgentTransport();
      final session = await newSession(t);
      final svc = SearchService.fromSession(
        session,
        searchIdleTimeout: const Duration(milliseconds: 40),
      );

      svc.search('foo');
      expect(svc.currentState.isSearching, isTrue);

      // No result and no file:search-done: the strand. The idle guard must
      // settle the spinner instead of leaving it spinning forever.
      await Future<void>.delayed(const Duration(milliseconds: 150));

      expect(svc.currentState.isSearching, isFalse);
      expect(svc.currentState.error, isNotNull);
      expect(svc.currentState.currentRequestId, isNull);

      await svc.dispose();
      await session.close();
    });

    test(
      'a streaming result resets the idle clock so a live search survives',
      () async {
        final t = FakeAgentTransport();
        final session = await newSession(t);
        final svc = SearchService.fromSession(
          session,
          searchIdleTimeout: const Duration(milliseconds: 80),
        );

        svc.search('foo');
        final reqId = svc.currentState.currentRequestId;

        // A result lands before the idle window elapses, resetting it.
        await Future<void>.delayed(const Duration(milliseconds: 50));
        t.emit('file:search-result', {
          'projectId': 'p',
          'requestId': reqId,
          'matches': [
            {
              'path': 'a.txt',
              'line': 1,
              'column': 0,
              'lineContent': 'foo',
              'contextBefore': <String>[],
              'contextAfter': <String>[],
            },
          ],
        });
        await Future<void>.delayed(const Duration(milliseconds: 50));

        // 100ms total > 80ms idle, but the result at 50ms reset it — still alive.
        expect(svc.currentState.isSearching, isTrue);

        await svc.dispose();
        await session.close();
      },
    );

    test(
      'file:search-done cancels the idle guard — no late stall error',
      () async {
        final t = FakeAgentTransport();
        final session = await newSession(t);
        final svc = SearchService.fromSession(
          session,
          searchIdleTimeout: const Duration(milliseconds: 40),
        );

        svc.search('foo');
        final reqId = svc.currentState.currentRequestId;
        t.emit('file:search-done', {
          'projectId': 'p',
          'requestId': reqId,
          'totalMatches': 0,
          'totalFiles': 0,
          'duration': 1,
          'engine': 'ripgrep',
        });
        await Future<void>.delayed(Duration.zero);
        expect(svc.currentState.isSearching, isFalse);

        // Past the idle window: a settled guard must not fire a spurious error.
        await Future<void>.delayed(const Duration(milliseconds: 100));
        expect(svc.currentState.error, isNull);

        await svc.dispose();
        await session.close();
      },
    );
  });
  group('connection and answer kept apart', () {
    List<Map<String, dynamic>> searches(FakeAgentTransport t) =>
        t.sent.where((m) => m['type'] == 'file:search').toList();

    test('a search that cannot be sent says so, then runs on reconnect', () async {
      final t = FakeAgentTransport()..setEstablishedQuietly(false);
      final session = await newSession(t);
      final svc = SearchService.fromSession(
        session,
        searchIdleTimeout: const Duration(milliseconds: 20),
      );

      svc.search('foo');
      expect(svc.currentState.isSearching, isTrue);
      await Future<void>.delayed(const Duration(milliseconds: 80));

      expect(svc.currentState.isSearching, isFalse);
      expect(svc.currentState.currentRequestId, isNull);
      expect(
        svc.currentState.error,
        'Not connected — search will run when the machine reconnects.',
      );
      expect(searches(t), isEmpty);

      t.setEstablishedQuietly(true);
      await Future<void>.delayed(Duration.zero);
      await Future<void>.delayed(Duration.zero);

      expect(searches(t).single['query'], 'foo');
      expect(svc.currentState.isSearching, isTrue);
      expect(svc.currentState.error, isNull);

      await svc.dispose();
      await session.close();
    });

    test('a search typed since is not overridden by an owed one', () async {
      final t = FakeAgentTransport()..setEstablishedQuietly(false);
      final session = await newSession(t);
      final svc = SearchService.fromSession(session);

      svc.search('foo');
      await Future<void>.delayed(Duration.zero);
      svc.search('');

      t.setEstablishedQuietly(true);
      await Future<void>.delayed(Duration.zero);
      await Future<void>.delayed(Duration.zero);

      expect(searches(t), isEmpty);
      expect(svc.currentState.query, isEmpty);

      await svc.dispose();
      await session.close();
    });

    test('a search refused while connected reads as stalled', () async {
      final t = FakeAgentTransport()..forcedSendOutcome = SendOutcome.failed;
      final session = await newSession(t);
      final svc = SearchService.fromSession(session);

      svc.search('foo');
      await Future<void>.delayed(Duration.zero);

      expect(svc.currentState.isSearching, isFalse);
      expect(svc.currentState.error, contains('stalled'));

      await svc.dispose();
      await session.close();
    });

    test('a later search is not cleared by an earlier unsent one', () async {
      final t = FakeAgentTransport()..forcedSendOutcome = SendOutcome.notConnected;
      final session = await newSession(t);
      final svc = SearchService.fromSession(session);

      svc.search('foo');
      t.forcedSendOutcome = null;
      svc.search('foob');
      await Future<void>.delayed(Duration.zero);

      expect(svc.currentState.isSearching, isTrue);
      expect(svc.currentState.error, isNull);

      await svc.dispose();
      await session.close();
    });

    test('the idle clock starts once the send is accepted', () async {
      final t = _HeldSendTransport();
      final session = await newSession(t);
      final svc = SearchService.fromSession(
        session,
        searchIdleTimeout: const Duration(milliseconds: 30),
      );

      svc.search('foo');
      await Future<void>.delayed(const Duration(milliseconds: 90));
      expect(svc.currentState.isSearching, isTrue);
      expect(svc.currentState.error, isNull);

      t.release();
      await Future<void>.delayed(const Duration(milliseconds: 90));

      expect(svc.currentState.isSearching, isFalse);
      expect(svc.currentState.error, contains('stalled'));

      await svc.dispose();
      await session.close();
    });

    test('a search whose link drops ends at once and reruns on reconnect',
        () async {
      final t = FakeAgentTransport();
      final session = await newSession(t);
      final svc = SearchService.fromSession(
        session,
        searchIdleTimeout: const Duration(seconds: 30),
      );

      svc.search('foo');
      await Future<void>.delayed(Duration.zero);
      expect(searches(t), hasLength(1));
      t.setEstablishedQuietly(false);
      await Future<void>.delayed(Duration.zero);

      expect(svc.currentState.isSearching, isFalse);
      expect(svc.currentState.error, contains('reconnects'));
      expect(svc.currentState.error, isNot(contains('stalled')));

      t.setEstablishedQuietly(true);
      await Future<void>.delayed(Duration.zero);
      await Future<void>.delayed(Duration.zero);

      expect(searches(t), hasLength(2));
      expect(searches(t).last['query'], 'foo');
      expect(
        searches(t).last['requestId'],
        isNot(searches(t).first['requestId']),
      );
      expect(svc.currentState.isSearching, isTrue);
      expect(svc.currentState.error, isNull);

      await svc.dispose();
      await session.close();
    });

    test('a search accepted just as the link drops reruns on reconnect',
        () async {
      final t = _HeldSendTransport();
      final session = await newSession(t);
      final svc = SearchService.fromSession(
        session,
        searchIdleTimeout: const Duration(seconds: 30),
      );

      svc.search('foo');
      await Future<void>.delayed(Duration.zero);
      t.setEstablishedQuietly(false);
      await Future<void>.delayed(Duration.zero);
      t.forcedSendOutcome = SendOutcome.accepted;
      t.release();
      await Future<void>.delayed(Duration.zero);
      await Future<void>.delayed(Duration.zero);

      expect(svc.currentState.isSearching, isFalse);
      expect(svc.currentState.error, contains('reconnects'));

      t.forcedSendOutcome = null;
      t.setEstablishedQuietly(true);
      await Future<void>.delayed(Duration.zero);
      await Future<void>.delayed(Duration.zero);

      expect(searches(t), hasLength(2));
      expect(svc.currentState.isSearching, isTrue);

      await svc.dispose();
      await session.close();
    });

    test('a search the user replaced while away is not rerun', () async {
      final t = FakeAgentTransport();
      final session = await newSession(t);
      final svc = SearchService.fromSession(
        session,
        searchIdleTimeout: const Duration(seconds: 30),
      );

      svc.search('foo');
      await Future<void>.delayed(Duration.zero);
      t.setEstablishedQuietly(false);
      await Future<void>.delayed(Duration.zero);
      svc.search('');

      t.setEstablishedQuietly(true);
      await Future<void>.delayed(Duration.zero);
      await Future<void>.delayed(Duration.zero);

      expect(searches(t), hasLength(1));
      expect(svc.currentState.query, isEmpty);

      await svc.dispose();
      await session.close();
    });
  });
}
