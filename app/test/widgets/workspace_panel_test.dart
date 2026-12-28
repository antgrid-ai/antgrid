// Pins `WorkspacePanel`'s `IndexedStack` children against `WorkspaceView`'s
// ordinals — nothing else in the suite mounts this widget's body, so nothing
// else would catch a tab whose enum member has no matching child (or the
// reverse).
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:antgrid/design/ab_carbon.dart';
import 'package:antgrid/design/ab_theme.dart';
import 'package:antgrid/lead/lead_strings.dart';
import 'package:antgrid/providers/sessions.dart' show activeSessionIdProvider;
import 'package:antgrid/providers/value_controller.dart';
import 'package:antgrid/providers/visible_surface.dart';
import 'package:antgrid/widgets/lead/lead_tasks_tab_view.dart';
import 'package:antgrid/widgets/workspace_panel.dart';
import 'package:antgrid/widgets/workspace_tab_bar.dart';

import '../lead/lead_fixtures.dart';

void main() {
  testWidgets('every WorkspaceView ordinal has a matching IndexedStack child', (
    tester,
  ) async {
    // Walks the whole enum rather than the view a change happens to touch: an
    // append with no child in the same slot, or a removal that leaves one
    // behind, is exactly the failure this file exists to catch.
    for (final view in WorkspaceView.values) {
      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp(
            home: Scaffold(
              body: WorkspacePanel(
                selectedView: view,
                onViewSelected: (_) {},
              ),
            ),
          ),
        ),
      );
      await tester.pump();

      expect(
        tester.takeException(),
        isNull,
        reason: 'WorkspaceView.$view crashed the IndexedStack',
      );
    }
  });

  Future<void> pumpPanel(
    WidgetTester tester, {
    required WorkspaceView selected,
  }) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          ...leadTestOverrides(state: leadStateFixture()),
          activeSessionIdProvider.overrideWith(() => ValueController('s-lead')),
          visibleWorkspaceViewsProvider.overrideWithBuild(
            (_, _) => WorkspaceView.values,
          ),
        ],
        child: MaterialApp(
          theme: buildAbTheme(),
          home: Scaffold(
            body: AbCarbonScope(
              child: WorkspacePanel(
                selectedView: selected,
                onViewSelected: (_) {},
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
  }

  testWidgets('the Tasks view fills the panel under the tab strip', (
    tester,
  ) async {
    await pumpPanel(tester, selected: WorkspaceView.tasks);
    expect(find.text(kLeadDecisionsTitle), findsOneWidget);
    final strip = tester.getRect(find.byType(WorkspaceTabBar));
    final tab = tester.getRect(find.byType(LeadTasksTabView));
    expect(tab.top, strip.bottom);
    expect(tab.width, strip.width);
    expect(tab.bottom, tester.getRect(find.byType(WorkspacePanel)).bottom);
  });

  testWidgets('another view leaves the Tasks view mounted and unseen', (
    tester,
  ) async {
    await pumpPanel(tester, selected: WorkspaceView.files);
    expect(find.text(kLeadDecisionsTitle), findsNothing);
    expect(
      find.byType(LeadTasksTabView, skipOffstage: false),
      findsOneWidget,
    );
  });
}
