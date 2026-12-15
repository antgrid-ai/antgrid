// The task strip: what it shows is read off the laid-out tree (text found,
// rects measured), not off constructor arguments.
import 'package:antgrid/design/ab_carbon.dart';
import 'package:antgrid/lead/lead_ui_api.dart' show leadBacklogPanelProvider;
import 'package:antgrid/models/lead_state.dart';
import 'package:antgrid/widgets/lead/lead_task_strip.dart';
import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../lead/lead_fixtures.dart';

void main() {
  var backlogTaps = 0;

  Future<List<String>> pump(
    WidgetTester tester,
    LeadStateModel state, {
    bool phone = false,
    double width = 1800,
    bool backlogOpen = false,
  }) async {
    tester.view.physicalSize = Size(width, 600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    final opened = <String>[];
    backlogTaps = 0;
    await tester.pumpWidget(
      ProviderScope(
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
                  onOpenBacklog: () => backlogTaps++,
                  backlogOpen: backlogOpen,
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
    expect(find.text('1 done ▸'), findsOneWidget);

    await tester.tap(find.textContaining('Rate limit 1/4'));
    expect(opened, ['t1']);
  });

  testWidgets('five active tasks collapse', (tester) async {
    final tasks = [
      ...leadStoryTasks(),
      leadTaskJson('t6', title: 'Extra', short: 'Extra', order: 6),
    ];
    await pump(tester, leadStateFixture(tasks: tasks));

    expect(find.text('6 tasks · 1 needs you ▸'), findsOneWidget);
    expect(find.textContaining('Dark mode 1/3'), findsNothing);

    await tester.tap(find.text('6 tasks · 1 needs you ▸'));
    await tester.pump();
    expect(find.text('6 tasks · 1 needs you ▾'), findsOneWidget);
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

    expect(find.text('3 tasks ▸'), findsOneWidget);
    expect(find.textContaining('Alpha task'), findsNothing);
  });

  testWidgets('done tasks fold behind n done', (tester) async {
    await pump(tester, fourActive());

    expect(find.textContaining('Review PR #371'), findsNothing);
    await tester.tap(find.text('1 done ▸'));
    await tester.pump();

    expect(find.text('1 done ▾'), findsOneWidget);
    expect(
      find.text('Review PR #371 · Done 11:02 · 5 risks listed ▸'),
      findsOneWidget,
    );
  });

  testWidgets('phone strip is collapsed with an up arrow and 44pt rows', (
    tester,
  ) async {
    await pump(tester, fourActive(), phone: true, width: 390);

    const header = '5 tasks · 1 needs you ▾';
    expect(find.text(header), findsOneWidget);
    expect(
      tester.getSize(find.byType(CarbonLink)).height,
      greaterThanOrEqualTo(44),
    );

    await tester.tap(find.text(header));
    await tester.pump();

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
    backlog: leadBacklogJson(
      keepGoing: keepGoing,
      items: [
        for (var i = 1; i <= n; i++)
          leadBacklogItemJson('b$i', title: 'Item $i', position: i),
      ],
    ),
  );

  testWidgets('the up next pill opens the backlog and shows its state', (
    tester,
  ) async {
    await pump(tester, withUpNext(6));

    expect(find.text('6 up next ▸'), findsOneWidget);
    await tester.tap(find.text('6 up next ▸'));
    expect(backlogTaps, 1);

    await pump(tester, withUpNext(6), backlogOpen: true);
    expect(find.text('6 up next ▾'), findsOneWidget);
    expect(find.text('6 up next ▸'), findsNothing);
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
      backlog: leadBacklogJson(
        items: [
          for (var i = 1; i <= 6; i++)
            leadBacklogItemJson('b$i', title: 'Item $i', position: i),
        ],
      ),
    );
    await pump(tester, state, phone: true, width: 390);

    expect(find.text('1 task · 6 up next ▾'), findsOneWidget);
    await tester.tap(find.text('1 task · 6 up next ▾'));
    await tester.pump();

    await tester.tap(find.text('6 up next ▸'));
    expect(backlogTaps, 1);
  });

  testWidgets('pressing the pill while the backlog shows closes it', (
    tester,
  ) async {
    await pump(tester, withUpNext(6), backlogOpen: true);
    final container = ProviderScope.containerOf(
      tester.element(find.byType(LeadTaskStrip)),
    );
    container.read(leadBacklogPanelProvider.notifier).set('s-lead');

    await tester.tap(find.text('6 up next ▾'));
    await tester.pump();

    expect(container.read(leadBacklogPanelProvider), isNull);
    expect(backlogTaps, 0);
  });

  testWidgets('a backlog with no tasks yet still offers the way in', (
    tester,
  ) async {
    final state = leadStateFixture(
      tasks: const [],
      backlog: leadBacklogJson(
        items: [leadBacklogItemJson('b1', title: 'Item 1', position: 1)],
      ),
    );

    await pump(tester, state);
    await tester.tap(find.text('1 up next ▸'));
    expect(backlogTaps, 1);

    await pump(tester, state, phone: true, width: 390);
    expect(find.textContaining('task'), findsNothing);
    await tester.tap(find.text('1 up next ▸'));
    expect(backlogTaps, 1);
    expect(
      tester.getSize(find.ancestor(
        of: find.text('1 up next ▸'),
        matching: find.byType(CarbonInteraction),
      )).height,
      greaterThanOrEqualTo(44),
    );
  });

  testWidgets('the phone list reaches the backlog when only a suggestion waits', (
    tester,
  ) async {
    final state = leadStateFixture(
      tasks: [leadTaskJson('t1', title: 'Only one', short: 'Only', order: 1)],
      backlog: leadBacklogJson(
        items: [
          leadBacklogItemJson(
            's1',
            title: 'A test',
            suggested: true,
            source: 'lead',
          ),
        ],
      ),
    );
    await pump(tester, state, phone: true, width: 390);

    await tester.tap(find.text('1 task ▾'));
    await tester.pump();
    await tester.tap(find.text('0 up next ▸'));
    expect(backlogTaps, 1);
  });
}
