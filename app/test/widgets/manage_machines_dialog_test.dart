import 'package:antgrid/design/ab_carbon.dart';
import 'package:antgrid/models/drawer_entry.dart';
import 'package:antgrid/providers/drawer_entries.dart';
import 'package:antgrid/providers/machine_directory.dart';
import 'package:antgrid/providers/project_work_status.dart';
import 'package:antgrid/providers/providers.dart';
import 'package:antgrid/providers/recent_sessions.dart';
import 'package:antgrid/providers/relay_connection.dart';
import 'package:antgrid/providers/supervisor_status.dart';
import 'package:antgrid/connection/supervisor_state.dart';
import 'package:antgrid/storage/recent_agents_store.dart';
import 'package:antgrid/widgets/manage_machines_dialog.dart';
import 'package:antgrid_relay_client/antgrid_relay_client.dart'
    show CryptoService;
import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/prefs_test_mock.dart';
import '../helpers/test_store_overrides.dart';

class _RecordingConnections extends MachineConnectionNotifier {
  final List<String> forgotten = [];

  @override
  Future<void> forgetMachine(String agentDeviceIdOrUuid) async {
    forgotten.add(agentDeviceIdOrUuid);
    ref.invalidate(machineDirectoryProvider);
  }
}

class _Manager extends MachineConnectionManager {
  _Manager() : super(crypto: CryptoService());

  @override
  MachineConnection? peek(String machineDeviceId) => null;
}

RemoteAgentEntry _remote(String uuid, String name) => RemoteAgentEntry(
  RecentAgent(
    agentDeviceId: uuid,
    agentLabel: name,
    agentEd25519Pubkey: 'pub',
    relayUrl: 'wss://relay.example.com',
    pairedAt: DateTime(2026, 1, 1),
    lastConnectedAt: DateTime(2026, 1, 2),
    hostMachineName: name,
  ),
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
  late _RecordingConnections connections;

  setUp(() async {
    useInMemoryPrefs();
    stores = await buildTestStoreOverrides();
    connections = _RecordingConnections();
  });

  tearDown(() async {
    await stores.close();
  });

  Future<void> settle(WidgetTester tester) async {
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));
  }

  Future<void> openDialog(WidgetTester tester) async {
    tester.view.physicalSize = const Size(900, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    const machines = [
      MachineInfo(id: 'local', name: 'Alpha', isLocal: true, online: true),
      MachineInfo(id: 'beta', name: 'Beta', isLocal: false, online: true),
      MachineInfo(id: 'gamma', name: 'Gamma', isLocal: false, online: false),
    ];
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          ...stores.overrides,
          machineDirectoryProvider.overrideWith(
            (_) => [
              for (final m in machines)
                if (!connections.forgotten.contains(m.id)) m,
            ],
          ),
          drawerEntriesProvider.overrideWithValue([
            _remote('beta', 'Beta'),
            _remote('gamma', 'Gamma'),
          ]),
          recentSessionsProvider.overrideWithValue(const []),
          recentSessionStatusesProvider.overrideWithValue(const {}),
          relayConnectionManagerProvider.overrideWithValue(_Manager()),
          machineConnectionProvider.overrideWith(() => connections),
          for (final id in ['beta', 'gamma']) ...[
            supervisorStatusProvider(
              id,
            ).overrideWith((_) => Stream.value(const Connected())),
            centralControlConflictProvider(
              id,
            ).overrideWith((_) => Stream.value(false)),
          ],
        ],
        child: MaterialApp(
          home: AbCarbonScope(
            child: Scaffold(
              body: Builder(
                builder: (context) => TextButton(
                  onPressed: () => showManageMachinesDialog(context),
                  child: const Text('open'),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await settle(tester);
  }

  Finder forgetButton(String name) => find.byWidgetPredicate(
    (w) => w is CarbonButton && w.semanticLabel == 'Forget $name',
  );

  windowsTest('lists every machine, offline ones too', (tester) async {
    await openDialog(tester);
    expect(find.text('Alpha'), findsOneWidget);
    expect(find.text('Beta'), findsOneWidget);
    expect(find.text('Gamma'), findsOneWidget);
    expect(find.text('This machine'), findsOneWidget);
    expect(find.textContaining('Offline'), findsOneWidget);
  });

  windowsTest('the local machine has no Forget', (tester) async {
    await openDialog(tester);
    expect(forgetButton('Alpha'), findsNothing);
    expect(forgetButton('Beta'), findsOneWidget);
    expect(forgetButton('Gamma'), findsOneWidget);
  });

  windowsTest('Forget asks first, then forgets by agent device id', (
    tester,
  ) async {
    await openDialog(tester);
    await tester.tap(forgetButton('Gamma'));
    await settle(tester);

    // The question replaces the list; no second modal is opened.
    expect(find.byType(CarbonModal), findsOneWidget);
    expect(find.text('Forget Gamma'), findsOneWidget);
    expect(connections.forgotten, isEmpty);
    await tester.tap(find.widgetWithText(CarbonButton, 'Forget'));
    await settle(tester);

    expect(connections.forgotten, ['gamma']);
  });

  windowsTest('focus lands on a surviving control after Forget', (
    tester,
  ) async {
    await openDialog(tester);
    // Keyboard-style: the Forget button holds focus when the confirm opens, so
    // the confirm hands focus back to a button that is about to disappear.
    Focus.of(tester.element(forgetButton('Gamma'))).requestFocus();
    await tester.pump();
    await tester.tap(forgetButton('Gamma'));
    await settle(tester);
    await tester.tap(find.widgetWithText(CarbonButton, 'Forget'));
    await settle(tester);

    expect(forgetButton('Gamma'), findsNothing);
    final focused = FocusManager.instance.primaryFocus;
    expect(focused, isNotNull);
    expect(focused!.context, isNotNull);
    // A scope holding focus itself means no control has it.
    expect(focused, isNot(isA<FocusScopeNode>()));
    expect(
      find.descendant(
        of: find.byType(CarbonModal),
        matching: find.byElementPredicate((e) => e == focused.context),
      ),
      findsOneWidget,
    );
  });

  windowsTest('cancelling the confirm forgets nothing', (tester) async {
    await openDialog(tester);
    await tester.tap(forgetButton('Beta'));
    await settle(tester);
    await tester.tap(find.text('Cancel'));
    await settle(tester);

    expect(connections.forgotten, isEmpty);
    expect(forgetButton('Beta'), findsOneWidget);
  });

  windowsTest('Escape leaves the question and returns focus to its row', (
    tester,
  ) async {
    await openDialog(tester);
    await tester.tap(forgetButton('Beta'));
    await settle(tester);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await settle(tester);

    expect(find.text('Machines'), findsOneWidget);
    expect(connections.forgotten, isEmpty);
    expect(
      find.descendant(
        of: forgetButton('Beta'),
        matching: find.byElementPredicate(
          (e) => e == FocusManager.instance.primaryFocus?.context,
        ),
      ),
      findsOneWidget,
    );
  });

  windowsTest('Close dismisses the dialog', (tester) async {
    await openDialog(tester);
    await tester.tap(find.bySemanticsLabel('Close'));
    await settle(tester);

    expect(find.text('Gamma'), findsNothing);
  });
}
