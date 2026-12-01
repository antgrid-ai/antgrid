import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:antgrid/design/ab_carbon.dart';
import 'package:antgrid/models/agent_event.dart';
import 'package:antgrid/widgets/transcript/rows/usage_footer_row.dart';

Future<void> _pump(WidgetTester tester, Widget child) =>
    tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: AbCarbonScope(child: child)),
      ),
    );

void main() {
  testWidgets('renders in/out/total and cached segments', (tester) async {
    const usage = AgentTokenUsage(
      inputTokens: 1500,
      outputTokens: 200,
      totalTokens: 1700,
      cacheReadTokens: 8200,
    );

    await _pump(tester, const UsageFooterRow(usage: usage));

    expect(
      find.text('1.5k in · 200 out · 1.7k tok · 8.2k cached'),
      findsOneWidget,
    );
  });

  testWidgets(
    'omits cached when zero and renders nothing when all fields null',
    (tester) async {
      const partial = AgentTokenUsage(
        inputTokens: 100,
        outputTokens: 50,
        totalTokens: 150,
        cacheReadTokens: 0,
      );
      await _pump(tester, const UsageFooterRow(usage: partial));
      expect(find.text('100 in · 50 out · 150 tok'), findsOneWidget);

      await _pump(tester, const UsageFooterRow(usage: AgentTokenUsage()));
      expect(find.byType(Text), findsNothing);
    },
  );

  group('on a narrow row', () {
    const usage = AgentTokenUsage(
      inputTokens: 1500,
      outputTokens: 200,
      totalTokens: 1700,
      cacheReadTokens: 8200,
    );
    const full = '1.5k in · 200 out · 1.7k tok · 8.2k cached';

    Future<double> fullWidth(WidgetTester tester) async {
      await _pump(tester, const UsageFooterRow(usage: usage));
      return tester.getSize(find.text(full)).width;
    }

    Future<void> pumpAt(WidgetTester tester, double width) => _pump(
      tester,
      Align(
        alignment: Alignment.topLeft,
        child: SizedBox(width: width, child: const UsageFooterRow(usage: usage)),
      ),
    );

    testWidgets('drops whole segments, the total first, never clipping one', (
      tester,
    ) async {
      final width = await fullWidth(tester);
      await pumpAt(tester, width - 1);
      expect(find.text('1.5k in · 200 out · 8.2k cached'), findsOneWidget);
      final paragraph = tester.renderObject<RenderParagraph>(
        find.descendant(
          of: find.text('1.5k in · 200 out · 8.2k cached'),
          matching: find.byType(RichText),
        ),
      );
      expect(paragraph.didExceedMaxLines, isFalse);
      expect(paragraph.getMaxIntrinsicWidth(double.infinity), lessThan(width));
    });

    testWidgets('keeps input tokens last', (tester) async {
      await pumpAt(tester, 1);
      expect(find.text('1.5k in'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('the full line stays readable', (tester) async {
      final handle = tester.ensureSemantics();
      final width = await fullWidth(tester);
      await pumpAt(tester, width / 2);
      expect(find.bySemanticsLabel(full), findsOneWidget);
      expect(
        tester.widget<CarbonTooltip>(find.byType(CarbonTooltip)).message,
        full,
      );
      handle.dispose();
    });
  });
}
