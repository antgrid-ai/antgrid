import 'package:antgrid/design/ab_carbon.dart';
import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:antgrid/models/file_tree_models.dart';
import 'package:antgrid/widgets/pdf_viewer.dart';
import 'package:pdfrx/pdfrx.dart' show PdfViewer;

Widget _scope(BuildContext context, Widget? child) =>
    AbCarbonScope(child: child!);

void main() {
  testWidgets('shows fallback on bad base64', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
          builder: _scope,
        home: Scaffold(
          body: FilePdfViewer(
            content: const FileContent(
              path: 'a.pdf',
              content: '!!!not-base64!!!',
              size: 5,
              encoding: 'base64',
              mimeType: 'application/pdf',
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    expect(find.text('a.pdf'), findsOneWidget);
    expect(find.textContaining("Couldn't render"), findsOneWidget);
  });

  // Native pdfium is unavailable under flutter test, so this reads what the
  // viewer was configured with rather than what it paints.
  testWidgets('selection is a translucent wash and a context menu builder '
      'is installed', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        builder: _scope,
        home: Scaffold(
          body: FilePdfViewer(
            content: const FileContent(
              path: 'a.pdf',
              content: 'JVBERi0xLjQK',
              size: 9,
              encoding: 'base64',
              mimeType: 'application/pdf',
            ),
          ),
        ),
      ),
    );
    await tester.pump();

    final viewer = find.byType(PdfViewer);
    expect(viewer, findsOneWidget);
    final selection = Theme.of(
      tester.element(viewer),
    ).textSelectionTheme.selectionColor;
    final interactive = CarbonTheme.of(
      tester.element(viewer),
    ).colors.interactive;
    expect(selection, isNotNull);
    expect(selection!.a, lessThan(1));
    expect(selection, interactive.withValues(alpha: 0.3));
    expect(tester.widget<PdfViewer>(viewer).params.buildContextMenu, isNotNull);
  });
}
