import 'dart:async';

import 'package:antgrid/design/ab_carbon.dart';
import 'package:antgrid/design/ab_theme.dart';
import 'package:antgrid/models/project_catalog.dart';
import 'package:antgrid/models/recent_session_row.dart';
import 'package:antgrid/models/session_entry.dart';
import 'package:antgrid/providers/control_plane.dart';
import 'package:antgrid/providers/demo_mode.dart';
import 'package:antgrid/providers/machine_directory.dart';
import 'package:antgrid/providers/new_session_picker.dart';
import 'package:antgrid/providers/project_composer.dart';
import 'package:antgrid/providers/project_index.dart';
import 'package:antgrid/providers/value_controller.dart';
import 'package:antgrid/services/control_plane_client.dart';
import 'package:antgrid/widgets/ab_status_helpers.dart';
import 'package:antgrid/widgets/new_session/picker_sources.dart';
import 'package:antgrid/widgets/new_session/project_menu.dart';
import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart';
import 'package:flutter_test/flutter_test.dart';

const _localSource = PickerSource(
  id: 'local',
  label: 'Local',
  isLocal: true,
  projects: <PickerProject>[],
);

const _remoteSource = PickerSource(
  id: 'machine:u1',
  label: 'Buildbox',
  isLocal: false,
  projects: <PickerProject>[],
  machineUuid: 'u1',
);

PickerSource _machineSource(String id) => PickerSource(
  id: 'machine:$id',
  label: 'name-$id',
  isLocal: false,
  projects: const <PickerProject>[],
  machineUuid: id,
);

MachineInfo _machine(String id, {bool online = true, bool local = false}) =>
    MachineInfo(
      id: local ? kLocalMachineKey : id,
      name: local ? 'DESK' : 'name-$id',
      isLocal: local,
      online: online,
    );

ProjectMember _member(String machineId, String name, {String? remote}) =>
    ProjectMember(
      machineId: machineId,
      entryId: machineId == kLocalMachineKey ? 'p-$name' : '$machineId.p-$name',
      projectId: 'p-$name',
      name: name,
      gitRemote: remote,
    );

RecentSessionRow _row(ProjectMember m, String id, {int recency = 1}) =>
    RecentSessionRow(
      session: SessionEntry(
        id: id,
        name: id,
        createdAt: 0,
        lastUsedAt: recency,
        archived: false,
        running: true,
        checkoutKind: 'main',
        checkoutId: 'main',
      ),
      origin: RecentOrigin(
        isLocal: m.machineId == kLocalMachineKey,
        registrationId: m.entryId,
        projectId: m.projectId,
        machineUuid: m.machineId == kLocalMachineKey ? null : m.machineId,
        projectName: m.name,
        deviceName: 'device ${m.machineId}',
      ),
    );

List<ProjectView> _views(
  List<ProjectMember> members,
  List<MachineInfo> machines,
  List<RecentSessionRow> rows, {
  Set<String>? scope,
}) => buildProjectViews(
  groups: groupProjects(members),
  machines: machines,
  scopedMachineIds: scope ?? {for (final m in machines) m.id},
  sessions: rows,
  statusOf: (r) =>
      r.session.id.startsWith('run') ? AgentWorkStatus.working : AgentWorkStatus.done,
);

Widget _host({
  List<ProjectView> views = const [],
  List<ProjectView>? allViews,
  ProjectView? current,
  List<PickerSource>? sources,
  VoidCallback? onOpenFolder,
  List<Override> extra = const [],
}) {
  return ProviderScope(
    overrides: [
      pickerSourcesProvider.overrideWithValue(
        sources ?? [_localSource, _machineSource('mbp'), _machineSource('stu')],
      ),
      inScopeProjectViewsProvider.overrideWithValue(views),
      projectViewsProvider.overrideWithValue(allViews ?? views),
      composerProjectViewProvider.overrideWithValue(current),
      ...extra,
    ],
    child: MaterialApp(
      theme: buildAbTheme(),
      home: Scaffold(
        body: Align(
          alignment: Alignment.topLeft,
          child: AbCarbonScope(
            child: ProjectChip(onOpenFolder: onOpenFolder ?? _noop),
          ),
        ),
      ),
    ),
  );
}

Future<void> _open(WidgetTester tester) async {
  await tester.tap(find.byType(ProjectChip));
  await tester.pumpAndSettle();
}

// antgrid lives on two machines, one session running on stu; site on one;
// desk-only on this machine.
({
  List<ProjectView> views,
  ProjectMember mbp,
  ProjectMember stu,
}) _fixture() {
  final mbp = _member('mbp', 'antgrid', remote: 'r/antgrid');
  final stu = _member('stu', 'antgrid', remote: 'r/antgrid');
  final site = _member('mbp', 'site', remote: 'r/site');
  final desk = _member(kLocalMachineKey, 'desk');
  final views = _views(
    [mbp, stu, site, desk],
    [_machine('mbp'), _machine('stu'), _machine('', local: true)],
    [_row(mbp, 'old'), _row(stu, 'run-1', recency: 5)],
  );
  return (views: views, mbp: mbp, stu: stu);
}

