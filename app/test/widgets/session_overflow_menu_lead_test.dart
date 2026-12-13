// The session kebab on a Lead row, where the Handler rows are not offered.
//
// Pumped through the real [AgentPanel], as the kebab's own test is.

import 'dart:async';

import 'package:antgrid/models/handler_state.dart';
import 'package:antgrid/models/session_entry.dart';
import 'package:antgrid/models/session_target.dart';
import 'package:antgrid/models/terminal_models.dart';
import 'package:antgrid/providers/account_agents.dart';
import 'package:antgrid/providers/agent_transport.dart';
import 'package:antgrid/providers/device_provisioning.dart';
import 'package:antgrid/providers/providers.dart'
    show
        TerminalClipboardActions,
        handlerStateProvider,
        terminalClipboardActionsProvider,
        terminalStateProvider;
import 'package:antgrid/providers/session_mode.dart';
import 'package:antgrid/providers/sessions.dart';
import 'package:antgrid/providers/value_controller.dart';
import 'package:antgrid/services/account_agents_api.dart';
import 'package:antgrid/widgets/agent_panel.dart';
import 'package:antgrid/widgets/session_overflow_menu.dart';
import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/clipboard.dart';
import '../helpers/prefs_test_mock.dart';
import '../helpers/test_store_overrides.dart';
import '../helpers/toast_host.dart';

const _localUuid = 'local-device-uuid';
const _peerUuid = 'peer-machine-uuid';
const _leadProjectId = 'lead-proj';

SessionEntry _session({String mode = 'chat'}) => SessionEntry(
  id: 'sess-lead',
  name: 'Trace the leak',
  createdAt: 0,
  lastUsedAt: 0,
  archived: false,
  running: true,
  mode: mode,
);

/// A Handler snapshot with one escalation waiting on a session other than the
/// focused `sess-lead`.
HandlerState _siblingWaiting() => const HandlerState.initial().copyWith(
  sessions: {
    'sess-other': HandlerSessionState(
      terminalId: 'sess-other',
      runState: HandlerRunState.needsYou,
      pendingEscalations: 1,
      armedAt: 1,
      goal: 'ship it',
      backlog: [],
      escalations: [],
    ),
  },
  escalations: [
    HandlerEscalation(
      escalationId: 'sess-other-1',
      terminalId: 'sess-other',
      question: 'q',
      reasoning: 'r',
      draftReply: 'd',
      urgency: 'normal',
      at: 1,
    ),
  ],
);

Future<void> _pump(
  WidgetTester tester, {
  required SessionEntry session,
  required SessionTarget target,
  required Size size,
  required TargetPlatform platform,
  TerminalClipboardActions? clipboard,
  HandlerState? handler,
  PendingSessionMode? pendingMode,
  TerminalState? terminal,
  GlobalKey<NavigatorState>? navigatorKey,
  Widget home = const Scaffold(body: AgentPanel()),
}) async {
  debugDefaultTargetPlatformOverride = platform;
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);

  final stores = await buildTestStoreOverrides();
  addTearDown(stores.close);

  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        ...stores.overrides,
        selectedTargetProvider.overrideWith(
          () => ValueController<SessionTarget?>(target),
        ),
        activeSessionProvider.overrideWithValue(session),
        activeSessionIdProvider.overrideWith(() => ValueController(session.id)),
        localDeviceUuidProvider.overrideWith((ref) async => _localUuid),
        accountAgentsProvider.overrideWith(
          (_) async => const <InventoryAgent>[],
        ),
        if (handler != null)
          handlerStateProvider.overrideWith((ref) => Stream.value(handler)),
        if (pendingMode != null)
          pendingSessionModeProvider.overrideWith(
            () => ValueController<PendingSessionMode?>(pendingMode),
          ),
        if (clipboard != null)
          terminalClipboardActionsProvider.overrideWith(
            () => ValueController<TerminalClipboardActions?>(clipboard),
          ),
        if (terminal != null)
          terminalStateProvider.overrideWith((ref) => Stream.value(terminal)),
      ],
      child: MaterialApp(
        navigatorKey: navigatorKey,
        builder: appToastHostBuilder,
        home: home,
      ),
    ),
  );
  await tester.pump();
  await tester.pump();
  debugDefaultTargetPlatformOverride = null;
}

/// Never `pumpAndSettle`: the agent panel keeps a pulsing status animation up
/// for the whole test, so settling never arrives.
Future<void> _openKebab(WidgetTester tester) async {
  await tester.tap(
    find.descendant(
      of: find.byType(SessionOverflowButton),
      matching: find.byType(CarbonOverflowMenu),
    ),
  );
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 300));
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(useInMemoryPrefs);

  Future<void> open(WidgetTester tester, SessionEntry session) async {
    await _pump(
      tester,
      session: session,
      target: const LocalProject(_leadProjectId),
      size: const Size(400, 800),
      platform: TargetPlatform.android,
      handler: _siblingWaiting(),
    );
    await _openKebab(tester);
  }

  testWidgets("a lead row's menu has no Handler or Answer another session row", (
    tester,
  ) async {
    await open(
      tester,
      SessionEntry(
        id: 'sess-lead',
        name: 'Lead',
        createdAt: 0,
        lastUsedAt: 0,
        archived: false,
        running: true,
        mode: 'chat',
        role: 'lead',
      ),
    );
    expect(find.text('Arm Handler'), findsNothing);
    expect(find.text('Answer another session'), findsNothing);
    expect(find.text('Switch to terminal'), findsOneWidget);
  });

  testWidgets("a plain row's menu is unchanged", (tester) async {
    await open(tester, _session());
    expect(find.text('Arm Handler'), findsOneWidget);
    expect(find.text('Answer another session'), findsOneWidget);
  });
}
