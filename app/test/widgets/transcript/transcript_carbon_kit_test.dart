import 'dart:ui' show PointerDeviceKind, Tristate;

import 'package:antgrid/design/ab_carbon.dart';
import 'package:antgrid/design/ab_tokens.dart';
import 'package:antgrid/widgets/transcript/transcript_carbon_kit.dart';
import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../helpers/carbon_guard.dart';

Future<void> _pump(
  WidgetTester tester,
  Widget child, {
  CarbonDensity density = CarbonDensity.compact,
}) => tester.pumpWidget(
  MaterialApp(
    theme: ThemeData.dark(),
    home: AbCarbonScope(
      density: density,
      child: Scaffold(
        body: Align(
          alignment: Alignment.topLeft,
          child: SizedBox(width: 400, child: child),
        ),
      ),
    ),
  ),
);

Widget _row({
  bool? expanded,
  VoidCallback? onTap,
  TranscriptChevronPlacement chevron = TranscriptChevronPlacement.trailing,
  Widget? leading,
}) => TranscriptDisclosureRow(
  title: const Text('Read file'),
  leading: leading,
  expanded: expanded,
  onTap: onTap,
  chevron: chevron,
  trailing: const [Text('status')],
);

void main() {
  group('TranscriptDisclosureRow', () {
    testWidgets('is 32 high on compact density', (tester) async {
      await _pump(tester, _row(onTap: () {}));
      expect(tester.getSize(find.byType(TranscriptDisclosureRow)).height, 32);
    });

    testWidgets('is the touch target high on touch density', (tester) async {
      await _pump(tester, _row(onTap: () {}), density: CarbonDensity.touch);
      expect(tester.getSize(find.byType(TranscriptDisclosureRow)).height, 44);
    });

    testWidgets('holds no Ab widget', (tester) async {
      await _pump(tester, _row(expanded: false, onTap: () {}));
      expect(abWidgetsInScope(tester), isEmpty);
    });

    testWidgets('tap and Enter both activate', (tester) async {
      var taps = 0;
      final node = FocusNode();
      addTearDown(node.dispose);
      await _pump(
        tester,
        TranscriptDisclosureRow(
          title: const Text('Read file'),
          expanded: false,
          onTap: () => taps++,
          focusNode: node,
        ),
      );
      await tester.tap(find.text('Read file'));
      expect(taps, 1);

      node.requestFocus();
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      expect(taps, 2);
      await tester.sendKeyEvent(LogicalKeyboardKey.space);
      expect(taps, 3);
    });

    testWidgets('reports expanded and collapsed state', (tester) async {
      final handle = tester.ensureSemantics();
      Tristate expandedOf() => tester
          .getSemantics(find.byType(CarbonInteraction))
          .flagsCollection
          .isExpanded;
      await _pump(tester, _row(expanded: true, onTap: () {}));
      expect(expandedOf(), Tristate.isTrue);
      await _pump(tester, _row(expanded: false, onTap: () {}));
      expect(expandedOf(), Tristate.isFalse);
      await _pump(tester, _row(onTap: () {}));
      expect(expandedOf(), Tristate.none);
      handle.dispose();
    });

    testWidgets('a semanticLabel names the row', (tester) async {
      final handle = tester.ensureSemantics();
      await _pump(
        tester,
        TranscriptDisclosureRow(
          title: const Text('Read file'),
          semanticLabel: 'Read lib/main.dart',
          expanded: false,
          onTap: () {},
        ),
      );
      expect(find.bySemanticsLabel('Read lib/main.dart'), findsOneWidget);
      handle.dispose();
    });

    testWidgets('draws no chevron when not expandable', (tester) async {
      await _pump(tester, _row(onTap: () {}));
      expect(find.byType(AnimatedRotation), findsNothing);
    });

    testWidgets('chevron points up when expanded', (tester) async {
      await _pump(tester, _row(expanded: true, onTap: () {}));
      expect(tester.widget<AnimatedRotation>(find.byType(AnimatedRotation)).turns, 0.5);
      await _pump(tester, _row(expanded: false, onTap: () {}));
      expect(tester.widget<AnimatedRotation>(find.byType(AnimatedRotation)).turns, 0);
    });

    testWidgets('trailing chevron sits after the title, leading before', (
      tester,
    ) async {
      await _pump(tester, _row(expanded: false, onTap: () {}));
      final title = tester.getCenter(find.text('Read file')).dx;
      final status = tester.getCenter(find.text('status')).dx;
      var chevron = tester.getCenter(find.byType(AnimatedRotation)).dx;
      expect(chevron, greaterThan(title));
      expect(chevron, lessThan(status));

      await _pump(
        tester,
        _row(
          expanded: false,
          onTap: () {},
          chevron: TranscriptChevronPlacement.leading,
        ),
      );
      chevron = tester.getCenter(find.byType(AnimatedRotation)).dx;
      expect(chevron, lessThan(tester.getCenter(find.text('Read file')).dx));
    });

    testWidgets('title ellipsizes inside the row without overflow', (
      tester,
    ) async {
      await _pump(
        tester,
        TranscriptDisclosureRow(
          title: Text('x' * 400, maxLines: 1, overflow: TextOverflow.ellipsis),
          expanded: false,
          onTap: () {},
          trailing: const [Text('status')],
        ),
      );
      expect(tester.takeException(), isNull);
    });
  });

  group('TranscriptStatusIcon', () {
    CarbonIconIndicator indicator(WidgetTester tester) =>
        tester.widget<CarbonIconIndicator>(find.byType(CarbonIconIndicator));

    testWidgets('running is a 16px spinner named Running', (tester) async {
      final handle = tester.ensureSemantics();
      await _pump(tester, const TranscriptStatusIcon('running'));
      expect(tester.widget<CarbonSpinner>(find.byType(CarbonSpinner)).size, 16);
      expect(find.byType(CarbonIconIndicator), findsNothing);
      expect(find.bySemanticsLabel('Running'), findsOneWidget);
      handle.dispose();
    });

    const cases = {
      'error': (CarbonIconIndicatorKind.failed, 'Failed'),
      'cancelled': (CarbonIconIndicatorKind.incomplete, 'Cancelled'),
      'completed': (CarbonIconIndicatorKind.succeeded, 'Done'),
    };
    for (final entry in cases.entries) {
      testWidgets('${entry.key} maps to ${entry.value.$1.name}', (tester) async {
        final handle = tester.ensureSemantics();
        await _pump(
          tester,
          Align(
            alignment: Alignment.topLeft,
            child: TranscriptStatusIcon(entry.key),
          ),
        );
        expect(indicator(tester).kind, entry.value.$1);
        expect(indicator(tester).compact, isTrue);
        expect(find.bySemanticsLabel(entry.value.$2), findsOneWidget);
        expect(tester.getSize(find.byType(TranscriptStatusIcon)), const Size(16, 16));
        handle.dispose();
      });
    }

    testWidgets('anything else draws nothing', (tester) async {
      await _pump(
        tester,
        const Align(
          alignment: Alignment.topLeft,
          child: TranscriptStatusIcon('pending'),
        ),
      );
      expect(find.byType(CarbonIconIndicator), findsNothing);
      expect(find.byType(CarbonSpinner), findsNothing);
      expect(tester.getSize(find.byType(TranscriptStatusIcon)), Size.zero);
    });
  });

  group('TranscriptPlanStatusIcon', () {
    for (final entry in {
      'completed': CarbonIconIndicatorKind.succeeded,
      'running': CarbonIconIndicatorKind.inProgress,
      'pending': CarbonIconIndicatorKind.notStarted,
      'other': CarbonIconIndicatorKind.notStarted,
    }.entries) {
      testWidgets('${entry.key} maps to ${entry.value.name}', (tester) async {
        await _pump(tester, TranscriptPlanStatusIcon(entry.key));
        expect(
          tester
              .widget<CarbonIconIndicator>(find.byType(CarbonIconIndicator))
              .kind,
          entry.value,
        );
      });
    }
  });

  group('TranscriptBand', () {
    testWidgets('fills with the layer colour and steps the layer', (
      tester,
    ) async {
      late int inner;
      late CarbonThemeData theme;
      await _pump(
        tester,
        TranscriptBand(
          child: Builder(
            builder: (context) {
              inner = CarbonLayer.of(context);
              theme = CarbonTheme.of(context);
              return const Text('body');
            },
          ),
        ),
      );
      expect(inner, 2);
      final fill = tester
          .widgetList<DecoratedBox>(
            find.descendant(
              of: find.byType(TranscriptBand),
              matching: find.byType(DecoratedBox),
            ),
          )
          .map((d) => d.decoration)
          .whereType<BoxDecoration>()
          .firstWhere((d) => d.color != null);
      expect(fill.color, theme.layer(1));
    });
  });

  group('TranscriptHoverReveal', () {
    testWidgets('reveals while hovered and hides again on exit', (
      tester,
    ) async {
      await _pump(
        tester,
        TranscriptHoverReveal(
          builder: (context, revealed) =>
              SizedBox(height: 40, child: Text(revealed ? 'on' : 'off')),
        ),
      );
      expect(find.text('off'), findsOneWidget);

      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: const Offset(900, 500));
      addTearDown(mouse.removePointer);
      await mouse.moveTo(tester.getCenter(find.byType(TranscriptHoverReveal)));
      await tester.pump();
      expect(find.text('on'), findsOneWidget);

      await mouse.moveTo(const Offset(900, 500));
      await tester.pump();
      expect(find.text('off'), findsOneWidget);
    });

    testWidgets('reveals while focus is inside and hides when it leaves', (
      tester,
    ) async {
      final inner = FocusNode(debugLabel: 'inner');
      addTearDown(inner.dispose);
      await _pump(
        tester,
        TranscriptHoverReveal(
          builder: (context, revealed) => Focus(
            focusNode: inner,
            child: Text(revealed ? 'on' : 'off'),
          ),
        ),
      );
      expect(find.text('off'), findsOneWidget);

      inner.requestFocus();
      await tester.pumpAndSettle();
      expect(find.text('on'), findsOneWidget);

      inner.unfocus();
      await tester.pumpAndSettle();
      expect(find.text('off'), findsOneWidget);
    });
  });

  group('transcriptProseStyle', () {
    for (final (density, size) in [
      (CarbonDensity.touch, AbTokens.appleBody),
      (CarbonDensity.compact, AbTokens.transcriptDesktopProse),
    ]) {
      testWidgets('$density sets $size on the 24pt line', (tester) async {
        late TextStyle style;
        late CarbonThemeData theme;
        await _pump(
          tester,
          Builder(
            builder: (context) {
              style = transcriptProseStyle(context);
              theme = CarbonTheme.of(context);
              return Text('one line', style: style);
            },
          ),
          density: density,
        );
        expect(style.fontSize, size);
        expect(style.color, theme.colors.textPrimary);
        expect(style.letterSpacing, 0);
        expect(
          tester.getSize(find.text('one line')).height,
          closeTo(AbTokens.transcriptProseLine, 0.5),
        );
      });
    }
  });
}
