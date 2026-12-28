// A merged project row: when it opens by itself, what it shows folded, the
// local copy's config-error mark, and when its sessions carry a machine tag.
import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';

import 'package:antgrid/design/ab_carbon.dart';
import 'package:antgrid/models/project_catalog.dart' show kLocalMachineKey;
import 'package:antgrid/models/recent_session_row.dart';
import 'package:antgrid/models/session_entry.dart';
import 'package:antgrid/project/project_session_registry.dart';
import 'package:antgrid/project/project_status.dart';
import 'package:antgrid/providers/agent_transport.dart';
import 'package:antgrid/providers/machine_directory.dart';
import 'package:antgrid/providers/project_index.dart';
import 'package:antgrid/widgets/carbon_status_dot.dart';
import 'package:antgrid/widgets/drawer_entry_row.dart'
    show DrawerConfigErrorMark;
import 'package:antgrid/widgets/sidebar/project_group_row.dart';

import '../helpers/prefs_test_mock.dart';
import '../helpers/test_store_overrides.dart';
import '../helpers/toast_host.dart';

const _name = 'Alpha';
const _local = ProjectMember(
  machineId: kLocalMachineKey,
  entryId: 'p1',
  projectId: 'p1',
  name: _name,
);
const _clone = ProjectMember(
  machineId: kLocalMachineKey,
  entryId: 'p2',
  projectId: 'p2',
  name: _name,
);
const _remote = ProjectMember(
  machineId: 'm2',
  entryId: 'm2.p',
  projectId: 'p',
  name: _name,
);

RecentSessionRow _session(ProjectMember m) => RecentSessionRow(
  session: const SessionEntry(
    id: 's1',
    name: 'Session a',
    createdAt: 1,
    lastUsedAt: 2,
    archived: false,
    running: false,
  ),
  origin: RecentOrigin(
    isLocal: m.machineId == kLocalMachineKey,
    registrationId: m.entryId,
    projectId: m.projectId,
    machineUuid: m.machineId == kLocalMachineKey ? null : m.machineId,
    projectName: _name,
    deviceName: m.machineId,
  ),
);

ProjectView _view(
  List<ProjectMember> members, {
  int live = 0,
  int needs = 0,
  bool offline = false,
}) => ProjectView(
  group: ProjectGroup(key: 'name:alpha', name: _name, members: members),
  members: members,
  machines: [
    for (final id in {for (final m in members) m.machineId})
      MachineInfo(
        id: id,
        name: id,
        isLocal: id == kLocalMachineKey,
        online: !offline,
      ),
  ],
  hasSessionsAnywhere: true,
  sessions: [_session(members.first)],
  liveCount: live,
  needsYouCount: needs,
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

  Future<void> pumpRow(
    WidgetTester tester,
    ProjectView view, {
    List<Override> extra = const [],
  }) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [...stores.overrides, ...extra],
        child: MaterialApp(
          builder: appToastHostBuilder,
          home: AbCarbonScope(
            child: Scaffold(
              body: CarbonSideNav(
                width: 288,
                child: SingleChildScrollView(child: ProjectGroupRow(view: view)),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Override status(String entry, ProjectStatus s) =>
      projectStatusProvider(entry).overrideWith((_) => Stream.value(s));

  group('default open', () {
    testWidgets('closed when nothing holds focus, runs or waits', (
      tester,
    ) async {
      await pumpRow(tester, _view([_local]));
      expect(find.text('Session a'), findsNothing);
    });

    testWidgets('open while it holds the focused project', (tester) async {
      await pumpRow(
        tester,
        _view([_local]),
        extra: [selectedRegistrationIdProvider.overrideWithValue('p1')],
      );
      expect(find.text('Session a'), findsOneWidget);
    });

    testWidgets('open while a session is running', (tester) async {
      await pumpRow(tester, _view([_local], live: 1));
      expect(find.text('Session a'), findsOneWidget);
    });

    testWidgets('open while a session needs the user', (tester) async {
      await pumpRow(tester, _view([_local], needs: 1));
      expect(find.text('Session a'), findsOneWidget);
    });

    testWidgets('a group the user closed stays closed while it runs', (
      tester,
    ) async {
      await pumpRow(tester, _view([_local], live: 1));
      await tester.tap(find.text(_name));
      await tester.pumpAndSettle();
      expect(find.text('Session a'), findsNothing);
    });
  });

  group('folded marks', () {
    testWidgets('a running group shows its live count', (tester) async {
      await pumpRow(tester, _view([_local], live: 2));
      await tester.tap(find.text(_name));
      await tester.pumpAndSettle();
      expect(find.text('2 live'), findsOneWidget);
    });

    testWidgets('a waiting group shows the needs-you dot only while folded', (
      tester,
    ) async {
      Finder dot() => find.byWidgetPredicate(
        (w) => w is CarbonWorkStatusDot && w.semanticLabel == 'Needs you',
      );
      await pumpRow(tester, _view([_local], needs: 1));
      expect(dot(), findsNothing);
      await tester.tap(find.text(_name));
      await tester.pumpAndSettle();
      expect(dot(), findsOneWidget);
    });

    testWidgets('an offline group says so', (tester) async {
      await pumpRow(tester, _view([_local], offline: true));
      expect(find.text('offline'), findsOneWidget);
    });
  });

  group('config error', () {
    testWidgets('the local copy shows the mark, its message in a toast, and '
        'speaks it', (tester) async {
      final handle = tester.ensureSemantics();
      await pumpRow(
        tester,
        _view([_local]),
        extra: [
          status(
            'p1',
            const ProjectStatus(
              configError: true,
              configErrorMessage: 'bad yaml',
            ),
          ),
        ],
      );
      expect(find.byKey(const ValueKey('drawer-error-dot-p1')), findsOneWidget);
      expect(
        find.bySemanticsLabel(
          RegExp("Couldn't read antgrid.yaml. Fix it and save. bad yaml"),
        ),
        findsWidgets,
      );

      expect(
        find.ancestor(
          of: find.byType(DrawerConfigErrorMark),
          matching: find.byType(CarbonTooltip),
        ),
        findsOneWidget,
      );

      await tester.tap(find.byType(DrawerConfigErrorMark));
      await tester.pump();
      expect(find.text("Couldn't read antgrid.yaml"), findsOneWidget);
      expect(find.text('Fix it and save. bad yaml'), findsOneWidget);
      handle.dispose();
    });

    testWidgets('a remote copy\'s config error is not the local one\'s', (
      tester,
    ) async {
      await pumpRow(
        tester,
        _view([_local, _remote]),
        extra: [
          status('p1', const ProjectStatus.empty()),
          status(
            'm2.p',
            const ProjectStatus(configError: true, configErrorMessage: 'bad'),
          ),
        ],
      );
      expect(find.byType(DrawerConfigErrorMark), findsNothing);
    });
  });

  group('machine tag', () {
    testWidgets('two clones on one machine carry none', (tester) async {
      await pumpRow(tester, _view([_local, _clone], live: 1));
      expect(find.text('Session a'), findsOneWidget);
      expect(find.byType(CarbonTag), findsNothing);
    });

    testWidgets('copies on two machines tag their sessions', (tester) async {
      await pumpRow(tester, _view([_local, _remote], live: 1));
      expect(find.byType(CarbonTag), findsOneWidget);
    });
  });
}
