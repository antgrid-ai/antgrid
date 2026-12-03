import 'package:antgrid/design/ab_carbon.dart';
import 'package:antgrid/widgets/carbon_code_style.dart';
import 'package:antgrid/widgets/carbon_diff_stat.dart';
import 'package:antgrid/widgets/diff_viewer.dart';
import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/carbon_guard.dart';

const _diff = '''
@@ -1,3 +1,3 @@
 void main() {
-  print('old');
+  print('new');
 }
@@ -20,2 +20,2 @@
-  final a = 1;
+  final a = 2;
''';

const _binary = 'Binary files a/assets/logo.png and b/assets/logo.png differ';

Future<void> _pump(
  WidgetTester tester, {
  String diff = _diff,
  String path = 'lib/a.dart',
  int additions = 2,
  int deletions = 2,
  Brightness brightness = Brightness.light,
  CarbonDensity density = CarbonDensity.compact,
  double textScale = 1.0,
  double width = 600,
  VoidCallback? onViewFile,
  VoidCallback? onClose,
}) async {
  await tester.pumpWidget(
    MaterialApp(
      theme: ThemeData(brightness: brightness),
      builder: (context, app) => MediaQuery(
        data: MediaQuery.of(
          context,
        ).copyWith(textScaler: TextScaler.linear(textScale)),
        child: app!,
      ),
      home: AbCarbonScope(
        density: density,
        child: Scaffold(
          body: SizedBox(
            width: width,
            height: 400,
            child: DiffViewer(
              path: path,
              gitStatus: 'M',
              diff: diff,
              additions: additions,
              deletions: deletions,
              onViewFile: onViewFile ?? () {},
              onClose: onClose ?? () {},
              onSendToAgent: (context, message) async {},
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

Future<void> _mouseTap(WidgetTester tester, Offset at, {int buttons = kPrimaryButton}) async {
  final gesture = await tester.startGesture(
    at,
    kind: PointerDeviceKind.mouse,
    buttons: buttons,
  );
  await gesture.up();
}

Future<void> _settleMenu(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 300));
}

void main() {
  testWidgets('loaded diff has no Ab widgets in scope', (tester) async {
    await _pump(tester);

    expect(find.text('@@ -1,3 +1,3 @@'), findsOneWidget);
    expect(abWidgetsInScope(tester), isEmpty);
  });

  testWidgets('empty diff has no Ab widgets in scope', (tester) async {
    await _pump(tester, diff: '', additions: 0, deletions: 0);

    expect(find.text('No changes'), findsOneWidget);
    expect(abWidgetsInScope(tester), isEmpty);
  });

  testWidgets('binary placeholder has no Ab widgets in scope', (tester) async {
    await _pump(
      tester,
      diff: _binary,
      path: 'assets/logo.png',
      additions: 0,
      deletions: 0,
    );

    expect(find.text('Binary file changed: logo.png'), findsOneWidget);
    expect(abWidgetsInScope(tester), isEmpty);
  });

  for (final brightness in Brightness.values) {
    for (final density in CarbonDensity.values) {
      testWidgets('clean guard, ${brightness.name} ${density.name}', (
        tester,
      ) async {
        await _pump(tester, brightness: brightness, density: density);

        expect(abWidgetsInScope(tester), isEmpty);
        expect(tester.takeException(), isNull);
      });
    }
  }

  testWidgets('header actions call back', (tester) async {
    var viewed = 0;
    var closed = 0;
    await _pump(
      tester,
      onViewFile: () => viewed++,
      onClose: () => closed++,
    );

    await tester.tap(find.byType(CarbonLink));
    await tester.tap(_iconButton('Close diff'));
    await tester.pump();

    expect(viewed, 1);
    expect(closed, 1);
  });

  testWidgets('header shows the stat and swaps the link for an icon when narrow', (
    tester,
  ) async {
    await _pump(tester);
    expect(find.byType(CarbonDiffStat), findsOneWidget);
    expect(find.byType(CarbonLink), findsOneWidget);

    await _pump(tester, width: 300);
    expect(find.byType(CarbonLink), findsNothing);
    expect(find.byType(CarbonDiffStat), findsNothing);
    expect(_iconButton('View file'), findsOneWidget);
  });

  testWidgets('narrow touch pane at 2.0 text scale does not overflow', (
    tester,
  ) async {
    await _pump(
      tester,
      density: CarbonDensity.touch,
      width: 256,
      textScale: 2.0,
      additions: 1234,
      deletions: 567,
    );

    expect(tester.takeException(), isNull);
    expect(_iconButton('Close diff'), findsOneWidget);
  });

  testWidgets('code rows use the Carbon code style', (tester) async {
    await _pump(tester);

    final style = CarbonCodeStyle.of(tester.element(find.byType(DiffViewer)));
    final line = tester.widget<Text>(
      find.byWidgetPredicate(
        (w) =>
            w is Text &&
            (w.textSpan?.toPlainText() ?? '').startsWith('  print(\'new\')'),
      ),
    );
    expect(line.textSpan!.style!.fontFamily, style.text.fontFamily);
    expect(line.textSpan!.style!.fontSize, style.text.fontSize);
  });

  testWidgets('line numbers start at the header text inset', (tester) async {
    await _pump(tester);

    final viewer = tester.getTopLeft(find.byType(DiffViewer)).dx;
    final hunk = tester.getTopLeft(find.text('@@ -1,3 +1,3 @@')).dx;
    expect(hunk - viewer, CarbonSpacing.spacing04);

    // The gutter box itself, not its right-aligned digits, so the check does
    // not depend on font metrics.
    final gutter = find
        .ancestor(of: find.text('1').first, matching: find.byType(SizedBox))
        .first;
    expect(tester.getTopLeft(gutter).dx - viewer, CarbonSpacing.spacing04);
  });

  testWidgets('every row has the same extent at 1.0 and 2.0 text scale', (
    tester,
  ) async {
    for (final scale in [1.0, 2.0]) {
      await _pump(tester, textScale: scale);

      final style = CarbonCodeStyle.of(tester.element(find.byType(DiffViewer)));
      final expected =
          style.lineHeight(TextScaler.linear(scale)) + CarbonSpacing.spacing02;
      final list = tester.widget<ListView>(find.byType(ListView));
      expect(list.itemExtent, closeTo(expected, 0.001));
      expect(tester.takeException(), isNull);
    }
  });

  testWidgets('selection takes Carbon colours', (tester) async {
    await _pump(tester);

    expect(selectionStyleViolations(tester), isEmpty);
  });

  testWidgets('a touch long-press shows the Carbon menu with Send to agent', (
    tester,
  ) async {
    await _pump(tester);

    await tester.longPress(find.textContaining("print('new')"));
    await _settleMenu(tester);

    expect(platformSelectionToolbars(), isEmpty);
    expect(find.text('Copy'), findsOneWidget);
    expect(find.text('Send to agent'), findsOneWidget);
    expect(find.text('Send to Agent'), findsNothing);
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  testWidgets('a desktop secondary click on a selection shows the Carbon '
      'menu', (tester) async {
    await _pump(tester);
    final line = find.textContaining("print('new')");
    // A right click inside a selection keeps it; one outside would collapse
    // it and leave nothing to copy.
    final drag = await tester.startGesture(
      tester.getTopLeft(line) + const Offset(2, 4),
      kind: PointerDeviceKind.mouse,
    );
    await tester.pump();
    await drag.moveTo(tester.getTopLeft(line) + const Offset(60, 4));
    await tester.pump();
    await drag.up();
    await tester.pump();
    // The line's box runs past its glyphs, so click near the start to land
    // on selected text.
    await _mouseTap(
      tester,
      tester.getTopLeft(line) + const Offset(20, 4),
      buttons: kSecondaryMouseButton,
    );
    await _settleMenu(tester);

    expect(platformSelectionToolbars(), isEmpty);
    expect(find.text('Copy'), findsOneWidget);
    expect(find.text('Send to agent'), findsOneWidget);
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

  testWidgets('Send to agent runs the comment flow', (tester) async {
    await _pump(tester);

    await tester.longPress(find.textContaining("print('new')"));
    await _settleMenu(tester);
    await tester.tap(find.text('Send to agent'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump(const Duration(milliseconds: 300));

    expect(find.text('Add a comment (optional)'), findsOneWidget);
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));
}

Finder _iconButton(String label) => find.byWidgetPredicate(
  (w) => w is CarbonButton && w.semanticLabel == label,
);
