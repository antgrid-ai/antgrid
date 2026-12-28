// The workspace's Tasks tab: what it shows, where it keeps the user's place and
// where keyboard focus goes.
import 'package:antgrid/lead/lead_strings.dart';
import 'package:antgrid/lead/lead_tasks_strings.dart';
import 'package:antgrid/lead/lead_tasks_tab.dart';
import 'package:antgrid/lead/lead_ui_api.dart';
import 'package:antgrid/models/lead_state.dart';
import 'package:antgrid/models/lead_tasks_view.dart';
import 'package:antgrid/models/workspace_view.dart';
import 'package:antgrid/navigation/back_intent.dart';
import 'package:antgrid/project/project_session.dart';
import 'package:antgrid/project/project_session_registry.dart';
import 'package:antgrid/providers/agent_transport.dart';
import 'package:antgrid/providers/sessions.dart' show activeSessionIdProvider;
import 'package:antgrid/providers/visible_surface.dart';
import 'package:antgrid/widgets/lead/lead_task_panel.dart';
import 'package:antgrid/widgets/lead/lead_tasks_tab_view.dart';
import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';

import '../../helpers/carbon_fonts.dart';
import '../../helpers/fake_agent_transport.dart';
import '../../helpers/fake_project_session.dart';
import '../../helpers/prefs_test_mock.dart';
import '../../lead/lead_fixtures.dart';
import 'lead_tasks_tab_harness.dart';

const _desktop = Size(1280, 800);
const _phone = Size(390, 844);

/// A task list long enough to scroll, with a closed group under it.
LeadStateModel _long({List<Map<String, Object?>>? decisions}) =>
    leadStateFixture(
      tasks: [
        for (var i = 0; i < 24; i++)
          leadTaskJson('w$i', title: 'Working $i', order: i + 1),
        for (var i = 0; i < 24; i++)
          leadTaskJson(
            'c$i',
            title: 'Closed $i',
            state: 'cancelled',
            order: 100 + i,
            finishedAt: leadAt(9, i),
          ),
      ],
      decisions: decisions,
    );

List<Map<String, Object?>> _manyDecisions() => [
  for (var i = 0; i < 30; i++)
    leadDecisionJson('d$i', text: 'Choice $i', scope: 'project', taskId: null),
];

typedef _Rig = ({
  ProviderContainer container,
  void Function(LeadStateModel?) frame,
  FocusNode outside,
});

Future<_Rig> _pump(
  WidgetTester tester, {
  LeadStateModel? state,
  bool loading = false,
  Size size = _desktop,
  WorkspaceView visible = WorkspaceView.tasks,
  String? sessionId = 's1',
  List<Override> overrides = const [],
}) async {
  final outside = FocusNode(debugLabel: 'outside');
  addTearDown(outside.dispose);
  final rig = await pumpLeadTasksTab(
    tester,
    state: loading ? null : (state ?? leadStateFixture()),
    size: size,
    now: DateTime(2026, 12, 12, 11, 2),
    sessionId: sessionId,
    visible: visible,
    overrides: overrides,
    above: Focus(focusNode: outside, child: const SizedBox(height: 1)),
  );
  await _settle(tester);
  return (container: rig.container, frame: rig.frame, outside: outside);
}

/// Not pumpAndSettle: the loading indicator never stops.
Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 6; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

LeadTasksTabController _tab(_Rig rig, [String id = 's1']) =>
    rig.container.read(leadTasksTabProvider(id).notifier);

LeadTasksTabState _tabState(_Rig rig, [String id = 's1']) =>
    rig.container.read(leadTasksTabProvider(id));

Finder _header(LeadTaskGroup g, int n) => find.byWidgetPredicate(
  (w) => w is CarbonInteraction && w.label == leadGroupHeader(g, n),
);

Finder _switch(String label) => find.descendant(
  of: find.byType(CarbonContentSwitcher<LeadTasksSide>),
  matching: find.text(label),
);

