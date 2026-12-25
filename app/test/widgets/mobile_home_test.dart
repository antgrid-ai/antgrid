// The phone's home: the needs-you cards, then the sessions in scope arranged by
// date or by project like the desktop sidebar, with the empty states for a
// scope that hides everything and for a phone with nothing on it yet.
import 'package:antgrid/connection/supervisor_state.dart';
import 'package:antgrid/design/ab_carbon.dart';
import 'package:antgrid/models/agent_work_status.dart';
import 'package:antgrid/models/recent_session_row.dart';
import 'package:antgrid/models/session_entry.dart';
import 'package:antgrid/providers/account_agents.dart';
import 'package:antgrid/providers/account_machines.dart'
    show MachineInventoryStatus, machineInventoryStatusProvider;
import 'package:antgrid/providers/first_run.dart';
import 'package:antgrid/models/lead_advert.dart';
import 'package:antgrid/models/lead_state.dart' show LeadRunStatus;
import 'package:antgrid/providers/lead_sidebar.dart' show LeadSidebarRow, leadRowsProvider;
import 'package:antgrid/providers/machine_directory.dart';
import 'package:antgrid/providers/machine_scope.dart';
import 'package:antgrid/providers/machine_tags.dart';
import 'package:antgrid/providers/new_session_picker.dart';
import 'package:antgrid/providers/new_session_start.dart';
import 'package:antgrid/providers/project_index.dart';
import 'package:antgrid/providers/recent_sessions.dart';
import 'package:antgrid/providers/relay_connection.dart';
import 'package:antgrid/providers/session_timeline.dart';
import 'package:antgrid/providers/sessions.dart' show pendingActiveSessionIdProvider;
import 'package:antgrid/providers/supervisor_status.dart';
import 'package:antgrid/services/app_settings_service.dart';
import 'package:antgrid/widgets/machine_scope_sheet.dart';
import 'package:antgrid/widgets/mobile_home.dart';
import 'package:antgrid/widgets/needs_you_card.dart';
import 'package:antgrid/widgets/new_session/picker_sources.dart';
import 'package:antgrid/widgets/recent_sessions/starting_session_row.dart';
import 'package:antgrid/widgets/session_row.dart';
import 'package:antgrid/widgets/sidebar/sidebar_group_by_menu.dart';
import 'package:antgrid_relay_client/antgrid_relay_client.dart'
    show CryptoService;
import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';

import '../helpers/carbon_guard.dart';
import '../helpers/prefs_test_mock.dart';
import '../helpers/test_store_overrides.dart';

class _Manager extends MachineConnectionManager {
  _Manager() : super(crypto: CryptoService());

  @override
  MachineConnection? peek(String machineDeviceId) => null;
}

final _now = DateTime(2026, 12, 9, 12);

int _at({int daysAgo = 0}) =>
    DateTime(_now.year, _now.month, _now.day - daysAgo, 9)
        .millisecondsSinceEpoch;

MachineInfo _machine(String id) =>
    MachineInfo(id: id, name: id, isLocal: false, online: true);

final _onMbp = ProjectMember(
  machineId: 'mbp',
  entryId: 'mbp.p1',
  projectId: 'p1',
  name: 'antgrid',
  gitRemote: 'r/antgrid',
);
final _onStu = ProjectMember(
  machineId: 'stu',
  entryId: 'stu.p2',
  projectId: 'p2',
  name: 'antgrid',
  gitRemote: 'r/antgrid',
);

RecentSessionRow _row(ProjectMember m, String id, {int? lastUsedAt}) =>
    RecentSessionRow(
      session: SessionEntry(
        id: id,
        name: 'Session $id',
        createdAt: 0,
        lastUsedAt: lastUsedAt ?? _at(),
        archived: false,
        running: false,
      ),
      origin: RecentOrigin(
        isLocal: false,
        registrationId: m.entryId,
        projectId: m.projectId,
        machineUuid: m.machineId,
        projectName: m.name,
        deviceName: m.machineId,
      ),
    );

final _ask = _row(_onMbp, 'ask');
final _run = _row(_onStu, 'run');
const _statuses = {
  'ask': AgentWorkStatus.attention,
  'run': AgentWorkStatus.working,
};

final _machines = [_machine('mbp'), _machine('stu')];

ProjectView _view(List<RecentSessionRow> rows) => buildProjectViews(
  groups: groupProjects([_onMbp, _onStu]),
  machines: _machines,
  scopedMachineIds: {'mbp', 'stu'},
  sessions: rows,
  statusOf: (r) => _statuses[r.session.id] ?? AgentWorkStatus.done,
).single;

NeedsYouItem _askItem() => NeedsYouItem(
  row: _ask,
  status: AgentWorkStatus.attention,
  machineName: 'mbp',
  projectName: 'antgrid',
);

