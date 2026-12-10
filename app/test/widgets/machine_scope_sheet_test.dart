import 'package:antgrid/connection/supervisor_state.dart';
import 'package:antgrid/design/ab_carbon.dart';
import 'package:antgrid/models/recent_session_row.dart';
import 'package:antgrid/providers/machine_directory.dart';
import 'package:antgrid/providers/machine_scope.dart';
import 'package:antgrid/providers/project_index.dart';
import 'package:antgrid/providers/project_work_status.dart';
import 'package:antgrid/providers/recent_sessions.dart';
import 'package:antgrid/providers/relay_connection.dart';
import 'package:antgrid/providers/supervisor_status.dart';
import 'package:antgrid/widgets/machine_scope_sheet.dart';
import 'package:antgrid/widgets/manage_machines_dialog.dart';
import 'package:antgrid_relay_client/antgrid_relay_client.dart'
    show CryptoService;
import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';

import '../helpers/prefs_test_mock.dart';
import '../helpers/test_store_overrides.dart';

class _Manager extends MachineConnectionManager {
  _Manager() : super(crypto: CryptoService());

  @override
  MachineConnection? peek(String machineDeviceId) => null;
}

ProjectView _view(int live) => ProjectView(
  group: const ProjectGroup(key: 'name:p', name: 'p', members: []),
  members: const [],
  machines: const [],
  hasSessionsAnywhere: true,
  sessions: const <RecentSessionRow>[],
  liveCount: live,
  needsYouCount: 0,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late TestStoreOverrides stores;
  const alpha = MachineInfo(
    id: 'alpha',
    name: 'alpha-box',
    isLocal: false,
    online: true,
  );
  const beta = MachineInfo(
    id: 'beta',
    name: 'beta-box',
    isLocal: false,
    online: true,
    remoteAccessEnabled: true,
  );
  const locked = MachineInfo(
    id: 'locked',
    name: 'locked-box',
    isLocal: false,
    online: true,
    remoteAccessEnabled: false,
  );
  const away = MachineInfo(
    id: 'away',
    name: 'away-box',
    isLocal: false,
    online: false,
  );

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
  }) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final overrides = <Override>[
      ...stores.overrides,
      machineDirectoryProvider.overrideWithValue(machines),
      recentSessionsProvider.overrideWithValue(const []),
      recentSessionStatusesProvider.overrideWithValue(const {}),
      projectViewsProvider.overrideWithValue([_view(running)]),
      relayConnectionManagerProvider.overrideWithValue(_Manager()),
      for (final m in machines) ...[
        supervisorStatusProvider(
          m.id,
        ).overrideWith((_) => Stream.value(const Connected())),
        centralControlConflictProvider(
          m.id,
        ).overrideWith((_) => Stream.value(false)),
      ],
    ];
    await tester.pumpWidget(
      ProviderScope(
        overrides: overrides,
        child: const MaterialApp(
          home: AbCarbonScope(
            child: Scaffold(body: SafeArea(child: MobileScopeButton())),
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump();
  }

  Future<void> openSheet(WidgetTester tester) async {
    await tester.tap(find.byType(MobileScopeButton));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
  }

  ProviderContainer containerOf(WidgetTester tester) =>
      ProviderScope.containerOf(tester.element(find.byType(MobileScopeButton)));

  Finder text(String s) => find.text(s);

  group('button', () {
    testWidgets('shows with a single machine and says what is in scope', (
      tester,
    ) async {
      final handle = tester.ensureSemantics();
      await pump(tester, machines: [alpha], running: 2);
      expect(find.byType(MobileScopeButton), findsOneWidget);
      expect(text('All online machines'), findsOneWidget);
      expect(text('1 online · 2 running'), findsOneWidget);
      expect(
        find.bySemanticsLabel('Machine scope: All online machines, 1 online · 2 running'),
        findsOneWidget,
      );
      handle.dispose();
    });

    testWidgets('is at least 44 tall', (tester) async {
      await pump(tester, machines: [alpha]);
      expect(
        tester.getSize(find.byType(MobileScopeButton)).height,
        greaterThanOrEqualTo(44),
      );
    });

    testWidgets('does not count a remote-off machine as online', (
      tester,
    ) async {
      await pump(tester, machines: [alpha, beta, locked, away]);
      expect(text('2 online · idle'), findsOneWidget);
    });
  });

  group('sheet', () {
    testWidgets('lists online machines with check state, not offline ones', (
      tester,
    ) async {
      await pump(tester, machines: [alpha, beta, away]);
      containerOf(tester).read(machineScopeProvider.notifier).toggle('beta');
      await tester.pump();
      await openSheet(tester);

      expect(text('Machines'), findsOneWidget);
      // The opener's label also names alpha-box, so match inside the rows.
      Finder inRows(String name) => find.descendant(
        of: find.byType(CarbonCheckbox),
        matching: find.text(name),
      );
      expect(inRows('alpha-box'), findsOneWidget);
      expect(inRows('beta-box'), findsOneWidget);
      expect(text('away-box'), findsNothing);
      final boxes = tester
          .widgetList<CarbonCheckbox>(find.byType(CarbonCheckbox))
          .toList();
      expect(boxes.map((b) => b.value), [true, false]);
    });

    testWidgets('a remote-off machine renders locked and does not toggle', (
      tester,
    ) async {
      await pump(tester, machines: [alpha, locked]);
      await openSheet(tester);

      expect(text('locked-box'), findsOneWidget);
      expect(text('Remote access is off on this machine'), findsOneWidget);
      expect(find.byType(CarbonCheckbox), findsOneWidget);
      expect(
        find.byWidgetPredicate(
          (w) => w is CarbonIcon && w.icon == CarbonIcons.locked,
        ),
        findsOneWidget,
      );
      final before = containerOf(tester).read(machineScopeProvider);
      await tester.tap(text('locked-box'));
      await tester.pump();
      expect(containerOf(tester).read(machineScopeProvider), before);
    });

    testWidgets('an unknown remote-access state is selectable', (tester) async {
      await pump(tester, machines: [alpha]);
      await openSheet(tester);
      expect(find.byType(CarbonCheckbox), findsOneWidget);
      expect(text('Remote access is off on this machine'), findsNothing);
    });

    testWidgets('toggling a row updates the scope', (tester) async {
      await pump(tester, machines: [alpha, beta]);
      await openSheet(tester);

      await tester.tap(text('beta-box'));
      await tester.pump();
      final scope = containerOf(tester).read(machineScopeProvider);
      expect(scope.isChecked('beta'), isFalse);
      expect(scope.isChecked('alpha'), isTrue);
    });

    testWidgets('Select all re-checks every machine', (tester) async {
      await pump(tester, machines: [alpha, beta]);
      final notifier = containerOf(tester).read(machineScopeProvider.notifier)
        ..toggle('alpha')
        ..toggle('beta');
      await tester.pump();
      await openSheet(tester);

      await tester.tap(text('Select all'));
      await tester.pump();
      expect(notifier.state.excluded, isEmpty);
    });

    testWidgets('Manage machines closes the sheet and opens the dialog', (
      tester,
    ) async {
      await pump(tester, machines: [alpha, away]);
      await openSheet(tester);

      await tester.tap(text('Manage machines…'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));
      expect(find.byType(MachineScopeSheet), findsNothing);
      expect(find.byType(ManageMachinesDialog), findsOneWidget);
      // The dialog lists offline machines too; the sheet never does.
      expect(text('away-box'), findsOneWidget);
    });

    testWidgets('rows and links are at least 44 tall', (tester) async {
      await pump(tester, machines: [alpha, locked]);
      await openSheet(tester);

      for (final s in ['alpha-box', 'locked-box', 'Select all']) {
        final row = find.ancestor(
          of: text(s),
          matching: find.byType(ConstrainedBox),
        );
        final heights = [
          for (final e in row.evaluate())
            if ((e.widget as ConstrainedBox).constraints.minHeight >= 44)
              (e.renderObject! as RenderBox).size.height,
        ];
        expect(heights, isNotEmpty, reason: s);
      }
    });

    testWidgets('a locked row names its machine where checkbox rows do', (
      tester,
    ) async {
      await pump(tester, machines: [alpha, locked]);
      await openSheet(tester);

      final checked = tester.getTopLeft(
        find.descendant(
          of: find.byType(CarbonCheckbox),
          matching: text('alpha-box'),
        ),
      );
      final lockedName = tester.getTopLeft(text('locked-box'));
      // Both rows start at the same left edge, so equal dx means aligned names.
      expect(lockedName.dx, checked.dx);
    });

    testWidgets('closing the sheet returns focus to the button', (
      tester,
    ) async {
      await pump(tester, machines: [alpha]);
      await openSheet(tester);
      Navigator.of(tester.element(find.byType(MachineScopeSheet))).pop();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));

      final focused = FocusManager.instance.primaryFocus?.context;
      expect(focused, isNotNull);
      expect(
        find.ancestor(
          of: find.byElementPredicate((e) => e == focused),
          matching: find.byType(MobileScopeButton),
        ),
        findsOneWidget,
      );
    });

    testWidgets('docks to the bottom edge at full width', (tester) async {
      await pump(tester, machines: [alpha]);
      await openSheet(tester);

      final rect = tester.getRect(find.byType(CarbonModal));
      expect(rect.width, 390);
      expect(rect.bottom, 844);
    });
  });
}
