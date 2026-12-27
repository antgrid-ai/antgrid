import 'dart:async';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:antgrid/design/ab_theme.dart';
import 'package:antgrid/widgets/markup/crop_frame.dart';
import 'package:antgrid/widgets/markup/image_markup_editor.dart';
import 'package:antgrid/widgets/markup/markup_marks.dart';
import 'package:antgrid/widgets/markup/markup_toolbar.dart';
import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter_test/flutter_test.dart';

import '../../util/edited_image_fixtures.dart';

/// One open editor: the sheet's answer once it has closed, and the knob a test
/// turns to simulate the soft keyboard.
class _Host {
  final insets = ValueNotifier<EdgeInsets>(EdgeInsets.zero);
  late BuildContext context;
  bool done = false;
  ImageEditResult? value;
}

Future<_Host> _open(
  WidgetTester tester, {
  required Uint8List bytes,
  required Size sourceSize,
  String fileName = 'shot.png',
  String? mimeType = 'image/png',
  ImageEditState initial = const ImageEditState(),
  Size screen = const Size(390, 844),
  double textScale = 1,
}) async {
  tester.view.physicalSize = screen;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);

  final host = _Host();
  await tester.pumpWidget(
    MaterialApp(
      theme: ThemeData.dark().copyWith(
        extensions: <ThemeExtension<dynamic>>[kDefaultPalette],
      ),
      builder: (context, child) => ValueListenableBuilder<EdgeInsets>(
        valueListenable: host.insets,
        builder: (_, insets, _) => MediaQuery(
          data: MediaQuery.of(
            context,
          ).copyWith(textScaler: TextScaler.linear(textScale), viewInsets: insets),
          child: child!,
        ),
      ),
      home: Scaffold(
        body: Builder(
          builder: (context) {
            host.context = context;
            return const SizedBox.expand();
          },
        ),
      ),
    ),
  );
  unawaited(
    showImageMarkupEditor(
      host.context,
      original: bytes,
      fileName: fileName,
      mimeType: mimeType,
      sourceSize: sourceSize,
      initial: initial,
    ).then((v) {
      host.done = true;
      host.value = v;
    }),
  );
  await tester.pumpAndSettle();
  return host;
}

/// Waits out the real codec work behind Done, which the fake test clock never
/// advances on its own.
Future<void> _awaitClose(WidgetTester tester, _Host host) async {
  for (var i = 0; i < 200 && !host.done; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 25)),
    );
    await tester.pump();
  }
  await tester.pumpAndSettle();
}

Finder get _canvas => find.byKey(kImageMarkupCanvasKey);
Finder get _drawCanvas => find.byKey(const ValueKey('markup-canvas'));

Finder _button(String label) => find.byWidgetPredicate(
  (w) => w is CarbonButton && w.semanticLabel == label,
);

/// The bar drops the label for an icon below its compact width, so Done is
/// found in either form.
Finder get _done => find.byWidgetPredicate(
  (w) => w is CarbonButton && (w.label == 'Done' || w.semanticLabel == 'Done'),
);

bool _enabled(String label) =>
    (_button(label).evaluate().single.widget as CarbonButton).onPressed != null;

Future<void> _toMarkup(WidgetTester tester) async {
  await tester.tap(find.text('Mark up'));
  await tester.pumpAndSettle();
}

Future<void> _dragHandle(WidgetTester tester, String name, Offset by) async {
  await tester.drag(find.byKey(CropFrame.handleKey(name)), by);
  await tester.pumpAndSettle();
}

Future<void> _stroke(WidgetTester tester) async {
  await tester.drag(_drawCanvas, const Offset(30, 20));
  await tester.pumpAndSettle();
}

Rect get _crop => (find.byType(CropFrame).evaluate().single.widget as CropFrame).crop;

double _aspect(Rect r) => r.width / r.height;

/// A touch target, less the float noise of fitting a canvas into the screen.
const double _kTarget = 44 - 1e-6;

bool _inside(Rect r, Size screen) =>
    r.left >= -0.01 &&
    r.top >= -0.01 &&
    r.right <= screen.width + 0.01 &&
    r.bottom <= screen.height + 0.01;

