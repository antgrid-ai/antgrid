import 'dart:async';

import 'package:antgrid/design/ab_carbon.dart';
import 'package:antgrid/design/ab_theme.dart';
import 'package:antgrid/lead/lead_ui_api.dart';
import 'package:antgrid/models/agent_descriptor.dart';
import 'package:antgrid/models/agent_event.dart';
import 'package:antgrid/models/lead_state.dart';
import 'package:antgrid/models/session_entry.dart';
import 'package:antgrid/project/project_session.dart';
import 'package:antgrid/project/project_session_registry.dart';
import 'package:antgrid/providers/agent_transport.dart';
import 'package:antgrid/providers/providers.dart';
import 'package:antgrid/providers/sessions.dart';
import 'package:antgrid/services/agent_session_service.dart';
import 'package:antgrid/services/app_settings_service.dart';
import 'package:antgrid/services/sessions_service.dart';
import 'package:antgrid/storage/cached_sessions_store.dart';
import 'package:antgrid/widgets/agent_transcript_view.dart';
import 'package:antgrid/widgets/lead/lead_tasks_tab_view.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';

import '../../helpers/fake_agent_transport.dart';
import '../../helpers/toast_host.dart';
import '../../lead/lead_fixtures.dart';

/// The Lead chat's session id, matching the fixture's running lead.
const kHarnessLeadSession = 's-lead';

String harnessMessageId(int n) =>
    '00000000-0000-0000-0000-${n.toString().padLeft(12, '0')}';

AgentItem harnessItem(String id, String role, String text) =>
    AgentItem(itemId: id, kind: 'message', role: role, text: text);

/// Turns whose user messages carry the Lead's prefix line, ids 1..[turns].
AgentSessionState harnessTranscript(int turns) => AgentSessionState(
  capabilities: const AgentCapabilities(sessionId: 'plain'),
  turns: [
    for (var i = 1; i <= turns; i++)
      AgentTurn(
        turnId: 't$i',
        items: [
          harnessItem(
            'u$i',
            'user',
            '[Antgrid · message ${harnessMessageId(i)}]\nask $i',
          ),
          harnessItem('m$i', 'assistant', 'reply $i'),
        ],
        stopReason: 'end_turn',
        startedAt: DateTime(2026, 12, 12, 10, i),
        endedAt: DateTime(2026, 12, 12, 10, i, 30),
      ),
  ],
);

SessionEntry harnessEntry(
  String id, {
  String? role,
  String? forkedFrom,
}) =>
    SessionEntry(
  id: id,
  name: id,
  createdAt: 0,
  lastUsedAt: 0,
  archived: false,
  running: false,
  role: role,
  forkedFromSessionId: forkedFrom,
);

class LeadChatRig {
  LeadChatRig(this.transport, this.container, this.sent);

  final FakeAgentTransport transport;
  final ProviderContainer container;
  final List<Map<String, Object?>> sent;
}

/// Pumps [AgentTranscriptView] for [sessionId] with the Lead providers
/// overridden. [phone] picks the 390x844 layout, else 1280x800.
Future<LeadChatRig> pumpLeadChat(
  WidgetTester tester, {
  required AgentSessionState transcript,
  LeadStateModel? state,
  bool supported = true,
  bool phone = false,
  String sessionId = kHarnessLeadSession,
  String? role = 'lead',
  String? forkedFrom,
  LeadOutcome Function(Map<String, Object?> action)? reply,
  List<AgentDescriptor> agents = const [],
  bool tasksTab = false,
  List<Override> overrides = const [],
  List<SessionEntry> otherSessions = const [],
}) async {
  final prefs = await openAppSettingsPrefs();
  tester.view.physicalSize = phone ? const Size(390, 1000) : const Size(1280, 1000);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);

  final transport = FakeAgentTransport();
  final cache = await CachedSessionsStore.open();
  final session = ProjectSession(
    projectId: 'p',
    transport: transport,
    mode: ProjectSessionMode.local,
    cachedSessionsStore: cache,
    onClose: () async => await transport.dispose(),
  );
  final sent = <Map<String, Object?>>[];
  final container = ProviderContainer(
    overrides: [
      appSettingsServiceProvider.overrideWith(
        () => AppSettingsService(prefs, AppSettings.fromPrefs(prefs)),
      ),
      ...leadTestOverrides(
        state: state ?? leadStateFixture(),
        supported: supported,
        sentLog: sent,
        reply: reply,
      ),
      focusedMachineAgentsProvider.overrideWithValue(agents),
      freshSessionsStateProvider.overrideWithValue(
        SessionsState(
          projectId: 'p',
          sessions: [
            harnessEntry(sessionId, role: role, forkedFrom: forkedFrom),
            ...otherSessions,
          ],
        ),
      ),
      agentSessionStateProvider.overrideWith((ref, id) => Stream.value(transcript)),
      selectedRegistrationIdProvider.overrideWithValue('p'),
      projectSessionProvider.overrideWith((ref, id) async => session),
      agentSessionServiceProvider.overrideWithValue(
        AgentSessionService.fromSession(session),
      ),
      ...overrides,
    ],
  );
  addTearDown(container.dispose);
  await container.read(projectSessionProvider('p').future);
  if (tasksTab) {
    container.read(activeSessionIdProvider.notifier).set(sessionId);
  }
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        theme: buildAbTheme(),
        builder: appToastHostBuilder,
        home: Scaffold(
          body: AbCarbonScope(
            child: Column(
              children: [
                Expanded(child: AgentTranscriptView(sessionId: sessionId)),
                if (tasksTab) const Expanded(child: LeadTasksTabView()),
              ],
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pump();
  await tester.pump();
  return LeadChatRig(transport, container, sent);
}

Future<void> unmountLeadChat(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox());
  // The view lease's requests wait on replies the fake transport never sends;
  // letting their timeouts run keeps no timer pending at the end of the test.
  await tester.pump(const Duration(seconds: 40));
}