/// [testWidgets] on an iPhone: the binding checks foundation debug variables
/// before any tearDown runs, so the override is cleared inside the body.
void _testPhone(String description, WidgetTesterCallback body) {
  testWidgets(description, (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    try {
      await body(tester);
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });
}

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

  List<Override> overrides({
    SidebarGroupBy mode = SidebarGroupBy.date,
    List<RecentSessionRow> rows = const [],
    List<NeedsYouItem> needs = const [],
    List<ProjectView>? views,
    List<ProjectView>? inScope,
    List<MachineInfo>? machines,
    bool storedMode = false,
  }) {
    final all = views ?? [_view(rows)];
    final shown = inScope ?? all;
    final directory = machines ?? _machines;
    return [
      ...stores.overrides,
      // The stored preference itself, for the test that changes it.
      if (!storedMode) sidebarGroupByProvider.overrideWithValue(mode),
      sessionDateBucketsProvider.overrideWithValue(
        groupSessionsByDate(rows, _now),
      ),
      recentSessionsProvider.overrideWithValue(rows),
      needsYouProvider.overrideWithValue(needs),
      projectViewsProvider.overrideWithValue(all),
      inScopeProjectViewsProvider.overrideWithValue(shown),
      projectGroupByEntryProvider.overrideWithValue({
        for (final v in all)
          for (final m in v.group.members) m.entryId: v.group,
      }),
      machineShortTagsProvider.overrideWithValue(const {'mbp': 'MB', 'stu': 'ST'}),
      machineDirectoryProvider.overrideWithValue(directory),
      relayConnectionManagerProvider.overrideWithValue(_Manager()),
      for (final m in directory) ...[
        supervisorStatusProvider(
          m.id,
        ).overrideWith((_) => Stream.value(const Connected())),
        centralControlConflictProvider(
          m.id,
        ).overrideWith((_) => Stream.value(false)),
      ],
    ];
  }

  Future<ProviderContainer> pumpHome(
    WidgetTester tester,
    List<Override> o, {
    Widget home = const MobileHome(),
    Widget Function(Widget child)? around,
  }) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: o,
        child: MaterialApp(
          home: AbCarbonScope(
            child: Scaffold(body: around == null ? home : around(home)),
          ),
        ),
      ),
    );
    // Bounded pumps: the needs-you dot pulses and never settles.
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    return ProviderScope.containerOf(tester.element(find.byType(MobileHome)));
  }

  double top(WidgetTester t, Finder f) => t.getTopLeft(f).dy;

  _testPhone('leads with one needs-you row per waiting session, then the sessions', (
    tester,
  ) async {
    await pumpHome(tester, overrides(rows: [_ask, _run], needs: [_askItem()]));

    expect(find.text('Needs you · 1'), findsOneWidget);
    expect(find.text('Sessions'), findsOneWidget);
    expect(
      top(tester, find.text('Needs you · 1')),
      lessThan(top(tester, find.text('Sessions'))),
    );
    expect(find.byType(NeedsYouCard), findsNothing);
    expect(find.text('Open and respond'), findsNothing);
    // In the needs-you block above SESSIONS, and again in the list under Today.
    final names = find.text('Session ask');
    expect(names, findsNWidgets(2));
    expect(
      top(tester, names.first),
      lessThan(top(tester, find.text('Sessions'))),
    );
    expect(find.byType(SessionRow), findsNWidgets(2));
  });

  _testPhone('three waiting sessions leave the Sessions header on screen', (
    tester,
  ) async {
    final waiting = [
      for (final id in ['w1', 'w2', 'w3']) _row(_onMbp, id),
    ];
    await pumpHome(
      tester,
      overrides(
        rows: [...waiting, _run],
        needs: [
          for (final r in waiting)
            NeedsYouItem(
              row: r,
              status: AgentWorkStatus.attention,
              machineName: 'mbp',
              projectName: 'antgrid',
            ),
        ],
      ),
    );

    expect(find.text('Needs you · 3'), findsOneWidget);
    expect(top(tester, find.text('Sessions')), lessThan(844 / 2));
    final rows = find.byType(CarbonSideNavLink);
    expect(rows, findsAtLeastNWidgets(3));
    for (final id in ['w1', 'w2', 'w3']) {
      final row = find.ancestor(
        of: find.text('Session $id').first,
        matching: find.byType(CarbonSideNavLink),
      );
      expect(tester.getSize(row.first).height, greaterThanOrEqualTo(44));
    }
  });

  _testPhone('tapping a needs-you row starts opening that session', (
    tester,
  ) async {
    final container = await pumpHome(
      tester,
      overrides(rows: [_ask, _run], needs: [_askItem()]),
    );
    final seen = <String?>[];
    container.listen(pendingActiveSessionIdProvider, (_, next) => seen.add(next));

    await tester.tap(find.text('Session ask').first);
    await tester.pump(const Duration(milliseconds: 100));

    expect(seen, contains('ask'));
  });

  _testPhone('no needs-you section while nothing waits', (tester) async {
    await pumpHome(tester, overrides(rows: [_run]));

    expect(find.textContaining('Needs you'), findsNothing);
    expect(find.byType(NeedsYouCard), findsNothing);
    expect(find.text('Sessions'), findsOneWidget);
  });

  _testPhone('Date mode buckets sessions under Today and Yesterday', (
    tester,
  ) async {
    await pumpHome(
      tester,
      overrides(
        rows: [_ask, _row(_onStu, 'old', lastUsedAt: _at(daysAgo: 1))],
      ),
    );

    expect(find.bySemanticsLabel('Group sessions, by date'), findsOneWidget);
    expect(find.text('Today'), findsOneWidget);
    expect(find.text('Yesterday'), findsOneWidget);
    expect(
      top(tester, find.text('Session ask')),
      lessThan(top(tester, find.text('Session old'))),
    );
  });

  _testPhone('Project mode shows the merged project and folds on tap', (
    tester,
  ) async {
    await pumpHome(
      tester,
      overrides(mode: SidebarGroupBy.project, rows: [_ask, _run]),
    );

    expect(find.bySemanticsLabel('Group sessions, by project'), findsOneWidget);
    expect(find.text('Today'), findsNothing);
    // Two machines' copies of one repo are one row.
    expect(find.text('antgrid'), findsOneWidget);
    // Open by default: a session in it needs the user.
    expect(find.byType(SessionRow), findsNWidgets(2));

    await tester.tap(find.text('antgrid'));
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.byType(SessionRow), findsNothing);

    await tester.tap(find.text('antgrid'));
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.byType(SessionRow), findsNWidgets(2));
  });

  _testPhone('a project tap points the composer at it', (tester) async {
    final container = await pumpHome(
      tester,
      overrides(mode: SidebarGroupBy.project, rows: [_ask, _run]),
    );
    expect(container.read(selectedTargetProjectProvider), isNull);

    await tester.tap(find.text('antgrid'));
    await tester.pump(const Duration(milliseconds: 200));

    expect(container.read(selectedTargetProjectProvider)?.name, 'antgrid');
  });

  _testPhone('the group-by menu switches the list and remembers it', (
    tester,
  ) async {
    await pumpHome(tester, overrides(rows: [_ask], storedMode: true));
    expect(find.text('Today'), findsOneWidget);

    await tester.tap(find.byType(SidebarGroupByMenu));
    await tester.pumpAndSettle();
    await tester.tap(find.text('By project'));
    await tester.pumpAndSettle();

    expect(find.bySemanticsLabel('Group sessions, by project'), findsOneWidget);
    expect(find.text('Today'), findsNothing);
  });

  _testPhone('a scope that hides every project offers Show all machines', (
    tester,
  ) async {
    final container = await pumpHome(
      tester,
      overrides(inScope: const [], rows: const []),
    );
    container.read(machineScopeProvider.notifier).toggle('stu');
    await tester.pump();
    expect(container.read(machineScopeProvider).excluded, {'stu'});

    expect(find.text('No projects on the machines in scope.'), findsOneWidget);
    expect(find.text('No projects yet'), findsNothing);

    await tester.tap(find.text('Show all machines'));
    await tester.pump();

    expect(container.read(machineScopeProvider).excluded, isEmpty);
  });

  _testPhone('with no project anywhere it says so and offers the sample', (
    tester,
  ) async {
    await pumpHome(tester, [
      ...overrides(views: const []),
      accountAgentsProvider.overrideWith((_) async => const []),
      firstRunChecklistVisibleProvider.overrideWithValue(false),
      newSessionHasValidTargetProvider.overrideWithValue(false),
    ]);

    expect(find.text('No projects yet'), findsOneWidget);
    expect(find.text('Sessions'), findsNothing);
    expect(find.text('Restart bridge'), findsNothing);
    expect(find.text('Explore a sample project'), findsOneWidget);
  });

  for (final (status, copy) in [
    (MachineInventoryStatus.loading, 'Loading your machines…'),
    (MachineInventoryStatus.failed, "Couldn't load your machines"),
  ]) {
    _testPhone('a ${status.name} machine list is not called empty', (
      tester,
    ) async {
      await pumpHome(tester, [
        ...overrides(views: const []),
        machineInventoryStatusProvider.overrideWithValue(status),
      ]);

      expect(find.text(copy), findsOneWidget);
      expect(find.text('Connect a machine'), findsNothing);
      expect(find.text('No projects yet'), findsNothing);
    });
  }

  _testPhone('with no project anywhere the first-run checklist shows', (
    tester,
  ) async {
    await pumpHome(tester, [
      ...overrides(views: const []),
      pickerSourcesProvider.overrideWithValue(const <PickerSource>[]),
      accountAgentsProvider.overrideWith((_) async => const []),
    ]);

    expect(find.text('Connect a machine'), findsOneWidget);
    expect(find.text('No projects yet'), findsNothing);
    expect(abWidgetsInScope(tester), isEmpty);
  });

  _testPhone('pull-to-refresh fires even with nothing on the home', (
    tester,
  ) async {
    var refreshed = false;
    await pumpHome(
      tester,
      [
        ...overrides(views: const []),
        accountAgentsProvider.overrideWith((_) async => const []),
        firstRunChecklistVisibleProvider.overrideWithValue(false),
        newSessionHasValidTargetProvider.overrideWithValue(true),
      ],
      around: (child) => RefreshIndicator(
        onRefresh: () async => refreshed = true,
        child: child,
      ),
    );

    final gesture = await tester.startGesture(
      tester.getCenter(find.byType(MobileHome)),
    );
    await gesture.moveBy(const Offset(0, 300));
    await tester.pump();
    await gesture.up();
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpAndSettle();

    expect(refreshed, isTrue);
  });

  _testPhone('a start brings a scrolled list back to the row it adds', (
    tester,
  ) async {
    final rows = [
      for (var i = 0; i < 40; i++) _row(_onMbp, 's$i', lastUsedAt: _at() - i),
    ];
    final container = await pumpHome(tester, overrides(rows: rows));

    final scrollable = find.descendant(
      of: find.byType(MobileHome),
      matching: find.byType(Scrollable),
    );
    tester.state<ScrollableState>(scrollable).position.jumpTo(600);
    await tester.pump();
    expect(tester.state<ScrollableState>(scrollable).position.pixels, 600);

    container
        .read(newSessionStartProgressProvider.notifier)
        .begin(
          phase: NewSessionStartPhase.activating,
          targetId: 'p',
          targetName: 'antgrid',
          deviceName: '',
          agentLabel: 'Claude Code',
          isolated: false,
          title: 'fix the bug',
        );
    // Not pumpAndSettle: the placeholder's spinner repeats forever.
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));

    expect(tester.state<ScrollableState>(scrollable).position.pixels, 0);
    expect(find.byKey(startingSessionRowKey), findsOneWidget);
  });

  _testPhone('the scope button opens the machine sheet', (tester) async {
    await pumpHome(
      tester,
      overrides(rows: [_ask]),
      around: (home) => Column(
        children: [
          const MobileScopeButton(),
          Expanded(child: home),
        ],
      ),
    );

    expect(find.text('All online machines'), findsOneWidget);
    await tester.tap(find.byType(MobileScopeButton));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));

    expect(find.byType(MachineScopeSheet), findsOneWidget);
  });

  _testPhone('rows and actions are 44pt and body text is 17', (tester) async {
    await pumpHome(
      tester,
      overrides(mode: SidebarGroupBy.project, rows: [_ask, _run], needs: [_askItem()]),
    );

    final t = CarbonTheme.of(tester.element(find.byType(MobileHome)));
    expect(t.typography.body.fontSize, 17);
    expect(
      tester.getSize(find.byType(SessionRow).first).height,
      greaterThanOrEqualTo(44),
    );
    final project = find.ancestor(
      of: find.text('antgrid'),
      matching: find.byType(CarbonInteraction),
    );
    expect(
      tester.getSize(project.first).height,
      greaterThanOrEqualTo(44),
    );
    final undersized = <String>[
      for (final e in find.byType(CarbonButton).evaluate())
        if (tester.getSize(find.byWidget(e.widget)).height < 44)
          '${(e.widget as CarbonButton).semanticLabel ?? (e.widget as CarbonButton).label}',
    ];
    expect(undersized, isEmpty);
  });

  _testPhone('mobile home shows ORCHESTRATORS after NEEDS YOU', (tester) async {
    final view = _view([_ask, _run]);
    await pumpHome(tester, [
      ...overrides(rows: [_ask, _run], needs: [_askItem()]),
      leadRowsProvider.overrideWithValue([
        LeadSidebarRow(
          entryId: _onMbp.entryId,
          view: view,
          projectName: 'antgrid',
          summary: const LeadAdvertSummary(
            open: true,
            status: LeadRunStatus.running,
            tasks: 2,
            unfinished: 1,
            needsYou: 0,
          ),
        ),
      ]),
    ]);
    expect(find.text('Orchestrators'), findsOneWidget);
    expect(
      top(tester, find.text('Needs you · 1')),
      lessThan(top(tester, find.text('Orchestrators'))),
    );
    expect(
      top(tester, find.text('Orchestrators')),
      lessThan(top(tester, find.text('Sessions'))),
    );
  });
}
