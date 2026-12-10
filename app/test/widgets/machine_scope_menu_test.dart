import 'dart:ui' show CheckedState;

import 'package:antgrid/connection/supervisor_state.dart';
import 'package:antgrid/design/ab_carbon.dart';
import 'package:antgrid/launcher/host_controller.dart';
import 'package:antgrid/models/agent_work_status.dart';
import 'package:antgrid/models/recent_session_row.dart';
import 'package:antgrid/models/session_entry.dart';
import 'package:antgrid/providers/control_plane.dart'
    show hostControllerProvider;
import 'package:antgrid/providers/demo_mode.dart';
import 'package:antgrid/providers/host_status.dart' show hostStatusProvider;
import 'package:antgrid/providers/machine_directory.dart';
import 'package:antgrid/providers/machine_scope.dart';
import 'package:antgrid/providers/project_index.dart';
import 'package:antgrid/providers/project_work_status.dart';
import 'package:antgrid/providers/recent_sessions.dart';
import 'package:antgrid/providers/relay_connection.dart';
import 'package:antgrid/providers/supervisor_status.dart';
import 'package:antgrid/providers/value_controller.dart';
import 'package:antgrid/widgets/carbon_status_dot.dart';
import 'package:antgrid/widgets/machine_scope_menu.dart';
import 'package:antgrid_relay_client/antgrid_relay_client.dart'
    show CryptoService;
import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';

import '../helpers/prefs_test_mock.dart';
import '../helpers/test_store_overrides.dart';

class _FakeConnection implements MachineConnection {
  int retries = 0;

  @override
  void retry() => retries++;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FakeManager extends MachineConnectionManager {
  _FakeManager(this.connections) : super(crypto: CryptoService());

  final Map<String, _FakeConnection> connections;

  @override
  MachineConnection? peek(String machineDeviceId) =>
      connections[machineDeviceId];
}

class _FakeHost extends HostController {
  int retries = 0;

