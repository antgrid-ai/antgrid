// The to-do rows of the Tasks list: what they show is read off the laid-out tree, and every
// control is checked by the request it sends.
import 'package:antgrid/design/ab_carbon.dart';
import 'package:antgrid/design/ab_theme.dart';
import 'package:antgrid/models/lead_state.dart';
import 'package:antgrid/services/lead_service.dart' show LeadActionKind;
import 'package:antgrid/widgets/lead/lead_tasks_body.dart';
import 'package:antgrid/widgets/lead/lead_todo_rows.dart';
import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../helpers/icon_beside.dart';
import '../../lead/lead_fixtures.dart';

LeadTaskDetailModel _detail(String id, {Map<String, Object?>? todos}) {
  final json = {...leadDraftJson(id: id, title: 'Export logs'), 'todos': ?todos};
  return LeadTaskDetailModel.fromJson(Map<String, dynamic>.from(json))!;
}

Map<String, Object?> _items() => leadTodosJson(
  keepGoing: true,
  items: [
    leadTodoItemJson(
      'b1',
      title: 'Settings search',
      position: 1,
      confirmedAt: leadAt(9, 12),
      ready: false,
      waitsOn: 'Dark mode tokens',
    ),
    leadTodoItemJson(
      'b2',
      title: 'Export logs',
      position: 2,
      source: 'agent',
      confirmedAt: leadAt(9, 12),
      needsOkReason: 'adds a command',
      ready: false,
    ),
    leadTodoItemJson(
      'b3',
      title: 'Toast overlap on phone',
      position: 3,
      confirmedAt: leadAt(9, 12),
    ),
    leadTodoItemJson(
      'b4',
      title: 'Release notes page',
      position: 4,
      ready: false,
    ),
    leadTodoItemJson(
      's1',
      title: 'Add a test for the theme switch',
      suggested: true,
      source: 'lead',
      why: 'No test covers the toggle.',
    ),
  ],
  plans: [
    {
      ...leadPlanHeaderJson(
        'p1',
        status: 'confirmed',
        sourceLabel: 'TODO.md',
        itemTitles: const ['a', 'b'],
      ),
      'sourceKind': 'file',
    },
  ],
  dropped: [
    {'id': 'x1', 'title': 'Old sidebar tweaks', 'at': leadAt(10, 7), 'by': 'user'},
  ],
  leftOut: [
    {'id': 'l1', 'text': 'redo the logo?', 'why': 'too open to plan', 'at': 1},
  ],
);

