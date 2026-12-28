import 'package:antgrid/providers/visible_surface.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:antgrid/widgets/mobile_bottom_nav.dart';
import 'package:antgrid/widgets/workspace_tab_bar.dart';
import 'package:flutter_test/flutter_test.dart';

import '../design/test_harness.dart';

/// Every tab on offer: these pin how the strip renders the tabs it is given,
/// not which tabs a session offers (see visible_workspace_views_test.dart).
Future<void> _pump(WidgetTester tester, Widget child) => pumpAntgrid(
  tester,
  ProviderScope(
    overrides: [
      visibleWorkspaceViewsProvider.overrideWithBuild(
        (_, _) => WorkspaceView.values,
      ),
    ],
    child: child,
  ),
);

void main() {
  // The shell computes the badge counts for the desktop tab bar; the phone's
  // bottom nav draws the same map.
  testWidgets('a pending count renders on its tab', (tester) async {
    await _pump(
      tester,
      MobileBottomNav(
        selected: WorkspaceView.terminals,
        onSelected: (_) {},
        badges: const {WorkspaceView.git: 2},
      ),
    );
    expect(find.text('2'), findsOneWidget);
  });

  testWidgets('no badge is drawn for a view with no count', (tester) async {
    await _pump(
      tester,
      MobileBottomNav(selected: WorkspaceView.terminals, onSelected: (_) {}),
    );
    for (final view in WorkspaceView.values) {
      expect(find.text(view.label), findsOneWidget);
    }
    expect(find.text('0'), findsNothing);
  });

  testWidgets('a count past three digits clamps rather than widening', (
    tester,
  ) async {
    await _pump(
      tester,
      MobileBottomNav(
        selected: WorkspaceView.git,
        onSelected: (_) {},
        badges: const {WorkspaceView.git: 250},
      ),
    );
    expect(find.text('99+'), findsOneWidget);
  });

  // Bare GestureDetectors announce as nothing, so a screen reader had no way to
  // tell a tab from the page behind it, let alone say which one was open.
  testWidgets('each tab announces as a button and says which is open', (
    tester,
  ) async {
    final handle = tester.ensureSemantics();
    await _pump(
      tester,
      MobileBottomNav(selected: WorkspaceView.git, onSelected: (_) {}),
    );

    expect(
      tester.getSemantics(find.bySemanticsLabel('Git')),
      matchesSemantics(
        label: 'Git',
        isButton: true,
        isSelected: true,
        hasSelectedState: true,
        hasTapAction: true,
        hasEnabledState: true,
        isEnabled: true,
        isFocusable: true,
        hasFocusAction: true,
      ),
    );
    expect(
      tester.getSemantics(find.bySemanticsLabel('Files')),
      matchesSemantics(
        label: 'Files',
        isButton: true,
        isSelected: false,
        hasSelectedState: true,
        hasTapAction: true,
        hasEnabledState: true,
        isEnabled: true,
        isFocusable: true,
        hasFocusAction: true,
      ),
    );
    handle.dispose();
  });

  // The workspace page had no visible way back to the conversation — only a
  // swipe and Android's system Back, which iOS does not have.
  testWidgets('leads with an agent item that returns to the conversation', (
    tester,
  ) async {
    final handle = tester.ensureSemantics();
    var agentTaps = 0;
    final selected = <WorkspaceView>[];
    await _pump(
      tester,
      MobileBottomNav(
        selected: WorkspaceView.terminals,
        onSelected: selected.add,
        onAgent: () => agentTaps++,
      ),
    );

    expect(
      tester.getTopLeft(find.text('Agent')).dx,
      lessThan(tester.getTopLeft(find.text(WorkspaceView.values.first.label)).dx),
    );
    // An action, not a tab: no selected state to announce as "not selected".
    expect(
      tester.getSemantics(find.bySemanticsLabel('Back to agent')),
      matchesSemantics(
        label: 'Back to agent',
        isButton: true,
        hasTapAction: true,
        hasEnabledState: true,
        isEnabled: true,
        isFocusable: true,
        hasFocusAction: true,
      ),
    );

    await tester.tap(find.text('Agent'));
    expect(agentTaps, 1);
    expect(selected, isEmpty);
    handle.dispose();
  });

  testWidgets('no agent item without a way back to wire it to', (
    tester,
  ) async {
    await _pump(
      tester,
      MobileBottomNav(selected: WorkspaceView.terminals, onSelected: (_) {}),
    );
    expect(find.text('Agent'), findsNothing);
  });

  // Agent and five views is the fullest the bar gets, on the narrowest phone.
  for (final scale in [1.0, 1.5]) {
    testWidgets('six items fit a 360pt phone at text scale $scale', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(360, 740);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await _pump(
        tester,
        MediaQuery(
          data: MediaQueryData(
            size: const Size(360, 740),
            textScaler: TextScaler.linear(scale),
          ),
          child: MobileBottomNav(
            selected: WorkspaceView.tasks,
            onSelected: (_) {},
            onAgent: () {},
          ),
        ),
      );
      expect(tester.takeException(), isNull);
      final bar = tester.getRect(find.byType(MobileBottomNav));
      for (final label in [
        'Agent',
        for (final view in WorkspaceView.values) view.label,
      ]) {
        final slot = tester.getRect(
          find
              .ancestor(
                of: find.text(label),
                matching: find.byType(GestureDetector),
              )
              .first,
        );
        expect(slot.width, greaterThanOrEqualTo(44), reason: label);
        expect(slot.height, greaterThanOrEqualTo(43), reason: label);
        final text = tester.getRect(find.text(label));
        expect(text.left, greaterThanOrEqualTo(slot.left), reason: label);
        expect(text.right, lessThanOrEqualTo(slot.right), reason: label);
        expect(text.bottom, lessThanOrEqualTo(bar.bottom), reason: label);
      }
    });
  }

  // The count is drawn as a bare number floating over the glyph — read on its
  // own it is a stray digit, not this tab's backlog.
  testWidgets('a badge is folded into the tab it belongs to', (tester) async {
    final handle = tester.ensureSemantics();
    await _pump(
      tester,
      MobileBottomNav(
        selected: WorkspaceView.terminals,
        onSelected: (_) {},
        badges: const {WorkspaceView.git: 2},
      ),
    );

    expect(find.bySemanticsLabel('Git, 2'), findsOneWidget);
    expect(find.bySemanticsLabel('2'), findsNothing);
    handle.dispose();
  });
}
