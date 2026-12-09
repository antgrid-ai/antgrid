// The two-line row (name over project, optional machine tag) is the date-grouped
// sidebar's row. It must keep every behaviour of the single-line one while
// putting the status dot on the name's line, not centred between the lines.
import 'package:antgrid/design/ab_carbon.dart';
import 'package:antgrid/models/session_entry.dart';
import 'package:antgrid/project/project_session.dart';
import 'package:antgrid/project/project_session_registry.dart';
import 'package:antgrid/providers/agent_transport.dart';
import 'package:antgrid/providers/sessions.dart';
import 'package:antgrid/storage/cached_sessions_store.dart';
import 'package:antgrid/widgets/carbon_status_dot.dart';
import 'package:antgrid/widgets/session_row.dart';
import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/fake_agent_transport.dart';
import '../helpers/prefs_test_mock.dart';

const _projectId = 'proj-two-line';
const _sessionName = 'Diagnose terminal scrollback bug';

const _entry = SessionEntry(
  id: 'sess-1',
  name: _sessionName,
  createdAt: 0,
  lastUsedAt: 0,
  archived: false,
  running: true,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(useInMemoryPrefs);

  // The invariant check runs before tearDown, so the override has to be undone
  // inside the test body itself.
  void desktopTest(
    String name,
    Future<void> Function(WidgetTester tester) body,
  ) {
    testWidgets(name, (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      try {
        await body(tester);
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    });
  }

  Future<ProviderContainer> pumpRow(
    WidgetTester tester, {
    String? projectName,
    String? machineTag,
    String? machineName,
  }) async {
    final transport = FakeAgentTransport();
    final cache = await CachedSessionsStore.open();
    addTearDown(cache.close);
    final projectSession = ProjectSession(
      projectId: _projectId,
      transport: transport,
      mode: ProjectSessionMode.local,
      cachedSessionsStore: cache,
      onClose: () async => await transport.dispose(),
    );
    addTearDown(projectSession.close);
    final container = ProviderContainer(
      overrides: [
        selectedRegistrationIdProvider.overrideWithValue(_projectId),
        projectSessionProvider.overrideWith((ref, id) async => projectSession),
      ],
    );
    addTearDown(container.dispose);
    await container.read(projectSessionProvider(_projectId).future);
    container
        .read(projectSessionRegistryProvider.notifier)
        .touch(_projectId, isLocal: true);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          home: AbCarbonScope(
            child: Scaffold(
              body: SizedBox(
                width: 260,
                child: SessionRow(
                  entryId: _projectId,
                  session: _entry,
                  projectName: projectName,
                  machineTag: machineTag,
                  machineName: machineName,
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump();
    return container;
  }

  desktopTest('renders the name and the project as two lines, 44 tall', (
    tester,
  ) async {
    await pumpRow(tester, projectName: 'antgrid-public');

    final name = tester.getRect(find.text(_sessionName));
    final project = tester.getRect(find.text('antgrid-public'));
    expect(project.top, greaterThanOrEqualTo(name.bottom - 1));
    expect(tester.getSize(find.byType(SessionRow)).height, 44);
    await tester.pumpWidget(const SizedBox());
  });

  desktopTest('the status dot is centred on the name line', (tester) async {
    await pumpRow(tester, projectName: 'antgrid-public');

    final dot = tester.getCenter(find.byType(CarbonWorkStatusDot));
    final name = tester.getCenter(find.text(_sessionName));
    expect((dot.dy - name.dy).abs(), lessThanOrEqualTo(1));
    await tester.pumpWidget(const SizedBox());
  });

  desktopTest('a machine tag shows on the second line only when given', (
    tester,
  ) async {
    await pumpRow(tester, projectName: 'antgrid-public');
    expect(find.byType(CarbonTag), findsNothing);
    await tester.pumpWidget(const SizedBox());
    await tester.pump();

    await pumpRow(tester, projectName: 'antgrid-public', machineTag: 'DESK');
    expect(find.byType(CarbonTag), findsOneWidget);
    final tag = tester.getRect(find.byType(CarbonTag));
    final project = tester.getRect(find.text('antgrid-public'));
    final name = tester.getRect(find.text(_sessionName));
    expect(tag.left, greaterThan(project.right - 1));
    expect(tag.top, greaterThanOrEqualTo(name.bottom - 1));
    expect((tag.center.dy - project.center.dy).abs(), lessThanOrEqualTo(1));
    expect(tester.getSize(find.byType(SessionRow)).height, 44);
    await tester.pumpWidget(const SizedBox());
  });

  desktopTest('larger text grows the project line instead of clipping it', (
    tester,
  ) async {
    await pumpRow(tester, projectName: 'antgrid-public');
    final base = tester.getRect(find.text('antgrid-public')).height;
    await tester.pumpWidget(const SizedBox());
    await tester.pump();

    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await pumpRow(tester, projectName: 'antgrid-public');
    final project = tester.getRect(find.text('antgrid-public'));
    final row = tester.getRect(find.byType(SessionRow));
    final line = tester.getSize(
      find.ancestor(of: find.text('antgrid-public'), matching: find.byType(Row)).first,
    );
    final dot = tester.getCenter(find.byType(CarbonWorkStatusDot));
    final nameCentre = tester.getCenter(find.text(_sessionName));
    expect(project.height, greaterThan(base));
    expect(project.bottom, lessThanOrEqualTo(row.bottom + 1));
    expect(line.height, greaterThanOrEqualTo(project.height));
    expect(row.height, greaterThan(44));
    expect((dot.dy - nameCentre.dy).abs(), lessThanOrEqualTo(1));
    await tester.pumpWidget(const SizedBox());
  });

  desktopTest('without a project name the tag sits in the trailing slot', (
    tester,
  ) async {
    await pumpRow(tester, machineTag: 'DESK');

    expect(find.byType(CarbonTag), findsOneWidget);
    expect(find.text('DESK'), findsOneWidget);
    // Single line: nothing but the name is stacked above it.
    expect(tester.getSize(find.byType(SessionRow)).height, 32);
    final name = tester.getRect(find.text(_sessionName));
    final tag = tester.getRect(find.byType(CarbonTag));
    expect(tag.left, greaterThan(name.left));
    await tester.pumpWidget(const SizedBox());
  });

  desktopTest('the spoken name carries the project and the machine', (
    tester,
  ) async {
    final handle = tester.ensureSemantics();
    await pumpRow(
      tester,
      projectName: 'antgrid-public',
      machineTag: 'DESK',
      machineName: 'DESKTOP-0LT318M',
    );

    expect(
      find.bySemanticsLabel(RegExp('antgrid-public, on DESKTOP-0LT318M')),
      findsOneWidget,
    );
    handle.dispose();
    await tester.pumpWidget(const SizedBox());
  });

  desktopTest('the active session renders selected', (tester) async {
    final container = await pumpRow(tester, projectName: 'antgrid-public');
    expect(
      tester.widget<CarbonSideNavLink>(find.byType(CarbonSideNavLink)).current,
      isFalse,
    );

    container.read(activeSessionIdProvider.notifier).set(_entry.id);
    await tester.pump();

    expect(
      tester.widget<CarbonSideNavLink>(find.byType(CarbonSideNavLink)).current,
      isTrue,
    );
    await tester.pumpWidget(const SizedBox());
  });

  desktopTest('hovering still reveals the kebab', (tester) async {
    await pumpRow(tester, projectName: 'antgrid-public');
    final kebab = find.byType(CarbonOverflowMenu);
    bool shown() => tester
        .widget<Visibility>(
          find.ancestor(of: kebab, matching: find.byType(Visibility)).first,
        )
        .visible;
    expect(shown(), isFalse);

    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: Offset.zero);
    addTearDown(mouse.removePointer);
    await mouse.moveTo(tester.getCenter(find.byType(CarbonSideNavLink)));
    await tester.pump();

    expect(shown(), isTrue);
    await tester.pumpWidget(const SizedBox());
  });

  desktopTest('double-clicking still enters rename', (tester) async {
    await pumpRow(tester, projectName: 'antgrid-public');

    final row = find.byType(SessionRow);
    await tester.tap(row);
    await tester.pump(kDoubleTapMinTime);
    await tester.tap(row);
    await tester.pumpAndSettle();

    expect(find.byType(TextField), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });
}
