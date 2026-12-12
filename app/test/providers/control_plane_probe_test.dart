import 'package:antgrid/providers/account_agents.dart';
import 'package:antgrid/providers/agent_transport.dart';
import 'package:antgrid/providers/control_plane.dart';
import 'package:antgrid/providers/relay_connection.dart';
import 'package:antgrid/services/control_plane_client.dart';
import 'package:antgrid_relay_client/antgrid_relay_client.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/fake_agent_transport.dart';
import '../helpers/prefs_test_mock.dart';
import '../helpers/test_store_overrides.dart';

class _Rig {
  _Rig(this.stores, {required this.code}) {
    transport.requestHandler = (_, _) => throw RpcException(code, 'x');
    client = ControlPlaneClient(transport: transport);
    container = ProviderContainer(
      overrides: [
        ...stores.overrides,
        relayConnectionManagerProvider.overrideWithValue(manager),
        accountAgentsProvider.overrideWith((_) async => const []),
        controlPlaneClientForProvider('M').overrideWith((_) async {
          builds++;
          return client;
        }),
        agentTransportForProvider('M').overrideWith((_) async => transport),
      ],
    );
  }

  final TestStoreOverrides stores;
  final String code;
  final transport = FakeAgentTransport();
  final manager = MachineConnectionManager(crypto: CryptoService());
  late final ControlPlaneClient client;
  late final ProviderContainer container;
  int builds = 0;

  Future<void> advertise() async {
    transport.emit('agent:projects', {
      'projects': [
        {'projectId': 'p1', 'running': true},
      ],
    });
    await Future<void>.delayed(Duration.zero);
  }

  void dispose() {
    container.dispose();
    manager.disposeAll();
    client.dispose();
    transport.dispose();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late TestStoreOverrides stores;

  setUp(() async {
    useInMemoryPrefs();
    stores = await buildTestStoreOverrides();
  });

  tearDown(() async => stores.close());

  for (final probe in ['refreshControlPlanes', 'retryMachineControlPlane']) {
    Future<void> run(_Rig rig) => probe == 'refreshControlPlanes'
        ? refreshControlPlanes(RefreshRef.ofContainer(rig.container), ['M'])
        : retryMachineControlPlane(RefreshRef.ofContainer(rig.container), 'M');

    group(probe, () {
      for (final code in ['E_NOT_CONNECTED', 'E_SESSION_DOWN']) {
        test('a $code probe keeps the advert', () async {
          final rig = _Rig(stores, code: code);
          addTearDown(rig.dispose);
          await rig.advertise();
          await run(rig);
          expect(rig.client.currentState.projects, hasLength(1));
        });
      }

      test('an unanswered probe clears the advert', () async {
        final rig = _Rig(stores, code: 'E_TIMEOUT');
        addTearDown(rig.dispose);
        await rig.advertise();
        await run(rig);
        expect(rig.client.currentState.projects, isEmpty);
      });
    });
  }

  test('a retry on an established transport does not dial again', () async {
    final rig = _Rig(stores, code: 'E_TIMEOUT');
    addTearDown(rig.dispose);
    await rig.advertise();
    await retryMachineControlPlane(RefreshRef.ofContainer(rig.container), 'M');
    expect(rig.transport.isEstablished, isTrue);
    expect(rig.builds, 1);
  });

  test('a retry on an unestablished transport dials afresh', () async {
    final rig = _Rig(stores, code: 'E_NOT_CONNECTED');
    addTearDown(rig.dispose);
    rig.transport.setEstablished(false);
    await retryMachineControlPlane(RefreshRef.ofContainer(rig.container), 'M');
    expect(rig.builds, greaterThan(1));
  });

  test('refresh reports how a probe failed and null when answered', () async {
    final rig = _Rig(stores, code: 'E_TIMEOUT');
    addTearDown(rig.dispose);
    expect(await rig.client.refresh(), RpcFailureKind.noAnswer);
    rig.transport.requestHandler = (_, _) => {'frames': <Object>[]};
    expect(await rig.client.refresh(), isNull);
  });
}
