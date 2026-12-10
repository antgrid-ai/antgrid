// activateDrawerEntryById is the way into a session for every session row, NEEDS
// YOU row and launch-pad card, so its two failure-sensitive paths are held here
// without any row widget: a failed machine activation puts the exact prior
// target back, and a compound id that is not a drawer entry opens its project
// cold (always sending project:start) and focuses it.
import 'package:antgrid/models/drawer_entry.dart';
import 'package:antgrid/models/session_target.dart';
import 'package:antgrid/providers/agent_transport.dart';
import 'package:antgrid/providers/control_plane.dart';
import 'package:antgrid/providers/drawer_entries.dart';
import 'package:antgrid/providers/recent_agents.dart';
import 'package:antgrid/services/account_agents_api.dart';
import 'package:antgrid/services/control_plane_client.dart';
import 'package:antgrid/storage/recent_agents_store.dart';
import 'package:antgrid/widgets/drawer_entry_row.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';

import '../helpers/fake_agent_transport.dart';
import '../helpers/prefs_test_mock.dart';
import '../helpers/test_store_overrides.dart';

const _remoteEntryId = 'remote-device.project';
const _inventoryEntryId = 'inventory-device';

RecentAgent _recentAgent([String id = _remoteEntryId]) {
  final now = DateTime(2026, 1, 1);
  return RecentAgent(
    agentDeviceId: id,
    agentLabel: 'Remote Agent',
    agentEd25519Pubkey: '',
    relayUrl: 'wss://relay.example.test/ws',
    pairedAt: now,
    lastConnectedAt: now,
  );
}

InventoryAgent _inventoryAgent() => InventoryAgent(
  deviceUuid: _inventoryEntryId,
  displayName: 'Inventory Agent',
  platform: 'windows',
  ed25519Pub: '',
  relayUrl: 'wss://relay.example.test/ws',
);

class _SeededRecentAgentsNotifier extends RecentAgentsNotifier {
  _SeededRecentAgentsNotifier(this._seed);
  final List<RecentAgent> _seed;
  @override
  List<RecentAgent> build() {
    super.build();
    return _seed;
  }
}

Widget _harness({
  required List<Override> overrides,
  required SessionTarget? priorTarget,
  required String entryId,
}) {
  return ProviderScope(
    overrides: overrides,
    child: MaterialApp(
      home: Scaffold(
        body: Consumer(
          builder: (context, ref, _) => TextButton(
            key: const Key('activate'),
            onPressed: () {
              ref.read(selectedTargetProvider.notifier).set(priorTarget);
              activateDrawerEntryById(context, ref.container, entryId);
            },
            child: const Text('activate'),
          ),
        ),
      ),
    ),
  );
}

