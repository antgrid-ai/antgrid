// A finished task's changed files and one file's diff, through the real Tasks
// tab. Only the bridge's replies are made up.
import 'dart:async';

import 'package:antgrid/design/ab_carbon.dart';
import 'package:antgrid/design/ab_theme.dart';
import 'package:antgrid/lead/lead_strings.dart';
import 'package:antgrid/lead/lead_tasks_tab.dart';
import 'package:antgrid/lead/lead_ui_api.dart';
import 'package:antgrid/models/lead_state.dart';
import 'package:antgrid/navigation/back_intent.dart';
import 'package:antgrid/widgets/carbon_diff_stat.dart';
import 'package:antgrid/widgets/diff_viewer.dart';
import 'package:antgrid/widgets/lead/lead_changed_files.dart';
import 'package:antgrid/widgets/lead/lead_row_press.dart';
import 'package:antgrid/widgets/lead/lead_task_panel.dart';
import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../helpers/carbon_fonts.dart';
import '../../lead/lead_fixtures.dart';
import 'lead_row_states.dart';
import 'lead_tasks_tab_harness.dart';

const _patch =
    'diff --git a/x b/x\n--- a/x\n+++ b/x\n'
    '@@ -1,2 +1,2 @@\n keep\n--- an SQL comment\n+++counter;\n'
    'diff --git a/x b/x\n--- a/x\n+++ b/x\n'
    '@@ -40 +40,2 @@\n later\n+appended\n';

Map<String, Object?> _file(
  String id,
  String path, {
  String status = 'M',
  String? oldPath,
  bool binary = false,
}) => <String, dynamic>{
  'id': id,
  'path': path,
  'status': status,
  'additions': binary ? 0 : 12,
  'deletions': binary ? 0 : 3,
  'oldPath': ?oldPath,
  if (binary) 'binary': true,
};

final _files = [
  _file('a', 'src/hooks.ts'),
  _file('b', 'bridge/tests/hooks.test.ts'),
  _file('c', 'docs/new-name.md', status: 'R', oldPath: 'docs/old-name.md'),
  _file('d', 'app/logo.png', status: 'A', binary: true),
  _file('e', 'gone.ts', status: 'D'),
  _file('f', 'last.ts'),
];

class _Bridge {
  List<Map<String, Object?>> files = _files;
  int notListed = 0;
  LeadOutcome? listOutcome;
  LeadOutcome? diffOutcome;
  Completer<void>? holdList;
  Completer<void>? holdDiff;
  String patch = _patch;
  bool truncated = false;
  List<Map<String, Object?>> record = const [];
  final asked = <Map<String, Object?>>[];

  int count(String kind) => asked.where((a) => a['kind'] == kind).length;

  Future<LeadOutcome> call(Map<String, Object?> a) async {
    asked.add(a);
    switch (a['kind']) {
      case 'get_changes':
        await holdList?.future;
        return listOutcome ??
            LeadOk({
              'files': [
                for (final f in files) Map<String, dynamic>.from(f),
              ],
              'totals': <String, dynamic>{
                'files': files.length + notListed,
                'additions': 128,
                'deletions': 34,
              },
              'notListed': notListed,
            });
      case 'get_change_diff':
        await holdDiff?.future;
        if (diffOutcome case final outcome?) return outcome;
        final f = files.firstWhere((f) => f['id'] == a['fileId']);
        return LeadOk({
          'path': f['path'],
          'oldPath': ?f['oldPath'],
          'diff': f['binary'] == true
              ? 'Binary files a/x and b/x differ\n'
              : f['status'] == 'R'
              ? ''
              : patch,
          if (truncated) 'truncated': true,
        });
      case 'list_done':
        return leadDonePageReply(record, a);
      default:
        return const LeadOk({});
    }
  }
}

Map<String, Object?> _changes({int files = 6, int at = 1}) => {
  'files': files,
  'additions': files == 0 ? 0 : 128,
  'deletions': files == 0 ? 0 : 34,
  'at': at,
};

