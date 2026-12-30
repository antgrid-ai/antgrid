// Integration-shaped test for the transcript shell: it renders the real
// `deriveRows` pipeline over an `AgentSessionState` fixture (no transport) to
// prove row widgets wire up end-to-end, plus the empty-state fallback.
import 'dart:async';

import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:antgrid/models/agent_event.dart';
import 'package:antgrid/models/fetch_status.dart';
import 'package:antgrid/providers/link_status.dart';
import 'package:antgrid/project/project_session.dart';
import 'package:antgrid/project/project_session_registry.dart';
import 'package:antgrid/models/session_entry.dart';
import 'package:antgrid/providers/agent_transport.dart';
import 'package:antgrid/providers/providers.dart';
import 'package:antgrid/providers/sessions.dart';
import 'package:antgrid/services/agent_session_service.dart';
import 'package:antgrid/storage/cached_sessions_store.dart';
import '../../helpers/fake_agent_transport.dart';
import 'package:antgrid/widgets/agent_transcript_view.dart';
import 'package:antgrid/widgets/transcript/composer/rich_composer.dart';
import 'package:antgrid/widgets/transcript/composer_selectors.dart';
import 'package:antgrid/widgets/transcript/context_meter.dart';
import 'package:antgrid/widgets/transcript/pending_prompt_panel.dart';
import 'package:antgrid/widgets/transcript/rows/message_row.dart';
import 'package:antgrid/widgets/transcript/rows/tool_call_card.dart';
import 'package:antgrid/widgets/transcript/rows/turn_fold_row.dart';
import 'package:antgrid/widgets/transcript/rows/usage_footer_row.dart';
import 'package:antgrid/widgets/transcript/rows/working_row.dart';
import 'package:antgrid/widgets/transcript/slash_suggestions.dart';
import 'package:antgrid/widgets/transcript/transcript_composer.dart';
import 'package:antgrid/services/file_service.dart';
import 'package:antgrid/widgets/transcript/file_mention_suggestions.dart';
import 'package:flutter/services.dart';
import '../../helpers/carbon_guard.dart';
import '../../helpers/prefs_test_mock.dart';
import 'package:markdown_widget/markdown_widget.dart' show MarkdownBlock;
import 'package:antgrid/design/ab_theme.dart';
import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:antgrid/models/capability_catalog.dart';
import 'package:antgrid/providers/capability_catalog.dart';
import 'package:antgrid/services/capability_catalog_cache.dart';
import 'package:antgrid/services/sessions_service.dart';
import 'package:antgrid_relay_client/antgrid_relay_client.dart'
    show RpcException;

const _sessionId = 'sess-1';

/// Apple's 44pt minimum target, the height of every Carbon control at touch
/// density.
const _touchMin = 44.0;

/// The composer's send key: a primary Carbon button, found by its semantic
/// label because Carbon's tooltip is not a Material Tooltip.
final _sendKey = find.byWidgetPredicate(
  (w) =>
      w is CarbonButton &&
      w.semanticLabel == 'Send message' &&
      w.kind == CarbonButtonKind.primary,
);

final _attachKey = find.byWidgetPredicate(
  (w) => w is CarbonButton && w.semanticLabel == 'Attach file',
);

const _capsFixture = AgentCapabilities(
  sessionId: _sessionId,
  commands: [
    AgentCapabilityCommand(id: 'builtin:compact', name: 'compact'),
    AgentCapabilityCommand(id: 'cmd:review', name: 'review'),
  ],
  models: [
    AgentCapabilityModel(id: 'gpt-5.2', name: 'GPT-5.2'),
    AgentCapabilityModel(id: 'gpt-5.2-mini', name: 'GPT-5.2 Mini'),
  ],
  currentModelId: 'gpt-5.2',
);

Future<(FakeAgentTransport, ProjectSession, AgentSessionService)>
_serviceFixture() async {
  final t = FakeAgentTransport();
  final cache = await CachedSessionsStore.open();
  final session = ProjectSession(
    projectId: 'p',
    transport: t,
    mode: ProjectSessionMode.local,
    cachedSessionsStore: cache,
    onClose: () async => await t.dispose(),
  );
  return (t, session, AgentSessionService.fromSession(session));
}

Future<FakeAgentTransport> _pumpWithService(
  WidgetTester tester,
  AgentSessionState state, {
  List<Override> extraOverrides = const [],
}) async {
  final (t, session, svc) = await _serviceFixture();
  final container = ProviderContainer(
    overrides: [
      agentSessionStateProvider.overrideWith(
        (ref, sessionId) => Stream.value(state),
      ),
      // serviceWhenReady gates on a focused id AND a resolved session
      // BEFORE reading the service provider — without these two overrides
      // every outbound send in the view is a silent no-op and the
      // send-asserting tests below can never pass.
      selectedRegistrationIdProvider.overrideWithValue('p'),
      projectSessionProvider.overrideWith((ref, id) async => session),
      agentSessionServiceProvider.overrideWithValue(svc),
      ...extraOverrides,
    ],
  );
  addTearDown(container.dispose);
  // Nothing in the widget tree watches projectSessionProvider during build
  // (only inside tap handlers via serviceWhenReady) — pre-resolve it here so
  // the FIRST watch, which happens synchronously inside a Send/pill tap, sees
  // AsyncData instead of one frame of AsyncLoading with no way to re-pump.
  await container.read(projectSessionProvider('p').future);
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: const MaterialApp(
        home: Scaffold(body: AgentTranscriptView(sessionId: _sessionId)),
      ),
    ),
  );
  await tester.pump();
  return t;
}

AgentItem _item(String id, String kind, {String? role, String? text}) =>
    AgentItem(itemId: id, kind: kind, role: role, text: text);

// Many settled turns so the ListView overflows a small test surface —
// needed to get maxScrollExtent > 0 for the jump-to-latest pill test.
AgentSessionState _tallState({int turnCount = 40}) => AgentSessionState(
  turns: [
    for (var i = 0; i < turnCount; i++)
      AgentTurn(
        turnId: 't$i',
        items: [
          _item('u$i', 'message', role: 'user', text: 'prompt number $i'),
          _item('m$i', 'message', role: 'assistant', text: 'reply number $i'),
        ],
        stopReason: 'end_turn',
        startedAt: DateTime(2026, 1, 1, 0, i, 0),
        endedAt: DateTime(2026, 1, 1, 0, i, 30),
      ),
  ],
);

AgentSessionState _twoTurnState() => AgentSessionState(
  turns: [
    // Settled past turn: folds into a TurnFoldRow (keeps the user prompt +
    // trailing assistant answer, hides the tool call in between).
    AgentTurn(
      turnId: 't1',
      items: [
        _item('u1', 'message', role: 'user', text: 'do the thing'),
        _item('c1', 'tool_call'),
        _item('m1', 'message', role: 'assistant', text: 'done'),
      ],
      stopReason: 'end_turn',
      startedAt: DateTime(2026, 1, 1, 0, 0, 0),
      endedAt: DateTime(2026, 1, 1, 0, 1, 0),
    ),
    // Active unsettled turn: renders fully + a trailing WorkingRow.
    AgentTurn(
      turnId: 't2',
      items: [
        _item('u2', 'message', role: 'user', text: 'now this'),
        AgentItem(
          itemId: 'c2',
          kind: 'tool_call',
          title: 'grep',
          status: 'running',
        ),
      ],
      startedAt: DateTime(2026, 1, 1, 0, 2, 0),
    ),
  ],
);

// Fleather isn't an EditableText, so tester.enterText doesn't apply — push
// text straight through the controller instead. The explicit `selection:`
// mirrors what enterText does (caret at the end); the slash-suggestion tests
// depend on that (suggestions only show with a valid caret inside the
// command token).
Future<void> _typeIntoComposer(WidgetTester tester, String text) async {
  final composer = tester.widget<RichComposer>(find.byType(RichComposer));
  composer.controller.fleather.replaceText(
    0,
    0,
    text,
    selection: TextSelection.collapsed(offset: text.length),
  );
  await tester.pump();
  await _settleComposerHistory(tester);
}

/// Past Fleather's 500ms history throttle. The composer controller is cached
/// per session now, so unmounting the view no longer disposes it — and the
/// throttle timer that disposal used to cancel is still armed at teardown,
/// which flutter_test fails as a pending timer. Nothing in the composer
/// debounces, so settling it moves nothing any test asserts on.
Future<void> _settleComposerHistory(WidgetTester tester) =>
    tester.pump(const Duration(milliseconds: 600));

/// Unmounts the tree the way every test here ends, then settles the throttle
/// re-armed by any edit made after [_typeIntoComposer] — see
/// [_settleComposerHistory].
Future<void> _disposeTree(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox());
  await _settleComposerHistory(tester);
}

Widget _view(Stream<AgentSessionState> Function() states) => ProviderScope(
  overrides: [
    agentSessionStateProvider.overrideWith((ref, sessionId) => states()),
  ],
  child: const MaterialApp(
    home: Scaffold(body: AgentTranscriptView(sessionId: _sessionId)),
  ),
);