/// Every control is at least one touch target and on screen, the toolbar
/// clears the canvas, and the crop handles that exist do too.
void _expectReachable(WidgetTester tester, Size screen) {
  final buttons = find.byType(CarbonButton);
  for (var i = 0; i < buttons.evaluate().length; i++) {
    final r = tester.getRect(buttons.at(i));
    final label = (buttons.evaluate().toList()[i].widget as CarbonButton)
        .semanticLabel;
    expect(r.width, greaterThanOrEqualTo(_kTarget), reason: 'button $label width');
    expect(r.height, greaterThanOrEqualTo(_kTarget), reason: 'button $label height');
    expect(_inside(r, screen), isTrue, reason: 'button $label at $r');
  }
  final switchers = find.byWidgetPredicate((w) => w is CarbonContentSwitcher);
  for (var i = 0; i < switchers.evaluate().length; i++) {
    final r = tester.getRect(switchers.at(i));
    expect(r.height, greaterThanOrEqualTo(_kTarget), reason: 'switcher $i height');
    expect(_inside(r, screen), isTrue, reason: 'switcher $i at $r');
  }
  final toolbar = tester.getRect(find.byType(MarkupToolBar));
  expect(_inside(toolbar, screen), isTrue, reason: 'toolbar at $toolbar');
  expect(toolbar.top, greaterThanOrEqualTo(tester.getRect(_canvas).bottom));
  for (final name in CropFrame.handleNames) {
    final f = find.byKey(CropFrame.handleKey(name));
    if (f.evaluate().isEmpty) continue;
    final r = tester.getRect(f);
    expect(r.width, greaterThanOrEqualTo(_kTarget), reason: '$name width');
    expect(r.height, greaterThanOrEqualTo(_kTarget), reason: '$name height');
    expect(_inside(r, screen), isTrue, reason: '$name at $r');
  }
}

