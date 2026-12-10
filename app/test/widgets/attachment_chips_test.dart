import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:antgrid/design/ab_carbon.dart';
import 'package:antgrid/design/ab_theme.dart';
import 'package:antgrid/widgets/new_session/attachment_chips.dart';
import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

Widget _host(
  List<AttachmentChipData> items, {
  ValueChanged<String>? onRemove,
  bool removable = true,
  CarbonDensity density = CarbonDensity.compact,
}) => MaterialApp(
  theme: buildAbTheme(),
  themeAnimationDuration: Duration.zero,
  home: Scaffold(
    body: AbCarbonScope(
      density: density,
      child: AttachmentChips(
        items: items,
        onRemove: onRemove ?? (_) {},
        removable: removable,
      ),
    ),
  ),
);

Future<Uint8List> _png() async {
  final recorder = ui.PictureRecorder();
  ui.Canvas(recorder).drawRect(
    const ui.Rect.fromLTWH(0, 0, 4, 4),
    ui.Paint()..color = const ui.Color(0xFFFF0000),
  );
  final image = await recorder.endRecording().toImage(4, 4);
  final data = await image.toByteData(format: ui.ImageByteFormat.png);
  return data!.buffer.asUint8List();
}

void main() {
  testWidgets('shows name, size and a document icon without a thumbnail', (
    tester,
  ) async {
    await tester.pumpWidget(
      _host(const [
        AttachmentChipData(id: 'a', name: 'log.txt', sizeLabel: '2 KB'),
      ]),
    );
    expect(find.text('log.txt'), findsOneWidget);
    expect(find.text('2 KB'), findsOneWidget);
    expect(find.byType(Image), findsNothing);
    expect(find.byType(CarbonIcon), findsWidgets);
  });

  testWidgets('decodes an image into a thumbnail', (tester) async {
    final bytes = (await tester.runAsync(_png))!;
    await tester.pumpWidget(
      _host([
        AttachmentChipData(
          id: 'a',
          name: 'shot.png',
          sizeLabel: '1 KB',
          thumbnailBytes: bytes,
        ),
      ]),
    );
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 200)));
    await tester.pump();
    expect(find.byType(Image), findsOneWidget);
  });

  testWidgets('an errored chip has the outline', (tester) async {
    await tester.pumpWidget(
      _host(const [
        AttachmentChipData(
          id: 'a',
          name: 'big.bin',
          sizeLabel: 'Too large',
          error: true,
        ),
      ]),
    );
    expect(find.byKey(kAttachmentErrorOutlineKey), findsOneWidget);
    await tester.pumpWidget(
      _host(const [AttachmentChipData(id: 'a', name: 'ok', sizeLabel: '1 B')]),
    );
    expect(find.byKey(kAttachmentErrorOutlineKey), findsNothing);
  });

  testWidgets('remove reports the id', (tester) async {
    String? removed;
    await tester.pumpWidget(
      _host(const [
        AttachmentChipData(id: 'abc', name: 'a.txt', sizeLabel: '1 B'),
      ], onRemove: (id) => removed = id),
    );
    await tester.tap(find.bySemanticsLabel('Remove a.txt'));
    expect(removed, 'abc');
  });

  testWidgets('remove is hidden when not removable', (tester) async {
    await tester.pumpWidget(
      _host(const [
        AttachmentChipData(id: 'a', name: 'a.txt', sizeLabel: '1 B'),
      ], removable: false),
    );
    expect(find.bySemanticsLabel('Remove a.txt'), findsNothing);
  });

  testWidgets('the progress rule shows iff progress is set', (tester) async {
    await tester.pumpWidget(
      _host(const [
        AttachmentChipData(id: 'a', name: 'a', sizeLabel: '1 B', progress: 0.4),
      ]),
    );
    expect(find.byKey(kAttachmentProgressRuleKey), findsOneWidget);
    await tester.pumpWidget(
      _host(const [AttachmentChipData(id: 'a', name: 'a', sizeLabel: '1 B')]),
    );
    expect(find.byKey(kAttachmentProgressRuleKey), findsNothing);
  });

  for (final density in CarbonDensity.values) {
    testWidgets('an errored or copying chip keeps the remove button clear of '
        'the outline and rule ($density)', (tester) async {
      Future<(Rect, Rect)> rects(AttachmentChipData chip) async {
        await tester.pumpWidget(_host([chip], density: density));
        return (
          tester.getRect(find.byType(AttachmentChips)),
          tester.getRect(find.byType(CarbonButton)),
        );
      }

      final (plainChip, plainButton) = await rects(
        const AttachmentChipData(id: 'a', name: 'a', sizeLabel: '1 B'),
      );
      expect(plainButton.right, plainChip.right);

      for (final chip in const [
        AttachmentChipData(id: 'a', name: 'a', sizeLabel: '1 B', error: true),
        AttachmentChipData(id: 'a', name: 'a', sizeLabel: '1 B', progress: 0.4),
      ]) {
        final (box, button) = await rects(chip);
        expect(button.right, box.right - CarbonBorders.focus);
        expect(button.bottom, lessThanOrEqualTo(box.bottom - CarbonBorders.focus));
        expect(button.top, greaterThanOrEqualTo(box.top + CarbonBorders.focus));
      }
    });
  }
}
