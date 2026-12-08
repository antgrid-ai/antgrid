import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:visibility_detector/visibility_detector.dart';
import 'package:antgrid/design/ab_carbon.dart';
import 'package:antgrid/widgets/transcript/markdown_body.dart';

import '../../helpers/carbon_guard.dart';

const _data = 'hi **bold**\n\n```dart\nfinal x = 1;\n```';

Future<void> _pump(
  WidgetTester tester, {
  CarbonDensity density = CarbonDensity.compact,
  String data = _data,
}) => tester.pumpWidget(
  ProviderScope(
    child: MaterialApp(
      home: Scaffold(
        body: AbCarbonScope(
          density: density,
          child: SingleChildScrollView(child: TranscriptMarkdown(data: data)),
        ),
      ),
    ),
  ),
);

final _copyButton = find.byWidgetPredicate(
  (w) => w is CarbonButton && w.semanticLabel == 'Copy',
);

bool _copyVisible(WidgetTester tester) => tester
    .widget<Visibility>(
      find.ancestor(of: _copyButton, matching: find.byType(Visibility)).first,
    )
    .visible;

void main() {
  setUpAll(() {
    // markdown_widget uses VisibilityDetector which has a debounce timer.
    // Setting updateInterval to zero makes callbacks fire synchronously in
    // tests, preventing the "pending timer" assertion failure on teardown.
    VisibilityDetectorController.instance.updateInterval = Duration.zero;
  });

  testWidgets('renders prose text and gives code fences a copy button', (
    tester,
  ) async {
    await _pump(tester);
    await tester.pumpAndSettle();

    expect(find.textContaining('hi', findRichText: true), findsWidgets);
    expect(_copyButton, findsOneWidget);
    expect(abWidgetsInScope(tester), isEmpty);
  });

  testWidgets('desktop reveals the fence copy button on hover', (tester) async {
    await _pump(tester);
    await tester.pumpAndSettle();

    expect(_copyVisible(tester), isFalse);

    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    addTearDown(mouse.removePointer);
    await mouse.addPointer(location: Offset.zero);
    await mouse.moveTo(
      tester.getCenter(
        find.textContaining('final', findRichText: true).first,
      ),
    );
    await tester.pump();

    expect(_copyVisible(tester), isTrue);
  });

  testWidgets('touch always shows the fence copy button', (tester) async {
    await _pump(tester, density: CarbonDensity.touch);
    await tester.pumpAndSettle();

    expect(_copyButton, findsOneWidget);
    expect(
      find.ancestor(of: _copyButton, matching: find.byType(Visibility)),
      findsNothing,
    );
  });

  testWidgets('task list items draw Carbon markers, not Material icons', (
    tester,
  ) async {
    await _pump(tester, data: '- [x] done\n- [ ] todo');
    await tester.pumpAndSettle();

    expect(find.byType(Icon), findsNothing);
    expect(find.byType(CarbonIcon), findsNWidgets(2));
  });
}
