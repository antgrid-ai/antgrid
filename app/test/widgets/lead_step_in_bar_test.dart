import 'package:antgrid/design/ab_carbon.dart';
import 'package:antgrid/design/ab_theme.dart';
import 'package:antgrid/lead/lead_strings.dart';
import 'package:antgrid/models/agent_descriptor.dart';
import 'package:antgrid/models/session_entry.dart';
import 'package:antgrid/project/project_session.dart';
import 'package:antgrid/project/project_session_registry.dart';
import 'package:antgrid/providers/agent_catalog.dart';
import 'package:antgrid/providers/agent_transport.dart';
import 'package:antgrid/providers/lead.dart';
import 'package:antgrid/providers/lead_sidebar.dart';
import 'package:antgrid/providers/open_checkout.dart';
import 'package:antgrid/providers/providers.dart';
import 'package:antgrid/providers/project_index.dart';
import 'package:antgrid/providers/sessions.dart';
import 'package:antgrid/services/agent_session_service.dart';
import 'package:antgrid/services/app_settings_service.dart';
import 'package:antgrid/services/lead_service.dart' show LeadActionKind;
import 'package:antgrid/services/sessions_service.dart';
import 'package:antgrid/storage/cached_sessions_store.dart';
import 'package:antgrid/widgets/agent_transcript_view.dart';
import 'package:antgrid/widgets/composer/carbon_prompt_parts.dart';
import 'package:antgrid/widgets/lead/lead_step_in_bar.dart';
import 'package:antgrid/widgets/lead/lead_transcript_rows.dart';
import 'package:antgrid/widgets/transcript/composer/rich_composer.dart';
import 'package:antgrid/widgets/transcript/composer_override.dart';
import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/fake_agent_transport.dart';
import '../helpers/prefs_test_mock.dart';
import '../helpers/toast_host.dart';
import '../lead/lead_fixtures.dart';
import 'lead/lead_chat_harness.dart';

const _entryId = 'p';
const _worker = 'w1';
const _crumb =
    'calm-glade orchestrator › Rate limit on relay hello › Toggle in app settings';

class _Catalog extends AgentCatalogNotifier {
  @override
  Map<String, AgentDescriptor> build() => const {
    'claude': AgentDescriptor(
      tool: 'claude',
      label: 'Claude Code',
      chatCapable: true,
    ),
  };
}

final _stepIn = find.widgetWithText(CarbonButton, kLeadStepIn);
final _return = find.widgetWithText(CarbonButton, kLeadReturn);

class _Rig {
  _Rig(this.sent, this.transport);
  final List<Map<String, Object?>> sent;
  final FakeAgentTransport transport;
}

Future<_Rig> _pump(
  WidgetTester tester, {
  required bool local,
  bool inControl = false,
  String? inControlVia,
  bool known = true,
}) async {
  final prefs = await openAppSettingsPrefs();
  tester.view.physicalSize = const Size(1280, 800);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);

  final transport = FakeAgentTransport();
  final cache = await CachedSessionsStore.open();
  final session = ProjectSession(
    projectId: _entryId,
    transport: transport,
    mode: ProjectSessionMode.local,
    cachedSessionsStore: cache,
    onClose: () async => await transport.dispose(),
  );
  final sent = <Map<String, Object?>>[];
  final state = leadStateFixture(
    workers: [
      leadWorkerJson(
        sessionId: _worker,
        taskId: 't1',
        inControl: inControl,
        inControlVia: inControlVia,
      ),
    ],
  );
  final container = ProviderContainer(
    overrides: [
      appSettingsServiceProvider.overrideWith(
        () => AppSettingsService(prefs, AppSettings.fromPrefs(prefs)),
      ),
      ...leadTestOverrides(state: state, sentLog: sent),
      leadStateProvider.overrideWith((ref, id) => Stream.value(state)),
      agentCatalogProvider.overrideWith(_Catalog.new),
      leadSupportedForEntryProvider.overrideWith((ref, id) => true),
      entryIsLocalCheckoutProvider.overrideWith((ref, id) async => local),
      projectGroupsProvider.overrideWithValue(known ? const [
        ProjectGroup(
          key: 'name:antgrid',
          name: 'antgrid',
          members: [
            ProjectMember(
              machineId: 'local',
              entryId: _entryId,
              projectId: _entryId,
              // The folder, not the merged group: the strip names the copy
              // the Lead runs in, as the sidebar does.
              name: 'calm-glade',
            ),
          ],
        ),
      ] : const <ProjectGroup>[]),
      freshSessionsStateProvider.overrideWithValue(
        SessionsState(
          projectId: _entryId,
          sessions: const [
            SessionEntry(
              id: _worker,
              name: 'worker',
              createdAt: 0,
              lastUsedAt: 0,
              archived: false,
              running: true,
              leadTaskId: 't1',
              tool: 'claude',
            ),
          ],
        ),
      ),
      agentSessionStateProvider.overrideWith(
        (ref, id) => Stream.value(harnessTranscript(1)),
      ),
      selectedRegistrationIdProvider.overrideWithValue(_entryId),
      projectSessionProvider.overrideWith((ref, id) async => session),
      agentSessionServiceProvider.overrideWithValue(
        AgentSessionService.fromSession(session),
      ),
    ],
  );
  addTearDown(container.dispose);
  await container.read(projectSessionProvider(_entryId).future);
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        theme: buildAbTheme(),
        builder: appToastHostBuilder,
        home: const Scaffold(
          body: AbCarbonScope(child: AgentTranscriptView(sessionId: _worker)),
        ),
      ),
    ),
  );
  for (var i = 0; i < 4; i++) {
    await tester.pump();
  }
  return _Rig(sent, transport);
}

