// A composer override swaps the chrome and the send path of the transcript
// composer for one session. The override here is a made-up recorder.
import 'package:antgrid/models/agent_event.dart';
import 'package:antgrid/project/project_session.dart';
import 'package:antgrid/project/project_session_registry.dart';
import 'package:antgrid/providers/agent_transport.dart';
import 'package:antgrid/providers/providers.dart';
import 'package:antgrid/services/agent_session_service.dart';
import 'package:antgrid/storage/cached_sessions_store.dart';
import 'package:antgrid/widgets/agent_transcript_view.dart';
import 'package:antgrid/widgets/composer/carbon_prompt_parts.dart';
import 'package:antgrid/widgets/transcript/composer/rich_composer.dart';
import 'package:antgrid/widgets/transcript/composer_override.dart';
import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../helpers/fake_agent_transport.dart';
import '../../helpers/prefs_test_mock.dart';

const _sessionId = 'sess-1';

final _attach = find.byWidgetPredicate(
  (w) => w is CarbonButton && w.semanticLabel == 'Attach file',
);
final _send = find.byWidgetPredicate(
  (w) => w is CarbonComposerSendKey && w.semanticLabel == 'Send message',
);
final _stop = find.byType(CarbonComposerStopKey);

class _Recorder extends ComposerOverride {
  _Recorder({this.result = true, this.replace = true, this.keyResult});

  final bool result;
  final bool replace;
  final KeyEventResult? keyResult;
  final submitted = <String>[];
  var keys = 0;

  @override
  String hintText(BuildContext context) => 'Talk to the thing';
  @override
  Widget? panel(BuildContext context, ComposerOverrideInput input) =>
      Text('panel:${input.lineToCaret}');
  @override
  Widget? chip(BuildContext context) => null;
  @override
  bool get replacesSubmit => replace;
  @override
  KeyEventResult onKey(KeyEvent event, ComposerOverrideInput input) {
    keys++;
    return keyResult ?? KeyEventResult.ignored;
  }

  @override
  Future<bool> submit(BuildContext context, String text) async {
    submitted.add(text);
    return result;
  }
}

class _StopWhenEmpty extends _Recorder {
  @override
  bool get stopKey => true;
  @override
  bool showStopKey({required bool draftEmpty}) => draftEmpty;
}

AgentSessionState get _running => AgentSessionState(
  turns: [
    AgentTurn(
      turnId: 't',
      items: [
        AgentItem(itemId: 'u', kind: 'message', role: 'user', text: 'go'),
      ],
      startedAt: DateTime(2026, 1, 1),
    ),
  ],
);

Future<FakeAgentTransport> _pump(
  WidgetTester tester, {
  AgentSessionState state = const AgentSessionState(),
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
  final container = ProviderContainer(
    overrides: [
      agentSessionStateProvider.overrideWith(
        (ref, id) => Stream.value(state),
      ),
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
  return transport;
}

Future<void> _type(WidgetTester tester, String text) async {
  tester.widget<RichComposer>(find.byType(RichComposer)).controller.fleather
      .replaceText(
        0,
        0,
        text,
        selection: TextSelection.collapsed(offset: text.length),
      );
  await tester.pump();
}

Future<void> _unmount(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox());
  await tester.pump(const Duration(milliseconds: 600));
}

List<Map<String, dynamic>> _prompts(FakeAgentTransport t) => [
  for (final m in t.sent)
    if (m['type'] == 'agent:prompt') m,
];

void main() {
  setUp(() {
    useInMemoryPrefs();
    debugResetComposerOverride();
  });
  tearDown(debugResetComposerOverride);

  testWidgets('no override leaves the composer unchanged', (tester) async {
    await _pump(tester);
    expect(find.text('Message'), findsOneWidget);
    expect(_attach, findsOneWidget);
    await _unmount(tester);
  });

  testWidgets('an override replaces the hint, hides attach, slash and stop, '
      'and submits through it', (tester) async {
    final o = _Recorder();
    registerComposerOverride((ref, id) => o);
    final t = await _pump(tester, state: _running);
    expect(find.text('Talk to the thing'), findsOneWidget);
    expect(_attach, findsNothing);
    expect(_stop, findsNothing);

    await _type(tester, '/rev');
    expect(_send, findsOneWidget);
    expect(find.text('panel:/rev'), findsOneWidget);

    tester.widget<CarbonComposerSendKey>(_send).onPressed!();
    await tester.pump();
    expect(o.submitted, ['/rev']);
    expect(_prompts(t), isEmpty);
    await _unmount(tester);
  });

  testWidgets('a stop key that yields to typing shows only on an empty box', (
    tester,
  ) async {
    registerComposerOverride((ref, id) => _StopWhenEmpty());
    await _pump(tester, state: _running);
    expect(_stop, findsOneWidget);
    expect(_send, findsNothing);

    await _type(tester, 'next');
    expect(_stop, findsNothing);
    expect(_send, findsOneWidget);
    await _unmount(tester);
  });

  testWidgets('submit false keeps the text', (tester) async {
    final o = _Recorder(result: false);
    registerComposerOverride((ref, id) => o);
    await _pump(tester);
    await _type(tester, 'hello');
    tester.widget<CarbonComposerSendKey>(_send).onPressed!();
    await tester.pump();
    expect(o.submitted, ['hello']);
    expect(
      tester.widget<RichComposer>(find.byType(RichComposer)).controller.isEmpty,
      isFalse,
    );
    await _unmount(tester);
  });

  testWidgets('an override with replacesSubmit false keeps the normal submit', (
    tester,
  ) async {
    final o = _Recorder(replace: false);
    registerComposerOverride((ref, id) => o);
    final t = await _pump(tester);
    expect(find.text('Talk to the thing'), findsOneWidget);
    await _type(tester, 'hello');
    tester.widget<CarbonComposerSendKey>(_send).onPressed!();
    await tester.pump();
    expect(_prompts(t), hasLength(1));
    expect(o.submitted, isEmpty);
    await _unmount(tester);
  });

  testWidgets("an override's key handler runs before the composer's", (
    tester,
  ) async {
    final o = _Recorder(keyResult: KeyEventResult.handled);
    registerComposerOverride((ref, id) => o);
    await _pump(tester);
    tester
        .widget<RichComposer>(find.byType(RichComposer))
        .focusNode!
        .requestFocus();
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    expect(o.keys, greaterThan(0));
    await _unmount(tester);
  });
}
