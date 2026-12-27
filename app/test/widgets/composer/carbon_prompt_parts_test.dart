import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:antgrid/design/ab_carbon.dart';
import 'package:antgrid/widgets/composer/carbon_prompt_parts.dart';

Future<void> _pump(WidgetTester tester, Widget child) => tester.pumpWidget(
  MaterialApp(
    home: Scaffold(
      body: AbCarbonScope(child: Center(child: child)),
    ),
  ),
);

CarbonButton _button(WidgetTester tester, Finder finder) =>
    tester.widget<CarbonButton>(finder);

void main() {
  group('CarbonPromptMarker', () {
    Color markerColor(WidgetTester tester) =>
        tester.widget<Text>(find.text('❯')).style!.color!;

    testWidgets('names a mono fallback for the glyph', (tester) async {
      // The style the text is laid out with, after merging into an ambient
      // Carbon style: that merge must not lend the fallback Carbon's package.
      await tester.pumpWidget(
        MaterialApp(
          home: AbCarbonScope(
            child: Builder(
              builder: (context) => DefaultTextStyle(
                style: CarbonTheme.of(context).typography.body,
                child: const Center(
                  child: CarbonPromptMarker(focused: false, enabled: true),
                ),
              ),
            ),
          ),
        ),
      );
      final style = tester
          .widget<RichText>(
            find.descendant(
              of: find.byType(CarbonPromptMarker),
              matching: find.byType(RichText),
            ),
          )
          .text
          .style!;
      // Bare: the app bundles the family, so a package prefix misses it.
      expect(style.fontFamilyFallback, ['JetBrains Mono NL']);
      expect(style.fontFamily, endsWith('IBM Plex Mono'));
      expect(style.fontFamily, isNot(contains('packages/carbon_flutter/packages')));
    });

    testWidgets('is lit by focus and dimmed when disabled', (tester) async {
      await _pump(
        tester,
        const CarbonPromptMarker(focused: false, enabled: true),
      );
      final t = CarbonTheme.of(tester.element(find.text('❯')));
      expect(markerColor(tester), t.colors.iconSecondary);

      await _pump(
        tester,
        const CarbonPromptMarker(focused: true, enabled: true),
      );
      expect(markerColor(tester), t.colors.interactive);

      await _pump(
        tester,
        const CarbonPromptMarker(focused: true, enabled: false),
      );
      expect(markerColor(tester), t.colors.iconDisabled);
    });
  });

  group('CarbonComposerSendKey', () {
    testWidgets('is an icon-only primary key that fires onPressed', (
      tester,
    ) async {
      var presses = 0;
      await _pump(
        tester,
        CarbonComposerSendKey(
          buttonKey: const Key('send'),
          semanticLabel: 'Send message',
          onPressed: () => presses++,
        ),
      );
      final button = _button(tester, find.byKey(const Key('send')));
      expect(button.semanticLabel, 'Send message');
      expect(button.kind, CarbonButtonKind.primary);
      expect(button.label, isNull);

      await tester.tap(find.byKey(const Key('send')));
      await tester.pump();
      expect(presses, 1);
    });

    testWidgets('steps down to tertiary in place when it is not the primary', (
      tester,
    ) async {
      for (final label in [null, 'Start']) {
        final sizes = <Size>{};
        for (final primary in [true, false]) {
          await _pump(
            tester,
            CarbonComposerSendKey(
              buttonKey: const Key('send'),
              semanticLabel: 'Send message',
              label: label,
              primary: primary,
              onPressed: () {},
            ),
          );
          expect(
            _button(tester, find.byKey(const Key('send'))).kind,
            primary ? CarbonButtonKind.primary : CarbonButtonKind.tertiary,
          );
          sizes.add(tester.getSize(find.byKey(const Key('send'))));
        }
        expect(sizes, hasLength(1));
      }
    });

    testWidgets('a null onPressed leaves the key disabled', (tester) async {
      await _pump(
        tester,
        const CarbonComposerSendKey(
          buttonKey: Key('send'),
          semanticLabel: 'Send message',
          onPressed: null,
        ),
      );
      expect(_button(tester, find.byKey(const Key('send'))).onPressed, isNull);
    });

    testWidgets('a label gives the labelled form', (tester) async {
      await _pump(
        tester,
        CarbonComposerSendKey(
          buttonKey: const Key('send'),
          label: 'Start',
          semanticLabel: 'Start session',
          onPressed: () {},
        ),
      );
      expect(_button(tester, find.byKey(const Key('send'))).label, 'Start');
    });

    testWidgets('the labelled form is as wide as the labelled stop key', (
      tester,
    ) async {
      await _pump(
        tester,
        CarbonComposerSendKey(
          buttonKey: const Key('send'),
          label: 'Start',
          semanticLabel: 'Start session',
          onPressed: () {},
        ),
      );
      final sendWidth = tester.getSize(find.byType(CarbonComposerSendKey)).width;

      await _pump(
        tester,
        CarbonComposerStopKey(
          buttonKey: const Key('stop'),
          label: 'Stop',
          semanticLabel: 'Stop',
          onPressed: () {},
        ),
      );
      final stopWidth = tester.getSize(find.byType(CarbonComposerStopKey)).width;
      expect(sendWidth, stopWidth);
    });
  });

  group('CarbonComposerStopKey', () {
    testWidgets('is an icon-only danger key that fires onPressed', (
      tester,
    ) async {
      var presses = 0;
      await _pump(
        tester,
        CarbonComposerStopKey(
          buttonKey: const Key('stop'),
          semanticLabel: 'Stop',
          onPressed: () => presses++,
        ),
      );
      final button = _button(tester, find.byKey(const Key('stop')));
      expect(button.semanticLabel, 'Stop');
      expect(button.kind, CarbonButtonKind.danger);
      expect(button.label, isNull);

      await tester.tap(find.byKey(const Key('stop')));
      await tester.pump();
      expect(presses, 1);
    });
  });

  group('dismiss-tap guard', () {
    // An open popup whose outside tap lands on the key under test.
    Future<void> pumpWithOpenPopup(WidgetTester tester, Widget key) async {
      final controller = CarbonPopupController();
      addTearDown(controller.dispose);
      await _pump(
        tester,
        Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            CarbonAnchoredPopup(
              controller: controller,
              popupBuilder: (context, available) =>
                  const SizedBox(width: 40, height: 40),
              child: const SizedBox(key: Key('anchor'), width: 40, height: 40),
            ),
            key,
          ],
        ),
      );
      controller.open();
      await tester.pump();
      await tester.pump();
      expect(controller.isOpen, isTrue);
    }

    for (final stop in [false, true]) {
      final name = stop ? 'stop' : 'send';
      testWidgets('the tap that closes a popup does not fire the $name key', (
        tester,
      ) async {
        var presses = 0;
        await pumpWithOpenPopup(
          tester,
          stop
              ? CarbonComposerStopKey(
                  buttonKey: const Key('key'),
                  semanticLabel: 'Stop',
                  onPressed: () => presses++,
                )
              : CarbonComposerSendKey(
                  buttonKey: const Key('key'),
                  semanticLabel: 'Send',
                  onPressed: () => presses++,
                ),
        );

        await tester.tap(find.byKey(const Key('key')));
        await tester.pump();
        expect(presses, 0);

        await tester.tap(find.byKey(const Key('key')));
        await tester.pump();
        expect(presses, 1);
      });
    }
  });

  group('reserved width', () {
    testWidgets('follows the counterpart label, not a fixed word', (
      tester,
    ) async {
      Future<double> width(String reserveLabel) async {
        await _pump(
          tester,
          CarbonComposerSendKey(
            label: 'Go',
            reserveLabel: reserveLabel,
            semanticLabel: 'Go',
            onPressed: () {},
          ),
        );
        return tester.getSize(find.byType(CarbonComposerSendKey)).width;
      }

      final short = await width('Stop');
      final long = await width('Cancel the whole run now');
      expect(long, greaterThan(short));
    });
  });
}
