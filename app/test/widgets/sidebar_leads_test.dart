// The LEADS section: one row per warm project Lead, between NEEDS YOU and
// SESSIONS, with its tasks under it and a row menu.
import 'package:antgrid/design/ab_carbon.dart';
import 'package:antgrid/lead/lead_strings.dart';
import 'package:antgrid/models/lead_advert.dart';
import 'package:antgrid/models/lead_state.dart';
import 'package:antgrid/models/project_catalog.dart' show kLocalMachineKey;
import 'package:antgrid/providers/lead.dart' show leadStateProvider;
import 'package:antgrid/providers/lead_sidebar.dart';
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
  int tasks = 5,
  int unfinished = 4,
  int needsYou = 0,
  bool open = true,
}) => LeadAdvertSummary(
  open: open,
  status: LeadRunStatus.running,
  sessionId: 'lead-row',
  tasks: tasks,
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

  setUp(() async {
    useInMemoryPrefs();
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
  }) async {
    final s = summary ?? _summary();
    final List<Override> o = [
      ...stores.overrides,
      sidebarGroupByProvider.overrideWithValue(mode),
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
          leadStateFixture(
            tasks: [
              leadTaskJson('t2', title: 'Second task', order: 2),
              leadTaskJson('t1', title: 'First task', order: 1),
            ],
          ),
        ),
      ),
    ];
    await tester.pumpWidget(
      ProviderScope(
        overrides: o,
        child: MaterialApp(
          home: AbCarbonScope(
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

  double top(WidgetTester t, String text) => t.getTopLeft(find.text(text)).dy;

  testWidgets('LEADS sits between NEEDS YOU and SESSIONS', (tester) async {
    await pump(tester, needsYou: true);
    expect(top(tester, 'NEEDS YOU · 1'), lessThan(top(tester, 'LEADS')));
    expect(top(tester, 'LEADS'), lessThan(top(tester, 'SESSIONS')));
  });

  testWidgets('a lead row reads project and task count with a needs-you dot', (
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

  testWidgets('a finished lead reads Done · 1 task, muted', (tester) async {
    await pump(tester, summary: _summary(tasks: 1, unfinished: 0));
    final text = tester.widget<Text>(find.text('Done · 1 task'));
    final t = CarbonTheme.of(tester.element(find.text('Done · 1 task')));
    expect(text.style?.color, t.colors.textSecondary);
  });

  testWidgets('the lead row expands to its tasks in order', (tester) async {
    await pump(tester);
    expect(find.text('First task'), findsNothing);
    await tester.tap(find.text('antgrid'));
    await tester.pumpAndSettle();
    expect(find.text('First task'), findsOneWidget);
    expect(top(tester, 'First task'), greaterThan(top(tester, 'antgrid')));
    expect(top(tester, 'First task'), lessThan(top(tester, 'Second task')));
  });

  testWidgets('the LEADS section hides in project grouping', (tester) async {
    await pump(tester, mode: SidebarGroupBy.project);
    expect(find.text('LEADS'), findsNothing);
    expect(find.text('antgrid'), findsNothing);
  });

  testWidgets('the row menu offers Open lead, Pause the lead and Close lead', (
    tester,
  ) async {
    await pump(tester);
    await tester.tap(
      find.byWidgetPredicate(
        (w) =>
            w is CarbonOverflowMenu &&
            w.semanticLabel == 'Actions for antgrid lead',
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text(kLeadMenuOpen), findsOneWidget);
    expect(find.text(kLeadMenuPause), findsOneWidget);
    expect(find.text(kLeadMenuClose), findsOneWidget);
  });
}
