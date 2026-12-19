import 'dart:io';

import 'package:antgrid/design/ab_carbon.dart';
import 'package:antgrid/models/agent_event.dart';
import 'package:antgrid/widgets/transcript/rows/explore_group_row.dart';
import 'package:antgrid/widgets/transcript/transcript_carbon_kit.dart';
import 'package:antgrid/widgets/transcript/transcript_rows.dart';
import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

AgentItem _read(String id, String path) => AgentItem(
  itemId: id,
  kind: 'tool_call',
  display: ToolDisplay(action: 'read', target: path),
);

ExploreGroupRowData _data({bool live = false, bool expanded = false}) =>
    ExploreGroupRowData(
      items: [
        _read('a', 'a.ts'),
        _read('b', 'b.ts'),
        AgentItem(
          itemId: 'c',
          kind: 'tool_call',
          display: const ToolDisplay(action: 'search', target: 'foo'),
        ),
      ],
      live: live,
      expanded: expanded,
    );

Future<void> _pump(
  WidgetTester tester,
  Widget child, {
  CarbonDensity? density,
}) => tester.pumpWidget(
  MaterialApp(
    home: Scaffold(
      body: AbCarbonScope(density: density, child: child),
    ),
  ),
);

void main() {
  testWidgets('settled group reads Explored and shows Done', (tester) async {
    await _pump(tester, ExploreGroupRow(data: _data(), onToggle: () {}));
    expect(find.text('Explored 2 files, 1 search'), findsOneWidget);
    expect(find.byType(CarbonSpinner), findsNothing);
    final icon = tester.widget<TranscriptStatusIcon>(
      find.byType(TranscriptStatusIcon),
    );
    expect(icon.status, 'completed');
  });

  testWidgets('on touch the group title is quiet', (tester) async {
    await _pump(
      tester,
      ExploreGroupRow(data: _data(), onToggle: () {}),
      density: CarbonDensity.touch,
    );
    final title = tester.widget<Text>(find.text('Explored 2 files, 1 search'));
    final theme = CarbonTheme.of(tester.element(find.byType(ExploreGroupRow)));
    expect(title.style?.color, theme.colors.textSecondary);
    expect(title.style?.fontSize, theme.typography.label.fontSize);
  });

  testWidgets('on desktop the group title keeps the reading style', (
    tester,
  ) async {
    await _pump(
      tester,
      ExploreGroupRow(data: _data(), onToggle: () {}),
      density: CarbonDensity.compact,
    );
    final title = tester.widget<Text>(find.text('Explored 2 files, 1 search'));
    final context = tester.element(find.byType(ExploreGroupRow));
    expect(title.style, transcriptTitleStyle(context));
  });

  testWidgets('live group reads Exploring and spins', (tester) async {
    await _pump(
      tester,
      ExploreGroupRow(data: _data(live: true), onToggle: () {}),
    );
    expect(find.text('Exploring 2 files, 1 search'), findsOneWidget);
    expect(find.byType(CarbonSpinner), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('tap calls onToggle', (tester) async {
    var taps = 0;
    await _pump(tester, ExploreGroupRow(data: _data(), onToggle: () => taps++));
    await tester.tap(find.byType(ExploreGroupRow));
    expect(taps, 1);
  });

  test('source stays on Carbon', () {
    final src = File(
      'lib/widgets/transcript/rows/explore_group_row.dart',
    ).readAsStringSync();
    expect(src, isNot(contains('design/ab_')));
    expect(src, isNot(contains('AbTokens')));
    expect(src, isNot(contains('AbIcons')));
    expect(src, isNot(contains('fontSize:')));
    expect(src, isNot(contains('package:flutter/material.dart')));
  });
}
