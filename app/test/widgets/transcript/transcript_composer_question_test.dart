// The chat composer while the agent waits on a question: a grouped card hides
// it without losing the draft, anything else leaves it as it was.
import 'package:antgrid/project/project_session.dart';
import 'package:antgrid/project/project_session_registry.dart';
import 'package:antgrid/providers/agent_transport.dart';
import 'package:antgrid/providers/providers.dart';
import 'package:antgrid/services/agent_session_service.dart';
import 'package:antgrid/storage/cached_sessions_store.dart';
import 'package:antgrid/widgets/agent_transcript_view.dart';
import 'package:antgrid/widgets/transcript/composer/rich_composer.dart';
import 'package:antgrid/widgets/transcript/question_group_form.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../helpers/fake_agent_transport.dart';
import '../../helpers/prefs_test_mock.dart';
import '../../helpers/toast_host.dart';

const _sid = 'sess-1';
const _desktop = TargetPlatformVariant(<TargetPlatform>{TargetPlatform.macOS});

Map<String, dynamic> _question({required bool reply}) => {
  'sessionId': _sid,
  'questionId': 'q1',
  'kind': 'single_select',
  'prompt': 'Which?',
  'options': [
    {'id': '0', 'label': 'A'},
    {'id': '1', 'label': 'B'},
  ],
  if (reply) 'group': {'id': 'g1', 'index': 0, 'count': 1, 'reply': true},
};

Future<FakeAgentTransport> _pump(
  WidgetTester tester, {
  required bool running,
  required bool reply,
  bool question = true,
}) async {
  final transport = FakeAgentTransport();
  final cache = await CachedSessionsStore.open();
  final session = ProjectSession(
    projectId: 'p',
    transport: transport,
    mode: ProjectSessionMode.local,
    cachedSessionsStore: cache,
    onClose: () async => await transport.dispose(),
  );
  final service = AgentSessionService.fromSession(session);
  if (running) {
    transport.emit('agent:turn-start', {'sessionId': _sid, 'turnId': 't1'});
  }
  if (question) transport.emit('agent:question', _question(reply: reply));
  await tester.runAsync(() => Future<void>.delayed(Duration.zero));
  final container = ProviderContainer(
    overrides: [
      agentSessionStateProvider.overrideWith(
        (ref, sessionId) async* {
          yield service.stateFor(sessionId);
          yield* service.stateStreamFor(sessionId);
        },
      ),
      selectedRegistrationIdProvider.overrideWithValue('p'),
      projectSessionProvider.overrideWith((ref, id) async => session),
      agentSessionServiceProvider.overrideWithValue(service),
    ],
  );
  addTearDown(container.dispose);
  await container.read(projectSessionProvider('p').future);
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        builder: appToastHostBuilder,
        home: const Scaffold(body: AgentTranscriptView(sessionId: _sid)),
      ),
    ),
  );
  await tester.pump();
  await tester.pump();
  return transport;
}

Finder get _composer => find.byType(RichComposer);

Future<void> _settle(WidgetTester tester) async {
  await tester.runAsync(() => Future<void>.delayed(Duration.zero));
  await tester.pump();
  await tester.pump();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(useInMemoryPrefs);

  testWidgets('a grouped card hides the composer and its draft survives the '
      'card', (tester) async {
    final transport = await _pump(
      tester,
      running: true,
      reply: true,
      question: false,
    );
    final controller = tester
        .widget<RichComposer>(_composer)
        .controller;
    controller.fleather.replaceText(
      0,
      0,
      'half-typed',
      selection: const TextSelection.collapsed(offset: 10),
    );
    await tester.tap(_composer);
    await tester.pump();
    bool composerFocused() {
      final ctx = FocusManager.instance.primaryFocus?.context;
      return ctx != null &&
          ctx.findAncestorWidgetOfExactType<RichComposer>() != null;
    }

    expect(composerFocused(), isTrue);

    transport.emit('agent:question', _question(reply: true));
    await _settle(tester);
    expect(_composer, findsNothing);
    expect(composerFocused(), isFalse);
    expect(find.text('Which?'), findsOneWidget);

    transport.emit('agent:request-retracted', {
      'sessionId': _sid,
      'questionId': 'q1',
    });
    await _settle(tester);
    expect(_composer, findsOneWidget);
    expect(
      tester.widget<RichComposer>(_composer).controller.fleather.document
          .toPlainText()
          .trim(),
      'half-typed',
    );
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 30));
  }, variant: _desktop);

  testWidgets('an ungrouped question leaves the composer visible',
      (tester) async {
    await _pump(tester, running: true, reply: false);
    expect(_composer, findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 30));
  }, variant: _desktop);

  testWidgets('the grouped card carries Stop, which cancels the turn',
      (tester) async {
    final transport = await _pump(tester, running: true, reply: true);
    await tester.tap(
      find.descendant(
        of: find.byType(QuestionGroupForm),
        matching: find.text('Stop'),
      ),
    );
    await tester.pump();
    expect(
      transport.sent.where((m) => m['type'] == 'agent:cancel'),
      hasLength(1),
    );
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 30));
  }, variant: _desktop);
}