void main() {
  testWidgets('chip shows Select project… until a target is picked', (
    tester,
  ) async {
    await tester.pumpWidget(_host());
    await tester.pumpAndSettle();

    expect(find.text('Select project…'), findsOneWidget);
  });

  testWidgets('a project on two machines is one row with its machine count '
      'and running sessions', (tester) async {
    final f = _fixture();
    await tester.pumpWidget(_host(views: f.views));
    await tester.pumpAndSettle();
    await _open(tester);

    expect(find.text('antgrid'), findsOneWidget);
    expect(find.text('2 machines · 1 running'), findsOneWidget);
    // One machine: its name, or "This machine" for the local copy.
    expect(find.text('site'), findsOneWidget);
    expect(find.text('name-mbp'), findsOneWidget);
    expect(find.text('desk'), findsOneWidget);
    expect(find.text('This machine'), findsOneWidget);
  });

  testWidgets('picking a merged project points the composer at the machine '
      'its latest session ran on', (tester) async {
    final f = _fixture();
    await tester.pumpWidget(_host(views: f.views));
    await tester.pumpAndSettle();
    await _open(tester);

    final container = ProviderScope.containerOf(
      tester.element(find.byType(ProjectChip)),
    );
    await tester.tap(find.text('antgrid'));
    await tester.pumpAndSettle();

    expect(container.read(selectedTargetProjectProvider)?.id, 'stu.p-antgrid');
    expect(find.text('antgrid'), findsOneWidget);
    expect(find.text('Select project…'), findsNothing);
  });

  testWidgets('a project on offline machines is shown dimmed and cannot be '
      'picked', (tester) async {
    final m = _member('mbp', 'antgrid');
    final views = _views([m], [_machine('mbp', online: false)], [_row(m, 'a')]);
    await tester.pumpWidget(_host(views: views));
    await tester.pumpAndSettle();
    await _open(tester);

    // The only machine in the list is not named on its row.
    expect(find.text('offline'), findsOneWidget);
    final container = ProviderScope.containerOf(
      tester.element(find.byType(ProjectChip)),
    );
    await tester.tap(find.text('antgrid'));
    await tester.pumpAndSettle();

    expect(container.read(selectedTargetProjectProvider), isNull);
  });

  testWidgets('projects that all live on one machine do not repeat its name',
      (tester) async {
    final a = _member('mbp', 'antgrid');
    final b = _member('mbp', 'site');
    final views = _views([a, b], [_machine('mbp')], const []);
    await tester.pumpWidget(_host(views: views));
    await tester.pumpAndSettle();
    await _open(tester);

    expect(find.text('antgrid'), findsOneWidget);
    expect(find.text('site'), findsOneWidget);
    expect(find.text('name-mbp'), findsNothing);
  });

  testWidgets('the composer\'s project carries the tick', (tester) async {
    final f = _fixture();
    await tester.pumpWidget(_host(views: f.views, current: f.views.first));
    await tester.pumpAndSettle();
    await _open(tester);

    expect(
      find.byWidgetPredicate(
        (w) => w is CarbonIcon && w.icon == CarbonIcons.checkmark,
      ),
      findsOneWidget,
    );
  });

  testWidgets('the filter narrows the rows', (tester) async {
    final f = _fixture();
    await tester.pumpWidget(_host(views: f.views));
    await tester.pumpAndSettle();
    await _open(tester);

    expect(find.text('Filter projects'), findsWidgets);
    await tester.enterText(find.byType(EditableText), 'sit');
    await tester.pumpAndSettle();

    expect(find.text('site'), findsOneWidget);
    expect(find.text('antgrid'), findsNothing);
  });

  testWidgets('Open folder… invokes the callback and closes the menu', (
    tester,
  ) async {
    var opened = false;
    final f = _fixture();
    await tester.pumpWidget(
      _host(views: f.views, onOpenFolder: () => opened = true),
    );
    await tester.pumpAndSettle();
    await _open(tester);

    expect(find.text('Open folder…'), findsOneWidget);
    await tester.tap(find.text('Open folder…'));
    await tester.pumpAndSettle();

    expect(opened, isTrue);
    expect(find.text('site'), findsNothing);
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

  testWidgets('Open folder… is absent in the demo', (tester) async {
    final f = _fixture();
    await tester.pumpWidget(
      _host(
        views: f.views,
        extra: [demoModeProvider.overrideWith(() => ValueController(true))],
      ),
    );
    await tester.pumpAndSettle();
    await _open(tester);

    expect(find.text('site'), findsOneWidget);
    expect(find.text('Open folder…'), findsNothing);
  });

  testWidgets(
    'Open folder… is absent on a phone',
    (tester) async {
      final f = _fixture();
      await tester.pumpWidget(_host(views: f.views));
      await tester.pumpAndSettle();
      await _open(tester);

      expect(find.text('site'), findsOneWidget);
      expect(find.text('Open folder…'), findsNothing);
    },
    variant: TargetPlatformVariant.only(TargetPlatform.android),
  );

  testWidgets('no projects at all says so and still offers Open folder…', (
    tester,
  ) async {
    await tester.pumpWidget(_host());
    await tester.pumpAndSettle();
    await _open(tester);

    expect(find.text('No projects yet'), findsOneWidget);
    expect(find.text('Open folder…'), findsOneWidget);
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

  testWidgets('a scope that hides every project says so', (tester) async {
    final f = _fixture();
    await tester.pumpWidget(_host(allViews: f.views));
    await tester.pumpAndSettle();
    await _open(tester);

    expect(find.text('No projects on the machines in scope.'), findsOneWidget);
    expect(find.text('No projects yet'), findsNothing);
  });

  testWidgets('a remote machine whose advert says the switch is off explains '
      'it instead of "offline"', (tester) async {
    await tester.pumpWidget(
      _host(
        sources: const [_localSource, _remoteSource],
        extra: [
          selectedSourceIdProvider.overrideWith(
            () => ValueController('machine:u1'),
          ),
          controlPlaneStateProvider('u1').overrideWith(
            (ref) => Stream.value(
              const ControlPlaneState(
                projectsAdvert: AdvertStatus.received,
                remoteAccessEnabled: false,
              ),
            ),
          ),
        ],
      ),
    );
    await tester.pumpAndSettle();
    await _open(tester);

    expect(find.text(friendlyErrorCopy('NOT_ALLOWED')!), findsOneWidget);
    expect(find.text('Machine offline'), findsNothing);
  });

  testWidgets('a remote advert with the switch on and no projects reads as '
      'none yet', (tester) async {
    await tester.pumpWidget(
      _host(
        sources: const [_localSource, _remoteSource],
        extra: [
          selectedSourceIdProvider.overrideWith(
            () => ValueController('machine:u1'),
          ),
          controlPlaneStateProvider('u1').overrideWith(
            (ref) => Stream.value(
              const ControlPlaneState(
                projectsAdvert: AdvertStatus.received,
                remoteAccessEnabled: true,
              ),
            ),
          ),
        ],
      ),
    );
    await tester.pumpAndSettle();
    await _open(tester);

    expect(find.text('No projects on this machine yet'), findsOneWidget);
  });

  for (final (status, expected) in [
    (AdvertStatus.pending, 'Loading…'),
    (AdvertStatus.missing, projectsUnlistedCopy),
  ]) {
    testWidgets('a project advert still ${status.name} reads as "$expected", '
        'not "Machine offline"', (tester) async {
      await tester.pumpWidget(
        _host(
          sources: const [_localSource, _remoteSource],
          extra: [
            selectedSourceIdProvider.overrideWith(
              () => ValueController('machine:u1'),
            ),
            controlPlaneStateProvider('u1').overrideWith(
              (ref) => Stream.value(ControlPlaneState(projectsAdvert: status)),
            ),
          ],
        ),
      );
      await tester.pumpAndSettle();
      // Not settled: the loading row spins.
      await tester.tap(find.byType(ProjectChip));
      await tester.pump();
      await tester.pump();

      expect(find.text(expected), findsOneWidget);
      expect(find.text('Machine offline'), findsNothing);
    });
  }

  testWidgets('a control-plane error reads as offline', (tester) async {
    await tester.pumpWidget(
      _host(
        sources: const [_localSource, _remoteSource],
        extra: [
          selectedSourceIdProvider.overrideWith(
            () => ValueController('machine:u1'),
          ),
          controlPlaneStateProvider('u1').overrideWith(
            (ref) => Stream<ControlPlaneState>.error(StateError('unreachable')),
          ),
        ],
      ),
    );
    await tester.pumpAndSettle();
    await _open(tester);

    expect(find.text('Machine offline'), findsOneWidget);
  });

  testWidgets('the advert is watched only while the menu is open', (
    tester,
  ) async {
    var subscriptions = 0;
    final controller = StreamController<ControlPlaneState>();
    addTearDown(controller.close);
    await tester.pumpWidget(
      _host(
        sources: const [_localSource, _remoteSource],
        extra: [
          selectedSourceIdProvider.overrideWith(
            () => ValueController('machine:u1'),
          ),
          controlPlaneStateProvider('u1').overrideWith((ref) {
            subscriptions++;
            return controller.stream;
          }),
        ],
      ),
    );
    await tester.pumpAndSettle();

    // A visible composer must not dial the machine.
    expect(subscriptions, 0);

    await tester.tap(find.byType(ProjectChip));
    await tester.pump();
    await tester.pump();

    expect(subscriptions, 1);
    expect(find.text('Loading…'), findsOneWidget);
  });
}

void _noop() {}