Future<List<Map<String, Object?>>> _pump(
  WidgetTester tester, {
  bool phone = false,
  Map<String, Object?>? todos,
  List<Map<String, Object?>>? decisions,
  Map<String, LeadTaskDetailModel?>? details,
}) async {
  tester.view.physicalSize = phone ? const Size(390, 1800) : const Size(1000, 1800);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final sent = <Map<String, Object?>>[];
  final state = leadStateFixture(
    tasks: const [],
    todos: todos ?? _items(),
    decisions: decisions,
  );
  await tester.pumpWidget(
    ProviderScope(
      overrides: leadTestOverrides(state: state, sentLog: sent, details: details),
      child: MaterialApp(
        theme: buildAbTheme(),
        home: AbCarbonScope(
          density: phone ? CarbonDensity.touch : CarbonDensity.compact,
          child: Scaffold(
            body: SingleChildScrollView(
              child: LeadTasksBody(state: state, sessionId: 's-lead'),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pump();
  return sent;
}

Future<void> _tap(WidgetTester tester, Finder f) async {
  await tester.ensureVisible(f);
  await tester.pump();
  await tester.tap(f);
  await tester.pump();
}

void main() {
  testWidgets('shows every to-do group under its heading', (tester) async {
    await _pump(tester);

    expect(find.text('From TODO.md, imported 10:20'), findsOneWidget);
    expect(find.text('Keep going'), findsOneWidget);
    expect(
      find.text('Start confirmed items in order. Stops when something needs you.'),
      findsOneWidget,
    );
    expect(find.text('Up next · 4'), findsOneWidget);
    expect(find.text('Settings search'), findsOneWidget);
    expect(find.text('After Dark mode tokens'), findsOneWidget);
    expect(find.text('You'), findsNothing);
    expect(find.text('You · TODO.md'), findsNothing);
    expect(find.text('Agent found'), findsNothing, reason: 'needs OK wins');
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
    expect(find.text('Suggested · 1'), findsOneWidget);
    expect(find.text('Add a test for the theme switch'), findsOneWidget);
    expect(find.text('Dropped · 2'), findsOneWidget);
  });

  testWidgets('Up next reads source line, Keep going, then the rows', (
    tester,
  ) async {
    await _pump(tester);

    double top(String text) => tester.getTopLeft(find.text(text)).dy;
    expect(top('Up next · 4'), lessThan(top('From TODO.md, imported 10:20')));
    expect(top('From TODO.md, imported 10:20'), lessThan(top('Keep going')));
    expect(top('Keep going'), lessThan(top('Settings search')));
    expect(top('Release notes page'), lessThan(top('Suggested · 1')));
  });

  testWidgets('a folded group keeps the review that was open in it', (
    tester,
  ) async {
    await _pump(tester, details: {'b4': _detail('b4')});

    await _tap(tester, find.text('Review').at(1));
    expect(find.byType(LeadTodosReview), findsOneWidget);

    await _tap(tester, find.text('Up next · 4'));
    expect(find.byType(LeadTodosReview), findsNothing);
    expect(find.text('Settings search'), findsNothing);

    await _tap(tester, find.text('Up next · 4'));
    expect(find.byType(LeadTodosReview), findsOneWidget);
  });

  testWidgets('buttons and toggles send their requests', (tester) async {
    final sent = await _pump(tester);

    await _tap(tester, find.text('Start'));
    expect(sent.last, {'kind': LeadActionKind.startTask, 'taskId': 'b3'});

    await _tap(tester, find.text('Add'));
    expect(sent.last, {'kind': LeadActionKind.suggestionAdd, 'taskId': 's1'});

    await _tap(tester, find.text('Dismiss'));
    expect(sent.last, {
      'kind': LeadActionKind.suggestionDismiss,
      'taskId': 's1',
    });

    await _tap(tester, find.byType(CarbonToggle));
    expect(sent.last, {'kind': LeadActionKind.setKeepGoing, 'on': false});

    expect(find.textContaining('dropped by you'), findsNothing);
    expect(
      iconBeside(tester, find.text('Dropped · 2')),
      CarbonIcons.chevronRight,
    );
    await _tap(tester, find.text('Dropped · 2'));
    expect(
      iconBeside(tester, find.text('Dropped · 2')),
      CarbonIcons.chevronDown,
    );
    expect(
      find.text('Old sidebar tweaks · dropped by you, 10:07'),
      findsOneWidget,
    );
    expect(
      find.text('redo the logo? · left out at import, too open to plan'),
      findsOneWidget,
    );
  });

  testWidgets('a drop the bridge made does not read as the owner\'s', (
    tester,
  ) async {
    await _pump(
      tester,
      todos: leadTodosJson(
        dropped: [
          {
            'id': 'x2',
            'title': 'Stale idea',
            'at': leadAt(10, 7),
            'by': 'bridge',
            'reason': 'Its message moved to another task',
          },
        ],
      ),
    );
    await _tap(tester, find.text('Dropped · 1'));
    expect(
      find.text('Stale idea · dropped, 10:07 · Its message moved to another task'),
      findsOneWidget,
    );
    expect(find.textContaining('dropped by you'), findsNothing);
  });

  testWidgets('Start and OK send the fingerprint of the item shown', (
    tester,
  ) async {
    final sent = await _pump(
      tester,
      todos: leadTodosJson(
        items: [
          leadTodoItemJson(
            'b3',
            title: 'Toast overlap',
            confirmedAt: leadAt(9, 12),
            digest: 'dg3',
          ),
          leadTodoItemJson(
            'b2',
            position: 2,
            title: 'Export logs',
            source: 'agent',
            confirmedAt: leadAt(9, 12),
            needsOkReason: 'adds a command',
            digest: 'dg2',
            ready: false,
          ),
        ],
      ),
      details: {'b2': _detail('b2', todos: {'source': 'agent'})},
    );
    await _tap(tester, find.text('Start'));
    expect(sent.last, {
      'kind': LeadActionKind.startTask,
      'taskId': 'b3',
      'digest': 'dg3',
    });
    await _tap(tester, find.text('Review'));
    await _tap(tester, find.text('Confirm'));
    expect(sent.last, {
      'kind': LeadActionKind.todoOk,
      'taskId': 'b2',
      'digest': 'dg2',
    });
  });

  testWidgets('review shows what changes in full and OK or keep sends it', (
    tester,
  ) async {
    final sent = await _pump(
      tester,
      details: {
        'b2': _detail(
          'b2',
          todos: {
            'source': 'agent',
            'why': 'logs are huge',
            'whyQuoted': true,
            'needsOk': {'at': 1, 'reason': 'adds a command', 'changeId': 'c1'},
            'pending': {
              'goals': [
                {
                  'title': 'Zip the logs',
                  'text': 'zip them',
                  'proof': {'kind': 'report'},
                },
              ],
            },
          },
        ),
      },
    );

    expect(find.text('Zip the logs'), findsNothing);
    final review = find.text('Review');
    await _tap(tester, review.at(0));

    expect(find.text('“logs are huge”'), findsOneWidget);
    expect(find.text('Needs your OK · adds a command'), findsOneWidget);
    expect(find.text('Goal: “Zip the logs”'), findsOneWidget);

    await _tap(tester, find.text('Keep as it was'));
    expect(sent.last, {'kind': LeadActionKind.todoKeep, 'taskId': 'b2'});

    await _tap(tester, find.text('Review').at(0));
    await _tap(tester, find.text('Confirm'));
    expect(sent.last, {'kind': LeadActionKind.todoOk, 'taskId': 'b2'});
  });

  testWidgets('a proposal that changes only the title leaves the goals alone', (
    tester,
  ) async {
    await _pump(
      tester,
      details: {
        'b2': _detail(
          'b2',
          todos: {
            'source': 'agent',
            'needsOk': {'at': 1, 'reason': 'adds a command', 'changeId': 'c1'},
            'pending': {
              'title': 'Export logs as a zip',
            },
          },
        ),
      },
    );

    await _tap(tester, find.text('Review').at(0));

    TextDecoration? decorationOf(String text) =>
        tester.widget<Text>(find.text(text)).style?.decoration;
    expect(decorationOf('Goal: “Add the toggle”'), TextDecoration.none);
    expect(decorationOf('Goal: “Merge into development”'), TextDecoration.none);
    expect(find.text('Export logs as a zip'), findsOneWidget);
    expect(find.text('Export logs'), findsNWidgets(2));
    expect(
      tester.widget<Text>(find.text('Export logs').last).style?.decoration,
      TextDecoration.lineThrough,
    );
  });

  testWidgets('the phone folds the source into the line under the title', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    await _pump(
      tester,
      phone: true,
      todos: leadTodosJson(
        items: [
          leadTodoItemJson(
            'b1',
            title: 'Settings search',
            position: 1,
            confirmedAt: leadAt(9, 12),
            ready: false,
            waitsOn: 'Dark mode tokens',
          ),
          leadTodoItemJson(
            'b2',
            title: 'Export logs',
            position: 2,
            confirmedAt: leadAt(9, 12),
            needsOkReason: 'split in two',
          ),
          leadTodoItemJson(
            'b3',
            title: 'Flaky git-sync test',
            position: 3,
            source: 'agent',
            confirmedAt: leadAt(9, 12),
          ),
          leadTodoItemJson(
            'b4',
            title: 'Toast overlap on phone',
            position: 4,
            confirmedAt: leadAt(9, 12),
            orderNote: 'can run alongside',
          ),
        ],
      ),
    );

    expect(find.text('After Dark mode tokens'), findsOneWidget);
    expect(find.text('Needs your OK · split in two'), findsOneWidget);
    expect(find.text('Agent found · ready'), findsOneWidget);
    expect(find.text('can run alongside'), findsOneWidget);
    expect(find.byType(CarbonTag), findsNothing);
    expect(find.bySemanticsLabel('More for Export logs'), findsOneWidget);
    semantics.dispose();
  });

  testWidgets('an unconfirmed item reviews with OK and Start', (tester) async {
    final sent = await _pump(tester, details: {'b4': _detail('b4')});

    await _tap(tester, find.text('Review').at(1));
    expect(find.text('Keep as it was'), findsNothing);

    await _tap(tester, find.widgetWithText(CarbonButton, 'Start').last);
    expect(sent.last, {'kind': LeadActionKind.startTask, 'taskId': 'b4'});
  });

  testWidgets('the overflow menu moves and drops', (tester) async {
    final semantics = tester.ensureSemantics();
    final sent = await _pump(tester);

    Future<void> menu(int row, String label) async {
      await _tap(tester, find.bySemanticsLabel(RegExp('^More for ')).at(row));
      await tester.pumpAndSettle();
      await tester.tap(find.text(label));
      await tester.pumpAndSettle();
    }

    await menu(1, 'Move up');
    expect(sent.last, {
      'kind': LeadActionKind.todoMove,
      'taskId': 'b2',
      'toPosition': 1,
    });
    await menu(1, 'Move down');
    expect(sent.last, {
      'kind': LeadActionKind.todoMove,
      'taskId': 'b2',
      'toPosition': 3,
    });
    await menu(2, 'Move to top');
    expect(sent.last, {
      'kind': LeadActionKind.todoMove,
      'taskId': 'b3',
      'toPosition': 1,
    });
    await menu(0, 'Drop');
    expect(sent.last, {'kind': LeadActionKind.todoDrop, 'taskId': 'b1'});
    semantics.dispose();
  });

  testWidgets('dragging the handle sends the new position', (tester) async {
    final sent = await _pump(tester);

    final handle = find.text('⋮⋮').first;
    final gesture = await tester.startGesture(tester.getCenter(handle));
    await tester.pump();
    await gesture.moveBy(const Offset(0, 20));
    await tester.pump();
    await gesture.moveBy(const Offset(0, 150));
    await tester.pump();
    await gesture.up();
    await tester.pumpAndSettle();

    final move = sent.where((a) => a['kind'] == LeadActionKind.todoMove);
    expect(move, hasLength(1));
    expect(move.single['taskId'], 'b1');
    expect(move.single['toPosition'], greaterThan(1));
  });

  testWidgets('a drag past the end of Up next stops at its last place', (
    tester,
  ) async {
    final sent = await _pump(tester);

    final gesture = await tester.startGesture(
      tester.getCenter(find.text('⋮⋮').first),
    );
    await tester.pump();
    await gesture.moveBy(const Offset(0, 20));
    await tester.pump();
    await gesture.moveBy(const Offset(0, 1500));
    await tester.pump();
    await gesture.up();
    await tester.pumpAndSettle();

    final move = sent.where((a) => a['kind'] == LeadActionKind.todoMove);
    expect(move.single['toPosition'], 4);
  });

  testWidgets('desktop drags at once and the phone waits for a hold', (
    tester,
  ) async {
    await _pump(tester);
    expect(find.byType(ReorderableDelayedDragStartListener), findsNothing);
    expect(
      find.byWidgetPredicate(
        (w) => w.runtimeType == ReorderableDragStartListener,
      ),
      findsNWidgets(4),
    );

    await _pump(tester, phone: true);
    expect(find.byType(ReorderableDelayedDragStartListener), findsNWidgets(4));
    expect(find.text('Up next · 4'), findsOneWidget);
  });

  testWidgets('phone targets are at least 44pt and Suggested folds', (
    tester,
  ) async {
    final sent = await _pump(tester, phone: true);

    final suggests = find.text('Suggested · 1');
    expect(iconBeside(tester, suggests), CarbonIcons.chevronDown);
    expect(find.text('Add a test for the theme switch'), findsOneWidget);
    await _tap(tester, suggests);
    expect(find.text('Add a test for the theme switch'), findsNothing);
    expect(iconBeside(tester, suggests), CarbonIcons.chevronRight);
    await _tap(tester, suggests);
    expect(find.text('Start confirmed items in order'), findsOneWidget);

    for (final label in ['Up next · 4', 'Suggested · 1', 'Dropped · 2']) {
      final header = find.ancestor(
        of: find.text(label),
        matching: find.byType(CarbonInteraction),
      );
      expect(
        tester.getSize(header.first).height,
        greaterThanOrEqualTo(44),
        reason: label,
      );
    }
    for (final b in find.byType(CarbonButton).evaluate()) {
      expect(
        tester.getSize(find.byWidget(b.widget)).height,
        greaterThanOrEqualTo(44),
      );
    }
    for (final l in find.byType(CarbonLink).evaluate()) {
      expect(
        tester.getSize(find.byWidget(l.widget)).height,
        greaterThanOrEqualTo(44),
      );
    }
    final handleBox = tester.getSize(
      find.ancestor(
        of: find.text('⋮⋮').first,
        matching: find.byType(ReorderableDelayedDragStartListener),
      ),
    );
    expect(handleBox.height, greaterThanOrEqualTo(44));
    expect(handleBox.width, greaterThanOrEqualTo(44));

    await _tap(tester, find.text('Start'));
    expect(sent.last['kind'], LeadActionKind.startTask);
  });

  testWidgets('decisions stay out of the Tasks list', (tester) async {
    await _pump(
      tester,
      decisions: [
        leadDecisionJson('d2', text: 'Use spaces', scope: 'project', taskId: null),
      ],
    );
    expect(find.text('Use spaces'), findsNothing);
    expect(find.textContaining('Project decisions'), findsNothing);
  });

  testWidgets('nothing in the list is Material', (tester) async {
    await _pump(tester);

    final body = find.byType(LeadTasksBody);
    for (final type in [Material, Icon, InkWell, ListTile, Divider, Card]) {
      expect(
        find.descendant(of: body, matching: find.byType(type)),
        findsNothing,
        reason: '$type',
      );
    }
  });

  testWidgets('keep going waits shows its note', (tester) async {
    await _pump(
      tester,
      todos: leadTodosJson(
        keepGoing: true,
        keepGoingWaits: true,
        items: [leadTodoItemJson('b1', confirmedAt: leadAt(9, 12))],
      ),
    );
    expect(find.text('Keep going waits for you'), findsOneWidget);
  });

  testWidgets('Keep going can be switched off while nothing is up next', (tester) async {
    final sent = await _pump(tester, todos: leadTodosJson(keepGoing: true));

    expect(find.text('Keep going'), findsOneWidget);
    await _tap(tester, find.byType(CarbonToggle));
    expect(sent.single['on'], isFalse);
  });

  testWidgets('an empty queue is hidden while Keep going is off', (tester) async {
    await _pump(tester, todos: leadTodosJson());

    expect(find.text('Keep going'), findsNothing);
  });

  group('stop line in a review', () {
    List<String> lines(WidgetTester tester) => [
      for (final w in tester.widgetList<Text>(
        find.descendant(
          of: find.byType(LeadTodosReview),
          matching: find.byType(Text),
        ),
      ))
        if (w.data case final s?
            when s.startsWith('Goal:') || s.startsWith('Stops here'))
          w.style?.decoration == TextDecoration.lineThrough ? '~$s' : s,
    ];
    LeadTaskDetailModel detail({
      List<Map<String, Object?>>? pending,
      Object? stop,
    }) {
      final json = leadDraftJson(id: 'b4');
      final goals = json['goals'] as List;
      return LeadTaskDetailModel.fromJson({
        ...json,
        'goals': [
          {...(goals.first as Map<String, Object?>), 'stop': ?stop},
          ...goals.skip(1),
        ],
        if (pending != null)
          'todos': {
            'source': 'user',
            'pending': {'goals': pending},
          },
      })!;
    }

    Map<String, Object?> proposed(String title, {String? stop}) => {
      'title': title,
      'text': title,
      'proof': {'kind': 'report'},
      if (stop != null) 'stop': {'kind': stop},
    };

    for (final phone in [false, true]) {
      testWidgets('follows the item goal that carries it (phone: $phone)', (
        tester,
      ) async {
        await _pump(
          tester,
          phone: phone,
          details: {
            'b4': detail(stop: {'kind': 'check'}),
          },
        );
        await _tap(tester, find.text('Review').at(1));
        expect(lines(tester), [
          'Goal: “Add the toggle”',
          'Stops here to check',
          'Goal: “Merge into development”',
        ]);
      });
    }

    testWidgets('follows the proposed order and strikes the replaced stop', (
      tester,
    ) async {
      await _pump(
        tester,
        details: {
          'b4': detail(
            stop: {'kind': 'check'},
            pending: [
              proposed('Find the cause', stop: 'user'),
              proposed('Add the toggle'),
            ],
          ),
        },
      );
      await _tap(tester, find.text('Review').at(1));
      expect(lines(tester), [
        'Goal: “Find the cause”',
        'Stops here for your OK',
        'Goal: “Add the toggle”',
        '~Stops here to check',
        '~Goal: “Merge into development”',
      ]);
    });

    testWidgets('strikes a stop the change only removes or weakens', (
      tester,
    ) async {
      final handle = tester.ensureSemantics();
      for (final (stop, after) in [
        (null, const <String>[]),
        ('check', const ['Stops here to check']),
      ]) {
        await _pump(
          tester,
          details: {
            'b4': detail(
              stop: {'kind': 'user'},
              pending: [
                proposed('Add the toggle', stop: stop),
                proposed('Merge into development'),
              ],
            ),
          },
        );
        await _tap(tester, find.text('Review').at(1));
        expect(lines(tester), [
          'Goal: “Add the toggle”',
          '~Stops here for your OK',
          ...after,
          'Goal: “Merge into development”',
        ]);
        expect(
          find.bySemanticsLabel(RegExp('Removed: Stops here for your OK')),
          findsOneWidget,
        );
        await tester.pumpWidget(const SizedBox.shrink());
      }
      handle.dispose();
    });
  });
}
