import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:antgrid/design/ab_carbon.dart';
import 'package:antgrid/design/ab_theme.dart';
import 'package:antgrid/models/recent_session_row.dart';
import 'package:antgrid/models/session_entry.dart';
import 'package:antgrid/models/project_catalog.dart' show kLocalMachineKey;
import 'package:antgrid/providers/account_agents.dart';
import 'package:antgrid/providers/first_run.dart';
import 'package:antgrid/providers/machine_tags.dart';
import 'package:antgrid/providers/new_session_picker.dart';
import 'package:antgrid/providers/new_session_start.dart';
import 'package:antgrid/providers/project_index.dart';
import 'package:antgrid/providers/session_timeline.dart';
import 'package:antgrid/services/app_settings_service.dart';
import 'package:antgrid/widgets/mobile_home.dart';
import 'package:antgrid/widgets/recent_sessions/starting_session_row.dart';

import '../helpers/carbon_guard.dart';
import '../helpers/prefs_test_mock.dart';
import '../helpers/test_store_overrides.dart';

/// The row renders nothing until a start is armed, and a zero-extent sliver
/// child is skipped by the default finders — so the container has to be built
/// here rather than looked up off an element that does not exist yet.
ProviderContainer _container(List<Override> overrides) {
  final container = ProviderContainer(overrides: overrides);
  addTearDown(container.dispose);
  return container;
}

Widget _host(ProviderContainer container, Widget child) {
  return UncontrolledProviderScope(
    container: container,
    child: MaterialApp(
      theme: buildAbTheme(),
      home: Scaffold(body: AbCarbonScope(child: child)),
    ),
  );
}

void _begin(
  ProviderContainer container, {
  NewSessionStartPhase phase = NewSessionStartPhase.activating,
  String deviceName = 'mac-studio',
  String title = 'Fix the parser',
}) {
  container
      .read(newSessionStartProgressProvider.notifier)
      .begin(
        phase: phase,
        targetId: 'M.p1',
        targetName: 'antgrid',
        deviceName: deviceName,
        agentLabel: 'Claude Code',
        isolated: false,
        title: title,
      );
}

String _phaseText(WidgetTester tester) =>
    tester.widget<Text>(find.byKey(startingSessionPhaseKey)).data!;

RecentSessionRow _recentRow() => RecentSessionRow(
  session: const SessionEntry(
    id: 's1',
    name: 'Fix auth bug',
    createdAt: 0,
    lastUsedAt: 1,
    archived: false,
    running: false,
  ),
  origin: const RecentOrigin(
    isLocal: true,
    registrationId: 'p',
    projectId: 'p',
    machineUuid: null,
    projectName: 'antgrid',
    deviceName: 'This device',
  ),
);

