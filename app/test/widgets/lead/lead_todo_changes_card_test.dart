// The to-do list changes card: tags and reasons are read off the tree, buttons by
// the requests they send.
import 'package:antgrid/design/ab_carbon.dart';
import 'package:antgrid/design/ab_theme.dart';
import 'package:antgrid/lead/lead_tasks_tab.dart';
import 'package:antgrid/models/lead_tasks_view.dart';
import 'package:antgrid/models/workspace_view.dart';
import 'package:antgrid/providers/visible_surface.dart';
import 'package:antgrid/services/lead_service.dart' show LeadActionKind;
import 'package:antgrid/widgets/lead/lead_todo_changes_card.dart';
import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../lead/lead_fixtures.dart';

Map<String, Object?> _change(
  String kind,
  String taskId,
  String title, {
  String? why,
}) => {
  'kind': kind,
  'title': title,
  'why': ?why,
  'actor': 'bridge',
  'taskId': taskId,
};

class _Rig {
  _Rig(this.sent, this.container);
  final List<Map<String, Object?>> sent;
  final ProviderContainer container;
}

Future<_Rig> _pump(
  WidgetTester tester, {
  String nextUp = 'offered',
  bool finished = true,
  bool keepGoing = false,
  bool phone = false,
  bool stillNeedsOk = true,
  List<Map<String, Object?>>? changes,
}) async {
  tester.view.physicalSize = phone ? const Size(390, 1600) : const Size(1000, 1400);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final sent = <Map<String, Object?>>[];
  final set = leadChangeSetJson(
    'cs1',
    finishedTaskId: finished ? 't5' : null,
    nextUpTaskId: 'b1',
    nextUp: nextUp,
    changes:
        changes ??
        [
          _change('ready', 'b1', 'Settings search', why: 'Dark mode landed'),
          _change('moved', 'b3', 'Toast overlap', why: 'It no longer waits'),
          _change('scope_proposed', 'b2', 'Export logs', why: 'adds a command'),
          _change('suggested', 's1', 'Add a theme test', why: 'Nothing covers it'),
          _change('started', 'b4', 'Release notes'),
        ],
  );
  final state = leadStateFixture(
    todos: leadTodosJson(
      keepGoing: keepGoing,
      items: [
        leadTodoItemJson(
          'b1',
          title: 'Settings search',
          position: 1,
          afterTaskIds: const ['t5'],
          confirmedAt: leadAt(9, 12),
        ),
        leadTodoItemJson('b3', title: 'Toast overlap', position: 2),
        leadTodoItemJson(
          'b2',
          title: 'Export logs',
          position: 3,
          needsOkReason: stillNeedsOk ? 'adds a command' : null,
        ),
        leadTodoItemJson(
          's1',
          title: 'Add a theme test',
          suggested: true,
          source: 'lead',
        ),
      ],
      changeSets: [set],
    ),
  );
  await tester.pumpWidget(
    ProviderScope(
      overrides: leadTestOverrides(state: state, sentLog: sent),
      child: MaterialApp(
        theme: buildAbTheme(),
        home: Scaffold(
          body: AbCarbonScope(
            density: phone ? CarbonDensity.touch : CarbonDensity.compact,
            child: SingleChildScrollView(
              child: Align(
                alignment: Alignment.topLeft,
                child: SizedBox(
                  width: phone ? 360 : 700,
                  child: LeadTodosChangesCard(
                    changeSet: state.todos.changeSets.single,
                    state: state,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pump();
  return _Rig(
    sent,
    ProviderScope.containerOf(tester.element(find.byType(LeadTodosChangesCard))),
  );
}

void main() {
  testWidgets('each change has its tag, title and reason', (tester) async {
    await _pump(tester);

    expect(find.text('To-do changes · 5'), findsOneWidget);
    expect(
      find.text('What finishing Review PR #371 changed, and why.'),
      findsOneWidget,
    );
    expect(find.text('Ready'), findsOneWidget);
    expect(find.text('Dark mode landed'), findsOneWidget);
    expect(find.text('Moved up'), findsOneWidget);
    expect(find.text('Toast overlap · now #2'), findsOneWidget);
    expect(find.text('It no longer waits'), findsOneWidget);
    expect(find.text('Needs your OK'), findsOneWidget);
    expect(
      find.widgetWithText(Row, 'Needs your OK').evaluate().isNotEmpty,
      isTrue,
    );
    expect(
      find.byWidgetPredicate(
        (w) =>
            w is CarbonStatusIcon && w.kind == CarbonStatusKind.warning,
      ),
      findsOneWidget,
    );
    expect(find.byType(CarbonTag).evaluate().where((e) =>
        (e.widget as CarbonTag).label == 'Needs your OK'), isEmpty);
    expect(find.text('adds a command'), findsOneWidget);
    expect(find.text('Orchestrator suggests'), findsOneWidget);
    expect(find.text('Nothing covers it'), findsOneWidget);
    expect(find.text('Started'), findsOneWidget);
  });

  testWidgets('a suggestion can be added or dismissed and a proposal reviewed', (
    tester,
  ) async {
    final rig = await _pump(tester);

    await tester.tap(find.text('Add'));
    await tester.pump();
    expect(rig.sent.last, {
      'kind': LeadActionKind.suggestionAdd,
      'taskId': 's1',
    });
    await tester.tap(find.text('Dismiss'));
    await tester.pump();
    expect(rig.sent.last, {
      'kind': LeadActionKind.suggestionDismiss,
      'taskId': 's1',
    });

    await tester.tap(find.text('Review'));
    await tester.pump();
    final tab = rig.container.read(leadTasksTabProvider('s-lead'));
    expect(tab.side, LeadTasksSide.tasks);
    expect(tab.jumpTo, LeadTaskGroup.upNext);
    expect(tab.taskId, isNull);
    expect(
      rig.container.read(pendingWorkspaceViewProvider)?.value,
      WorkspaceView.tasks,
    );
  });

  testWidgets('a proposal the owner already answered offers no Review', (
    tester,
  ) async {
    await _pump(tester, stillNeedsOk: false);

    expect(find.text('Needs your OK'), findsOneWidget);
    expect(find.text('Review'), findsNothing);
  });

  testWidgets('next up offers the item with its reason and three ways out', (
    tester,
  ) async {
    final rig = await _pump(tester);

    expect(find.text('Next up'), findsOneWidget);
    expect(
      find.text(
        'Ready now: Review PR #371 was the only thing it waited on. You confirmed it at 09:12.',
      ),
      findsOneWidget,
    );

    await tester.tap(find.text('Start task'));
    await tester.pump();
    expect(rig.sent.last, {'kind': LeadActionKind.startTask, 'taskId': 'b1'});

    await tester.tap(find.text('Not now'));
    await tester.pump();
    expect(rig.sent.last, {
      'kind': LeadActionKind.nextUpNotNow,
      'changeSetId': 'cs1',
    });

    expect(find.text("Don't ask each time?"), findsOneWidget);
    final keepGoing = tester.widget<CarbonLink>(
      find.byWidgetPredicate((w) => w is CarbonLink && w.label == 'Turn on keep going'),
    );
    expect(keepGoing.icon, isNull);
    await tester.tap(find.text('Turn on keep going'));
    await tester.pump();
    expect(rig.sent.last, {'kind': LeadActionKind.setKeepGoing, 'on': true});
  });

  testWidgets('with keep going on there is no offer to turn it on', (
    tester,
  ) async {
    await _pump(tester, keepGoing: true);

    expect(find.text('Next up'), findsOneWidget);
    expect(find.text('Turn on keep going'), findsNothing);
  });

  testWidgets('a started next item shows no buttons', (tester) async {
    await _pump(tester, nextUp: 'started');

    expect(find.text('Started Settings search'), findsOneWidget);
    expect(find.text('Next up'), findsNothing);
    expect(find.text('Not now'), findsNothing);
    expect(find.widgetWithText(CarbonButton, 'Start task'), findsNothing);
  });

  testWidgets('no sub line without a finished task', (tester) async {
    await _pump(tester, finished: false);

    expect(find.textContaining('What finishing'), findsNothing);
    expect(find.text('To-do changes · 5'), findsOneWidget);
  });

  testWidgets('phone: the buttons are full width and at least 44pt', (
    tester,
  ) async {
    await _pump(tester, phone: true);

    for (final label in ['Start task', 'Not now']) {
      final size = tester.getSize(find.widgetWithText(CarbonButton, label));
      expect(size.height, greaterThanOrEqualTo(44), reason: label);
      expect(size.width, greaterThan(300), reason: label);
    }
    for (final l in find.byType(CarbonLink).evaluate()) {
      expect(
        tester.getSize(find.byWidget(l.widget)).height,
        greaterThanOrEqualTo(44),
      );
    }
  });
}
