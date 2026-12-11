import 'dart:async';

import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:antgrid/design/ab_carbon.dart';
import 'package:antgrid/services/upload_service.dart';
import 'package:antgrid/widgets/terminal_upload_button.dart';

void main() {
  // A variant rather than setUp/tearDown: testWidgets asserts the foundation
  // debug overrides are unset before any tearDown runs.
  final desktop = TargetPlatformVariant.only(TargetPlatform.macOS);
  final phone = TargetPlatformVariant.only(TargetPlatform.iOS);

  Widget host({
    required Future<PickedUpload?> Function(AttachSource) pick,
    required Future<void> Function(PickedUpload) onPicked,
    bool busy = false,
    void Function(String)? onError,
    Future<void> Function(AttachSource)? onAttach,
  }) {
    return MaterialApp(
      home: Scaffold(
        body: AbCarbonScope(
          child: TerminalUploadButton(
            pick: pick,
            onPicked: onPicked,
            busy: busy,
            onError: onError ?? (_) {},
            onAttach: onAttach,
          ),
        ),
      ),
    );
  }

  Finder uploadButton() => find.byWidgetPredicate(
    (w) => w is CarbonButton && w.semanticLabel == 'Attach file',
  );

  Finder attachMenu() => find.byWidgetPredicate(
    (w) => w is CarbonOverflowMenu && w.semanticLabel == 'Attach file',
  );

  VoidCallback? onPressed(WidgetTester tester) =>
      tester.widget<CarbonButton>(uploadButton()).onPressed;

  PickedUpload upload([String name = 'a.png']) =>
      PickedUpload(name: name, bytes: Uint8List(3));

  group('desktop', () {
    testWidgets('a tap picks from Files without a menu', (tester) async {
      final sources = <AttachSource>[];
      PickedUpload? handed;
      await tester.pumpWidget(
        host(
          pick: (s) async {
            sources.add(s);
            return upload();
          },
          onPicked: (p) async => handed = p,
        ),
      );
      expect(attachMenu(), findsNothing);
      await tester.tap(uploadButton());
      await tester.pumpAndSettle();
      expect(sources, [AttachSource.files]);
      expect(handed?.name, 'a.png');
      expect(find.text('Photos'), findsNothing);
    }, variant: desktop);

    testWidgets('cancelled picker is a no-op', (tester) async {
      var handed = 0;
      await tester.pumpWidget(
        host(pick: (_) async => null, onPicked: (_) async => handed++),
      );
      await tester.tap(uploadButton());
      await tester.pumpAndSettle();
      expect(handed, 0);
    }, variant: desktop);

    testWidgets('disables and blocks re-entry while attaching', (tester) async {
      final gate = Completer<void>();
      var picks = 0;
      await tester.pumpWidget(
        host(
          pick: (_) async {
            picks++;
            return PickedUpload(name: 'a.png', bytes: Uint8List(1));
          },
          onPicked: (_) => gate.future,
        ),
      );
      await tester.tap(uploadButton());
      await tester.pump();
      // Busy renders as the design-system disabled state (onPressed null).
      expect(onPressed(tester), isNull);
      await tester.tap(uploadButton());
      await tester.pump();
      expect(picks, 1); // second tap ignored
      gate.complete();
      await tester.pumpAndSettle();
      expect(onPressed(tester), isNotNull);
    }, variant: desktop);

    testWidgets('a paste or drop already in flight disables the button', (
      tester,
    ) async {
      await tester.pumpWidget(
        host(
          pick: (_) async => fail('must not open the picker while busy'),
          onPicked: (_) async {},
          busy: true,
        ),
      );
      expect(onPressed(tester), isNull);
    }, variant: desktop);

    testWidgets('an oversize pick reports via onError and never attaches', (
      tester,
    ) async {
      String? error;
      await tester.pumpWidget(
        host(
          pick: (_) async => throw const UploadException('TOO_LARGE', 'a.png'),
          onPicked: (_) async => fail('must not attach a rejected pick'),
          onError: (m) => error = m,
        ),
      );
      await tester.tap(uploadButton());
      await tester.pumpAndSettle();
      expect(error, contains('a.png'));
      expect(error, contains('20 MB'));
    }, variant: desktop);
  });

  group('phone', () {
    testWidgets('the trigger opens a Photos / Files menu', (tester) async {
      await tester.pumpWidget(
        host(pick: (_) async => null, onPicked: (_) async {}),
      );
      expect(attachMenu(), findsOneWidget);
      await tester.tap(attachMenu());
      await tester.pumpAndSettle();
      expect(find.text('Photos'), findsOneWidget);
      expect(find.text('Files'), findsOneWidget);
    }, variant: phone);

    testWidgets('Photos picks from the photo library', (tester) async {
      final sources = <AttachSource>[];
      PickedUpload? handed;
      await tester.pumpWidget(
        host(
          pick: (s) async {
            sources.add(s);
            return upload('shot.jpg');
          },
          onPicked: (p) async => handed = p,
        ),
      );
      await tester.tap(attachMenu());
      await tester.pumpAndSettle();
      await tester.tap(find.text('Photos'));
      await tester.pumpAndSettle();
      expect(sources, [AttachSource.photos]);
      expect(handed?.name, 'shot.jpg');
    }, variant: phone);

    testWidgets('Files picks from the file picker', (tester) async {
      final sources = <AttachSource>[];
      await tester.pumpWidget(
        host(
          pick: (s) async {
            sources.add(s);
            return null;
          },
          onPicked: (_) async {},
        ),
      );
      await tester.tap(attachMenu());
      await tester.pumpAndSettle();
      await tester.tap(find.text('Files'));
      await tester.pumpAndSettle();
      expect(sources, [AttachSource.files]);
    }, variant: phone);

    testWidgets('onAttach receives the chosen source instead of pick', (
      tester,
    ) async {
      final attached = <AttachSource>[];
      await tester.pumpWidget(
        host(
          pick: (_) async => fail('onAttach owns the pick'),
          onPicked: (_) async {},
          onAttach: (s) async => attached.add(s),
        ),
      );
      await tester.tap(attachMenu());
      await tester.pumpAndSettle();
      await tester.tap(find.text('Photos'));
      await tester.pumpAndSettle();
      expect(attached, [AttachSource.photos]);
    }, variant: phone);

    testWidgets('busy disables the trigger', (tester) async {
      await tester.pumpWidget(
        host(
          pick: (_) async => fail('must not open the picker while busy'),
          onPicked: (_) async {},
          busy: true,
        ),
      );
      expect(tester.widget<CarbonOverflowMenu>(attachMenu()).enabled, isFalse);
      await tester.tap(attachMenu(), warnIfMissed: false);
      await tester.pumpAndSettle();
      expect(find.text('Photos'), findsNothing);
    }, variant: phone);
  });

  group('focus', () {
    late FocusNode field;

    setUp(() => field = FocusNode());
    tearDown(() => field.dispose());

    Future<void> pumpComposer(
      WidgetTester tester, {
      void Function(AttachSource)? onSelected,
    }) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: AbCarbonScope(
              child: Column(
                children: [
                  TextField(focusNode: field),
                  AttachSourceMenu(onSelected: onSelected ?? (_) {}),
                ],
              ),
            ),
          ),
        ),
      );
      field.requestFocus();
      await tester.pump();
      expect(field.hasPrimaryFocus, isTrue);
    }

    testWidgets('choosing an item returns focus to the text field', (
      tester,
    ) async {
      final sources = <AttachSource>[];
      await pumpComposer(tester, onSelected: sources.add);

      await tester.tap(attachMenu());
      await tester.pumpAndSettle();
      expect(field.hasPrimaryFocus, isFalse);

      await tester.tap(find.text('Files'));
      await tester.pumpAndSettle();

      expect(sources, [AttachSource.files]);
      expect(field.hasPrimaryFocus, isTrue);
    }, variant: phone);

    testWidgets('dismissing with a tap outside returns focus to the text '
        'field', (tester) async {
      await pumpComposer(tester);

      await tester.tap(attachMenu());
      await tester.pumpAndSettle();
      expect(find.text('Photos'), findsOneWidget);

      await tester.tapAt(const Offset(700, 500));
      await tester.pumpAndSettle();

      expect(find.text('Photos'), findsNothing);
      expect(field.hasPrimaryFocus, isTrue);
    }, variant: phone);

    testWidgets('dismissing with Escape returns focus to the text field', (
      tester,
    ) async {
      await pumpComposer(tester);

      await tester.tap(attachMenu());
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();

      expect(find.text('Photos'), findsNothing);
      expect(field.hasPrimaryFocus, isTrue);
    }, variant: phone);
  });
}