Future<void> _pump(WidgetTester tester, AgentSessionState state) =>
    tester.pumpWidget(_view(() => Stream.value(state)));

/// Mounts the view over a stream the test drives with [_emit].
Future<StreamController<AgentSessionState>> _pumpLive(
  WidgetTester tester,
) async {
  final states = StreamController<AgentSessionState>.broadcast();
  addTearDown(states.close);
  await tester.pumpWidget(_view(() => states.stream));
  return states;
}

Future<void> _emit(
  WidgetTester tester,
  StreamController<AgentSessionState> states,
  AgentSessionState state,
) async {
  states.add(state);
  await tester.pump();
  await tester.pump();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(useInMemoryPrefs);

  testWidgets(
    'renders folded past turn, active turn messages, working row and tool card',
    (tester) async {
      await _pump(tester, _twoTurnState());
      await tester.pump();

      expect(find.byType(TurnFoldRow), findsOneWidget);
      expect(find.byType(MessageRow), findsAtLeastNWidgets(2));
      expect(find.byType(WorkingRow), findsOneWidget);
      expect(find.byType(ToolCallCard), findsOneWidget);

      await _disposeTree(tester);
    },
  );

  testWidgets('tapping an explore group header reveals its tool cards', (
    tester,
  ) async {
    AgentItem read(String id) => AgentItem(
      itemId: id,
      kind: 'tool_call',
      display: ToolDisplay(action: 'read', target: '$id.ts'),
    );
    await _pump(
      tester,
      AgentSessionState(
        turns: [
          AgentTurn(turnId: 't1', items: [read('a'), read('b'), read('c')]),
        ],
      ),
    );
    await tester.pump();

    expect(find.text('Exploring 3 files'), findsOneWidget);
    expect(find.byType(ToolCallCard), findsNothing);

    await tester.tap(find.text('Exploring 3 files'));
    await tester.pump();
    expect(find.byType(ToolCallCard), findsNWidgets(3));

    await tester.tap(find.text('Exploring 3 files'));
    await tester.pump();
    expect(find.byType(ToolCallCard), findsNothing);

    await _disposeTree(tester);
  });

  testWidgets(
    'empty state shows centered muted prompt and no rows, composer still visible',
    (tester) async {
      await _pump(tester, const AgentSessionState());
      await tester.pump();

      expect(find.text('Send a message to start'), findsOneWidget);
      expect(find.byType(MessageRow), findsNothing);
      expect(find.byType(ToolCallCard), findsNothing);
      // Composer is still present.
      expect(find.byType(RichComposer), findsOneWidget);

      await _disposeTree(tester);
    },
  );

  testWidgets(
    'loading state shows spinner (not the empty-state prompt), composer still visible',
    (tester) async {
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            agentSessionStateProvider.overrideWith(
              (ref, sessionId) => const Stream<AgentSessionState>.empty(),
            ),
          ],
          child: const MaterialApp(
            home: Scaffold(body: AgentTranscriptView(sessionId: _sessionId)),
          ),
        ),
      );
      await tester.pump();

      expect(find.byType(CarbonInlineLoading), findsOneWidget);
      expect(find.text('Send a message to start'), findsNothing);
      expect(find.byType(RichComposer), findsOneWidget);

      await _disposeTree(tester);
    },
  );

  testWidgets(
    'hydrating state shows spinner before an empty transcript is known-empty',
    (tester) async {
      await _pump(tester, const AgentSessionState(loading: true));
      await tester.pump();

      expect(find.byType(CarbonInlineLoading), findsOneWidget);
      expect(find.text('Send a message to start'), findsNothing);
      expect(find.byType(RichComposer), findsOneWidget);

      await _disposeTree(tester);
    },
  );

  testWidgets(
    'shows an inline retry row when hydration failed and there are no turns',
    (tester) async {
      await _pump(tester, const AgentSessionState(hydrationFailed: true));
      await tester.pump();

      expect(find.text("Couldn't load earlier messages"), findsOneWidget);
      expect(find.text('Retry'), findsOneWidget);
      expect(find.text('Send a message to start'), findsNothing);

      await _disposeTree(tester);
    },
  );

  testWidgets('mounting for the active chat session with no turns hydrates it', (
    tester,
  ) async {
    // The single chokepoint: the view is keyed per active session, so its
    // initState is where EVERY activation path (drill-in, cross-project open,
    // nav restore) converges. Mounting it must pull the transcript without any
    // external hydrateAttachedChatIfNeeded call at the activation site.
    const entry = SessionEntry(
      id: _sessionId,
      name: 'Chat',
      createdAt: 0,
      lastUsedAt: 0,
      archived: false,
      running: true,
      mode: 'chat',
      agentSessionId: 'agent-sess-1',
    );
    final t = await _pumpWithService(
      tester,
      const AgentSessionState(),
      extraOverrides: [activeSessionProvider.overrideWithValue(entry)],
    );
    t.requestHandler = (method, params) => {'frames': <dynamic>[]};
    // Let the post-frame hydration callback + its async pull run.
    await tester.pump();
    await tester.pump();

    expect(
      t.requests.where((r) => r.method == 'session.transcriptSnapshot'),
      isNotEmpty,
    );

    await _disposeTree(tester);
  });

  testWidgets('tapping the retry row calls hydrateIfNeeded for this session', (
    tester,
  ) async {
    final t = await _pumpWithService(
      tester,
      const AgentSessionState(hydrationFailed: true),
    );
    t.requestHandler = (method, params) => {'frames': <dynamic>[]};

    await tester.tap(find.text('Retry'));
    await tester.pump();

    expect(t.requests, isNotEmpty);
    expect(t.requests.last.method, 'session.transcriptSnapshot');
    expect(t.requests.last.params, {'sessionId': _sessionId, 'limitTurns': 30});

    await _disposeTree(tester);
  });

  testWidgets('revert is confirmed before it is sent', (
    tester,
  ) async {
    final t = await _pumpWithService(
      tester,
      AgentSessionState(
        capabilities: const AgentCapabilities(sessionId: _sessionId),
        turns: [
          AgentTurn(
            turnId: 't1',
            items: [
              const AgentItem(
                itemId: 'u1',
                kind: 'message',
                role: 'user',
                text: 'undo from here',
                revertMessageId: 'm1',
                revertPartId: 'p1',
              ),
            ],
            stopReason: 'end_turn',
          ),
        ],
      ),
    );

    await tester.tap(
      find.byWidgetPredicate(
        (w) => w is CarbonButton && w.semanticLabel == 'Revert conversation',
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(t.sent.where((m) => m['type'] == 'agent:session-action'), isEmpty);
    expect(find.textContaining('Files are not changed'), findsOneWidget);

    await tester.tap(find.text('Revert'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));

    final msg = t.sent.lastWhere((m) => m['type'] == 'agent:session-action');
    expect(msg['action'], 'revert');
    expect(msg['turnId'], 't1');
    expect(msg['itemId'], 'u1');
    expect(msg['messageId'], 'm1');
    expect(msg['partId'], 'p1');

    await _disposeTree(tester);
  });

  testWidgets('tapping a prompt marker focuses the pinned panel field', (
    tester,
  ) async {
    const state = AgentSessionState(
      pendingQuestions: [
        AgentQuestion(
          sessionId: _sessionId,
          questionId: 'q1',
          kind: 'text',
          prompt: 'What is your name?',
          options: [],
          isSecret: false,
        ),
      ],
    );
    await _pump(tester, state);
    await tester.pump();

    final panelField = find.descendant(
      of: find.byType(PendingPromptPanel),
      matching: find.byType(EditableText),
    );
    expect(panelField, findsOneWidget);
    expect(tester.widget<EditableText>(panelField).focusNode.hasFocus, isFalse);

    await tester.tap(find.textContaining('Waiting for your'));
    await tester.pump();

    expect(tester.widget<EditableText>(panelField).focusNode.hasFocus, isTrue);

    await _disposeTree(tester);
  });

  group('update notice', () {
    const available = AgentUpdateAvailable(
      tool: 'codex',
      installed: '1.0.0',
      latest: '1.2.0',
    );

    testWidgets('offers the update and sends agent:update once confirmed', (
      tester,
    ) async {
      final t = await _pumpWithService(
        tester,
        const AgentSessionState(updateAvailable: available),
      );

      final notice = tester.widget<CarbonNotification>(
        find.byType(CarbonNotification),
      );
      expect(notice.kind, CarbonNotificationKind.info);
      expect(notice.title, 'codex 1.2.0 is available');
      expect(notice.subtitle, 'You have 1.0.0.');

      await tester.tap(find.text('Update'));
      await tester.pumpAndSettle();
      expect(find.byType(CarbonModal), findsOneWidget);
      expect(find.text('Later'), findsOneWidget);

      await tester.tap(find.text('Update now'));
      await tester.pumpAndSettle();

      final msg = t.sent.lastWhere((m) => m['type'] == 'agent:update');
      expect(msg['tool'], 'codex');

      await _disposeTree(tester);
    });

    testWidgets('a failed update with no known agent disables Retry', (
      tester,
    ) async {
      await _pump(
        tester,
        const AgentSessionState(
          updateResult: AgentUpdateResult(tool: '', ok: false),
        ),
      );
      await tester.pump();

      final notice = tester.widget<CarbonNotification>(
        find.byType(CarbonNotification),
      );
      expect(notice.kind, CarbonNotificationKind.error);
      expect(notice.action?.label, 'Retry');
      expect(notice.action?.onPressed, isNull);

      await _disposeTree(tester);
    });

    testWidgets('a finished update is a success notice with no Retry', (
      tester,
    ) async {
      await _pump(
        tester,
        const AgentSessionState(
          updateResult: AgentUpdateResult(
            tool: 'codex',
            ok: true,
            installed: '1.2.0',
          ),
        ),
      );
      await tester.pump();

      final notice = tester.widget<CarbonNotification>(
        find.byType(CarbonNotification),
      );
      expect(notice.kind, CarbonNotificationKind.success);
      expect(find.text('Retry'), findsNothing);

      await _disposeTree(tester);
    });

    testWidgets('an in-flight update shows the inline loading description', (
      tester,
    ) async {
      await _pump(tester, const AgentSessionState(updating: true));
      await tester.pump();

      final loading = tester.widget<CarbonInlineLoading>(
        find.byType(CarbonInlineLoading),
      );
      expect(loading.description, 'Updating… pausing and restarting the session.');

      await _disposeTree(tester);
    });
  });

  group('connecting and retry', () {
    final linkOverrides = <Override>[
      focusedLinkPhaseProvider.overrideWithValue(LinkPhase.connectingMachine),
      focusedConnectingLabelProvider.overrideWithValue('Connecting to Laptop…'),
    ];

    Future<void> pumpWith(WidgetTester tester, AgentSessionState state) =>
        tester.pumpWidget(
          ProviderScope(
            overrides: [
              agentSessionStateProvider.overrideWith(
                (ref, sessionId) => Stream.value(state),
              ),
              ...linkOverrides,
            ],
            child: const MaterialApp(
              home: Scaffold(body: AgentTranscriptView(sessionId: _sessionId)),
            ),
          ),
        );

    testWidgets('waiting for the connection names it and offers no Retry', (
      tester,
    ) async {
      await pumpWith(
        tester,
        const AgentSessionState(
          loading: true,
          fetchStatus: FetchStatus.waitingForConnection,
        ),
      );
      await tester.pump();

      expect(find.text('Connecting to Laptop…'), findsOneWidget);
      expect(find.byType(CarbonInlineLoading), findsOneWidget);
      expect(find.text('Retry'), findsNothing);
      expect(find.text("Couldn't load earlier messages"), findsNothing);

      await _disposeTree(tester);
    });

    testWidgets('a held error is not shown while waiting', (tester) async {
      await pumpWith(
        tester,
        const AgentSessionState(
          hydrationFailed: true,
          fetchStatus: FetchStatus.waitingForConnection,
        ),
      );
      await tester.pump();

      expect(find.text('Connecting to Laptop…'), findsOneWidget);
      expect(find.text('Retry'), findsNothing);

      await _disposeTree(tester);
    });

    for (final phase in [LinkPhase.offline, LinkPhase.blocked]) {
      testWidgets('a machine that is ${phase.name} is not called connecting', (
        tester,
      ) async {
        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              agentSessionStateProvider.overrideWith(
                (ref, sessionId) => Stream.value(
                  const AgentSessionState(
                    loading: true,
                    fetchStatus: FetchStatus.waitingForConnection,
                  ),
                ),
              ),
              focusedLinkPhaseProvider.overrideWithValue(phase),
              focusedConnectingLabelProvider.overrideWithValue(
                'Connecting to Laptop…',
              ),
            ],
            child: const MaterialApp(
              home: Scaffold(body: AgentTranscriptView(sessionId: _sessionId)),
            ),
          ),
        );
        await tester.pump();

        expect(find.byType(CarbonInlineLoading), findsOneWidget);
        expect(find.text('Connecting to Laptop…'), findsNothing);
        expect(find.text('Retry'), findsNothing);

        await _disposeTree(tester);
      });
    }

    testWidgets('a plain fetch shows a spinner without the connecting label', (
      tester,
    ) async {
      await pumpWith(
        tester,
        const AgentSessionState(loading: true, fetchStatus: FetchStatus.fetching),
      );
      await tester.pump();

      expect(find.byType(CarbonInlineLoading), findsOneWidget);
      expect(find.text('Connecting to Laptop…'), findsNothing);

      await _disposeTree(tester);
    });

    testWidgets('Retry appears for a failed fetch only', (tester) async {
      await pumpWith(tester, const AgentSessionState(hydrationFailed: true));
      await tester.pump();

      expect(find.text('Retry'), findsOneWidget);

      await _disposeTree(tester);
    });
  });

  group('load earlier', () {
    List<Map<String, dynamic>> turnFrames(int n) => [
      {
        'id': 's$n',
        'timestamp': 1,
        'type': 'agent:turn-start',
        'sessionId': _sessionId,
        'turnId': 't$n',
      },
      {
        'id': 'u$n',
        'timestamp': 1,
        'type': 'agent:item-added',
        'sessionId': _sessionId,
        'turnId': 't$n',
        'itemId': 'u$n',
        'item': {
          'itemId': 'u$n',
          'kind': 'message',
          'role': 'user',
          'text': 'prompt number $n',
        },
      },
      {
        'id': 'm$n',
        'timestamp': 1,
        'type': 'agent:item-added',
        'sessionId': _sessionId,
        'turnId': 't$n',
        'itemId': 'm$n',
        'item': {
          'itemId': 'm$n',
          'kind': 'message',
          'role': 'assistant',
          'text': 'reply number $n',
        },
      },
      {
        'id': 'e$n',
        'timestamp': 1,
        'type': 'agent:turn-end',
        'sessionId': _sessionId,
        'turnId': 't$n',
        'stopReason': 'end_turn',
      },
    ];

    List<Map<String, dynamic>> turns(int from, int to) => [
      for (var n = from; n < to; n++) ...turnFrames(n),
    ];

    // The view over a real service, so a tap runs the real loadEarlier and the
    // page it fetches arrives through the same state stream.
    Future<(FakeAgentTransport, AgentSessionService)> pumpHistory(
      WidgetTester tester,
      Map<String, dynamic> Function(Map<String, dynamic>? params) reply,
    ) async {
      final (t, session, svc) = await _serviceFixture();
      t.requestHandler = (method, params) => reply(params);
      await svc.hydrateIfNeeded(_sessionId);
      final container = ProviderContainer(
        overrides: [
          agentSessionStateProvider.overrideWith((ref, id) async* {
            yield svc.stateFor(id);
            yield* svc.stateStreamFor(id);
          }),
          selectedRegistrationIdProvider.overrideWithValue('p'),
          projectSessionProvider.overrideWith((ref, id) async => session),
          agentSessionServiceProvider.overrideWithValue(svc),
        ],
      );
      addTearDown(container.dispose);
      await container.read(projectSessionProvider('p').future);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: const MaterialApp(
            home: Scaffold(body: AgentTranscriptView(sessionId: _sessionId)),
          ),
        ),
      );
      await tester.pump();
      await tester.pump();
      t.requests.clear();
      return (t, svc);
    }

    Future<void> scrollToTop(WidgetTester tester) async {
      final controller = tester.widget<ListView>(find.byType(ListView)).controller!;
      controller.jumpTo(0);
      await tester.pump();
      await tester.pump();
    }

    final loadEarlierButton = find.text('Load earlier messages');

    testWidgets('is a header row only when there is more and rows exist', (
      tester,
    ) async {
      await _pump(
        tester,
        AgentSessionState(
          turns: _tallState(turnCount: 3).turns,
          hasEarlier: true,
          oldestTurnId: 't0',
        ),
      );
      await tester.pump();
      expect(loadEarlierButton, findsOneWidget);
      await _disposeTree(tester);

      await _pump(tester, _tallState(turnCount: 3));
      await tester.pump();
      expect(loadEarlierButton, findsNothing);
      await _disposeTree(tester);

      await _pump(
        tester,
        const AgentSessionState(hasEarlier: true, oldestTurnId: 't0'),
      );
      await tester.pump();
      expect(loadEarlierButton, findsNothing);
      await _disposeTree(tester);
    });

    testWidgets('shows progress while loading and a Retry once it failed', (
      tester,
    ) async {
      final base = _tallState(turnCount: 3).turns;
      await _pump(
        tester,
        AgentSessionState(
          turns: base,
          hasEarlier: true,
          oldestTurnId: 't0',
          loadingEarlier: true,
        ),
      );
      await tester.pump();
      expect(find.byType(CarbonInlineLoading), findsOneWidget);
      expect(loadEarlierButton, findsNothing);
      await _disposeTree(tester);

      await _pump(
        tester,
        AgentSessionState(
          turns: base,
          hasEarlier: true,
          oldestTurnId: 't0',
          earlierFailed: true,
        ),
      );
      await tester.pump();
      expect(find.text("Couldn't load earlier messages"), findsOneWidget);
      expect(find.text('Retry'), findsOneWidget);
      await _disposeTree(tester);
    });

    testWidgets('the real rows keep their order under the header', (
      tester,
    ) async {
      await tester.binding.setSurfaceSize(const Size(400, 400));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await _pump(
        tester,
        AgentSessionState(
          turns: _tallState(turnCount: 3).turns,
          hasEarlier: true,
          oldestTurnId: 't0',
        ),
      );
      await tester.pump();
      await scrollToTop(tester);

      expect(
        tester.getTopLeft(loadEarlierButton).dy,
        lessThan(tester.getTopLeft(find.text('prompt number 0')).dy),
      );

      await _disposeTree(tester);
    });

    testWidgets('tapping it asks for the page before the oldest turn', (
      tester,
    ) async {
      await tester.binding.setSurfaceSize(const Size(400, 400));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final (t, svc) = await pumpHistory(
        tester,
        (params) => {
          'frames': params?['beforeTurnId'] == null
              ? turns(10, 30)
              : turns(0, 10),
          'hasEarlier': params?['beforeTurnId'] == null,
          'oldestTurnId': params?['beforeTurnId'] == null ? 't10' : 't0',
        },
      );
      await scrollToTop(tester);

      await tester.tap(loadEarlierButton);
      await tester.pump();
      await tester.pump();

      expect(t.requests.single.params, {
        'sessionId': _sessionId,
        'limitTurns': 30,
        'beforeTurnId': 't10',
      });
      expect(t.requestOptions.last.viaOwnStream, isTrue);
      expect(svc.stateFor(_sessionId).turns.first.turnId, 't0');
      expect(svc.stateFor(_sessionId).hasEarlier, isFalse);

      await _disposeTree(tester);
    });

    testWidgets('earlier rows land above without moving what is on screen', (
      tester,
    ) async {
      await tester.binding.setSurfaceSize(const Size(400, 400));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await pumpHistory(
        tester,
        (params) => {
          'frames': params?['beforeTurnId'] == null
              ? turns(10, 30)
              : turns(0, 10),
          'hasEarlier': params?['beforeTurnId'] == null,
          'oldestTurnId': params?['beforeTurnId'] == null ? 't10' : 't0',
        },
      );
      await scrollToTop(tester);

      // The first real row is the one the user is looking at.
      final before = tester.getTopLeft(find.text('prompt number 10')).dy;

      await tester.tap(loadEarlierButton);
      await tester.pumpAndSettle();

      expect(find.text('prompt number 10'), findsOneWidget);
      expect(
        tester.getTopLeft(find.text('prompt number 10')).dy,
        closeTo(before, 2),
      );
      // And the pill did not claim the prepended rows as news.
      expect(
        find.byWidgetPredicate(
          (w) =>
              w is CarbonButton &&
              w.semanticLabel == 'Jump to latest, new messages',
        ),
        findsNothing,
      );

      await _disposeTree(tester);
    });

    testWidgets('a re-hydrate keeps a scrolled-up reader on the same row', (
      tester,
    ) async {
      await tester.binding.setSurfaceSize(const Size(400, 400));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final (t, svc) = await pumpHistory(
        tester,
        (params) => {
          'frames': params?['beforeTurnId'] == null
              ? turns(30, 60)
              : turns(0, 30),
          'hasEarlier': params?['beforeTurnId'] == null,
          'oldestTurnId': params?['beforeTurnId'] == null ? 't30' : 't0',
        },
      );
      await scrollToTop(tester);
      await tester.tap(loadEarlierButton);
      await tester.pumpAndSettle();
      await scrollToTop(tester);
      final controller = tester
          .widget<ListView>(find.byType(ListView))
          .controller!;
      controller.jumpTo(controller.position.maxScrollExtent / 2);
      await tester.pump();
      await tester.pump();
      final shown = find.textContaining('prompt number').evaluate().first;
      final label = (shown.widget as Text).data!;
      final before = tester.getTopLeft(find.text(label)).dy;

      t.requests.clear();
      t.requestHandler = (_, params) => {
        'frames': turns(0, 60),
        'hasEarlier': false,
      };
      await svc.hydrateIfNeeded(_sessionId);
      await tester.pump();
      await tester.pump();
      await tester.pump();

      expect(t.requests.single.params?['limitTurns'], 60);
      expect(find.text(label), findsOneWidget);
      expect(tester.getTopLeft(find.text(label)).dy, closeTo(before, 2));

      await _disposeTree(tester);
    });

    // The usual reconnect: the agent moved on while we were away, so the same
    // number of turns now ends later. The oldest held turns fall off the top
    // and a "Load earlier" header comes back, both above the reader.
    testWidgets(
      'a re-hydrate that drops the oldest turns keeps a scrolled-up reader on '
      'the same row',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(400, 400));
        addTearDown(() => tester.binding.setSurfaceSize(null));
        final (t, svc) = await pumpHistory(
          tester,
          (params) => {
            'frames': params?['beforeTurnId'] == null
                ? turns(30, 60)
                : turns(0, 30),
            'hasEarlier': params?['beforeTurnId'] == null,
            'oldestTurnId': params?['beforeTurnId'] == null ? 't30' : 't0',
          },
        );
        await scrollToTop(tester);
        await tester.tap(loadEarlierButton);
        await tester.pumpAndSettle();
        final controller = tester
            .widget<ListView>(find.byType(ListView))
            .controller!;
        controller.jumpTo(controller.position.maxScrollExtent / 2);
        await tester.pump();
        await tester.pump();
        final shown = find.textContaining('prompt number').evaluate().first;
        final label = (shown.widget as Text).data!;
        final before = tester.getTopLeft(find.text(label)).dy;

        t.requests.clear();
        t.requestHandler = (_, params) => {
          'frames': turns(4, 64),
          'hasEarlier': true,
          'oldestTurnId': 't4',
        };
        await svc.hydrateIfNeeded(_sessionId);
        await tester.pump();
        await tester.pump();
        await tester.pump();
        await tester.pump();

        expect(t.requests.single.params?['limitTurns'], 60);
        expect(svc.stateFor(_sessionId).turns.first.turnId, 't4');
        expect(find.text(label), findsOneWidget);
        expect(tester.getTopLeft(find.text(label)).dy, closeTo(before, 2));

        await _disposeTree(tester);
      },
    );

    testWidgets('a re-hydrate keeps a reader at the bottom at the bottom', (
      tester,
    ) async {
      await tester.binding.setSurfaceSize(const Size(400, 400));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final (t, svc) = await pumpHistory(
        tester,
        (params) => {
          'frames': turns(30, 60),
          'hasEarlier': true,
          'oldestTurnId': 't30',
        },
      );
      await tester.pumpAndSettle();
      final controller = tester
          .widget<ListView>(find.byType(ListView))
          .controller!;
      expect(
        controller.offset,
        closeTo(controller.position.maxScrollExtent, 1),
      );

      t.requestHandler = (_, params) => {
        'frames': turns(34, 64),
        'hasEarlier': true,
        'oldestTurnId': 't34',
      };
      await svc.hydrateIfNeeded(_sessionId);
      await tester.pumpAndSettle();

      expect(find.text('reply number 63'), findsOneWidget);
      expect(
        controller.offset,
        closeTo(controller.position.maxScrollExtent, 1),
      );

      await _disposeTree(tester);
    });

    testWidgets('a failed load keeps the history on screen', (tester) async {
      await tester.binding.setSurfaceSize(const Size(400, 400));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      await pumpHistory(tester, (params) {
        if (params?['beforeTurnId'] != null) {
          throw RpcException('E_TIMEOUT', 'slow');
        }
        return {
          'frames': turns(10, 30),
          'hasEarlier': true,
          'oldestTurnId': 't10',
        };
      });
      await scrollToTop(tester);

      await tester.tap(loadEarlierButton);
      await tester.pumpAndSettle();

      expect(find.text("Couldn't load earlier messages"), findsOneWidget);
      expect(find.text('Retry'), findsOneWidget);
      expect(find.text('prompt number 10'), findsOneWidget);

      await _disposeTree(tester);
    });
  });

  group('jump to latest pill', () {
    final jumpButton = find.byWidgetPredicate(
      (w) =>
          w is CarbonButton &&
          (w.semanticLabel?.startsWith('Jump to latest') ?? false),
    );
    // The new-messages dot is a brand-filled box drawn beside the button, in
    // the same positioned tile.
    Finder dot(WidgetTester tester) {
      final brand = CarbonTheme.of(
        tester.element(find.byType(ListView)),
      ).colors.backgroundBrand;
      return find.descendant(
        of: find.ancestor(
          of: jumpButton,
          matching: find.byType(PositionedDirectional),
        ),
        matching: find.byWidgetPredicate(
          (w) => w is ColoredBox && w.color == brand,
        ),
      );
    }

    testWidgets('on touch it is a 44pt square at the content edge', (
      tester,
    ) async {
      await tester.binding.setSurfaceSize(const Size(400, 400));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      await _pump(tester, _tallState());
      await tester.pump();

      expect(jumpButton, findsNothing);

      await tester.drag(find.byType(ListView), const Offset(0, 300));
      await tester.pump();

      expect(jumpButton, findsOneWidget);
      expect(tester.getSize(jumpButton), const Size(44, 44));
      expect(
        tester.getBottomRight(jumpButton).dx,
        closeTo(tester.getBottomRight(find.byType(ListView)).dx - 20, 1),
      );
      // Nothing new has arrived, so no dot.
      expect(
        tester.widget<CarbonButton>(jumpButton).semanticLabel,
        'Jump to latest',
      );
      expect(dot(tester), findsNothing);

      await tester.tap(jumpButton);
      await tester.pumpAndSettle();

      expect(jumpButton, findsNothing);
      final listView = tester.widget<ListView>(find.byType(ListView));
      final controller = listView.controller!;
      expect(controller.offset, controller.position.maxScrollExtent);

      await _disposeTree(tester);
    });

    testWidgets('on desktop it keeps the labelled pill', (tester) async {
      await tester.binding.setSurfaceSize(const Size(800, 400));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      await _pump(tester, _tallState());
      await tester.pump();

      expect(find.text('Jump to latest'), findsNothing);

      await tester.drag(find.byType(ListView), const Offset(0, 300));
      await tester.pump();

      expect(find.text('Jump to latest'), findsOneWidget);

      await tester.tap(find.text('Jump to latest'));
      await tester.pumpAndSettle();

      expect(find.text('Jump to latest'), findsNothing);

      await _disposeTree(tester);
    }, variant: const TargetPlatformVariant({TargetPlatform.windows}));

    testWidgets('new rows while scrolled up show the dot', (tester) async {
      await tester.binding.setSurfaceSize(const Size(400, 400));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final states = await _pumpLive(tester);
      await _emit(tester, states, _tallState());
      await tester.drag(find.byType(ListView), const Offset(0, 300));
      await tester.pump();
      expect(jumpButton, findsOneWidget);

      await _emit(tester, states, _tallState(turnCount: 41));

      expect(
        tester.widget<CarbonButton>(jumpButton).semanticLabel,
        'Jump to latest, new messages',
      );
      expect(dot(tester), findsOneWidget);
      expect(
        tester.getSize(dot(tester)),
        const Size.square(CarbonSpacing.spacing03),
      );
      expect(tester.getTopRight(dot(tester)), tester.getTopRight(jumpButton));

      await tester.tap(jumpButton);
      await tester.pumpAndSettle();
      expect(jumpButton, findsNothing);

      await _disposeTree(tester);
    });

    testWidgets('a sideways drag on a wide fence does not summon it', (
      tester,
    ) async {
      await tester.binding.setSurfaceSize(const Size(400, 400));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final wide = 'x' * 300;
      await _pump(
        tester,
        AgentSessionState(
          turns: [
            AgentTurn(
              turnId: 't1',
              stopReason: 'end_turn',
              items: [
                _item('u1', 'message', role: 'user', text: 'question'),
                _item(
                  'm1',
                  'message',
                  role: 'assistant',
                  text:
                      '```\n$wide\n```\n\n${List.filled(8, 'filler line').join('\n\n')}',
                ),
              ],
            ),
          ],
        ),
      );
      await tester.pump();

      // Park the list short of the bottom without a user gesture, so only the
      // fence's own drag can notify.
      final position = tester.widget<ListView>(find.byType(ListView))
          .controller!
          .position;
      position.jumpTo(position.maxScrollExtent - 150);
      await tester.pump();

      final fence = find
          .byWidgetPredicate(
            (w) =>
                w is SingleChildScrollView &&
                w.scrollDirection == Axis.horizontal,
          )
          .first;
      await tester.drag(fence, const Offset(-120, 0));
      await tester.pump();
      await tester.drag(fence, const Offset(120, 0));
      await tester.pumpAndSettle();

      expect(jumpButton, findsNothing);

      await _disposeTree(tester);
    });
  });

  group('transcript side margin', () {
    Finder reply() => find.byType(MarkdownBlock).last;

    // Below the reading width, so the list has no side gutters of its own.
    void narrowPanel(WidgetTester tester) {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(600, 800);
      addTearDown(tester.view.reset);
    }

    testWidgets('on touch a reply starts 20pt in from the list edge', (
      tester,
    ) async {
      narrowPanel(tester);
      await _pump(tester, _settledReplyState());
      await tester.pump();

      expect(
        tester.getTopLeft(reply()).dx -
            tester.getTopLeft(find.byType(ListView)).dx,
        closeTo(20, 1),
      );

      await _disposeTree(tester);
    });

    testWidgets('on desktop a reply starts 16pt in from the list edge', (
      tester,
    ) async {
      narrowPanel(tester);
      await _pump(tester, _settledReplyState());
      await tester.pump();

      expect(
        tester.getTopLeft(reply()).dx -
            tester.getTopLeft(find.byType(ListView)).dx,
        closeTo(16, 1),
      );

      await _disposeTree(tester);
    }, variant: const TargetPlatformVariant({TargetPlatform.windows}));
  });

  group('usage for a turn with no reply', () {
    AgentSessionState toolOnlyTurn() => AgentSessionState(
      turns: [
        AgentTurn(
          turnId: 't1',
          stopReason: 'end_turn',
          items: [_item('c1', 'tool_call')],
        ),
      ],
      usageByTurn: {'t1': const AgentTokenUsage(totalTokens: 1200)},
    );

    testWidgets('is hidden on touch', (tester) async {
      await _pump(tester, toolOnlyTurn());
      await tester.pump();

      expect(find.byType(UsageFooterRow), findsNothing);

      await _disposeTree(tester);
    });

    testWidgets('shows on desktop', (tester) async {
      await _pump(tester, toolOnlyTurn());
      await tester.pump();

      expect(find.byType(UsageFooterRow), findsOneWidget);

      await _disposeTree(tester);
    }, variant: const TargetPlatformVariant({TargetPlatform.windows}));
  });

  group('composer capabilities', () {
    const stateWithCaps = AgentSessionState(capabilities: _capsFixture);

    const stateWithUsage = AgentSessionState(
      capabilities: _capsFixture,
      usage: AgentUsage(
        total: AgentTokenUsage(totalTokens: 6000),
        contextWindow: 1000000,
      ),
    );

    testWidgets(
      'on a desktop the context meter sits between upload and the selectors',
      (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = const Size(1200, 800);
        addTearDown(tester.view.reset);
        await _pumpWithService(tester, stateWithUsage);

        final upload = _attachKey;
        final meter = find.byType(ContextMeter);
        final firstPicker = find.byType(CarbonMenuButton).first;

        expect(
          tester.getBottomRight(upload).dx,
          lessThanOrEqualTo(tester.getTopLeft(meter).dx),
        );
        expect(
          tester.getBottomRight(meter).dx,
          lessThanOrEqualTo(tester.getTopLeft(firstPicker).dx),
        );

        await _disposeTree(tester);
      },
      variant: const TargetPlatformVariant({TargetPlatform.windows}),
    );

    testWidgets(
      'on a phone the context rides in the settings summary, after its label',
      (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = const Size(390, 844);
        addTearDown(tester.view.reset);
        await _pumpWithService(tester, stateWithUsage);

        final meter = find.byType(ContextMeter);
        expect(meter, findsOneWidget);
        expect(
          find.descendant(
            of: find.byType(ComposerSettingsSummary),
            matching: meter,
          ),
          findsOneWidget,
        );
        // The summary's first text is its "model · effort" label.
        final label = find
            .descendant(
              of: find.byType(ComposerSettingsSummary),
              matching: find.byType(Text),
            )
            .first;
        expect(
          tester.getBottomRight(label).dx,
          lessThanOrEqualTo(tester.getTopLeft(meter).dx),
        );
        expect(
          tester.getBottomRight(_attachKey).dx,
          lessThanOrEqualTo(tester.getTopLeft(meter).dx),
        );

        await _disposeTree(tester);
      },
      variant: const TargetPlatformVariant({TargetPlatform.android}),
    );

    testWidgets(
      'on a phone the send key shares the control row height and keeps one '
      'footprint across states',
      (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = const Size(390, 844);
        addTearDown(tester.view.reset);

        final t = await _pumpWithService(tester, stateWithCaps);
        final send = _sendKey;
        final attach = _attachKey;
        // The row holding the attach key, not a Row nested inside the button.
        final controlRow = find
            .ancestor(of: attach, matching: find.byType(Row))
            .first;
        final idleRow = tester.getRect(controlRow);

        // An empty draft has nothing to send, so the quiet composer shows no
        // key at all until there is.
        expect(send, findsNothing);
        expect(tester.getSize(attach).height, _touchMin);
        expect(idleRow.height, _touchMin);

        await _typeIntoComposer(tester, 'hi');
        final typing = tester.getRect(send);
        expect(typing.size, const Size.square(_touchMin));
        expect(typing.center.dy, tester.getCenter(attach).dy);
        // The key arrives without moving the row it joins.
        expect(tester.getRect(controlRow), idleRow);
        expect(typing.right, idleRow.right);

        // A tap near the key's corner still lands on the key.
        await tester.tapAt(typing.topLeft + const Offset(2, 2));
        await tester.pump();
        expect(t.sent.where((m) => m['type'] == 'agent:prompt'), isNotEmpty);

        await _disposeTree(tester);
      },
      variant: const TargetPlatformVariant({TargetPlatform.android}),
    );

    testWidgets(
      'on a tablet the send key is the 44pt touch target too',
      (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = const Size(820, 1180);
        addTearDown(tester.view.reset);

        await _pumpWithService(tester, stateWithCaps);
        await _typeIntoComposer(tester, 'hi');
        expect(tester.getSize(_sendKey), const Size.square(_touchMin));

        await _disposeTree(tester);
      },
      variant: const TargetPlatformVariant({TargetPlatform.android}),
    );

    testWidgets(
      'on a desktop the send key is a compact 32px square and the Enter hint '
      'is present',
      (tester) async {
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = const Size(1200, 800);
        addTearDown(tester.view.reset);

        await _pumpWithService(tester, stateWithCaps);
        expect(tester.getSize(_sendKey), const Size.square(32));
        final hintFade = find.ancestor(
          of: find.text('Enter to send'),
          matching: find.byType(AnimatedOpacity),
        );
        expect(tester.widget<AnimatedOpacity>(hintFade.first).opacity, 0);
        // The hint answers to a focused, non-empty prompt, as New Session's.
        tester
            .widget<RichComposer>(find.byType(RichComposer))
            .focusNode!
            .requestFocus();
        await tester.pump();
        expect(tester.widget<AnimatedOpacity>(hintFade.first).opacity, 0);
        await _typeIntoComposer(tester, 'hi');
        await tester.pump(CarbonMotion.moderate01);
        await tester.pump(CarbonMotion.moderate01);
        expect(tester.widget<AnimatedOpacity>(hintFade.first).opacity, 1);

        await _disposeTree(tester);
      },
      variant: const TargetPlatformVariant({TargetPlatform.windows}),
    );

    testWidgets('on a wide desktop the text keeps to a 680 column and the '
        'scrollbar sits at the panel edge', (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(1200, 800);
      addTearDown(tester.view.reset);

      await _pumpWithService(tester, _tallState());
      await tester.pump();

      final row = tester.getRect(find.byType(MessageRow).last);
      final composer = tester.getRect(find.byType(TranscriptComposer));
      expect((composer.left, composer.right), (260, 940));
      expect((row.left, row.right), (268, 932));

      final list = find.byType(ListView);
      final scrollbar = find.ancestor(
        of: find.descendant(of: list, matching: find.byType(Viewport)),
        matching: find.byType(Scrollbar),
      );
      final bar = tester.getRect(scrollbar.first);
      expect((bar.left, bar.right), (0, 1200));

      final position = tester
          .state<ScrollableState>(
            find.descendant(of: list, matching: find.byType(Scrollable)).first,
          )
          .position;
      final before = position.pixels;
      final mouse = TestPointer(1, PointerDeviceKind.mouse)
        ..hover(const Offset(60, 200));
      await tester.sendEventToBinding(mouse.scroll(const Offset(0, -200)));
      await tester.pump();
      expect(position.pixels, lessThan(before));

      await _disposeTree(tester);
    }, variant: const TargetPlatformVariant({TargetPlatform.windows}));

    testWidgets('typing /re filters the suggestion panel', (tester) async {
      await _pumpWithService(tester, stateWithCaps);
      await _typeIntoComposer(tester, '/re');
      expect(find.text('/review'), findsOneWidget);
      expect(find.text('/compact'), findsNothing);
      await _disposeTree(tester);
    });

    testWidgets('keeps an unsent draft when the chat view remounts', (
      tester,
    ) async {
      final (_, session, svc) = await _serviceFixture();
      final container = ProviderContainer(
        overrides: [
          agentSessionStateProvider.overrideWith(
            (ref, sessionId) => Stream.value(const AgentSessionState()),
          ),
          selectedRegistrationIdProvider.overrideWithValue('p'),
          projectSessionProvider.overrideWith((ref, id) async => session),
          agentSessionServiceProvider.overrideWithValue(svc),
        ],
      );
      addTearDown(container.dispose);
      await container.read(projectSessionProvider('p').future);

      Widget view() => UncontrolledProviderScope(
        container: container,
        child: const MaterialApp(
          home: Scaffold(body: AgentTranscriptView(sessionId: _sessionId)),
        ),
      );

      await tester.pumpWidget(view());
      await tester.pump();
      await _typeIntoComposer(tester, 'keep this draft');

      await _disposeTree(tester);
      await tester.pump();
      await tester.pumpWidget(view());
      await tester.pump();

      final composer = tester.widget<RichComposer>(find.byType(RichComposer));
      expect(
        composer.controller.fleather.document.toPlainText(),
        'keep this draft\n',
      );
    });

    testWidgets('tapping a suggestion completes the token', (tester) async {
      await _pumpWithService(tester, stateWithCaps);
      await _typeIntoComposer(tester, '/re');
      await tester.tap(find.text('/review'));
      await tester.pump();
      expect(find.byType(SlashSuggestions), findsOneWidget);
      // Fleather renders line content via bare RichText (not Text/EditableText),
      // so find.text can't see it — read the completed token off the document
      // instead, matching composer_controller_test's convention.
      final composer = tester.widget<RichComposer>(find.byType(RichComposer));
      expect(composer.controller.fleather.document.toPlainText(), '/review \n');
      await _disposeTree(tester);
    });

    testWidgets('submitting /review args sends commandId + stripped text', (
      tester,
    ) async {
      final t = await _pumpWithService(tester, stateWithCaps);
      await _typeIntoComposer(tester, '/review src/');
      await tester.tap(_sendKey);
      await tester.pump();
      final prompt = t.sent.lastWhere((m) => m['type'] == 'agent:prompt');
      expect(prompt['commandId'], 'cmd:review');
      expect(prompt['text'], 'src/');
      expect(
        tester
            .widget<RichComposer>(find.byType(RichComposer))
            .controller
            .isEmpty,
        isTrue,
      );
      await _disposeTree(tester);
    });

    testWidgets('unknown /token submits verbatim without commandId', (
      tester,
    ) async {
      final t = await _pumpWithService(tester, stateWithCaps);
      await _typeIntoComposer(tester, '/nonesuch hi');
      await tester.tap(_sendKey);
      await tester.pump();
      final prompt = t.sent.lastWhere((m) => m['type'] == 'agent:prompt');
      expect(prompt.containsKey('commandId'), isFalse);
      expect(prompt['text'], '/nonesuch hi');
      await _disposeTree(tester);
    });

    // Desktop density: the model picker is its own named menu trigger. The
    // phone's combined settings menu is covered by composer_selectors_test.
    testWidgets(
      'model picker opens a menu and picking sends set-config',
      (tester) async {
        final t = await _pumpWithService(tester, stateWithCaps);
        expect(find.byType(ComposerSelectors), findsOneWidget);
        await tester.tap(find.text('GPT-5.2'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('GPT-5.2 Mini'));
        await tester.pumpAndSettle();
        final msg = t.sent.lastWhere((m) => m['type'] == 'agent:set-config');
        expect(msg['key'], 'model');
        expect(msg['value'], 'gpt-5.2-mini');
        await _disposeTree(tester);
      },
      variant: const TargetPlatformVariant({TargetPlatform.windows}),
    );
  });

  group('file mentions', () {
    // Matching and ranking both moved bridge-side (`file:find`, driven by
    // FileService.find — see file_mention_suggestions.dart's [FileMention]
    // doc). These tests drive the round trip over the fake transport instead
    // of a synced tree fixture: find the outbound `file:find`, answer it with
    // `file:find-result`, then pump for the reply to land.

    Map<String, dynamic> entry(String path, {bool isDir = false}) =>
        {'path': path, 'isDir': isDir};

    String lastFindRequestId(FakeAgentTransport t) =>
        (t.sent.lastWhere((m) => m['type'] == 'file:find')['requestId']
            as String);

    // Landing the reply crosses a real async gap FileService's own dispose
    // tests settle with `Future.delayed(Duration.zero)`: the debounced find()
    // completer resolves through PendingReply.complete's `.then()` before
    // _maybeFindMentions's `await fileService.find(...)` resumes and calls
    // setState — two microtask hops after the emit, not one. A single
    // `tester.pump()` schedules and runs a frame but doesn't itself wait out
    // that chain, so the first pump can land before setState fires and the
    // rebuild it triggers needs a second pump to be observed.
    Future<void> answerFind(
      WidgetTester tester,
      FakeAgentTransport t,
      String requestId,
      List<Map<String, dynamic>> entries,
    ) async {
      t.emit('file:find-result', {
        'projectId': 'p',
        'requestId': requestId,
        'entries': entries,
        'engine': 'ripgrep',
      });
      await tester.pump();
      await tester.pump();
    }

    String composerText(WidgetTester tester) => tester
        .widget<RichComposer>(find.byType(RichComposer))
        .controller
        .fleather
        .document
        .toPlainText();

    testWidgets('typing @ opens a panel from the bridge-ranked results', (
      tester,
    ) async {
      final t = await _pumpWithService(tester, const AgentSessionState());
      // _typeIntoComposer settles past FileService.findDebounce (250ms), so
      // the debounced `file:find` has already been sent by the time it
      // returns.
      await _typeIntoComposer(tester, '@');
      expect(find.byType(FileMentionSuggestions), findsOneWidget);
      // Searching…, before the bridge has answered.
      expect(find.text('Searching…'), findsOneWidget);

      await answerFind(tester, t, lastFindRequestId(t), [
        entry('README.md'),
        entry('lib/main.dart'),
        entry('lib', isDir: true),
      ]);

      expect(find.text('README.md'), findsOneWidget);
      expect(find.text('lib/main.dart'), findsOneWidget);
      expect(find.text('lib/'), findsOneWidget); // dir marker
      await _disposeTree(tester);
    });

    testWidgets('an empty answer says so, not "no panel"', (tester) async {
      final t = await _pumpWithService(tester, const AgentSessionState());
      await _typeIntoComposer(tester, '@zzz-nope');
      await answerFind(tester, t, lastFindRequestId(t), const []);

      expect(find.byType(FileMentionSuggestions), findsOneWidget);
      expect(find.text('No matching files'), findsOneWidget);
    });

    testWidgets('typing @ut sends the query verbatim to file:find', (
      tester,
    ) async {
      final t = await _pumpWithService(tester, const AgentSessionState());
      await _typeIntoComposer(tester, '@ut');
      final sent = t.sent.lastWhere((m) => m['type'] == 'file:find');
      expect(sent['query'], 'ut');
      // Mentions hand a path to the agent, so ignored files are noise —
      // unlike the tree's own browse default.
      expect(sent['includeIgnored'], isFalse);

      await answerFind(tester, t, sent['requestId'] as String, [
        entry('lib/src/util.dart'),
      ]);
      expect(find.text('lib/src/util.dart'), findsOneWidget);
      expect(find.text('README.md'), findsNothing);
      await _disposeTree(tester);
    });

    testWidgets('tapping a file row inserts the mention', (tester) async {
      final t = await _pumpWithService(tester, const AgentSessionState());
      await _typeIntoComposer(tester, '@ma');
      await answerFind(tester, t, lastFindRequestId(t), [
        entry('lib/main.dart'),
      ]);

      await tester.tap(find.text('lib/main.dart'));
      await tester.pump();
      expect(composerText(tester), '@lib/main.dart \n');
      expect(find.text('lib/main.dart'), findsNothing); // panel closed
      await _disposeTree(tester);
    });

    testWidgets('tapping a dir row inserts a trailing-slash mention', (
      tester,
    ) async {
      final t = await _pumpWithService(tester, const AgentSessionState());
      await _typeIntoComposer(tester, '@li');
      await answerFind(tester, t, lastFindRequestId(t), [
        entry('lib', isDir: true),
      ]);

      await tester.tap(find.text('lib/'));
      await tester.pump();
      expect(composerText(tester), '@lib/ \n');
      await _disposeTree(tester);
    });

    testWidgets('arrow down + enter accepts the second entry; Esc closes '
        'and an edit reopens', (tester) async {
      final t = await _pumpWithService(tester, const AgentSessionState());
      await _typeIntoComposer(tester, '@');
      await answerFind(tester, t, lastFindRequestId(t), [
        entry('README.md'),
        entry('lib/main.dart'),
      ]);

      // Key events route through the composer FocusNode's onKeyEvent — it
      // must actually hold focus for sendKeyEvent to reach it.
      final composer = tester.widget<RichComposer>(find.byType(RichComposer));
      composer.focusNode!.requestFocus();
      await tester.pump();

      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump();
      expect(composerText(tester), '@lib/main.dart \n');

      // Reopen on the completed mention's tail? No token (space closed it) —
      // type a fresh @. Accepting cleared the issued-query watermark (see
      // _maybeFindMentions), so this fires its own file:find even though the
      // query text ('') is the same as the very first one.
      composer.controller.fleather.replaceText(
        '@lib/main.dart '.length,
        0,
        '@',
        selection: TextSelection.collapsed(offset: '@lib/main.dart @'.length),
      );
      await tester.pump(FileService.findDebounce);
      await answerFind(tester, t, lastFindRequestId(t), [entry('README.md')]);
      expect(find.text('README.md'), findsOneWidget);

      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pump();
      expect(find.text('README.md'), findsNothing);

      composer.controller.fleather.replaceText(
        '@lib/main.dart @'.length,
        0,
        'r',
        selection: TextSelection.collapsed(offset: '@lib/main.dart @r'.length),
      );
      await tester.pump(FileService.findDebounce);
      await answerFind(tester, t, lastFindRequestId(t), [entry('README.md')]);
      expect(find.text('README.md'), findsOneWidget);
      await _disposeTree(tester);
    });

    testWidgets('@ after a slash command shows mentions, not slash rows', (
      tester,
    ) async {
      final t = await _pumpWithService(
        tester,
        const AgentSessionState(capabilities: _capsFixture),
      );
      await _typeIntoComposer(tester, '/review @ut');
      await answerFind(tester, t, lastFindRequestId(t), [
        entry('lib/src/util.dart'),
      ]);
      expect(find.text('lib/src/util.dart'), findsOneWidget);
      expect(find.text('/review'), findsNothing);
      await _disposeTree(tester);
    });

    testWidgets('email-like a@b shows no panel and sends no find', (
      tester,
    ) async {
      final t = await _pumpWithService(tester, const AgentSessionState());
      await _typeIntoComposer(tester, 'a@b');
      // The widget itself always mounts (visible: mentionVisible gates its
      // OWN content, not whether it's in the tree) — assert on content
      // instead of the type.
      expect(find.text('Searching…'), findsNothing);
      expect(find.text('No matching files'), findsNothing);
      expect(t.sent.where((m) => m['type'] == 'file:find'), isEmpty);
      await _disposeTree(tester);
    });
  });

  group('composer edits leave the rows alone', () {
    testWidgets(
      'typing or moving the caret in the composer rebuilds neither the list nor its markdown',
      (tester) async {
        await _pump(tester, _settledReplyState());
        await tester.pump();

        // The view builds the ListView, so an identical one proves a keystroke
        // never rebuilt the view; the row memo would hide that from the rows.
        final listBefore = tester.widget<ListView>(find.byType(ListView));
        final blockBefore = tester.widget<MarkdownBlock>(
          find.byType(MarkdownBlock),
        );

        await _typeIntoComposer(tester, 'hello');
        tester
            .widget<RichComposer>(find.byType(RichComposer))
            .controller
            .fleather
            .updateSelection(const TextSelection.collapsed(offset: 2));
        await tester.pump();

        expect(
          identical(tester.widget<ListView>(find.byType(ListView)), listBefore),
          isTrue,
        );
        expect(
          identical(
            tester.widget<MarkdownBlock>(find.byType(MarkdownBlock)),
            blockBefore,
          ),
          isTrue,
        );

        await _disposeTree(tester);
      },
    );

    testWidgets(
      'an unchanged row keeps its widget while another row of the same turn streams',
      (tester) async {
        final states = await _pumpLive(tester);
        final first = _item('a1', 'message', role: 'assistant', text: 'first');
        AgentSessionState open(String partial) => AgentSessionState(
          turns: [
            AgentTurn(
              turnId: 't1',
              items: [
                first,
                _item('a2', 'message', role: 'assistant', text: partial),
              ],
            ),
          ],
        );
        MessageRow firstRow() => tester.widget<MessageRow>(
          find.descendant(
            of: find.byKey(const ValueKey('msg:a1')),
            matching: find.byType(MessageRow),
          ),
        );

        await _emit(tester, states, open('one'));
        final firstBefore = firstRow();
        await _emit(tester, states, open('one two'));

        expect(identical(firstRow(), firstBefore), isTrue);
        expect(
          find.textContaining('one two', findRichText: true),
          findsOneWidget,
        );

        await _disposeTree(tester);
      },
    );

    testWidgets(
      'a draft growing while following just short of the bottom repins without a layout error',
      (tester) async {
        await tester.binding.setSurfaceSize(const Size(400, 600));
        addTearDown(() => tester.binding.setSurfaceSize(null));
        await _pump(tester, _tallState());
        await tester.pump();
        await tester.pumpAndSettle();

        final controller = tester
            .widget<ListView>(find.byType(ListView))
            .controller!;
        // A programmatic move is not a user scroll, so following stays armed.
        controller.jumpTo(controller.position.maxScrollExtent - 20);
        await tester.pump();
        final viewportBefore = controller.position.viewportDimension;

        await _typeIntoComposer(tester, 'one\ntwo\nthree\nfour');

        expect(controller.position.viewportDimension, lessThan(viewportBefore));
        expect(tester.takeException(), isNull);
        expect(controller.offset, controller.position.maxScrollExtent);

        await _disposeTree(tester);
      },
    );

    testWidgets('a theme switch restyles transcript rows', (tester) async {
      var scheme = CarbonThemeScheme.gray100;
      late StateSetter setTheme;
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            agentSessionStateProvider.overrideWith(
              (ref, id) => Stream.value(_settledReplyState()),
            ),
          ],
          child: StatefulBuilder(
            builder: (context, setState) {
              setTheme = setState;
              return MaterialApp(
                theme: buildAbTheme(scheme: scheme),
                themeAnimationDuration: Duration.zero,
                home: const Scaffold(
                  body: AgentTranscriptView(sessionId: _sessionId),
                ),
              );
            },
          ),
        ),
      );
      await tester.pump();

      final carbonDark = CarbonThemeData.forBrightness(Brightness.dark);
      final carbonLight = CarbonThemeData.forBrightness(Brightness.light);
      expect(carbonDark.colors.textPrimary, isNot(carbonLight.colors.textPrimary));
      expect(
        tester.widget<Text>(find.text('question')).style!.color,
        carbonDark.colors.textPrimary,
      );

      setTheme(() => scheme = CarbonThemeScheme.white);
      await tester.pump();
      await tester.pump();

      expect(
        tester.widget<Text>(find.text('question')).style!.color,
        carbonLight.colors.textPrimary,
      );
      expect(
        tester
            .widget<MarkdownBlock>(find.byType(MarkdownBlock))
            .config!
            .p
            .textStyle
            .color,
        carbonLight.colors.textPrimary,
      );

      await _disposeTree(tester);
    });

    testWidgets(
      'persists a live capabilities catalog once per distinct catalog and cache key, not per keystroke',
      (tester) async {
        final states = StreamController<AgentSessionState>.broadcast();
        addTearDown(states.close);
        var tool = 'codex';
        final cache = _CountingCatalogCache();
        final container = ProviderContainer(
          overrides: [
            agentSessionStateProvider.overrideWith((ref, id) => states.stream),
            capabilityCatalogCacheProvider.overrideWithValue(cache),
            freshSessionsStateProvider.overrideWith(
              (ref) => SessionsState(
                projectId: 'p',
                sessions: [
                  SessionEntry(
                    id: _sessionId,
                    name: 'Chat',
                    createdAt: 0,
                    lastUsedAt: 0,
                    archived: false,
                    running: true,
                    mode: 'chat',
                    tool: tool,
                  ),
                ],
              ),
            ),
          ],
        );
        addTearDown(container.dispose);
        await tester.pumpWidget(
          UncontrolledProviderScope(
            container: container,
            child: const MaterialApp(
              home: Scaffold(body: AgentTranscriptView(sessionId: _sessionId)),
            ),
          ),
        );

        AgentSessionState caps({
          List<AgentCapabilityModel> extraModels = const [],
          String currentModelId = 'gpt-5.2-mini',
        }) => AgentSessionState(
          capabilities: AgentCapabilities(
            sessionId: _sessionId,
            commands: _capsFixture.commands,
            models: [..._capsFixture.models, ...extraModels],
            currentModelId: currentModelId,
          ),
        );

        await _emit(
          tester,
          states,
          const AgentSessionState(capabilities: _capsFixture),
        );
        expect(cache.writes, 1);

        await _typeIntoComposer(tester, 'abc');
        expect(cache.writes, 1);

        // A new object with the same catalog and the same selection.
        await _emit(tester, states, caps(currentModelId: 'gpt-5.2'));
        expect(cache.writes, 1);

        // A new current model is the next New Session's starting pick.
        await _emit(tester, states, caps());
        expect(cache.writes, 2);

        await _emit(
          tester,
          states,
          caps(
            extraModels: const [
              AgentCapabilityModel(id: 'gpt-5.3', name: 'GPT-5.3'),
            ],
          ),
        );
        expect(cache.writes, 3);

        tool = 'claude';
        container.invalidate(freshSessionsStateProvider);
        await tester.pump();
        await tester.pump();
        expect(cache.writes, 4);

        await _disposeTree(tester);
      },
    );

    testWidgets(
      'a turn the user unfolded stays unfolded while the transcript streams',
      (tester) async {
        final states = await _pumpLive(tester);
        final s1 = _twoTurnState();
        await _emit(tester, states, s1);
        expect(find.byType(ToolCallCard), findsOneWidget);

        await tester.tap(find.byType(TurnFoldRow));
        await tester.pump();
        expect(find.byType(ToolCallCard), findsNWidgets(2));

        await _emit(
          tester,
          states,
          AgentSessionState(
            turns: [
              s1.turns[0],
              AgentTurn(
                turnId: 't2',
                items: [
                  ...s1.turns[1].items,
                  _item('m2', 'message', role: 'assistant', text: 'streaming'),
                ],
                startedAt: s1.turns[1].startedAt,
              ),
            ],
          ),
        );

        expect(
          find.textContaining('streaming', findRichText: true),
          findsOneWidget,
        );
        expect(find.byType(ToolCallCard), findsNWidgets(2));

        await _disposeTree(tester);
      },
    );
  });

  // The whole chat surface, every part open at once: nothing under the view
  // may be an Ab widget, on either density.
  group('Carbon surface', () {
    final everything = AgentSessionState(
      turns: [
        ..._twoTurnState().turns.take(1),
        AgentTurn(
          turnId: 't2',
          items: [
            _item('u2', 'message', role: 'user', text: 'now this'),
            _item('r2', 'reasoning', text: 'Thinking it through'),
            _item('p2', 'plan'),
            AgentItem(
              itemId: 'c2',
              kind: 'tool_call',
              title: 'grep',
              status: 'running',
            ),
            _item('m2', 'message', role: 'assistant', text: 'Some `code`'),
          ],
          startedAt: DateTime(2026, 1, 1, 0, 2, 0),
        ),
      ],
      pendingPermissions: const [
        AgentPermissionRequest(
          sessionId: _sessionId,
          permissionId: 'perm-1',
          title: 'Run flutter test?',
          options: [
            PermissionOption(optionId: 'ok', label: 'Allow', kind: 'allow_once'),
            PermissionOption(optionId: 'no', label: 'Reject', kind: 'reject'),
          ],
        ),
      ],
      pendingQuestions: const [
        AgentQuestion(
          sessionId: _sessionId,
          questionId: 'q-1',
          kind: 'text',
          prompt: 'Which branch?',
        ),
      ],
      backgroundTasks: const AgentBackgroundTasks(
        sessionId: _sessionId,
        tasks: [
          AgentBackgroundTask(
            taskId: 'bg-1',
            kind: 'shell',
            title: 'npm run dev',
            status: 'running',
          ),
        ],
      ),
      updateAvailable: const AgentUpdateAvailable(
        tool: 'codex',
        installed: '1.0.0',
        latest: '1.2.0',
      ),
      capabilities: _capsFixture,
      usage: const AgentUsage(
        total: AgentTokenUsage(totalTokens: 6000),
        contextWindow: 1000000,
      ),
    );

    testWidgets(
      'holds no Ab widget',
      (tester) async {
        final phone = defaultTargetPlatform == TargetPlatform.android;
        tester.view.devicePixelRatio = 1;
        tester.view.physicalSize = phone
            ? const Size(390, 844)
            : const Size(1280, 800);
        addTearDown(tester.view.reset);

        await _pumpWithService(tester, everything);
        await _typeIntoComposer(tester, '/');
        await tester.pump(const Duration(milliseconds: 300));
        expect(find.byType(SlashSuggestions), findsOneWidget);
        // Every part is really on screen, or an empty result proves nothing.
        expect(find.byType(PendingPromptPanel), findsOneWidget);
        expect(find.byType(ContextMeter), findsOneWidget);
        expect(find.byType(ComposerSelectors), findsOneWidget);
        expect(find.textContaining('background task'), findsOneWidget);
        expect(find.textContaining('1.2.0'), findsWidgets);
        expect(find.byType(ToolCallCard), findsWidgets);

        expect(
          // From the view rather than its scope, so a part built outside the
          // scope is caught too; the scope itself is the one Ab widget allowed.
          abWidgetsInScope(
            tester,
            scope: find.byType(AgentTranscriptView),
            allow: const {'AbCarbonScope', 'AbAgentMark'},
          ),
          isEmpty,
        );
        await _disposeTree(tester);
      },
      variant: const TargetPlatformVariant({
        TargetPlatform.windows,
        TargetPlatform.android,
      }),
    );
  });
}

AgentSessionState _settledReplyState() => AgentSessionState(
  turns: [
    AgentTurn(
      turnId: 't1',
      stopReason: 'end_turn',
      items: [
        _item('u1', 'message', role: 'user', text: 'question'),
        _item('m1', 'message', role: 'assistant', text: 'reply with **bold**'),
      ],
    ),
  ],
);

class _CountingCatalogCache implements CapabilityCatalogCache {
  int writes = 0;

  @override
  Future<void> write(String key, CapabilityCatalog catalog) async => writes++;

  @override
  Future<CapabilityCatalog?> read(String key) async => null;

  @override
  Future<void> clear(String key) async {}
}
