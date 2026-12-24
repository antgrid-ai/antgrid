import 'dart:async';

import 'package:antgrid/design/ab_carbon.dart';
import 'package:antgrid/design/ab_theme.dart';
import 'package:antgrid/lead/lead_open_task.dart';
import 'package:antgrid/lead/lead_ui_api.dart';
import 'package:antgrid/models/lead_state.dart';
import 'package:antgrid/providers/now_ticker.dart';
import 'package:antgrid/widgets/lead/lead_done_page.dart';
import 'package:antgrid/widgets/lead/lead_done_rows.dart';
import 'package:antgrid/widgets/lead/lead_task_panel.dart';
import 'package:antgrid/widgets/lead/lead_workspace_cover.dart';
import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../lead/lead_fixtures.dart';
import '../../helpers/carbon_fonts.dart';

/// A bridge that answers `list_done` from [record], newest first.
class _Bridge {
  _Bridge(this.record);

  List<Map<String, Object?>> record;
  bool fail = false;
  Completer<LeadOutcome>? preview;
  final sent = <Map<String, Object?>>[];

  List<Map<String, Object?>> get reads => [
    for (final a in sent)
      if (a['kind'] == 'list_done') a,
  ];

  Future<LeadOutcome> call(Map<String, Object?> a) async {
    sent.add(a);
    if (a['kind'] == 'close_preview' && preview != null) return preview!.future;
    if (a['kind'] != 'list_done') return const LeadOk({});
    if (fail) return const LeadUnreachable();
    return leadDonePageReply(record, a);
  }
}

Map<String, Object?> _ready() => leadTaskJson(
  't1',
  title: 'Fix login timeout',
  state: 'done',
  n: 3,
  m: 3,
  areas: const [],
  finishedAt: leadAt(9, 12),
);

LeadStateModel _state({
  List<Map<String, Object?>> tasks = const [],
  int? doneCount,
}) => leadStateFixture(tasks: tasks, doneCount: doneCount);

List<Map<String, Object?>> _record(int n) => [
  for (var i = n; i > 0; i--)
    leadDoneRecordJson(
      'd$i',
      title: 'Old $i',
      closedAt: DateTime(2026, 11, 1, 8, i).millisecondsSinceEpoch,
    ),
];

typedef _Rig = ({
  ProviderContainer container,
  _Bridge bridge,
  void Function(LeadStateModel?) frame,
});

