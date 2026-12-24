import 'dart:async';

import 'package:antgrid/lead/lead_strings.dart';
import 'package:antgrid/lead/lead_tasks_tab.dart';
import 'package:antgrid/lead/lead_ui_api.dart';
import 'package:antgrid/models/lead_state.dart';
import 'package:antgrid/models/session_entry.dart';
import 'package:antgrid/providers/sessions.dart';
import 'package:antgrid/providers/value_controller.dart';
import 'package:antgrid/services/sessions_service.dart' show SessionsState;
import 'package:antgrid/widgets/lead/lead_done_page.dart';
import 'package:antgrid/widgets/lead/lead_done_rows.dart';
import 'package:antgrid/widgets/lead/lead_task_panel.dart';
import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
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

  /// What `list_kept_copies` answers; null refuses it, as an older bridge does.
  List<Map<String, Object?>>? copies;
  Completer<LeadOutcome>? listing;
  LeadOutcome removal = const LeadOk({});
  Completer<LeadOutcome>? removing;

  List<Map<String, Object?>> of(String kind) => [
    for (final a in sent)
      if (a['kind'] == kind) a,
  ];
  final sent = <Map<String, Object?>>[];

  List<Map<String, Object?>> get reads => [
    for (final a in sent)
      if (a['kind'] == 'list_done') a,
  ];

  Future<LeadOutcome> call(Map<String, Object?> a) async {
    sent.add(a);
    if (a['kind'] == 'close_preview' && preview != null) return preview!.future;
    if (a['kind'] == 'list_kept_copies') {
      if (listing != null) return listing!.future;
      final found = copies;
      return found == null
          ? const LeadRefused('INVALID')
          : LeadOk({'copies': found});
    }
    if (a['kind'] == 'remove_kept_copy') {
      return removing?.future ?? Future.value(removal);
    }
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
  List<Map<String, Object?>>? copies,
  List<Override> overrides = const [],
  Widget? above,
}) async {
  final bridge = _Bridge(record)
    ..fail = fail
    ..copies = copies;
  final rig = await pumpLeadTasksTab(
    tester,
    state: state,
    size: phone ? const Size(390, 844) : const Size(1000, 900),
    now: DateTime(2026, 12, 12, 11),
    request: bridge.call,
    overrides: overrides,
    above: above,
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

Map<String, Object?> _copy(
  String id, {
  String reason = 'uncommitted',
  String path = 'C:/copies/one',
  String? branch = 'fix/login-timeout',
  int? changedFiles,
  String? looseCommit,
  bool inUse = false,
  bool removable = true,
}) => {
  'copyId': id,
  'path': path,
  'branch': branch,
  'reason': reason,
  'changedFiles': ?changedFiles,
  'looseCommit': ?looseCommit,
  'inUse': inUse,
  'removable': removable,
  'seen': 'seen-$id',
};

const _kAsk =
    'To carry on, ask the orchestrator for a new task from this branch.';
const _kStillKept = '1 copy of this task was kept. $_kAsk';

Future<_Rig> _kept(
  WidgetTester tester,
  List<Map<String, Object?>>? copies, {
  bool phone = false,
  int copiesKept = 1,
  List<Override> overrides = const [],
  Widget? above,
}) async {
  final rig = await _pump(
    tester,
    phone: phone,
    state: _state(doneCount: 1),
    record: [leadDoneRecordJson('k', copiesKept: copiesKept)],
    copies: copies,
    overrides: overrides,
    above: above,
  );
  await _open(tester, rig, 'k');
  return rig;
}

/// [held] while the removal is unanswered: its spinner never settles.
Future<void> _confirm(WidgetTester tester, {bool held = false}) async {
  await tester.ensureVisible(leadButton('Remove copy'));
  await tester.tap(leadButton('Remove copy'));
  await tester.pumpAndSettle();
  await tester.tap(leadButton('Remove copy').last);
  if (!held) {
    await tester.pumpAndSettle();
    return;
  }
  await tester.pump();
  await tester.pump(const Duration(seconds: 1));
}

CarbonButton _removeButton(WidgetTester tester) =>
    tester.widget<CarbonButton>(leadButton('Remove copy'));

void main() {
  setUpAll(loadCarbonFonts);

  test('each reason reads as one plain sentence', () {
    String why(Map<String, Object?> json, {bool one = true}) =>
        leadKeptCopyWhy(LeadKeptCopy.fromJson(json)!, one: one);
    const kept = "This task's copy was kept because";
    expect(
      why(_copy('a', changedFiles: 3)),
      '$kept it has 3 files with uncommitted changes.',
    );
    expect(
      why(_copy('a', changedFiles: 1)),
      '$kept it has 1 file with uncommitted changes.',
    );
    expect(
      why(_copy('a', reason: 'no_branch', looseCommit: 'abc')),
      '$kept its latest commit is not on any branch.',
    );
    expect(
      why(_copy('a', reason: 'no_branch')),
      "$kept its latest commit is not on this task's branch.",
    );
    expect(
      why(_copy('a', reason: 'unowned'), one: false),
      'This copy was kept because it belongs to another task or was made '
      'outside this one.',
    );
    expect(why(_copy('a', reason: 'someday')), "This task's copy was kept.");
  });

  test('the confirm text names only what is lost', () {
    String body(Map<String, Object?> json) =>
        leadRemoveCopyBody(LeadKeptCopy.fromJson(json)!, several: false);
    expect(
      body(_copy('a', changedFiles: 2)),
      "This deletes the copy's folder, including files git ignores, such as "
      '.env. The changes in 2 files are lost for good. No branch '
      'is deleted.',
    );
    expect(
      body(
        _copy(
          'a',
          reason: 'no_branch',
          branch: null,
          looseCommit: '0123456789abcdef',
        ),
      ),
      "This deletes the copy's folder, including files git ignores, such as "
      '.env. Its latest commit 01234567 is on no branch, so its commits can '
      'be lost.',
    );
    expect(body(_copy('a', reason: 'unowned')), isNot(contains('branch')));
    expect(
      body(_copy('a', reason: 'someday')),
      contains('Any uncommitted changes in it are lost for good.'),
    );
    expect(
      body(_copy('a', reason: 'held', changedFiles: 3)),
      contains('The changes in 3 files are lost for good.'),
    );
    for (final clean in ['free', 'held']) {
      expect(body(_copy('a', reason: clean)), isNot(contains('lost')));
    }
    // The branch may be gone already, so the text does not say that it stays.
    expect(
      body(_copy('a', reason: 'no_branch', looseCommit: 'abc')),
      allOf(contains('No branch is deleted.'), isNot(contains('stays'))),
    );
  });

  test('error codes read plainly', () {
    expect(leadErrorText('COPY_NOT_FOUND'), kLeadGone);
    expect(
      leadErrorText('COPY_CHANGED'),
      'This copy changed since you looked. Check it again.',
    );
    expect(
      leadErrorText('COPY_HELD'),
      'Another program is using this copy. Close it, then try again.',
    );
  });

  test('the provider answers null on a refusal and skips broken rows', () async {
    Future<List<LeadKeptCopy>?> read(LeadOutcome outcome) async {
      final c = ProviderContainer(
        overrides: [
          leadRequestFnProvider.overrideWithValue((_) async => outcome),
        ],
      );
      addTearDown(c.dispose);
      final sub = c.listen(leadKeptCopiesProvider('k'), (_, _) {});
      addTearDown(sub.close);
      return c.read(leadKeptCopiesProvider('k').future);
    }

    expect(await read(const LeadRefused('INVALID')), isNull);
    expect(await read(const LeadUnreachable()), isNull);
    expect(await read(const LeadOk({})), isNull);
    final found = await read(
      LeadOk({
        'copies': [
          _copy('a', reason: 'from_the_future'),
          {'copyId': 'b'},
        ],
      }),
    );
    expect(found!.single.reason, LeadKeptCopyReason.unknown);
  });

  for (final phone in [false, true]) {
    final where = phone ? 'phone' : 'desktop';

    for (final (reason, text) in [
      ('uncommitted', 'it has uncommitted changes.'),
      ('no_branch', "its latest commit is not on this task's branch."),
      ('unowned', 'it belongs to another task or was made outside this one.'),
      ('unreadable', 'Antgrid could not read this copy'),
      ('missing', "This copy's folder is missing."),
      ('held', 'Antgrid keeps trying.'),
      ('free', 'Antgrid removes it by itself.'),
    ]) {
      // The words do not depend on the width, so a phone needs only one.
      if (phone && reason != 'uncommitted') continue;
      testWidgets('$where: a $reason copy says why and where', (tester) async {
        await _kept(
          tester,
          [_copy('a', reason: reason, removable: reason != 'unowned')],
          phone: phone,
        );
        expect(find.textContaining(text), findsOneWidget);
        expect(find.text('C:/copies/one'), findsOneWidget);
        expect(find.text(_kAsk), findsOneWidget);
        expect(find.textContaining('copy of this task was kept'), findsNothing);
        expect(
          leadButton('Remove copy'),
          reason == 'unowned' ? findsNothing : findsOneWidget,
        );
        expect(tester.takeException(), isNull);
      });
    }

    testWidgets('$where: several copies show their branches', (tester) async {
      await _kept(
        tester,
        [_copy('a'), _copy('b', branch: 'fix/other', path: 'C:/copies/two')],
        phone: phone,
        copiesKept: 2,
      );
      expect(find.text('fix/other'), findsOneWidget);
      expect(find.text('C:/copies/two'), findsOneWidget);
      expect(
        [
          for (final b in tester.widgetList<CarbonButton>(
            leadButton('Remove copy'),
          ))
            b.semanticLabel,
        ],
        ['Remove copy on fix/login-timeout', 'Remove copy on fix/other'],
      );
    });
  }

  testWidgets('a long path wraps on a phone', (tester) async {
    final path = 'C:/Users/someone/${'averylongfoldername' * 8}/copy';
    await _kept(tester, [_copy('a', path: path)], phone: true);
    expect(tester.takeException(), isNull);
    final box = tester.getRect(find.text(path));
    expect(box.right, lessThanOrEqualTo(390));
    expect(box.height, greaterThan(40));
  });

  testWidgets('a copy in use says so and cannot be removed', (tester) async {
    await _kept(tester, [_copy('a', inUse: true)]);
    expect(
      find.textContaining('A session on it is still open.'),
      findsOneWidget,
    );
    expect(_removeButton(tester).onPressed, isNull);
    expect(
      _removeButton(tester).semanticLabel,
      'Remove copy. A session on it is still open.',
    );
  });

  testWidgets('a failed read keeps the old text and offers nothing', (
    tester,
  ) async {
    await _kept(tester, null);
    expect(find.text(_kStillKept), findsOneWidget);
    expect(leadButton('Remove copy'), findsNothing);
  });

  testWidgets('the old text stands while the copies load', (tester) async {
    final rig = await _pump(
      tester,
      state: _state(doneCount: 1),
      record: [leadDoneRecordJson('k', copiesKept: 1)],
    );
    final listing = rig.bridge.listing = Completer();
    await _open(tester, rig, 'k');
    expect(find.text(_kStillKept), findsOneWidget);
    listing.complete(const LeadOk({'copies': <Object?>[]}));
    await tester.pumpAndSettle();
    expect(find.text("This task's copy was deleted. $_kAsk"), findsOneWidget);
  });

  testWidgets('a record with no kept copy does not ask', (tester) async {
    final rig = await _kept(tester, [_copy('a')], copiesKept: 0);
    expect(rig.bridge.of('list_kept_copies'), isEmpty);
  });

  testWidgets('cancelling the confirm sends nothing', (tester) async {
    final rig = await _kept(tester, [_copy('a', changedFiles: 4)]);
    await tester.tap(leadButton('Remove copy'));
    await tester.pumpAndSettle();
    expect(
      find.textContaining('The changes in 4 files are lost for good.'),
      findsOneWidget,
    );
    await tester.tap(leadButton('Cancel'));
    await tester.pumpAndSettle();
    expect(rig.bridge.of('remove_kept_copy'), isEmpty);
  });

  testWidgets('confirming sends what was seen and reads both again', (
    tester,
  ) async {
    final rig = await _kept(tester, [_copy('a')]);
    final removing = rig.bridge.removing = Completer();
    await _confirm(tester, held: true);
    expect(rig.bridge.of('remove_kept_copy'), [
      {
        'kind': 'remove_kept_copy',
        'taskId': 'k',
        'copyId': 'a',
        'seen': 'seen-a',
      },
    ]);
    expect(_removeButton(tester).busy, isTrue);

    final reads = rig.bridge.reads.length;
    rig.bridge
      ..copies = []
      ..record = [leadDoneRecordJson('k')];
    removing.complete(const LeadOk({}));
    await tester.pumpAndSettle();
    expect(rig.bridge.of('list_kept_copies'), hasLength(2));
    expect(rig.bridge.reads.length, reads + 1);
    expect(leadButton('Remove copy'), findsNothing);
    final line = find.text("This task's copy was deleted. $_kAsk");
    expect(line, findsOneWidget);
    expect(Focus.of(tester.element(line)).hasPrimaryFocus, isTrue);
  });

  testWidgets('a refused removal reads the copies again', (tester) async {
    final rig = await _kept(tester, [_copy('a')]);
    rig.bridge.removal = const LeadRefused('COPY_CHANGED');
    await _confirm(tester);
    expect(rig.bridge.of('list_kept_copies'), hasLength(2));
    expect(_removeButton(tester).busy, isFalse);
  });

  testWidgets('a removal that was never sent reads nothing again', (
    tester,
  ) async {
    final rig = await _kept(tester, [_copy('a')]);
    rig.bridge.removal = const LeadUnreachable();
    await _confirm(tester);
    expect(rig.bridge.of('list_kept_copies'), hasLength(1));
    expect(_removeButton(tester).busy, isFalse);
  });

  testWidgets('an unanswered removal is watched until the copy goes', (
    tester,
  ) async {
    final rig = await _kept(tester, [_copy('a')]);
    rig.bridge.removal = const LeadUnreachable(sent: true);
    await _confirm(tester, held: true);
    await tester.pump(const Duration(seconds: 5));
    expect(_removeButton(tester).busy, isTrue);
    rig.bridge.copies = [];
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
    expect(find.text("This task's copy was deleted. $_kAsk"), findsOneWidget);
  });

  testWidgets('an unanswered removal that never ends frees the button', (
    tester,
  ) async {
    final rig = await _kept(tester, [_copy('a')]);
    rig.bridge.removal = const LeadUnreachable(sent: true);
    await _confirm(tester, held: true);
    for (var i = 0; i < 25; i++) {
      await tester.pump(const Duration(seconds: 5));
    }
    await tester.pumpAndSettle();
    expect(_removeButton(tester).busy, isFalse);
  });

  testWidgets('the record forgets the copy of a task the store dropped', (
    tester,
  ) async {
    final newer = leadDoneRecordJson('newer');
    final rig = await _pump(
      tester,
      state: _state(doneCount: 2),
      record: [newer, leadDoneRecordJson('k', copiesKept: 1)],
      copies: [_copy('a')],
    );
    await _open(tester, rig, 'k');
    // A refresh reads only the newest rows, and this one is older.
    rig.bridge
      ..copies = null
      ..record = [newer]
      ..removal = const LeadOk({'removed': 1, 'copies': <Object?>[]});
    await _confirm(tester);
    expect(find.text("This task's copy was deleted. $_kAsk"), findsOneWidget);
  });

  testWidgets('a field the user moved to keeps its focus', (tester) async {
    final typing = FocusNode();
    addTearDown(typing.dispose);
    final rig = await _kept(tester, [
      _copy('a'),
    ], above: TextField(focusNode: typing));
    final removing = rig.bridge.removing = Completer();
    await _confirm(tester, held: true);
    typing.requestFocus();
    await tester.pump();
    rig.bridge.copies = [];
    removing.complete(const LeadOk({'copies': <Object?>[]}));
    await tester.pump(const Duration(seconds: 1));
    await tester.pump(const Duration(seconds: 1));
    expect(leadButton('Remove copy'), findsNothing);
    expect(typing.hasPrimaryFocus, isTrue);
  });

  testWidgets('closing the session frees a copy in use', (tester) async {
    SessionsState sessions({required bool archived}) => SessionsState(
      projectId: 'p',
      sessions: [
        SessionEntry(
          id: 's9',
          name: 's9',
          createdAt: 0,
          lastUsedAt: 0,
          archived: archived,
          running: false,
        ),
      ],
    );
    final list = NotifierProvider<ValueController<SessionsState?>, SessionsState?>(
      () => ValueController(sessions(archived: false)),
    );
    final rig = await _kept(
      tester,
      [_copy('a', inUse: true)],
      overrides: [
        freshSessionsStateProvider.overrideWith((ref) => ref.watch(list)),
      ],
    );
    final set = rig.container.read(list.notifier).set;
    rig.bridge.copies = [_copy('a')];
    set(null);
    await tester.pumpAndSettle();
    expect(rig.bridge.of('list_kept_copies'), hasLength(1));
    set(sessions(archived: true));
    await tester.pumpAndSettle();
    expect(_removeButton(tester).onPressed, isNotNull);
    expect(find.textContaining('still open'), findsNothing);
  });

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
