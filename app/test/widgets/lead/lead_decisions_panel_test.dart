// The Decisions tab body: what it shows is read off the laid-out tree.
import 'package:antgrid/design/ab_carbon.dart';
import 'package:antgrid/design/ab_theme.dart';
import 'package:antgrid/lead/lead_strings.dart';
import 'package:antgrid/widgets/lead/lead_decisions_panel.dart';
import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../lead/lead_fixtures.dart';

Future<void> _pump(
  WidgetTester tester, {
  bool phone = false,
  List<Map<String, Object?>>? decisions,
}) async {
  tester.view.physicalSize = phone ? const Size(390, 1200) : const Size(1000, 1200);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final state = leadStateFixture(decisions: decisions);
  await tester.pumpWidget(
    ProviderScope(
      overrides: leadTestOverrides(state: state),
      child: MaterialApp(
        theme: buildAbTheme(),
        home: Scaffold(
          body: AbCarbonScope(
            density: phone ? CarbonDensity.touch : CarbonDensity.compact,
            child: Align(
              alignment: Alignment.topLeft,
              child: SizedBox(
                width: phone ? 390 : 440,
                height: 1100,
                child: SingleChildScrollView(
                  child: LeadDecisionsBody(
                    state: state,
                    sessionId: 's1',
                    sheet: phone,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pump();
}

Future<void> _tap(WidgetTester tester, Finder f) async {
  await tester.ensureVisible(f);
  await tester.pump();
  await tester.tap(f);
  await tester.pump();
}

void main() {
  testWidgets('with no decisions both standing sections say so', (tester) async {
    await _pump(tester);

    expect(find.text(leadProjectDecisionsTitle(0)), findsOneWidget);
    expect(find.text(kLeadProjectDecisionsEmpty), findsOneWidget);
    expect(find.text(leadReportingDecisionsTitle(0)), findsOneWidget);
    expect(find.text(kLeadReportingDecisionsEmpty), findsOneWidget);
    expect(find.text(leadUnusedDecisionsTitle(0)), findsNothing);
  });

  testWidgets('project decisions list live ones and fold the replaced', (
    tester,
  ) async {
    await _pump(
      tester,
      decisions: [
        leadDecisionJson(
          'd1',
          text: 'Use tabs',
          scope: 'project',
          taskId: null,
          state: 'replaced',
          replacedBy: 'd2',
        ),
        leadDecisionJson(
          'd2',
          text: 'Use spaces',
          scope: 'project',
          taskId: null,
          replaces: 'd1',
        ),
        leadDecisionJson('d3', text: 'Keep the toast', taskId: null),
        leadDecisionJson('d4', text: 'Short replies', scope: 'lead', taskId: null),
        leadDecisionJson('d5', text: 'Own decision'),
      ],
    );

    expect(find.text('Project decisions · 1'), findsOneWidget);
    expect(find.text('Use spaces'), findsOneWidget);
    expect(find.text(leadReportingDecisionsTitle(1)), findsOneWidget);
    expect(find.text('Short replies'), findsOneWidget);
    expect(find.text('Not on a task yet · 1'), findsOneWidget);
    expect(find.text('Keep the toast'), findsOneWidget);
    expect(find.text('Own decision'), findsOneWidget);
    expect(find.textContaining('Only for '), findsOneWidget);
    expect(find.text('Use tabs'), findsNothing);

    await _tap(tester, find.text('Earlier · 1'));
    final tabs = tester.widget<Text>(find.text('Use tabs'));
    expect(tabs.style?.decoration, TextDecoration.lineThrough);
    expect(find.text('Replaced by: Use spaces'), findsOneWidget);
  });

  test("the count takes in each task's own live decisions", () {
    final s = leadStateFixture(
      decisions: [
        leadDecisionJson('p', scope: 'project', taskId: null),
        leadDecisionJson('own'),
        leadDecisionJson('gone', state: 'undone'),
        leadDecisionJson('loose', taskId: null),
      ],
    );
    expect(s.tasks.any((t) => t.id == 't1'), isTrue);
    expect(leadPanelDecisionCount(s), 3);
  });

  testWidgets('a live decision offers Undo and nothing is Material', (
    tester,
  ) async {
    await _pump(tester, decisions: [
      leadDecisionJson('d3', text: 'Keep the toast', taskId: null),
    ]);

    expect(find.text('Edit'), findsNothing);
    final body = find.byType(LeadDecisionsBody);
    for (final type in [Material, Icon, InkWell, ListTile, Divider, Card]) {
      expect(
        find.descendant(of: body, matching: find.byType(type)),
        findsNothing,
        reason: '$type',
      );
    }
  });

  testWidgets('the phone menu button is at least 44pt', (tester) async {
    await _pump(tester, phone: true, decisions: [
      leadDecisionJson('d3', text: 'Keep the toast', taskId: null),
    ]);
    final menu = find.bySemanticsLabel(kLeadDecisionMenuAria);
    expect(tester.getSize(menu.first).height, greaterThanOrEqualTo(44));
  });
}