/// The scroll view on screen: the list's, or the open task's.
Finder get _scrollView => find.byType(SingleChildScrollView).hitTestable();

ScrollPosition _offset(WidgetTester tester) => tester
    .state<ScrollableState>(
      find.descendant(of: _scrollView, matching: find.byType(Scrollable)).first,
    )
    .position;

FocusNode? get _focus => FocusManager.instance.primaryFocus;

/// Whether keyboard focus is somewhere in the tab.
bool _inTab() {
  final context = _focus?.context;
  return context != null &&
      context.findAncestorWidgetOfExactType<LeadTasksTabView>() != null;
}

bool _back(_Rig rig) =>
    rig.container.read(backHandlerRegistryProvider).dispatch();

FocusNode _rowFocus(WidgetTester tester, String title) =>
    Focus.of(tester.element(find.text(title)));

void main() {
  setUpAll(loadCarbonFonts);

  testWidgets('with no session there is nothing', (tester) async {
    await _pump(tester, sessionId: null);
    expect(find.byType(CarbonContentSwitcher<LeadTasksSide>), findsNothing);
    expect(find.byType(CarbonLoading), findsNothing);
  });

  testWidgets('before the first state it shows that it is loading', (
    tester,
  ) async {
    final rig = await _pump(tester, loading: true);
    expect(find.byType(CarbonLoading), findsOneWidget);
    expect(find.byType(CarbonContentSwitcher<LeadTasksSide>), findsNothing);
    rig.frame(leadStateFixture());
    await _settle(tester);
    expect(find.byType(CarbonLoading), findsNothing);
    expect(find.text('Search debounce'), findsOneWidget);
  });

  testWidgets('the switcher moves between the two lists, with no way to close', (
    tester,
  ) async {
    await _pump(tester, state: _long(decisions: _manyDecisions()));
    expect(find.text('Working 0').hitTestable(), findsOneWidget);
    expect(find.text('Choice 0').hitTestable(), findsNothing);
    await tester.tap(_switch(kLeadDecisionsTitle));
    await _settle(tester);
    expect(find.text('Choice 0').hitTestable(), findsOneWidget);
    expect(find.text('Working 0').hitTestable(), findsNothing);
    expect(
      find.byWidgetPredicate(
        (w) => w is CarbonIcon && w.icon == CarbonIcons.close,
      ),
      findsNothing,
    );
  });

  testWidgets('the list and its scrollbar span the whole tab', (tester) async {
    await _pump(tester, state: _long());
    final view = tester.getRect(_scrollView);
    expect((view.left, view.right), (0.0, _desktop.width));
    final group = tester.getRect(_header(LeadTaskGroup.working, 24));
    expect(group.width, _desktop.width - 2 * CarbonSpacing.spacing05);
    // The switcher alone keeps to its own width on desktop.
    expect(
      tester.getSize(find.byType(CarbonContentSwitcher<LeadTasksSide>)).width,
      lessThan(_desktop.width / 2),
    );
  });

  testWidgets('each side keeps its own place', (tester) async {
    await _pump(tester, state: _long(decisions: _manyDecisions()));
    _offset(tester).jumpTo(300);
    await tester.pump();
    await tester.tap(_switch(kLeadDecisionsTitle));
    await _settle(tester);
    expect(_offset(tester).pixels, 0);
    _offset(tester).jumpTo(150);
    await tester.pump();
    await tester.tap(_switch(kLeadTasksAria));
    await _settle(tester);
    expect(_offset(tester).pixels, 300);
    await tester.tap(_switch(kLeadDecisionsTitle));
    await _settle(tester);
    expect(_offset(tester).pixels, 150);
  });

  testWidgets('a task opens over the list, and Back finds it as it was left', (
    tester,
  ) async {
    await _pump(tester, state: _long());
    await tester.tap(_header(LeadTaskGroup.working, 24));
    await _settle(tester);
    await tester.tap(_header(LeadTaskGroup.closed, 24));
    await _settle(tester);
    _offset(tester).jumpTo(100);
    await tester.pump();

    await tester.tap(find.text('Closed 10'));
    await _settle(tester);
    expect(find.byType(LeadTaskPanel), findsOneWidget);
    expect(leadButton(kLeadBackToTasks), findsOneWidget);
    expect(find.text('Closed 11').hitTestable(), findsNothing);
    expect(
      find.byType(CarbonContentSwitcher<LeadTasksSide>).hitTestable(),
      findsNothing,
    );
    expect(tester.getRect(find.byType(LeadTaskPanel)).width, _desktop.width);

    await tester.tap(leadButton(kLeadBackToTasks));
    await _settle(tester);
    expect(find.byType(LeadTaskPanel), findsNothing);
    expect(_offset(tester).pixels, 100);
    expect(find.text('Working 0'), findsNothing, reason: 'still folded');
    expect(find.text('Closed 11'), findsOneWidget, reason: 'still unfolded');
  });

  testWidgets('a hidden list takes no keyboard focus', (tester) async {
    final rig = await _pump(tester);
    _tab(rig).openTask('t1');
    await _settle(tester);
    for (var i = 0; i < 30; i++) {
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
      expect(
        _focus?.context?.findAncestorWidgetOfExactType<Offstage>()?.offstage,
        isNot(true),
      );
    }
  });

  testWidgets('Escape on an open task goes back to the list', (tester) async {
    final rig = await _pump(tester);
    _tab(rig).openTask('t1', takeFocus: true);
    await _settle(tester);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await _settle(tester);
    expect(find.byType(LeadTaskPanel), findsNothing);
    expect(_tabState(rig).taskId, isNull);
  });

  testWidgets('system back closes the open task, and only that', (
    tester,
  ) async {
    final rig = await _pump(tester, size: _phone);
    expect(_back(rig), isFalse);
    _tab(rig).openTask('t1');
    await _settle(tester);
    expect(_back(rig), isTrue);
    await _settle(tester);
    expect(find.byType(LeadTaskPanel), findsNothing);
    expect(_back(rig), isFalse);
  });

  testWidgets('system back leaves a task alone while another tab shows', (
    tester,
  ) async {
    final rig = await _pump(tester);
    _tab(rig).openTask('t1');
    await _settle(tester);
    rig.container
        .read(visibleWorkspaceViewProvider.notifier)
        .set(WorkspaceView.files);
    // Before the tab rebuilds: the press has to re-check for itself.
    expect(_back(rig), isFalse);
    await _settle(tester);
    expect(_back(rig), isFalse);
    expect(_tabState(rig).taskId, 't1');
  });

  testWidgets('a task that leaves the project goes back by itself', (
    tester,
  ) async {
    final rig = await _pump(tester);
    _tab(rig).openTask('t2');
    await _settle(tester);
    rig.outside.requestFocus();
    await tester.pump();
    rig.frame(leadStateFixture(tasks: [leadTaskJson('t1')]));
    await _settle(tester);
    expect(find.byType(LeadTaskPanel), findsNothing);
    expect(_tabState(rig).taskId, isNull);
    expect(_focus, rig.outside, reason: 'the user was elsewhere');
  });

  testWidgets('nothing typed or open crosses to another task or session', (
    tester,
  ) async {
    final rig = await _pump(tester);
    _tab(rig).openTask('t1');
    await _settle(tester);
    await tester.enterText(find.byType(EditableText), 'open a pull request');
    _tab(rig).openTask('t2');
    await _settle(tester);
    expect(find.text('open a pull request'), findsNothing);

    await tester.tap(find.bySemanticsLabel(RegExp('^Task menu')));
    await _settle(tester);
    await tester.tap(find.text(kLeadRename));
    await _settle(tester);
    expect(find.byType(EditableText), findsNWidgets(2));
    _tab(rig).openTask('t1');
    await _settle(tester);
    expect(find.byType(EditableText), findsOneWidget);

    await tester.enterText(find.byType(EditableText), 'merge it');
    _tab(rig, 's2').openTask('t1');
    rig.container.read(activeSessionIdProvider.notifier).set('s2');
    await _settle(tester);
    expect(find.byType(LeadTaskPanel), findsOneWidget);
    expect(find.text('merge it'), findsNothing);
  });

  testWidgets('each session comes back where it was left', (tester) async {
    final rig = await _pump(tester, state: _long());
    _offset(tester).jumpTo(250);
    await tester.pump();
    rig.container.read(activeSessionIdProvider.notifier).set('s2');
    await _settle(tester);
    expect(_offset(tester).pixels, 0);
    rig.container.read(activeSessionIdProvider.notifier).set('s1');
    await _settle(tester);
    expect(_offset(tester).pixels, 250);
  });

  testWidgets('a reconnect does not lose the place in the list', (
    tester,
  ) async {
    final rig = await _pump(tester, state: _long());
    _offset(tester).jumpTo(250);
    await tester.pump();
    rig.frame(null);
    await _settle(tester);
    rig.frame(_long());
    await _settle(tester);
    expect(_offset(tester).pixels, 250);
  });

  group('a jump to a group', () {
    Future<void> atTop(WidgetTester tester, _Rig rig) async {
      await tester.pumpAndSettle();
      final head = _header(LeadTaskGroup.closed, 24);
      expect(
        tester.getTopLeft(head).dy,
        closeTo(tester.getTopLeft(_scrollView).dy, 1),
      );
      expect(find.text('Closed 23').hitTestable(), findsOneWidget);
      expect(_tabState(rig).jumpTo, isNull);
    }

    testWidgets('unfolds it and brings its header to the top', (tester) async {
      final rig = await _pump(tester, state: _long());
      _tab(rig).showList(jumpTo: LeadTaskGroup.closed);
      await atTop(tester, rig);
    });

    testWidgets('waits for the list while there is no state', (tester) async {
      final rig = await _pump(tester, loading: true);
      _tab(rig).showList(jumpTo: LeadTaskGroup.closed);
      await _settle(tester);
      expect(_tabState(rig).jumpTo, LeadTaskGroup.closed);
      rig.frame(_long());
      await atTop(tester, rig);
    });

    testWidgets('works from an open task', (tester) async {
      final rig = await _pump(tester, state: _long());
      _tab(rig).openTask('w0');
      await _settle(tester);
      _tab(rig).showList(jumpTo: LeadTaskGroup.closed);
      await atTop(tester, rig);
    });

    testWidgets('works from the Decisions side', (tester) async {
      final rig = await _pump(tester, state: _long());
      await tester.tap(_switch(kLeadDecisionsTitle));
      await _settle(tester);
      _tab(rig).showList(jumpTo: LeadTaskGroup.closed);
      await atTop(tester, rig);
    });
  });

  group('keyboard focus', () {
    testWidgets('moves in when the tab is asked for, once', (tester) async {
      final rig = await _pump(tester);
      rig.outside.requestFocus();
      await tester.pump();
      _tab(rig).showList(takeFocus: true);
      await _settle(tester);
      expect(_inTab(), isTrue);
      expect(_tabState(rig).takeFocus, isFalse);
      rig.outside.requestFocus();
      await _settle(tester);
      expect(_focus, rig.outside);
    });

    testWidgets('waits until the tab is the one on screen', (tester) async {
      final rig = await _pump(tester, visible: WorkspaceView.files);
      rig.outside.requestFocus();
      await tester.pump();
      _tab(rig).showList(takeFocus: true);
      await _settle(tester);
      expect(_focus, rig.outside);
      rig.container
          .read(visibleWorkspaceViewProvider.notifier)
          .set(WorkspaceView.tasks);
      await _settle(tester);
      expect(_inTab(), isTrue);
    });

    testWidgets('waits for the list while there is no state', (tester) async {
      final rig = await _pump(tester, loading: true);
      rig.outside.requestFocus();
      await tester.pump();
      _tab(rig).showList(takeFocus: true);
      await _settle(tester);
      expect(_focus, rig.outside);
      rig.frame(leadStateFixture());
      await _settle(tester);
      expect(_inTab(), isTrue);
    });

    testWidgets('is never taken by a change of session', (tester) async {
      final rig = await _pump(tester);
      _tab(rig, 's2').openTask('t1');
      rig.outside.requestFocus();
      await tester.pump();
      rig.container.read(activeSessionIdProvider.notifier).set('s2');
      await _settle(tester);
      expect(find.byType(LeadTaskPanel), findsOneWidget);
      expect(_focus, rig.outside);
    });

    testWidgets('goes to the task page and back to the row it came from', (
      tester,
    ) async {
      final rig = await _pump(tester);
      final row = _rowFocus(tester, 'Search debounce')..requestFocus();
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await _settle(tester);
      expect(_tabState(rig).taskId, 't4');
      expect(_focus?.debugLabel, 'lead task page');
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await _settle(tester);
      expect(find.byType(LeadTaskPanel), findsNothing);
      expect(_focus, row);
    });

    testWidgets('stays in the tab when the row is gone on the way back', (
      tester,
    ) async {
      final rig = await _pump(tester);
      _rowFocus(tester, 'Search debounce').requestFocus();
      await tester.pump();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await _settle(tester);
      rig.frame(leadStateFixture(tasks: [leadTaskJson('t1')]));
      await _settle(tester);
      expect(find.byType(LeadTaskPanel), findsNothing);
      expect(_inTab(), isTrue);
    });

    testWidgets('is left alone on a phone', (tester) async {
      final rig = await _pump(tester, size: _phone);
      rig.outside.requestFocus();
      await tester.pump();
      _tab(rig).openTask('t1', takeFocus: true);
      await _settle(tester);
      expect(_focus, rig.outside);
      expect(_tabState(rig).takeFocus, isFalse);
    });
  });

  testWidgets('Answer it goes to the chat and leaves the task open', (
    tester,
  ) async {
    final rig = await _pump(tester);
    _tab(rig).openTask('t1');
    await _settle(tester);
    await tester.ensureVisible(find.text(kLeadAnswerIt));
    await tester.tap(find.text(kLeadAnswerIt));
    await _settle(tester);
    expect(rig.container.read(leadRevealApprovalProvider), 'a1');
    expect(rig.container.read(pendingAgentPageProvider)?.value, isTrue);
    expect(find.byType(LeadTaskPanel), findsOneWidget);
  });

  testWidgets('From the project on a task page shows the decisions', (
    tester,
  ) async {
    final rig = await _pump(
      tester,
      state: leadStateFixture(
        decisions: [
          leadDecisionJson('p1', text: 'Use spaces', scope: 'project', taskId: null),
        ],
      ),
    );
    _tab(rig).openTask('t1');
    await _settle(tester);
    await tester.tap(leadButton(leadDecisionsLink(here: 0, project: 1)));
    await _settle(tester);
    await tester.tap(find.text(leadDecisionsFromProject(1)));
    await _settle(tester);
    expect(find.byType(LeadTaskPanel), findsNothing);
    expect(find.text('Use spaces').hitTestable(), findsOneWidget);
  });

  testWidgets('phone: the switcher spans the tab and targets are 44pt', (
    tester,
  ) async {
    final rig = await _pump(tester, size: _phone);
    final switcher = tester.getRect(
      find.byType(CarbonContentSwitcher<LeadTasksSide>),
    );
    expect(switcher.width, _phone.width - 2 * CarbonSpacing.spacing05);
    expect(switcher.height, greaterThanOrEqualTo(44));
    expect(
      tester.getSize(_header(LeadTaskGroup.working, 2)).height,
      greaterThanOrEqualTo(44),
    );
    _tab(rig).openTask('t1');
    await _settle(tester);
    final back = tester.getSize(leadButton(kLeadBackToTasks));
    expect(back.width, greaterThanOrEqualTo(44));
    expect(back.height, greaterThanOrEqualTo(44));
  });

  testWidgets('the Tasks tab on screen keeps pushes quiet, hidden it does not', (
    tester,
  ) async {
    useInMemoryPrefs();
    final transport = FakeAgentTransport();
    final ProjectSession session = (await tester.runAsync(
      () => newFakeProjectSession(transport),
    ))!;
    addTearDown(session.close);
    final rig = await _pump(
      tester,
      visible: WorkspaceView.files,
      overrides: [
        selectedRegistrationIdProvider.overrideWithValue('p'),
        projectSessionProvider('p').overrideWith((ref) => session),
      ],
    );
    List<Object?> sent() => [
      for (final m in transport.sent)
        if (m['type'] == 'lead:request' &&
            (m['action'] as Map)['kind'] == 'view')
          (m['action'] as Map)['visible'],
    ];
    expect(sent(), isEmpty);
    rig.container
        .read(visibleWorkspaceViewProvider.notifier)
        .set(WorkspaceView.tasks);
    await _settle(tester);
    expect(sent(), [true]);
    rig.container
        .read(visibleWorkspaceViewProvider.notifier)
        .set(WorkspaceView.files);
    await _settle(tester);
    expect(sent(), [true, false]);
    // Lets the unanswered requests time out before the test ends.
    for (var i = 0; i < 3; i++) {
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      await tester.pump(const Duration(seconds: 20));
    }
  });

  testWidgets('Up next rows are in place, and the offset kept, on every return', (
    tester,
  ) async {
    final state = leadStateFixture(
      tasks: [
        for (var i = 0; i < 24; i++)
          leadTaskJson('w$i', title: 'Working $i', order: i + 1),
      ],
      todos: leadTodosJson(
        items: [
          for (var i = 0; i < 12; i++)
            leadTodoItemJson('b$i', title: 'Queued $i', position: i + 1),
        ],
      ),
    );
    final rig = await _pump(tester, state: state);
    final max = _offset(tester).maxScrollExtent;
    _offset(tester).jumpTo(max);
    await _settle(tester);
    final row = tester.getRect(find.text('Queued 11'));
    final active = rig.container.read(activeSessionIdProvider.notifier);
    for (var visit = 0; visit < 2; visit++) {
      active.set('s2');
      await _settle(tester);
      active.set('s1');
      await tester.pump();
      expect(tester.getRect(find.text('Queued 11')), row);
      await tester.pump(const Duration(seconds: 2));
      expect(_offset(tester).pixels, max);
    }
  });

  testWidgets('a project with no state animates nothing while hidden', (
    tester,
  ) async {
    await _pump(tester, loading: true, visible: WorkspaceView.files);
    expect(tester.binding.hasScheduledFrame, isFalse);
  });

  testWidgets('an unsent message survives the phone leaving the page', (
    tester,
  ) async {
    final rig = await _pump(tester, size: _phone);
    _tab(rig).openTask('t1');
    await _settle(tester);
    await tester.enterText(find.byType(EditableText), 'open a pull request');
    final active = rig.container.read(activeSessionIdProvider.notifier);
    active.set(null);
    await _settle(tester);
    expect(find.byType(LeadTaskPanel), findsNothing);
    active.set('s1');
    await _settle(tester);
    expect(find.text('open a pull request'), findsOneWidget);

    await tester.tap(
      find.byWidgetPredicate(
        (w) => w is CarbonIcon && w.icon == CarbonIcons.send,
      ),
    );
    await _settle(tester);
    active.set(null);
    await _settle(tester);
    active.set('s1');
    await _settle(tester);
    expect(find.text('open a pull request'), findsNothing);
  });
}
