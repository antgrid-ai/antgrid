import 'package:antgrid/design/ab_carbon.dart';
import 'package:antgrid/design/ab_theme.dart';
import 'package:antgrid/models/project_catalog.dart';
import 'package:antgrid/models/recent_session_row.dart';
import 'package:antgrid/models/session_entry.dart';
import 'package:antgrid/providers/account_machines.dart'
    show MachineInventoryStatus, machineInventoryStatusProvider;
import 'package:antgrid/providers/machine_capability_card.dart';
import 'package:antgrid/providers/machine_directory.dart';
import 'package:antgrid/providers/new_session_picker.dart';
import 'package:antgrid/providers/project_composer.dart';
import 'package:antgrid/providers/project_index.dart';
import 'package:antgrid/providers/project_work_status.dart';
import 'package:antgrid/providers/recent_sessions.dart';
import 'package:antgrid/providers/value_controller.dart';
import 'package:antgrid/services/control_plane_client.dart';
import 'package:antgrid/widgets/new_session/environment_menu.dart';
import 'package:antgrid/widgets/new_session/picker_sources.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart';
import 'package:flutter_test/flutter_test.dart';

// Fabricated sources follow the pattern used in test/new_session_picker_test.dart
// and test/widgets/project_menu_test.dart: pickerSourcesProvider is a pure
// Provider<List<PickerSource>>, so it can be overridden with a literal list.
final _sources = <PickerSource>[
  const PickerSource(id: 'local', label: 'Local', isLocal: true, projects: []),
  const PickerSource(
    id: 'machine:M',
    label: 'Buildbox',
    isLocal: false,
    projects: [],
    machineUuid: 'M',
  ),
];

const _desk = MachineInfo(
  id: kLocalMachineKey,
  name: 'DESK',
  isLocal: true,
  online: true,
);

Widget _host({
  List<PickerSource>? sources,
  List<MachineInfo> directory = const [_desk],
  ProjectView? view,
  Widget picker = const EnvironmentChip(),
  List<Override> extra = const [],
  MachineInventoryStatus inventory = MachineInventoryStatus.ready,
}) {
  return ProviderScope(
    overrides: [
      machineInventoryStatusProvider.overrideWithValue(inventory),
      pickerSourcesProvider.overrideWithValue(sources ?? _sources),
      machineDirectoryProvider.overrideWithValue(directory),
      composerProjectViewProvider.overrideWithValue(view),
      ...extra,
    ],
    child: MaterialApp(
      theme: buildAbTheme(),
      home: Scaffold(
        body: Align(
          alignment: Alignment.topLeft,
          child: AbCarbonScope(child: picker),
        ),
      ),
    ),
  );
}

// "antgrid" lives on mbp and stu; studio is online but does not hold it.
const _mbp = MachineInfo(id: 'mbp', name: 'mbp', isLocal: false, online: true);
const _stu = MachineInfo(id: 'stu', name: 'stu', isLocal: false, online: true);
const _studio = MachineInfo(
  id: 'studio',
  name: 'studio-linux',
  isLocal: false,
  online: true,
);

ProjectMember _member(String machineId) => ProjectMember(
  machineId: machineId,
  entryId: '$machineId.p1',
  projectId: 'p1',
  name: 'antgrid',
  gitRemote: 'r/antgrid',
);

PickerSource _machineSource(String id) => PickerSource(
  id: 'machine:$id',
  label: id,
  isLocal: false,
  projects: const [],
  machineUuid: id,
);

