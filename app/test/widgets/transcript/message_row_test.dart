import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:visibility_detector/visibility_detector.dart';
import 'package:antgrid/design/ab_carbon.dart';
import 'package:antgrid/models/agent_event.dart';
import 'package:antgrid/providers/now_ticker.dart';
import 'package:antgrid/widgets/transcript/markdown_body.dart';
import 'package:antgrid/widgets/transcript/rows/message_row.dart';
import 'package:antgrid/widgets/transcript/selection/transcript_selection_scope.dart';
import 'package:antgrid/widgets/transcript/transcript_carbon_kit.dart';
import 'package:antgrid/widgets/transcript/transcript_rows.dart';

import '../../helpers/carbon_guard.dart';

AgentItem _item({required String text, String role = 'assistant'}) =>
    AgentItem(itemId: 'i1', kind: 'message', role: role, text: text);

Future<void> _pump(WidgetTester tester, Widget child) {
  // MessageRow needs both a pinned "now" (its meta row reads nowMinuteProvider)
  // and an ambient selection scope (its SelectableBlock registers with it).
  return tester.pumpWidget(
    ProviderScope(
      overrides: [
        nowMinuteProvider.overrideWith(
          (ref) => Stream.value(DateTime(2026, 7, 3, 12, 5)),
        ),
      ],
      child: MaterialApp(
        home: Scaffold(
          body: TranscriptSelectionScope(
            controller: TranscriptSelectionController(),
            child: AbCarbonScope(child: SelectionArea(child: child)),
          ),
        ),
      ),
    ),
  );
}

