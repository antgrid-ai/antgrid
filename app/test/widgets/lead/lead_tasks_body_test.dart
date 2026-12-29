import 'package:antgrid/design/ab_carbon.dart';
import 'package:antgrid/design/ab_theme.dart';
import 'package:antgrid/lead/lead_tasks_tab.dart';
import 'package:antgrid/lead/lead_ui_api.dart';
import 'package:antgrid/models/lead_state.dart';
import 'package:antgrid/models/lead_tasks_view.dart';
import 'package:antgrid/providers/now_ticker.dart';
import 'package:antgrid/providers/visible_surface.dart';
import 'package:antgrid/widgets/lead/lead_tasks_body.dart';
import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../lead/lead_fixtures.dart';
import 'lead_row_states.dart';

Future<ProviderContainer> _pump(
  WidgetTester tester, {
  required Size size,
  LeadStateModel? state,
  void Function(ProviderContainer container)? before,
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = size;
  addTearDown(tester.view.reset);
  final phone = size.width < 600;
  final shown = state ?? leadTasksViewFixture();
  final container = ProviderContainer(
    overrides: [
      ...leadTestOverrides(state: shown),
      nowMinuteProvider.overrideWith(
        (ref) => Stream.value(DateTime(2026, 12, 12, 11, 2)),
      ),
    ],
  );
  addTearDown(container.dispose);
  before?.call(container);
  await _show(tester, container, shown, phone: phone);
  return container;
}

/// [mounted] false takes the list off screen while its session lives on.
Future<void> _show(
  WidgetTester tester,
  ProviderContainer container,
  LeadStateModel state, {
  required bool phone,
  bool mounted = true,
}) async {
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        theme: buildAbTheme(),
        home: AbCarbonScope(
          density: phone ? CarbonDensity.touch : CarbonDensity.compact,
          child: Scaffold(
            body: mounted
                ? SingleChildScrollView(
                    child: LeadTasksBody(state: state, sessionId: 's1'),
                  )
                : const SizedBox.shrink(),
          ),
        ),
      ),
    ),
  );
  await tester.pump();
  await tester.pump();
}

LeadStateModel _allGroups({int upNext = 1}) => leadStateFixture(
  tasks: [
    leadTaskJson('n1', state: 'needs_you', needsYouIds: ['ny1']),
    leadTaskJson('w1', order: 2),
    leadTaskJson('q1', state: 'queued', order: 3),
    leadTaskJson('d1', state: 'done', order: 4, finishedAt: leadAt(11, 0)),
    leadTaskJson('c1', state: 'cancelled', order: 5),
  ],
  todos: leadTodosJson(
    items: [
      for (var i = 1; i <= upNext; i++)
        leadTodoItemJson('u$i', title: 'Queued item $i', position: i),
      leadTodoItemJson('s1', title: 'A suggestion', suggested: true),
    ],
    dropped: [
      {'id': 'x1', 'title': 'Old idea', 'at': leadAt(10, 7), 'by': 'user'},
    ],
  ),
);

Future<void> _tapHeader(WidgetTester tester, Finder f) async {
  await tester.ensureVisible(f);
  await tester.pump();
  await tester.tap(f);
  await tester.pump();
}

Finder _header(String label, {bool open = true}) => find.byWidgetPredicate(
  (w) => w is CarbonInteraction && w.label == label && w.expanded == open,
);

