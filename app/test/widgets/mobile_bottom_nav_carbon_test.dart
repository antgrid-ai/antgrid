// The phone's bottom bar is a Carbon surface: nothing under its scope may
// build an Ab widget in either density or brightness, and every item keeps the
// finger target.
import 'package:antgrid/design/ab_carbon.dart';
import 'package:antgrid/providers/visible_surface.dart';
import 'package:antgrid/widgets/mobile_bottom_nav.dart';
import 'package:antgrid/widgets/workspace_tab_bar.dart';
import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/carbon_guard.dart';

Future<void> _pump(
  WidgetTester tester, {
  Brightness brightness = Brightness.light,
  WorkspaceView selected = WorkspaceView.git,
  ValueChanged<WorkspaceView>? onSelected,
  Map<WorkspaceView, int> badges = const {},
}) => tester.pumpWidget(
  ProviderScope(
    overrides: [
      visibleWorkspaceViewsProvider.overrideWithBuild(
        (_, _) => WorkspaceView.values,
      ),
    ],
    child: MaterialApp(
      theme: ThemeData(brightness: brightness),
      themeAnimationDuration: Duration.zero,
      home: Scaffold(
        body: Align(
          alignment: Alignment.bottomCenter,
          child: MobileBottomNav(
            selected: selected,
            onSelected: onSelected ?? (_) {},
            badges: badges,
          ),
        ),
      ),
    ),
  ),
);

void main() {
  for (final platform in [TargetPlatform.windows, TargetPlatform.android]) {
    for (final brightness in Brightness.values) {
      testWidgets('builds no Ab widget under its scope '
          '(${platform.name}, ${brightness.name})', (tester) async {
        try {
          debugDefaultTargetPlatformOverride = platform;
          await _pump(
            tester,
            brightness: brightness,
            badges: const {WorkspaceView.git: 3},
          );

          expect(find.byType(AbCarbonScope), findsOneWidget);
          expect(abWidgetsInScope(tester), isEmpty);
          await tester.pumpWidget(const SizedBox());
        } finally {
          debugDefaultTargetPlatformOverride = null;
        }
      });
    }
  }

  testWidgets('only the active label is semibold', (tester) async {
    await _pump(tester, selected: WorkspaceView.git);

    FontWeight? weightOf(String label) =>
        tester.widget<Text>(find.text(label)).style?.fontWeight;
    expect(weightOf(WorkspaceView.git.label), FontWeight.w600);
    for (final view in WorkspaceView.values.where((v) => v != WorkspaceView.git)) {
      expect(weightOf(view.label), FontWeight.w400, reason: view.label);
    }
  });

  for (final (platform, expected) in [
    (TargetPlatform.windows, 44.0),
    (TargetPlatform.android, 56.0),
  ]) {
    testWidgets('the bar is $expected tall and every item reaches 44 on '
        '${platform.name}', (tester) async {
      try {
        debugDefaultTargetPlatformOverride = platform;
        await _pump(tester);

        final bar = tester.getSize(find.byType(MobileBottomNav));
        expect(bar.height, expected);
        final target = tester.getSize(
          find
              .ancestor(
                of: find.text('Files'),
                matching: find.byType(GestureDetector),
              )
              .first,
        );
        expect(target.width, greaterThanOrEqualTo(44));
        // The bar's 1 px top border is laid out outside the item.
        expect(target.height, inInclusiveRange(expected - 1, expected));
        await tester.pumpWidget(const SizedBox());
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    });
  }

  testWidgets('a hardware keyboard reaches and presses the items', (
    tester,
  ) async {
    final taps = <WorkspaceView>[];
    await _pump(tester, onSelected: taps.add);

    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.space);

    expect(taps, WorkspaceView.values.take(2).toList());
    expect(
      tester
          .widgetList<CarbonFocusRing>(find.byType(CarbonFocusRing))
          .where((ring) => ring.visible),
      hasLength(1),
    );
  });

  testWidgets('a tap selects, and a re-tap on the open view still reports', (
    tester,
  ) async {
    final taps = <WorkspaceView>[];
    await _pump(tester, onSelected: taps.add);

    await tester.tap(find.text('Files'));
    await tester.tap(find.text('Git'));
    expect(taps, [WorkspaceView.files, WorkspaceView.git]);
  });
}
