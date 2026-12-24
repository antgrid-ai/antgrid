import 'dart:async';

import 'package:antgrid/lead/lead_tasks_tab.dart';
import 'package:antgrid/lead/lead_ui_api.dart';
import 'package:antgrid/models/lead_state.dart';
import 'package:antgrid/widgets/lead/lead_done_page.dart';
import 'package:antgrid/widgets/lead/lead_done_rows.dart';
import 'package:antgrid/widgets/lead/lead_task_panel.dart';
import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../lead/lead_fixtures.dart';
import '../../helpers/carbon_fonts.dart';
import 'lead_tasks_tab_harness.dart';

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

/// The real Tasks tab, at either form's width and density.
Future<_Rig> _pump(
  WidgetTester tester, {
  required LeadStateModel state,
  List<Map<String, Object?>> record = const [],
  bool phone = false,
  bool fail = false,
}) async {
  final bridge = _Bridge(record)..fail = fail;
  final rig = await pumpLeadTasksTab(
    tester,
    state: state,
    size: phone ? const Size(390, 844) : const Size(1000, 900),
    now: DateTime(2026, 12, 12, 11),
    request: bridge.call,
  );
  await tester.pumpAndSettle();
  return (container: rig.container, bridge: bridge, frame: rig.frame);
}

Future<void> _open(WidgetTester tester, _Rig rig, String taskId) async {
  rig.container.read(leadTasksTabProvider('s1').notifier).openTask(taskId);
  await tester.pumpAndSettle();
}

String? _openTask(_Rig rig) =>
    rig.container.read(leadTasksTabProvider('s1')).taskId;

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
    rig.container.read(leadTasksTabProvider('s1').notifier).openTask('t1');
    await tester.pump();
    await tester.pump();
    await tester.tap(leadButton('Mark done'));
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
    testWidgets('$name goes back to the list', (tester) async {
      final rig = await _pump(
        tester,
        state: _state(doneCount: count),
        record: [if (count != null) leadDoneRecordJson('other')],
      );
      await _open(tester, rig, 'nobody');
      expect(find.byType(LeadTaskPanel), findsNothing);
      expect(_openTask(rig), isNull);
      expect(find.text('Tasks'), findsOneWidget);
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
    await tester.tap(leadButton('Retry'));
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
    }) => _pump(tester, state: state, record: record, fail: fail);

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

      await tester.tap(leadButton('Back to tasks'));
      await tester.pumpAndSettle();
      expect(find.byType(LeadClosedRow), findsNWidgets(25));
      expect(find.text('Old 1').hitTestable(), findsOneWidget);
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
      expect(_openTask(rig), 't1');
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
      await tester.tap(leadButton('Retry'));
      await tester.pumpAndSettle();
      expect(find.text('Old one'), findsOneWidget);
    });
  });
}
