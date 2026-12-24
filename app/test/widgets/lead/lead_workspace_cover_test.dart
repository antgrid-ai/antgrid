import 'package:antgrid/design/ab_carbon.dart';
import 'package:antgrid/design/ab_theme.dart';
import 'package:antgrid/lead/lead_open_task.dart';
import 'package:antgrid/lead/lead_strings.dart';
import 'package:antgrid/lead/lead_ui_api.dart';
import 'package:antgrid/models/lead_state.dart';
import 'package:antgrid/widgets/lead/lead_task_panel.dart';
import 'package:antgrid/widgets/lead/lead_tasks_panel.dart';
import 'package:antgrid/widgets/lead/lead_workspace_cover.dart';
import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../lead/lead_fixtures.dart';

Finder _button(String label) => find.byWidgetPredicate(
  (w) => w is CarbonButton && w.semanticLabel == label,
);

Future<ProviderContainer> _pump(WidgetTester tester) async {
  tester.view.physicalSize = const Size(1280, 800);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        ...leadTestOverrides(
          state: leadStateFixture(workers: [leadWorkerJson()]),
          details: {
            't1': LeadTaskDetailModel.fromJson(
              Map<String, dynamic>.from(leadDetailJson()),
            ),
          },
        ),
        // The shown-target providers also need the chat on screen, which is
        // not what these tests are about.
        leadTaskPanelShownProvider.overrideWith(
          (ref) => ref.watch(leadPanelTaskProvider),
        ),
        leadTodosPanelShownProvider.overrideWith(
          (ref) => ref.watch(leadTodosPanelProvider),
        ),
        leadTasksPanelShownProvider.overrideWith(
          (ref) => ref.watch(leadTasksPanelProvider),
        ),
      ],
      child: MaterialApp(
        theme: buildAbTheme(),
        home: Scaffold(
          body: AbCarbonScope(
            child: LeadWorkspaceCover(child: const SizedBox.expand()),
          ),
        ),
      ),
    ),
  );
  await tester.pump();
  return ProviderScope.containerOf(
    tester.element(find.byType(LeadWorkspaceCover)),
  );
}

void main() {
  const task = (sessionId: 's-lead', taskId: 't1');
  const list = (sessionId: 's-lead', tab: LeadTasksTab.tasks);

  testWidgets('a task opened over the Tasks list steps back to it', (
    tester,
  ) async {
    final container = await _pump(tester);
    container.read(leadTasksPanelProvider.notifier).set(list);
    container.read(leadPanelTaskProvider.notifier).set(task);
    await tester.pump();
    expect(find.byType(LeadTaskPanel), findsOneWidget);

    await tester.tap(_button(kLeadBackToTasks));
    await tester.pumpAndSettle();
    expect(find.byType(LeadTaskPanel), findsNothing);
    expect(find.byType(LeadTasksPanel), findsOneWidget);
    expect(container.read(leadTasksPanelProvider), list);
  });

  testWidgets('closing a task opened over the list closes both', (
    tester,
  ) async {
    final container = await _pump(tester);
    container.read(leadTasksPanelProvider.notifier).set(list);
    container.read(leadPanelTaskProvider.notifier).set(task);
    await tester.pump();

    await tester.tap(_button(kLeadClosePanelAria));
    await tester.pumpAndSettle();
    expect(container.read(leadPanelSlotProvider), isNull);
  });

  testWidgets('going straight to another task carries over no unsent text or '
      'open rename', (tester) async {
    final container = await _pump(tester);
    final panel = container.read(leadPanelTaskProvider.notifier);
    void open(String id) {
      // As openLeadTask does it: no frame between the two.
      panel.set(null);
      panel.set((sessionId: 's-lead', taskId: id));
    }

    open('t1');
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(EditableText), 'open a pull request');
    open('t2');
    await tester.pumpAndSettle();
    expect(tester.widget<LeadTaskPanel>(find.byType(LeadTaskPanel)).taskId, 't2');
    expect(find.text('open a pull request'), findsNothing);
    expect(
      FocusManager.instance.primaryFocus?.debugLabel,
      'lead task panel',
      reason: 'the new panel holds the keyboard focus',
    );

    await tester.tap(find.bySemanticsLabel(RegExp('^Task menu')));
    await tester.pumpAndSettle();
    await tester.tap(find.text(kLeadRename));
    await tester.pumpAndSettle();
    expect(find.byType(EditableText), findsNWidgets(2));
    open('t1');
    await tester.pumpAndSettle();
    expect(find.byType(EditableText), findsOneWidget);
  });

  testWidgets('a task opened on its own has no way back to a list', (
    tester,
  ) async {
    final container = await _pump(tester);
    container.read(leadPanelTaskProvider.notifier).set(task);
    await tester.pump();
    expect(find.byType(LeadTaskPanel), findsOneWidget);
    expect(_button(kLeadBackToTasks), findsNothing);
  });
}