void main() {
  for (final entry in {
    'phone': const Size(390, 844),
    'desktop': const Size(1280, 800),
  }.entries) {
    group(entry.key, () {
      testWidgets('a group header shows hover, press and focus, and folds '
          'once', (tester) async {
        await _pump(tester, size: entry.value, state: _allGroups());
        final header = find.byWidgetPredicate(
          (w) => w is CarbonInteraction && w.label == 'Working · 1',
        );
        var open = true;
        await expectLeadRowStates(
          tester,
          header,
          phone: entry.key == 'phone',
          acted: (how) {
            open = !open;
            expect(
              tester.widget<CarbonInteraction>(header).expanded,
              open,
              reason: how,
            );
          },
        );
      });

      testWidgets('groups run in order with counts, closed folded', (
        tester,
      ) async {
        await _pump(
          tester,
          size: entry.value,
          state: leadStateFixture(
            tasks: [
              leadTaskJson('n1', state: 'needs_you', needsYouIds: ['ny1']),
              leadTaskJson('n2', state: 'needs_you', needsYouIds: ['ny2']),
              leadTaskJson('w1'),
              for (var i = 0; i < 4; i++) leadTaskJson('q$i', state: 'queued'),
              leadTaskJson('d1', state: 'done', finishedAt: leadAt(11, 0)),
            ],
            doneCount: 4,
          ),
        );
        final heads = [
          'Needs you · 2',
          'Working · 1',
          'Waiting · 4',
          'Ready for review · 1',
          'Done and cancelled · 4',
        ];
        Finder head(String h) => _header(h, open: h != heads.last);
        for (final h in heads) {
          expect(head(h), findsOneWidget, reason: h);
        }
        final ys = [for (final h in heads) tester.getTopLeft(head(h)).dy];
        expect([...ys]..sort(), ys);
        await tester.ensureVisible(head(heads.last));
        await tester.pump();
        await tester.tap(head(heads.last));
        await tester.pump();
        expect(_header(heads.last), findsOneWidget);
      });

      testWidgets('each waiting task states why', (tester) async {
        await _pump(tester, size: entry.value);
        expect(find.text('Waiting for a slot (3 of 3 in use)'), findsOneWidget);
        expect(find.text('Waits on Task t-work'), findsNWidgets(2));
        expect(find.text('a design call'), findsOneWidget);
        expect(find.textContaining('idle'), findsNothing);
        expect(find.textContaining('stuck'), findsNothing);
      });
    });
  }

  for (final entry in {
    'phone': const Size(390, 2400),
    'desktop': const Size(1280, 2400),
  }.entries) {
    testWidgets('${entry.key}: tasks and to-dos share one list, history folded', (
      tester,
    ) async {
      await _pump(tester, size: entry.value, state: _allGroups());

      final heads = [
        _header('Needs you · 1'),
        _header('Working · 1'),
        _header('Waiting · 1'),
        _header('Up next · 1'),
        _header('Ready for review · 1'),
        _header('Suggested · 1'),
        _header('Done and cancelled · 1', open: false),
        _header('Dropped · 1', open: false),
      ];
      for (final h in heads) {
        expect(h, findsOneWidget);
      }
      final ys = [for (final h in heads) tester.getTopLeft(h).dy];
      expect([...ys]..sort(), ys);
      expect(find.text('Queued item 1'), findsOneWidget);
      expect(find.text('A suggestion'), findsOneWidget);
      expect(find.textContaining('Old idea'), findsNothing);
      await _tapHeader(tester, heads.last);
      expect(find.textContaining('Old idea'), findsOneWidget);
    });
  }

  testWidgets('empty groups are hidden', (tester) async {
    await _pump(
      tester,
      size: const Size(1280, 800),
      state: leadStateFixture(tasks: [leadTaskJson('w1')]),
    );
    expect(_header('Working · 1'), findsOneWidget);
    for (final g in ['Needs you', 'Waiting', 'Up next', 'Suggested', 'Dropped']) {
      expect(find.textContaining('$g ·'), findsNothing, reason: g);
    }
    expect(find.text('No tasks yet.'), findsNothing);
  });

  testWidgets('nothing listed says so', (tester) async {
    await _pump(
      tester,
      size: const Size(1280, 800),
      state: leadStateFixture(tasks: const []),
    );
    expect(find.text('No tasks yet.'), findsOneWidget);
  });

  testWidgets('folds outlive the list being taken down', (tester) async {
    final state = _allGroups();
    final container = await _pump(
      tester,
      size: const Size(1280, 2400),
      state: state,
    );
    await _tapHeader(tester, _header('Working · 1'));
    await _tapHeader(tester, _header('Dropped · 1', open: false));

    await _show(tester, container, state, phone: false, mounted: false);
    await _show(tester, container, state, phone: false);

    expect(_header('Working · 1', open: false), findsOneWidget);
    expect(_header('Dropped · 1'), findsOneWidget);
  });

  for (final mounted in [true, false]) {
    final when = mounted ? 'already on screen' : 'that mounts after it';

    testWidgets('a jump brings its group to the top of a list $when', (
      tester,
    ) async {
      void jump(ProviderContainer c) => c
          .read(leadTasksTabProvider('s1').notifier)
          .showList(jumpTo: LeadTaskGroup.upNext);
      final container = await _pump(
        tester,
        size: const Size(1280, 500),
        state: _allGroups(upNext: 12),
        before: mounted ? null : jump,
      );
      if (mounted) {
        expect(tester.getTopLeft(_header('Up next · 12')).dy, greaterThan(100));
        jump(container);
        await tester.pump();
      }
      await tester.pumpAndSettle();

      expect(
        tester.getTopLeft(_header('Up next · 12')).dy,
        moreOrLessEquals(0, epsilon: 1),
      );
      // The tab drops the request; the list only reads it.
      expect(
        container.read(leadTasksTabProvider('s1')).jumpTo,
        LeadTaskGroup.upNext,
      );
    });

    testWidgets('a jump unfolds a folded group in a list $when', (tester) async {
      void jump(ProviderContainer c) => c
          .read(leadTasksTabProvider('s1').notifier)
          .showList(jumpTo: LeadTaskGroup.dropped);
      final container = await _pump(
        tester,
        size: const Size(1280, 500),
        state: _allGroups(),
        before: mounted ? null : jump,
      );
      if (mounted) {
        jump(container);
        await tester.pump();
      }
      await tester.pumpAndSettle();

      expect(_header('Dropped · 1'), findsOneWidget);
      expect(
        tester.getBottomLeft(find.textContaining('Old idea')).dy,
        lessThanOrEqualTo(500),
      );
    });
  }

  testWidgets('Reply aims the composer and brings the chat back', (
    tester,
  ) async {
    final container = await _pump(
      tester,
      size: const Size(390, 844),
      state: leadStateFixture(tasks: [leadTaskJson('w1')]),
    );
    expect(container.read(pendingAgentPageProvider), isNull);

    await tester.tap(find.text('Reply'));
    await tester.pump();

    expect(container.read(leadComposerTargetProvider('s1')), 'w1');
    expect(container.read(pendingAgentPageProvider)?.value, isTrue);
  });

  testWidgets('a paused orchestrator is the reason queued tasks wait', (
    tester,
  ) async {
    await _pump(
      tester,
      size: const Size(1280, 800),
      state: leadTasksViewFixture(
        lead: leadRunJson(status: 'paused', slotsUsed: 0),
      ),
    );
    expect(find.text('Waiting \u00b7 the orchestrator is paused'), findsWidgets);
    expect(find.textContaining('Waiting for a slot'), findsNothing);
  });

  testWidgets('waiting tasks are not counted under Needs you', (tester) async {
    await _pump(tester, size: const Size(1280, 800));
    expect(_header('Needs you \u00b7 2'), findsOneWidget);
    expect(_header('Waiting \u00b7 4'), findsOneWidget);
  });
}