/// Desktop hosts the panels in the workspace cover, as the app does; the phone
/// opens the real sheet.
Future<_Rig> _pump(
  WidgetTester tester, {
  required LeadStateModel state,
  List<Map<String, Object?>> record = const [],
  bool phone = false,
  bool fail = false,
}) async {
  tester.view.physicalSize = phone
      ? const Size(390, 844)
      : const Size(1000, 900);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final bridge = _Bridge(record)..fail = fail;
  final frame = NotifierProvider<LeadTestFrame, LeadStateModel?>(
    () => LeadTestFrame(state),
  );
  final container = ProviderContainer(
    overrides: [
      focusedLeadSupportedProvider.overrideWithValue(true),
      focusedLeadStateProvider.overrideWith((ref) => ref.watch(frame)),
      focusedLeadTaskDetailProvider.overrideWith(
        (ref, id) => const AsyncData(null),
      ),
      leadRequestFnProvider.overrideWithValue(bridge.call),
      nowMinuteProvider.overrideWith(
        (ref) => Stream.value(DateTime(2026, 12, 12, 11)),
      ),
      // Which chat is on screen is not what these tests are about.
      leadTaskPanelShownProvider.overrideWith(
        (ref) => ref.watch(leadPanelTaskProvider),
      ),
      leadTodosPanelShownProvider.overrideWith((ref) => null),
      leadTasksPanelShownProvider.overrideWith(
        (ref) => ref.watch(leadTasksPanelProvider),
      ),
    ],
  );
  addTearDown(container.dispose);
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        theme: buildAbTheme(),
        home: AbCarbonScope(
          density: phone ? CarbonDensity.touch : CarbonDensity.compact,
          child: const Scaffold(
            body: LeadWorkspaceCover(child: SizedBox.expand()),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return (
    container: container,
    bridge: bridge,
    frame: container.read(frame.notifier).set,
  );
}

Future<void> _open(WidgetTester tester, _Rig rig, String taskId) async {
  if (tester.view.physicalSize.width < 600) {
    unawaited(
      showLeadTaskSheet(
        tester.element(find.byType(LeadWorkspaceCover)),
        taskId: taskId,
      ),
    );
  } else {
    rig.container.read(leadPanelTaskProvider.notifier).set((
      sessionId: 's1',
      taskId: taskId,
    ));
  }
  await tester.pumpAndSettle();
}

Finder _button(String label) => find.byWidgetPredicate(
  (w) => w is CarbonButton && (w.label ?? w.semanticLabel) == label,
);
Finder _link(String label) => find.widgetWithText(CarbonLink, label);
Finder _group(String label) => find.byWidgetPredicate(
  (w) => w is CarbonInteraction && w.label == label,
);

void main() {
  setUpAll(loadCarbonFonts);

  for (final phone in [false, true]) {
    final where = phone ? 'phone' : 'desktop';

    testWidgets('$where: a task that closes while open turns into its record', (
      tester,
    ) async {
      final rig = await _pump(
        tester,
        phone: phone,
        state: _state(tasks: [_ready()], doneCount: 0),
      );
      await _open(tester, rig, 't1');
      expect(
        find.text('Ready for review · 3 of 3 goals done'),
        findsOneWidget,
      );

      rig.bridge.record = [
        leadDoneRecordJson(
          't1',
          title: 'Fix login timeout',
          summary: 'Sessions now stay alive.',
          mergedInto: const ['development'],
        ),
      ];
      rig.frame(_state(doneCount: 1));
      await tester.pump();
      // The heading holds while the record loads.
      expect(find.text('Fix login timeout'), findsOneWidget);
      await tester.pumpAndSettle();

      final order = [
        find.text('Done · 3 of 3 goals done'),
        find.text('Marked done by you today at 10:42'),
        find.text('Sessions now stay alive.'),
        find.text('The work is on fix/login-timeout'),
        find.text('Merged into development'),
        find.text(
          "This task's copy was deleted. To carry on, ask the orchestrator "
          'for a new task from this branch.',
        ),
      ];
      final ys = [for (final f in order) tester.getTopLeft(f).dy];
      expect([...ys]..sort(), ys);
      expect(find.text('Open the diff'), findsNothing);
      expect(find.byType(CarbonTextInput), findsNothing);
      expect(
        tester.widget<CarbonIcon>(
          find.descendant(
            of: find.byType(LeadStatusHeading),
            matching: find.byType(CarbonIcon),
          ),
        ).icon,
        CarbonIcons.checkmark,
      );
    });
  }

  testWidgets('Mark done waits for a slow preview before it closes', (
    tester,
  ) async {
    final rig = await _pump(tester, state: _state(tasks: [_ready()]));
    final preview = rig.bridge.preview = Completer();
    rig.container.read(leadPanelTaskProvider.notifier).set((
      sessionId: 's1',
      taskId: 't1',
    ));
    await tester.pump();
    await tester.pump();
    await tester.tap(_button('Mark done'));
    await tester.pump();
    Iterable<Object?> kinds() => rig.bridge.sent.map((a) => a['kind']);
    expect(kinds(), isNot(contains('close_task')));
    preview.complete(
      const LeadOk({
        'removable': 0,
        'branchesKept': <String>[],
        'kept': <Object?>[],
        'asks': [
          {'kind': 'question', 'text': 'Merge it?'},
        ],
      }),
    );
    await tester.pumpAndSettle();
    expect(find.text('“Merge it?”'), findsOneWidget);
    expect(kinds(), isNot(contains('close_task')));
  });

  testWidgets('a link to a task closed long ago lands on its record', (
    tester,
  ) async {
    final rig = await _pump(
      tester,
      state: _state(doneCount: 1),
      record: [
        leadDoneRecordJson(
          'gone',
          state: 'cancelled',
          n: 0,
          branches: const [],
          pr: 'https://github.com/o/r/pull/7',
          noBranch: true,
        ),
      ],
    );
    await _open(tester, rig, 'gone');
    expect(find.text('Cancelled · 0 of 3 goals done'), findsOneWidget);
    expect(find.text('Cancelled today at 10:42'), findsOneWidget);
    expect(_link('Open pull request'), findsOneWidget);
    expect(find.textContaining('The work is on'), findsNothing);
    expect(find.textContaining('was deleted'), findsNothing);
    expect(
      find.text('To carry on, ask the orchestrator for a new task.'),
      findsOneWidget,
    );
  });

  testWidgets('a pull request that is not a web address is not a link', (
    tester,
  ) async {
    final rig = await _pump(
      tester,
      state: _state(doneCount: 1),
      record: [leadDoneRecordJson('x', pr: 'file:///C:/x.exe')],
    );
    await _open(tester, rig, 'x');
    expect(find.byType(LeadDoneTaskBody), findsOneWidget);
    expect(_link('Open pull request'), findsNothing);
  });

  for (final (name, count) in [('an unknown task', 1), ('an old bridge', null)]) {
    testWidgets('$name still closes the panel', (tester) async {
      final rig = await _pump(
        tester,
        state: _state(doneCount: count),
        record: [if (count != null) leadDoneRecordJson('other')],
      );
      await _open(tester, rig, 'nobody');
      expect(find.byType(LeadTaskPanel), findsNothing);
      expect(rig.container.read(leadPanelTaskProvider), isNull);
    });
  }

  testWidgets('a record that fails to load says so and can be retried', (
    tester,
  ) async {
    final rig = await _pump(
      tester,
      state: _state(doneCount: 1),
      record: [leadDoneRecordJson('x', title: 'Old one')],
      fail: true,
    );
    await _open(tester, rig, 'x');
    expect(find.text("Couldn't reach your computer."), findsOneWidget);
    rig.bridge.fail = false;
    await tester.tap(_button('Retry'));
    await tester.pumpAndSettle();
    expect(find.text('Old one'), findsOneWidget);
    expect(find.byType(LeadDoneTaskBody), findsOneWidget);
  });

  group('Done and cancelled', () {
    Future<_Rig> list(
      WidgetTester tester, {
      required LeadStateModel state,
      List<Map<String, Object?>> record = const [],
      bool fail = false,
    }) async {
      final rig = await _pump(tester, state: state, record: record, fail: fail);
      rig.container.read(leadTasksPanelProvider.notifier).set((
        sessionId: 's1',
        tab: LeadTasksTab.tasks,
      ));
      await tester.pumpAndSettle();
      return rig;
    }

    Map<String, Object?> cancelled() => leadTaskJson(
      'tc',
      title: 'Try a new editor',
      state: 'cancelled',
      finishedAt: DateTime(2026, 12, 11).millisecondsSinceEpoch,
    );

    testWidgets('counts both halves, and reads the record only when unfolded', (
      tester,
    ) async {
      final rig = await list(
        tester,
        state: _state(tasks: [cancelled()], doneCount: 2),
        record: [
          leadDoneRecordJson('a', title: 'By you'),
          leadDoneRecordJson(
            'b',
            title: 'By time',
            closedBy: 'timer',
            closedAt: DateTime(2025, 12, 21).millisecondsSinceEpoch,
          ),
        ],
      );
      expect(_group('Done and cancelled · 3'), findsOneWidget);
      expect(find.byType(LeadClosedRow), findsNothing);
      expect(rig.bridge.reads, isEmpty);

      await tester.tap(_group('Done and cancelled · 3'));
      await tester.pumpAndSettle();
      expect(rig.bridge.reads, hasLength(1));
      expect(
        [
          for (final r in tester.widgetList<LeadClosedRow>(
            find.byType(LeadClosedRow),
          ))
            (r.title, r.label),
        ],
        [
          ('Try a new editor', 'Cancelled Dec 11'),
          ('By you', 'Done today'),
          ('By time', 'Done automatically Dec 21, 2025'),
        ],
      );
      expect(find.textContaining('Show'), findsNothing);
    });

    testWidgets('an old bridge shows only what the state holds', (
      tester,
    ) async {
      final rig = await list(tester, state: _state(tasks: [cancelled()]));
      await tester.tap(_group('Done and cancelled · 1'));
      await tester.pumpAndSettle();
      expect(find.byType(LeadClosedRow), findsOneWidget);
      expect(rig.bridge.reads, isEmpty);
    });

    testWidgets('Show more pages, and Back from a later row returns to it', (
      tester,
    ) async {
      final rig = await list(
        tester,
        state: _state(doneCount: 25),
        record: _record(25),
      );
      await tester.tap(_group('Done and cancelled · 25'));
      await tester.pumpAndSettle();
      expect(find.byType(LeadClosedRow), findsNWidgets(20));
      await tester.ensureVisible(_link('Show 5 more'));
      await tester.tap(_link('Show 5 more'));
      await tester.pumpAndSettle();
      expect(find.byType(LeadClosedRow), findsNWidgets(25));
      expect(find.textContaining('Show'), findsNothing);

      // A row the first page does not hold.
      await tester.ensureVisible(find.text('Old 1'));
      await tester.tap(find.text('Old 1'));
      await tester.pumpAndSettle();
      expect(find.byType(LeadDoneTaskBody), findsOneWidget);
      expect(find.text('Old 1'), findsOneWidget);

      await tester.tap(_button('Back to tasks'));
      await tester.pumpAndSettle();
      expect(find.byType(LeadClosedRow), findsNWidgets(25));
      expect(rig.bridge.reads, hasLength(2));
    });

    testWidgets('a task closing over the unfolded list keeps its page', (
      tester,
    ) async {
      final rig = await list(
        tester,
        state: _state(tasks: [_ready()], doneCount: 1),
        record: _record(1),
      );
      await tester.tap(_group('Done and cancelled · 1'));
      await tester.pumpAndSettle();
      await _open(tester, rig, 't1');
      rig.bridge.record = [leadDoneRecordJson('t1'), ..._record(1)];
      rig.frame(_state(doneCount: 2));
      await tester.pumpAndSettle();
      expect(find.byType(LeadDoneTaskBody), findsOneWidget);
      expect(rig.container.read(leadPanelTaskProvider), isNotNull);
    });

    testWidgets('a failed read offers Retry', (tester) async {
      final rig = await list(
        tester,
        state: _state(doneCount: 1),
        record: [leadDoneRecordJson('x', title: 'Old one')],
        fail: true,
      );
      await tester.tap(_group('Done and cancelled · 1'));
      await tester.pumpAndSettle();
      expect(find.text("Couldn't load the older tasks."), findsOneWidget);
      rig.bridge.fail = false;
      await tester.tap(_button('Retry'));
      await tester.pumpAndSettle();
      expect(find.text('Old one'), findsOneWidget);
    });
  });
}
