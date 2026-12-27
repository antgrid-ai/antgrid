import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:antgrid/design/ab_carbon.dart';
import 'package:antgrid/widgets/carbon_empty_state.dart';
import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:antgrid/models/file_tree_models.dart';
import 'package:antgrid/widgets/file_content_viewer.dart';
import 'package:re_editor/re_editor.dart';

import '../helpers/pump_until.dart';

void main() {
  Widget buildTestWidget({
    FileContent? fileContent,
    bool isLoading = false,
    String? selectedFilePath,
    bool fileWasModified = false,
    VoidCallback? onRefreshContent,
    VoidCallback? onClose,
  }) {
    return ProviderScope(
      child: MaterialApp(
        home: Scaffold(
          body: AbCarbonScope(
            child: FileContentViewer(
              fileContent: fileContent,
              isLoading: isLoading,
              selectedFilePath: selectedFilePath,
              fileWasModified: fileWasModified,
              onRefreshContent: onRefreshContent,
              onClose: onClose,
            ),
          ),
        ),
      ),
    );
  }

  group('FileContentViewer', () {
    testWidgets('shows loading indicator when isLoading is true', (
      tester,
    ) async {
      await tester.pumpWidget(buildTestWidget(isLoading: true));
      expect(find.byType(CarbonLoading), findsOneWidget);
    });

    testWidgets('shows "Select a file to view" when content is null', (
      tester,
    ) async {
      await tester.pumpWidget(buildTestWidget());
      expect(find.text('Select a file to view'), findsOneWidget);
    });

    testWidgets('shows deleted message for "not found" error', (tester) async {
      bool closeCalled = false;
      await tester.pumpWidget(
        buildTestWidget(
          fileContent: const FileContent(
            path: 'src/deleted.dart',
            size: 0,
            error: 'File not found',
          ),
          onClose: () => closeCalled = true,
        ),
      );

      expect(find.byType(CarbonEmptyState), findsOneWidget);
      expect(find.text('This file was deleted'), findsOneWidget);

      // Tap close button
      await tester.tap(find.text('Close'));
      expect(closeCalled, isTrue);
    });

    testWidgets('shows file name in header when content is available', (
      tester,
    ) async {
      await tester.pumpWidget(
        buildTestWidget(
          fileContent: const FileContent(
            path: 'lib/main.dart',
            content: 'void main() {}',
            size: 15,
          ),
        ),
      );

      expect(find.text('main.dart'), findsOneWidget);
    });

    testWidgets('shows modified banner when fileWasModified is true', (
      tester,
    ) async {
      await tester.pumpWidget(
        buildTestWidget(
          fileContent: const FileContent(
            path: 'lib/main.dart',
            content: 'void main() {}',
            size: 15,
          ),
          fileWasModified: true,
        ),
      );

      expect(find.text('File changed externally'), findsOneWidget);
      expect(find.text('Refresh'), findsOneWidget);
    });

    testWidgets('does not show modified banner when fileWasModified is false', (
      tester,
    ) async {
      await tester.pumpWidget(
        buildTestWidget(
          fileContent: const FileContent(
            path: 'lib/main.dart',
            content: 'void main() {}',
            size: 15,
          ),
          fileWasModified: false,
        ),
      );

      expect(find.text('File changed externally'), findsNothing);
    });

    testWidgets('shows generic error for non-deleted errors', (tester) async {
      await tester.pumpWidget(
        buildTestWidget(
          fileContent: const FileContent(
            path: 'binary.bin',
            size: 1024,
            error: 'Path traversal denied',
          ),
        ),
      );

      expect(
        find.text(
          "This file is outside the project, so it can't be opened here.",
        ),
        findsOneWidget,
      );
      expect(find.textContaining('traversal'), findsNothing);
      expect(find.byType(CarbonNotification), findsOneWidget);
    });

    group('find bar', () {
      // Focus falls back to the editor when the bar closes, which arms its
      // cursor-blink timer. Unmounting instead trips a use-after-dispose in
      // re_editor's blink controller, so take focus away to stop the blink.
      Future<void> releaseEditorFocus(WidgetTester tester) async {
        FocusManager.instance.primaryFocus?.unfocus();
        await tester.pump(const Duration(milliseconds: 200));
      }

      Future<void> openFind(WidgetTester tester) async {
        await tester.pumpWidget(
          buildTestWidget(
            selectedFilePath: 'a.txt',
            fileContent: const FileContent(
              path: 'a.txt',
              content: 'alpha\nbeta\nalpha',
              size: 16,
            ),
          ),
        );
        await tester.pumpUntil(
          () => find.byType(CarbonLoading).evaluate().isEmpty,
          reason: 'the editor to become interactive',
        );
        await tester.tap(find.bySemanticsLabel('Search in file'));
        await tester.pump();
        await tester.pump();
        expect(find.byType(CarbonSearch), findsOneWidget);
      }

      testWidgets('Escape with an empty field closes it', (tester) async {
        await openFind(tester);

        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pump();

        expect(find.byType(CarbonSearch), findsNothing);
        await releaseEditorFocus(tester);
      });

      // CarbonSearch spends Escape on clearing a typed query, so the bar
      // stayed open for the first press.
      testWidgets('Escape with a query typed closes it in one press', (
        tester,
      ) async {
        await openFind(tester);
        await tester.enterText(find.byType(EditableText), 'alpha');
        await tester.pump();

        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pump();

        expect(find.byType(CarbonSearch), findsNothing);
        await releaseEditorFocus(tester);
      });
    });
  });

  group('FileContentViewer scrolling', () {
    const longLine =
        "final String greeting = 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
        "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbcccccccccccccccccccccccccccc';";
    final wideFile = FileContent(
      path: 'lib/a.dart',
      size: 100,
      content: List.generate(60, (i) => '$longLine // $i').join('\n'),
    );

    Widget host() => ProviderScope(
      child: MaterialApp(
        home: Scaffold(
          body: Center(
            child: SizedBox(
              width: 400,
              height: 300,
              child: AbCarbonScope(
                child: FileContentViewer(
                  fileContent: wideFile,
                  selectedFilePath: 'lib/a.dart',
                ),
              ),
            ),
          ),
        ),
      ),
    );

    ScrollPosition axis(WidgetTester tester, AxisDirection direction) => tester
        .state<ScrollableState>(
          find.byWidgetPredicate(
            (w) => w is Scrollable && w.axisDirection == direction,
          ),
        )
        .position;

    // The editor auto-scrolls when a SELECTION drag reaches past the viewport.
    // Armed on any drag, that turned reading a long line near the top or the
    // bottom of the pane into a fast vertical scroll: the file ran away
    // upwards under a gesture that asked to go sideways.
    testWidgets('a sideways drag near the edge does not scroll vertically', (
      tester,
    ) async {
      await tester.pumpWidget(host());
      await tester.pumpUntil(
        () => find.byType(CarbonLoading).evaluate().isEmpty,
        reason: 'the highlighted editor to become interactive',
      );

      // Parked mid-file, so an upward auto-scroll has somewhere to go —
      // at offset zero this test could not fail.
      axis(tester, AxisDirection.down).jumpTo(200);
      await tester.pump();

      final rect = tester.getRect(find.byType(CodeEditor));
      final gesture = await tester.startGesture(
        Offset(rect.left + 200, rect.top + 15),
        kind: PointerDeviceKind.touch,
      );
      for (var i = 0; i < 10; i++) {
        await gesture.moveBy(const Offset(-16, 0));
        await tester.pump(const Duration(milliseconds: 16));
      }
      await gesture.up();
      await tester.pumpAndSettle();

      expect(axis(tester, AxisDirection.right).pixels, greaterThan(0));
      expect(axis(tester, AxisDirection.down).pixels, 200);
    });

    // The line-number gutter is inside the editor's vertical scrollable but
    // outside its horizontal one, so a sideways scroll landing on it had only
    // the vertical axis to go to.
    testWidgets('a sideways scroll over the line numbers stays sideways', (
      tester,
    ) async {
      await tester.pumpWidget(host());
      await tester.pumpUntil(
        () => find.byType(CarbonLoading).evaluate().isEmpty,
        reason: 'the highlighted editor to become interactive',
      );

      final rect = tester.getRect(find.byType(CodeEditor));
      final pointer = TestPointer(1, PointerDeviceKind.mouse);
      await tester.sendEventToBinding(
        pointer.hover(Offset(rect.left + 8, rect.center.dy)),
      );
      await tester.sendEventToBinding(pointer.scroll(const Offset(60, 6)));
      await tester.pumpAndSettle();

      expect(axis(tester, AxisDirection.right).pixels, greaterThan(0));
      expect(axis(tester, AxisDirection.down).pixels, 0);
    });

    // A long line gives no other cue that it runs off screen, so the
    // horizontal thumb must be up before anyone scrolls, on every platform.
    testWidgets('both scrollbars are pinned visible before any scroll', (
      tester,
    ) async {
      await tester.pumpWidget(host());
      await tester.pumpUntil(
        () => find.byType(CarbonLoading).evaluate().isEmpty,
        reason: 'the highlighted editor to become interactive',
      );
      await tester.pump();

      final bars = tester
          .widgetList<RawScrollbar>(find.byType(RawScrollbar))
          .toList();
      expect(
        bars.map((b) => b.scrollbarOrientation),
        containsAll([ScrollbarOrientation.bottom, ScrollbarOrientation.right]),
      );
      expect(bars.every((b) => b.thumbVisibility == true), isTrue);
    }, variant: TargetPlatformVariant.all());
  });

  // A jump to a printed line marks it, placed from re_editor's own record of
  // where each visible line is drawn. That record is published from inside
  // re_editor's layout pass, so anything that REBUILDS in response throws
  // "Build scheduled during frame" — which is how the mark first failed to
  // appear for a file that was not already open.
  group('line mark', () {
    final content = FileContent(
      path: 'notes.txt',
      content: [for (var i = 1; i <= 300; i++) 'line $i'].join('\n'),
      size: 3000,
    );

    Widget host({FileContent? fileContent, int? searchLine}) => ProviderScope(
      child: MaterialApp(
        home: Scaffold(
          body: AbCarbonScope(
            child: FileContentViewer(
              fileContent: fileContent,
              isLoading: false,
              selectedFilePath: 'notes.txt',
              searchLine: searchLine,
            ),
          ),
        ),
      ),
    );

    final mark = find.byWidgetPredicate(
      (w) =>
          w is CustomPaint &&
          w.painter.runtimeType.toString() == '_LineMarkPainter',
    );
    final markColor = CarbonThemeData.forBrightness(
      Brightness.light,
    ).colors.interactive.withValues(alpha: 0.18);

    testWidgets('a file opened at a line marks that line', (tester) async {
      await tester.pumpWidget(host());
      await tester.pumpWidget(host(fileContent: content, searchLine: 200));
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(mark, findsOneWidget);
      expect(tester.renderObject(mark), paints..rect(color: markColor));
    });

    testWidgets('a press in the editor clears the mark', (tester) async {
      await tester.pumpWidget(host(fileContent: content, searchLine: 200));
      await tester.pumpAndSettle();
      expect(mark, findsOneWidget);

      await tester.tap(find.byType(CodeEditor));
      await tester.pumpAndSettle();

      expect(mark, findsNothing);
    });
  });
}