void main() {
  setUpAll(() {
    // markdown_widget uses VisibilityDetector which has a debounce timer.
    // Setting updateInterval to zero makes callbacks fire synchronously in
    // tests, preventing the "pending timer" assertion failure on teardown.
    VisibilityDetectorController.instance.updateInterval = Duration.zero;
  });

  testWidgets('assistant message renders TranscriptMarkdown', (tester) async {
    final data = MessageRowData(_item(text: 'hello **world**'), isUser: false);
    await _pump(tester, MessageRow(data: data, rowIndex: 0));
    await tester.pumpAndSettle();

    expect(find.byType(TranscriptMarkdown), findsOneWidget);
    expect(abWidgetsInScope(tester), isEmpty);
  });

  testWidgets(
    'user message renders plain Text on a band with a grey left rule',
    (tester) async {
      final data = MessageRowData(
        _item(text: 'hi there', role: 'user'),
        isUser: true,
      );
      await _pump(tester, MessageRow(data: data, rowIndex: 0));
      await tester.pumpAndSettle();

      expect(find.byType(TranscriptMarkdown), findsNothing);
      expect(find.text('hi there'), findsOneWidget);

      expect(find.byType(TranscriptBand), findsOneWidget);
      final strong = CarbonTheme.of(
        tester.element(find.byType(TranscriptBand)),
      ).colors.borderStrong01;
      final rules = tester
          .widgetList<DecoratedBox>(
            find.descendant(
              of: find.byType(TranscriptBand),
              matching: find.byType(DecoratedBox),
            ),
          )
          .map((box) => box.decoration)
          .whereType<BoxDecoration>()
          .map((d) => d.border)
          .whereType<BorderDirectional>();
      expect(rules, hasLength(1));
      expect(rules.single.start.color, strong);
      expect(rules.single.start.width, 3);
    },
  );

  testWidgets(
    'long user message (12 lines) shows Show more toggle that expands',
    (tester) async {
      final longText = List.generate(12, (i) => 'line $i').join('\n');
      final data = MessageRowData(
        _item(text: longText, role: 'user'),
        isUser: true,
      );
      await _pump(tester, MessageRow(data: data, rowIndex: 0));
      await tester.pumpAndSettle();

      expect(find.text('Show more'), findsOneWidget);
      expect(find.text('Show less'), findsNothing);

      await tester.tap(find.text('Show more'));
      await tester.pumpAndSettle();

      expect(find.text('Show less'), findsOneWidget);
      expect(find.text('Show more'), findsNothing);
    },
  );

  testWidgets(
    'long single-line user message (no newlines) still shows Show more toggle',
    (tester) async {
      // No newlines, but far past the character budget — must still collapse.
      final longLine = 'x' * 500;
      final data = MessageRowData(
        _item(text: longLine, role: 'user'),
        isUser: true,
      );
      await _pump(tester, MessageRow(data: data, rowIndex: 0));
      await tester.pumpAndSettle();

      expect(find.text('Show more'), findsOneWidget);
    },
  );

  testWidgets('short user message (2 lines) shows no Show more toggle', (
    tester,
  ) async {
    final shortText = 'line 0\nline 1';
    final data = MessageRowData(
      _item(text: shortText, role: 'user'),
      isUser: true,
    );
    await _pump(tester, MessageRow(data: data, rowIndex: 0));
    await tester.pumpAndSettle();

    expect(find.text('Show more'), findsNothing);
    expect(find.text('Show less'), findsNothing);
  });

  testWidgets('user message actions share the timestamp row', (tester) async {
    final data = MessageRowData(
      AgentItem(
        itemId: 'i1',
        kind: 'message',
        role: 'user',
        text: 'can you revert from here?',
      ),
      isUser: true,
      timestamp: DateTime(2026, 7, 3, 12),
    );
    await _pump(tester, MessageRow(data: data, rowIndex: 0, onRevert: () {}));
    await tester.pumpAndSettle();

    final timestampCenter = tester.getCenter(find.text('5 mins ago'));
    final revertCenter = tester.getCenter(
      find.byWidgetPredicate(
        (w) => w is CarbonButton && w.semanticLabel == 'Revert conversation',
      ),
    );

    expect((timestampCenter.dy - revertCenter.dy).abs(), lessThanOrEqualTo(1));
    expect(revertCenter.dx, greaterThan(timestampCenter.dx));
  });

  testWidgets('assistant usage shares the timestamp row', (tester) async {
    final data = MessageRowData(
      _item(text: 'answer'),
      isUser: false,
      timestamp: DateTime(2026, 7, 3, 12),
      usage: const AgentTokenUsage(
        inputTokens: 1500,
        outputTokens: 200,
        totalTokens: 1700,
      ),
    );
    await _pump(tester, MessageRow(data: data, rowIndex: 0));
    await tester.pumpAndSettle();

    final timestampCenter = tester.getCenter(find.text('5 mins ago'));
    final usageCenter = tester.getCenter(
      find.text('1.5k in · 200 out · 1.7k tok'),
    );

    expect((timestampCenter.dy - usageCenter.dy).abs(), lessThanOrEqualTo(1));
    expect(usageCenter.dx, greaterThan(timestampCenter.dx));
  });

  testWidgets('assistant usage renders when timestamp is unknown', (
    tester,
  ) async {
    final data = MessageRowData(
      _item(text: 'answer'),
      isUser: false,
      usage: const AgentTokenUsage(totalTokens: 1700),
    );
    await _pump(tester, MessageRow(data: data, rowIndex: 0));
    await tester.pumpAndSettle();

    expect(find.text('1.7k tok'), findsOneWidget);
  });

  testWidgets('assistant metadata stays single-line at narrow widths', (
    tester,
  ) async {
    final data = MessageRowData(
      _item(text: 'answer'),
      isUser: false,
      timestamp: DateTime(2026, 7, 3, 12),
      usage: const AgentTokenUsage(
        inputTokens: 1500,
        outputTokens: 200,
        totalTokens: 1700,
        cacheReadTokens: 8200,
      ),
    );
    await _pump(
      tester,
      SizedBox(width: 190, child: MessageRow(data: data, rowIndex: 0)),
    );
    await tester.pumpAndSettle();

    expect(find.text('5 mins ago'), findsOneWidget);
    const full = '1.5k in · 200 out · 1.7k tok · 8.2k cached';
    final usageText = tester.widget<Text>(
      find.byWidgetPredicate((w) => w is Text && w.semanticsLabel == full),
    );
    expect(usageText.maxLines, 1);
    // Whole segments only, in their original order: a clipped number reads as
    // a different one.
    final shown = usageText.data!.split(' · ');
    expect(shown.length, lessThan(4));
    expect(full.split(' · ').where(shown.contains).toList(), shown);
    expect(tester.takeException(), isNull);
  });

  // A session-bus thread reuses these same rows rather than growing a screen of
  // its own. These pin the two things that
  // reuse has to get right, and that nothing in the panel's own test can see.
  testWidgets('a rebuild reuses the markdown until the text changes', (
    tester,
  ) async {
    Future<TranscriptMarkdown> pumpRow([String text = 'hi **bold**']) async {
      await _pump(
        tester,
        MessageRow(
          data: MessageRowData(_item(text: text), isUser: false),
          rowIndex: 0,
        ),
      );
      await tester.pumpAndSettle();
      return tester.widget<TranscriptMarkdown>(find.byType(TranscriptMarkdown));
    }

    final first = await pumpRow();
    expect(identical(await pumpRow(), first), isTrue);

    expect(identical(await pumpRow('hi **bold** again'), first), isFalse);
  });
}
