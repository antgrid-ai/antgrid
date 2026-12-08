import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:antgrid/design/ab_carbon.dart';
import 'package:antgrid/models/agent_event.dart';
import 'package:antgrid/widgets/transcript/rows/plan_checklist.dart';
import 'package:antgrid/widgets/transcript/selection/transcript_selection_scope.dart';
import 'package:antgrid/widgets/transcript/transcript_rows.dart';

import '../../helpers/carbon_guard.dart';

Future<void> _pump(WidgetTester tester, Widget child) {
  return tester.pumpWidget(
    MaterialApp(
      theme: ThemeData.dark(),
      home: AbCarbonScope(
        child: Scaffold(
          body: TranscriptSelectionScope(
            controller: TranscriptSelectionController(),
            child: SelectionArea(child: child),
          ),
        ),
      ),
    ),
  );
}

Finder _indicator(CarbonIconIndicatorKind kind) => find.byWidgetPredicate(
  (w) => w is CarbonIconIndicator && w.kind == kind,
);

void main() {
  group('PlanChecklist', () {
    testWidgets('shows "Plan · d of n done" for one completed of three', (
      tester,
    ) async {
      final data = PlanRowData(
        const AgentItem(
          itemId: 'i1',
          kind: 'plan',
          entries: [
            PlanEntry(text: 'step one', status: 'completed'),
            PlanEntry(text: 'step two', status: 'running'),
            PlanEntry(text: 'step three', status: 'pending'),
          ],
        ),
      );
      await _pump(tester, PlanChecklist(data: data, rowIndex: 0));

      expect(find.text('Plan · 1 of 3 done'), findsOneWidget);
      expect(abWidgetsInScope(tester), isEmpty);
    });

    testWidgets('each status maps to its plan indicator', (tester) async {
      final data = PlanRowData(
        const AgentItem(
          itemId: 'i1',
          kind: 'plan',
          entries: [
            PlanEntry(text: 'step one', status: 'completed'),
            PlanEntry(text: 'step two', status: 'running'),
            PlanEntry(text: 'step three', status: 'pending'),
          ],
        ),
      );
      await _pump(tester, PlanChecklist(data: data, rowIndex: 0));

      expect(_indicator(CarbonIconIndicatorKind.succeeded), findsOneWidget);
      expect(_indicator(CarbonIconIndicatorKind.inProgress), findsOneWidget);
      expect(_indicator(CarbonIconIndicatorKind.notStarted), findsOneWidget);
    });

    testWidgets('a completed entry renders helper text with lineThrough', (
      tester,
    ) async {
      final data = PlanRowData(
        const AgentItem(
          itemId: 'i1',
          kind: 'plan',
          entries: [PlanEntry(text: 'step one', status: 'completed')],
        ),
      );
      await _pump(tester, PlanChecklist(data: data, rowIndex: 0));

      final text = tester.widget<Text>(find.text('step one'));
      expect(text.style?.decoration, TextDecoration.lineThrough);
      final colors = CarbonTheme.of(tester.element(find.text('step one'))).colors;
      expect(text.style?.color, colors.textHelper);
    });

    testWidgets('an open entry renders primary text without lineThrough', (
      tester,
    ) async {
      final data = PlanRowData(
        const AgentItem(
          itemId: 'i1',
          kind: 'plan',
          entries: [PlanEntry(text: 'step two', status: 'running')],
        ),
      );
      await _pump(tester, PlanChecklist(data: data, rowIndex: 0));

      final text = tester.widget<Text>(find.text('step two'));
      expect(text.style?.decoration, isNot(TextDecoration.lineThrough));
      final colors = CarbonTheme.of(tester.element(find.text('step two'))).colors;
      expect(text.style?.color, colors.textPrimary);
    });

    testWidgets('an entry with an unknown status renders as not started', (
      tester,
    ) async {
      final data = PlanRowData(
        const AgentItem(
          itemId: 'i1',
          kind: 'plan',
          entries: [PlanEntry(text: 'step mystery', status: 'weird')],
        ),
      );
      await _pump(tester, PlanChecklist(data: data, rowIndex: 0));

      expect(_indicator(CarbonIconIndicatorKind.notStarted), findsOneWidget);
      expect(_indicator(CarbonIconIndicatorKind.inProgress), findsNothing);
      final text = tester.widget<Text>(find.text('step mystery'));
      expect(text.style?.decoration, isNot(TextDecoration.lineThrough));
    });

    testWidgets('empty/null entries render only the header', (tester) async {
      final data = PlanRowData(const AgentItem(itemId: 'i1', kind: 'plan'));
      await _pump(tester, PlanChecklist(data: data, rowIndex: 0));

      expect(find.text('Plan · 0 of 0 done'), findsOneWidget);
      expect(find.byType(CarbonIconIndicator), findsNothing);
    });
  });
}
