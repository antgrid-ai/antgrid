// The task strip: what it shows is read off the laid-out tree (text found,
// rects measured), not off constructor arguments.
import 'package:antgrid/design/ab_carbon.dart';
import 'package:antgrid/lead/lead_ui_api.dart'
    show leadDecisionsPanelProvider, leadTodosPanelProvider;
import 'package:antgrid/models/lead_state.dart';
import 'package:antgrid/widgets/lead/lead_task_strip.dart';
import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../lead/lead_fixtures.dart';

/// The chevron drawn beside [text], in the nearest row that holds both.
CarbonIcons chevronBeside(WidgetTester tester, Finder text) {
  final row = find.ancestor(of: text, matching: find.byType(Row)).first;
  return tester
      .widget<CarbonIcon>(
        find.descendant(of: row, matching: find.byType(CarbonIcon)),
      )
      .icon;
}

void main() {
  var todoTaps = 0;
  var decisionTaps = 0;

  Future<List<String>> pump(
    WidgetTester tester,
    LeadStateModel state, {
    bool phone = false,
    double width = 1800,
    bool todosOpen = false,
    bool decisionsOpen = false,
  }) async {
    tester.view.physicalSize = Size(width, 600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final opened = <String>[];
    todoTaps = 0;
    decisionTaps = 0;
    await tester.pumpWidget(
      ProviderScope(
        overrides: leadTestOverrides(state: state),
        child: MaterialApp(
          home: AbCarbonScope(
            density: phone ? CarbonDensity.touch : CarbonDensity.compact,
            child: Scaffold(
              body: Align(
                alignment: Alignment.topLeft,
                child: LeadTaskStrip(
                  state: state,
                  phone: phone,
                  onOpenTask: opened.add,
                  onOpenTodos: () => todoTaps++,
                  todosOpen: todosOpen,
                  onOpenDecisions: () => decisionTaps++,
                  decisionsOpen: decisionsOpen,
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    return opened;
  }

  // The story's tasks t1..t4 are active and t5 is done.
  LeadStateModel fourActive() => leadStateFixture();

  testWidgets('four active tasks render as chips on one row with needs-you '
      'first', (tester) async {
    final opened = await pump(tester, fourActive());

    final labels = [
      'Rate limit 1/4',
      'Dark mode 1/3',
      'git-sync 0/2',
      'Search Queued',
    ];
    final dys = [
      for (final l in labels) tester.getCenter(find.textContaining(l)).dy,
    ];
    expect(dys.toSet().length, 1, reason: 'one row');
    final dxs = [
      for (final l in labels) tester.getCenter(find.textContaining(l)).dx,
    ];
    expect(dxs, [...dxs]..sort(), reason: 'needs-you first, then by order');
    expect(find.text('1 done'), findsOneWidget);

    await tester.tap(find.textContaining('Rate limit 1/4'));
    expect(opened, ['t1']);
  });

  group('worker settings', () {
    final mode = find.byKey(const ValueKey('lead-worker-mode'));
    LeadStateModel withMode({
      List<Map<String, Object?>>? tasks,
      Map<String, Object?>? todos,
    }) => leadStateFixture(
          tasks: tasks,
          todos: todos,
          lead: {
            'sessionId': 's-lead',
            'tool': 'claude',
            'status': 'running',
            'concurrency': 3,
            'workerMode': 'auto',
          },
        );

    testWidgets('close the chip row on desktop', (tester) async {
      await pump(tester, withMode());
      expect(mode, findsOneWidget);
      final chip = find.textContaining('Rate limit 1/4');
      expect(
        tester.getCenter(mode).dy,
        moreOrLessEquals(tester.getCenter(chip).dy, epsilon: 1),
      );
      expect(
        tester.getTopLeft(mode).dx,
        greaterThan(tester.getTopRight(find.text('1 done')).dx),
      );
    });

    testWidgets('leave the chips room: a narrow strip collapses, not overflows', (
      tester,
    ) async {
      await pump(tester, withMode(), width: 700);
      expect(tester.takeException(), isNull);
      expect(mode, findsOneWidget);
    });

    testWidgets('on the phone they are in the opened list', (tester) async {
      await pump(tester, withMode(), phone: true, width: 390);
      expect(mode, findsNothing);
      await tester.tap(find.text('5 tasks · 1 needs you'));
      await tester.pump();
      expect(mode, findsOneWidget);
    });

    testWidgets('stay off the strip while every task is a draft', (
      tester,
    ) async {
      await pump(
        tester,
        withMode(
          tasks: [leadDraftJson()],
          todos: leadTodosJson(items: [leadTodoItemJson('i1')]),
        ),
      );
      expect(find.textContaining('up next'), findsOneWidget);
      expect(mode, findsNothing);
    });
  });

  testWidgets('five active tasks collapse', (tester) async {
    final tasks = [
      ...leadStoryTasks(),
      leadTaskJson('t6', title: 'Extra', short: 'Extra', order: 6),
    ];
    await pump(tester, leadStateFixture(tasks: tasks));

    expect(find.text('6 tasks · 1 needs you'), findsOneWidget);
    expect(find.textContaining('Dark mode 1/3'), findsNothing);

    expect(
      chevronBeside(tester, find.text('6 tasks · 1 needs you')),
      CarbonIcons.chevronRight,
    );
    await tester.tap(find.text('6 tasks · 1 needs you'));
    await tester.pump();
    expect(
      chevronBeside(tester, find.text('6 tasks · 1 needs you')),
      CarbonIcons.chevronDown,
    );
    expect(find.text('Dark mode tokens'), findsOneWidget);
    expect(find.text('1 of 3'), findsOneWidget);
  });

  testWidgets('narrow width collapses before five', (tester) async {
    final tasks = [
      leadTaskJson('a', title: 'Alpha', short: 'Alpha task', order: 1),
      leadTaskJson('b', title: 'Beta', short: 'Beta task', order: 2),
      leadTaskJson('c', title: 'Gamma', short: 'Gamma task', order: 3),
    ];
    await pump(tester, leadStateFixture(tasks: tasks), width: 360);

    expect(find.text('3 tasks'), findsOneWidget);
    expect(find.textContaining('Alpha task'), findsNothing);
  });

  testWidgets('done tasks fold behind n done', (tester) async {
    await pump(tester, fourActive());

    expect(find.textContaining('Review PR #371'), findsNothing);
    expect(
      chevronBeside(tester, find.text('1 done')),
      CarbonIcons.chevronRight,
    );
    await tester.tap(find.text('1 done'));
    await tester.pump();

    expect(chevronBeside(tester, find.text('1 done')), CarbonIcons.chevronDown);
    final row = find.text('Review PR #371 · Done 11:02 · 5 risks listed');
    expect(row, findsOneWidget);
    expect(chevronBeside(tester, row), CarbonIcons.chevronRight);
  });

  testWidgets('phone strip is collapsed with a down chevron and 44pt rows', (
    tester,
  ) async {
    await pump(tester, fourActive(), phone: true, width: 390);

    const header = '5 tasks · 1 needs you';
    expect(find.text(header), findsOneWidget);
    expect(
      tester.getSize(find.byType(CarbonLink)).height,
      greaterThanOrEqualTo(44),
    );

    expect(chevronBeside(tester, find.text(header)), CarbonIcons.chevronDown);
    await tester.tap(find.text(header));
    await tester.pump();
    expect(chevronBeside(tester, find.text(header)), CarbonIcons.chevronUp);

    final rows = find.byType(CarbonInteraction);
    // The header link is the first interaction; the five task rows follow.
    expect(rows, findsNWidgets(6));
    for (var i = 1; i < 6; i++) {
      expect(tester.getSize(rows.at(i)).height, greaterThanOrEqualTo(44));
    }
    final doneY = tester.getTopLeft(find.text('Review PR #371')).dy;
    final lastActiveY = tester.getTopLeft(find.text('Search debounce')).dy;
    expect(doneY, greaterThan(lastActiveY), reason: 'finished tasks last');
  });

  LeadStateModel withUpNext(int n, {bool keepGoing = false}) => leadStateFixture(
    todos: leadTodosJson(
      keepGoing: keepGoing,
      items: [
        for (var i = 1; i <= n; i++)
          leadTodoItemJson('b$i', title: 'Item $i', position: i),
      ],
    ),
  );

  testWidgets('the up next pill opens the to-do list and shows its state', (
    tester,
  ) async {
    await pump(tester, withUpNext(6));

    expect(find.text('6 up next'), findsOneWidget);
    await tester.tap(find.text('6 up next'));
    expect(todoTaps, 1);

    expect(
      chevronBeside(tester, find.text('6 up next')),
      CarbonIcons.chevronRight,
    );

    await pump(tester, withUpNext(6), todosOpen: true);
    expect(
      chevronBeside(tester, find.text('6 up next')),
      CarbonIcons.chevronDown,
    );
  });

  testWidgets('the pill is hidden when nothing is queued', (tester) async {
    await pump(tester, fourActive());

    expect(find.textContaining('up next'), findsNothing);
  });

  testWidgets('the phone counts the queue in its header and lists a row for '
      'it', (tester) async {
    final tasks = [leadTaskJson('t1', title: 'Only one', short: 'Only', order: 1)];
    final state = leadStateFixture(
      tasks: tasks,
      todos: leadTodosJson(
        items: [
          for (var i = 1; i <= 6; i++)
            leadTodoItemJson('b$i', title: 'Item $i', position: i),
        ],
      ),
    );
    await pump(tester, state, phone: true, width: 390);

    expect(find.text('1 task · 6 up next'), findsOneWidget);
    await tester.tap(find.text('1 task · 6 up next'));
    await tester.pump();

    await tester.tap(find.text('6 up next'));
    expect(todoTaps, 1);
  });

  testWidgets('pressing the pill while the to-do list shows closes it', (
    tester,
  ) async {
    await pump(tester, withUpNext(6), todosOpen: true);
    final container = ProviderScope.containerOf(
      tester.element(find.byType(LeadTaskStrip)),
    );
    container.read(leadTodosPanelProvider.notifier).set('s-lead');

    await tester.tap(find.text('6 up next'));
    await tester.pump();

    expect(container.read(leadTodosPanelProvider), isNull);
    expect(todoTaps, 0);
  });

  testWidgets('a to-do list with no tasks yet still offers the way in', (
    tester,
  ) async {
    final state = leadStateFixture(
      tasks: const [],
      todos: leadTodosJson(
        items: [leadTodoItemJson('b1', title: 'Item 1', position: 1)],
      ),
    );

    await pump(tester, state);
    await tester.tap(find.text('1 up next'));
    expect(todoTaps, 1);

    await pump(tester, state, phone: true, width: 390);
    expect(find.textContaining('task'), findsNothing);
    await tester.tap(find.text('1 up next'));
    expect(todoTaps, 1);
    expect(
      tester.getSize(find.ancestor(
        of: find.text('1 up next'),
        matching: find.byType(CarbonInteraction),
      )).height,
      greaterThanOrEqualTo(44),
    );
  });

  testWidgets('the phone list reaches the to-do list when only a suggestion waits', (
    tester,
  ) async {
    final state = leadStateFixture(
      tasks: [leadTaskJson('t1', title: 'Only one', short: 'Only', order: 1)],
      todos: leadTodosJson(
        items: [
          leadTodoItemJson(
            's1',
            title: 'A test',
            suggested: true,
            source: 'lead',
          ),
        ],
      ),
    );
    await pump(tester, state, phone: true, width: 390);

    await tester.tap(find.text('1 task'));
    await tester.pump();
    await tester.tap(find.text('0 up next'));
    expect(todoTaps, 1);
  });

  LeadStateModel withDecisions({
    List<Map<String, Object?>>? tasks,
    List<Map<String, Object?>>? decisions,
  }) => leadStateFixture(
    tasks: tasks,
    decisions:
        decisions ??
        [
          leadDecisionJson('d1', text: 'Use spaces', scope: 'project', taskId: null),
          leadDecisionJson('d2', text: 'Keep the toast', taskId: null),
          // A task's own decision stays in its task panel and is not counted.
          leadDecisionJson('d3', text: 'Own decision'),
        ],
  );

  testWidgets('the decisions pill opens the panel and shows its state', (
    tester,
  ) async {
    await pump(tester, withDecisions());

    expect(find.text('Decisions · 2'), findsOneWidget);
    await tester.tap(find.text('Decisions · 2'));
    expect(decisionTaps, 1);
    expect(todoTaps, 0);

    expect(
      chevronBeside(tester, find.text('Decisions · 2')),
      CarbonIcons.chevronRight,
    );

    await pump(tester, withDecisions(), decisionsOpen: true);
    expect(
      chevronBeside(tester, find.text('Decisions · 2')),
      CarbonIcons.chevronDown,
    );
  });

  testWidgets('pressing the decisions pill while the panel shows closes it', (
    tester,
  ) async {
    await pump(tester, withDecisions(), decisionsOpen: true);
    final container = ProviderScope.containerOf(
      tester.element(find.byType(LeadTaskStrip)),
    );
    container.read(leadDecisionsPanelProvider.notifier).set('s-lead');

    await tester.tap(find.text('Decisions · 2'));
    await tester.pump();

    expect(container.read(leadDecisionsPanelProvider), isNull);
    expect(decisionTaps, 0);
  });

  testWidgets('no decisions, no decisions entry', (tester) async {
    await pump(tester, withDecisions(decisions: [leadDecisionJson('d3')]));
    expect(find.textContaining('Decisions'), findsNothing);
  });

  testWidgets('ended decisions alone still offer the way in, uncounted', (
    tester,
  ) async {
    await pump(
      tester,
      withDecisions(
        decisions: [
          leadDecisionJson(
            'd1',
            scope: 'project',
            taskId: null,
            state: 'undone',
            endedAt: leadAt(10, 40),
          ),
        ],
      ),
    );
    expect(find.text('Decisions'), findsOneWidget);
  });

  testWidgets('the phone lists the decisions row under the tasks', (
    tester,
  ) async {
    await pump(tester, withDecisions(), phone: true, width: 390);

    await tester.tap(find.text('5 tasks · 1 needs you'));
    await tester.pump();
    final row = find.text('Decisions · 2');
    final lastTask = tester.getTopLeft(find.text('Review PR #371')).dy;
    expect(tester.getTopLeft(row).dy, greaterThan(lastTask));
    expect(
      tester
          .getSize(
            find.ancestor(of: row, matching: find.byType(CarbonInteraction)),
          )
          .height,
      greaterThanOrEqualTo(44),
    );
    await tester.ensureVisible(row);
    await tester.pump();
    await tester.tap(row);
    expect(decisionTaps, 1);
  });

  testWidgets('decisions with no tasks or to-dos still show the strip', (
    tester,
  ) async {
    final state = withDecisions(tasks: const []);

    await pump(tester, state);
    await tester.tap(find.text('Decisions · 2'));
    expect(decisionTaps, 1);

    await pump(tester, state, phone: true, width: 390);
    expect(find.textContaining('up next'), findsNothing);
    await tester.tap(find.text('Decisions · 2'));
    expect(decisionTaps, 1);
  });
}