void main() {
  testWidgets(
    'appears while a start runs, tracks the phase, and leaves on end',
    (tester) async {
      final container = _container(const []);
      await tester.pumpWidget(_host(container, const StartingSessionRow()));
      await tester.pump();

      expect(find.byKey(startingSessionRowKey), findsNothing);

      _begin(container);
      // Never pumpAndSettle: the row's spinner animates forever.
      await tester.pump();

      expect(find.byKey(startingSessionRowKey), findsOneWidget);
      expect(find.text('Starting'), findsOneWidget);
      expect(abWidgetsInScope(tester), isEmpty);
      expect(find.text('Fix the parser'), findsOneWidget);
      expect(find.text('mac-studio · antgrid'), findsOneWidget);
      expect(_phaseText(tester), 'Waking mac-studio…');

      container
          .read(newSessionStartProgressProvider.notifier)
          .advance(NewSessionStartPhase.preparing);
      await tester.pump();
      expect(_phaseText(tester), 'Preparing workspace…');

      container.read(newSessionStartProgressProvider.notifier).end();
      await tester.pump();
      expect(find.byKey(startingSessionRowKey), findsNothing);
    },
  );

  testWidgets('a local start names the project alone', (tester) async {
    final container = _container(const []);
    await tester.pumpWidget(_host(container, const StartingSessionRow()));
    // An empty deviceName is the local signal: there is no machine to wake, so
    // neither the subtitle nor the phase copy may invent one.
    _begin(container, deviceName: '');
    await tester.pump();

    expect(find.text('antgrid'), findsOneWidget);
    expect(_phaseText(tester), 'Opening antgrid…');
  });

  testWidgets('is not tappable', (tester) async {
    final container = _container(const []);
    await tester.pumpWidget(_host(container, const StartingSessionRow()));
    _begin(container);
    await tester.pump();

    // The composer owns the only Stop; a row for a session that does not exist
    // yet has nothing to open.
    final row = find.byKey(startingSessionRowKey);
    expect(
      find.descendant(of: row, matching: find.byType(GestureDetector)),
      findsNothing,
    );
    expect(
      find.descendant(of: row, matching: find.byType(InkWell)),
      findsNothing,
    );
    // Static means no onPressed: the Carbon row then builds no focus stop and
    // announces itself as one non-button node.
    final listRow = find.descendant(
      of: row,
      matching: find.byType(CarbonContainedListRow),
    );
    expect(tester.widget<CarbonContainedListRow>(listRow).onPressed, isNull);

    await tester.tap(row, warnIfMissed: false);
    await tester.pump();

    expect(tester.takeException(), isNull);
    expect(find.byKey(startingSessionRowKey), findsOneWidget);
  });

  testWidgets('mounts in the empty home', (tester) async {
    // The first session a user ever starts is started from a home with no
    // projects on it, which renders no session list at all.
    useInMemoryPrefs();
    final stores = await buildTestStoreOverrides();
    addTearDown(stores.close);
    final container = _container([
      ...stores.overrides,
      projectViewsProvider.overrideWithValue(const []),
      sidebarGroupByProvider.overrideWithValue(SidebarGroupBy.date),
      accountAgentsProvider.overrideWith((_) async => const []),
      firstRunChecklistVisibleProvider.overrideWithValue(false),
      newSessionHasValidTargetProvider.overrideWithValue(true),
    ]);
    await tester.pumpWidget(_host(container, const MobileHome()));
    await tester.pump();

    expect(find.text('No projects yet'), findsOneWidget);
    expect(find.byKey(startingSessionRowKey), findsNothing);

    _begin(container, phase: NewSessionStartPhase.creating);
    await tester.pump();

    expect(find.byKey(startingSessionRowKey), findsOneWidget);
    expect(_phaseText(tester), 'Creating session…');
    expect(find.text('No projects yet'), findsOneWidget);
  });

  testWidgets('sits above the sessions when there are some', (tester) async {
    useInMemoryPrefs();
    final stores = await buildTestStoreOverrides();
    addTearDown(stores.close);
    final row = _recentRow();
    final member = ProjectMember(
      machineId: kLocalMachineKey,
      entryId: 'p',
      projectId: 'p',
      name: 'antgrid',
    );
    final view = ProjectView(
      group: ProjectGroup(key: 'name:antgrid', name: 'antgrid', members: [member]),
      members: [member],
      machines: const [],
      hasSessionsAnywhere: true,
      sessions: [row],
      liveCount: 0,
      needsYouCount: 0,
    );
    final container = _container([
      ...stores.overrides,
      projectViewsProvider.overrideWithValue([view]),
      inScopeProjectViewsProvider.overrideWithValue([view]),
      projectGroupByEntryProvider.overrideWithValue({'p': view.group}),
      machineShortTagsProvider.overrideWithValue(const {}),
      sidebarGroupByProvider.overrideWithValue(SidebarGroupBy.date),
      sessionDateBucketsProvider.overrideWithValue(
        // The row was last used one millisecond after the epoch, so "now" is
        // pinned there to put it under Today.
        groupSessionsByDate([row], DateTime.fromMillisecondsSinceEpoch(1)),
      ),
    ]);
    await tester.pumpWidget(_host(container, const MobileHome()));
    await tester.pump();

    _begin(container);
    await tester.pump();

    expect(find.byKey(startingSessionRowKey), findsOneWidget);
    expect(
      tester.getTopLeft(find.byKey(startingSessionRowKey)).dy,
      lessThan(tester.getTopLeft(find.text('Fix auth bug')).dy),
    );
  });
}
