import 'dart:async';

import 'package:antgrid_relay_client/antgrid_relay_client.dart'
    show RpcDeadline, RpcException;
import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:antgrid/models/agent_event.dart';
import 'package:antgrid/models/fetch_status.dart';
import 'package:antgrid/project/project_session.dart';
import 'package:antgrid/services/agent_session_service.dart';
import 'package:antgrid/storage/cached_sessions_store.dart';
import '../helpers/fake_agent_transport.dart';
import '../helpers/prefs_test_mock.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(useInMemoryPrefs);

  Future<void> pumpPastDeltaFlush() => Future<void>.delayed(
    kAgentDeltaFlushInterval + const Duration(milliseconds: 20),
  );

  Future<ProjectSession> newSession(FakeAgentTransport t) async {
    final cache = await CachedSessionsStore.open();
    return ProjectSession(
      projectId: 'p',
      transport: t,
      mode: ProjectSessionMode.local,
      cachedSessionsStore: cache,
      onClose: () async => await t.dispose(),
    );
  }

  // A relay session starts NOT established: its E2E stream must establish before
  // an RPC can be carried (a send before then is silently dropped). Drive the
  // fake with `t.setEstablished(false)` before use and `t.setEstablished(true)`
  // to simulate the handshake completing (which re-drives hydrators).
  Future<ProjectSession> newRelaySession(FakeAgentTransport t) async {
    final cache = await CachedSessionsStore.open();
    return ProjectSession(
      projectId: 'p',
      transport: t,
      mode: ProjectSessionMode.relay,
      cachedSessionsStore: cache,
      onClose: () async => await t.dispose(),
    );
  }

  test(
    'stateFor starts loading until the first session-scoped agent frame',
    () async {
      final t = FakeAgentTransport();
      final session = await newSession(t);
      final svc = AgentSessionService.fromSession(session);

      expect(svc.stateFor('p').loading, isTrue);

      t.emit('agent:capabilities', {
        'sessionId': 'p',
        'models': [
          {'id': 'gpt-5.2', 'name': 'GPT-5.2'},
        ],
      });
      await Future<void>.delayed(Duration.zero);

      expect(svc.stateFor('p').loading, isFalse);
    },
  );

  test('assembles a turn with an item and applies a delta', () async {
    final t = FakeAgentTransport();
    final session = await newSession(t);
    final svc = AgentSessionService.fromSession(session);

    t.emit('agent:turn-start', {'sessionId': 'p', 'turnId': 't1'});
    t.emit('agent:item-added', {
      'sessionId': 'p',
      'turnId': 't1',
      'itemId': 'i1',
      'item': {
        'itemId': 'i1',
        'kind': 'message',
        'role': 'assistant',
        'text': 'He',
      },
    });
    t.emit('agent:item-delta', {
      'sessionId': 'p',
      'turnId': 't1',
      'itemId': 'i1',
      'textChunk': 'llo',
    });
    await pumpPastDeltaFlush();

    final turn = svc.stateFor('p').turns.single;
    expect(turn.turnId, 't1');
    expect(turn.items.single.text, 'Hello');
  });

  test(
    'stamps item from envelope timestamp; update preserves first-seen',
    () async {
      final t = FakeAgentTransport();
      final session = await newSession(t);
      final svc = AgentSessionService.fromSession(session);

      const addedMs = 1735730000000; // fixed historical epoch ms (not "now")
      t.emit('agent:turn-start', {
        'sessionId': 'p',
        'turnId': 't1',
        'timestamp': addedMs,
      });
      t.emit('agent:item-added', {
        'sessionId': 'p',
        'turnId': 't1',
        'itemId': 'i1',
        'timestamp': addedMs,
        'item': {
          'itemId': 'i1',
          'kind': 'message',
          'role': 'assistant',
          'text': 'hi',
        },
      });
      await Future<void>.delayed(Duration.zero);

      var item = svc.stateFor('p').turns.single.items.single;
      expect(item.timestamp, DateTime.fromMillisecondsSinceEpoch(addedMs));
      expect(
        svc.stateFor('p').turns.single.startedAt,
        DateTime.fromMillisecondsSinceEpoch(addedMs),
      );

      // A later update re-parse carries no time and a newer envelope; the
      // first-seen time must survive so the footer doesn't drift.
      t.emit('agent:item-updated', {
        'sessionId': 'p',
        'turnId': 't1',
        'itemId': 'i1',
        'timestamp': addedMs + 60000,
        'item': {
          'itemId': 'i1',
          'kind': 'message',
          'role': 'assistant',
          'text': 'hi there',
        },
      });
      await Future<void>.delayed(Duration.zero);

      item = svc.stateFor('p').turns.single.items.single;
      expect(item.text, 'hi there');
      expect(item.timestamp, DateTime.fromMillisecondsSinceEpoch(addedMs));
    },
  );

  test(
    'routes a delta into a tool_call terminal block, not its text',
    () async {
      final t = FakeAgentTransport();
      final session = await newSession(t);
      final svc = AgentSessionService.fromSession(session);

      t.emit('agent:turn-start', {'sessionId': 'p', 'turnId': 't1'});
      t.emit('agent:item-added', {
        'sessionId': 'p',
        'turnId': 't1',
        'itemId': 'c1',
        'item': {
          'itemId': 'c1',
          'kind': 'tool_call',
          'toolKind': 'shell',
          'title': 'ls',
        },
      });
      t.emit('agent:item-delta', {
        'sessionId': 'p',
        'turnId': 't1',
        'itemId': 'c1',
        'textChunk': 'a.dart\n',
      });
      t.emit('agent:item-delta', {
        'sessionId': 'p',
        'turnId': 't1',
        'itemId': 'c1',
        'textChunk': 'b.dart\n',
      });
      await pumpPastDeltaFlush();

      final item = svc.stateFor('p').turns.single.items.single;
      expect(item.text, isNull); // shell output never becomes the item's text
      final terminal = item.content!.firstWhere((b) => b.type == 'terminal');
      expect(terminal.data, 'a.dart\nb.dart\n');
    },
  );

  test('routes a reasoning delta into the item text', () async {
    final t = FakeAgentTransport();
    final session = await newSession(t);
    final svc = AgentSessionService.fromSession(session);

    t.emit('agent:turn-start', {'sessionId': 'p', 'turnId': 't1'});
    t.emit('agent:item-added', {
      'sessionId': 'p',
      'turnId': 't1',
      'itemId': 'r1',
      'item': {'itemId': 'r1', 'kind': 'reasoning', 'text': ''},
    });
    t.emit('agent:item-delta', {
      'sessionId': 'p',
      'turnId': 't1',
      'itemId': 'r1',
      'textChunk': 'think',
    });
    await pumpPastDeltaFlush();

    expect(svc.stateFor('p').turns.single.items.single.text, 'think');
  });

  test('agent:usage updates session token usage', () async {
    final t = FakeAgentTransport();
    final session = await newSession(t);
    final svc = AgentSessionService.fromSession(session);

    t.emit('agent:usage', {
      'sessionId': 'p',
      'turnId': 't1',
      'total': {'totalTokens': 1234, 'cacheReadTokens': 100},
      'contextWindow': 200000,
    });
    await Future<void>.delayed(Duration.zero);

    expect(svc.stateFor('p').usage?.total.totalTokens, 1234);
    expect(svc.stateFor('p').usage?.contextWindow, 200000);
  });

  test(
    'item-updated snapshot replaces the item; turn-end records stopReason',
    () async {
      final t = FakeAgentTransport();
      final session = await newSession(t);
      final svc = AgentSessionService.fromSession(session);

      t.emit('agent:turn-start', {'sessionId': 'p', 'turnId': 't1'});
      t.emit('agent:item-added', {
        'sessionId': 'p',
        'turnId': 't1',
        'itemId': 'i1',
        'item': {
          'itemId': 'i1',
          'kind': 'tool_call',
          'status': 'running',
          'title': 'ls',
        },
      });
      t.emit('agent:item-updated', {
        'sessionId': 'p',
        'turnId': 't1',
        'itemId': 'i1',
        'item': {
          'itemId': 'i1',
          'kind': 'tool_call',
          'status': 'completed',
          'title': 'ls',
        },
      });
      t.emit('agent:turn-end', {
        'sessionId': 'p',
        'turnId': 't1',
        'stopReason': 'end_turn',
      });
      await Future<void>.delayed(Duration.zero);

      final turn = svc.stateFor('p').turns.single;
      expect(turn.items.single.status, 'completed');
      expect(turn.stopReason, 'end_turn');
    },
  );

  test('permission request is tracked then cleared on resolve', () async {
    final t = FakeAgentTransport();
    final session = await newSession(t);
    final svc = AgentSessionService.fromSession(session);

    t.emit('agent:permission-request', {
      'sessionId': 'p',
      'permissionId': 'perm-0',
      'title': 'Run?',
      'options': [
        {'optionId': 'ok', 'label': 'Allow', 'kind': 'allow_once'},
      ],
    });
    await Future<void>.delayed(Duration.zero);
    expect(svc.stateFor('p').pendingPermissions, hasLength(1));

    svc.resolvePermission('p', 'perm-0', 'ok');
    await Future<void>.delayed(Duration.zero);
    expect(svc.stateFor('p').pendingPermissions, isEmpty);

    final sent = t.sent.firstWhere(
      (m) => m['type'] == 'agent:permission-resolve',
    );
    expect(sent['permissionId'], 'perm-0');
    expect(sent['optionId'], 'ok');
  });

  test(
    'question is tracked then cleared on resolve (answer = option id)',
    () async {
      final t = FakeAgentTransport();
      final session = await newSession(t);
      final svc = AgentSessionService.fromSession(session);

      t.emit('agent:question', {
        'sessionId': 'p',
        'questionId': 'q-0',
        'kind': 'single_select',
        'prompt': 'Which branch?',
        'options': [
          {'id': '0', 'label': 'main'},
          {'id': '1', 'label': 'dev'},
        ],
      });
      await Future<void>.delayed(Duration.zero);
      final q = svc.stateFor('p').pendingQuestions.single;
      expect(q.prompt, 'Which branch?');
      expect(q.options, hasLength(2));

      svc.resolveQuestion('p', 'q-0', '1');
      await Future<void>.delayed(Duration.zero);
      expect(svc.stateFor('p').pendingQuestions, isEmpty);

      final sent = t.sent.firstWhere(
        (m) => m['type'] == 'agent:question-resolve',
      );
      expect(sent['questionId'], 'q-0');
      expect(sent['answer'], '1');
    },
  );

  test('prompt() sends agent:prompt with the text', () async {
    final t = FakeAgentTransport();
    final session = await newSession(t);
    final svc = AgentSessionService.fromSession(session);

    svc.prompt('p', 'do it');
    await Future<void>.delayed(Duration.zero);
    final sent = t.sent.firstWhere((m) => m['type'] == 'agent:prompt');
    expect(sent['sessionId'], 'p');
    expect(sent['text'], 'do it');
  });

  test('routes turn-start to the matching session id only', () async {
    final t = FakeAgentTransport();
    final session = await newSession(t);
    final svc = AgentSessionService.fromSession(session);

    t.emit('agent:turn-start', {'sessionId': 's1', 'turnId': 't1'});
    await Future<void>.delayed(Duration.zero);
    expect(svc.stateFor('s1').turns.length, 1);
    expect(svc.stateFor('s2').turns, isEmpty);
  });

  test('prompt sends sessionId = the given session id', () async {
    final t = FakeAgentTransport();
    final session = await newSession(t);
    final svc = AgentSessionService.fromSession(session);

    svc.prompt('s7', 'hello');
    await Future<void>.delayed(Duration.zero);
    expect(t.sent.last['sessionId'], 's7');
    expect(t.sent.last['text'], 'hello');
  });

  test(
    'agent:request-retracted removes the matching pending permission',
    () async {
      final t = FakeAgentTransport();
      final session = await newSession(t);
      final svc = AgentSessionService.fromSession(session);

      t.emit('agent:permission-request', {
        'sessionId': 'p',
        'permissionId': 'perm-0',
        'title': 'Run?',
        'options': [
          {'optionId': 'ok', 'label': 'Allow', 'kind': 'allow_once'},
        ],
      });
      await Future<void>.delayed(Duration.zero);
      expect(svc.stateFor('p').pendingPermissions, hasLength(1));

      t.emit('agent:request-retracted', {
        'sessionId': 'p',
        'permissionId': 'perm-0',
      });
      await Future<void>.delayed(Duration.zero);
      expect(svc.stateFor('p').pendingPermissions, isEmpty);
    },
  );

  test(
    'agent:request-retracted removes the matching pending question',
    () async {
      final t = FakeAgentTransport();
      final session = await newSession(t);
      final svc = AgentSessionService.fromSession(session);

      t.emit('agent:question', {
        'sessionId': 'p',
        'questionId': 'q-0',
        'kind': 'text',
        'prompt': 'Note?',
      });
      await Future<void>.delayed(Duration.zero);
      expect(svc.stateFor('p').pendingQuestions, hasLength(1));

      t.emit('agent:request-retracted', {
        'sessionId': 'p',
        'questionId': 'q-0',
      });
      await Future<void>.delayed(Duration.zero);
      expect(svc.stateFor('p').pendingQuestions, isEmpty);
    },
  );

  test('agent:request-retracted with an unknown id is a no-op', () async {
    final t = FakeAgentTransport();
    final session = await newSession(t);
    final svc = AgentSessionService.fromSession(session);

    t.emit('agent:question', {
      'sessionId': 'p',
      'questionId': 'q-0',
      'kind': 'text',
      'prompt': 'Note?',
    });
    await Future<void>.delayed(Duration.zero);

    t.emit('agent:request-retracted', {
      'sessionId': 'p',
      'questionId': 'q-other',
    });
    await Future<void>.delayed(Duration.zero);
    expect(svc.stateFor('p').pendingQuestions, hasLength(1));
  });

  test('agent:capabilities lands in session state (latest wins)', () async {
    final t = FakeAgentTransport();
    final session = await newSession(t);
    final svc = AgentSessionService.fromSession(session);

    t.emit('agent:capabilities', {
      'sessionId': 'p',
      'models': [
        {'id': 'gpt-5.2', 'name': 'GPT-5.2'},
      ],
      'currentModelId': 'gpt-5.2',
    });
    t.emit('agent:capabilities', {'sessionId': 'p', 'currentModelId': 'other'});
    await Future<void>.delayed(Duration.zero);

    final caps = svc.stateFor('p').capabilities;
    expect(caps?.currentModelId, 'other');
    expect(caps?.models, isEmpty); // latest frame replaces wholesale
  });

  test('setConfig sends agent:set-config', () async {
    final t = FakeAgentTransport();
    final session = await newSession(t);
    final svc = AgentSessionService.fromSession(session);

    svc.setConfig('p', 'model', 'gpt-5.2');
    final msg = t.sent.firstWhere((m) => m['type'] == 'agent:set-config');
    expect(msg['sessionId'], 'p');
    expect(msg['key'], 'model');
    expect(msg['value'], 'gpt-5.2');
  });

  test('revert sends conversation-only agent:session-action target', () async {
    final t = FakeAgentTransport();
    final session = await newSession(t);
    final svc = AgentSessionService.fromSession(session);

    svc.revert('p', turnId: 't1', messageId: 'm1');

    final msg = t.sent.firstWhere((m) => m['type'] == 'agent:session-action');
    expect(msg['sessionId'], 'p');
    expect(msg['action'], 'revert');
    expect(msg['turnId'], 't1');
    expect(msg['messageId'], 'm1');
  });

  test(
    'agent:session-reset clears transcript state for that session',
    () async {
      final t = FakeAgentTransport();
      final session = await newSession(t);
      final svc = AgentSessionService.fromSession(session);

      t.emit('agent:turn-start', {'sessionId': 'p', 'turnId': 't1'});
      t.emit('agent:item-added', {
        'sessionId': 'p',
        'turnId': 't1',
        'itemId': 'i1',
        'item': {'itemId': 'i1', 'kind': 'message', 'role': 'user'},
      });
      t.emit('agent:capabilities', {
        'sessionId': 'p',
        'currentModelId': 'gpt-5.2',
      });
      t.emit('agent:usage', {
        'sessionId': 'p',
        'turnId': 't1',
        'total': {'totalTokens': 5000},
        'last': {'totalTokens': 1200},
        'contextWindow': 200000,
      });
      t.emit('agent:usage', {
        'sessionId': 'p',
        'turnId': 'resumed',
        'itemId': 'msg:a1',
        'total': <String, Object?>{},
        'last': {'totalTokens': 900},
      });
      await Future<void>.delayed(Duration.zero);
      final before = svc.stateFor('p');
      expect(before.turns, hasLength(1));
      expect(before.usage, isNotNull);
      expect(before.usageByTurn, isNotEmpty);
      expect(before.usageByItem, isNotEmpty);
      expect(before.capabilities?.currentModelId, 'gpt-5.2');

      t.emit('agent:session-reset', {'sessionId': 'p'});
      await Future<void>.delayed(Duration.zero);

      final after = svc.stateFor('p');
      expect(after.turns, isEmpty);
      expect(after.usage, isNull);
      expect(after.usageByTurn, isEmpty);
      expect(after.usageByItem, isEmpty);
      expect(after.capabilities?.currentModelId, 'gpt-5.2');
    },
  );

  test('prompt carries commandId only when given', () async {
    final t = FakeAgentTransport();
    final session = await newSession(t);
    final svc = AgentSessionService.fromSession(session);

    svc.prompt('p', 'plain text');
    svc.prompt('p', 'src/', commandId: 'cmd:review');
    final prompts = t.sent.where((m) => m['type'] == 'agent:prompt').toList();
    expect(prompts[0].containsKey('commandId'), isFalse);
    expect(prompts[1]['commandId'], 'cmd:review');
    expect(prompts[1]['text'], 'src/');
  });

  test(
    'AgentTurnStart is idempotent by turnId (no duplicate turn on replay)',
    () async {
      final t = FakeAgentTransport();
      final session = await newSession(t);
      final svc = AgentSessionService.fromSession(session);

      t.emit('agent:turn-start', {'sessionId': 'p', 'turnId': 't1'});
      t.emit('agent:turn-start', {'sessionId': 'p', 'turnId': 't1'});
      await Future<void>.delayed(Duration.zero);

      expect(svc.stateFor('p').turns.length, 1);
    },
  );

  test('hydrationFailed defaults to false and round-trips via copyWith', () {
    const s = AgentSessionState();
    expect(s.hydrationFailed, isFalse);
    final failed = s.copyWith(hydrationFailed: true);
    expect(failed.hydrationFailed, isTrue);
    final cleared = failed.copyWith(hydrationFailed: false);
    expect(cleared.hydrationFailed, isFalse);
  });

  test(
    'hydrateIfNeeded applies returned frames through the inbound pipe',
    () async {
      final t = FakeAgentTransport();
      final session = await newSession(t);
      final svc = AgentSessionService.fromSession(session);

      t.requestHandler = (method, params) {
        expect(method, 'session.transcriptSnapshot');
        expect(params, {'sessionId': 'p', 'limitTurns': 30});
        return {
          'frames': [
            {
              'id': '0',
              'timestamp': 1,
              'type': 'agent:turn-start',
              'sessionId': 'p',
              'turnId': 'resumed',
            },
            {
              'id': '1',
              'timestamp': 1,
              'type': 'agent:item-added',
              'sessionId': 'p',
              'turnId': 'resumed',
              'itemId': 'i1',
              'item': {
                'itemId': 'i1',
                'kind': 'message',
                'role': 'assistant',
                'text': 'hi',
              },
            },
            {
              'id': '2',
              'timestamp': 1,
              'type': 'agent:turn-end',
              'sessionId': 'p',
              'turnId': 'resumed',
              'stopReason': 'end_turn',
            },
          ],
        };
      };

      await svc.hydrateIfNeeded('p');

      final turn = svc.stateFor('p').turns.single;
      expect(turn.turnId, 'resumed');
      expect(turn.items.single.text, 'hi');
      expect(svc.stateFor('p').hydrationFailed, isFalse);
    },
  );

  test(
    'relay hydration defers until the transport is ready, then drives the pull',
    () async {
      final t = FakeAgentTransport()..setEstablished(false);
      final session = await newRelaySession(t);
      final svc = AgentSessionService.fromSession(session);

      t.requestHandler = (method, params) => {
        'frames': [
          {
            'id': '0',
            'timestamp': 1,
            'type': 'agent:turn-start',
            'sessionId': 'p',
            'turnId': 'resumed',
          },
          {
            'id': '1',
            'timestamp': 1,
            'type': 'agent:turn-end',
            'sessionId': 'p',
            'turnId': 'resumed',
            'stopReason': 'end_turn',
          },
        ],
      };

      // Not yet established: firing the transcript RPC now would be silently
      // dropped by the relay stream and burn its full timeout, so the pull must
      // be DEFERRED, not sent. The view meanwhile shows the loading spinner.
      await svc.hydrateIfNeeded('p');
      expect(t.requests, isEmpty);
      expect(svc.stateFor('p').loading, isTrue);

      // Establishment re-drives the registered hydrator (as refreshSnapshot does
      // on each handshake) — the fix that makes the transcript ride the
      // establishment wave like the durable snapshot does.
      t.setEstablished(true);
      await Future<void>.delayed(Duration.zero);

      expect(t.requests.single.method, 'session.transcriptSnapshot');
      expect(svc.stateFor('p').turns.single.turnId, 'resumed');
      expect(svc.stateFor('p').loading, isFalse);
    },
  );

  test('stopHydrating deregisters the transcript hydrator so a reconnect no '
      'longer re-pulls that session', () async {
    final t = FakeAgentTransport();
    final session = await newRelaySession(t);
    final svc = AgentSessionService.fromSession(session);

    t.requestHandler = (method, params) => {'frames': <dynamic>[]};

    // Established: one snapshot pull on the initial hydrate.
    await svc.hydrateIfNeeded('p');
    expect(t.requests.length, 1);

    // The view is gone. A subsequent (re)establishment must NOT re-pull the
    // now-unviewed session — otherwise every session ever opened would
    // re-fetch its transcript on each reconnect.
    svc.stopHydrating('p');
    t.setEstablished(false);
    t.setEstablished(true); // re-drives every STILL-registered hydrator
    await Future<void>.delayed(Duration.zero);

    expect(t.requests.length, 1);
  });

  test('hydrateIfNeeded sets hydrationFailed on RPC failure', () async {
    final t = FakeAgentTransport();
    final session = await newSession(t);
    final svc = AgentSessionService.fromSession(session);

    t.requestHandler = (method, params) => throw Exception('boom');

    await svc.hydrateIfNeeded('p');

    expect(svc.stateFor('p').hydrationFailed, isTrue);
    expect(svc.stateFor('p').turns, isEmpty);
  });

  test(
    'a successful but empty hydrate clears loading (idle running session)',
    () async {
      final t = FakeAgentTransport();
      final session = await newSession(t);
      final svc = AgentSessionService.fromSession(session);

      // The seed state is loading:true until something lands.
      expect(svc.stateFor('p').loading, isTrue);

      // An idle running session with no completed turns snapshots empty.
      t.requestHandler = (method, params) => {'frames': <dynamic>[]};
      await svc.hydrateIfNeeded('p');

      // Without the fix the transcript would show its loading state forever.
      expect(svc.stateFor('p').loading, isFalse);
      expect(svc.stateFor('p').turns, isEmpty);
      expect(svc.stateFor('p').hydrationFailed, isFalse);
    },
  );

  test(
    'a turn-end retries hydration once when the snapshot came back empty',
    () async {
      final t = FakeAgentTransport();
      final session = await newSession(t);
      final svc = AgentSessionService.fromSession(session);

      t.requestHandler = (method, params) => {'frames': <dynamic>[]};

      await svc.hydrateIfNeeded('p');
      expect(t.requests.length, 1);

      // The live turn this attach caught mid-flight now closes.
      t.emit('agent:turn-start', {'sessionId': 'p', 'turnId': 'live-1'});
      t.emit('agent:turn-end', {
        'sessionId': 'p',
        'turnId': 'live-1',
        'stopReason': 'end_turn',
      });
      await Future<void>.delayed(Duration.zero);

      expect(t.requests.length, 2);
      expect(t.requests.last.method, 'session.transcriptSnapshot');

      // A SECOND turn-end must NOT trigger a third call — one-shot per attempt.
      t.emit('agent:turn-start', {'sessionId': 'p', 'turnId': 'live-2'});
      t.emit('agent:turn-end', {
        'sessionId': 'p',
        'turnId': 'live-2',
        'stopReason': 'end_turn',
      });
      await Future<void>.delayed(Duration.zero);

      expect(t.requests.length, 2);
    },
  );

  group('agent:usage routing', () {
    test('live frame updates meter usage and usageByTurn', () async {
      final t = FakeAgentTransport();
      final session = await newSession(t);
      final svc = AgentSessionService.fromSession(session);

      t.emit('agent:usage', {
        'sessionId': 'p',
        'turnId': 't1',
        'total': {'totalTokens': 5000},
        'last': {'totalTokens': 1200, 'inputTokens': 1000, 'outputTokens': 200},
        'contextWindow': 200000,
      });
      await Future<void>.delayed(Duration.zero);

      final s = svc.stateFor('p');
      expect(s.usage?.contextWindow, 200000);
      expect(s.usage?.last?.totalTokens, 1200);
      expect(s.usageByTurn['t1']?.totalTokens, 1200);
      expect(s.usageByItem, isEmpty);
    });

    test('itemId frame updates ONLY usageByItem, never the meter', () async {
      final t = FakeAgentTransport();
      final session = await newSession(t);
      final svc = AgentSessionService.fromSession(session);

      t.emit('agent:usage', {
        'sessionId': 'p',
        'turnId': 't-live',
        'total': {'totalTokens': 5000},
        'contextWindow': 200000,
      });
      t.emit('agent:usage', {
        'sessionId': 'p',
        'turnId': 'resumed',
        'itemId': 'msg:a1',
        'total': <String, Object?>{},
        'last': {'totalTokens': 900},
      });
      await Future<void>.delayed(Duration.zero);

      final s = svc.stateFor('p');
      expect(s.usageByItem['msg:a1']?.totalTokens, 900);
      expect(s.usage?.total.totalTokens, 5000);
      expect(s.usage?.contextWindow, 200000);
      expect(s.usageByTurn.containsKey('resumed'), isFalse);
    });

    test(
      'a frame without contextWindow keeps the previously known window',
      () async {
        final t = FakeAgentTransport();
        final session = await newSession(t);
        final svc = AgentSessionService.fromSession(session);

        t.emit('agent:usage', {
          'sessionId': 'p',
          'total': <String, Object?>{},
          'contextWindow': 200000,
        });
        t.emit('agent:usage', {
          'sessionId': 'p',
          'turnId': 't1',
          'total': {'totalTokens': 7000},
        });
        await Future<void>.delayed(Duration.zero);

        final s = svc.stateFor('p');
        expect(s.usage?.total.totalTokens, 7000);
        expect(s.usage?.contextWindow, 200000);
      },
    );
  });

  test(
    'agent:transcript-replay unwraps into a fully-formed, closed turn',
    () async {
      final t = FakeAgentTransport();
      final session = await newSession(t);
      final svc = AgentSessionService.fromSession(session);

      // The bridge batches a resumed transcript into ONE frame so the relay
      // can't drop its tail (which carries turn-end) past the rate limit.
      t.emit('agent:transcript-replay', {
        'sessionId': 'p',
        'frames': [
          {'type': 'agent:turn-start', 'sessionId': 'p', 'turnId': 'resumed'},
          {
            'type': 'agent:item-added',
            'sessionId': 'p',
            'turnId': 'resumed',
            'itemId': 'i1',
            'item': {
              'itemId': 'i1',
              'kind': 'message',
              'role': 'user',
              'text': 'old q',
            },
          },
          {
            'type': 'agent:turn-end',
            'sessionId': 'p',
            'turnId': 'resumed',
            'stopReason': 'end_turn',
          },
        ],
      });
      await Future<void>.delayed(Duration.zero);

      final turns = svc.stateFor('p').turns;
      expect(turns.length, 1);
      expect(turns.single.items.single.text, 'old q');
      // The turn must be CLOSED: an open last turn is what renders the session
      // as running forever with a stop button that can do nothing.
      expect(turns.single.stopReason, 'end_turn');
    },
  );

  test(
    'a snapshot REPLACES live turns it renumbers, rather than doubling them',
    () async {
      final t = FakeAgentTransport();
      final session = await newSession(t);
      final svc = AgentSessionService.fromSession(session);

      // claude's disk replay numbers turns `resumed:N`; the same turn went out
      // live as `turn-N`. Nothing dedups those two ids, so an appending reducer
      // renders the whole conversation twice.
      Map<String, dynamic> turnFrames(String turnId) => {
        'sessionId': 'p',
        'frames': [
          {'type': 'agent:turn-start', 'sessionId': 'p', 'turnId': turnId},
          {
            'type': 'agent:item-added',
            'sessionId': 'p',
            'turnId': turnId,
            'itemId': 'i1',
            'item': {
              'itemId': 'i1',
              'kind': 'message',
              'role': 'user',
              'text': 'hello',
            },
          },
          {
            'type': 'agent:turn-end',
            'sessionId': 'p',
            'turnId': turnId,
            'stopReason': 'end_turn',
          },
        ],
      };

      t.requestHandler = (method, params) => {'frames': <dynamic>[]};
      await svc.hydrateIfNeeded('p');

      // The live turn, then the retry the empty snapshot armed — which now
      // answers with the same turn under the replay's id space.
      for (final f in turnFrames('turn-0')['frames'] as List) {
        t.emit(f['type'] as String, f as Map<String, dynamic>);
      }
      t.requestHandler = (method, params) => turnFrames('resumed:0');
      await Future<void>.delayed(Duration.zero);
      await Future<void>.delayed(Duration.zero);

      final turns = svc.stateFor('p').turns;
      expect(turns.length, 1);
      expect(turns.single.turnId, 'resumed:0');
    },
  );

  test(
    'an empty snapshot leaves a live transcript alone, rather than wiping it',
    () async {
      final t = FakeAgentTransport();
      final session = await newSession(t);
      final svc = AgentSessionService.fromSession(session);

      t.emit('agent:turn-start', {'sessionId': 'p', 'turnId': 'turn-0'});
      t.emit('agent:turn-end', {
        'sessionId': 'p',
        'turnId': 'turn-0',
        'stopReason': 'end_turn',
      });
      await Future<void>.delayed(Duration.zero);

      // A driver that can't read its own store reports an empty snapshot.
      t.requestHandler = (method, params) => {'frames': <dynamic>[]};
      await svc.hydrateIfNeeded('p');

      expect(svc.stateFor('p').turns.length, 1);
    },
  );

  test('a snapshot keeps the open turn it cannot carry', () async {
    final t = FakeAgentTransport();
    final session = await newSession(t);
    final svc = AgentSessionService.fromSession(session);

    // The in-flight turn has no turn-end yet, so no snapshot reports it — it
    // must survive the replace, and stay last.
    t.requestHandler = (method, params) => {
      'frames': [
        {
          'id': '0',
          'timestamp': 1,
          'type': 'agent:turn-start',
          'sessionId': 'p',
          'turnId': 'resumed:0',
        },
        {
          'id': '1',
          'timestamp': 1,
          'type': 'agent:turn-end',
          'sessionId': 'p',
          'turnId': 'resumed:0',
          'stopReason': 'end_turn',
        },
      ],
    };

    t.emit('agent:turn-start', {'sessionId': 'p', 'turnId': 'live-1'});
    await Future<void>.delayed(Duration.zero);

    await svc.hydrateIfNeeded('p');

    final turns = svc.stateFor('p').turns;
    expect(turns.map((t) => t.turnId), ['resumed:0', 'live-1']);
    expect(svc.stateFor('p').openTurn?.turnId, 'live-1');
  });

  group('a snapshot that names the bridge live turn', () {
    // A phone that went away mid-turn and came back after it finished: the
    // turn-end never reached it, so it still holds the half-streamed turn open.
    // The reconnect's snapshot carries the finished turn renumbered, which is
    // why only the named live turn can say whether the open one survives.
    Map<String, dynamic> snapshot(Object? activeTurnId) => {
      'frames': [
        {
          'type': 'agent:turn-start',
          'sessionId': 'p',
          'turnId': 'resumed:0',
        },
        {
          'type': 'agent:item-added',
          'sessionId': 'p',
          'turnId': 'resumed:0',
          'itemId': 'a1',
          'item': {
            'itemId': 'a1',
            'kind': 'message',
            'role': 'assistant',
            'text': 'the whole answer',
          },
        },
        {
          'type': 'agent:turn-end',
          'sessionId': 'p',
          'turnId': 'resumed:0',
          'stopReason': 'end_turn',
        },
      ],
      'activeTurnId': activeTurnId,
    };

    Future<AgentSessionService> midTurn(FakeAgentTransport t) async {
      final svc = AgentSessionService.fromSession(await newSession(t));
      t.emit('agent:turn-start', {'sessionId': 'p', 'turnId': 'turn-0'});
      t.emit('agent:item-added', {
        'sessionId': 'p',
        'turnId': 'turn-0',
        'itemId': 'a1',
        'item': {
          'itemId': 'a1',
          'kind': 'message',
          'role': 'assistant',
          'text': 'the whole',
        },
      });
      await Future<void>.delayed(Duration.zero);
      return svc;
    }

    test('drops the open turn once the bridge is idle', () async {
      final t = FakeAgentTransport();
      final svc = await midTurn(t);
      t.requestHandler = (method, params) => snapshot(null);

      await svc.hydrateIfNeeded('p');

      final s = svc.stateFor('p');
      expect(s.turns.map((t) => t.turnId), ['resumed:0']);
      expect(s.openTurn, isNull);
      expect(s.turns.single.items.single.text, 'the whole answer');
    });

    test('drops the open turn when a different turn is live', () async {
      final t = FakeAgentTransport();
      final svc = await midTurn(t);
      t.requestHandler = (method, params) => snapshot('turn-1');

      await svc.hydrateIfNeeded('p');

      expect(svc.stateFor('p').turns.map((t) => t.turnId), ['resumed:0']);
    });

    test('closes an ended open turn even when the snapshot is empty', () async {
      final t = FakeAgentTransport();
      final svc = await midTurn(t);
      t.requestHandler = (method, params) => {
        'frames': <dynamic>[],
        'activeTurnId': null,
      };

      await svc.hydrateIfNeeded('p');

      final s = svc.stateFor('p');
      expect(s.turns.single.turnId, 'turn-0');
      expect(s.openTurn, isNull);
    });

    test('merges the live turn when the snapshot carries it', () async {
      final t = FakeAgentTransport();
      final svc = await midTurn(t);
      // The bridge relabelled its mid-turn replay to the live id: it carries
      // what streamed while we were away (a2), we carry the rest (a1).
      t.requestHandler = (method, params) => {
        'frames': [
          {'type': 'agent:turn-start', 'sessionId': 'p', 'turnId': 'turn-0'},
          for (final id in ['a1', 'a2'])
            {
              'type': 'agent:item-added',
              'sessionId': 'p',
              'turnId': 'turn-0',
              'itemId': id,
              'item': {
                'itemId': id,
                'kind': 'message',
                'role': 'assistant',
                'text': 'disk $id',
              },
            },
        ],
        'activeTurnId': 'turn-0',
      };

      await svc.hydrateIfNeeded('p');

      final s = svc.stateFor('p');
      expect(s.turns, hasLength(1));
      expect(s.openTurn?.turnId, 'turn-0');
      expect(s.openTurn!.items.map((i) => i.text), ['the whole', 'disk a2']);
    });

    test('keeps the open turn the bridge is still streaming', () async {
      final t = FakeAgentTransport();
      final svc = await midTurn(t);
      t.requestHandler = (method, params) => snapshot('turn-0');

      await svc.hydrateIfNeeded('p');

      final s = svc.stateFor('p');
      expect(s.turns.map((t) => t.turnId), ['resumed:0', 'turn-0']);
      expect(s.openTurn?.turnId, 'turn-0');
    });

    test('hydration never rewrites a turn list, item list or usage map it '
        'already published', () async {
      final t = FakeAgentTransport();
      final svc = await midTurn(t);
      final heldTurns = svc.stateFor('p').turns;
      final heldTurn = heldTurns.single;
      t.requestHandler = (method, params) => {
        'frames': <dynamic>[],
        'activeTurnId': null,
      };

      await svc.hydrateIfNeeded('p');

      expect(heldTurns, hasLength(1));
      expect(identical(heldTurns.single, heldTurn), isTrue);
      expect(heldTurn.stopReason, isNull);
      expect(svc.stateFor('p').turns.single.stopReason, 'end_turn');

      // The held open turn is re-appended inside the fold, and the live frames
      // then upsert into it and the usage map within that same fold.
      Map<String, dynamic> usage(String itemId) => {
        'type': 'agent:usage',
        'sessionId': 'p',
        'itemId': itemId,
        'total': <String, Object?>{},
        'last': {'totalTokens': 1},
      };
      final t2 = FakeAgentTransport();
      final svc2 = await midTurn(t2);
      t2.emitJson(usage('x'));
      await Future<void>.delayed(Duration.zero);
      final heldItems = svc2.stateFor('p').turns.single.items;
      final heldUsage = svc2.stateFor('p').usageByItem;
      t2.requestHandler = (method, params) => {
        ...snapshot('turn-0'),
        'live': [
          usage('y'),
          {
            'type': 'agent:item-added',
            'sessionId': 'p',
            'turnId': 'turn-0',
            'itemId': 'a2',
            'item': {
              'itemId': 'a2',
              'kind': 'message',
              'role': 'assistant',
              'text': 'more',
            },
          },
        ],
      };

      await svc2.hydrateIfNeeded('p');

      expect(heldItems, hasLength(1));
      expect(heldItems.single.text, 'the whole');
      expect(heldUsage.keys, ['x']);
      final s = svc2.stateFor('p');
      expect(s.turns.map((t) => t.turnId), ['resumed:0', 'turn-0']);
      expect(s.turns.last.items.map((i) => i.text), ['the whole', 'more']);
      expect(s.usageByItem.keys, unorderedEquals(['x', 'y']));
    });

    test('an item in the snapshot live set lands on the merged open turn',
        () async {
      final t = FakeAgentTransport();
      final svc = await midTurn(t);
      t.requestHandler = (method, params) => {
        'frames': [
          {'type': 'agent:turn-start', 'sessionId': 'p', 'turnId': 'turn-0'},
          for (final id in ['a1', 'a2'])
            {
              'type': 'agent:item-added',
              'sessionId': 'p',
              'turnId': 'turn-0',
              'itemId': id,
              'item': {
                'itemId': id,
                'kind': 'message',
                'role': 'assistant',
                'text': 'disk $id',
              },
            },
        ],
        'activeTurnId': 'turn-0',
        'live': [
          {
            'type': 'agent:item-added',
            'sessionId': 'p',
            'turnId': 'turn-0',
            'itemId': 'a3',
            'item': {
              'itemId': 'a3',
              'kind': 'message',
              'role': 'assistant',
              'text': 'live a3',
            },
          },
        ],
      };

      await svc.hydrateIfNeeded('p');

      expect(svc.stateFor('p').openTurn!.items.map((i) => i.text), [
        'the whole',
        'disk a2',
        'live a3',
      ]);
    });
  });

  group('a snapshot live set', () {
    Map<String, dynamic> perm(String id) => {
      'type': 'agent:permission-request',
      'sessionId': 'p',
      'permissionId': id,
      'title': 'Run?',
      'options': [
        {'optionId': 'ok', 'label': 'Allow', 'kind': 'allow_once'},
      ],
    };

    test('replaces the prompts: missed ones appear, answered-elsewhere ones '
        'go', () async {
      final t = FakeAgentTransport();
      final svc = AgentSessionService.fromSession(await newSession(t));
      t.emit('agent:permission-request', perm('answered-on-desktop'));
      await Future<void>.delayed(Duration.zero);
      t.requestHandler = (method, params) => {
        'frames': <dynamic>[],
        'live': [
          perm('raised-while-away'),
          {
            'type': 'agent:question',
            'sessionId': 'p',
            'questionId': 'q1',
            'kind': 'text',
            'prompt': '?',
          },
        ],
      };

      await svc.hydrateIfNeeded('p');

      final s = svc.stateFor('p');
      expect(s.pendingPermissions.map((p) => p.permissionId), [
        'raised-while-away',
      ]);
      expect(s.pendingQuestions.map((q) => q.questionId), ['q1']);
    });

    test('a prompt answered here that the bridge read before the answer '
        'returns, then clears on its retraction', () async {
      final t = FakeAgentTransport();
      final svc = AgentSessionService.fromSession(await newSession(t));
      t.emit('agent:permission-request', perm('perm-0'));
      await Future<void>.delayed(Duration.zero);
      svc.resolvePermission('p', 'perm-0', 'ok');
      t.requestHandler = (method, params) => {
        'frames': <dynamic>[],
        'live': [perm('perm-0')],
      };

      await svc.hydrateIfNeeded('p');
      expect(
        svc.stateFor('p').pendingPermissions.map((p) => p.permissionId),
        ['perm-0'],
      );

      t.emit('agent:request-retracted', {
        'sessionId': 'p',
        'permissionId': 'perm-0',
      });
      await Future<void>.delayed(Duration.zero);

      expect(svc.stateFor('p').pendingPermissions, isEmpty);
    });

    test('restores the usage meter', () async {
      final t = FakeAgentTransport();
      final svc = AgentSessionService.fromSession(await newSession(t));
      t.requestHandler = (method, params) => {
        'frames': <dynamic>[],
        'live': [
          {
            'type': 'agent:usage',
            'sessionId': 'p',
            'total': {'totalTokens': 42},
            'contextWindow': 1000,
          },
        ],
      };

      await svc.hydrateIfNeeded('p');

      expect(svc.stateFor('p').usage?.contextWindow, 1000);
    });
  });

  group('a snapshot update state', () {
    Map<String, dynamic> result(String sessionId) => {
      'type': 'agent:updateResult',
      'tool': 'claude-code',
      'sessionId': sessionId,
      'ok': true,
    };

    test('settles a spinner whose result landed while away', () async {
      final t = FakeAgentTransport();
      final svc = AgentSessionService.fromSession(await newSession(t));
      svc.requestUpdate('p', 'claude-code');
      t.requestHandler = (method, params) => {
        'frames': <dynamic>[],
        'update': {'running': false, 'result': result('other-session')},
      };

      await svc.hydrateIfNeeded('p');

      final s = svc.stateFor('p');
      expect(s.updating, isFalse);
      expect(s.updateResult?.ok, isTrue);
    });

    test('keeps spinning while the update still runs', () async {
      final t = FakeAgentTransport();
      final svc = AgentSessionService.fromSession(await newSession(t));
      svc.requestUpdate('p', 'claude-code');
      t.requestHandler = (method, params) => {
        'frames': <dynamic>[],
        'update': {'running': true},
      };

      await svc.hydrateIfNeeded('p');

      expect(svc.stateFor('p').updating, isTrue);
    });

    test('never re-raises a result nobody is waiting for', () async {
      final t = FakeAgentTransport();
      final svc = AgentSessionService.fromSession(await newSession(t));
      t.requestHandler = (method, params) => {
        'frames': <dynamic>[],
        'update': {'running': false, 'result': result('p')},
      };

      await svc.hydrateIfNeeded('p');

      expect(svc.stateFor('p').updateResult, isNull);
    });
  });

  test(
    'cancel names the turn the UI shows as running, so the bridge can close it',
    () async {
      final t = FakeAgentTransport();
      final session = await newSession(t);
      final svc = AgentSessionService.fromSession(session);

      t.emit('agent:turn-start', {'sessionId': 'p', 'turnId': 't1'});
      await Future<void>.delayed(Duration.zero);
      t.clearSent();

      svc.cancel('p');
      final cancels = t.sent.where((m) => m['type'] == 'agent:cancel').toList();
      expect(cancels.length, 1);
      expect(cancels.single['turnId'], 't1');
    },
  );

  test('reduces agent:background-tasks latest-wins', () async {
    final t = FakeAgentTransport();
    final session = await newSession(t);
    final svc = AgentSessionService.fromSession(session);

    t.emit('agent:background-tasks', {
      'sessionId': 'p',
      'tasks': [
        {
          'taskId': 'task-1',
          'kind': 'shell',
          'title': 'bun dev',
          'status': 'running',
        },
      ],
    });
    await Future<void>.delayed(Duration.zero);
    expect(svc.stateFor('p').backgroundTasks?.tasks, hasLength(1));
    expect(svc.stateFor('p').backgroundTasks?.tasks.single.taskId, 'task-1');

    // The settle frame replaces the whole list.
    t.emit('agent:background-tasks', {'sessionId': 'p', 'tasks': const []});
    await Future<void>.delayed(Duration.zero);
    expect(svc.stateFor('p').backgroundTasks?.tasks, isEmpty);
  });

  test('stopTask sends agent:task-stop', () async {
    final t = FakeAgentTransport();
    final session = await newSession(t);
    final svc = AgentSessionService.fromSession(session);

    svc.stopTask('p', 'task-1');

    final sent = t.sent.last;
    expect(sent['type'], 'agent:task-stop');
    expect(sent['sessionId'], 'p');
    expect(sent['taskId'], 'task-1');
  });

  test('background tasks survive a session reset', () async {
    final t = FakeAgentTransport();
    final session = await newSession(t);
    final svc = AgentSessionService.fromSession(session);

    t.emit('agent:background-tasks', {
      'sessionId': 'p',
      'tasks': [
        {
          'taskId': 'task-1',
          'kind': 'shell',
          'title': 'bun dev',
          'status': 'running',
        },
      ],
    });
    t.emit('agent:session-reset', {'sessionId': 'p'});
    await Future<void>.delayed(Duration.zero);
    // A rollback does not kill background processes — the list carries over.
    expect(svc.stateFor('p').backgroundTasks?.tasks, hasLength(1));
  });

  group('batch replay and streaming', () {
    Map<String, dynamic> frame(
      String type,
      int ts, [
      Map<String, dynamic> extra = const {},
    ]) => {
      'id': 'f$ts',
      'timestamp': ts,
      'type': type,
      'sessionId': 'p',
      ...extra,
    };

    Map<String, dynamic> itemAdded(
      String turnId,
      String itemId,
      int ts, {
      String kind = 'message',
      String role = 'assistant',
      String? text,
      String? status,
    }) => frame('agent:item-added', ts, {
      'turnId': turnId,
      'itemId': itemId,
      'item': {
        'itemId': itemId,
        'kind': kind,
        'role': role,
        'text': ?text,
        'status': ?status,
      },
    });

    test('a transcript snapshot reaches listeners as one state, buffered text '
        'included', () async {
      final t = FakeAgentTransport();
      final svc = AgentSessionService.fromSession(await newSession(t));
      final seen = <AgentSessionState>[];
      svc.stateStreamFor('p').listen(seen.add);
      t.requestHandler = (method, params) => {
        'frames': [
          for (var n = 0; n < 2; n++) ...[
            frame('agent:turn-start', 1, {'turnId': 'r$n'}),
            itemAdded('r$n', 'u$n', 1, role: 'user', text: 'q$n'),
            itemAdded('r$n', 'a$n', 1, text: 'a$n'),
            frame('agent:item-delta', 1, {
              'turnId': 'r$n',
              'itemId': 'a$n',
              'textChunk': '!',
            }),
            frame('agent:turn-end', 1, {
              'turnId': 'r$n',
              'stopReason': 'end_turn',
            }),
          ],
        ],
      };

      await svc.hydrateIfNeeded('p');
      await Future<void>.delayed(Duration.zero);

      final withTurns = seen.where((s) => s.turns.isNotEmpty).toList();
      expect(withTurns, hasLength(1));
      expect(
        withTurns.single.turns.map((t) => t.items.map((i) => i.text).toList()),
        [
          ['q0', 'a0!'],
          ['q1', 'a1!'],
        ],
      );
      expect(withTurns.single.loading, isFalse);
      expect(identical(seen.last, svc.stateFor('p')), isTrue);
    });

    test('a streamed delta copies only the turn it lands in', () async {
      final t = FakeAgentTransport();
      final svc = AgentSessionService.fromSession(await newSession(t));
      for (var n = 0; n < 2; n++) {
        t.emitJson(frame('agent:turn-start', 1, {'turnId': 's$n'}));
        t.emitJson(itemAdded('s$n', 'm$n', 1, text: 'x'));
        t.emitJson(
          frame('agent:turn-end', 1, {
            'turnId': 's$n',
            'stopReason': 'end_turn',
          }),
        );
      }
      t.emitJson(frame('agent:turn-start', 1, {'turnId': 'open'}));
      t.emitJson(itemAdded('open', 'live', 1, text: 'He'));
      await Future<void>.delayed(Duration.zero);
      final before = svc.debugCollectionCopies;
      final prior = svc.stateFor('p');

      t.emitJson(
        frame('agent:item-delta', 1, {
          'turnId': 'open',
          'itemId': 'live',
          'textChunk': 'llo',
        }),
      );
      await pumpPastDeltaFlush();

      // One turn list in _flushDeltas plus one item list, the open turn's.
      expect(svc.debugCollectionCopies - before, equals(2));
      expect(svc.stateFor('p').turns.last.items.single.text, 'Hello');
      for (var i = 0; i < 2; i++) {
        expect(identical(svc.stateFor('p').turns[i], prior.turns[i]), isTrue);
      }
    });

    test("hydrating a transcript copies each turn's items once", () async {
      final t = FakeAgentTransport();
      final svc = AgentSessionService.fromSession(await newSession(t));
      const base = 1000000;
      t.requestHandler = (method, params) => {
        'frames': [
          for (var n = 0; n < 2; n++) ...[
            frame('agent:turn-start', base, {'turnId': 'r$n'}),
            itemAdded('r$n', 'u$n', base, role: 'user', text: 'q$n'),
            itemAdded('r$n', 'a$n', base, text: 'a$n'),
            frame('agent:usage', base, {
              'turnId': 'r$n',
              'itemId': 'a$n',
              'total': <String, Object?>{},
              'last': {'totalTokens': n},
            }),
            itemAdded(
              'r$n',
              't$n',
              base,
              kind: 'tool_call',
              status: 'running',
            ),
            frame('agent:item-updated', base + 60000, {
              'turnId': 'r$n',
              'itemId': 't$n',
              'item': {
                'itemId': 't$n',
                'kind': 'tool_call',
                'status': 'completed',
              },
            }),
            frame('agent:turn-end', base, {
              'turnId': 'r$n',
              'stopReason': 'end_turn',
            }),
          ],
        ],
      };
      final before = svc.debugCollectionCopies;

      await svc.hydrateIfNeeded('p');

      // 1 turn list on the first append after the reset to const [], plus one
      // item list per turn (on its first item), plus 1 usageByItem map.
      expect(svc.debugCollectionCopies - before, equals(4));
      final s = svc.stateFor('p');
      expect(s.turns.map((t) => t.turnId), ['r0', 'r1']);
      expect(s.turns.every((t) => t.items.length == 3), isTrue);
      expect(s.turns.every((t) => t.items.last.status == 'completed'), isTrue);
      expect(s.usageByItem.keys, ['a0', 'a1']);
    });

    test('a replayed batch builds the same transcript as the same frames '
        'streamed live', () async {
      Map<String, dynamic> f(String type, Map<String, dynamic> extra) =>
          frame(type, 0, extra);
      final frames = [
        f('agent:turn-start', {'turnId': 't1'}),
        itemAdded('t1', 'u1', 0, role: 'user', text: 'q1'),
        itemAdded('t1', 'c1', 0, kind: 'tool_call', status: 'running'),
        f('agent:item-updated', {
          'turnId': 't1',
          'itemId': 'c1',
          'item': {'itemId': 'c1', 'kind': 'tool_call', 'status': 'completed'},
        }),
        itemAdded('t1', 'm1', 0, text: 'a1'),
        f('agent:usage', {
          'turnId': 't1',
          'itemId': 'm1',
          'total': <String, Object?>{},
          'last': {'totalTokens': 10},
        }),
        f('agent:snapshot', {
          'turnId': 't1',
          'items': [
            {'itemId': 'u1', 'kind': 'message', 'role': 'user', 'text': 'q1'},
            {
              'itemId': 'm1',
              'kind': 'message',
              'role': 'assistant',
              'text': 'a1 final',
            },
          ],
        }),
        f('agent:turn-end', {'turnId': 't1', 'stopReason': 'end_turn'}),
        f('agent:turn-start', {'turnId': 't2'}),
        itemAdded('t2', 'u2', 0, role: 'user', text: 'q2'),
        f('agent:usage', {
          'turnId': 't2',
          'total': {'totalTokens': 50},
          'last': {'totalTokens': 20},
          'contextWindow': 1000,
        }),
        f('agent:permission-request', {
          'permissionId': 'perm1',
          'title': 'Run?',
          'options': [
            {'optionId': 'ok', 'label': 'Allow', 'kind': 'allow_once'},
          ],
        }),
        itemAdded('t2', 'm2', 0, text: 'He'),
        f('agent:item-delta', {
          'turnId': 't2',
          'itemId': 'm2',
          'textChunk': 'llo',
        }),
      ];
      for (var i = 0; i < frames.length; i++) {
        frames[i]['timestamp'] = 1000000 + 1000 * i;
      }

      final ta = FakeAgentTransport();
      final a = AgentSessionService.fromSession(await newSession(ta));
      final tb = FakeAgentTransport();
      final b = AgentSessionService.fromSession(await newSession(tb));
      for (final fr in frames) {
        ta.emit(fr['type'] as String, fr);
      }
      tb.emit('agent:transcript-replay', {'sessionId': 'p', 'frames': frames});
      await pumpPastDeltaFlush();

      String describe(AgentSessionState s) {
        int? ms(DateTime? d) => d?.millisecondsSinceEpoch;
        return [
          for (final turn in s.turns)
            '${turn.turnId}|${turn.stopReason}|${ms(turn.startedAt)}|'
                '${ms(turn.endedAt)}|${[
                  for (final i in turn.items)
                    '${i.itemId}/${i.kind}/${i.role}/${i.text}/${i.status}/'
                        '${ms(i.timestamp)}',
                ]}',
          'item usage ${[
            for (final e in s.usageByItem.entries) '${e.key}=${e.value.totalTokens}',
          ]}',
          'turn usage ${[
            for (final e in s.usageByTurn.entries) '${e.key}=${e.value.totalTokens}',
          ]}',
          'meter ${s.usage?.total.totalTokens}/${s.usage?.last?.totalTokens}/'
              '${s.usage?.contextWindow}',
          'perms ${s.pendingPermissions.map((p) => p.permissionId).toList()}',
          'loading ${s.loading}',
        ].join('\n');
      }

      expect(describe(b.stateFor('p')), describe(a.stateFor('p')));
      expect(b.stateFor('p').turns, hasLength(2));
    });

    test('a live frame after hydration never rewrites the list hydration '
        'published', () async {
      final t = FakeAgentTransport();
      final svc = AgentSessionService.fromSession(await newSession(t));
      t.requestHandler = (method, params) => {
        'frames': [
          frame('agent:turn-start', 1, {'turnId': 'live'}),
          itemAdded('live', 'i1', 1, text: 'one'),
          frame('agent:usage', 1, {
            'turnId': 'live',
            'itemId': 'i1',
            'total': <String, Object?>{},
            'last': {'totalTokens': 1},
          }),
        ],
        'activeTurnId': 'live',
      };
      await svc.hydrateIfNeeded('p');
      final published = svc.stateFor('p');
      final heldTurns = published.turns;
      final heldItems = published.turns.single.items;
      final heldUsage = published.usageByItem;

      t.emitJson(itemAdded('live', 'i2', 2, text: 'two'));
      t.emitJson(
        frame('agent:usage', 2, {
          'turnId': 'live',
          'itemId': 'i2',
          'total': <String, Object?>{},
          'last': {'totalTokens': 2},
        }),
      );
      t.emitJson(frame('agent:turn-start', 2, {'turnId': 'next'}));
      await Future<void>.delayed(Duration.zero);

      expect(heldTurns, hasLength(1));
      expect(heldItems, hasLength(1));
      expect(heldUsage, hasLength(1));
      final s = svc.stateFor('p');
      expect(s.turns, hasLength(2));
      expect(s.turns.first.items, hasLength(2));
      expect(s.usageByItem, hasLength(2));
    });

    test('a buffered delta follows its item into the turn that now holds it',
        () async {
      final t = FakeAgentTransport();
      final svc = AgentSessionService.fromSession(await newSession(t));

      t.emit('agent:transcript-replay', {
        'sessionId': 'p',
        'frames': [
          frame('agent:turn-start', 1, {'turnId': 'a'}),
          itemAdded('a', 'X', 1, text: 'He'),
          frame('agent:item-delta', 1, {
            'turnId': 'a',
            'itemId': 'X',
            'textChunk': 'llo',
          }),
          frame('agent:snapshot', 1, {
            'turnId': 'a',
            'items': [
              {
                'itemId': 'Y',
                'kind': 'message',
                'role': 'assistant',
                'text': 'y',
              },
            ],
          }),
          itemAdded('b', 'X', 1, text: 'He'),
        ],
      });
      await Future<void>.delayed(Duration.zero);

      final turns = svc.stateFor('p').turns;
      expect(turns.firstWhere((t) => t.turnId == 'b').items.single.text,
          'Hello');
      expect(
        turns.firstWhere((t) => t.turnId == 'a').items.map((i) => i.itemId),
        ['Y'],
      );
    });
  });

  group('live delta coalescing', () {
    void openItem(FakeAgentTransport t, String text) {
      t.emit('agent:turn-start', {'sessionId': 'p', 'turnId': 't1'});
      t.emit('agent:item-added', {
        'sessionId': 'p',
        'turnId': 't1',
        'itemId': 'i1',
        'item': {
          'itemId': 'i1',
          'kind': 'message',
          'role': 'assistant',
          'text': text,
        },
      });
    }

    // Runs [body] under fake time against a streaming item 'He'; [seen] holds
    // every state published after that setup.
    void streaming(
      void Function(
        FakeAsync async,
        FakeAgentTransport t,
        AgentSessionService svc,
        List<AgentSessionState> seen,
      )
      body,
    ) => fakeAsync((async) {
      final t = FakeAgentTransport();
      late final AgentSessionService svc;
      newSession(t).then((s) => svc = AgentSessionService.fromSession(s));
      async.flushMicrotasks();
      openItem(t, 'He');
      async.flushMicrotasks();
      final seen = <AgentSessionState>[];
      svc.stateStreamFor('p').listen(seen.add);
      body(async, t, svc, seen);
      svc.dispose();
      async.flushMicrotasks();
    });

    void delta(FakeAgentTransport t, String chunk) {
      t.emit('agent:item-delta', {
        'sessionId': 'p',
        'turnId': 't1',
        'itemId': 'i1',
        'textChunk': chunk,
      });
    }

    String textOf(AgentSessionService svc) =>
        svc.stateFor('p').turns.single.items.single.text ?? '';

    test('deltas inside one interval publish a single state, non-agent frames '
        'between them included', () {
      streaming((async, t, svc, seen) {
        delta(t, 'l');
        t.emit('terminal:frame', {'terminalId': 'x'});
        async.elapse(const Duration(milliseconds: 5));
        delta(t, 'l');
        t.emit('tree:update', {'changes': <Object?>[]});
        async.elapse(const Duration(milliseconds: 5));
        delta(t, 'o');
        async.flushMicrotasks();
        expect(seen, isEmpty);

        async.elapse(kAgentDeltaFlushInterval);

        expect(seen, hasLength(1));
        expect(seen.single.turns.single.items.single.text, 'Hello');
      });
    });

    test('a steady stream still publishes once per interval', () {
      streaming((async, t, svc, seen) {
        for (var i = 0; i < 20; i++) {
          delta(t, 'x');
          async.elapse(const Duration(milliseconds: 2));
        }
        // A timer each delta restarted would publish nothing until the stream
        // went quiet.
        expect(seen.length, greaterThanOrEqualTo(2));
        async.elapse(kAgentDeltaFlushInterval);
        expect(textOf(svc), 'He${'x' * 20}');
      });
    });

    test('a non-delta agent frame publishes the text streamed before it', () {
      streaming((async, t, svc, seen) {
        delta(t, 'llo');
        t.emit('agent:turn-end', {
          'sessionId': 'p',
          'turnId': 't1',
          'stopReason': 'end_turn',
        });
        async.flushMicrotasks();

        expect(seen.last.turns.single.stopReason, 'end_turn');
        expect(seen.last.turns.single.items.single.text, 'Hello');
      });
    });

    test('a session reset drops pending deltas for good', () {
      streaming((async, t, svc, seen) {
        delta(t, 'llo');
        t.emit('agent:session-reset', {'sessionId': 'p'});
        async.elapse(kAgentDeltaFlushInterval);
        expect(svc.stateFor('p').turns, isEmpty);

        // The same item id streaming again must not pick up the dropped text.
        openItem(t, 'Hi');
        delta(t, '!');
        async.elapse(kAgentDeltaFlushInterval);
        expect(textOf(svc), 'Hi!');
      });
    });
  });

  group('transcript hydrate over its own stream', () {
    Map<String, dynamic> turnFrames(String turnId, String text, {int ts = 1}) => {
      'id': turnId,
      'timestamp': ts,
      'type': 'agent:turn-start',
      'sessionId': 'p',
      'turnId': turnId,
    };

    List<Map<String, dynamic>> page(String turnId, String text) => [
      turnFrames(turnId, text),
      {
        'id': '$turnId-i',
        'timestamp': 1,
        'type': 'agent:item-added',
        'sessionId': 'p',
        'turnId': turnId,
        'itemId': '$turnId-i',
        'item': {
          'itemId': '$turnId-i',
          'kind': 'message',
          'role': 'assistant',
          'text': text,
        },
      },
      {
        'id': '$turnId-e',
        'timestamp': 1,
        'type': 'agent:turn-end',
        'sessionId': 'p',
        'turnId': turnId,
        'stopReason': 'end_turn',
      },
    ];

    Future<void> tick() => Future<void>.delayed(Duration.zero);

    test('asks for one page on its own stream with the heavy deadline', () async {
      final t = FakeAgentTransport();
      final svc = AgentSessionService.fromSession(await newSession(t));
      t.requestHandler = (m, p) => {'frames': <dynamic>[]};

      await svc.hydrateIfNeeded('p');

      expect(t.requests.single.params, {'sessionId': 'p', 'limitTurns': 30});
      expect(t.requests.single.timeout, RpcDeadline.heavy);
      expect(t.requestOptions.single.viaOwnStream, isTrue);
    });

    test('records whether earlier turns exist', () async {
      final t = FakeAgentTransport();
      final svc = AgentSessionService.fromSession(await newSession(t));
      t.requestHandler = (m, p) => {
        'frames': page('t5', 'five'),
        'hasEarlier': true,
        'oldestTurnId': 't5',
      };
      await svc.hydrateIfNeeded('p');
      expect(svc.stateFor('p').hasEarlier, isTrue);
      expect(svc.stateFor('p').oldestTurnId, 't5');

      t.requestHandler = (m, p) => {'frames': page('t5', 'five')};
      await svc.hydrateIfNeeded('p');
      expect(svc.stateFor('p').hasEarlier, isFalse);
      expect(svc.stateFor('p').oldestTurnId, isNull);
    });

    test('a pushed replay leaves nothing earlier', () async {
      final t = FakeAgentTransport();
      final svc = AgentSessionService.fromSession(await newSession(t));
      t.requestHandler = (m, p) => {
        'frames': page('t5', 'five'),
        'hasEarlier': true,
        'oldestTurnId': 't5',
      };
      await svc.hydrateIfNeeded('p');

      t.emit('agent:transcript-replay', {
        'sessionId': 'p',
        'frames': page('t1', 'one'),
      });
      await tick();

      expect(svc.stateFor('p').hasEarlier, isFalse);
      expect(svc.stateFor('p').oldestTurnId, isNull);
    });

    group('failure while the link is down or up', () {
      test('not sent while down is a wait, not an error', () async {
        final t = FakeAgentTransport();
        final svc = AgentSessionService.fromSession(await newSession(t));
        t.requestHandler = (m, p) {
          t.setEstablishedQuietly(false);
          throw RpcException('E_NOT_CONNECTED', 'not connected');
        };

        await svc.hydrateIfNeeded('p');

        final s = svc.stateFor('p');
        expect(s.hydrationFailed, isFalse);
        expect(s.fetchStatus, FetchStatus.waitingForConnection);
        expect(s.loading, isTrue);
      });

      test('the next establishment fetches again', () async {
        final t = FakeAgentTransport();
        final svc = AgentSessionService.fromSession(await newSession(t));
        var calls = 0;
        t.requestHandler = (m, p) {
          if (++calls == 1) {
            t.setEstablishedQuietly(false);
            throw RpcException('E_NOT_CONNECTED', 'not connected');
          }
          return {'frames': page('t1', 'one')};
        };
        await svc.hydrateIfNeeded('p');

        t.setEstablished(true);
        await tick();
        await tick();

        expect(svc.stateFor('p').turns.single.turnId, 't1');
        expect(svc.stateFor('p').fetchStatus, FetchStatus.idle);
      });

      test('not sent while the session is up is an error', () async {
        final t = FakeAgentTransport();
        final svc = AgentSessionService.fromSession(await newSession(t));
        t.requestHandler = (m, p) =>
            throw RpcException('E_NOT_CONNECTED', 'not connected');

        await svc.hydrateIfNeeded('p');

        expect(svc.stateFor('p').hydrationFailed, isTrue);
        expect(svc.stateFor('p').fetchStatus, FetchStatus.idle);
      });

      test('no answer is an error even while down', () async {
        final t = FakeAgentTransport();
        final svc = AgentSessionService.fromSession(await newSession(t));
        t.requestHandler = (m, p) {
          t.setEstablishedQuietly(false);
          throw RpcException('E_TIMEOUT', 'timed out');
        };

        await svc.hydrateIfNeeded('p');

        expect(svc.stateFor('p').hydrationFailed, isTrue);
      });
    });

    group('live frames that raced the reply', () {
      Future<void> startTurn(FakeAgentTransport t, String id) async {
        t.emit('agent:turn-start', {'sessionId': 'p', 'turnId': id});
        await tick();
      }

      test('a turn-end the reply predates still closes the turn', () async {
        final t = FakeAgentTransport();
        final svc = AgentSessionService.fromSession(await newSession(t));
        await startTurn(t, 'live-1');
        final reply = Completer<Map<String, dynamic>>();
        t.requestHandler = (m, p) => reply.future;
        final hydrated = svc.hydrateIfNeeded('p');
        await tick();

        t.emit('agent:turn-end', {
          'sessionId': 'p',
          'turnId': 'live-1',
          'stopReason': 'end_turn',
        });
        await tick();
        reply.complete({'frames': <dynamic>[], 'activeTurnId': 'live-1'});
        await hydrated;

        final turn = svc.stateFor('p').turns.single;
        expect(turn.turnId, 'live-1');
        expect(turn.stopReason, 'end_turn');
        expect(svc.stateFor('p').isRunning, isFalse);
      });

      test('a turn that started after the reply was read is kept', () async {
        final t = FakeAgentTransport();
        final svc = AgentSessionService.fromSession(await newSession(t));
        final reply = Completer<Map<String, dynamic>>();
        t.requestHandler = (m, p) => reply.future;
        final hydrated = svc.hydrateIfNeeded('p');
        await tick();

        await startTurn(t, 'live-2');
        reply.complete({
          'frames': page('old', 'before'),
          'activeTurnId': null,
        });
        await hydrated;

        final ids = svc.stateFor('p').turns.map((e) => e.turnId).toList();
        expect(ids, ['old', 'live-2']);
        expect(svc.stateFor('p').openTurn?.turnId, 'live-2');
      });

      test('a retraction the reply predates takes the card down', () async {
        final t = FakeAgentTransport();
        final svc = AgentSessionService.fromSession(await newSession(t));
        final permission = {
          'id': 'perm',
          'timestamp': 1,
          'type': 'agent:permission-request',
          'sessionId': 'p',
          'permissionId': 'perm-0',
          'title': 'Run?',
          'options': [
            {'optionId': 'ok', 'label': 'Allow', 'kind': 'allow_once'},
          ],
        };
        final reply = Completer<Map<String, dynamic>>();
        t.requestHandler = (m, p) => reply.future;
        final hydrated = svc.hydrateIfNeeded('p');
        await tick();

        t.emit('agent:request-retracted', {
          'sessionId': 'p',
          'permissionId': 'perm-0',
        });
        await tick();
        reply.complete({
          'frames': page('t1', 'one'),
          'live': [permission],
        });
        await hydrated;

        expect(svc.stateFor('p').pendingPermissions, isEmpty);
      });

      test('a prompt answered here while the reply was out stays gone', () async {
        final t = FakeAgentTransport();
        final svc = AgentSessionService.fromSession(await newSession(t));
        final permission = {
          'id': 'perm',
          'timestamp': 1,
          'type': 'agent:permission-request',
          'sessionId': 'p',
          'permissionId': 'perm-0',
          'title': 'Run?',
          'options': [
            {'optionId': 'ok', 'label': 'Allow', 'kind': 'allow_once'},
          ],
        };
        final reply = Completer<Map<String, dynamic>>();
        t.requestHandler = (m, p) => reply.future;
        final hydrated = svc.hydrateIfNeeded('p');
        await tick();

        svc.resolvePermission('p', 'perm-0', 'ok');
        reply.complete({
          'frames': page('t1', 'one'),
          'live': [permission],
        });
        await hydrated;

        expect(svc.stateFor('p').pendingPermissions, isEmpty);
      });

      test('a reset drops the stale reply and asks again', () async {
        final t = FakeAgentTransport();
        final svc = AgentSessionService.fromSession(await newSession(t));
        final first = Completer<Map<String, dynamic>>();
        var calls = 0;
        t.requestHandler = (m, p) {
          calls++;
          return calls == 1
              ? first.future
              : Future.value({'frames': page('fresh', 'new')});
        };
        final hydrated = svc.hydrateIfNeeded('p');
        await tick();
        expect(calls, 1);

        t.emit('agent:session-reset', {'sessionId': 'p'});
        await tick();
        await tick();
        expect(calls, 2);

        first.complete({'frames': page('stale', 'old')});
        await hydrated;
        await tick();

        final ids = svc.stateFor('p').turns.map((e) => e.turnId).toList();
        expect(ids, ['fresh']);
        expect(svc.stateFor('p').loading, isFalse);
      });

      test('a turn begun after the read stays open over an empty reply', () async {
        final t = FakeAgentTransport();
        final svc = AgentSessionService.fromSession(await newSession(t));
        final reply = Completer<Map<String, dynamic>>();
        t.requestHandler = (m, p) => reply.future;
        final hydrated = svc.hydrateIfNeeded('p');
        await tick();

        await startTurn(t, 'live-3');
        reply.complete({'frames': <dynamic>[], 'activeTurnId': null});
        await hydrated;

        final turn = svc.stateFor('p').turns.single;
        expect(turn.turnId, 'live-3');
        expect(turn.stopReason, isNull);
        expect(svc.stateFor('p').isRunning, isTrue);
      });

      test('turns begun after the read keep the order they started in', () async {
        final t = FakeAgentTransport();
        final svc = AgentSessionService.fromSession(await newSession(t));
        final reply = Completer<Map<String, dynamic>>();
        t.requestHandler = (m, p) => reply.future;
        final hydrated = svc.hydrateIfNeeded('p');
        await tick();

        await startTurn(t, 'a');
        t.emit('agent:turn-end', {
          'sessionId': 'p',
          'turnId': 'a',
          'stopReason': 'end_turn',
        });
        await startTurn(t, 'b');
        reply.complete({'frames': page('old', 'before'), 'activeTurnId': null});
        await hydrated;

        final s = svc.stateFor('p');
        expect(s.turns.map((e) => e.turnId), ['old', 'a', 'b']);
        expect(s.turns[1].stopReason, 'end_turn');
        expect(s.openTurn?.turnId, 'b');
      });

      test('a prompt raised after the read is not dropped by the reply', () async {
        final t = FakeAgentTransport();
        final svc = AgentSessionService.fromSession(await newSession(t));
        Map<String, dynamic> permission(String id) => {
          'id': id,
          'timestamp': 1,
          'type': 'agent:permission-request',
          'sessionId': 'p',
          'permissionId': id,
          'title': 'Run?',
          'options': [
            {'optionId': 'ok', 'label': 'Allow', 'kind': 'allow_once'},
          ],
        };
        final reply = Completer<Map<String, dynamic>>();
        t.requestHandler = (m, p) => reply.future;
        final hydrated = svc.hydrateIfNeeded('p');
        await tick();

        final p1 = permission('perm-1');
        t.emit('agent:permission-request', p1);
        t.emit('agent:permission-request', permission('perm-2'));
        await tick();
        // The read saw perm-1 but not perm-2.
        reply.complete({
          'frames': page('t1', 'one'),
          'live': [p1],
        });
        await hydrated;

        expect(
          svc.stateFor('p').pendingPermissions.map((e) => e.permissionId),
          ['perm-1', 'perm-2'],
        );
      });

      test('a reset inside the reply does not ask again', () async {
        final t = FakeAgentTransport();
        final svc = AgentSessionService.fromSession(await newSession(t));
        var calls = 0;
        t.requestHandler = (m, p) {
          calls++;
          return {
            'frames': [
              ...page('gone', 'before the reset'),
              {
                'id': 'r',
                'timestamp': 1,
                'type': 'agent:session-reset',
                'sessionId': 'p',
              },
              ...page('t1', 'after the reset'),
            ],
          };
        };

        await svc.hydrateIfNeeded('p');
        for (var i = 0; i < 5; i++) {
          await tick();
        }

        expect(calls, 1);
        expect(svc.stateFor('p').turns.map((e) => e.turnId), ['t1']);
        expect(svc.stateFor('p').loading, isFalse);
      });
    });

    test('a turn-end retry is skipped while the transport is unestablished', () async {
      final t = FakeAgentTransport();
      final svc = AgentSessionService.fromSession(await newSession(t));
      t.requestHandler = (m, p) => {'frames': <dynamic>[]};
      await svc.hydrateIfNeeded('p');
      expect(t.requests, hasLength(1));

      t.setEstablishedQuietly(false);
      t.emit('agent:turn-start', {'sessionId': 'p', 'turnId': 'live-1'});
      t.emit('agent:turn-end', {
        'sessionId': 'p',
        'turnId': 'live-1',
        'stopReason': 'end_turn',
      });
      await tick();

      expect(t.requests, hasLength(1));
    });

    group('a re-hydrate', () {
      List<Map<String, dynamic>> turnRange(int from, int to) => [
        for (var n = from; n < to; n++) ...page('t$n', 'text $n'),
      ];

      test('asks for as many turns as are held', () async {
        final t = FakeAgentTransport();
        final svc = AgentSessionService.fromSession(await newSession(t));
        t.requestHandler = (m, p) => {
          'frames': turnRange(30, 60),
          'hasEarlier': true,
          'oldestTurnId': 't30',
        };
        await svc.hydrateIfNeeded('p');
        t.requestHandler = (m, p) => {
          'frames': turnRange(0, 30),
          'hasEarlier': false,
        };
        await svc.loadEarlier('p');
        expect(svc.stateFor('p').turns, hasLength(60));
        t.requests.clear();
        t.requestHandler = (m, p) => {
          'frames': turnRange(0, 60),
          'hasEarlier': false,
        };

        await svc.hydrateIfNeeded('p');

        expect(t.requests.single.params, {'sessionId': 'p', 'limitTurns': 60});
        expect(svc.stateFor('p').turns, hasLength(60));
      });

      test('a reconnect after one earlier page asks for both pages', () async {
        final t = FakeAgentTransport();
        final svc = AgentSessionService.fromSession(await newSession(t));
        t.requestHandler = (m, p) => p?['beforeTurnId'] == null
            ? {
                'frames': turnRange(30, 60),
                'hasEarlier': true,
                'oldestTurnId': 't30',
              }
            : {'frames': turnRange(0, 30), 'hasEarlier': false};
        await svc.hydrateIfNeeded('p');
        await svc.loadEarlier('p');
        t.requests.clear();
        // The agent moved on while the link was down: the same number of turns
        // now ends two later.
        t.requestHandler = (m, p) => {
          'frames': turnRange(2, 62),
          'hasEarlier': true,
          'oldestTurnId': 't2',
        };

        t.setEstablished(false);
        t.setEstablished(true);
        await pumpEventQueue();

        expect(t.requests.single.params, {'sessionId': 'p', 'limitTurns': 60});
        final s = svc.stateFor('p');
        expect(s.turns.first.turnId, 't2');
        expect(s.turns.last.turnId, 't61');
        expect(s.hasEarlier, isTrue);
        expect(s.oldestTurnId, 't2');
      });

      test('never asks for more than the bridge allows', () async {
        final t = FakeAgentTransport();
        final svc = AgentSessionService.fromSession(await newSession(t));
        t.requestHandler = (m, p) => {
          'frames': turnRange(0, 250),
          'hasEarlier': false,
        };
        await svc.hydrateIfNeeded('p');
        expect(svc.stateFor('p').turns, hasLength(250));
        t.requests.clear();

        await svc.hydrateIfNeeded('p');

        expect(t.requests.single.params, {'sessionId': 'p', 'limitTurns': 200});
      });

      test('a short history still asks for one page', () async {
        final t = FakeAgentTransport();
        final svc = AgentSessionService.fromSession(await newSession(t));
        t.requestHandler = (m, p) => {'frames': turnRange(0, 3)};
        await svc.hydrateIfNeeded('p');
        t.requests.clear();

        await svc.hydrateIfNeeded('p');

        expect(t.requests.single.params, {'sessionId': 'p', 'limitTurns': 30});
      });
    });

    group('loadEarlier', () {
      Future<(FakeAgentTransport, AgentSessionService)> withHistory() async {
        final t = FakeAgentTransport();
        final svc = AgentSessionService.fromSession(await newSession(t));
        t.requestHandler = (m, p) => {
          'frames': [...page('t5', 'five'), ...page('t6', 'six')],
          'hasEarlier': true,
          'oldestTurnId': 't5',
        };
        await svc.hydrateIfNeeded('p');
        t.requests.clear();
        t.requestOptions.clear();
        return (t, svc);
      }

      test('puts the older page in front and moves the cursor', () async {
        final (t, svc) = await withHistory();
        t.requestHandler = (m, p) => {
          'frames': [...page('t3', 'three'), ...page('t4', 'four')],
          'hasEarlier': false,
        };

        await svc.loadEarlier('p');

        final s = svc.stateFor('p');
        expect(s.turns.map((e) => e.turnId), ['t3', 't4', 't5', 't6']);
        expect(s.hasEarlier, isFalse);
        expect(s.oldestTurnId, isNull);
        expect(s.loadingEarlier, isFalse);
        expect(t.requests.single.params, {
          'sessionId': 'p',
          'limitTurns': 30,
          'beforeTurnId': 't5',
        });
        expect(t.requests.single.timeout, RpcDeadline.heavy);
        expect(t.requestOptions.single.viaOwnStream, isTrue);
      });

      test('keeps the turns it holds when the page overlaps them', () async {
        final (t, svc) = await withHistory();
        t.requestHandler = (m, p) => {
          'frames': [...page('t4', 'four'), ...page('t5', 'stale five')],
          'hasEarlier': true,
          'oldestTurnId': 't4',
        };

        await svc.loadEarlier('p');

        final s = svc.stateFor('p');
        expect(s.turns.map((e) => e.turnId), ['t4', 't5', 't6']);
        expect(s.turns[1].items.single.text, 'five');
        expect(s.oldestTurnId, 't4');
      });

      Map<String, dynamic> lateItem(String turnId, String itemId) => {
        'id': itemId,
        'timestamp': 1,
        'type': 'agent:item-added',
        'sessionId': 'p',
        'turnId': turnId,
        'itemId': itemId,
        'item': {
          'itemId': itemId,
          'kind': 'message',
          'role': 'assistant',
          'text': 'late $itemId',
        },
      };

      test('an older turn wins over the stub its late group made', () async {
        final t = FakeAgentTransport();
        final svc = AgentSessionService.fromSession(await newSession(t));
        // t5 settles after t7, so its late group rides the newer page and
        // leaves only a stub of it behind.
        t.requestHandler = (m, p) => {
          'frames': [
            ...page('t6', 'six'),
            ...page('t7', 'seven'),
            lateItem('t5', 'bg'),
          ],
          'hasEarlier': true,
          'oldestTurnId': 't6',
        };
        await svc.hydrateIfNeeded('p');
        t.requestHandler = (m, p) => {
          'frames': [...page('t4', 'four'), ...page('t5', 'five')],
          'hasEarlier': false,
        };

        await svc.loadEarlier('p');

        final s = svc.stateFor('p');
        expect(s.turns.map((e) => e.turnId), ['t4', 't5', 't6', 't7']);
        expect(s.turns[1].items.map((i) => i.itemId), ['t5-i', 'bg']);
        expect(s.turns[1].stopReason, 'end_turn');
      });

      test('a late group on its own is not the running turn', () async {
        final t = FakeAgentTransport();
        final svc = AgentSessionService.fromSession(await newSession(t));
        t.requestHandler = (m, p) => {
          'frames': [
            ...page('t6', 'six'),
            ...page('t7', 'seven'),
            lateItem('t5', 'bg'),
          ],
          'hasEarlier': true,
          'oldestTurnId': 't6',
          'activeTurnId': null,
        };

        await svc.hydrateIfNeeded('p');

        expect(svc.stateFor('p').isRunning, isFalse);
      });

      test('the live turn stays open behind a late group', () async {
        final t = FakeAgentTransport();
        final svc = AgentSessionService.fromSession(await newSession(t));
        t.requestHandler = (m, p) => {
          'frames': [...page('t6', 'six'), lateItem('t5', 'bg')],
          'hasEarlier': true,
          'oldestTurnId': 't6',
          'activeTurnId': 't5',
        };

        await svc.hydrateIfNeeded('p');

        expect(svc.stateFor('p').openTurn?.turnId, 't5');
      });

      test('is a no-op without an earlier page or while one is loading', () async {
        final (t, svc) = await withHistory();
        final reply = Completer<Map<String, dynamic>>();
        t.requestHandler = (m, p) => reply.future;

        final first = svc.loadEarlier('p');
        await tick();
        await svc.loadEarlier('p');
        expect(t.requests, hasLength(1));
        expect(svc.stateFor('p').loadingEarlier, isTrue);

        reply.complete({'frames': page('t4', 'four')});
        await first;
        await svc.loadEarlier('p');
        expect(t.requests, hasLength(1));
      });

      test('a stale cursor reloads the whole transcript', () async {
        final (t, svc) = await withHistory();
        var calls = 0;
        t.requestHandler = (m, p) {
          calls++;
          if (calls == 1) throw RpcException('E_STALE_CURSOR', 'gone');
          return {
            'frames': page('n6', 'new six'),
            'hasEarlier': true,
            'oldestTurnId': 'n6',
          };
        };

        await svc.loadEarlier('p');

        final s = svc.stateFor('p');
        expect(s.turns.map((e) => e.turnId), ['n6']);
        expect(s.oldestTurnId, 'n6');
        expect(s.earlierFailed, isFalse);
        expect(t.requests.last.params, {'sessionId': 'p', 'limitTurns': 30});
      });

      test('a failure keeps the history and offers a retry', () async {
        final (t, svc) = await withHistory();
        t.requestHandler = (m, p) => throw RpcException('E_TIMEOUT', 'slow');

        await svc.loadEarlier('p');

        final s = svc.stateFor('p');
        expect(s.turns.map((e) => e.turnId), ['t5', 't6']);
        expect(s.earlierFailed, isTrue);
        expect(s.loadingEarlier, isFalse);
        expect(s.hasEarlier, isTrue);

        t.requestHandler = (m, p) => {'frames': page('t4', 'four')};
        await svc.loadEarlier('p');
        expect(svc.stateFor('p').earlierFailed, isFalse);
        expect(svc.stateFor('p').turns.first.turnId, 't4');
      });

      test('not sent while down is not an error', () async {
        final (t, svc) = await withHistory();
        t.requestHandler = (m, p) {
          t.setEstablishedQuietly(false);
          throw RpcException('E_NOT_CONNECTED', 'not connected');
        };

        await svc.loadEarlier('p');

        expect(svc.stateFor('p').earlierFailed, isFalse);
        expect(svc.stateFor('p').loadingEarlier, isFalse);
        expect(svc.stateFor('p').turns, hasLength(2));
      });

      test('a page that lands after the list was replaced is dropped', () async {
        final (t, svc) = await withHistory();
        final reply = Completer<Map<String, dynamic>>();
        t.requestHandler = (m, p) => reply.future;
        final loading = svc.loadEarlier('p');
        await tick();

        t.emit('agent:transcript-replay', {
          'sessionId': 'p',
          'frames': page('r1', 'replayed'),
        });
        await tick();
        reply.complete({'frames': page('t4', 'four')});
        await loading;

        expect(svc.stateFor('p').turns.map((e) => e.turnId), ['r1']);
        expect(svc.stateFor('p').loadingEarlier, isFalse);
      });

      test('a page that lands after a reset is dropped', () async {
        final (t, svc) = await withHistory();
        final reply = Completer<Map<String, dynamic>>();
        t.requestHandler = (m, p) => reply.future;
        final loading = svc.loadEarlier('p');
        await tick();

        t.emit('agent:session-reset', {'sessionId': 'p'});
        await tick();
        reply.complete({
          'frames': page('t4', 'four'),
          'hasEarlier': true,
          'oldestTurnId': 't4',
        });
        await loading;

        final s = svc.stateFor('p');
        expect(s.turns, isEmpty);
        expect(s.hasEarlier, isFalse);
        expect(s.loadingEarlier, isFalse);
      });

      test("a page's turn-ends leave the live turn's cancel fallback armed", () {
        fakeAsync((async) {
          final t = FakeAgentTransport();
          late final AgentSessionService svc;
          newSession(t).then((s) => svc = AgentSessionService.fromSession(s));
          async.flushMicrotasks();
          t.requestHandler = (m, p) => p?['beforeTurnId'] == null
              ? {
                  'frames': page('t5', 'five'),
                  'hasEarlier': true,
                  'oldestTurnId': 't5',
                }
              : {'frames': page('t4', 'four')};
          unawaited(svc.hydrateIfNeeded('p'));
          async.flushMicrotasks();
          t.emit('agent:turn-start', {'sessionId': 'p', 'turnId': 'live-7'});
          async.flushMicrotasks();

          svc.cancel('p');
          unawaited(svc.loadEarlier('p'));
          async.flushMicrotasks();
          expect(svc.stateFor('p').turns.map((e) => e.turnId), [
            't4',
            't5',
            'live-7',
          ]);
          expect(svc.stateFor('p').isRunning, isTrue);

          // The bridge never confirms the cancel; the fallback must still
          // close the turn.
          async.elapse(const Duration(seconds: 6));
          expect(svc.stateFor('p').turns.last.stopReason, 'cancelled');

          unawaited(svc.dispose());
          async.flushMicrotasks();
        });
      });
    });
  });

  group('question groups', () {
    Map<String, dynamic> q(String id, {String? gid, Map<String, bool>? flags}) =>
        {
          'sessionId': 'p',
          'questionId': id,
          'kind': 'single_select',
          'prompt': id,
          'options': [
            {'id': '0', 'label': 'A'},
          ],
          if (gid != null)
            'group': {'id': gid, 'index': 0, 'count': 2, 'reply': true},
          ...?flags,
        };

    List<Map<String, dynamic>> resolves(FakeAgentTransport t) => [
      for (final m in t.sent)
        if (m['type'] == 'agent:question-resolve') m,
    ];

    test('a live duplicate questionId replaces the entry', () async {
      final t = FakeAgentTransport();
      final svc = AgentSessionService.fromSession(await newSession(t));
      t.emit('agent:question', q('a'));
      t.emit('agent:question', {...q('a'), 'prompt': 'again'});
      await Future<void>.delayed(Duration.zero);
      final pending = svc.stateFor('p').pendingQuestions;
      expect(pending, hasLength(1));
      expect(pending.single.prompt, 'again');
    });

    test('answerQuestions sends in order with only the set keys', () async {
      final t = FakeAgentTransport();
      final svc = AgentSessionService.fromSession(await newSession(t));
      t.emit('agent:question', q('a', gid: 'g', flags: {'allowSkip': true}));
      t.emit(
        'agent:question',
        q('b', gid: 'g', flags: {'allowOther': true, 'allowNotes': true}),
      );
      await Future<void>.delayed(Duration.zero);

      svc.answerQuestions('p', const [
        AgentQuestionAnswer(questionId: 'a', answer: '', skipped: true),
        AgentQuestionAnswer(
          questionId: 'b',
          answer: '',
          other: 'Mine',
          notes: 'why',
        ),
      ]);

      final sent = resolves(t);
      expect(sent.map((m) => m['questionId']), ['a', 'b']);
      expect(sent[0].containsKey('other'), isFalse);
      expect(sent[0].containsKey('notes'), isFalse);
      expect(sent[0]['skipped'], isTrue);
      expect(sent[1]['other'], 'Mine');
      expect(sent[1]['notes'], 'why');
      expect(sent[1].containsKey('skipped'), isFalse);
      expect(svc.stateFor('p').pendingQuestions, isEmpty);
    });

    test('answerQuestions drops extras the question did not advertise', () async {
      final t = FakeAgentTransport();
      final svc = AgentSessionService.fromSession(await newSession(t));
      t.emit('agent:question', q('a'));
      await Future<void>.delayed(Duration.zero);
      svc.answerQuestions('p', const [
        AgentQuestionAnswer(
          questionId: 'a',
          answer: '0',
          other: 'x',
          notes: 'n',
          skipped: true,
        ),
      ]);
      final m = resolves(t).single;
      expect(m['answer'], '0');
      expect(m.containsKey('other'), isFalse);
      expect(m.containsKey('notes'), isFalse);
      expect(m.containsKey('skipped'), isFalse);
    });

    test('replyToQuestions sends one resolve with response and drops only that group',
        () async {
      final t = FakeAgentTransport();
      final svc = AgentSessionService.fromSession(await newSession(t));
      t.emit('agent:question', q('a', gid: 'g1'));
      t.emit('agent:question', q('b', gid: 'g1'));
      t.emit('agent:question', q('c', gid: 'g2'));
      t.emit('agent:question', q('d'));
      await Future<void>.delayed(Duration.zero);

      svc.replyToQuestions('p', 'talk first');

      expect(t.sent.where((m) => m['type'] == 'agent:prompt'), isEmpty);
      final r = resolves(t).single;
      expect(r['questionId'], 'a');
      expect(r['answer'], '');
      expect(r['response'], 'talk first');
      expect(
        svc.stateFor('p').pendingQuestions.map((x) => x.questionId),
        ['c', 'd'],
      );
    });
  });
}
