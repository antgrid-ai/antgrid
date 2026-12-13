// Pins `WorkspacePanel`'s `IndexedStack` children against `WorkspaceView`'s
// ordinals — nothing else in the suite mounts this widget's body, so nothing
// else would catch a tab whose enum member has no matching child (or the
// reverse).
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:antgrid/design/ab_carbon.dart';
import 'package:antgrid/design/ab_theme.dart';
import 'package:antgrid/lead/lead_open_task.dart';
import 'package:antgrid/models/workspace_view.dart';
import 'package:antgrid/widgets/lead/lead_task_panel.dart';
import 'package:antgrid/widgets/lead/lead_workspace_cover.dart';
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
    required bool leadPanel,
  }) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          ...leadTestOverrides(state: leadStateFixture()),
          leadTaskPanelShownProvider.overrideWithValue(
            leadPanel ? (sessionId: 's-lead', taskId: 't1') : null,
          ),
        ],
        child: MaterialApp(
          theme: buildAbTheme(),
          home: Scaffold(
            body: AbCarbonScope(
              child: WorkspacePanel(
                selectedView: WorkspaceView.files,
                onViewSelected: (_) {},
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
  }

  testWidgets('lead task panel covers the tabs and keeps them mounted', (
    tester,
  ) async {
    await pumpPanel(tester, leadPanel: true);
    expect(find.byType(WorkspaceTabBar), findsNothing);
    expect(find.byType(WorkspaceTabBar, skipOffstage: false), findsOneWidget);
    expect(find.byType(IndexedStack), findsNothing);
    expect(find.byType(IndexedStack, skipOffstage: false), findsOneWidget);
    expect(
      tester.getRect(find.byType(LeadTaskPanel)),
      tester.getRect(find.byType(LeadWorkspaceCover)),
    );
  });

  testWidgets('covered tabs are out of the focus order', (tester) async {
    await pumpPanel(tester, leadPanel: true);
    final covered = tester.element(
      find.byType(WorkspaceTabBar, skipOffstage: false),
    );
    final excluded = covered
        .findAncestorWidgetOfExactType<ExcludeFocus>()
        ?.excluding;
    expect(excluded, isTrue);
  });

  testWidgets('without a lead task panel the panel is unchanged', (
    tester,
  ) async {
    await pumpPanel(tester, leadPanel: false);
    expect(find.byType(LeadTaskPanel), findsNothing);
    expect(find.byType(WorkspaceTabBar), findsOneWidget);
    expect(find.byType(IndexedStack), findsOneWidget);
    expect(
      tester.getTopLeft(find.byType(WorkspaceTabBar)),
      tester.getTopLeft(find.byType(LeadWorkspaceCover)),
    );
  });
}