Future<void> _unmount(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox());
  await tester.pump(const Duration(seconds: 40));
}

void main() {
  setUp(() {
    useInMemoryPrefs();
    debugResetTranscriptExtensions();
    debugResetComposerOverride();
    debugResetLeadTranscript();
    registerLeadTranscript();
  });
  tearDown(() {
    debugResetTranscriptExtensions();
    debugResetComposerOverride();
    debugResetLeadTranscript();
  });

  testWidgets('the strip sits directly above the composer input', (
    tester,
  ) async {
    await _pump(tester, local: true);
    final strip = find.byType(LeadSessionStrip);
    expect(strip, findsOneWidget);
    expect(
      tester.getBottomLeft(strip).dy,
      lessThanOrEqualTo(tester.getTopLeft(find.byType(RichComposer)).dy),
    );
    await _unmount(tester);
  });

  testWidgets('local, not in control: breadcrumb and Step in', (tester) async {
    await _pump(tester, local: true);
    expect(find.text(_crumb), findsOneWidget);
    expect(find.text(leadStepInOwnCopy('Claude Code')), findsOneWidget);
    expect(_stepIn, findsOneWidget);
    expect(_return, findsNothing);
    await _unmount(tester);
  });

  testWidgets("local, in control: You're in control of Toggle in app settings "
      'and Return to orchestrator', (tester) async {
    await _pump(tester, local: true, inControl: true);
    expect(find.text(leadInControl('Toggle in app settings')), findsOneWidget);
    expect(_return, findsOneWidget);
    expect(_stepIn, findsNothing);
    await _unmount(tester);
  });

  testWidgets('remote, in control: in-control line and Return to orchestrator', (
    tester,
  ) async {
    final rig = await _pump(tester, local: false, inControl: true);
    expect(find.text(leadInControl('Toggle in app settings')), findsOneWidget);
    expect(_return, findsOneWidget);
    expect(_stepIn, findsNothing);
    await tester.tap(_return);
    await tester.pump();
    await tester.pump();
    expect(rig.sent, [
      {'kind': LeadActionKind.returnToLead, 'sessionId': _worker},
    ]);
    await _unmount(tester);
  });

  testWidgets('control taken by typing reads The orchestrator now waits for you', (
    tester,
  ) async {
    await _pump(tester, local: true, inControl: true, inControlVia: 'typed');
    expect(find.text(kLeadWaitsForYou), findsOneWidget);
    expect(find.text(leadInControl('Toggle in app settings')), findsNothing);
    expect(_return, findsOneWidget);
    await _unmount(tester);
  });

  testWidgets('Return sends return_to_lead with the session id and no dialog', (
    tester,
  ) async {
    final rig = await _pump(tester, local: true, inControl: true);
    await tester.tap(_return);
    await tester.pump();
    await tester.pump();
    expect(rig.sent, [
      {'kind': LeadActionKind.returnToLead, 'sessionId': _worker},
    ]);
    expect(find.byType(Dialog), findsNothing);
    await _unmount(tester);
  });

  testWidgets('remote: Step in on your computer. and no buttons', (
    tester,
  ) async {
    await _pump(tester, local: false);
    expect(find.text(_crumb), findsOneWidget);
    expect(find.text(kLeadStepInOnComputer), findsOneWidget);
    expect(_stepIn, findsNothing);
    expect(_return, findsNothing);
    await _unmount(tester);
  });

  testWidgets('the breadcrumb skips a part it cannot name', (tester) async {
    await _pump(tester, local: true, known: false);
    expect(
      find.text('Rate limit on relay hello › Toggle in app settings'),
      findsOneWidget,
    );
    await _unmount(tester);
  });

  testWidgets("a remote worker's composer is the on-your-computer line", (
    tester,
  ) async {
    await _pump(tester, local: false);
    expect(find.byType(RichComposer), findsNothing);
    await _unmount(tester);
  });

  testWidgets('a local worker\'s composer sends normally with the step-in '
      'placeholder', (tester) async {
    final rig = await _pump(tester, local: true);
    expect(find.text(leadStepInPlaceholder('Claude Code')), findsOneWidget);
    final editor = tester.widget<RichComposer>(find.byType(RichComposer));
    editor.controller.fleather.replaceText(
      0,
      0,
      'hello',
      selection: const TextSelection.collapsed(offset: 5),
    );
    await tester.pump();
    final send = find.byWidgetPredicate(
      (w) => w is CarbonComposerSendKey && w.semanticLabel == 'Send message',
    );
    tester.widget<CarbonComposerSendKey>(send).onPressed!();
    await tester.pump();
    await tester.pump();
    expect(rig.sent, isEmpty);
    expect(
      [for (final m in rig.transport.sent) m['type']],
      contains('agent:prompt'),
    );
    await _unmount(tester);
  });
}
