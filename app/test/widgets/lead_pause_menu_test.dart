import 'package:antgrid/design/ab_carbon.dart';
import 'package:antgrid/lead/lead_strings.dart';
import 'package:antgrid/lead/lead_ui_api.dart';
import 'package:antgrid/models/agent_descriptor.dart';
import 'package:antgrid/providers/sessions.dart';
import 'package:antgrid/providers/value_controller.dart';
import 'package:antgrid/services/lead_service.dart' show LeadActionKind;
import 'package:antgrid/widgets/lead/lead_pause_menu.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../lead/lead_fixtures.dart';

Future<List<Map<String, Object?>>> _pump(
  WidgetTester tester, {
  LeadChatMode mode = LeadChatMode.current,
  String status = 'running',
  String? active = 's-lead',
  List<AgentDescriptor> agents = const [],
  List<Map<String, Object?>> approvals = const [],
  LeadOutcome Function(Map<String, Object?> action)? reply,
}) async {
  tester.view.physicalSize = const Size(1280, 800);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final sent = <Map<String, Object?>>[];
  await tester.pumpWidget(
    ProviderScope(
      key: UniqueKey(),
      overrides: [
        ...leadTestOverrides(
          state: leadStateFixture(
            approvals: approvals,
            lead: {
              'sessionId': 's-lead',
              'tool': 'claude',
              'status': status,
              'concurrency': 3,
            },
          ),
          sentLog: sent,
          reply: reply,
        ),
        focusedMachineAgentsProvider.overrideWithValue(agents),
        activeSessionIdProvider.overrideWith(() => ValueController(active)),
        leadChatModeProvider.overrideWith((ref, id) => mode),
      ],
      child: const MaterialApp(
        home: AbCarbonScope(child: Scaffold(body: LeadPauseMenu())),
      ),
    ),
  );
  await tester.pump();
  return sent;
}

