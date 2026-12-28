import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:antgrid/design/ab_carbon.dart';
import 'package:antgrid/widgets/transcript/file_mention_suggestions.dart';

// Matching and ranking both moved bridge-side (`file:find` — see the
// [FileMention] typedef's doc comment); this widget is now pure display +
// tap over whatever entries it is handed, plus the loading/no-match/inactive
// states nothing else in the mention flow can show on its own.
void main() {
  Widget buildTestWidget({
    List<FileMention> entries = const [],
    int selectedIndex = 0,
    bool visible = true,
    bool loading = false,
    String? error,
    void Function(FileMention)? onPick,
  }) {
    return MaterialApp(
      home: AbCarbonScope(
        child: Scaffold(
          body: FileMentionSuggestions(
            entries: entries,
            selectedIndex: selectedIndex,
            onPick: onPick ?? (_) {},
            visible: visible,
            loading: loading,
            error: error,
          ),
        ),
      ),
    );
  }

  group('FileMentionSuggestions', () {
    testWidgets('renders nothing when not visible, even with entries', (
      tester,
    ) async {
      await tester.pumpWidget(
        buildTestWidget(
          visible: false,
          entries: const [(path: 'README.md', isDir: false)],
        ),
      );

      expect(find.text('README.md'), findsNothing);
    });

    testWidgets('shows a searching status row while loading with no entries yet', (
      tester,
    ) async {
      await tester.pumpWidget(buildTestWidget(loading: true, entries: const []));

      expect(find.text('Searching…'), findsOneWidget);
      expect(find.byType(CarbonInlineLoading), findsOneWidget);
    });

    testWidgets('shows the failure instead of no-match when the search broke', (
      tester,
    ) async {
      await tester.pumpWidget(buildTestWidget(error: 'timed out'));

      expect(find.text("Couldn't search files. Keep typing to try again."),
        findsOneWidget);
      expect(find.text('No matching files'), findsNothing);
    });

    testWidgets('shows a no-match status row once search settles empty', (
      tester,
    ) async {
      await tester.pumpWidget(
        buildTestWidget(loading: false, entries: const []),
      );

      expect(find.text('No matching files'), findsOneWidget);
    });

    testWidgets('renders a file entry bare and a directory entry with a trailing slash', (
      tester,
    ) async {
      await tester.pumpWidget(
        buildTestWidget(
          entries: const [
            (path: 'lib/main.dart', isDir: false),
            (path: 'lib/src', isDir: true),
          ],
        ),
      );

      expect(find.text('lib/main.dart'), findsOneWidget);
      expect(find.text('lib/src/'), findsOneWidget);
    });

    testWidgets('dims the directory part and keeps the name primary', (
      tester,
    ) async {
      await tester.pumpWidget(
        buildTestWidget(entries: const [(path: 'lib/main.dart', isDir: false)]),
      );

      final text = tester.widget<Text>(find.text('lib/main.dart'));
      final spans = (text.textSpan! as TextSpan).children!.cast<TextSpan>();
      expect(spans.map((s) => s.text), ['lib/', 'main.dart']);
      expect(spans[0].style!.color, isNot(spans[1].style!.color));
      expect(spans[1].style!.fontFamily, endsWith('IBM Plex Mono'));
    });

    testWidgets('tapping a row picks that entry', (tester) async {
      FileMention? picked;
      await tester.pumpWidget(
        buildTestWidget(
          entries: const [
            (path: 'README.md', isDir: false),
            (path: 'lib', isDir: true),
          ],
          onPick: (e) => picked = e,
        ),
      );

      await tester.tap(find.text('lib/'));
      expect(picked, (path: 'lib', isDir: true));
    });
  });
}
