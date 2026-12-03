import 'dart:async';

import 'package:antgrid/design/ab_carbon.dart';
import 'package:antgrid/widgets/settings/legal_notices_sheet.dart';
import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/carbon_guard.dart';

const _mplText = 'alpha beta gamma\n/* boxed disclaimer */\nsecond line';
const _otherText = 'delta epsilon zeta';

const _notices = <LegalNotice>[
  LegalNotice(title: 'Mozilla Public License 2.0', text: _mplText),
  LegalNotice(title: 'Antgrid licensing map', text: _otherText),
];

Future<List<LegalNotice>> _loadNotices() async => _notices;

Future<void> _pumpHost(
  WidgetTester tester, {
  required Future<List<LegalNotice>> Function() load,
  Size size = const Size(1280, 800),
  Brightness brightness = Brightness.light,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      theme: ThemeData(brightness: brightness),
      home: Scaffold(
        body: AbCarbonScope(
          child: Builder(
            builder: (context) => GestureDetector(
              onTap: () => showLegalNotices(context, load: load),
              child: const Text('Open notices'),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('Open notices'));
  await _settle(tester);
}

// pumpAndSettle would wait out the loading spinner forever.
Future<void> _settle(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 500));
}

void main() {
  testWidgets('loaded notices have no Ab widgets and use the Carbon code face', (
    tester,
  ) async {
    await _pumpHost(tester, load: _loadNotices);

    expect(find.byType(CarbonModal), findsOneWidget);
    expect(find.text('Licences & notices'), findsOneWidget);
    expect(
      abWidgetsInScope(tester, scope: find.byType(LegalNoticesSheet)),
      isEmpty,
    );
    expect(find.text('Mozilla Public License 2.0'), findsOneWidget);
    expect(find.text('Antgrid licensing map'), findsOneWidget);

    final text = tester.widget<Text>(find.text(_mplText));
    expect(text.data, _mplText);
    expect(text.style!.fontFamily, endsWith(CarbonTypography.monoFamily));
    final colors = CarbonTheme.of(tester.element(find.text(_mplText))).colors;
    expect(text.style!.color, colors.textPrimary);
  });

  testWidgets('only the first notice starts open', (tester) async {
    await _pumpHost(tester, load: _loadNotices);

    expect(find.text(_mplText), findsOneWidget);
    expect(find.text(_otherText), findsNothing);
  });

  testWidgets('a failed load shows an inline error notification', (
    tester,
  ) async {
    await _pumpHost(
      tester,
      load: () => Future<List<LegalNotice>>.error(StateError('no assets')),
    );

    expect(find.byType(CarbonNotification), findsOneWidget);
    expect(find.text('Bundled notices could not be loaded.'), findsOneWidget);
    expect(find.byType(CarbonAccordion), findsNothing);
  });

  testWidgets('loading shows an inline loading indicator until it resolves', (
    tester,
  ) async {
    final completer = Completer<List<LegalNotice>>();
    await _pumpHost(tester, load: () => completer.future);

    expect(find.byType(CarbonInlineLoading), findsOneWidget);
    expect(find.text('Loading notices…'), findsOneWidget);
    expect(find.byType(CarbonAccordion), findsNothing);

    completer.complete(_notices);
    await _settle(tester);

    expect(find.byType(CarbonInlineLoading), findsNothing);
    expect(find.byType(CarbonAccordion), findsOneWidget);
  });

  testWidgets('a phone gets a full-screen modal with a 44pt close button', (
    tester,
  ) async {
    await _pumpHost(tester, load: _loadNotices, size: const Size(390, 844));

    final modal = find.byType(CarbonModal);
    expect(CarbonModalFrame.fullScreenOf(tester.element(modal)), isTrue);
    expect(tester.getSize(modal).width, 390);
    final close = tester.getSize(
      find.descendant(of: modal, matching: find.byType(CarbonButton)),
    );
    expect(close.width, greaterThanOrEqualTo(44));
    expect(close.height, greaterThanOrEqualTo(44));
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  testWidgets('desktop shows a 720 wide card centred in the window', (
    tester,
  ) async {
    await _pumpHost(tester, load: _loadNotices);

    final modal = find.byType(CarbonModal);
    expect(CarbonModalFrame.fullScreenOf(tester.element(modal)), isFalse);
    expect(tester.getSize(modal).width, 720);
    expect(tester.getCenter(modal).dx, closeTo(640, 0.5));
    expect(tester.getSize(modal).height, closeTo(800 * 0.8, 1));
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

  testWidgets('accordion chevrons keep the Carbon icon size', (tester) async {
    await _pumpHost(tester, load: _loadNotices);

    final chevron = find
        .descendant(
          of: find.byType(CarbonAccordionItem).first,
          matching: find.byType(CarbonIcon),
        )
        .first;
    final iconSize = CarbonTheme.of(tester.element(chevron)).iconSize;
    expect(tester.getSize(chevron), Size.square(iconSize));
  });

  testWidgets('notice text spans the item with a 16px inset at both ends', (
    tester,
  ) async {
    await _pumpHost(tester, load: _loadNotices);

    final item = tester.getRect(find.byType(CarbonAccordionItem).first);
    final paragraph = find.text(_mplText);
    final box = tester.renderObject<RenderBox>(paragraph);
    expect(box.constraints.maxWidth, item.width - 2 * CarbonSpacing.spacing05);
    expect(
      tester.getTopLeft(paragraph).dx,
      item.left + CarbonSpacing.spacing05,
    );
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

  testWidgets('text past the accordion\'s own content column still selects '
      'and copies', (tester) async {
    // No break opportunity, so the first line fills the whole text width.
    final longLine = '0123456789' * 40;
    String? copied;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') {
          copied = (call.arguments as Map)['text'] as String?;
        }
        return null;
      },
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      ),
    );
    await _pumpHost(
      tester,
      load: () async => [LegalNotice(title: 'Long', text: longLine)],
    );

    final item = tester.getRect(find.byType(CarbonAccordionItem).first);
    final y = tester.getTopLeft(find.text(longLine)).dy + 4;
    // Both ends sit beyond 75% of the item, where Carbon's own column ends.
    final drag = await tester.startGesture(
      Offset(item.left + item.width * 0.92, y),
      kind: PointerDeviceKind.mouse,
    );
    await tester.pump();
    await drag.moveTo(Offset(item.left + item.width * 0.8, y));
    await tester.pump();
    await drag.up();
    await tester.pump();
    final click = await tester.startGesture(
      Offset(item.left + item.width * 0.86, y),
      kind: PointerDeviceKind.mouse,
      buttons: kSecondaryMouseButton,
    );
    await click.up();
    await _settle(tester);
    await tester.tap(find.text('Copy'));
    await tester.pump();

    expect(copied, isNotNull);
    expect(copied, isNotEmpty);
    expect(longLine, contains(copied!));
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

  testWidgets('the loader runs once across a MediaQuery change', (
    tester,
  ) async {
    var calls = 0;
    await _pumpHost(
      tester,
      load: () {
        calls++;
        return _loadNotices();
      },
    );
    expect(calls, 1);

    tester.view.physicalSize = const Size(1100, 700);
    tester.platformDispatcher.textScaleFactorTestValue = 1.5;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await _settle(tester);

    expect(calls, 1);
    expect(find.text(_mplText), findsOneWidget);
  });

  testWidgets('opening a closed notice builds its text and keeps the card '
      'still', (tester) async {
    await _pumpHost(tester, load: _loadNotices);
    final modal = find.byType(CarbonModal);
    final top = tester.getTopLeft(modal);
    final height = tester.getSize(modal).height;

    await tester.tap(find.text('Antgrid licensing map'));
    await _settle(tester);

    expect(find.text(_otherText), findsOneWidget);
    expect(tester.getTopLeft(modal), top);
    expect(tester.getSize(modal).height, height);
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

  testWidgets('a dark host gets Gray 100 inside the modal', (tester) async {
    await _pumpHost(tester, load: _loadNotices, brightness: Brightness.dark);

    final theme = CarbonTheme.of(tester.element(find.byType(CarbonModal)));
    final gray100 = CarbonThemeData.forBrightness(Brightness.dark);
    final white = CarbonThemeData.forBrightness(Brightness.light);
    expect(theme.colors.layer01, gray100.colors.layer01);
    expect(theme.colors.layer01, isNot(white.colors.layer01));
    final text = tester.widget<Text>(find.text(_mplText));
    expect(text.style!.color, gray100.colors.textPrimary);
  });

  testWidgets('selection takes Carbon colours', (tester) async {
    await _pumpHost(tester, load: _loadNotices);

    final element = tester.element(find.text(_mplText));
    expect(
      DefaultSelectionStyle.of(element).selectionColor,
      CarbonTheme.of(element).colors.highlight,
    );
    expect(
      selectionStyleViolations(tester, scope: find.byType(LegalNoticesSheet)),
      isEmpty,
    );
  });

  testWidgets('a touch long-press shows the Carbon menu with Copy', (
    tester,
  ) async {
    await _pumpHost(tester, load: _loadNotices);

    await tester.longPress(find.text(_mplText));
    await _settle(tester);

    expect(platformSelectionToolbars(), isEmpty);
    expect(find.text('Copy'), findsOneWidget);
  }, variant: TargetPlatformVariant.only(TargetPlatform.android));

  testWidgets('a desktop secondary click on a selection shows the Carbon '
      'menu', (tester) async {
    await _pumpHost(tester, load: _loadNotices);
    final line = find.text(_mplText);
    final drag = await tester.startGesture(
      tester.getTopLeft(line) + const Offset(2, 4),
      kind: PointerDeviceKind.mouse,
    );
    await tester.pump();
    await drag.moveTo(tester.getTopLeft(line) + const Offset(60, 4));
    await tester.pump();
    await drag.up();
    await tester.pump();
    final click = await tester.startGesture(
      tester.getTopLeft(line) + const Offset(20, 4),
      kind: PointerDeviceKind.mouse,
      buttons: kSecondaryMouseButton,
    );
    await click.up();
    await _settle(tester);

    expect(platformSelectionToolbars(), isEmpty);
    expect(find.text('Copy'), findsOneWidget);
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));
}
