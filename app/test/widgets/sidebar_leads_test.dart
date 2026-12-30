// The LEADS section: one row per warm project Lead, between NEEDS YOU and
// SESSIONS, with a row menu.
import 'package:antgrid/design/ab_carbon.dart';
import 'package:antgrid/lead/lead_strings.dart';
import 'package:antgrid/lead/open_lead.dart' show OpenLeadSession;
import 'package:antgrid/providers/open_target_session.dart'
    show OpenSessionOutcome;
import 'package:antgrid/providers/visible_surface.dart';
import 'package:antgrid/widgets/lead/lead_status_bar.dart'
    show leadTasksRequestProvider;
import 'package:antgrid/models/lead_advert.dart';
import 'package:antgrid/models/lead_state.dart';
import 'package:antgrid/models/project_catalog.dart' show kLocalMachineKey;
import 'package:antgrid/providers/lead.dart' show leadStateProvider;
import 'package:antgrid/providers/lead_sidebar.dart';
import 'package:antgrid/project/project_session_registry.dart';
import 'package:antgrid/providers/project_index.dart';
import 'package:antgrid/providers/sessions.dart' show activeSessionIdProvider;
import 'package:antgrid/providers/ui_attention_providers.dart';
import 'package:antgrid/services/app_settings_service.dart';
import 'package:antgrid/widgets/carbon_status_dot.dart';
import 'package:antgrid/widgets/sidebar/sidebar_leads.dart';
import 'package:antgrid/widgets/sidebar/sidebar_needs_you.dart';
import 'package:antgrid/widgets/sidebar/sidebar_section_header.dart';
import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';

import '../helpers/prefs_test_mock.dart';
import '../helpers/test_store_overrides.dart';
import '../lead/lead_fixtures.dart';

const _member = ProjectMember(
  machineId: kLocalMachineKey,
  entryId: 'p1',
  projectId: 'p1',
  name: 'antgrid',
);

ProjectView _view() => const ProjectView(
  group: ProjectGroup(key: 'name:antgrid', name: 'antgrid', members: [_member]),
  members: [_member],
  machines: [],
  hasSessionsAnywhere: false,
  sessions: [],
  liveCount: 0,
  needsYouCount: 0,
);

LeadAdvertSummary _summary({
  LeadRunStatus status = LeadRunStatus.running,
  int tasks = 5,
  int unfinished = 4,
  int drafts = 0,
  int needsYou = 0,
  bool open = true,
}) => LeadAdvertSummary(
  open: open,
  status: status,
  sessionId: 'lead-row',
  tasks: tasks,
  drafts: drafts,
  unfinished: unfinished,
  needsYou: needsYou,
);

