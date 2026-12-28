// The generic extension points of the transcript: rows a feature registers,
// the chrome it adds around the list, and the revert switch. Nothing here
// names a feature; the fixtures are made up.
import 'dart:async';

import 'package:antgrid/models/agent_event.dart';
import 'package:antgrid/project/project_session.dart';
import 'package:antgrid/project/project_session_registry.dart';
import 'package:antgrid/providers/agent_transport.dart';
import 'package:antgrid/providers/providers.dart';
import 'package:antgrid/services/agent_session_service.dart';
import 'package:antgrid/storage/cached_sessions_store.dart';
import 'package:antgrid/widgets/agent_transcript_view.dart';
import 'package:antgrid/widgets/transcript/transcript_composer.dart';
import 'package:antgrid/widgets/transcript/transcript_rows.dart';
import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../helpers/fake_agent_transport.dart';
import '../../helpers/prefs_test_mock.dart';

const _sessionId = 'sess-1';

AgentItem _item(String id, String role, String text) =>
    AgentItem(itemId: id, kind: 'message', role: role, text: text);

AgentSessionState _state(
  int turns, {
  bool canRevert = true,
}) => AgentSessionState(
  capabilities: AgentCapabilities(sessionId: _sessionId, canRevert: canRevert),
  turns: [
    for (var i = 0; i < turns; i++)
      AgentTurn(
        turnId: 't$i',
        items: [
          _item('u$i', 'user', 'prompt $i'),
          _item('m$i', 'assistant', 'reply $i'),
        ],
        stopReason: 'end_turn',
        startedAt: DateTime(2026, 1, 1, 0, i),
        endedAt: DateTime(2026, 1, 1, 0, i, 30),
      ),
  ],
);

final _revert = find.byWidgetPredicate(
  (w) => w is CarbonButton && w.semanticLabel == 'Revert conversation',
);