RecentSessionRow _runningRow(ProjectMember m) => RecentSessionRow(
  session: SessionEntry(
    id: 'run-1',
    name: 'run-1',
    createdAt: 0,
    lastUsedAt: 1,
    archived: false,
    running: true,
    checkoutKind: 'main',
    checkoutId: 'main',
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

class _ProjectFixture {
  _ProjectFixture() {
    final members = [_member('mbp'), _member('stu')];
    rows = [_runningRow(members.first)];
    view = buildProjectViews(
      groups: groupProjects(members),
      machines: const [_mbp, _stu, _studio],
      scopedMachineIds: {'mbp', 'stu', 'studio'},
      sessions: rows,
      statusOf: (_) => AgentWorkStatus.working,
    ).single;
  }

  late final ProjectView view;
  late final List<RecentSessionRow> rows;
  int cardReads = 0;

  final sources = <PickerSource>[
    const PickerSource(id: 'local', label: 'Local', isLocal: true, projects: []),
    _machineSource('mbp'),
    _machineSource('stu'),
  ];
  final directory = const [_desk, _mbp, _stu, _studio];

  List<Override> get overrides => [
    selectedSourceIdProvider.overrideWith(() => ValueController('machine:mbp')),
    selectedTargetProjectProvider.overrideWith(
      () => ValueController<PickerProject?>(
        const PickerProject(
          id: 'mbp.p1',
          name: 'antgrid',
          detail: '',
          isLocal: false,
          machineUuid: 'mbp',
          projectId: 'p1',
        ),
      ),
    ),
    recentSessionsProvider.overrideWithValue(rows),
    recentSessionStatusesProvider.overrideWithValue({
      recentStatusKey('mbp.p1', 'run-1'): AgentWorkStatus.working,
    }),
    for (final (id, branch) in [('mbp', 'main'), ('stu', 'feat/x')])
      machineCapabilityCardProvider(id).overrideWith((ref) async {
        cardReads++;
        return CapabilityCard(
          os: const OsCard(name: 'linux', version: '1', arch: 'x64'),
          projects: {'p1': RepoCard(branch: branch)},
        );
      }),
  ];
}

void main() {
  testWidgets('chip names the machine and the menu lists grouped sources', (
    tester,
  ) async {
    await tester.pumpWidget(_host());
    await tester.pumpAndSettle();

    // Only the trigger names the machine before the menu opens.
    expect(find.text('DESK'), findsOneWidget);
    expect(find.text('Machines'), findsNothing);

    await tester.tap(find.byType(EnvironmentChip));
    await tester.pumpAndSettle();

    // The group heading and its row.
    expect(find.text('Local'), findsNWidgets(2));
    expect(find.text('Machines'), findsOneWidget);
    expect(find.text('Buildbox'), findsOneWidget);
  });

  testWidgets(
    'selecting a machine writes selectedSourceIdProvider and closes',
    (tester) async {
      await tester.pumpWidget(_host());
      await tester.pumpAndSettle();

      await tester.tap(find.byType(EnvironmentChip));
      await tester.pumpAndSettle();

      final container = ProviderScope.containerOf(
        tester.element(find.byType(EnvironmentChip)),
      );

      await tester.tap(find.text('Buildbox'));
      await tester.pumpAndSettle();

      expect(container.read(selectedSourceIdProvider), 'machine:M');
      expect(find.text('Machines'), findsNothing);
    },
  );

  testWidgets('menu rows are keyboard-operable (arrow to move, Enter)', (
    tester,
  ) async {
    await tester.pumpWidget(_host());
    await tester.pumpAndSettle();

    await tester.tap(find.byType(EnvironmentChip));
    await tester.pumpAndSettle();

    final container = ProviderScope.containerOf(
      tester.element(find.byType(EnvironmentChip)),
    );

    // The menu highlights its first row (Local) on open; one arrow reaches the
    // machine. Choosing Buildbox rather than the default proves Enter acts on
    // the highlighted row and not merely on the first one.
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();

    expect(container.read(selectedSourceIdProvider), 'machine:M');
    expect(find.text('Machines'), findsNothing);
  });

  testWidgets('no machines shows a hint instead of rows', (tester) async {
    await tester.pumpWidget(
      _host(
        sources: const [
          PickerSource(
            id: 'local',
            label: 'Local',
            isLocal: true,
            projects: [],
          ),
        ],
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byType(EnvironmentChip));
    await tester.pumpAndSettle();

    expect(find.text('Machines'), findsOneWidget);
    expect(find.text('No machines on this account'), findsOneWidget);
  });

  group('with a project', () {
    testWidgets('the menu lists the machines that hold it, each with its '
        'branch and activity, and the ones that do not as disabled', (
      tester,
    ) async {
      final f = _ProjectFixture();
      await tester.pumpWidget(_host(
          sources: f.sources,
          directory: f.directory,
          view: f.view,
          extra: f.overrides,
        ));
      await tester.pumpAndSettle();

      // The trigger names the target's machine.
      expect(find.text('mbp'), findsOneWidget);

      await tester.tap(find.byType(EnvironmentChip));
      await tester.pumpAndSettle();

      expect(find.text('Has antgrid'), findsOneWidget);
      expect(find.text('main · 1 running'), findsOneWidget);
      expect(find.text('feat/x · idle'), findsOneWidget);
      expect(find.text('Not on these machines yet'), findsOneWidget);
      expect(find.text('studio-linux'), findsOneWidget);
      // This machine does not hold it either, so two rows sit under the header.
      expect(find.text('Online'), findsNWidgets(2));
    });

    testWidgets('picking a machine points the composer at its copy', (
      tester,
    ) async {
      final f = _ProjectFixture();
      await tester.pumpWidget(_host(
          sources: f.sources,
          directory: f.directory,
          view: f.view,
          extra: f.overrides,
        ));
      await tester.pumpAndSettle();
      await tester.tap(find.byType(EnvironmentChip));
      await tester.pumpAndSettle();

      final container = ProviderScope.containerOf(
        tester.element(find.byType(EnvironmentChip)),
      );
      await tester.tap(find.text('stu'));
      await tester.pumpAndSettle();

      expect(container.read(selectedTargetProjectProvider)?.id, 'stu.p1');
      expect(container.read(selectedSourceIdProvider), 'machine:stu');
    });

    testWidgets('a machine without the project cannot be picked', (
      tester,
    ) async {
      final f = _ProjectFixture();
      await tester.pumpWidget(_host(
          sources: f.sources,
          directory: f.directory,
          view: f.view,
          extra: f.overrides,
        ));
      await tester.pumpAndSettle();
      await tester.tap(find.byType(EnvironmentChip));
      await tester.pumpAndSettle();

      final container = ProviderScope.containerOf(
        tester.element(find.byType(EnvironmentChip)),
      );
      await tester.tap(find.text('studio-linux'));
      await tester.pumpAndSettle();

      expect(container.read(selectedTargetProjectProvider)?.id, 'mbp.p1');
      expect(find.text('Has antgrid'), findsOneWidget);
    });

    testWidgets('capability cards are read only while the menu is open', (
      tester,
    ) async {
      final f = _ProjectFixture();
      await tester.pumpWidget(_host(
          sources: f.sources,
          directory: f.directory,
          view: f.view,
          extra: f.overrides,
        ));
      await tester.pumpAndSettle();

      expect(f.cardReads, 0);

      await tester.tap(find.byType(EnvironmentChip));
      await tester.pumpAndSettle();

      expect(f.cardReads, greaterThan(0));
    });
  });

  group('EnvironmentDropdown', () {
    const dropdown = SizedBox(width: 320, child: EnvironmentDropdown());

    // Its flat list has no Machines heading, so with Local the only entry the
    // reason has to be on the field itself, not behind a tap.
    testWidgets('says there are no machines without being opened', (
      tester,
    ) async {
      await tester.pumpWidget(
        _host(
          picker: dropdown,
          sources: const [
            PickerSource(
              id: 'local',
              label: 'Local',
              isLocal: true,
              projects: [],
            ),
          ],
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('No machines on this account'), findsOneWidget);
    });

    testWidgets('a machine list that failed to load offers Retry', (
      tester,
    ) async {
      await tester.pumpWidget(
        _host(
          picker: dropdown,
          sources: [_sources.first],
          inventory: MachineInventoryStatus.failed,
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text("Couldn't load your machines"), findsOneWidget);
      expect(find.text('No machines on this account'), findsNothing);
      expect(find.text('Retry'), findsOneWidget);
    });

    testWidgets('drops the hint once the account has a machine', (
      tester,
    ) async {
      await tester.pumpWidget(_host(picker: dropdown));
      await tester.pumpAndSettle();

      expect(find.text('No machines on this account'), findsNothing);
      await tester.tap(find.byType(EnvironmentDropdown));
      await tester.pumpAndSettle();
      expect(find.text('Buildbox'), findsOneWidget);
    });
  });
}