ProviderContainer _container(WidgetTester tester) => ProviderScope.containerOf(
  tester.element(find.byKey(const Key('activate'))),
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Future<void> expectFailedRemoteActivationRestores(
    WidgetTester tester, {
    required DrawerEntry entry,
    required SessionTarget? priorTarget,
  }) async {
    useInMemoryPrefs();
    final stores = await buildTestStoreOverrides();
    addTearDown(stores.close);

    await tester.pumpWidget(
      _harness(
        overrides: [
          ...stores.overrides,
          drawerEntriesProvider.overrideWithValue([entry]),
          // An unreachable machine surfaces as its transport rejecting, which
          // is what the restore hangs off.
          agentTransportForProvider.overrideWith(
            (ref, id) async => throw StateError('forced connect failure'),
          ),
        ],
        priorTarget: priorTarget,
        entryId: entry.id,
      ),
    );

    await tester.tap(find.byKey(const Key('activate')));
    await tester.pumpAndSettle();

    // Deleting the `set(priorTarget)` in either failure arm of
    // activateDrawerEntryById leaves the focus null here.
    expect(_container(tester).read(selectedTargetProvider), priorTarget);
  }

  group('failed machine activation', () {
    testWidgets('restores exact prior LocalProject', (tester) async {
      await expectFailedRemoteActivationRestores(
        tester,
        entry: RemoteAgentEntry(_recentAgent()),
        priorTarget: const LocalProject('local-project'),
      );
    });

    testWidgets('restores exact prior RemoteTarget.legacy', (tester) async {
      await expectFailedRemoteActivationRestores(
        tester,
        entry: RemoteAgentEntry(_recentAgent()),
        priorTarget: const RemoteTarget.legacy('prior-remote.project'),
      );
    });

    testWidgets('restores null prior target', (tester) async {
      await expectFailedRemoteActivationRestores(
        tester,
        entry: RemoteAgentEntry(_recentAgent()),
        priorTarget: null,
      );
    });

    testWidgets('inventory failure restores exact prior typed target', (
      tester,
    ) async {
      await expectFailedRemoteActivationRestores(
        tester,
        entry: InventoryAgentEntry(_inventoryAgent()),
        priorTarget: const RemoteTarget.legacy('prior-inventory.project'),
      );
    });
  });

  group('compound id that is not a drawer entry', () {
    const machineUuid = 'M';

    Future<FakeAgentTransport> pumpCold(
      WidgetTester tester, {
      required SessionTarget? priorTarget,
      required bool controlPlaneAvailable,
    }) async {
      useInMemoryPrefs();
      final stores = await buildTestStoreOverrides();
      addTearDown(stores.close);
      final cpTransport = FakeAgentTransport();
      addTearDown(cpTransport.dispose);

      await tester.pumpWidget(
        _harness(
          overrides: [
            ...stores.overrides,
            // 'M.p1' is not a drawer entry: that is what forces the cold path.
            drawerEntriesProvider.overrideWithValue(const []),
            recentAgentsProvider.overrideWith(
              () => _SeededRecentAgentsNotifier([
                _recentAgent('$machineUuid.someproj'),
              ]),
            ),
            // Keyed by the machine uuid, never the compound id: a
            // compound-keyed lookup would build the real provider and a real
            // transport with it.
            controlPlaneClientForProvider(machineUuid).overrideWith((
              ref,
            ) async {
              if (!controlPlaneAvailable) return null;
              final c = ControlPlaneClient(transport: cpTransport);
              ref.onDispose(c.dispose);
              return c;
            }),
          ],
          priorTarget: priorTarget,
          entryId: 'M.p1',
        ),
      );
      await tester.pumpAndSettle();
      return cpTransport;
    }

    testWidgets('opens the project cold: project:start sent, project focused', (
      tester,
    ) async {
      final cpTransport = await pumpCold(
        tester,
        priorTarget: null,
        controlPlaneAvailable: true,
      );
      final container = _container(tester);
      // Already advertised as running so awaiting it resolves at once; the
      // start must still be sent first.
      await container.read(controlPlaneClientForProvider(machineUuid).future);
      cpTransport.emit('agent:projects', {
        'projects': [
          {'projectId': 'p1', 'running': true},
        ],
      });
      await tester.pump();

      await tester.tap(find.byKey(const Key('activate')));
      await tester.pumpAndSettle();

      // Without the entry == null fall-through to the cold open, the tap is a
      // silent no-op and the focus stays null.
      expect(
        container.read(selectedTargetProvider),
        const RemoteProject(machineUuid: machineUuid, projectId: 'p1'),
      );
      expect(
        cpTransport.sent.where((m) => m['type'] == 'project:start'),
        isNotEmpty,
      );
    });

    testWidgets('a machine that cannot start it restores the prior target', (
      tester,
    ) async {
      await pumpCold(
        tester,
        priorTarget: const LocalProject('local-project'),
        controlPlaneAvailable: false,
      );

      await tester.tap(find.byKey(const Key('activate')));
      await tester.pumpAndSettle();

      expect(
        _container(tester).read(selectedTargetProvider),
        const LocalProject('local-project'),
      );
    });
  });
}