Future<StreamController<AgentSessionState>> _pump(
  WidgetTester tester,
  AgentSessionState initial,
) async {
  final transport = FakeAgentTransport();
  final cache = await CachedSessionsStore.open();
  final session = ProjectSession(
    projectId: 'p',
    transport: transport,
    mode: ProjectSessionMode.local,
    cachedSessionsStore: cache,
    onClose: () async => await transport.dispose(),
  );
  final states = StreamController<AgentSessionState>.broadcast();
  addTearDown(states.close);
  final container = ProviderContainer(
    overrides: [
      agentSessionStateProvider.overrideWith((ref, id) async* {
        yield initial;
        yield* states.stream;
      }),
      selectedRegistrationIdProvider.overrideWithValue('p'),
      projectSessionProvider.overrideWith((ref, id) async => session),
      agentSessionServiceProvider.overrideWithValue(
        AgentSessionService.fromSession(session),
      ),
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
  return states;
}

Future<void> _unmount(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox());
  await tester.pump(const Duration(milliseconds: 600));
}

void main() {
  setUp(() {
    useInMemoryPrefs();
    debugResetTranscriptExtensions();
  });
  tearDown(debugResetTranscriptExtensions);

  testWidgets('an extension row renders through its registered builder', (
    tester,
  ) async {
    registerTranscriptRowBuilder(
      'demo',
      (context, sessionId, payload) => Text('demo $sessionId $payload'),
    );
    registerTranscriptExtras(
      (ref, context, id) => TranscriptSessionExtras(
        rows: (base) => [
          ...base,
          const TranscriptRow.extension('demo', 'hello', key: 'a'),
        ],
      ),
    );
    await _pump(tester, _state(1));
    expect(find.text('demo sess-1 hello'), findsOneWidget);
    await _unmount(tester);
  });

  testWidgets('an unregistered kind renders nothing', (tester) async {
    registerTranscriptExtras(
      (ref, context, id) => TranscriptSessionExtras(
        rows: (base) => [
          ...base,
          const TranscriptRow.extension('ghost', 'hello', key: 'a'),
        ],
      ),
    );
    await _pump(tester, _state(1));
    expect(find.text('reply 0'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await _unmount(tester);
  });

  testWidgets('extras place top above the list, beforeComposer above the '
      'strips and replace the composer', (tester) async {
    registerTranscriptExtras(
      (ref, context, id) => const TranscriptSessionExtras(
        top: Text('top chrome'),
        beforeComposer: Text('before composer'),
        composer: Text('custom composer'),
      ),
    );
    await _pump(tester, _state(1));
    final top = tester.getTopLeft(find.text('top chrome')).dy;
    final list = tester.getTopLeft(find.text('prompt 0')).dy;
    final before = tester.getTopLeft(find.text('before composer')).dy;
    final composer = tester.getTopLeft(find.text('custom composer')).dy;
    expect(top, lessThan(list));
    expect(list, lessThan(before));
    expect(before, lessThan(composer));
    expect(find.byType(TranscriptComposer), findsNothing);
    await _unmount(tester);
  });

  testWidgets('revert is offered only by an agent that supports it', (
    tester,
  ) async {
    final states = await _pump(tester, _state(1, canRevert: false));
    expect(_revert, findsNothing);
    states.add(_state(1));
    await tester.pump();
    await tester.pump();
    expect(_revert, findsOneWidget);
    await _unmount(tester);
  });

  testWidgets('allowRevert false removes revert from user rows, including '
      'memoised ones', (tester) async {
    var allow = true;
    registerTranscriptExtras(
      (ref, context, id) => TranscriptSessionExtras(allowRevert: allow),
    );
    final states = await _pump(tester, _state(1));
    expect(_revert, findsOneWidget);

    allow = false;
    states.add(_state(2));
    await tester.pump();
    await tester.pump();
    expect(_revert, findsNothing);
    expect(find.text('prompt 1'), findsOneWidget);
    await _unmount(tester);
  });

  testWidgets('showPermissionPrompts false hides the permission panel, not '
      'the questions', (tester) async {
    AgentSessionState withPrompts(int turns) => AgentSessionState(
      turns: _state(turns).turns,
      pendingPermissions: const [
        AgentPermissionRequest(
          sessionId: _sessionId,
          permissionId: 'perm-1',
          title: 'Run the build?',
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
    );
    var show = true;
    final bases = <List<TranscriptRow>>[];
    registerTranscriptExtras(
      (ref, context, id) => TranscriptSessionExtras(
        showPermissionPrompts: show,
        rows: (base) {
          bases.add(base);
          return base;
        },
      ),
    );
    final states = await _pump(tester, withPrompts(1));
    expect(find.text('Run the build?'), findsOneWidget);
    expect(find.text('Waiting for your approval'), findsOneWidget);
    expect(find.text('Waiting for your answer', skipOffstage: false), findsOneWidget);

    show = false;
    states.add(withPrompts(2));
    await tester.pump();
    await tester.pump();
    expect(find.text('Run the build?'), findsNothing);
    expect(find.text('Waiting for your approval', skipOffstage: false), findsNothing);
    expect(find.text('Which branch?'), findsOneWidget);
    expect(find.text('Waiting for your answer', skipOffstage: false), findsOneWidget);

    // A rebuild with the same rows hands the extras the identical list.
    final seen = bases.length;
    await tester.pump();
    tester.element(find.byType(AgentTranscriptView)).markNeedsBuild();
    await tester.pump();
    expect(bases.length, greaterThan(seen));
    expect(identical(bases[seen - 1], bases.last), isTrue);
    await _unmount(tester);
  });

  testWidgets('a session with no extras renders unchanged', (tester) async {
    await _pump(tester, _state(1));
    final plain = find.byType(Widget).evaluate().length;
    expect(find.byType(TranscriptComposer), findsOneWidget);
    await _unmount(tester);

    registerTranscriptExtras((ref, context, id) => null);
    registerTranscriptRowBuilder('demo', (c, s, p) => const Text('unused'));
    await _pump(tester, _state(1));
    expect(find.byType(TranscriptComposer), findsOneWidget);
    expect(find.text('unused'), findsNothing);
    expect(find.byType(Widget).evaluate().length, plain);
    await _unmount(tester);
  });

  testWidgets('extension rows keep their place when the transcript streams', (
    tester,
  ) async {
    final seen = <int>[];
    registerTranscriptRowBuilder(
      'demo',
      (context, sessionId, payload) => Text('ext $payload'),
    );
    registerTranscriptExtras(
      (ref, context, id) => TranscriptSessionExtras(
        rows: (base) {
          seen.add(base.length);
          return [...base, const TranscriptRow.extension('demo', 1, key: 'k')];
        },
      ),
    );
    final states = await _pump(tester, _state(1));
    states.add(_state(2));
    await tester.pump();
    await tester.pump();
    expect(seen.last, greaterThan(seen.first));
    final ext = tester.getTopLeft(find.text('ext 1')).dy;
    expect(ext, greaterThan(tester.getTopLeft(find.text('reply 1')).dy));
    expect(find.text('ext 1'), findsOneWidget);
    await _unmount(tester);
  });
}