LeadStateModel _state(
  Map<String, Object?>? changes, {
  int goals = 1,
  String state = 'done',
}) =>
    leadStateFixture(
      approvals: const [],
      needsYou: const [],
      workers: const [],
      doneCount: 0,
      tasks: [
        {
          ...leadTaskJson(
            't1',
            title: 'Login limits',
            state: state,
            n: goals,
            m: goals,
            areas: const [],
            newBranch: 'fix/login',
            finishedAt: leadAt(9, 12),
          ),
          'changes': ?changes,
        },
      ],
    );

Future<LeadTasksTabRig> _pump(
  WidgetTester tester,
  _Bridge bridge, {
  bool phone = false,
  LeadStateModel? state,
  int goals = 1,
  bool settle = true,
  Size? size,
  Widget? above,
}) async {
  final rig = await pumpLeadTasksTab(
    tester,
    state: state ?? _state(_changes(), goals: goals),
    size: size ?? (phone ? const Size(390, 844) : const Size(900, 700)),
    now: DateTime(2026, 12, 12, 11),
    request: bridge.call,
    above: above,
    detail: LeadTaskDetailModel.fromJson({
      ...leadDetailJson(state: 'done'),
      'goals': [
        for (var i = 1; i <= goals; i++)
          leadGoalJson('t1-g$i', title: 'Goal $i', state: 'done'),
      ],
    }),
  );
  await tester.pump();
  rig.container.read(leadTasksTabProvider('s1').notifier).openTask('t1');
  if (settle) {
    await tester.pumpAndSettle();
  } else {
    await tester.pump(const Duration(milliseconds: 100));
  }
  return rig;
}