void main() {
  late Uint8List png300x200;
  late Uint8List tinyPng;

  setUpAll(() async {
    // Real codec work needs real time; setUpAll is outside the fake clock.
    png300x200 = await solidPng(300, 200, const ui.Color(0xFF2D6CDF));
    tinyPng = await solidPng(4, 4, const ui.Color(0xFF2D6CDF));
  });

  group('layout', () {
    testWidgets('the canvas has the image aspect and the handles are named', (
      tester,
    ) async {
      await _open(
        tester,
        bytes: png300x200,
        sourceSize: const Size(300, 200),
      );

      expect(_aspect(tester.getRect(_canvas)), closeTo(1.5, 0.01));
      expect(find.text('Edit image'), findsOneWidget);
      expect(find.text('shot.png'), findsOneWidget);
      expect(find.bySemanticsLabel('Crop top-left'), findsOneWidget);
      expect(find.bySemanticsLabel('Crop bottom-right'), findsOneWidget);
      expect(
        find.bySemanticsLabel(RegExp('Image, crop area 300 × 200')),
        findsOneWidget,
      );
    });

    for (final (size, scale) in const [
      (Size(320, 568), 1.0),
      (Size(320, 568), 2.0),
      (Size(390, 844), 1.0),
      (Size(390, 844), 2.0),
    ]) {
      testWidgets(
        'controls and handles are touch targets on screen at '
        '${size.width.toInt()}x${size.height.toInt()}, text x$scale',
        (tester) async {
          await _open(
            tester,
            bytes: png300x200,
            sourceSize: const Size(300, 200),
            screen: size,
            textScale: scale,
          );
          _expectReachable(tester, size);

          await _toMarkup(tester);
          _expectReachable(tester, size);
        },
        variant: TargetPlatformVariant({
          TargetPlatform.android,
          TargetPlatform.iOS,
        }),
      );
    }

    testWidgets('a very tall image keeps its handles apart and on screen', (
      tester,
    ) async {
      const screen = Size(390, 844);
      await _open(
        tester,
        bytes: tinyPng,
        sourceSize: const Size(1080, 10000),
        screen: screen,
      );

      final rects = <String, Rect>{
        for (final name in CropFrame.handleNames)
          if (find.byKey(CropFrame.handleKey(name)).evaluate().isNotEmpty)
            name: tester.getRect(find.byKey(CropFrame.handleKey(name))),
      };
      // The canvas is thinner than three targets, so the top and bottom
      // middle handles give way to their corners.
      expect(rects.keys, isNot(contains('top')));
      expect(rects.keys, isNot(contains('bottom')));
      expect(rects.keys, containsAll(['left', 'right', 'topLeft']));
      final names = rects.keys.toList();
      for (var i = 0; i < names.length; i++) {
        expect(_inside(rects[names[i]]!, screen), isTrue, reason: names[i]);
        for (var j = i + 1; j < names.length; j++) {
          expect(
            rects[names[i]]!.overlaps(rects[names[j]]!),
            isFalse,
            reason: '${names[i]} overlaps ${names[j]}',
          );
        }
      }
    });

    testWidgets('the keyboard does not refit the canvas; the note field lifts', (
      tester,
    ) async {
      // Short enough that the keyboard's top edge falls inside the canvas.
      const screen = Size(390, 600);
      final host = await _open(
        tester,
        bytes: png300x200,
        sourceSize: const Size(300, 200),
        screen: screen,
      );
      await _toMarkup(tester);
      await _stroke(tester);
      await tester.tap(find.bySemanticsLabel('Note'));
      await tester.pumpAndSettle();
      final canvas = tester.getRect(_canvas);
      await tester.tapAt(canvas.bottomCenter - const Offset(0, 12));
      await tester.pumpAndSettle();
      final field = find.byType(CarbonTextInput);
      expect(field, findsOneWidget);
      expect(tester.getRect(field).bottom, greaterThan(screen.height - 300));

      host.insets.value = const EdgeInsets.only(bottom: 300);
      await tester.pumpAndSettle();

      expect(tester.getRect(_canvas), canvas);
      expect(
        tester.getRect(field).bottom,
        lessThanOrEqualTo(screen.height - 300),
      );
    });
  });

  group('crop', () {
    testWidgets('a crop then Mark up refits the canvas to the crop', (
      tester,
    ) async {
      await _open(
        tester,
        bytes: png300x200,
        sourceSize: const Size(300, 200),
      );
      final before = tester.getRect(_canvas);

      await _dragHandle(tester, 'bottomRight', const Offset(-150, -60));
      final crop = _crop;
      expect(crop.width, lessThan(300));
      expect(crop.height, lessThan(200));
      await _toMarkup(tester);

      final after = tester.getRect(_canvas);
      expect(_aspect(after), closeTo(_aspect(crop), 0.02));
      expect(_aspect(after), isNot(closeTo(_aspect(before), 0.05)));
      expect(find.byType(CropFrame), findsNothing);
    });

    testWidgets('Undo reverts a mark and then the crop', (tester) async {
      await _open(
        tester,
        bytes: png300x200,
        sourceSize: const Size(300, 200),
      );
      final full = tester.getRect(_canvas);
      await _dragHandle(tester, 'bottomRight', const Offset(-150, -60));
      await _toMarkup(tester);
      await _stroke(tester);
      expect(_enabled('Clear'), isTrue);

      await tester.tap(_button('Undo'));
      await tester.pumpAndSettle();
      expect(_enabled('Clear'), isFalse);
      expect(_enabled('Undo'), isTrue);

      await tester.tap(_button('Undo'));
      await tester.pumpAndSettle();
      expect(_aspect(tester.getRect(_canvas)), closeTo(_aspect(full), 0.01));
      expect(_enabled('Undo'), isFalse);
    });

    testWidgets('Clear in the editor can be undone', (tester) async {
      await _open(
        tester,
        bytes: png300x200,
        sourceSize: const Size(300, 200),
      );
      await _toMarkup(tester);
      await _stroke(tester);

      await tester.tap(_button('Clear'));
      await tester.pumpAndSettle();
      expect(_enabled('Clear'), isFalse);
      expect(_enabled('Undo'), isTrue);

      await tester.tap(_button('Undo'));
      await tester.pumpAndSettle();
      expect(_enabled('Clear'), isTrue);
    });

    testWidgets('undoing a Clear from Crop mode locks the crop again', (
      tester,
    ) async {
      await _open(
        tester,
        bytes: png300x200,
        sourceSize: const Size(300, 200),
      );
      await _toMarkup(tester);
      await _stroke(tester);
      await tester.tap(_button('Clear'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Crop'));
      await tester.pumpAndSettle();
      expect(find.byType(CropFrame), findsOneWidget);

      await tester.tap(_button('Undo'));
      await tester.pumpAndSettle();

      expect(find.byType(CropFrame), findsNothing);
      expect(_enabled('Clear'), isTrue);
    });

    testWidgets('a mark locks the crop', (tester) async {
      await _open(
        tester,
        bytes: png300x200,
        sourceSize: const Size(300, 200),
      );
      await _toMarkup(tester);
      await _stroke(tester);

      await tester.tap(find.text('Crop'));
      await tester.pumpAndSettle();

      expect(find.byType(CropFrame), findsNothing);
    });

    testWidgets('a resize keeps the same source-pixel crop', (tester) async {
      await _open(
        tester,
        bytes: png300x200,
        sourceSize: const Size(300, 200),
      );
      await _dragHandle(tester, 'bottomRight', const Offset(-150, -60));
      final before = _crop;
      final canvasBefore = tester.getRect(_canvas);

      tester.view.physicalSize = const Size(300, 600);
      await tester.pumpAndSettle();

      expect(_crop, before);
      expect(tester.getRect(_canvas).width, lessThan(canvasBefore.width));
    });
  });

  group('closing', () {
    testWidgets('X with nothing changed closes without asking', (tester) async {
      final host = await _open(
        tester,
        bytes: png300x200,
        sourceSize: const Size(300, 200),
      );

      await tester.tap(_button('Close'));
      await tester.pumpAndSettle();

      expect(find.text('Discard edits'), findsNothing);
      expect(host.done, isTrue);
      expect(host.value, isNull);
    });

    testWidgets('a crop alone enables Undo and makes X ask first', (
      tester,
    ) async {
      final host = await _open(
        tester,
        bytes: png300x200,
        sourceSize: const Size(300, 200),
      );
      expect(_enabled('Undo'), isFalse);

      await _dragHandle(tester, 'bottomRight', const Offset(-150, -60));
      expect(_enabled('Undo'), isTrue);
      await tester.tap(_button('Close'));
      await tester.pumpAndSettle();
      expect(find.text('Discard edits'), findsOneWidget);
      expect(find.text('The image stays attached as it was.'), findsOneWidget);

      await tester.tap(find.text('Keep editing'));
      await tester.pumpAndSettle();
      expect(host.done, isFalse);
      expect(find.text('Edit image'), findsOneWidget);

      await tester.tap(_button('Close'));
      await tester.pumpAndSettle();
      // Asked in place: Escape answers it by going back to editing.
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(find.text('Discard edits'), findsNothing);
      expect(host.done, isFalse);

      await tester.tap(_button('Close'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Discard'));
      await tester.pumpAndSettle();
      expect(host.done, isTrue);
      expect(host.value, isNull);
    });

    testWidgets(
      'Escape closes the colour popup first, then runs the guard',
      (tester) async {
        final host = await _open(
          tester,
          bytes: png300x200,
          sourceSize: const Size(300, 200),
          screen: const Size(1280, 900),
        );
        await _toMarkup(tester);
        await _stroke(tester);
        await tester.tap(_button('Pen color'));
        await tester.pumpAndSettle();
        expect(_button('Blue'), findsOneWidget);

        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pumpAndSettle();
        expect(_button('Blue'), findsNothing);
        expect(find.text('Discard edits'), findsNothing);
        expect(host.done, isFalse);

        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pumpAndSettle();
        expect(find.text('Discard edits'), findsOneWidget);
      },
      variant: TargetPlatformVariant.only(TargetPlatform.macOS),
    );

    testWidgets(
      'Cmd+Z undoes the last mark',
      (tester) async {
        await _open(
          tester,
          bytes: png300x200,
          sourceSize: const Size(300, 200),
          screen: const Size(1280, 900),
        );
        await _toMarkup(tester);
        await _stroke(tester);
        expect(_enabled('Clear'), isTrue);

        final platform = defaultTargetPlatform.name.toLowerCase();
        await tester.sendKeyDownEvent(
          LogicalKeyboardKey.metaLeft,
          platform: platform,
        );
        await tester.sendKeyEvent(LogicalKeyboardKey.keyZ, platform: platform);
        await tester.sendKeyUpEvent(
          LogicalKeyboardKey.metaLeft,
          platform: platform,
        );
        await tester.pumpAndSettle();

        expect(_enabled('Clear'), isFalse);
      },
      variant: TargetPlatformVariant.only(TargetPlatform.macOS),
    );
  });

  group('result', () {
    testWidgets('Done with no edits returns the original untouched', (
      tester,
    ) async {
      final host = await _open(
        tester,
        bytes: png300x200,
        sourceSize: const Size(300, 200),
        fileName: 'photo.jpg',
        mimeType: 'image/jpeg',
      );

      await tester.tap(_done);
      await _awaitClose(tester, host);

      final result = host.value!;
      expect(identical(result.bytes, png300x200), isTrue);
      expect(result.fileName, 'photo.jpg');
      expect(result.mimeType, 'image/jpeg');
      expect(result.state.isEmpty, isTrue);
    });

    testWidgets('Done after a crop returns the cropped PNG', (tester) async {
      final host = await _open(
        tester,
        bytes: png300x200,
        sourceSize: const Size(300, 200),
        fileName: 'photo.jpg',
        mimeType: 'image/jpeg',
      );
      await _dragHandle(tester, 'bottomRight', const Offset(-150, -60));
      final crop = _crop;

      await tester.tap(_done);
      await _awaitClose(tester, host);

      final result = host.value!;
      expect(result.fileName, 'photo.png');
      expect(result.mimeType, 'image/png');
      expect(result.state.cropSrcPx, isNotNull);
      final decoded = await tester.runAsync(() => decodePng(result.bytes));
      expect(decoded!.width, crop.width.round());
      expect(decoded.height, crop.height.round());
    });

    testWidgets('a failed render offers the original instead', (tester) async {
      final garbage = Uint8List.fromList(const [1, 2, 3, 4]);
      final host = await _open(
        tester,
        bytes: garbage,
        sourceSize: const Size(100, 100),
        fileName: 'photo.jpg',
        mimeType: 'image/jpeg',
      );
      await _dragHandle(tester, 'bottomRight', const Offset(-60, -60));

      await tester.tap(_done);
      for (var i = 0; i < 40; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 25)),
        );
        await tester.pump();
      }

      expect(host.done, isFalse);
      // An inline notification runs title and subtitle together in one span.
      expect(
        find.textContaining("Couldn't save the edited image", findRichText: true),
        findsOneWidget,
      );
      expect(
        find.textContaining(
          'You can send the original instead.',
          findRichText: true,
        ),
        findsOneWidget,
      );
      // The user must choose: no close button on the notification.
      expect(find.byType(CarbonNotification), findsOneWidget);
      expect(tester.widget<CarbonNotification>(find.byType(CarbonNotification)).onClose, isNull);

      await tester.tap(find.text('Use original'));
      await tester.pumpAndSettle();
      final result = host.value!;
      expect(identical(result.bytes, garbage), isTrue);
      expect(result.fileName, 'photo.jpg');
      expect(result.state.isEmpty, isTrue);
    });
  });

  group('reopening', () {
    testWidgets('starts on the earlier crop and marks without sharing them', (
      tester,
    ) async {
      final marks = [
        PreviewDrawMark(
          tool: PreviewDrawTool.rect,
          color: const Color(0xFFFF0000),
          points: const [Offset(10, 10), Offset(60, 30)],
        ),
      ];
      await _open(
        tester,
        bytes: png300x200,
        sourceSize: const Size(300, 200),
        initial: ImageEditState(
          cropSrcPx: const Rect.fromLTWH(20, 20, 200, 100),
          marks: marks,
          markSpace: const Size(200, 100),
        ),
      );

      expect(_aspect(tester.getRect(_canvas)), closeTo(2, 0.01));
      expect(find.byType(CropFrame), findsNothing);
      expect(_enabled('Clear'), isTrue);

      await tester.tap(find.text('Crop'));
      await tester.pumpAndSettle();
      expect(find.byType(CropFrame), findsNothing);

      await tester.tap(_button('Clear'));
      await tester.pumpAndSettle();
      expect(marks, hasLength(1));
    });
  });
}
