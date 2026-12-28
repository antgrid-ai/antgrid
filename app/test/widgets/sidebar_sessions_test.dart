// The sidebar's session list: sessions grouped by date or by project, the
// NEEDS YOU section above them, the group-by menu, and the machine scope
// button pinned below.
import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderFlex;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';

import 'package:antgrid/design/ab_carbon.dart';
import 'package:antgrid/launcher/host_controller.dart';
import 'package:antgrid/models/agent_work_status.dart';
import 'package:antgrid/models/recent_session_row.dart';
import 'package:antgrid/models/session_entry.dart';
import 'package:antgrid/models/project_catalog.dart' show kLocalMachineKey;
import 'package:antgrid/providers/account_agents.dart';
import 'package:antgrid/providers/auth.dart';
import 'package:antgrid/providers/host_status.dart';
import 'package:antgrid/lead/lead_strings.dart';
import 'package:antgrid/providers/lead.dart' show machineLeadSupportProvider;
import 'package:antgrid/providers/lead_sidebar.dart' show LeadNeedsYouRow, leadNeedsYouProvider;
import 'package:antgrid/providers/machine_directory.dart';
import 'package:antgrid/providers/machine_tags.dart';
import 'package:antgrid/providers/project_index.dart';
import 'package:antgrid/providers/session_timeline.dart';
import 'package:antgrid/providers/value_controller.dart';
import 'package:antgrid/services/app_settings_service.dart';
import 'package:antgrid/services/account_agents_api.dart' show InventoryAgent;
import 'package:antgrid/widgets/account_footer.dart';
import 'package:antgrid/widgets/machine_scope_menu.dart';
import 'package:antgrid/widgets/projects_drawer.dart';
import 'package:antgrid/widgets/session_row.dart';
import 'package:antgrid/widgets/sidebar/sidebar_group_by_menu.dart';
import 'package:antgrid/widgets/sidebar/sidebar_needs_you.dart';
import 'package:antgrid/widgets/sidebar/sidebar_section_header.dart';
import 'package:antgrid/widgets/sidebar/sidebar_sessions.dart';

import '../helpers/prefs_test_mock.dart';
import '../helpers/test_store_overrides.dart';

final _now = DateTime(2026, 12, 9, 12);

int _at({int daysAgo = 0, int hour = 9}) =>
    DateTime(_now.year, _now.month, _now.day - daysAgo, hour)
        .millisecondsSinceEpoch;

RecentSessionRow _row(
  String id, {
  int? lastUsedAt,
  int? lastUserAt,
  String entry = 'p1',
  String project = 'Alpha',
  String? machine,
}) => RecentSessionRow(
  session: SessionEntry(
    id: id,
    name: 'Session $id',
    createdAt: 1,
    lastUsedAt: lastUsedAt ?? _at(),
    lastUserAt: lastUserAt,
    archived: false,
    running: false,
  ),
  origin: RecentOrigin(
    isLocal: machine == null,
    registrationId: entry,
    projectId: 'p',
    machineUuid: machine,
    projectName: project,
    deviceName: machine ?? 'This computer',
  ),
);

ProjectMember _member(String entry, {String? machine, String name = 'Alpha'}) =>
    ProjectMember(
      machineId: machine ?? kLocalMachineKey,
      entryId: entry,
      projectId: 'p',
      name: name,
    );

ProjectView _view(
  String name,
  List<ProjectMember> members,
  List<RecentSessionRow> sessions,
) => ProjectView(
  group: ProjectGroup(key: 'name:${name.toLowerCase()}', name: name, members: members),
  members: members,
  machines: [
    for (final id in {for (final m in members) m.machineId})
      MachineInfo(id: id, name: id, isLocal: id == kLocalMachineKey, online: true),
  ],
  hasSessionsAnywhere: sessions.isNotEmpty,
  sessions: sessions,
  liveCount: 0,
  needsYouCount: 0,
);

final _rows = NotifierProvider<ValueController<List<RecentSessionRow>>,
    List<RecentSessionRow>>(() => ValueController(const []));
final _needs = NotifierProvider<ValueController<List<NeedsYouItem>>,
    List<NeedsYouItem>>(() => ValueController(const []));