Future<ProviderContainer> _pumpSection(
  WidgetTester tester, {
  required bool phone,
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = phone ? const Size(390, 844) : const Size(900, 700);
  addTearDown(tester.view.reset);
  final container = ProviderContainer(
    overrides: [
      focusedLeadStateProvider.overrideWithValue(_state(_changes())),
      leadRequestFnProvider.overrideWithValue(_Bridge().call),
    ],
  );
  addTearDown(container.dispose);
  container.listen(leadTasksTabProvider('s1'), (_, _) {});
  container.read(leadTasksTabProvider('s1').notifier).openTask('t1');
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        theme: buildAbTheme(),
        home: AbCarbonScope(
          density: phone ? CarbonDensity.touch : CarbonDensity.compact,
          child: const Scaffold(
            body: Padding(
              padding: EdgeInsets.all(CarbonSpacing.spacing05),
              child: LeadChangedFiles(
                sessionId: 's1',
                taskId: 't1',
                changes: LeadTaskChanges(
                  files: 6,
                  additions: 128,
                  deletions: 34,
                  at: 1,
                ),
              ),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
  return container;
}

Finder _row(String id) => find.descendant(
  of: find.byKey(ValueKey(id)),
  matching: find.byType(CarbonInteraction),
);

String? _open(LeadTasksTabRig rig) =>
    rig.container.read(leadTasksTabProvider('s1')).fileId;

Future<void> _openFile(WidgetTester tester, String id) async {
  await tester.ensureVisible(_row(id));
  await tester.pumpAndSettle();
  await tester.tap(_row(id));
  await tester.pumpAndSettle();
}

ScrollPosition _scroll(WidgetTester tester) => tester
    .state<ScrollableState>(
      find
          .descendant(
            of: find.byType(LeadTaskPanel, skipOffstage: false),
            matching: find.byType(Scrollable, skipOffstage: false),
            skipOffstage: false,
          )
          .first,
    )
    .position;

CarbonButton _button(WidgetTester tester, String label) =>
    tester.widget<CarbonButton>(leadButton(label));

void main() {
  setUpAll(loadCarbonFonts);

  for (final goals in [1, 2]) {
    testWidgets('the section shows four files with $goals goals, and folds '
        'back', (tester) async {
      final bridge = _Bridge()..notListed = 2;
      await _pump(tester, bridge, goals: goals);
      expect(find.text(kLeadChangedFilesHeading), findsOneWidget);
      expect(find.byKey(const ValueKey('d')), findsOneWidget);
      expect(find.byKey(const ValueKey('e')), findsNothing);
      expect(find.text(leadRenamedFrom('docs/old-name.md')), findsOneWidget);
      expect(find.text(kLeadFileBinary), findsOneWidget);
      expect(find.text(leadFilesNotListed(2)), findsOneWidget);
      await tester.ensureVisible(find.text(leadShowMoreFiles(2)));
      await tester.tap(find.text(leadShowMoreFiles(2)));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('f')), findsOneWidget);
      await tester.ensureVisible(find.text(kLeadShowLess));
      await tester.tap(find.text(kLeadShowLess));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('e')), findsNothing);
    });
  }

  testWidgets('an unknown change claims nothing', (tester) async {
    final bridge = _Bridge();
    await _pump(tester, bridge, state: _state(null));
    expect(find.text(kLeadChangedFilesHeading), findsNothing);
    expect(find.textContaining(kLeadNoChanges), findsNothing);
    expect(bridge.count('get_changes'), 0);
  });

  testWidgets('a task that committed nothing says so in place of its branch', (
    tester,
  ) async {
    final bridge = _Bridge();
    await _pump(tester, bridge, state: _state(_changes(files: 0)));
    expect(find.text(kLeadChangedFilesHeading), findsNothing);
    expect(find.textContaining(kLeadNoChanges), findsOneWidget);
    expect(find.textContaining('fix/login'), findsNothing);
    expect(bridge.count('get_changes'), 0);
  });

  testWidgets('the list loads, fails and is asked for again', (tester) async {
    final bridge = _Bridge()
      ..holdList = Completer<void>()
      ..listOutcome = const LeadRefused('CHANGES_FAILED');
    await _pump(tester, bridge, settle: false);
    expect(find.byType(CarbonInlineLoading), findsOneWidget);
    expect(find.text(kLeadChangesLoading), findsOneWidget);
    bridge.holdList!.complete();
    await tester.pumpAndSettle();
    expect(find.text(kLeadChangesFailed), findsOneWidget);
    bridge.listOutcome = null;
    await tester.tap(find.text(kLeadRetry));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('a')), findsOneWidget);
    expect(find.text(kLeadChangesFailed), findsNothing);
  });

  testWidgets('a list the bridge does not keep offers no retry', (tester) async {
    final bridge = _Bridge()
      ..listOutcome = const LeadRefused('CHANGES_NOT_FOUND');
    await _pump(tester, bridge);
    expect(find.text(kLeadChangesNotFound), findsOneWidget);
    expect(find.text(kLeadRetry), findsNothing);
  });

  testWidgets('a newer count reads the list again and keeps the old one if '
      'that fails', (tester) async {
    final bridge = _Bridge();
    final rig = await _pump(tester, bridge);
    bridge.listOutcome = const LeadUnreachable();
    rig.frame(_state(_changes(at: 2)));
    await tester.pumpAndSettle();
    expect(bridge.count('get_changes'), 2);
    expect(find.byKey(const ValueKey('a')), findsOneWidget);
    expect(find.text(kLeadCouldNotReach), findsOneWidget);
    // The same count again asks for nothing.
    rig.frame(_state(_changes(at: 2)));
    await tester.pumpAndSettle();
    expect(bridge.count('get_changes'), 2);
  });

  for (final phone in [false, true]) {
    final form = phone ? 'phone' : 'desktop';

    testWidgets('$form: a file opens over the page, and Next file walks the '
        'list in its order', (tester) async {
      final bridge = _Bridge();
      final rig = await _pump(tester, bridge, phone: phone);
      await _openFile(tester, 'a');
      expect(_open(rig), 'a');
      expect(find.byType(LeadTaskPanel), findsNothing, reason: 'covered');
      expect(find.text('hooks.ts'), findsOneWidget);
      expect(find.text('src'), findsOneWidget);
      expect(find.text(leadFileOf(1, 6)), findsOneWidget);
      expect(bridge.asked.last, {
        'kind': 'get_change_diff',
        'taskId': 't1',
        'fileId': 'a',
      });
      for (var i = 2; i <= 6; i++) {
        await tester.tap(leadButton(kLeadNextFile));
        await tester.pumpAndSettle();
        expect(find.text(leadFileOf(i, 6)), findsOneWidget);
      }
      expect(_open(rig), 'f');
      expect(_button(tester, kLeadNextFile).onPressed, isNull);
      await tester.tap(leadButton(kLeadBackToTask));
      await tester.pumpAndSettle();
      expect(_open(rig), isNull);
      // The last file was folded away when the diff opened.
      expect(find.byKey(const ValueKey('f')), findsOneWidget);
    });

    testWidgets('$form: system back closes the file first, and the page is '
        'where it was', (tester) async {
      final bridge = _Bridge();
      final rig = await _pump(tester, bridge, phone: phone, goals: 2);
      await tester.ensureVisible(_row('d'));
      await tester.pumpAndSettle();
      final at = _scroll(tester).pixels;
      await tester.tap(_row('d'));
      await tester.pumpAndSettle();
      bool back() => rig.container.read(backHandlerRegistryProvider).dispatch();
      expect(back(), isTrue);
      await tester.pumpAndSettle();
      expect(_open(rig), isNull);
      expect(find.byType(LeadTaskPanel), findsOneWidget);
      expect(_scroll(tester).pixels, at);
      expect(back(), isTrue);
      await tester.pumpAndSettle();
      expect(rig.container.read(leadTasksTabProvider('s1')).taskId, isNull);
    });
  }

  testWidgets('keyboard: the diff takes focus, Escape closes it and focus is '
      'back on the row', (tester) async {
    final bridge = _Bridge();
    final rig = await _pump(tester, bridge);
    await leadTabTo(tester, _row('b'));
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(_open(rig), 'b');
    expect(
      FocusManager.instance.primaryFocus?.debugLabel,
      'lead diff page',
    );
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(_open(rig), isNull);
    expect(rig.container.read(leadTasksTabProvider('s1')).taskId, 't1');
    // Enter opens the row that holds the focus, so it is that row again.
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(_open(rig), 'b');
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(rig.container.read(leadTasksTabProvider('s1')).taskId, isNull);
  });

  for (final gone in ['file', 'section', 'task']) {
    testWidgets('keyboard: with its $gone gone, closing a diff leaves the '
        'focus on the page', (tester) async {
      final bridge = _Bridge();
      final rig = await _pump(tester, bridge);
      await _openFile(tester, 'a');
      switch (gone) {
        case 'file':
          bridge
            ..files = _files.sublist(1)
            ..diffOutcome = const LeadRefused('CHANGES_NOT_FOUND');
          rig.frame(_state(_changes(files: 5, at: 2)));
        case 'section':
          rig.frame(_state(_changes(), state: 'working'));
        case 'task':
          bridge.record = [leadDoneRecordJson('t1', summary: 'Raised')];
          rig.frame(
            leadStateFixture(
              tasks: const [],
              needsYou: const [],
              approvals: const [],
              doneCount: 1,
            ),
          );
      }
      await tester.pumpAndSettle();
      expect(_open(rig), 'a');
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      final tab = leadTasksTabProvider('s1');
      expect(_open(rig), isNull);
      expect(rig.container.read(tab).taskId, 't1');
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(rig.container.read(tab).taskId, isNull);
    });
  }

  testWidgets('closing a diff leaves someone typing elsewhere alone', (
    tester,
  ) async {
    final composer = FocusNode();
    addTearDown(composer.dispose);
    final rig = await _pump(
      tester,
      _Bridge(),
      above: TextField(focusNode: composer),
    );
    await _openFile(tester, 'a');
    for (var i = 0; i < 5; i++) {
      await tester.tap(leadButton(kLeadNextFile));
      await tester.pumpAndSettle();
    }
    await tester.tap(find.byType(TextField));
    await tester.pumpAndSettle();
    await tester.tap(leadButton(kLeadBackToTask));
    await tester.pumpAndSettle();
    expect(_open(rig), isNull);
    expect(composer.hasFocus, isTrue);
    expect(find.byKey(const ValueKey('f')), findsOneWidget);
  });

  testWidgets('keyboard: Enter on the last file does nothing', (tester) async {
    final rig = await _pump(tester, _Bridge());
    await _openFile(tester, 'd');
    final next = find.descendant(
      of: leadButton(kLeadNextFile),
      matching: find.byType(CarbonInteraction),
    );
    bool focused() =>
        Focus.of(tester.element(find.descendant(
          of: next,
          matching: find.byType(GestureDetector),
        ).first)).hasPrimaryFocus;
    for (var i = 0; i < 10 && !focused(); i++) {
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
    }
    expect(focused(), isTrue);
    for (final id in ['e', 'f', 'f']) {
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pumpAndSettle();
      expect(_open(rig), id);
    }
  });

  testWidgets('a file that left the changes is said to have left them', (
    tester,
  ) async {
    final bridge = _Bridge();
    final rig = await _pump(tester, bridge);
    await _openFile(tester, 'a');
    bridge
      ..files = _files.sublist(1)
      ..diffOutcome = const LeadRefused('CHANGES_NOT_FOUND');
    rig.frame(_state(_changes(files: 5, at: 2)));
    await tester.pumpAndSettle();
    expect(find.text(kLeadFileLeftChanges), findsOneWidget);
    expect(find.text(kLeadChangesNotFound), findsNothing);
    expect(find.text(kLeadRetry), findsNothing);
  });

  testWidgets('keyboard: the diff scrolls both ways, is no tab stop, and the '
      'next file starts at its top', (tester) async {
    final bridge = _Bridge()
      ..patch =
          '@@ -1,200 +1,200 @@\n ${'wide ' * 80}\n'
          '${' line\n' * 199}';
    await _pump(tester, bridge);
    await _openFile(tester, 'a');
    ScrollPosition at(AxisDirection direction) => tester
        .state<ScrollableState>(
          find.descendant(
            of: find.byType(DiffViewer),
            matching: find.byWidgetPredicate(
              (w) => w is Scrollable && w.axisDirection == direction,
            ),
          ),
        )
        .position;
    Future<double> press(LogicalKeyboardKey key, AxisDirection axis) async {
      await tester.sendKeyEvent(key);
      await tester.pumpAndSettle();
      return at(axis).pixels;
    }

    const down = AxisDirection.down;
    const right = AxisDirection.right;
    expect(await press(LogicalKeyboardKey.arrowDown, down), greaterThan(0));
    expect(await press(LogicalKeyboardKey.arrowUp, down), 0);
    expect(await press(LogicalKeyboardKey.arrowUp, down), 0);
    final page = await press(LogicalKeyboardKey.pageDown, down);
    expect(page, greaterThan(at(down).viewportDimension / 2));
    expect(await press(LogicalKeyboardKey.pageUp, down), 0);
    expect(await press(LogicalKeyboardKey.arrowRight, right), greaterThan(0));
    expect(await press(LogicalKeyboardKey.arrowLeft, right), 0);

    for (var i = 0; i < 6; i++) {
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
      expect(
        FocusManager.instance.primaryFocus!.context!
            .findAncestorWidgetOfExactType<DiffViewer>(),
        isNull,
      );
    }
    // From a button too.
    expect(
      await press(LogicalKeyboardKey.end, down),
      at(down).maxScrollExtent,
    );
    await tester.tap(leadButton(kLeadNextFile));
    await tester.pumpAndSettle();
    expect(at(down).maxScrollExtent, greaterThan(0));
    expect(at(down).pixels, 0);
  });

  testWidgets('a small phone at twice the text size keeps the diff and Next '
      'file on screen, and the heading in whole words', (tester) async {
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    const folder =
        'app/packages/some-really-long-folder-name/another-long-folder/'
        'yet-another-one/and-more/src/widgets';
    final bridge = _Bridge()
      ..files = [
        {
          ..._file('a', '$folder/a.dart', oldPath: '$folder/old.dart'),
          'additions': 12045,
          'deletions': 10311,
        },
        _file('b', 'b.dart'),
      ];
    final changes = {..._changes(), 'additions': 12984, 'deletions': 10311};
    const size = Size(360, 640);
    await _pump(
      tester,
      bridge,
      phone: true,
      size: size,
      state: _state(changes),
    );
    final heading = find.text(kLeadChangedFilesHeading);
    final body = find.descendant(
      of: find.byKey(const ValueKey('a')),
      matching: find.text('a.dart', findRichText: true),
    );
    expect(body, findsNothing, reason: 'the folder shares the line');
    expect(
      tester.getSize(heading).height,
      lessThan(2 * 2 * 20),
      reason: 'one line',
    );
    await _openFile(tester, 'a');
    expect(tester.takeException(), isNull);
    expect(tester.getSize(find.byType(DiffViewer)).height, greaterThan(100));
    await tester.tap(leadButton(kLeadNextFile));
    await tester.pumpAndSettle();
    expect(find.text(leadFileOf(2, 2)), findsOneWidget);
  });

  testWidgets('a file row keeps its words readable on every fill', (
    tester,
  ) async {
    await _pump(tester, _Bridge());
    final c = CarbonTheme.of(tester.element(_row('c'))).colors;
    final seen = <Color>{};
    for (final id in ['b', 'c', 'd']) {
      for (final text in tester.widgetList<RichText>(
        find.descendant(
          of: _row(id),
          matching: find.byWidgetPredicate(
            (w) =>
                w is RichText &&
                RegExp('tests|Renamed|Binary').hasMatch(w.text.toPlainText()),
          ),
        ),
      )) {
        text.text.visitChildren((span) {
          if (span.style?.color case final color?) seen.add(color);
          return true;
        });
      }
    }
    expect(seen, contains(c.textSecondary));
    for (final ink in seen) {
      for (final fill in [c.layerHover01, c.layerActive01]) {
        final l = [ink.computeLuminance(), fill.computeLuminance()]..sort();
        expect((l[1] + .05) / (l[0] + .05), greaterThanOrEqualTo(4.5));
      }
    }
  });

  testWidgets('a diff of several patches shows every line of each', (
    tester,
  ) async {
    await _pump(tester, _Bridge());
    await _openFile(tester, 'a');
    for (final line in ['- an SQL comment', '++counter;', 'appended']) {
      expect(
        find.textContaining(
          line.replaceFirst(RegExp('^[-+] ?'), ''),
          findRichText: true,
        ),
        findsOneWidget,
        reason: line,
      );
    }
    expect(find.textContaining('diff --git', findRichText: true), findsNothing);
  });

  testWidgets('a diff loads, fails and is asked for again', (tester) async {
    final bridge = _Bridge()
      ..holdDiff = Completer<void>()
      ..diffOutcome = const LeadRefused('CHANGES_FAILED');
    await _pump(tester, bridge);
    await tester.tap(_row('a'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.byType(CarbonInlineLoading), findsOneWidget);
    expect(find.text(kLeadDiffLoading), findsOneWidget);
    bridge.holdDiff!.complete();
    await tester.pumpAndSettle();
    expect(find.text(kLeadChangesFailed), findsOneWidget);
    bridge.diffOutcome = null;
    await tester.tap(find.text(kLeadRetry));
    await tester.pumpAndSettle();
    expect(find.byType(DiffViewer), findsOneWidget);
  });

  testWidgets('commits git no longer has are said plainly', (tester) async {
    final bridge = _Bridge()
      ..diffOutcome = const LeadRefused('CHANGES_GONE');
    await _pump(tester, bridge);
    await _openFile(tester, 'a');
    expect(find.text(kLeadChangesGone), findsOneWidget);
    expect(find.text(kLeadRetry), findsNothing);
    expect(leadButton(kLeadBackToTask), findsOneWidget);
  });

  testWidgets('a cut diff says the rest is left out', (tester) async {
    await _pump(tester, _Bridge()..truncated = true);
    await _openFile(tester, 'a');
    expect(find.text(kLeadDiffCut), findsOneWidget);
    expect(find.byType(DiffViewer), findsOneWidget);
  });

  testWidgets('binary and rename-only files say what they are', (tester) async {
    await _pump(tester, _Bridge());
    await _openFile(tester, 'c');
    expect(find.text(leadRenamedFrom('docs/old-name.md')), findsOneWidget);
    expect(find.text(kLeadDiffRenamedOnly), findsOneWidget);
    await tester.tap(leadButton(kLeadNextFile));
    await tester.pumpAndSettle();
    expect(find.textContaining('Binary file changed'), findsOneWidget);
    expect(find.byType(CarbonButton), findsNWidgets(2), reason: 'no view file');
  });

  testWidgets('a mode change says no lines changed', (tester) async {
    await _pump(tester, _Bridge()..patch = '');
    await _openFile(tester, 'a');
    expect(find.text(kLeadDiffNoLines), findsOneWidget);
  });

  testWidgets('a task that leaves the list under an open file falls back', (
    tester,
  ) async {
    final rig = await _pump(tester, _Bridge());
    await _openFile(tester, 'a');
    rig.frame(
      leadStateFixture(tasks: const [], needsYou: const [], approvals: const []),
    );
    await tester.pumpAndSettle();
    expect(rig.container.read(leadTasksTabProvider('s1')).taskId, isNull);
    expect(find.byType(DiffViewer), findsNothing);
  });

  testWidgets('a closed task keeps its changed files', (tester) async {
    final bridge = _Bridge()
      ..record = [
        {
          ...leadDoneRecordJson('t1', summary: 'Raised'),
          'changes': _changes(),
        },
      ];
    final rig = await _pump(
      tester,
      bridge,
      state: leadStateFixture(
        tasks: const [],
        needsYou: const [],
        approvals: const [],
        doneCount: 1,
      ),
    );
    expect(find.text(kLeadChangedFilesHeading), findsOneWidget);
    await _openFile(tester, 'a');
    expect(_open(rig), 'a');
    expect(find.byType(DiffViewer), findsOneWidget);
  });

  testWidgets('a closed task that committed nothing names no branch', (
    tester,
  ) async {
    final bridge = _Bridge()
      ..record = [
        {
          ...leadDoneRecordJson('t1', summary: 'Raised'),
          'changes': _changes(files: 0),
        },
      ];
    await _pump(
      tester,
      bridge,
      state: leadStateFixture(
        tasks: const [],
        needsYou: const [],
        approvals: const [],
        doneCount: 1,
      ),
    );
    expect(find.text(kLeadNoChanges), findsOneWidget);
    expect(find.textContaining('fix/login-timeout'), findsNothing);
    expect(find.textContaining('for a new task.'), findsOneWidget);
    expect(find.textContaining('this branch'), findsNothing);
    expect(find.text(kLeadChangedFilesHeading), findsNothing);
  });

  for (final phone in [false, true]) {
    final form = phone ? 'phone' : 'desktop';
    testWidgets('$form: a file row shows hover, press and focus, and opens '
        'once', (tester) async {
      // On its own, so that opening a file does not cover the row under test.
      final container = await _pumpSection(tester, phone: phone);
      var opens = 0;
      container.listen(leadTasksTabProvider('s1'), (_, next) {
        if (next.fileId != null) opens++;
      });
      final tab = container.read(leadTasksTabProvider('s1').notifier);
      var ran = 0;
      await expectLeadRowStates(
        tester,
        _row('b'),
        phone: phone,
        acted: (how) {
          expect(opens, ++ran, reason: how);
          tab.closeFile();
        },
      );
    });
  }

  testWidgets("a row's fill reaches past its content on both sides", (
    tester,
  ) async {
    await _pump(tester, _Bridge());
    final row = tester.getRect(_row('a'));
    final fill = tester.getRect(
      find.descendant(of: _row('a'), matching: find.byType(CarbonFocusRing)),
    );
    expect(fill.left, row.left - CarbonSpacing.spacing03);
    expect(fill.right, row.right + CarbonSpacing.spacing03);
    final page = tester.getRect(find.byType(LeadTaskPanel));
    expect(fill.left, greaterThanOrEqualTo(page.left));
    expect(fill.right, lessThanOrEqualTo(page.right));
  });

  Future<void> pumpList(
    WidgetTester tester,
    Map<String, Object?>? changes, {
    Size size = const Size(900, 700),
  }) async {
    await pumpLeadTasksTab(
      tester,
      state: _state(changes),
      size: size,
      now: DateTime(2026, 12, 12, 11),
    );
    await tester.pumpAndSettle();
  }

  for (final (form, size) in [
    ('wide', const Size(900, 700)),
    ('narrow pane', const Size(640, 700)),
    ('phone', const Size(390, 844)),
  ]) {
    testWidgets('$form: a ready row shows the size and says it in words', (
      tester,
    ) async {
      final handle = tester.ensureSemantics();
      await pumpList(tester, _changes(), size: size);
      final stat = tester.getRect(find.byType(CarbonDiffStat));
      final title = tester.getRect(find.text('Login limits'));
      if (form == 'wide') {
        expect(stat.left, greaterThan(tester.getRect(find.text(kLeadOnItsBranch)).right));
        expect(stat.right, lessThan(tester.getRect(find.text(kLeadReview)).left));
      } else {
        expect(stat.top, greaterThanOrEqualTo(title.bottom));
      }
      expect(
        find.bySemanticsLabel(
          RegExp(RegExp.escape(CarbonDiffStat.describe(128, 34))),
        ),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
      handle.dispose();
    });
  }

  testWidgets('a ready row fits a large change on a small phone at twice the '
      'text size', (tester) async {
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await pumpList(tester, {
      ..._changes(),
      'additions': 12045,
      'deletions': 10311,
    }, size: const Size(360, 640));
    expect(find.byType(CarbonDiffStat), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('keyboard: the focus ring lies over the rule of a ready row', (
    tester,
  ) async {
    await pumpList(tester, _changes());
    final row = find.ancestor(
      of: find.text('Login limits'),
      matching: find.byType(CarbonInteraction),
    );
    await leadTabTo(tester, row);
    final drawn = <List<dynamic>>[];
    wrapMatcher(
      paints..everything((method, args) {
        if (method.toString().contains('draw')) drawn.add([method, ...args]);
        return true;
      }),
    ).matches(tester.renderObject(row), <Object?, Object?>{});
    expect(drawn.last.first, #drawRect);
    final paint = drawn.last.last as Paint;
    expect(paint.style, PaintingStyle.stroke);
    expect(
      paint.color.toARGB32(),
      CarbonTheme.of(tester.element(row)).colors.focus.toARGB32(),
    );
  });

  testWidgets('a group header lines its fill up with the rows under it', (
    tester,
  ) async {
    await pumpList(tester, _changes());
    Rect surface(String text) => tester.getRect(
      find
          .descendant(
            of: find.ancestor(
              of: find.textContaining(text),
              matching: find.byType(LeadRowSurface),
            ),
            matching: find.byType(CarbonFocusRing),
          )
          .first,
    );
    final header = surface(kLeadStateReady);
    final row = surface('Login limits');
    expect(header.left, row.left);
    expect(header.right, row.right);
  });

  testWidgets('a ready row with nothing committed says so', (
    tester,
  ) async {
    await pumpList(tester, _changes(files: 0));
    expect(find.text(kLeadNoChanges), findsOneWidget);
    expect(find.text(kLeadOnItsBranch), findsNothing);
    expect(find.byType(CarbonDiffStat), findsNothing);
  });

  testWidgets('a ready row without the data claims nothing', (tester) async {
    await pumpList(tester, null);
    expect(find.text(kLeadOnItsBranch), findsOneWidget);
    expect(find.text(kLeadNoChanges), findsNothing);
    expect(find.byType(CarbonDiffStat), findsNothing);
  });
}
