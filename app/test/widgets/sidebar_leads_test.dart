// The LEADS section: one row per warm project Lead, between NEEDS YOU and
// SESSIONS, with its tasks under it and a row menu.
import 'package:antgrid/design/ab_carbon.dart';
import 'package:antgrid/lead/lead_strings.dart';
import 'package:antgrid/models/lead_advert.dart';
import 'package:antgrid/models/lead_state.dart';
import 'package:antgrid/models/project_catalog.dart' show kLocalMachineKey;
import 'package:antgrid/providers/lead.dart' show leadStateProvider;
import 'package:antgrid/providers/lead_sidebar.dart';
import 'package:antgrid/project/project_session_registry.dart';
import 'package:antgrid/providers/project_index.dart';
import 'package:antgrid/services/app_settings_service.dart';
import 'package:antgrid/widgets/carbon_status_dot.dart';
import 'package:antgrid/widgets/sidebar/sidebar_leads.dart';
import 'package:antgrid/widgets/sidebar/sidebar_needs_you.dart';
import 'package:antgrid/widgets/sidebar/sidebar_section_header.dart';
import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/material.dart';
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
                  tasks: [
                    leadTaskJson('t2', title: 'Second task', order: 2),
                    leadTaskJson('t1', title: 'First task', order: 1),
                  ],
                  lead: {
                    'sessionId': 's-lead',
                    'tool': 'claude',
                    'status': 'running',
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
          home: AbCarbonScope(
            density: density,
            child: Scaffold(
              body: CarbonSideNav(
                width: 288,
                child: SingleChildScrollView(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: const [
                      SidebarNeedsYou(),
                      SidebarLeads(),
                      SidebarSectionHeader(label: 'Sessions'),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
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
    expect(find.text('5 tasks'), findsOneWidget);
    final dot = find.byType(CarbonWorkStatusDot);
    expect(dot, findsOneWidget);
    expect(
      tester.getTopLeft(dot).dx,
      lessThan(tester.getTopLeft(find.text('antgrid')).dx),
    );
  });

  testWidgets('a finished orchestrator reads Done · 1 task, muted', (tester) async {
    await pump(tester, summary: _summary(tasks: 1, unfinished: 0));
    final text = tester.widget<Text>(find.text('Done · 1 task'));
    final t = CarbonTheme.of(tester.element(find.text('Done · 1 task')));
    expect(text.style?.color, t.colors.textSecondary);
  });

  testWidgets('the orchestrator row expands to its tasks in order', (tester) async {
    await pump(tester);
    expect(find.text('First task'), findsNothing);
    await tester.tap(find.text('5 tasks'));
    await tester.pumpAndSettle();
    expect(find.text('First task'), findsOneWidget);
    expect(top(tester, 'First task'), greaterThan(top(tester, 'antgrid')));
    expect(top(tester, 'First task'), lessThan(top(tester, 'Second task')));
  });

  testWidgets('tapping the orchestrator name opens the chat and does not expand', (
    tester,
  ) async {
    await pump(tester);
    expect(warmed, 0);
    await tester.tap(find.text('antgrid'));
    await tester.pumpAndSettle();
    // openLeadChat warms the project; the row stays folded.
    expect(warmed, 1);
    expect(find.text('First task'), findsNothing);
  });

  testWidgets('on touch the open-chat target fills the row height', (
    tester,
  ) async {
    await pump(tester, density: CarbonDensity.touch);
    final target = find.ancestor(
      of: find.text('antgrid'),
      matching: find.byType(GestureDetector),
    );
    expect(target, findsWidgets);
    final size = tester.getSize(target.first);
    expect(size.height, greaterThanOrEqualTo(AbCarbonScope.touchTarget));
    // A tap in the row's lower edge, outside the text line, opens the chat.
    final rect = tester.getRect(target.first);
    await tester.tapAt(Offset(rect.left + 4, rect.bottom - 2));
    await tester.pumpAndSettle();
    expect(warmed, 1);
  });

  testWidgets('tapping the chevron expands without opening the chat', (
    tester,
  ) async {
    await pump(tester);
    final chevron = find.byWidgetPredicate(
      (w) => w is CarbonIcon && w.icon == CarbonIcons.chevronDown,
    );
    expect(chevron, findsOneWidget);
    await tester.tap(chevron);
    await tester.pumpAndSettle();
    expect(find.text('First task'), findsOneWidget);
  });

  testWidgets('drafts join the count', (tester) async {
    await pump(tester, summary: _summary(tasks: 2, drafts: 1));
    expect(find.text('2 tasks · 1 draft'), findsOneWidget);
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

  testWidgets('expanding an orchestrator row warms its project', (tester) async {
    await pump(tester);
    expect(warmed, 0);
    await tester.tap(find.text('5 tasks'));
    await tester.pumpAndSettle();
    expect(warmed, 1);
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

  testWidgets("a task row's spoken name includes its state", (tester) async {
    final handle = tester.ensureSemantics();
    await pump(tester, summary: _summary());
    await tester.tap(find.text('5 tasks'));
    await tester.pumpAndSettle();
    expect(
      find.bySemanticsLabel(
        'First task, ${leadStateWord(LeadTaskState.working)}',
      ),
      findsOneWidget,
    );
    handle.dispose();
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
