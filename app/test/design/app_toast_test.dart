import 'dart:async';

import 'package:antgrid/design/app_toast.dart';
import 'package:antgrid/design/ab_theme.dart';
import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'test_harness.dart';

// TargetPlatformVariant (not a manual debugDefaultTargetPlatformOverride)
// because the test binding asserts the override is back to null before the
// test body ends; the variant handles set/restore at the right lifecycle
// points.
const _desktop = TargetPlatformVariant(<TargetPlatform>{
  TargetPlatform.windows,
});
const _touch = TargetPlatformVariant(<TargetPlatform>{TargetPlatform.iOS});

const _margin = 16.0;

final _toast = find.byType(CarbonToast);
final _closeButton = find.descendant(
  of: _toast,
  matching: find.byType(CarbonButton),
);

/// Pumps an empty page and returns a route context under the [AppToastHost].
Future<BuildContext> _pumpHost(WidgetTester tester) async {
  late BuildContext ctx;
  await pumpAntgrid(
    tester,
    Builder(
      builder: (context) {
        ctx = context;
        return const SizedBox.shrink();
      },
    ),
  );
  return ctx;
}

/// Sizes the test view in logical pixels (device pixel ratio 1) so rects read
/// as the window's own coordinates.
void _sizeView(WidgetTester tester, Size size) {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = size;
  addTearDown(tester.view.reset);
}

/// Pumps an app whose [AppToastHost] wraps a Column holding a widget ABOVE the
/// Navigator and the Navigator itself, returning a context from each side.
Future<({BuildContext above, BuildContext route})> _pumpSplitContexts(
  WidgetTester tester,
) async {
  late BuildContext above;
  late BuildContext route;
  await tester.pumpWidget(
    MaterialApp(
      theme: ThemeData.dark().copyWith(
        extensions: <ThemeExtension<dynamic>>[kDefaultPalette],
      ),
      builder: (context, child) => AppToastHost(
        child: Column(
          children: [
            Builder(
              builder: (context) {
                above = context;
                return const SizedBox.shrink();
              },
            ),
            Expanded(child: child!),
          ],
        ),
      ),
      home: Builder(
        builder: (context) {
          route = context;
          return const SizedBox.shrink();
        },
      ),
    ),
  );
  return (above: above, route: route);
}

Iterable<Color?> _fills(WidgetTester tester) => tester
    .widgetList<DecoratedBox>(
      find.descendant(of: _toast, matching: find.byType(DecoratedBox)),
    )
    .map((box) => box.decoration)
    .whereType<BoxDecoration>()
    .map((d) => d.color);

