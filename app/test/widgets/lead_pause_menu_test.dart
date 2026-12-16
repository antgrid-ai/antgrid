import 'package:antgrid/design/ab_carbon.dart';
import 'package:antgrid/lead/lead_strings.dart';
import 'package:antgrid/lead/lead_ui_api.dart';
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
            lead: {
              'sessionId': 's-lead',
              'tool': 'claude',
              'status': status,
              'concurrency': 3,
            },
          ),
          sentLog: sent,
        ),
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
  testWidgets('Pause ▾ shows only on the current lead chat', (tester) async {
    await _pump(tester);
    expect(find.text(kLeadPauseMenu), findsOneWidget);

    await _pump(tester, mode: LeadChatMode.none);
    expect(find.text(kLeadPauseMenu), findsNothing);

    await _pump(tester, mode: LeadChatMode.past);
    expect(find.text(kLeadPauseMenu), findsNothing);
  });

  testWidgets('it offers Pause the lead and Stop all work, and Resume when '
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

  testWidgets('a lead that is not running or paused offers no Pause', (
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
    expect(leadPickerTool('Claude Code'), isNot(contains('▾')));
    expect(leadPickerConcurrency(3), isNot(contains('▾')));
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

  testWidgets('Pause the lead says what keeps running, and Cancel sends nothing',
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
}
