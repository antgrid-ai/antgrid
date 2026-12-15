// The backlog panel: what it shows is read off the laid-out tree, and every
// control is checked by the request it sends.
import 'package:antgrid/design/ab_carbon.dart';
import 'package:antgrid/design/ab_theme.dart';
import 'package:antgrid/models/lead_state.dart';
import 'package:antgrid/services/lead_service.dart' show LeadActionKind;
import 'package:antgrid/widgets/lead/lead_backlog_panel.dart';
import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../lead/lead_fixtures.dart';

LeadTaskDetailModel _detail(String id, {Map<String, Object?>? backlog}) {
  final json = {...leadDraftJson(id: id, title: 'Export logs'), 'backlog': ?backlog};
  return LeadTaskDetailModel.fromJson(Map<String, dynamic>.from(json))!;
}

Map<String, Object?> _items() => leadBacklogJson(
  keepGoing: true,
  items: [
    leadBacklogItemJson(
      'b1',
      title: 'Settings search',
      position: 1,
      confirmedAt: leadAt(9, 12),
      ready: false,
      waitsOn: 'Dark mode tokens',
    ),
    leadBacklogItemJson(
      'b2',
      title: 'Export logs',
      position: 2,
      source: 'agent',
      confirmedAt: leadAt(9, 12),
      needsOkReason: 'adds a command',
      ready: false,
    ),
    leadBacklogItemJson(
      'b3',
      title: 'Toast overlap on phone',
      position: 3,
      confirmedAt: leadAt(9, 12),
    ),
    leadBacklogItemJson(
      'b4',
      title: 'Release notes page',
      position: 4,
      ready: false,
    ),
    leadBacklogItemJson(
      's1',
      title: 'Add a test for the theme switch',
      suggested: true,
      source: 'lead',
      why: 'No test covers the toggle.',
    ),
  ],
  plans: [
    leadPlanHeaderJson(
      'p1',
      status: 'confirmed',
      sourceLabel: 'TODO.md',
      itemTitles: const ['a', 'b'],
    ),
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
  Map<String, Object?>? backlog,
  List<Map<String, Object?>>? decisions,
  Map<String, LeadTaskDetailModel?>? details,
  VoidCallback? onClose,
}) async {
  tester.view.physicalSize = phone ? const Size(390, 1800) : const Size(1000, 1800);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final sent = <Map<String, Object?>>[];
  final state = leadStateFixture(
    backlog: backlog ?? _items(),
    decisions: decisions,
  );
  await tester.pumpWidget(
    ProviderScope(
      overrides: leadTestOverrides(state: state, sentLog: sent, details: details),
      child: MaterialApp(
        theme: buildAbTheme(),
        home: Scaffold(
          body: AbCarbonScope(
            density: phone ? CarbonDensity.touch : CarbonDensity.compact,
            child: Align(
              alignment: Alignment.topLeft,
              child: SizedBox(
                width: phone ? 390 : 440,
                height: 1700,
                child: LeadBacklogPanel(
                  sessionId: 's-lead',
                  sheet: phone,
                  onClose: onClose ?? () {},
                ),
              ),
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
  testWidgets('shows every section with its heading', (tester) async {
    await _pump(tester);

    expect(find.text('Backlog'), findsOneWidget);
    expect(
      find.text('From TODO.md, imported 10:20 · 3 running · 4 up next'),
      findsOneWidget,
    );
    expect(find.text('Keep going'), findsOneWidget);
    expect(
      find.text('Start confirmed items in order. Stops when something needs you.'),
      findsOneWidget,
    );
    expect(find.text('Running · 3'), findsOneWidget);
    expect(find.text('Up next · 4 · drag to reorder'), findsOneWidget);
    expect(find.text('Settings search'), findsOneWidget);
    expect(find.text('After Dark mode tokens'), findsOneWidget);
    expect(find.text('You · TODO.md'), findsNWidgets(0));
    expect(find.text('Agent found'), findsNothing, reason: 'needs OK wins');
    expect(find.text('Needs your OK'), findsOneWidget);
    expect(find.text('adds a command'), findsOneWidget);
    expect(find.text('Lead suggests · 1 of 3'), findsOneWidget);
    expect(find.text('Add a test for the theme switch'), findsOneWidget);
    expect(find.text('Dropped · 2 ▸'), findsOneWidget);
    expect(
      find.text('To split, rewrite or add items, ask the Lead in the chat.'),
      findsOneWidget,
    );
    expect(
      find.text('None yet. Tell the lead what should hold for every task.'),
      findsOneWidget,
    );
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
    await _tap(tester, find.text('Dropped · 2 ▸'));
    expect(find.text('Dropped · 2 ▾'), findsOneWidget);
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
      backlog: leadBacklogJson(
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
    await _tap(tester, find.text('Dropped · 1 ▸'));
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
      backlog: leadBacklogJson(
        items: [
          leadBacklogItemJson(
            'b3',
            title: 'Toast overlap',
            confirmedAt: leadAt(9, 12),
            digest: 'dg3',
          ),
          leadBacklogItemJson(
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
      details: {'b2': _detail('b2', backlog: {'source': 'agent'})},
    );
    await _tap(tester, find.text('Start'));
    expect(sent.last, {
      'kind': LeadActionKind.startTask,
      'taskId': 'b3',
      'digest': 'dg3',
    });
    await _tap(tester, find.text('Review'));
    await _tap(tester, find.text('OK'));
    expect(sent.last, {
      'kind': LeadActionKind.backlogOk,
      'taskId': 'b2',
      'digest': 'dg2',
    });
  });

  testWidgets('review shows what changes in full and OK or keep sends it', (
    tester,
  ) async {
    final long = 'zip -r logs.zip ${'logs/' * 40}';
    final sent = await _pump(
      tester,
      details: {
        'b2': _detail(
          'b2',
          backlog: {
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
              'commands': [long],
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
    expect(find.textContaining(long, findRichText: true), findsOneWidget);
    final command = tester.getSize(
      find.textContaining(long, findRichText: true),
    );
    expect(command.height, greaterThan(40), reason: 'wrapped, not cut');

    await _tap(tester, find.text('Keep as it was'));
    expect(sent.last, {'kind': LeadActionKind.backlogKeep, 'taskId': 'b2'});

    await _tap(tester, find.text('Review').at(0));
    await _tap(tester, find.text('OK'));
    expect(sent.last, {'kind': LeadActionKind.backlogOk, 'taskId': 'b2'});
  });

  testWidgets('a proposal that changes only commands leaves the goals alone', (
    tester,
  ) async {
    await _pump(
      tester,
      details: {
        'b2': _detail(
          'b2',
          backlog: {
            'source': 'agent',
            'needsOk': {'at': 1, 'reason': 'adds a command', 'changeId': 'c1'},
            'pending': {
              'title': 'Export logs as a zip',
              'commands': ['zip -r logs.zip logs'],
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
    final old = tester.widget<RichText>(
      find.textContaining('bun test', findRichText: true),
    );
    TextSpan? oldCommand;
    old.text.visitChildren((span) {
      if (span is TextSpan && span.text == 'bun test') oldCommand = span;
      return true;
    });
    expect(oldCommand?.style?.decoration, TextDecoration.lineThrough);
    expect(
      find.textContaining('zip -r logs.zip logs', findRichText: true),
      findsOneWidget,
    );
  });

  testWidgets('a proposal that clears every command strikes them all', (
    tester,
  ) async {
    await _pump(
      tester,
      details: {
        'b2': _detail(
          'b2',
          backlog: {
            'source': 'agent',
            'needsOk': {'at': 1, 'reason': 'drops a command', 'changeId': 'c1'},
            'pending': {'commands': <String>[]},
          },
        ),
      },
    );

    await _tap(tester, find.text('Review').at(0));

    final old = tester.widget<RichText>(
      find.textContaining('bun test', findRichText: true),
    );
    TextSpan? oldCommand;
    old.text.visitChildren((span) {
      if (span is TextSpan && span.text == 'bun test') oldCommand = span;
      return true;
    });
    expect(oldCommand?.style?.decoration, TextDecoration.lineThrough);
    expect(
      tester.widget<Text>(find.text('Goal: “Add the toggle”')).style?.decoration,
      TextDecoration.none,
    );
  });

  testWidgets('the phone folds the source into the line under the title', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    await _pump(
      tester,
      phone: true,
      backlog: leadBacklogJson(
        items: [
          leadBacklogItemJson(
            'b1',
            title: 'Settings search',
            position: 1,
            confirmedAt: leadAt(9, 12),
            ready: false,
            waitsOn: 'Dark mode tokens',
          ),
          leadBacklogItemJson(
            'b2',
            title: 'Export logs',
            position: 2,
            confirmedAt: leadAt(9, 12),
            needsOkReason: 'split in two',
          ),
          leadBacklogItemJson(
            'b3',
            title: 'Flaky git-sync test',
            position: 3,
            source: 'agent',
            confirmedAt: leadAt(9, 12),
          ),
          leadBacklogItemJson(
            'b4',
            title: 'Toast overlap on phone',
            position: 4,
            confirmedAt: leadAt(9, 12),
            orderNote: 'can run alongside',
          ),
        ],
      ),
    );

    expect(find.text('You · after Dark mode tokens'), findsOneWidget);
    expect(find.text('Needs your OK · split in two'), findsOneWidget);
    expect(find.text('Agent found · ready'), findsOneWidget);
    expect(find.text('You · can run alongside'), findsOneWidget);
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
      'kind': LeadActionKind.backlogMove,
      'taskId': 'b2',
      'toPosition': 1,
    });
    await menu(1, 'Move down');
    expect(sent.last, {
      'kind': LeadActionKind.backlogMove,
      'taskId': 'b2',
      'toPosition': 3,
    });
    await menu(2, 'Move to top');
    expect(sent.last, {
      'kind': LeadActionKind.backlogMove,
      'taskId': 'b3',
      'toPosition': 1,
    });
    await menu(0, 'Drop');
    expect(sent.last, {'kind': LeadActionKind.backlogDrop, 'taskId': 'b1'});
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

    final move = sent.where((a) => a['kind'] == LeadActionKind.backlogMove);
    expect(move, hasLength(1));
    expect(move.single['taskId'], 'b1');
    expect(move.single['toPosition'], greaterThan(1));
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
    expect(find.text('Up next · 4 · hold ⋮⋮ to reorder'), findsOneWidget);
  });

  testWidgets('phone targets are at least 44pt and suggestions fold', (
    tester,
  ) async {
    final sent = await _pump(tester, phone: true);

    expect(find.text('Lead suggests · 1 ▸'), findsOneWidget);
    expect(find.text('Add a test for the theme switch'), findsNothing);
    await _tap(tester, find.text('Lead suggests · 1 ▸'));
    expect(find.text('Add a test for the theme switch'), findsOneWidget);
    expect(find.text('Start confirmed items in order'), findsOneWidget);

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
    final handle = tester.getSize(find.text('⋮⋮').first);
    expect(handle.height, greaterThanOrEqualTo(0));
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

  testWidgets('project decisions list live ones and fold the replaced', (
    tester,
  ) async {
    await _pump(
      tester,
      decisions: [
        leadDecisionJson(
          'd1',
          text: 'Use tabs',
          scope: 'project',
          taskId: null,
          state: 'replaced',
          replacedBy: 'd2',
        ),
        leadDecisionJson(
          'd2',
          text: 'Use spaces',
          scope: 'project',
          taskId: null,
          replaces: 'd1',
        ),
        leadDecisionJson('d3', text: 'Keep the toast', taskId: null),
      ],
    );

    expect(find.text('Project decisions · 1'), findsOneWidget);
    expect(find.text('Use spaces'), findsOneWidget);
    expect(find.text('Not on a task yet · 1'), findsOneWidget);
    expect(find.text('Keep the toast'), findsOneWidget);
    expect(find.text('Use tabs'), findsNothing);

    await _tap(tester, find.text('Earlier · 1'));
    final tabs = tester.widget<Text>(find.text('Use tabs'));
    expect(tabs.style?.decoration, TextDecoration.lineThrough);
    expect(find.text('Replaced by: Use spaces'), findsOneWidget);
  });

  testWidgets('the close button calls onClose and nothing is Material', (
    tester,
  ) async {
    var closed = 0;
    await _pump(tester, onClose: () => closed++);

    await tester.tap(find.byType(CarbonButton).first);
    expect(closed, 1);

    final panel = find.byType(LeadBacklogPanel);
    for (final type in [Material, Icon, InkWell, ListTile, Divider, Card]) {
      expect(
        find.descendant(of: panel, matching: find.byType(type)),
        findsNothing,
        reason: '$type',
      );
    }
  });

  testWidgets('keep going waits shows its note', (tester) async {
    await _pump(
      tester,
      backlog: leadBacklogJson(keepGoing: true, keepGoingWaits: true),
    );
    expect(find.text('Keep going waits for you'), findsOneWidget);
  });
}
