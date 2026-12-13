// The Handler's overlays never mount over a worker the Lead made, even when a
// stale armed record names it.
import 'package:antgrid/models/handler_state.dart';
import 'package:antgrid/models/session_entry.dart';
import 'package:antgrid/providers/providers.dart';
import 'package:antgrid/providers/sessions.dart';
import 'package:antgrid/providers/value_controller.dart';
import 'package:antgrid/widgets/agent_panel.dart';
import 'package:antgrid/widgets/handler/handler_away_hint.dart';
import 'package:antgrid/widgets/handler/handler_escalation_overlay.dart';
import 'package:antgrid/widgets/handler/handler_pa_bar.dart';
import 'package:antgrid/widgets/lead/lead_pause_menu.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/prefs_test_mock.dart';
import '../helpers/test_store_overrides.dart';

SessionEntry _row({String? leadTaskId}) => SessionEntry(
  id: 't1',
  name: 'row',
  createdAt: 0,
  lastUsedAt: 0,
  archived: false,
  running: true,
  leadTaskId: leadTaskId,
);

final _escalation = HandlerEscalation(
  escalationId: 'e1',
  terminalId: 't1',
  question: 'bun or vitest?',
  reasoning: 'Affects CI wiring.',
  draftReply: 'use bun',
  urgency: 'high',
  at: 1,
);

Future<void> _pump(
  WidgetTester tester,
  SessionEntry row, {
  Size size = const Size(1000, 800),
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);

  final stores = await buildTestStoreOverrides();
  addTearDown(stores.close);

  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        ...stores.overrides,
        activeSessionIdProvider.overrideWith(() => ValueController('t1')),
        activeSessionProvider.overrideWithValue(row),
        handlerStateProvider.overrideWith(
          (ref) => Stream.value(
            HandlerState.initial().copyWith(
              sessions: {
                't1': HandlerSessionState(
                  terminalId: 't1',
                  runState: HandlerRunState.needsYou,
                  pendingEscalations: 1,
                  armedAt: 1,
                  goal: 'ship it',
                  backlog: const [],
                  escalations: [_escalation],
                ),
              },
              escalations: [_escalation],
            ),
          ),
        ),
      ],
      child: const MaterialApp(home: Scaffold(body: AgentPanel())),
    ),
  );
  await tester.pump();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(useInMemoryPrefs);

  testWidgets('a worker row mounts no Handler escalation, away hint or PA bar', (
    tester,
  ) async {
    await _pump(tester, _row(leadTaskId: 'task-1'));
    expect(find.byType(HandlerEscalationOverlay), findsNothing);
    expect(find.byType(HandlerAwayHint), findsNothing);
    expect(find.byType(HandlerPaBar), findsNothing);
  });

  testWidgets('the pause menu is in the header on a phone as on a desktop', (
    tester,
  ) async {
    await _pump(tester, _row());
    expect(find.byType(LeadPauseMenu), findsOneWidget);
    await _pump(tester, _row(), size: const Size(400, 800));
    await tester.pump();
    expect(find.byType(LeadPauseMenu), findsOneWidget);
  });

  testWidgets('a plain row still mounts them', (tester) async {
    await _pump(tester, _row());
    expect(find.byType(HandlerEscalationOverlay), findsOneWidget);
    expect(find.byType(HandlerAwayHint), findsOneWidget);
    expect(find.byType(HandlerPaBar), findsOneWidget);
  });
}