void main() {
  testWidgets('renders title and subtitle', (tester) async {
    final ctx = await _pumpHost(tester);

    showAppToastOverlay(
      ctx,
      toast: const AppToast(
        title: 'Session committed',
        subtitle: '14 files · feat/auth-flow',
      ),
    );
    await tester.pump();

    expect(find.text('Session committed'), findsOneWidget);
    expect(find.text('14 files · feat/auth-flow'), findsOneWidget);
    await tester.pump(const Duration(seconds: 4));
  });

  group('kind', () {
    const expectedAccent = {
      ToastKind.info: CarbonNotificationKind.info,
      ToastKind.success: CarbonNotificationKind.success,
      ToastKind.warning: CarbonNotificationKind.warning,
      ToastKind.error: CarbonNotificationKind.error,
    };
    final colors = CarbonThemeData.forBrightness(Brightness.dark).colors;
    final accentOf = {
      ToastKind.info: colors.supportInfoInverse,
      ToastKind.success: colors.supportSuccessInverse,
      ToastKind.warning: colors.supportWarningInverse,
      ToastKind.error: colors.supportErrorInverse,
    };

    for (final kind in ToastKind.values) {
      testWidgets('${kind.name} renders a Carbon toast of that kind', (
        tester,
      ) async {
        final ctx = await _pumpHost(tester);

        showAppToast(ctx, 'A message', kind: kind);
        await tester.pump();

        expect(
          tester.widget<CarbonToast>(_toast).kind,
          expectedAccent[kind],
        );
        final icon = tester.widget<CarbonStatusIcon>(
          find.descendant(of: _toast, matching: find.byType(CarbonStatusIcon)),
        );
        expect(icon.color, accentOf[kind]);
        await tester.pump(const Duration(seconds: 4));
      });
    }

    testWidgets('a toast with no kind is info', (tester) async {
      final ctx = await _pumpHost(tester);

      showAppToast(ctx, 'A message');
      await tester.pump();

      expect(tester.widget<CarbonToast>(_toast).kind, CarbonNotificationKind.info);
      await tester.pump(const Duration(seconds: 4));
    });
  });

  group('high-contrast fill', () {
    testWidgets('a dark palette renders the inverse (light) fill', (
      tester,
    ) async {
      final ctx = await _pumpHost(tester);

      showAppToast(ctx, 'A message');
      await tester.pump();

      final dark = CarbonThemeData.forBrightness(Brightness.dark).colors;
      expect(_fills(tester), contains(dark.backgroundInverse));
      expect(_fills(tester), isNot(contains(dark.notificationBackgroundInfo)));
      await tester.pump(const Duration(seconds: 4));
    });

    testWidgets('a light palette renders the inverse (dark) fill', (
      tester,
    ) async {
      late BuildContext ctx;
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData.light(),
          builder: (context, child) => AppToastHost(child: child!),
          home: Builder(
            builder: (context) {
              ctx = context;
              return const SizedBox.shrink();
            },
          ),
        ),
      );

      showAppToast(ctx, 'A message');
      await tester.pump();

      final light = CarbonThemeData.forBrightness(Brightness.light).colors;
      expect(_fills(tester), contains(light.backgroundInverse));
      await tester.pump(const Duration(seconds: 4));
    });
  });

  group('close button', () {
    testWidgets('is present and dismisses the toast on every platform', (
      tester,
    ) async {
      final ctx = await _pumpHost(tester);

      showAppToast(ctx, 'Path copied');
      await tester.pump();
      expect(_closeButton, findsOneWidget);

      // Well before the 4s default duration: proves the button, not the
      // timer, took it down.
      await tester.tap(_closeButton);
      await tester.pump();
      expect(find.text('Path copied'), findsNothing);
    }, variant: TargetPlatformVariant.all());

    testWidgets('is a touch-size target on a phone', (tester) async {
      final ctx = await _pumpHost(tester);

      showAppToast(ctx, 'Path copied');
      await tester.pump();

      final size = tester.getSize(_closeButton);
      expect(size.width, greaterThanOrEqualTo(44));
      expect(size.height, greaterThanOrEqualTo(44));
      await tester.pump(const Duration(seconds: 4));
    }, variant: _touch);

    testWidgets('does not run the action', (tester) async {
      final ctx = await _pumpHost(tester);
      var acted = false;

      showAppToastOverlay(
        ctx,
        toast: AppToast(
          title: 'Agent needs you',
          actionLabel: 'Open',
          onAction: () => acted = true,
        ),
      );
      await tester.pump();

      await tester.tap(_closeButton.last);
      await tester.pump();

      expect(acted, isFalse);
      expect(find.text('Agent needs you'), findsNothing);
    }, variant: _desktop);
  });

  group('action', () {
    testWidgets('renders as one tertiary button', (tester) async {
      final ctx = await _pumpHost(tester);
      showAppToastOverlay(
        ctx,
        toast: AppToast(title: 'Ready', actionLabel: 'Open', onAction: () {}),
      );
      await tester.pump();

      final button = tester.widget<CarbonButton>(
        find.widgetWithText(CarbonButton, 'Open'),
      );
      expect(button.kind, CarbonButtonKind.tertiary);
    });

    testWidgets('a toast with an action stays until the user acts, whatever '
        'duration the caller passes', (tester) async {
      final ctx = await _pumpHost(tester);
      var acted = false;
      showAppToastOverlay(
        ctx,
        toast: AppToast(
          title: 'Ready',
          actionLabel: 'Open',
          onAction: () => acted = true,
        ),
        duration: const Duration(seconds: 1),
      );
      await tester.pump();
      await tester.pump(const Duration(minutes: 5));

      expect(find.text('Ready'), findsOneWidget);

      await tester.tap(find.text('Open'));
      await tester.pump();
      expect(acted, isTrue);
      expect(find.text('Ready'), findsNothing);
    });

    testWidgets('a pressable toast opens on a press of the card and times '
        'out like a plain one', (tester) async {
      final ctx = await _pumpHost(tester);
      var opened = 0;
      void notify() => showAppToastOverlay(
        ctx,
        toast: AppToast(title: 'Waiting for input', onTap: () => opened++),
        duration: const Duration(seconds: 2),
      );

      notify();
      await tester.pump();
      expect(_closeButton, findsOneWidget, reason: 'no action button');
      await tester.tap(find.text('Waiting for input'));
      await tester.pump();
      expect(opened, 1);
      expect(find.text('Waiting for input'), findsNothing);

      notify();
      await tester.pump();
      await tester.pump(const Duration(seconds: 3));
      expect(find.text('Waiting for input'), findsNothing);
      expect(opened, 1);
    });

    testWidgets('closing a pressable toast does not open it', (tester) async {
      final ctx = await _pumpHost(tester);
      var opened = false;
      showAppToastOverlay(
        ctx,
        toast: AppToast(title: 'Finished', onTap: () => opened = true),
      );
      await tester.pump();
      await tester.tap(_closeButton);
      await tester.pump();
      expect(opened, isFalse);
      expect(find.text('Finished'), findsNothing);
    });

    testWidgets('a toast without an action still times out', (tester) async {
      final ctx = await _pumpHost(tester);
      showAppToastOverlay(
        ctx,
        toast: const AppToast(title: 'Saved'),
        duration: const Duration(seconds: 2),
      );
      await tester.pump();
      expect(find.text('Saved'), findsOneWidget);
      await tester.pump(const Duration(seconds: 3));
      expect(find.text('Saved'), findsNothing);
    });

    testWidgets('dismisses the toast, then runs the callback', (tester) async {
      final ctx = await _pumpHost(tester);
      final log = <String>[];

      showAppToastOverlay(
        ctx,
        toast: AppToast(
          title: 'Agent needs you',
          subtitle: 'Ship it?',
          actionLabel: 'Open',
          onAction: () => log.add('action'),
        ),
        duration: const Duration(seconds: 8),
      );
      await tester.pump();
      expect(find.text('Open'), findsOneWidget);
      AppToaster.maybeOf(ctx)!.addListener(() => log.add('dismissed'));

      await tester.tap(find.text('Open'));
      await tester.pump();

      expect(log, ['dismissed', 'action']);
      // Gone well inside the 8s duration: the tap dismissed it, not a timer.
      expect(find.text('Agent needs you'), findsNothing);
    }, variant: TargetPlatformVariant.all());
  });

  group('burst', () {
    testWidgets('five toasts show four plus a "1 more" line, the fifth '
        'appears once one goes and its timer starts only then', (
      tester,
    ) async {
      final ctx = await _pumpHost(tester);

      for (var i = 0; i < 5; i++) {
        showAppToast(ctx, 'toast $i');
      }
      await tester.pump();

      expect(_toast, findsNWidgets(4));
      expect(find.text('1 more'), findsOneWidget);
      expect(find.text('toast 4'), findsNothing);

      await tester.pump(const Duration(seconds: 3));
      await tester.tap(_closeButton.first);
      await tester.pump();

      expect(find.text('toast 0'), findsNothing);
      expect(find.text('toast 4'), findsOneWidget);
      expect(find.text('1 more'), findsNothing);

      // The other three expire at 4s. Had the fifth's 4s started when it was
      // queued it would be gone by 6s; it was shown at 3s, so it lasts to 7s.
      await tester.pump(const Duration(seconds: 3));
      expect(find.text('toast 4'), findsOneWidget);
      expect(find.text('toast 1'), findsNothing);

      await tester.pump(const Duration(milliseconds: 1500));
      expect(_toast, findsNothing);
    });

    testWidgets('a burst of ten shows in waves of four, oldest first', (
      tester,
    ) async {
      final ctx = await _pumpHost(tester);

      for (var i = 0; i < 10; i++) {
        showAppToast(ctx, 'toast $i');
      }
      await tester.pump();

      expect(_toast, findsNWidgets(4));
      expect(find.text('toast 0'), findsOneWidget);
      expect(find.text('toast 9'), findsNothing);
      expect(find.text('6 more'), findsOneWidget);

      await tester.pump(const Duration(seconds: 4));
      expect(find.text('toast 0'), findsNothing);
      expect(find.text('toast 4'), findsOneWidget);
      expect(find.text('2 more'), findsOneWidget);

      await tester.pump(const Duration(seconds: 4));
      expect(find.text('toast 9'), findsOneWidget);
      expect(find.textContaining(' more'), findsNothing);

      await tester.pump(const Duration(seconds: 4));
      expect(_toast, findsNothing);
    });
  });

  group('timer', () {
    testWidgets('hovering holds the timer, leaving restarts it', (
      tester,
    ) async {
      final ctx = await _pumpHost(tester);

      showAppToast(ctx, 'Path copied');
      await tester.pump();

      final gesture = await tester.createGesture(kind: PointerDeviceKind.mouse);
      addTearDown(gesture.removePointer);
      await gesture.addPointer(location: tester.getCenter(_toast));
      await tester.pump(const Duration(seconds: 10));
      expect(find.text('Path copied'), findsOneWidget);

      await gesture.moveTo(const Offset(1, 1));
      await tester.pump(const Duration(seconds: 5));
      expect(find.text('Path copied'), findsNothing);
    }, variant: _desktop);

    testWidgets('keyboard focus inside the card holds the timer', (
      tester,
    ) async {
      final ctx = await _pumpHost(tester);

      showAppToast(ctx, 'Path copied');
      await tester.pump();

      // Programmatic, not Tab: the toast host sits beside the Navigator,
      // outside every route's focus scope, so route traversal never reaches it.
      // The first Focus under the button belongs to its tooltip, which
      // cannot take focus; the detector holds the button's real node.
      final focused = tester
          .widget<FocusableActionDetector>(
            find.descendant(
              of: _closeButton,
              matching: find.byType(FocusableActionDetector),
            ),
          )
          .focusNode!;
      focused.requestFocus();
      await tester.pump();
      expect(FocusManager.instance.primaryFocus, same(focused));

      await tester.pump(const Duration(seconds: 10));
      expect(find.text('Path copied'), findsOneWidget);

      focused.unfocus();
      await tester.pump();
      await tester.pump(const Duration(seconds: 5));
      expect(find.text('Path copied'), findsNothing);
    }, variant: _desktop);

    testWidgets('a repeat while hovered leaves the timer paused', (
      tester,
    ) async {
      final ctx = await _pumpHost(tester);

      showAppToast(ctx, 'Path copied');
      await tester.pump();

      final gesture = await tester.createGesture(kind: PointerDeviceKind.mouse);
      addTearDown(gesture.removePointer);
      await gesture.addPointer(location: tester.getCenter(_toast));
      await tester.pump(const Duration(seconds: 10));

      showAppToast(ctx, 'Path copied');
      await tester.pump();
      await tester.pump(const Duration(seconds: 10));
      expect(_toast, findsOneWidget);

      await gesture.moveTo(const Offset(1, 1));
      await tester.pump(const Duration(seconds: 5));
      expect(_toast, findsNothing);
    }, variant: _desktop);

    testWidgets('never runs under screen-reader navigation', (tester) async {
      late BuildContext ctx;
      await tester.pumpWidget(
        MaterialApp(
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(accessibleNavigation: true),
            child: AppToastHost(child: child!),
          ),
          home: Builder(
            builder: (context) {
              ctx = context;
              return const SizedBox.shrink();
            },
          ),
        ),
      );

      showAppToast(ctx, 'Path copied');
      await tester.pump();
      await tester.pump(const Duration(seconds: 60));

      expect(find.text('Path copied'), findsOneWidget);

      await tester.tap(_closeButton);
      await tester.pump();
      expect(find.text('Path copied'), findsNothing);
    });
  });

  group('swipe', () {
    testWidgets('a fling dismisses the toast well before its timer', (
      tester,
    ) async {
      final ctx = await _pumpHost(tester);

      showAppToast(ctx, 'Copied to clipboard');
      await tester.pump();
      expect(find.text('Copied to clipboard'), findsOneWidget);

      await tester.fling(_toast, const Offset(-300, 0), 1000);
      // The exit animation runs on a short delayed Future, not a pump-driven
      // animation: advance time past it rather than pumpAndSettle.
      await tester.pump(const Duration(milliseconds: 250));

      expect(find.text('Copied to clipboard'), findsNothing);
    }, variant: _touch);

    testWidgets('a short drag that falls short springs back, not dismissed', (
      tester,
    ) async {
      final ctx = await _pumpHost(tester);

      showAppToast(ctx, 'Copied to clipboard');
      await tester.pump();

      // Well under the commit distance and too slow to fling.
      await tester.drag(_toast, const Offset(-20, 0));
      await tester.pump(const Duration(milliseconds: 250));

      expect(find.text('Copied to clipboard'), findsOneWidget);
      await tester.pump(const Duration(seconds: 4));
    }, variant: _touch);

    testWidgets('a repeat during a swipe-out shows a fresh card', (
      tester,
    ) async {
      final ctx = await _pumpHost(tester);

      showAppToast(ctx, 'Copied to clipboard');
      await tester.pump();
      await tester.fling(_toast, const Offset(-300, 0), 1000);
      await tester.pump(const Duration(milliseconds: 50));

      // Inside the swipe's exit delay: merging into the leaving card would
      // lose this one with it.
      showAppToast(ctx, 'Copied to clipboard');
      await tester.pump(const Duration(milliseconds: 250));

      expect(find.text('Copied to clipboard'), findsOneWidget);
      await tester.pump(const Duration(seconds: 5));
    }, variant: _touch);
  });

  group('placement', () {
    testWidgets('desktop: bottom-right within the margin, at most 288 wide', (
      tester,
    ) async {
      _sizeView(tester, const Size(1280, 800));
      final ctx = await _pumpHost(tester);

      showAppToast(ctx, 'Copied to clipboard');
      await tester.pump();

      final rect = tester.getRect(_toast);
      expect(rect.right, 1280 - _margin);
      expect(rect.bottom, 800 - _margin);
      expect(rect.width, lessThanOrEqualTo(288));
      // The 40px title bar holds the caption buttons at the top-right.
      expect(rect.top, greaterThan(700));
      await tester.pump(const Duration(seconds: 4));
    }, variant: _desktop);

    testWidgets('desktop: a window narrower than the card still fits it', (
      tester,
    ) async {
      _sizeView(tester, const Size(200, 800));
      final ctx = await _pumpHost(tester);

      showAppToast(ctx, 'Copied to clipboard');
      await tester.pump();

      final rect = tester.getRect(_toast);
      expect(rect.left, greaterThanOrEqualTo(_margin));
      expect(rect.right, 200 - _margin);
      await tester.pump(const Duration(seconds: 4));
    }, variant: _desktop);

    testWidgets('phone: spans the width minus the margins, above the inset '
        'and keyboard', (tester) async {
      _sizeView(tester, const Size(400, 800));
      tester.view.viewPadding = const FakeViewPadding(bottom: 34);
      tester.view.padding = const FakeViewPadding(bottom: 34);
      final ctx = await _pumpHost(tester);

      showAppToast(ctx, 'Copied to clipboard');
      await tester.pump();

      var rect = tester.getRect(_toast);
      expect(rect.left, _margin);
      expect(rect.right, 400 - _margin);
      expect(rect.bottom, 800 - 34 - _margin);

      // A keyboard covers the system inset: the platform reports the padding
      // as consumed while viewPadding keeps the raw value.
      tester.view.viewInsets = const FakeViewPadding(bottom: 300);
      tester.view.padding = FakeViewPadding.zero;
      await tester.pump();

      rect = tester.getRect(_toast);
      expect(rect.left, _margin);
      expect(rect.right, 400 - _margin);
      expect(rect.bottom, 800 - 300 - _margin);
      await tester.pump(const Duration(seconds: 4));
    }, variant: _touch);

    testWidgets('the newest toast is nearest the bottom edge', (tester) async {
      final ctx = await _pumpHost(tester);

      showAppToast(ctx, 'first');
      showAppToast(ctx, 'second');
      await tester.pump();

      expect(
        tester.getBottomLeft(find.text('second')).dy,
        greaterThan(tester.getBottomLeft(find.text('first')).dy),
      );
      await tester.pump(const Duration(seconds: 4));
    });
  });

  group('dedupe', () {
    testWidgets('identical toasts share one card and restart its timer', (
      tester,
    ) async {
      final ctx = await _pumpHost(tester);

      for (var i = 0; i < 5; i++) {
        showAppToast(ctx, 'Copied to clipboard');
      }
      await tester.pump();
      expect(_toast, findsOneWidget);

      await tester.pump(const Duration(seconds: 3));
      showAppToast(ctx, 'Copied to clipboard');
      await tester.pump();
      expect(_toast, findsOneWidget);

      // Past the first call's 4s, inside the last call's window.
      await tester.pump(const Duration(seconds: 3));
      expect(find.text('Copied to clipboard'), findsOneWidget);

      await tester.pump(const Duration(milliseconds: 1500));
      expect(_toast, findsNothing);
    });

    testWidgets('a repeat landing as the old timer fires keeps the card', (
      tester,
    ) async {
      final ctx = await _pumpHost(tester);

      showAppToast(ctx, 'Copied to clipboard');
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 3999));

      // pump elapses time (firing the old card's timer) before it builds the
      // repeat's card, so the old timer lands between the two.
      showAppToast(ctx, 'Copied to clipboard');
      await tester.pump(const Duration(milliseconds: 2));
      expect(find.text('Copied to clipboard'), findsOneWidget);

      await tester.pump(const Duration(seconds: 4));
      expect(_toast, findsNothing);
    });

    testWidgets('a repeat moves the card to the newest position', (
      tester,
    ) async {
      final ctx = await _pumpHost(tester);

      showAppToast(ctx, 'a');
      showAppToast(ctx, 'b');
      showAppToast(ctx, 'a');
      await tester.pump();

      expect(_toast, findsNWidgets(2));
      expect(
        tester.getBottomLeft(find.text('a')).dy,
        greaterThan(tester.getBottomLeft(find.text('b')).dy),
      );
      await tester.pump(const Duration(seconds: 4));
    });

    testWidgets('repeats do not count against the burst cap', (tester) async {
      final ctx = await _pumpHost(tester);

      // A run of repeats at the tail would push the originals out of view if
      // each one took a slot, so every distinct title showing proves the
      // repeats merged.
      for (final title in ['a', 'b', 'c', 'd', 'a', 'a', 'a', 'a']) {
        showAppToast(ctx, title);
      }
      await tester.pump();

      expect(_toast, findsNWidgets(4));
      expect(find.textContaining(' more'), findsNothing);
      for (final title in ['a', 'b', 'c', 'd']) {
        expect(find.text(title), findsOneWidget);
      }
      expect(
        tester.getTopLeft(find.text('a')).dy,
        greaterThan(tester.getTopLeft(find.text('d')).dy),
        reason: 'the merged toast moves to the newest slot, nearest the bottom',
      );
      await tester.pump(const Duration(seconds: 4));
    });

    testWidgets('a different subtitle is not a repeat', (tester) async {
      final ctx = await _pumpHost(tester);

      showAppToastOverlay(
        ctx,
        toast: const AppToast(title: 'Saved', subtitle: 'a'),
      );
      showAppToastOverlay(
        ctx,
        toast: const AppToast(title: 'Saved', subtitle: 'b'),
      );
      await tester.pump();

      expect(_toast, findsNWidgets(2));
      await tester.pump(const Duration(seconds: 4));
    });

    testWidgets('a different kind is not a repeat', (tester) async {
      final ctx = await _pumpHost(tester);

      showAppToast(ctx, 'Saved');
      showAppToast(ctx, 'Saved', kind: ToastKind.error);
      await tester.pump();

      expect(_toast, findsNWidgets(2));
      await tester.pump(const Duration(seconds: 4));
    });

    testWidgets('toasts with an action are never merged', (tester) async {
      final ctx = await _pumpHost(tester);
      var firstActed = false;
      var secondActed = false;

      showAppToastOverlay(
        ctx,
        toast: AppToast(
          title: 'Deleted',
          actionLabel: 'Undo',
          onAction: () => firstActed = true,
        ),
      );
      showAppToastOverlay(
        ctx,
        toast: AppToast(
          title: 'Deleted',
          actionLabel: 'Undo',
          onAction: () => secondActed = true,
        ),
      );
      // A plain toast with the same title is not a repeat of an actionable one.
      showAppToast(ctx, 'Deleted');
      await tester.pump();

      expect(_toast, findsNWidgets(3));

      await tester.tap(find.text('Undo').first);
      await tester.pump();
      expect(firstActed, isTrue);
      expect(secondActed, isFalse);
      await tester.pump(const Duration(seconds: 4));
    });
  });

  testWidgets('clearPrevious removes existing cards before adding', (
    tester,
  ) async {
    final ctx = await _pumpHost(tester);

    showAppToast(ctx, 'a');
    showAppToast(ctx, 'b');
    await tester.pump();
    expect(_toast, findsNWidgets(2));

    showAppToast(ctx, 'c', clearPrevious: true);
    await tester.pump();

    expect(_toast, findsOneWidget);
    expect(find.text('c'), findsOneWidget);
    await tester.pump(const Duration(seconds: 4));
  });

  testWidgets('a custom duration is honoured', (tester) async {
    final ctx = await _pumpHost(tester);

    showAppToast(ctx, 'Slow', duration: const Duration(seconds: 10));
    await tester.pump();
    await tester.pump(const Duration(seconds: 9));
    expect(find.text('Slow'), findsOneWidget);

    await tester.pump(const Duration(seconds: 1));
    expect(find.text('Slow'), findsNothing);
  });

  testWidgets('host torn down before the timer fires: no error, no leaked '
      'timer', (tester) async {
    final ctx = await _pumpHost(tester);

    showAppToast(ctx, 'Copied to clipboard');
    await tester.pump();
    expect(_toast, findsOneWidget);

    // No long pump after teardown: a timer that dispose failed to cancel would
    // run to completion inside it. Left pending, it trips flutter_test's
    // end-of-test pending-timer check instead.
    await tester.pumpWidget(const SizedBox.shrink());

    expect(tester.takeException(), isNull);
    expect(_toast, findsNothing);
  });

  testWidgets('showAppToast from the root NavigatorState context renders', (
    tester,
  ) async {
    await _pumpHost(tester);
    final navigator = tester.state<NavigatorState>(find.byType(Navigator));

    showAppToast(navigator.context, 'Reported');
    await tester.pump();

    expect(find.text('Reported'), findsOneWidget);
    await tester.pump(const Duration(seconds: 4));
  });

  group('AppToastHost', () {
    testWidgets('toasts render above an open dialog and take taps through its '
        'barrier', (tester) async {
      final ctx = await _pumpHost(tester);
      var acted = false;

      showAppToast(ctx, 'Before dialog', duration: const Duration(seconds: 30));
      await tester.pump();
      unawaited(
        showDialog<void>(
          context: ctx,
          builder: (_) => const Center(child: Text('Dialog body')),
        ),
      );
      await tester.pumpAndSettle();

      showAppToastOverlay(
        ctx,
        toast: AppToast(
          title: 'While dialog',
          actionLabel: 'Undo',
          onAction: () => acted = true,
        ),
        duration: const Duration(seconds: 30),
      );
      await tester.pump();

      expect(find.text('Dialog body'), findsOneWidget);
      expect(find.text('Before dialog').hitTestable(), findsOneWidget);
      expect(find.text('While dialog').hitTestable(), findsOneWidget);

      // The barrier is dismissible: had the tap reached it, the dialog would
      // have popped.
      await tester.tap(find.text('Undo'));
      await tester.pumpAndSettle();

      expect(acted, isTrue);
      expect(find.text('While dialog'), findsNothing);
      expect(find.text('Dialog body'), findsOneWidget);

      clearAppToasts(ctx);
      await tester.pump();
    });

    testWidgets('a tap beside a toast reaches the page underneath', (
      tester,
    ) async {
      _sizeView(tester, const Size(1280, 800));
      late BuildContext ctx;
      var taps = 0;
      await pumpAntgrid(
        tester,
        GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () => taps++,
          child: SizedBox.expand(
            child: Builder(
              builder: (context) {
                ctx = context;
                return const SizedBox.shrink();
              },
            ),
          ),
        ),
      );

      showAppToast(ctx, 'Path copied');
      await tester.pump();
      final toast = tester.getRect(_toast);

      // Level with the card, and far from it.
      await tester.tapAt(Offset(_margin, toast.center.dy));
      await tester.pump();
      await tester.tapAt(const Offset(_margin, _margin));
      await tester.pump();

      expect(taps, 2);
      expect(find.text('Path copied'), findsOneWidget);
      await tester.pump(const Duration(seconds: 4));
    }, variant: _desktop);

    testWidgets('toasts from above and below the Navigator render in one '
        'stack', (tester) async {
      final contexts = await _pumpSplitContexts(tester);

      showAppToast(contexts.above, 'Copied to clipboard');
      showAppToast(contexts.route, 'Copied to clipboard');
      await tester.pump();
      expect(_toast, findsOneWidget);

      showAppToast(contexts.route, 'Saved');
      await tester.pump();
      expect(_toast, findsNWidgets(2));
      expect(
        tester.getTopLeft(find.text('Saved')).dy,
        greaterThan(tester.getBottomLeft(find.text('Copied to clipboard')).dy),
        reason: 'stacked in one column, newest nearest the bottom',
      );
      await tester.pump(const Duration(seconds: 4));
    });
  });

  group('keyboard', () {
    /// A page with one focused field standing in for whatever the user was
    /// typing in, which records any key the focus tree hands it.
    Future<(BuildContext, FocusNode, List<LogicalKeyboardKey>)> pumpFocused(
      WidgetTester tester,
    ) async {
      final field = FocusNode(debugLabel: 'page field');
      addTearDown(field.dispose);
      final received = <LogicalKeyboardKey>[];
      late BuildContext ctx;
      await pumpAntgrid(
        tester,
        Builder(
          builder: (context) {
            ctx = context;
            return Focus(
              focusNode: field,
              autofocus: true,
              onKeyEvent: (_, event) {
                if (event is KeyDownEvent) received.add(event.logicalKey);
                return KeyEventResult.handled;
              },
              child: const SizedBox(width: 10, height: 10),
            );
          },
        ),
      );
      await tester.pump();
      expect(FocusManager.instance.primaryFocus, same(field));
      return (ctx, field, received);
    }

    FocusNode buttonNode(WidgetTester tester, Finder button) => tester
        .widget<FocusableActionDetector>(
          find.descendant(
            of: button,
            matching: find.byType(FocusableActionDetector),
          ),
        )
        .focusNode!;

    final openButton = find.widgetWithText(CarbonButton, 'Open');

    testWidgets('F6 with no toast showing reaches the page, not the host', (
      tester,
    ) async {
      final (_, field, received) = await pumpFocused(tester);

      await tester.sendKeyEvent(LogicalKeyboardKey.f6);
      await tester.pump();

      expect(received, [LogicalKeyboardKey.f6]);
      expect(FocusManager.instance.primaryFocus, same(field));
    }, variant: _desktop);

    testWidgets("F6 jumps to the newest toast's action, F6 again goes back", (
      tester,
    ) async {
      final (ctx, field, received) = await pumpFocused(tester);
      showAppToast(ctx, 'Older');
      showAppToastOverlay(
        ctx,
        toast: AppToast(
          title: 'release-notes needs you',
          actionLabel: 'Open',
          onAction: () {},
        ),
      );
      await tester.pump();

      await tester.sendKeyEvent(LogicalKeyboardKey.f6);
      await tester.pump();
      expect(received, isEmpty, reason: 'the host claims F6 over a toast');
      expect(
        FocusManager.instance.primaryFocus,
        same(buttonNode(tester, openButton)),
      );

      await tester.sendKeyEvent(LogicalKeyboardKey.f6);
      await tester.pump();
      expect(FocusManager.instance.primaryFocus, same(field));
      expect(received, isEmpty);
      await tester.pump(const Duration(seconds: 8));
    }, variant: _desktop);

    testWidgets("Tab moves between the toasts' buttons and stays among them", (
      tester,
    ) async {
      final (ctx, _, _) = await pumpFocused(tester);
      showAppToastOverlay(
        ctx,
        toast: AppToast(
          title: 'release-notes needs you',
          actionLabel: 'Open',
          onAction: () {},
        ),
      );
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.f6);
      await tester.pump();
      final open = buttonNode(tester, openButton);
      expect(FocusManager.instance.primaryFocus, same(open));

      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
      final next = FocusManager.instance.primaryFocus;
      expect(next, isNot(same(open)));
      expect(
        find.descendant(of: _toast, matching: find.byWidget(next!.context!.widget)),
        findsOneWidget,
        reason: 'Tab stays inside the toast stack',
      );

      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
      expect(FocusManager.instance.primaryFocus, same(open));
      await tester.pump(const Duration(seconds: 8));
    }, variant: _desktop);

    testWidgets('Escape closes the focused toast and returns focus', (
      tester,
    ) async {
      final (ctx, field, received) = await pumpFocused(tester);
      showAppToast(ctx, 'Path copied');
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.f6);
      await tester.pump();
      expect(FocusManager.instance.primaryFocus, isNot(same(field)));

      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pump();
      await tester.pump();

      expect(find.text('Path copied'), findsNothing);
      expect(FocusManager.instance.primaryFocus, same(field));
      expect(received, isEmpty);
    }, variant: _desktop);

    testWidgets('pressing the focused Open runs it and returns focus', (
      tester,
    ) async {
      final (ctx, field, _) = await pumpFocused(tester);
      var opened = 0;
      showAppToastOverlay(
        ctx,
        toast: AppToast(
          title: 'release-notes needs you',
          actionLabel: 'Open',
          onAction: () => opened++,
        ),
      );
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.f6);
      await tester.pump();

      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump();
      await tester.pump();

      expect(opened, 1);
      expect(_toast, findsNothing);
      expect(FocusManager.instance.primaryFocus, same(field));
    }, variant: _desktop);

    testWidgets('a modified F6 is left alone', (tester) async {
      final (ctx, field, received) = await pumpFocused(tester);
      showAppToast(ctx, 'Path copied');
      await tester.pump();

      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.f6);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pump();

      expect(FocusManager.instance.primaryFocus, same(field));
      expect(received, contains(LogicalKeyboardKey.f6));
      await tester.pump(const Duration(seconds: 4));
    }, variant: _desktop);
  });
}
