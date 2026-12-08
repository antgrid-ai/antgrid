import 'dart:typed_data';

import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:antgrid/design/ab_carbon.dart';
import 'package:antgrid/design/ab_theme.dart';
import 'package:antgrid/widgets/attach_progress.dart';
import 'package:antgrid/widgets/transcript/composer/composer_attachments.dart';
import 'package:flutter/material.dart';

void main() {
  group('appendAttachmentPaths', () {
    test('no paths → text unchanged', () {
      expect(appendAttachmentPaths('hello', const []), 'hello');
    });
    test('appends one line per path after a blank line', () {
      expect(
        appendAttachmentPaths('fix this', const ['/a/b.png', '/a/c.txt']),
        'fix this\n\nAttached file: /a/b.png\nAttached file: /a/c.txt',
      );
    });
    test('attachments-only send: empty text yields just the block', () {
      expect(
        appendAttachmentPaths('', const ['/a/b.png']),
        'Attached file: /a/b.png',
      );
    });
  });

  group('ComposerAttachmentChips', () {
    Widget host(
      List<ComposerAttachment> attachments, {
      void Function(ComposerAttachment)? onRemove,
      void Function(ComposerAttachment)? onRetry,
      void Function(ComposerAttachment)? onPreview,
      CarbonDensity density = CarbonDensity.compact,
    }) {
      return MaterialApp(
        theme: buildAbTheme(),
        themeAnimationDuration: Duration.zero,
        home: Scaffold(
          body: AbCarbonScope(
            density: density,
            child: ComposerAttachmentChips(
              attachments: attachments,
              onRemove: onRemove ?? (_) {},
              onRetry: onRetry ?? (_) {},
              onPreview: onPreview,
            ),
          ),
        ),
      );
    }

    final indeterminate = find.byKey(
      const ValueKey('attachment-indeterminate-progress'),
    );

    double? barFraction(WidgetTester tester) => tester
        .widget<FractionallySizedBox>(find.byType(FractionallySizedBox))
        .widthFactor;

    // Staging covers every wait before a byte moves (reconnecting after the
    // file picker, the loopback transport's (0, total) tick); all bytes sent
    // is the bridge confirming. Only a byte count in between shows a percent.
    for (final (progress, text, fraction) in [
      (null, 'photo.png · uploading…', null),
      (
        const AttachProgress.tick(fileName: 'photo.png', sent: 0, total: 100),
        'photo.png · uploading…',
        null,
      ),
      (
        const AttachProgress.tick(fileName: 'photo.png', sent: 199, total: 200),
        'photo.png 99%',
        0.995,
      ),
      (
        const AttachProgress.tick(fileName: 'photo.png', sent: 42, total: 100),
        'photo.png 42%',
        0.42,
      ),
      (
        const AttachProgress.tick(fileName: 'photo.png', sent: 9, total: 9),
        'photo.png · finishing…',
        null,
      ),
    ]) {
      testWidgets('uploading item reads "$text"', (tester) async {
        final a = ComposerAttachment(
          fileName: 'photo.png',
          bytes: Uint8List(1),
        );
        if (progress != null) a.progress = progress;
        await tester.pumpWidget(host([a]));
        expect(find.text(text), findsOneWidget);
        if (fraction == null) {
          expect(indeterminate, findsOneWidget);
          await tester.pump(const Duration(milliseconds: 300));
          expect(indeterminate, findsOneWidget);
        } else {
          expect(indeterminate, findsNothing);
          expect(barFraction(tester), fraction);
        }
      });
    }

    testWidgets('an item keeps its height when its upload finishes', (
      tester,
    ) async {
      final a = ComposerAttachment(fileName: 'photo.png', bytes: Uint8List(1));
      await tester.pumpWidget(host([a]));
      expect(find.byType(FractionallySizedBox), findsOneWidget);
      double height() =>
          tester.getSize(find.byType(ComposerAttachmentChips)).height;
      final uploading = height();

      a.status = AttachmentStatus.done;
      await tester.pumpWidget(host([a]));

      expect(height(), uploading);
    });

    testWidgets('done chip shows name, no busy state, and remove works', (
      tester,
    ) async {
      final a = ComposerAttachment(fileName: 'photo.png', bytes: null)
        ..status = AttachmentStatus.done
        ..path = '/x/photo.png';
      ComposerAttachment? removed;
      await tester.pumpWidget(host([a], onRemove: (x) => removed = x));
      expect(find.byType(FractionallySizedBox), findsNothing);
      expect(find.text('photo.png'), findsOneWidget);
      await tester.tap(find.bySemanticsLabel('Remove attachment'));
      expect(removed, same(a));
    });

    testWidgets('error chip exposes retry', (tester) async {
      final a = ComposerAttachment(fileName: 'photo.png', bytes: Uint8List(1))
        ..status = AttachmentStatus.error;
      ComposerAttachment? retried;
      await tester.pumpWidget(host([a], onRetry: (x) => retried = x));
      expect(find.textContaining('failed'), findsOneWidget);
      await tester.tap(find.bySemanticsLabel('Retry upload'));
      expect(retried, same(a));
      expect(find.bySemanticsLabel('Remove attachment'), findsOneWidget);
    });

    testWidgets('done item has no retry', (tester) async {
      final a = ComposerAttachment(fileName: 'photo.png', bytes: null)
        ..status = AttachmentStatus.done;
      await tester.pumpWidget(host([a]));
      expect(find.bySemanticsLabel('Retry upload'), findsNothing);
    });

    testWidgets('tapping a previewable item opens the preview', (tester) async {
      final a = ComposerAttachment(fileName: 'photo.png', bytes: null)
        ..status = AttachmentStatus.done
        ..relPath = 'photo.png'
        ..previewMimeType = 'image/png';
      ComposerAttachment? previewed;
      await tester.pumpWidget(host([a], onPreview: (x) => previewed = x));
      await tester.tap(find.text('photo.png'));
      expect(previewed, same(a));
    });

    testWidgets('an item with no viewer behind it is inert', (tester) async {
      final a = ComposerAttachment(fileName: 'photo.png', bytes: null)
        ..status = AttachmentStatus.done;
      ComposerAttachment? previewed;
      await tester.pumpWidget(host([a], onPreview: (x) => previewed = x));
      await tester.tap(find.text('photo.png'));
      expect(previewed, isNull);
    });

    testWidgets('items stack one per row on touch and wrap on desktop', (
      tester,
    ) async {
      final list = [
        ComposerAttachment(fileName: 'a.txt', bytes: null)
          ..status = AttachmentStatus.done,
        ComposerAttachment(fileName: 'b.txt', bytes: null)
          ..status = AttachmentStatus.done,
      ];
      await tester.pumpWidget(host(list));
      expect(
        tester.getTopLeft(find.text('a.txt')).dy,
        tester.getTopLeft(find.text('b.txt')).dy,
      );
      // The chips' own top padding sits above the 40px compact item.
      expect(
        tester.getSize(find.byType(ComposerAttachmentChips)).height,
        40 + CarbonSpacing.spacing03,
      );

      await tester.pumpWidget(host(list, density: CarbonDensity.touch));
      await tester.pump();
      expect(
        tester.getTopLeft(find.text('b.txt')).dy,
        greaterThan(tester.getTopLeft(find.text('a.txt')).dy),
      );
      final items = tester.getSize(find.byType(ComposerAttachmentChips));
      expect(
        items.height,
        2 * 44 + CarbonSpacing.spacing02 + CarbonSpacing.spacing03,
      );
    });

    testWidgets('empty list renders nothing', (tester) async {
      await tester.pumpWidget(host(const []));
      expect(find.byType(ComposerAttachmentChips), findsOneWidget);
      // no chips content
      expect(find.textContaining('%'), findsNothing);
    });
  });
}