void main() {
  testWidgets('Pause ▾ shows only on the current orchestrator chat', (tester) async {
    await _pump(tester);
    expect(find.text(kLeadPauseMenu), findsOneWidget);

    await _pump(tester, mode: LeadChatMode.none);
    expect(find.text(kLeadPauseMenu), findsNothing);

    await _pump(tester, mode: LeadChatMode.past);
    expect(find.text(kLeadPauseMenu), findsNothing);
  });

  testWidgets('it offers Pause the orchestrator and Stop all work, and Resume when '
      'paused', (tester) async {
    await _pump(tester);
    await tester.tap(find.text(kLeadPauseMenu));
    await tester.pumpAndSettle();
    expect(find.text(kLeadMenuPause), findsOneWidget);
    expect(find.text(kLeadStopAll), findsOneWidget);
    expect(find.text(kLeadMenuResume), findsNothing);

    await _pump(tester, status: 'paused');
    await tester.tap(find.text(kLeadPauseMenu));
    await tester.pumpAndSettle();
    expect(find.text(kLeadMenuResume), findsOneWidget);
    expect(find.text(kLeadMenuPause), findsNothing);
  });

  testWidgets('an orchestrator that is not running or paused offers no Pause', (
    tester,
  ) async {
    for (final status in ['stopped', 'starting']) {
      await _pump(tester, status: status);
      await tester.tap(find.text(kLeadPauseMenu));
      await tester.pumpAndSettle();
      expect(find.text(kLeadMenuPause), findsNothing, reason: status);
      expect(find.text(kLeadMenuResume), findsNothing, reason: status);
      expect(find.text(kLeadStopAll), findsOneWidget, reason: status);
    }
  });

  testWidgets('the trigger label carries no literal chevron', (tester) async {
    await _pump(tester);
    expect(kLeadPauseMenu, isNot(contains('▾')));
    expect(leadsStartWith('Claude Code'), isNot(contains('▾')));
  });

  testWidgets('Stop all work says what it does, then sends stop_all', (
    tester,
  ) async {
    final sent = await _pump(tester);
    await tester.tap(find.text(kLeadPauseMenu));
    await tester.pumpAndSettle();
    await tester.tap(find.text(kLeadStopAll));
    await tester.pumpAndSettle();
    expect(find.text(kLeadStopAllHelp), findsOneWidget);
    expect(sent, isEmpty);
    await tester.tap(find.text(kLeadStopAll).last);
    await tester.pumpAndSettle();
    expect(sent, [
      {'kind': LeadActionKind.stopAll},
    ]);
  });

  testWidgets('Pause the orchestrator says what keeps running, and Cancel sends nothing',
      (tester) async {
    final sent = await _pump(tester);
    await tester.tap(find.text(kLeadPauseMenu));
    await tester.pumpAndSettle();
    await tester.tap(find.text(kLeadMenuPause));
    await tester.pumpAndSettle();
    expect(find.text(kLeadPauseLeadHelp), findsOneWidget);
    await tester.tap(find.text(kLeadCancel));
    await tester.pumpAndSettle();
    expect(sent, isEmpty);

    await tester.tap(find.text(kLeadPauseMenu));
    await tester.pumpAndSettle();
    await tester.tap(find.text(kLeadMenuPause));
    await tester.pumpAndSettle();
    await tester.tap(find.text(kLeadMenuPause).last);
    await tester.pumpAndSettle();
    expect(sent, [
      {'kind': LeadActionKind.pauseLead},
    ]);
  });

  group('Switch the orchestrator to', () {
    const codex = AgentDescriptor(
      tool: 'codex',
      label: 'Codex',
      chatCapable: true,
      leadCapable: true,
    );
    const claude = AgentDescriptor(
      tool: 'claude',
      label: 'Claude',
      chatCapable: true,
      leadCapable: true,
    );
    const gemini = AgentDescriptor(
      tool: 'gemini',
      label: 'Gemini',
      chatCapable: true,
      leadCapable: false,
      leadUnavailable: 'not_yet',
    );

    testWidgets('lists the other capable tools, never the current one', (
      tester,
    ) async {
      await _pump(tester, agents: const [claude, codex, gemini]);
      await tester.tap(find.text(kLeadPauseMenu));
      await tester.pumpAndSettle();
      expect(find.text(kLeadSwitchGroup), findsOneWidget);
      expect(find.text(leadSwitchItem('Codex')), findsOneWidget);
      expect(find.text(leadSwitchItem('Claude')), findsNothing);
      expect(find.text('Gemini'), findsOneWidget);
    });

    testWidgets('no other tool leaves no switch group', (tester) async {
      await _pump(tester, agents: const [claude]);
      await tester.tap(find.text(kLeadPauseMenu));
      await tester.pumpAndSettle();
      expect(find.text(kLeadSwitchGroup), findsNothing);
    });

    testWidgets('confirm is one line, and Cancel sends nothing', (
      tester,
    ) async {
      final sent = await _pump(tester, agents: const [claude, codex]);
      await tester.tap(find.text(kLeadPauseMenu));
      await tester.pumpAndSettle();
      await tester.tap(find.text(leadSwitchItem('Codex')));
      await tester.pumpAndSettle();
      expect(find.text(leadSwitchTitle('Codex')), findsOneWidget);
      expect(find.text(leadSwitchBody('Codex')), findsOneWidget);
      await tester.tap(find.text(kLeadSwitchCancel));
      await tester.pumpAndSettle();
      expect(sent, isEmpty);

      await tester.tap(find.text(kLeadPauseMenu));
      await tester.pumpAndSettle();
      await tester.tap(find.text(leadSwitchItem('Codex')));
      await tester.pumpAndSettle();
      await tester.tap(find.text(leadSwitchConfirm('Codex')));
      await tester.pumpAndSettle();
      expect(sent, [
        {'kind': LeadActionKind.switchTool, 'tool': 'codex'},
      ]);
    });

    testWidgets("an open request of the orchestrator's own is named as lost", (
      tester,
    ) async {
      await _pump(
        tester,
        agents: const [claude, codex],
        approvals: [leadApprovalJson(kind: 'lead_prompt', taskId: null)],
      );
      await tester.tap(find.text(kLeadPauseMenu));
      await tester.pumpAndSettle();
      await tester.tap(find.text(leadSwitchItem('Codex')));
      await tester.pumpAndSettle();
      expect(
        find.text('${leadSwitchBody('Codex')} $kLeadSwitchLosesPermission'),
        findsOneWidget,
      );
    });

    testWidgets("a worker's open request does not count as lost", (
      tester,
    ) async {
      await _pump(
        tester,
        agents: const [claude, codex],
        approvals: [leadApprovalJson()],
      );
      await tester.tap(find.text(kLeadPauseMenu));
      await tester.pumpAndSettle();
      await tester.tap(find.text(leadSwitchItem('Codex')));
      await tester.pumpAndSettle();
      expect(find.text(leadSwitchBody('Codex')), findsOneWidget);
    });
  });
}