LeadSidebarRow _row(LeadAdvertSummary s) => LeadSidebarRow(
  entryId: 'p1',
  view: _view(),
  projectName: 'antgrid',
  summary: s,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late TestStoreOverrides stores;
  var warmed = 0;

  setUp(() async {
    useInMemoryPrefs();
    warmed = 0;
    stores = await buildTestStoreOverrides();
  });

  tearDown(() async {
    await stores.close();
  });

  Future<void> pump(
    WidgetTester tester, {
    LeadAdvertSummary? summary,
    SidebarGroupBy mode = SidebarGroupBy.date,
    bool needsYou = false,
    CarbonDensity? density,
    List<String> quietPushes = const [],
    bool stateLoaded = true,
    OpenLeadSession? opener,
    String leadStatus = 'running',
    GlobalKey<ScaffoldState>? drawerOf,
    double textScale = 1,
  }) async {
    final s = summary ?? _summary();
    final List<Override> o = [
      ...stores.overrides,
      sidebarGroupByProvider.overrideWithValue(mode),
      projectSessionProvider('p1').overrideWith((ref) async {
        warmed++;
        throw StateError('not reachable in this test');
      }),
      leadRowsProvider.overrideWithValue([_row(s)]),
      if (opener != null) leadRowOpenerProvider.overrideWithValue(opener),
      leadNeedsYouProvider.overrideWithValue([
        if (needsYou)
          const LeadNeedsYouRow(
            entryId: 'p1',
            projectName: 'antgrid',
            taskId: 't1',
            title: 'Rate limit on relay hello',
            question: 'Run a database migration?',
            since: 1,
          ),
      ]),
      leadStateProvider('p1').overrideWith(
        (ref) => Stream.value(
          stateLoaded
              ? leadStateFixture(
                  tasks: [leadTaskJson('t1', title: 'First task')],
                  lead: {
                    'sessionId': 'lead-row',
                    'tool': 'claude',
                    'status': leadStatus,
                    'concurrency': 3,
                    'workerMode': 'auto',
                    'quietPushes': quietPushes,
                  },
                )
              : null,
        ),
      ),
    ];
    await tester.pumpWidget(
      ProviderScope(
        overrides: o,
        child: MaterialApp(
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(
              context,
            ).copyWith(textScaler: TextScaler.linear(textScale)),
            child: child!,
          ),
          home: AbCarbonScope(
            density: density,
            child: Builder(
              builder: (context) {
                const nav = CarbonSideNav(
                  width: 288,
                  child: SingleChildScrollView(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        SidebarNeedsYou(),
                        SidebarLeads(),
                        SidebarSectionHeader(label: 'Sessions'),
                      ],
                    ),
                  ),
                );
                return Scaffold(
                  key: drawerOf,
                  drawer: drawerOf == null ? null : const Drawer(child: nav),
                  body: drawerOf == null ? nav : const SizedBox(),
                );
              },
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    if (drawerOf != null) {
      drawerOf.currentState!.openDrawer();
      await tester.pumpAndSettle();
    }
  }

  Future<void> openMenu(WidgetTester tester) async {
    await tester.tap(
      find.byWidgetPredicate(
        (w) =>
            w is CarbonOverflowMenu &&
            w.semanticLabel == 'Actions for antgrid orchestrator',
      ),
    );
    await tester.pumpAndSettle();
  }

  double top(WidgetTester t, String text) => t.getTopLeft(find.text(text)).dy;

  testWidgets('ORCHESTRATORS sits between NEEDS YOU and SESSIONS', (tester) async {
    await pump(tester, needsYou: true);
    expect(top(tester, 'Needs you · 1'), lessThan(top(tester, 'Orchestrators')));
    expect(top(tester, 'Orchestrators'), lessThan(top(tester, 'Sessions')));
  });

  testWidgets('an orchestrator row reads project and task count with a needs-you dot', (
    tester,
  ) async {
    await pump(tester, summary: _summary(needsYou: 1));
    expect(find.text('antgrid'), findsOneWidget);
    expect(find.text('4 open'), findsOneWidget);
    final dot = find.byType(CarbonWorkStatusDot);
    expect(dot, findsOneWidget);
    expect(
      tester.getTopLeft(dot).dx,
      lessThan(tester.getTopLeft(find.text('antgrid')).dx),
    );
  });

  testWidgets('with only work to review the row links to it, name not muted', (
    tester,
  ) async {
    await pump(tester, summary: _summary(tasks: 4, unfinished: 0));
    final link = tester.widget<CarbonLink>(find.byType(CarbonLink));
    expect(link.label, '4 to review');
    expect(tester.widget<Text>(find.text('antgrid')).style?.color, isNull);
    expect(find.text(kLeadRowNoOpenTasks), findsNothing);
  });

  testWidgets('a closed orchestrator shows the count as text, not a link', (
    tester,
  ) async {
    await pump(tester, summary: _summary(tasks: 3, unfinished: 0, open: false));
    expect(find.text('3 to review'), findsOneWidget);
    expect(find.byType(CarbonLink), findsNothing);
  });

  testWidgets('an orchestrator that closed since its advert gets no request', (
    tester,
  ) async {
    await pump(
      tester,
      summary: _summary(tasks: 4, unfinished: 0),
      leadStatus: 'closed',
      opener: (container, {required registrationId, required sessionId}) async =>
          OpenSessionOutcome.opened,
    );
    final container = ProviderScope.containerOf(
      tester.element(find.byType(SidebarLeads)),
    );
    await tester.tap(find.text('4 to review'));
    await tester.pumpAndSettle();
    expect(container.read(leadTasksRequestProvider), isNull);
  });

  testWidgets('beside open tasks no review count shows', (tester) async {
    await pump(tester, summary: _summary(tasks: 5, unfinished: 2));
    expect(find.text('2 open'), findsOneWidget);
    expect(find.textContaining('to review'), findsNothing);
    expect(find.byType(CarbonLink), findsNothing);
  });

  testWidgets('the review link opens the chat and asks for its Tasks tab', (
    tester,
  ) async {
    final opened = <String>[];
    await pump(
      tester,
      summary: _summary(tasks: 4, unfinished: 0),
      opener: (container, {required registrationId, required sessionId}) async {
        opened.add('$registrationId/$sessionId');
        return OpenSessionOutcome.opened;
      },
    );
    final container = ProviderScope.containerOf(
      tester.element(find.byType(SidebarLeads)),
    );
    await tester.tap(find.text('4 to review'));
    await tester.pumpAndSettle();
    expect(opened, ['p1/lead-row']);
    expect(container.read(leadTasksRequestProvider), 'lead-row');
    expect(container.read(pendingAgentPageProvider)?.value, isTrue);
  });

  testWidgets('a pointer over the row leaves the review link clickable', (
    tester,
  ) async {
    await pump(
      tester,
      summary: _summary(tasks: 4, unfinished: 0),
      density: CarbonDensity.compact,
    );
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    addTearDown(mouse.removePointer);
    await mouse.addPointer(location: Offset.zero);
    await mouse.moveTo(tester.getCenter(find.text('antgrid')));
    await tester.pumpAndSettle();
    expect(find.text('4 to review').hitTestable(), findsOneWidget);
  });

  testWidgets('on touch the review link has a 44pt target', (tester) async {
    await pump(
      tester,
      summary: _summary(tasks: 4, unfinished: 0),
      density: CarbonDensity.touch,
    );
    final target = find.ancestor(
      of: find.byType(CarbonLink),
      matching: find.byType(GestureDetector),
    );
    final size = tester.getSize(target.first);
    expect(size.height, greaterThanOrEqualTo(AbCarbonScope.touchTarget));
    expect(size.width, greaterThanOrEqualTo(AbCarbonScope.touchTarget));
  });

  for (final density in [CarbonDensity.compact, CarbonDensity.touch]) {
    group('at large text (${density.name})', () {
      testWidgets('the count sits under the name', (tester) async {
        await pump(tester, density: density, textScale: 2);
        final name = tester.getRect(find.text('antgrid'));
        final count = tester.getRect(find.text('4 open'));
        expect(count.top, greaterThanOrEqualTo(name.bottom));
        expect(count.left, name.left);
      });

      testWidgets('the review link sits under the name, inside the row', (
        tester,
      ) async {
        await pump(
          tester,
          summary: _summary(tasks: 4, unfinished: 0, drafts: 1),
          density: density,
          textScale: 2,
        );
        final row = tester.getRect(find.byType(CarbonSideNavLink));
        final name = tester.getRect(find.text('antgrid'));
        final drafts = tester.getRect(find.text('1 draft'));
        final link = tester.getRect(find.text('4 to review'));
        expect(drafts.top, greaterThanOrEqualTo(name.bottom));
        expect(link.top, greaterThanOrEqualTo(drafts.bottom));
        expect(link.bottom, lessThanOrEqualTo(row.bottom));
        expect(link.left, name.left);
      });

      testWidgets('the review link opens Tasks, the space beside it the chat', (
        tester,
      ) async {
        var opened = 0;
        await pump(
          tester,
          summary: _summary(tasks: 4, unfinished: 0),
          density: density,
          textScale: 2,
          opener:
              (container, {required registrationId, required sessionId}) async {
                opened++;
                return OpenSessionOutcome.opened;
              },
        );
        final container = ProviderScope.containerOf(
          tester.element(find.byType(SidebarLeads)),
        );
        final row = tester.getRect(find.byType(CarbonSideNavLink));
        final link = tester.getRect(find.text('4 to review'));
        await tester.tapAt(Offset(row.left + 4, link.center.dy));
        await tester.pumpAndSettle();
        expect(warmed, 1);
        expect(container.read(leadTasksRequestProvider), isNull);

        await tester.tap(find.text('4 to review'));
        await tester.pumpAndSettle();
        expect(opened, 1);
        expect(container.read(leadTasksRequestProvider), 'lead-row');
      });
    });
  }

  testWidgets('finished tasks and drafts read as review then drafts', (
    tester,
  ) async {
    await pump(
      tester,
      summary: _summary(tasks: 1, unfinished: 0, drafts: 3),
    );
    expect(find.text('1 to review'), findsOneWidget);
    expect(find.text('3 drafts'), findsOneWidget);
  });

  testWidgets('with no task at all the row shows no count', (tester) async {
    final handle = tester.ensureSemantics();
    await pump(tester, summary: _summary(tasks: 0, unfinished: 0));
    expect(find.text(kLeadRowNoOpenTasks), findsNothing);
    expect(find.byType(CarbonLink), findsNothing);
    expect(find.bySemanticsLabel('antgrid'), findsOneWidget);
    handle.dispose();
  });

  for (final density in [CarbonDensity.compact, CarbonDensity.touch]) {
    for (final (where, at) in [
      ('the start edge', (Rect r) => r.centerLeft + const Offset(2, 0)),
      ('the empty middle', (Rect r) => r.center),
      ('the bottom edge', (Rect r) => r.bottomCenter - const Offset(0, 2)),
    ]) {
      testWidgets('a tap on $where opens the chat (${density.name})', (
        tester,
      ) async {
        await pump(tester, density: density);
        expect(warmed, 0);
        await tester.tapAt(at(tester.getRect(find.byType(CarbonSideNavLink))));
        await tester.pumpAndSettle();
        // Opening the chat warms the project first.
        expect(warmed, 1);
        expect(find.text('First task'), findsNothing);
      });
    }
  }

  testWidgets('a tap on the count opens the chat', (tester) async {
    await pump(tester);
    await tester.tap(find.text('4 open'));
    await tester.pumpAndSettle();
    expect(warmed, 1);
  });

  testWidgets('Enter on the focused row opens the chat', (tester) async {
    await pump(tester, density: CarbonDensity.compact);
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(warmed, 1);
  });

  testWidgets('the row is current only while its chat is on screen', (
    tester,
  ) async {
    await pump(tester);
    bool current() => tester
        .widget<CarbonSideNavLink>(find.byType(CarbonSideNavLink))
        .current;
    final container = ProviderScope.containerOf(
      tester.element(find.byType(SidebarLeads)),
    );
    expect(current(), isFalse);
    container.read(activeSessionIdProvider.notifier).set('lead-row');
    container
        .read(workbenchSurfaceProvider.notifier)
        .set(WorkbenchSurface.workspace);
    await tester.pumpAndSettle();
    expect(current(), isTrue);
    container
        .read(workbenchSurfaceProvider.notifier)
        .set(WorkbenchSurface.scheduler);
    await tester.pumpAndSettle();
    expect(current(), isFalse);
  });

  testWidgets('opening from the phone drawer closes it', (tester) async {
    final scaffold = GlobalKey<ScaffoldState>();
    await pump(tester, density: CarbonDensity.touch, drawerOf: scaffold);
    expect(scaffold.currentState!.isDrawerOpen, isTrue);
    await tester.tap(find.text('antgrid'));
    await tester.pumpAndSettle();
    expect(warmed, 1);
    expect(scaffold.currentState!.isDrawerOpen, isFalse);
  });

  testWidgets('names line up with and without a needs-you dot', (tester) async {
    await pump(tester);
    final plain = tester.getTopLeft(find.text('antgrid')).dx;
    await pump(tester, summary: _summary(needsYou: 1));
    expect(tester.getTopLeft(find.text('antgrid')).dx, plain);
  });

  testWidgets('drafts join the count', (tester) async {
    await pump(tester, summary: _summary(tasks: 2, unfinished: 2, drafts: 1));
    expect(find.text('2 open · 1 draft'), findsOneWidget);
  });

  testWidgets('an orchestrator with only a draft reads as a draft, not Done', (
    tester,
  ) async {
    await pump(
      tester,
      summary: _summary(tasks: 0, unfinished: 0, drafts: 1),
    );
    expect(find.text('1 draft'), findsOneWidget);
    expect(find.textContaining('Done'), findsNothing);
  });

  testWidgets('the ORCHESTRATORS section hides in project grouping', (tester) async {
    await pump(tester, mode: SidebarGroupBy.project);
    expect(find.text('Orchestrators'), findsNothing);
    expect(find.text('antgrid'), findsNothing);
  });

  testWidgets('the row menu offers Open orchestrator, Pause the orchestrator and Close orchestrator', (
    tester,
  ) async {
    await pump(tester);
    await tester.tap(
      find.byWidgetPredicate(
        (w) =>
            w is CarbonOverflowMenu &&
            w.semanticLabel == 'Actions for antgrid orchestrator',
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text(kLeadMenuOpen), findsOneWidget);
    expect(find.text(kLeadMenuPause), findsOneWidget);
    expect(find.text(kLeadMenuClose), findsOneWidget);
  });

  testWidgets('a stopped orchestrator offers no Pause or Resume in its row menu', (
    tester,
  ) async {
    await pump(tester, summary: _summary(status: LeadRunStatus.stopped));
    await openMenu(tester);
    expect(find.text(kLeadMenuOpen), findsOneWidget);
    expect(find.text(kLeadMenuPause), findsNothing);
    expect(find.text(kLeadMenuResume), findsNothing);
    expect(find.text(kLeadMenuClose), findsOneWidget);
  });

  testWidgets('the row menu ticks what the orchestrator notifies, between Pause and '
      'Close', (tester) async {
    await pump(tester, quietPushes: const ['worker_exited']);
    await openMenu(tester);

    final menu = tester.widget<CarbonOverflowMenu>(
      find.byWidgetPredicate(
        (w) =>
            w is CarbonOverflowMenu &&
            w.semanticLabel == 'Actions for antgrid orchestrator',
      ),
    );
    final ticks = {
      for (final g in menu.entries.whereType<CarbonMenuGroup>())
        for (final i in g.children.whereType<CarbonMenuCheckItem>())
          i.label: i.checked,
    };
    expect(ticks, {kLeadNotifyDone: true, kLeadNotifyAgentExit: false});
    expect(find.text(kLeadNotifyMe), findsOneWidget);
    expect(find.text(kLeadNotifyDone), findsOneWidget);
    expect(find.text(kLeadNotifyAgentExit), findsOneWidget);
    expect(find.text(kLeadNotifyAlwaysNote), findsOneWidget);
    expect(top(tester, kLeadMenuPause), lessThan(top(tester, kLeadNotifyMe)));
    expect(
      top(tester, kLeadNotifyAlwaysNote),
      lessThan(top(tester, kLeadMenuClose)),
    );
  });

  testWidgets('opening the row menu warms the project for its ticks', (
    tester,
  ) async {
    await pump(tester, stateLoaded: false);
    expect(warmed, 0);
    await openMenu(tester);
    expect(warmed, 1);
    expect(find.text(kLeadNotifyMe), findsNothing);
    expect(find.text(kLeadMenuClose), findsOneWidget);
  });

  test('a tick changes its own kind and keeps the other', () {
    const both = (done: true, exited: true);
    expect(leadQuietKindsAfter(both, LeadQuietPushKind.done, false), ['done']);
    expect(
      leadQuietKindsAfter(
        (done: false, exited: true),
        LeadQuietPushKind.workerExited,
        false,
      ),
      ['done', 'worker_exited'],
    );
    expect(
      leadQuietKindsAfter(
        (done: false, exited: false),
        LeadQuietPushKind.done,
        true,
      ),
      ['worker_exited'],
    );
  });
}