final _views = NotifierProvider<ValueController<List<ProjectView>>,
    List<ProjectView>>(() => ValueController(const []));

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
    List<RecentSessionRow> rows = const [],
    List<NeedsYouItem> needs = const [],
    List<ProjectView> views = const [],
    Map<String, String> tags = const {},
  }) => [
    ...stores.overrides,
    _rows.overrideWith(() => ValueController(rows)),
    _needs.overrideWith(() => ValueController(needs)),
    _views.overrideWith(() => ValueController(views)),
    sessionDateBucketsProvider.overrideWith(
      (ref) => groupSessionsByDate(ref.watch(_rows), _now),
    ),
    needsYouProvider.overrideWith((ref) => ref.watch(_needs)),
    projectViewsProvider.overrideWith((ref) => ref.watch(_views)),
    inScopeProjectViewsProvider.overrideWith((ref) => ref.watch(_views)),
    projectGroupByEntryProvider.overrideWith(
      (ref) => {
        for (final v in ref.watch(_views))
          for (final m in v.group.members) m.entryId: v.group,
      },
    ),
    machineShortTagsProvider.overrideWithValue(tags),
  ];

  Future<ProviderContainer> pumpList(
    WidgetTester tester,
    List<Override> o, {
    bool settle = true,
  }) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: o,
        child: MaterialApp(
          home: AbCarbonScope(
            child: Scaffold(
              body: CarbonSideNav(
                width: 288,
                child: SingleChildScrollView(
                  child: Consumer(
                    builder: (context, ref, _) => Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        const SidebarNeedsYou(),
                        const SidebarGroupByMenu(),
                        SidebarSessionList(
                          mode: ref.watch(sidebarGroupByProvider),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    // The inline spinner never settles.
    settle ? await tester.pumpAndSettle() : await tester.pump();
    return ProviderScope.containerOf(
      tester.element(find.byType(SidebarSessionList)),
    );
  }

  double top(WidgetTester t, String text) => t.getTopLeft(find.text(text)).dy;

  testWidgets('sessions are headed Today, Yesterday and Previous 7 days; '
      'empty groups are absent', (tester) async {
    await pumpList(
      tester,
      overrides(
        rows: [
          _row('a'),
          _row('b', lastUsedAt: _at(daysAgo: 1)),
          _row('c', lastUsedAt: _at(daysAgo: 4)),
        ],
      ),
    );
    expect(find.text('Today'), findsOneWidget);
    expect(find.text('Yesterday'), findsOneWidget);
    expect(find.text('Previous 7 days'), findsOneWidget);
    expect(find.text('Older'), findsNothing);
    expect(top(tester, 'Session a'), lessThan(top(tester, 'Session b')));
    expect(top(tester, 'Session b'), lessThan(top(tester, 'Session c')));
  });

  testWidgets('Older is folded with its count and opens on tap', (tester) async {
    await pumpList(
      tester,
      overrides(
        rows: [
          _row('a'),
          _row('old1', lastUsedAt: _at(daysAgo: 30)),
          _row('old2', lastUsedAt: _at(daysAgo: 40)),
        ],
      ),
    );
    expect(find.text('Older'), findsOneWidget);
    expect(find.text('2'), findsOneWidget);
    expect(find.text('Session old1'), findsNothing);

    await tester.tap(find.text('Older'));
    await tester.pumpAndSettle();
    expect(find.text('Session old1'), findsOneWidget);
    expect(find.text('Session old2'), findsOneWidget);
  });

  testWidgets('the Older label brightens under the pointer', (tester) async {
    await pumpList(
      tester,
      overrides(
        rows: [_row('a'), _row('old1', lastUsedAt: _at(daysAgo: 30))],
      ),
    );
    Color? colorOf() => tester.widget<Text>(find.text('Older')).style?.color;
    final colors = CarbonTheme.of(tester.element(find.text('Older'))).colors;
    expect(colorOf(), colors.textSecondary);

    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: Offset.zero);
    addTearDown(mouse.removePointer);
    await mouse.moveTo(tester.getCenter(find.text('Older')));
    await tester.pump();
    expect(colorOf(), colors.textPrimary);
  });

  testWidgets('the group-by trigger is one glyph and the menu names only the '
      'choices', (tester) async {
    await pumpList(tester, overrides(rows: [_row('a')]));
    final trigger = find.byType(SidebarGroupByMenu);
    expect(
      find.descendant(of: trigger, matching: find.byType(Text)),
      findsNothing,
    );
    expect(
      find.descendant(of: trigger, matching: find.byType(CarbonIcon)),
      findsOneWidget,
    );

    await tester.tap(trigger);
    await tester.pumpAndSettle();
    expect(find.text('By date'), findsOneWidget);
    expect(find.text('By project'), findsOneWidget);
    expect(find.textContaining('worked on'), findsNothing);
    expect(find.textContaining('under its project'), findsNothing);
    expect(find.text('Group sessions by'), findsNothing);
  });

  testWidgets('on desktop the group-by trigger is the extra-small icon button '
      'the refresh and session menus are', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    try {
      await pumpList(tester, overrides(rows: [_row('a')]));
      final button = find.descendant(
        of: find.byType(SidebarGroupByMenu),
        matching: find.byType(CarbonButton),
      );
      // Height only: this harness stretches the trigger across the column.
      expect(
        tester.getSize(button).height,
        CarbonButtonSize.extraSmall.height,
      );
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });

  testWidgets('a machine tag appears only for a project on several machines', (
    tester,
  ) async {
    await pumpList(
      tester,
      overrides(
        rows: [
          _row('a', entry: 'p1'),
          _row('b', entry: 'm2.p', project: 'Beta', machine: 'm2'),
        ],
        views: [
          _view('Alpha', [
            _member('p1'),
            _member('m1.p', machine: 'm1'),
          ], const []),
          _view('Beta', [_member('m2.p', machine: 'm2', name: 'Beta')], const []),
        ],
        tags: const {kLocalMachineKey: 'LOC', 'm2': 'TWO'},
      ),
    );
    expect(find.text('LOC'), findsOneWidget);
    expect(find.text('TWO'), findsNothing);
  });

  testWidgets('two clones on one machine carry no machine tag', (tester) async {
    await pumpList(
      tester,
      overrides(
        rows: [_row('a', entry: 'p1'), _row('b', entry: 'p2')],
        views: [
          _view('Alpha', [_member('p1'), _member('p2')], const []),
        ],
        tags: const {kLocalMachineKey: 'LOC'},
      ),
    );
    expect(find.text('Session a'), findsOneWidget);
    expect(find.text('LOC'), findsNothing);
  });

  testWidgets('agent activity does not move a row; the user\'s own does', (
    tester,
  ) async {
    final container = await pumpList(
      tester,
      overrides(
        rows: [
          _row('a', lastUsedAt: _at(hour: 10)),
          _row('b', lastUsedAt: _at(hour: 9)),
        ],
      ),
    );
    expect(top(tester, 'Session a'), lessThan(top(tester, 'Session b')));

    container.read(_rows.notifier).set([
      _row('a', lastUsedAt: _at(hour: 10)),
      _row('b', lastUsedAt: _at(hour: 11), lastUserAt: _at(hour: 9)),
    ]);
    await tester.pumpAndSettle();
    expect(
      top(tester, 'Session a'),
      lessThan(top(tester, 'Session b')),
      reason: 'a lastUsedAt bump on its own is not a reason to reorder',
    );

    container.read(_rows.notifier).set([
      _row('a', lastUsedAt: _at(hour: 10)),
      _row('b', lastUsedAt: _at(hour: 11), lastUserAt: _at(hour: 11)),
    ]);
    await tester.pumpAndSettle();
    expect(top(tester, 'Session b'), lessThan(top(tester, 'Session a')));
  });

  testWidgets('under the pointer the list keeps its order and applies the '
      'fresh one on exit', (tester) async {
    final container = await pumpList(
      tester,
      overrides(
        rows: [
          _row('a', lastUsedAt: _at(hour: 10)),
          _row('b', lastUsedAt: _at(hour: 9)),
        ],
      ),
    );
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: Offset.zero);
    addTearDown(mouse.removePointer);
    await mouse.moveTo(tester.getCenter(find.text('Session a')));
    await tester.pump();

    container.read(_rows.notifier).set([
      _row('a', lastUsedAt: _at(hour: 10)),
      _row('b', lastUsedAt: _at(hour: 11)),
      _row('fresh', lastUsedAt: _at(hour: 8)),
    ]);
    await tester.pumpAndSettle();
    expect(
      find.text('Session fresh'),
      findsOneWidget,
      reason: 'a new session is shown at once',
    );
    expect(
      top(tester, 'Session fresh'),
      lessThan(top(tester, 'Session a')),
      reason: 'and goes first, ahead of the rows being held',
    );
    expect(top(tester, 'Session a'), lessThan(top(tester, 'Session b')));

    await mouse.moveTo(const Offset(2000, 2000));
    await tester.pumpAndSettle();
    expect(top(tester, 'Session b'), lessThan(top(tester, 'Session a')));
  });

  testWidgets('NEEDS YOU lists sessions that need the user and vanishes when '
      'none do', (tester) async {
    final r = _row('q');
    final container = await pumpList(
      tester,
      overrides(
        rows: [r],
        needs: [
          NeedsYouItem(
            row: r,
            status: AgentWorkStatus.attention,
            machineName: 'This computer',
            projectName: 'Alpha',
          ),
        ],
      ),
    );
    expect(find.text('Needs you · 1'), findsOneWidget);

    container.read(_needs.notifier).set(const []);
    await tester.pumpAndSettle();
    expect(find.text('Needs you · 1'), findsNothing);
  });

  testWidgets('a section label sits as far from what is above as from what '
      'follows', (tester) async {
    final r = _row('q');
    await pumpList(
      tester,
      overrides(
        rows: [r],
        needs: [
          NeedsYouItem(
            row: r,
            status: AgentWorkStatus.attention,
            machineName: 'This computer',
            projectName: 'Alpha',
          ),
        ],
      ),
    );
    final header = tester.getRect(find.byType(SidebarSectionHeader));
    final label = tester.getRect(find.text('Needs you · 1'));
    expect(label.top - header.top, header.bottom - label.bottom);

    // The section leaves the gap before the next one itself.
    final column = tester.renderObject<RenderFlex>(
      find
          .descendant(
            of: find.byType(SidebarNeedsYou),
            matching: find.byType(Column),
          )
          .first,
    );
    final spacer = column.lastChild!;
    final lastRow = column.childBefore(spacer)!;
    final rowBottom = lastRow.localToGlobal(Offset(0, lastRow.size.height)).dy;
    final sectionBottom = tester.getRect(find.byType(SidebarNeedsYou)).bottom;
    expect(sectionBottom - rowBottom, CarbonSpacing.spacing03);
  });

  testWidgets('the group-by menu switches to Project and remembers it', (
    tester,
  ) async {
    final r = _row('a');
    final container = await pumpList(
      tester,
      overrides(
        rows: [r],
        views: [
          _view('Alpha', [_member('p1')], [r]),
        ],
      ),
    );
    expect(find.text('Today'), findsOneWidget);

    await tester.tap(find.byType(SidebarGroupByMenu));
    await tester.pumpAndSettle();
    await tester.tap(find.text('By project'));
    await tester.pumpAndSettle();

    expect(container.read(sidebarGroupByProvider), SidebarGroupBy.project);
    expect(find.bySemanticsLabel('Group sessions, by project'), findsOneWidget);
    expect(find.text('Today'), findsNothing);
    expect(find.text('Alpha'), findsWidgets);
    // Closed by default: nothing in the group is live or focused.
    expect(find.text('Session a'), findsNothing);
    await tester.tap(find.text('Alpha').first);
    await tester.pumpAndSettle();
    expect(find.text('Session a'), findsOneWidget);
  });

  testWidgets('two machines\' copies of one repo are one row in Project mode', (
    tester,
  ) async {
    final a = _row('a');
    final b = _row('b', entry: 'm2.p', machine: 'm2');
    await pumpList(
      tester,
      [
        ...overrides(
          rows: [a, b],
          views: [
            _view('Alpha', [
              _member('p1'),
              _member('m2.p', machine: 'm2'),
            ], [a, b]),
          ],
        ),
        sidebarGroupByProvider.overrideWithValue(SidebarGroupBy.project),
      ],
    );
    expect(find.text('Alpha'), findsOneWidget);
    await tester.tap(find.text('Alpha'));
    await tester.pumpAndSettle();
    expect(find.text('Session a'), findsOneWidget);
    expect(find.text('Session b'), findsOneWidget);
  });

  group('empty states', () {
    // Cleared inside the body: flutter_test checks foundation debug variables
    // before tearDown callbacks run.
    Future<void> pumpDesktop(
      WidgetTester tester,
      HostStatus status,
      Future<void> Function() expectations, {
      bool settle = true,
    }) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      try {
        await pumpList(tester, [
          ...overrides(),
          hostStatusProvider.overrideWith((ref) => Stream.value(status)),
        ], settle: settle);
        await expectations();
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    }

    testWidgets('while the bridge starts the list says it is loading', (
      tester,
    ) async {
      await pumpDesktop(tester, const HostStatus(HostPhase.starting), () async {
        expect(find.text('Loading sessions…'), findsOneWidget);
      }, settle: false);
    });

    testWidgets('a failed bridge offers a restart', (tester) async {
      await pumpDesktop(tester, const HostStatus(HostPhase.failed), () async {
        expect(
          find.text("Couldn't load this computer's sessions"),
          findsOneWidget,
        );
        expect(find.text('Restart bridge'), findsOneWidget);
      });
    });
  });

  testWidgets('rows and the group-by control meet the touch target', (
    tester,
  ) async {
    await pumpList(tester, overrides(rows: [_row('a')]));
    expect(
      tester.getSize(find.byType(SessionRow)).height,
      greaterThanOrEqualTo(44),
    );
    expect(
      tester.getSize(find.byType(SidebarGroupByMenu)).height,
      greaterThanOrEqualTo(44),
    );
  });

  testWidgets('the machine scope button sits above the account footer and '
      'its refresh re-fetches the inventory', (tester) async {
    var fetches = 0;
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          ...stores.overrides,
          // One machine hides the scope button; it has nothing to switch.
          machineDirectoryProvider.overrideWithValue(const [
            MachineInfo(id: 'local', name: 'Alpha', isLocal: true, online: true),
            MachineInfo(id: 'beta', name: 'Beta', isLocal: false, online: true),
          ]),
          accountAgentsProvider.overrideWith((ref) async {
            fetches++;
            return <InventoryAgent>[];
          }),
          currentUserProvider.overrideWith((_) async => null),
        ],
        child: const MaterialApp(home: Scaffold(body: ProjectsDrawer())),
      ),
    );
    await tester.pumpAndSettle();
    expect(
      tester.getTopLeft(find.byType(MachineScopeButton)).dy,
      lessThan(tester.getTopLeft(find.byType(AccountFooter)).dy),
    );
    final before = fetches;

    await tester.tap(find.byType(MachineScopeButton));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Refresh sessions'));
    await tester.pumpAndSettle();
    expect(fetches, greaterThan(before));
  });

  testWidgets("the group menu offers Show orchestrator's sessions only with an "
      'orchestrator-capable machine', (tester) async {
    await pumpList(tester, [
      ...overrides(),
      accountAgentsProvider.overrideWith((_) async => const []),
      machineLeadSupportProvider.overrideWithValue(const {kLocalMachineKey: true}),
    ]);
    await tester.tap(find.byType(SidebarGroupByMenu));
    await tester.pumpAndSettle();
    expect(find.text(kLeadShowSessions), findsOneWidget);

    await tester.pumpWidget(const SizedBox());
    await pumpList(tester, [
      ...overrides(),
      accountAgentsProvider.overrideWith((_) async => const []),
      machineLeadSupportProvider.overrideWithValue(const {kLocalMachineKey: false}),
    ]);
    await tester.tap(find.byType(SidebarGroupByMenu));
    await tester.pumpAndSettle();
    expect(find.text(kLeadShowSessions), findsNothing);
  });

  testWidgets('NEEDS YOU counts session and orchestrator items together and names '
      'the task', (tester) async {
    final r = _row('q');
    await pumpList(tester, [
      ...overrides(
        rows: [r],
        needs: [
          NeedsYouItem(
            row: r,
            status: AgentWorkStatus.attention,
            machineName: 'This computer',
            projectName: 'Alpha',
          ),
        ],
      ),
      leadNeedsYouProvider.overrideWithValue(const [
        LeadNeedsYouRow(
          entryId: 'p1',
          projectName: 'Alpha',
          taskId: 't1',
          title: 'Rate limit on relay hello',
          question: 'Run a database migration?',
          since: 1,
        ),
      ]),
    ]);
    expect(find.text('Needs you · 2'), findsOneWidget);
    expect(
      find.text('Rate limit on relay hello · Run a database migration?'),
      findsOneWidget,
    );
  });
}
