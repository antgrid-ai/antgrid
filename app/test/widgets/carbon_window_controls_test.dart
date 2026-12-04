import 'package:antgrid/widgets/carbon_window_controls.dart';
import 'package:antgrid/window/window_capabilities.dart';
import 'package:antgrid/window/window_chrome.dart';
import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

Widget _host(FakeWindowChrome fake, {bool maximized = false}) {
  return ProviderScope(
    overrides: [
      windowChromeProvider.overrideWithValue(fake),
      windowMaximizedProvider.overrideWith(
        () => FixedWindowMaximized(maximized),
      ),
    ],
    child: MaterialApp(
      home: Scaffold(
        body: Align(
          alignment: Alignment.topRight,
          child: SizedBox(height: titleBarHeight, child: CarbonWindowControls()),
        ),
      ),
    ),
  );
}

class _FailingWindowChrome extends FakeWindowChrome {
  @override
  Future<void> minimize() async => throw StateError('no window');
}

// A Carbon tooltip is not a Material one, so `byTooltip` cannot find it.
Finder _control(String message) => find.byWidgetPredicate(
  (w) => w is CarbonTooltip && w.message == message,
);

void main() {
  testWidgets('renders nothing on macOS — traffic lights are native', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    try {
      await tester.pumpWidget(_host(FakeWindowChrome()));
      expect(_control('Close'), findsNothing);
      expect(tester.getSize(find.byType(CarbonWindowControls)).width, 0);
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });

  testWidgets('renders nothing on Linux — the native bar draws them', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.linux;
    try {
      await tester.pumpWidget(_host(FakeWindowChrome()));
      expect(_control('Close'), findsNothing);
      expect(tester.getSize(find.byType(CarbonWindowControls)).width, 0);
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });

  testWidgets('renders three controls on Windows', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    try {
      await tester.pumpWidget(_host(FakeWindowChrome()));
      expect(_control('Minimize'), findsOneWidget);
      expect(_control('Maximize'), findsOneWidget);
      expect(_control('Close'), findsOneWidget);
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });

  testWidgets('each caption button is 46 wide and the full bar height', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    try {
      await tester.pumpWidget(_host(FakeWindowChrome()));
      for (final name in ['Minimize', 'Maximize', 'Close']) {
        final size = tester.getSize(_control(name));
        expect(size.width, 46.0, reason: name);
        expect(size.height, titleBarHeight, reason: name);
      }
      expect(tester.getSize(find.byType(CarbonWindowControls)).width, 46.0 * 3);
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });

  testWidgets('shows Restore instead of Maximize when maximized', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    try {
      await tester.pumpWidget(_host(FakeWindowChrome(), maximized: true));
      expect(_control('Restore'), findsOneWidget);
      expect(_control('Maximize'), findsNothing);
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });

  testWidgets('each control invokes its window action', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    try {
      final fake = FakeWindowChrome();
      await tester.pumpWidget(_host(fake));

      await tester.tap(_control('Minimize'));
      await tester.tap(_control('Maximize'));
      await tester.tap(_control('Close'));
      await tester.pump();

      expect(fake.calls, ['minimize', 'toggleMaximize', 'close']);
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });

  // The tap discards the platform call's future, so a rejection would land as
  // an unhandled error, which fails this test.
  testWidgets('a failing window action does not escape the tap', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    try {
      await tester.pumpWidget(_host(_FailingWindowChrome()));
      await tester.tap(_control('Minimize'));
      await tester.pump();
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });
}
