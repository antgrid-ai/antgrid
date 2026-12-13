import 'dart:async';

import 'package:antgrid/connection/supervisor_state.dart';
import 'package:antgrid/launcher/host_controller.dart';
import 'package:antgrid/models/session_target.dart';
import 'package:antgrid/project/project_session.dart';
import 'package:antgrid/project/project_session_registry.dart';
import 'package:antgrid/providers/account_machines.dart';
import 'package:antgrid/providers/agent_transport.dart';
import 'package:antgrid/providers/host_status.dart';
import 'package:antgrid/providers/link_status.dart';
import 'package:antgrid/providers/providers.dart';
import 'package:antgrid/providers/supervisor_status.dart';
import 'package:antgrid/storage/cached_sessions_store.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/fake_agent_transport.dart';
import '../helpers/prefs_test_mock.dart';

const _machine = 'machine-uuid';
const _remote = RemoteProject(machineUuid: _machine, projectId: 'p1');
const _local = LocalProject('local-p');

Future<void> _settle() => Future<void>.delayed(const Duration(milliseconds: 30));

void main() {
  group('connectingLabel', () {
    test('names the machine while it connects', () {
      expect(
        connectingLabel(LinkPhase.connectingMachine, 'Studio'),
        'Connecting to Studio…',
      );
    });

    test('falls back to the local machine name', () {
      expect(
        connectingLabel(LinkPhase.connectingMachine, null),
        'Connecting to $kLocalMachineName…',
      );
    });

    test('says the project is starting once the machine is up', () {
      expect(
        connectingLabel(LinkPhase.startingProject, 'Studio'),
        'Starting project…',
      );
    });
  });

  group('focusedLinkPhaseProvider', () {
    // The real establishment signal: a session over a fake transport, so the
    // provider under test is the one that runs in the app.
    late FakeAgentTransport transport;
    late ProjectSession session;
    late StreamController<SupervisorStatus?> supervisor;
    late StreamController<HostStatus> host;

    void setEstablished(bool value) => transport.setEstablishedQuietly(value);

    setUp(() async {
      useInMemoryPrefs();
      transport = FakeAgentTransport()..setEstablishedQuietly(false);
      session = ProjectSession(
        projectId: 'p',
        transport: transport,
        mode: ProjectSessionMode.local,
        cachedSessionsStore: await CachedSessionsStore.open(),
        onClose: transport.dispose,
      );
      supervisor = StreamController<SupervisorStatus?>.broadcast();
      host = StreamController<HostStatus>.broadcast();
    });

    tearDown(() async {
      await session.close();
      await supervisor.close();
      await host.close();
    });

    // Settled before returning, with the session already resolved: the
    // override streams do not replay, so an event added before the providers
    // finish rebuilding would be lost.
    Future<ProviderContainer> build(
      SessionTarget? target, {
      bool knownOffline = false,
      String? machineName,
    }) async {
      final c = ProviderContainer(
        overrides: [
          if (target != null)
            projectSessionProvider(
              target.registrationId,
            ).overrideWith((_) async => session),
          supervisorStatusProvider(
            _machine,
          ).overrideWith((_) => supervisor.stream),
          machineKnownOfflineProvider(_machine).overrideWithValue(knownOffline),
          hostStatusProvider.overrideWith((_) => host.stream),
          focusedMachineNameProvider.overrideWithValue(machineName),
        ],
      );
      addTearDown(c.dispose);
      c.read(selectedTargetProvider.notifier).set(target);
      c.listen(focusedLinkPhaseProvider, (_, _) {});
      if (target != null) {
        await c.read(projectSessionProvider(target.registrationId).future);
      }
      await _settle();
      return c;
    }

    test('no focused project has nothing to wait for', () async {
      final c = await build(null);
      await _settle();
      expect(c.read(focusedLinkPhaseProvider), LinkPhase.up);
    });

    test('local: host not up is connectingMachine', () async {
      final c = await build(_local);
      host.add(const HostStatus(HostPhase.starting));
      setEstablished(false);
      await _settle();
      expect(c.read(focusedLinkPhaseProvider), LinkPhase.connectingMachine);
    });

    test('local: host up but the project stream not bound is startingProject',
        () async {
      final c = await build(_local);
      host.add(const HostStatus(HostPhase.up));
      setEstablished(false);
      await _settle();
      expect(c.read(focusedLinkPhaseProvider), LinkPhase.startingProject);
    });

    test('local: host up and established is up', () async {
      final c = await build(_local);
      host.add(const HostStatus(HostPhase.up));
      setEstablished(true);
      await _settle();
      expect(c.read(focusedLinkPhaseProvider), LinkPhase.up);
    });

    test('remote: a blocked supervisor is blocked', () async {
      final c = await build(_remote);
      supervisor.add(const Blocked(BlockReason.licenseExpired));
      setEstablished(false);
      await _settle();
      expect(c.read(focusedLinkPhaseProvider), LinkPhase.blocked);
    });

    test('remote: blocked wins over a machine the relay reports offline',
        () async {
      final c = await build(_remote, knownOffline: true);
      supervisor.add(const Blocked(BlockReason.peerRejected));
      setEstablished(false);
      await _settle();
      expect(c.read(focusedLinkPhaseProvider), LinkPhase.blocked);
    });

    test('remote: a machine the relay reports gone is offline', () async {
      final c = await build(_remote, knownOffline: true);
      supervisor.add(const Climbing(ConnRung.coords));
      setEstablished(false);
      await _settle();
      expect(c.read(focusedLinkPhaseProvider), LinkPhase.offline);
    });

    test('remote: still climbing is connectingMachine', () async {
      final c = await build(_remote);
      supervisor.add(const Climbing(ConnRung.payload));
      setEstablished(false);
      await _settle();
      expect(c.read(focusedLinkPhaseProvider), LinkPhase.connectingMachine);
    });

    test('remote: no connection yet is connectingMachine', () async {
      final c = await build(_remote);
      supervisor.add(null);
      setEstablished(false);
      await _settle();
      expect(c.read(focusedLinkPhaseProvider), LinkPhase.connectingMachine);
    });

    test('remote: connected but the project not bound is startingProject',
        () async {
      final c = await build(_remote);
      supervisor.add(const Connected());
      setEstablished(false);
      await _settle();
      expect(c.read(focusedLinkPhaseProvider), LinkPhase.startingProject);
    });

    test('remote: connected and established is up, and follows the edges',
        () async {
      final c = await build(_remote);
      supervisor.add(const Connected());
      setEstablished(true);
      await _settle();
      expect(c.read(focusedLinkPhaseProvider), LinkPhase.up);

      setEstablished(false);
      await _settle();
      expect(c.read(focusedLinkPhaseProvider), LinkPhase.startingProject);
    });

    test('the label provider follows the phase and the machine name',
        () async {
      final c = await build(_remote, machineName: 'Studio');
      c.listen(focusedConnectingLabelProvider, (_, _) {});
      supervisor.add(const Climbing(ConnRung.coords));
      setEstablished(false);
      await _settle();
      expect(
        c.read(focusedConnectingLabelProvider),
        'Connecting to Studio…',
      );

      supervisor.add(const Connected());
      await _settle();
      expect(c.read(focusedConnectingLabelProvider), 'Starting project…');
    });
  });

  group('projectEstablishedProvider', () {
    setUp(useInMemoryPrefs);

    Future<ProjectSession> sessionOver(FakeAgentTransport t) async =>
        ProjectSession(
          projectId: 'p',
          transport: t,
          mode: ProjectSessionMode.local,
          cachedSessionsStore: await CachedSessionsStore.open(),
          onClose: t.dispose,
        );

    test('is false while the session is unresolved', () async {
      final never = Completer<ProjectSession>();
      final c = ProviderContainer(
        overrides: [
          projectSessionProvider('p').overrideWith((_) => never.future),
        ],
      );
      addTearDown(c.dispose);
      final values = <bool>[];
      c.listen(
        projectEstablishedProvider('p'),
        (_, next) => next.whenData(values.add),
        fireImmediately: true,
      );
      await _settle();
      expect(values, [false]);
    });

    test('seeds from the transport and follows its establishment edges',
        () async {
      final t = FakeAgentTransport();
      final session = await sessionOver(t);
      addTearDown(session.close);
      final c = ProviderContainer(
        overrides: [
          projectSessionProvider('p').overrideWith((_) async => session),
        ],
      );
      addTearDown(c.dispose);
      final values = <bool>[];
      c.listen(
        projectEstablishedProvider('p'),
        (_, next) => next.whenData(values.add),
        fireImmediately: true,
      );
      await c.read(projectSessionProvider('p').future);
      await _settle();
      expect(values.last, isTrue);

      t.setEstablishedQuietly(false);
      await _settle();
      expect(values.last, isFalse);

      t.setEstablishedQuietly(true);
      await _settle();
      expect(values.last, isTrue);
    });
  });
}