  @override
  Future<void> retryNow() async => retries++;
}

MachineInfo _machine(
  String id,
  String name, {
  bool online = true,
  bool local = false,
}) => MachineInfo(id: id, name: name, isLocal: local, online: online);

ProjectView _view(int live) => ProjectView(
  group: const ProjectGroup(key: 'name:p', name: 'p', members: []),
  members: const [],
  machines: const [],
  hasSessionsAnywhere: true,
  sessions: const <RecentSessionRow>[],
  liveCount: live,
  needsYouCount: 0,
);

// The override must be cleared inside the test body: the framework checks
// foundation debug variables before tearDown callbacks run.
void windowsTest(String name, Future<void> Function(WidgetTester) body) {
  testWidgets(name, (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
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
  final alpha = _machine('local', 'Alpha', local: true);
  final beta = _machine('beta', 'Beta');
  final gamma = _machine('gamma', 'Gamma', online: false);

  setUp(() async {
    useInMemoryPrefs();
    stores = await buildTestStoreOverrides();
  });

  tearDown(() async {
    await stores.close();
  });

  Future<void> pump(
    WidgetTester tester, {
    required List<MachineInfo> machines,
    int running = 0,
    Set<String> conflicts = const {},
    Map<String, _FakeConnection> connections = const {},
    bool demo = false,
    VoidCallback? onRefresh,
    HostPhase hostPhase = HostPhase.up,
    _FakeHost? host,
  }) async {
    tester.view.physicalSize = const Size(800, 700);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final overrides = <Override>[
      ...stores.overrides,
      machineDirectoryProvider.overrideWithValue(machines),
      recentSessionsProvider.overrideWithValue(const []),
      recentSessionStatusesProvider.overrideWithValue(const {}),
      projectViewsProvider.overrideWithValue([_view(running)]),
      relayConnectionManagerProvider.overrideWithValue(
        _FakeManager(connections),
      ),
      hostStatusProvider.overrideWith((_) => Stream.value(HostStatus(hostPhase))),
      if (host != null) hostControllerProvider.overrideWithValue(host),
      if (demo) demoModeProvider.overrideWith(() => ValueController(true)),
      for (final m in machines) ...[
        supervisorStatusProvider(
          m.id,
        ).overrideWith((_) => Stream.value(const Connected())),
        centralControlConflictProvider(
          m.id,
        ).overrideWith((_) => Stream.value(conflicts.contains(m.id))),
      ],
    ];
    await tester.pumpWidget(
      ProviderScope(
        overrides: overrides,
        child: MaterialApp(
          home: AbCarbonScope(
            child: Scaffold(
              body: Align(
                alignment: Alignment.bottomLeft,
                child: SizedBox(
                  width: 300,
                  child: MachineScopeButton(onRefresh: onRefresh),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump();
  }

  Future<void> settle(WidgetTester tester) async {
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
  }

  Future<void> openMenu(WidgetTester tester) async {
    await tester.tap(find.byType(CarbonInteraction).first);
    await settle(tester);
  }

  ProviderContainer containerOf(WidgetTester tester) =>
      ProviderScope.containerOf(tester.element(find.byType(MachineScopeButton)));

  group('pure helpers', () {
    test('scope summary says idle when nothing runs', () {
      expect(machineScopeSummary(3, 1), '3 online · 1 running');
      expect(machineScopeSummary(3, 0), '3 online · idle');
    });

    test('status line for an offline and an online idle machine', () {
      expect(machineStatusLine(gamma, const [], const {}), 'Offline');
      expect(machineStatusLine(beta, const [], const {}), 'Online · idle');
      expect(machineActivityLine(beta, const [], const {}), isNull);
    });

    test('a busy remote machine keeps the Online prefix, local stays bare', () {
      final rows = [
        const RecentSessionRow(
          origin: RecentOrigin(
            isLocal: false,
            registrationId: 'beta.p',
            projectId: 'p',
            machineUuid: 'beta',
            projectName: 'p',
            deviceName: 'Beta',
          ),
          session: SessionEntry(
            id: 's1',
            name: 't',
            createdAt: 0,
            lastUsedAt: 1,
            archived: false,
            running: true,
          ),
        ),
      ];
      final statuses = {
        recentStatusKey('beta.p', 's1'): AgentWorkStatus.working,
      };
      expect(machineStatusLine(beta, rows, statuses), 'Online · 1 running');
      expect(machineStatusLine(alpha, rows, statuses), 'Online · idle');
    });
  });

  group('trigger', () {
    windowsTest('is hidden with a single healthy machine', (tester) async {
      await pump(tester, machines: [alpha]);
      expect(find.byType(CarbonMenu), findsNothing);
    });

    windowsTest('is hidden in demo', (tester) async {
      await pump(tester, machines: [alpha, beta], demo: true);
      expect(find.byType(CarbonMenu), findsNothing);
    });

    windowsTest('is shown with one conflicted machine and says so', (
      tester,
    ) async {
      final handle = tester.ensureSemantics();
      await pump(tester, machines: [beta], conflicts: {'beta'});
      expect(find.byType(CarbonMenu), findsOneWidget);
      expect(
        find.bySemanticsLabel(RegExp('connection problem')),
        findsOneWidget,
      );
      expect(
        find.byWidgetPredicate(
          (w) => w is CarbonIcon && w.icon == CarbonIcons.warningAltFilled,
        ),
        findsOneWidget,
      );
      handle.dispose();
    });

    windowsTest('shows its label and the online and running counts', (
      tester,
    ) async {
      await pump(tester, machines: [alpha, beta, gamma], running: 1);
      expect(find.text('All online machines'), findsOneWidget);
      expect(find.text('2 online · 1 running'), findsOneWidget);
    });

    windowsTest('is at least a minimum target tall', (tester) async {
      await pump(tester, machines: [alpha, beta]);
      final t = CarbonTheme.of(tester.element(find.byType(CarbonInteraction)));
      expect(
        tester.getSize(find.byType(CarbonInteraction).first).height,
        greaterThanOrEqualTo(t.minTarget),
      );
    });
  });

  group('local bridge', () {
    windowsTest('a failed bridge shows the button on one machine', (
      tester,
    ) async {
      await pump(tester, machines: [alpha], hostPhase: HostPhase.failed);
      expect(find.byType(CarbonMenu), findsOneWidget);
      expect(
        find.byWidgetPredicate(
          (w) => w is CarbonIcon && w.icon == CarbonIcons.warningAltFilled,
        ),
        findsOneWidget,
      );
    });

    windowsTest('an idle bridge is not a problem', (tester) async {
      await pump(tester, machines: [alpha], hostPhase: HostPhase.idle);
      expect(find.byType(CarbonMenu), findsNothing);
    });

    windowsTest('Restart bridge retries the host', (tester) async {
      final host = _FakeHost();
      await pump(
        tester,
        machines: [alpha, beta],
        hostPhase: HostPhase.failed,
        host: host,
      );
      await openMenu(tester);
      expect(find.text('Retry Alpha'), findsNothing);
      await tester.tap(find.text('Restart bridge'));
      await settle(tester);
      expect(host.retries, 1);
    });

    windowsTest('a starting bridge reads as connecting', (tester) async {
      await pump(
        tester,
        machines: [alpha, beta],
        hostPhase: HostPhase.starting,
      );
      await openMenu(tester);
      final dots = tester
          .widgetList<CarbonLivenessDot>(find.byType(CarbonLivenessDot))
          .map((d) => d.liveness);
      expect(dots, contains(DrawerLiveness.connecting));
    });
  });

  group('menu', () {
    windowsTest('lists only online machines, with their check state', (
      tester,
    ) async {
      final handle = tester.ensureSemantics();
      await pump(tester, machines: [alpha, beta, gamma]);
      containerOf(tester).read(machineScopeProvider.notifier).toggle('beta');
      await openMenu(tester);

      // With Beta unchecked the trigger label also reads "Alpha"; the menu
      // row is the later one in the overlay.
      expect(find.text('Alpha'), findsNWidgets(2));
      expect(find.text('Beta'), findsOneWidget);
      expect(find.text('Gamma'), findsNothing);
      expect(
        tester.getSemantics(find.text('Alpha').last).flagsCollection.isChecked,
        CheckedState.isTrue,
      );
      expect(
        tester.getSemantics(find.text('Beta')).flagsCollection.isChecked,
        CheckedState.isFalse,
      );
      handle.dispose();
    });

    windowsTest('toggling a machine keeps the menu open and updates scope', (
      tester,
    ) async {
      await pump(tester, machines: [alpha, beta]);
      await openMenu(tester);
      await tester.tap(find.text('Beta'));
      await settle(tester);

      expect(find.text('Beta'), findsOneWidget);
      expect(find.text('Select all'), findsOneWidget);
      expect(containerOf(tester).read(machineScopeProvider).excluded, {
        'beta',
      });
    });

    windowsTest('closing a pointer-opened menu returns focus to the trigger', (
      tester,
    ) async {
      await pump(tester, machines: [alpha, beta]);
      await openMenu(tester);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await settle(tester);

      final trigger = tester.widget<CarbonInteraction>(
        find.byType(CarbonInteraction).first,
      );
      expect(trigger.focusNode, isNotNull);
      expect(trigger.focusNode!.hasPrimaryFocus, isTrue);
    });

    windowsTest('the chevron turns half a turn instead of swapping glyphs', (
      tester,
    ) async {
      await pump(tester, machines: [alpha, beta]);
      final turning = find.descendant(
        of: find.byType(MachineScopeButton),
        matching: find.byType(AnimatedRotation),
      );
      expect(tester.widget<AnimatedRotation>(turning).turns, 0);
      await openMenu(tester);
      expect(tester.widget<AnimatedRotation>(turning).turns, 0.5);
    });

    windowsTest('Select all checks every machine', (tester) async {
      await pump(tester, machines: [alpha, beta]);
      await openMenu(tester);
      await tester.tap(find.text('Beta'));
      await settle(tester);
      await tester.tap(find.text('Select all'));
      await settle(tester);

      expect(containerOf(tester).read(machineScopeProvider).excluded, isEmpty);
    });

    windowsTest('Refresh sessions calls onRefresh', (tester) async {
      var refreshed = 0;
      await pump(
        tester,
        machines: [alpha, beta],
        onRefresh: () => refreshed++,
      );
      await openMenu(tester);
      await tester.tap(find.text('Refresh sessions'));
      await settle(tester);

      expect(refreshed, 1);
    });

    windowsTest('Refresh sessions is absent without onRefresh', (
      tester,
    ) async {
      await pump(tester, machines: [alpha, beta]);
      await openMenu(tester);
      expect(find.text('Select all'), findsOneWidget);
      expect(find.text('Refresh sessions'), findsNothing);
    });

    windowsTest('a conflicted machine offers Retry, which retries it', (
      tester,
    ) async {
      final connection = _FakeConnection();
      await pump(
        tester,
        machines: [alpha, beta],
        conflicts: {'beta'},
        connections: {'beta': connection},
      );
      await openMenu(tester);

      expect(find.text('Retry Alpha'), findsNothing);
      expect(find.text('Connection conflict'), findsOneWidget);
      final dot = tester
          .widgetList<CarbonLivenessDot>(find.byType(CarbonLivenessDot))
          .where((d) => d.liveness == DrawerLiveness.failed);
      expect(dot, hasLength(1));

      await tester.tap(find.text('Retry Beta'));
      await settle(tester);
      expect(connection.retries, 1);
    });

    windowsTest('Manage machines opens the Machines dialog with offline ones', (
      tester,
    ) async {
      await pump(tester, machines: [alpha, beta, gamma]);
      await openMenu(tester);
      await tester.tap(find.text('Manage machines…'));
      await settle(tester);

      expect(find.text('Machines'), findsWidgets);
      expect(find.text('Gamma'), findsOneWidget);
    });
  });
}
