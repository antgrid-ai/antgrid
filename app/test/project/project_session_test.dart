import 'dart:async';

import 'package:antgrid_relay_client/antgrid_relay_client.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:antgrid/connection/supervisor_state.dart';

import 'package:antgrid/models/ab_message.dart';
import 'package:antgrid/project/project_session.dart';
import 'package:antgrid/services/pending_reply.dart';
import 'package:antgrid/storage/cached_sessions_store.dart';
import '../helpers/fake_agent_transport.dart';
import '../helpers/prefs_test_mock.dart';
import 'package:antgrid/project/inbound_frame.dart';

void main() {
  group('ProjectSession', () {
    setUp(() {
      useInMemoryPrefs();
    });

    test('exposes status + heavyStream wired to transport', () async {
      final t = FakeAgentTransport();
      final cache = await CachedSessionsStore.open();
      final session = ProjectSession(
        projectId: 'p1',
        transport: t,
        mode: ProjectSessionMode.relay,
        cachedSessionsStore: cache,
        onClose: () async {
          await t.dispose();
        },
      );

      // Status-tier (agent:hello) updates the status notifier.
      t.emit('agent:hello', {'version': '1.0.0', 'flags': <String>[]});
      await Future<void>.delayed(Duration.zero);
      expect(session.status.value.agentHello, isNotNull);

      // FileService subscribes to heavyStream in the ctor, so one
      // client:focus-state {paused: false} is already sent.
      await Future<void>.delayed(Duration.zero);
      expect(
        t.sent.where(
          (m) => m['type'] == 'client:focus-state' && m['paused'] == false,
        ),
        hasLength(1),
      );

      // An additional subscriber doesn't re-send focus-state (broadcast stream).
      final sub = session.heavyStream.listen((_) {});
      await Future<void>.delayed(Duration.zero);
      expect(
        t.sent.where(
          (m) => m['type'] == 'client:focus-state' && m['paused'] == false,
        ),
        hasLength(1), // still only 1
      );

      await sub.cancel();
      await Future<void>.delayed(Duration.zero);
      // Cancelling the extra sub doesn't trigger paused:true because FileService
      // still holds its subscription.
      expect(
        t.sent.where(
          (m) => m['type'] == 'client:focus-state' && m['paused'] == true,
        ),
        isEmpty,
      );

      await session.close();
    });

    test('statusStream forwards status-tier messages', () async {
      final t = FakeAgentTransport();
      final cache = await CachedSessionsStore.open();
      final session = ProjectSession(
        projectId: 'p',
        transport: t,
        mode: ProjectSessionMode.local,
        cachedSessionsStore: cache,
        onClose: () async {
          await t.dispose();
        },
      );

      final received = <InboundFrame>[];
      final sub = session.statusStream.listen(received.add);

      // 'agent:status' is status-tier per project_message_classification.dart
      t.emit('agent:status', {'state': 'idle'});
      await Future<void>.delayed(Duration.zero);

      expect(received, hasLength(1));
      expect(received.first.type, 'agent:status');

      await sub.cancel();
      await session.close();
    });

    test('relay send rewrites compound projectId to bare local id', () async {
      // The relay focus id (and thus session.projectId) is the compound
      // `<deviceUuid>.<projectId>` registrationId, but the bridge keys its
      // file/git/search/command handlers by the BARE local projectId. Outbound
      // payloads must carry the bare id or the bridge drops them as "unknown
      // projectId" (file tree still shows via snapshot replay, but file:read,
      // git:diff, file:search, command:run all silently fail).
      final t = FakeAgentTransport();
      final cache = await CachedSessionsStore.open();
      final session = ProjectSession(
        projectId: '6f05eb01-3b2b-4ffc-8a49-cd58d15c57ac.eec94f238a31d009',
        transport: t,
        mode: ProjectSessionMode.relay,
        cachedSessionsStore: cache,
        onClose: () async {
          await t.dispose();
        },
      );

      await session.send(
        createAbMessage('file:read', {
          'projectId': session.projectId,
          'path': 'README.md',
        }),
      );

      final read = t.sent.firstWhere((m) => m['type'] == 'file:read');
      expect(read['projectId'], 'eec94f238a31d009');
      // The path (and other fields) pass through untouched.
      expect(read['path'], 'README.md');

      await session.close();
    });

    test('local send leaves the (already-bare) projectId untouched', () async {
      final t = FakeAgentTransport();
      final cache = await CachedSessionsStore.open();
      final session = ProjectSession(
        projectId: 'eec94f238a31d009',
        transport: t,
        mode: ProjectSessionMode.local,
        cachedSessionsStore: cache,
        onClose: () async {
          await t.dispose();
        },
      );

      await session.send(
        createAbMessage('file:read', {
          'projectId': session.projectId,
          'path': 'README.md',
        }),
      );

      final read = t.sent.firstWhere((m) => m['type'] == 'file:read');
      expect(read['projectId'], 'eec94f238a31d009');

      await session.close();
    });

    test(
      'checkout streams isolate late frames and default legacy frames to main',
      () async {
        final t = FakeAgentTransport();
        final cache = await CachedSessionsStore.open();
        final session = ProjectSession(
          projectId: 'p',
          transport: t,
          mode: ProjectSessionMode.local,
          cachedSessionsStore: cache,
          onClose: t.dispose,
        );
        final main = <InboundFrame>[];
        final isolated = <InboundFrame>[];
        final mainSub = session.checkoutHeavyStream('main').listen(main.add);
        final isolatedSub = session
            .checkoutHeavyStream('checkout-1')
            .listen(isolated.add);

        t.emit('tree:update', {
          'projectId': 'p',
          'added': [],
          'modified': [],
          'removed': [],
        });
        t.emit('tree:update', {
          'projectId': 'p',
          'checkoutId': 'checkout-1',
          'added': [],
          'modified': [],
          'removed': [],
        });
        await Future<void>.delayed(Duration.zero);

        expect(main, hasLength(1));
        expect(isolated, hasLength(1));
        expect(isolated.single.checkoutId, 'checkout-1');
        await mainSub.cancel();
        await isolatedSub.cancel();
        await session.close();
      },
    );

    test(
      'checkout bundles are stable and stamp only checkout-variable sends',
      () async {
        final t = FakeAgentTransport();
        final cache = await CachedSessionsStore.open();
        final session = ProjectSession(
          projectId: 'p',
          transport: t,
          mode: ProjectSessionMode.local,
          cachedSessionsStore: cache,
          onClose: t.dispose,
        );
        final added = <CheckoutServices>[];
        final sub = session.checkoutServiceBundleStream.listen(added.add);
        final first = session.servicesForCheckout('checkout-1');
        final second = session.servicesForCheckout('checkout-1');
        await session.sendForCheckout(
          'checkout-1',
          createAbMessage('file:read', {'projectId': 'p', 'path': 'a.txt'}),
        );
        await session.sendForCheckout(
          'checkout-1',
          createAbMessage('ping', {}),
        );
        await Future<void>.delayed(Duration.zero);

        expect(identical(first, second), isTrue);
        expect(first.checkoutId, 'checkout-1');
        expect(added, [first]);
        expect(
          t.sent.firstWhere((m) => m['type'] == 'file:read')['checkoutId'],
          'checkout-1',
        );
        expect(
          t.sent
              .firstWhere((m) => m['type'] == 'ping')
              .containsKey('checkoutId'),
          isFalse,
        );
        await sub.cancel();
        await session.close();
      },
    );

    // The project's status is MAIN's slice of the status tier, never the whole
    // tier. An isolated session's worktree runs its own copy of antgrid.yaml —
    // same service names, its own ports, its own config validity — and folding
    // any of that in here shows, caches and persists the worktree's answer as
    // the project's own. Scoped at the stream rather than inside the notifier,
    // so it stays a plain reducer and matches every other per-checkout
    // consumer; a frame carrying no checkoutId still lands here, which is what
    // keeps `agent:hello` (about the agent, not a tree) flowing.
    test('status folds main only, and an unstamped frame counts as main', () async {
      final t = FakeAgentTransport();
      final cache = await CachedSessionsStore.open();
      final session = ProjectSession(
        projectId: 'p1',
        transport: t,
        mode: ProjectSessionMode.relay,
        cachedSessionsStore: cache,
        onClose: () async {
          await t.dispose();
        },
      );

      t.emit('agent:status', {
        'projectId': 'p1',
        'checkoutId': 'wt-abc123',
        'terminals': <Map<String, dynamic>>[],
        'services': [
          {'id': 'dev', 'name': 'dev', 'running': true, 'command': 'x'},
        ],
      });
      await Future<void>.delayed(Duration.zero);
      expect(session.status.value.services, isEmpty);

      // No checkoutId at all: the agent describes itself, not a working tree.
      t.emit('agent:hello', {'version': '1.0.0', 'flags': <String>[]});
      await Future<void>.delayed(Duration.zero);
      expect(session.status.value.agentHello, isNotNull);

      t.emit('agent:status', {
        'projectId': 'p1',
        'checkoutId': 'main',
        'terminals': <Map<String, dynamic>>[],
        'services': [
          {'id': 'dev', 'name': 'dev', 'running': true, 'command': 'x'},
        ],
      });
      await Future<void>.delayed(Duration.zero);
      expect(session.status.value.services, hasLength(1));

      await session.close();
    });

    test('close invokes onClose exactly once (idempotent)', () async {
      var closeCount = 0;
      final t = FakeAgentTransport();
      final cache = await CachedSessionsStore.open();
      final session = ProjectSession(
        projectId: 'p1',
        transport: t,
        mode: ProjectSessionMode.local,
        cachedSessionsStore: cache,
        onClose: () async {
          closeCount++;
          await t.dispose();
        },
      );
      await session.close();
      await session.close();
      expect(closeCount, 1);
      expect(session.mode, ProjectSessionMode.local);
    });

    group('newPending down/up registry', () {
      test('a tracked pending fails with SessionDownException when the '
          'transport goes down', () async {
        final t = FakeAgentTransport();
        final cache = await CachedSessionsStore.open();
        final session = ProjectSession(
          projectId: 'p',
          transport: t,
          mode: ProjectSessionMode.local,
          cachedSessionsStore: cache,
          onClose: t.dispose,
        );

        final pending = session.newPending<int>(
          timeout: const Duration(seconds: 5),
        );
        final expectation = expectLater(
          pending.future,
          throwsA(isA<SessionDownException>()),
        );

        t.emitState(TransportState.disconnected);
        await expectation;

        await session.close();
      });

      test(
        'newPending while already down fails immediately and runs onAbandon',
        () async {
          final t = FakeAgentTransport();
          final cache = await CachedSessionsStore.open();
          final session = ProjectSession(
            projectId: 'p',
            transport: t,
            mode: ProjectSessionMode.local,
            cachedSessionsStore: cache,
            onClose: t.dispose,
          );
          t.emitState(TransportState.disconnected);
          await Future<void>.delayed(Duration.zero);

          var abandoned = false;
          final pending = session.newPending<int>(
            timeout: const Duration(seconds: 5),
            onAbandon: () => abandoned = true,
          );

          // Failed on a microtask, not synchronously (see newPending's doc) —
          // but well before the 5s timeout, which is the point of the test.
          await expectLater(
            pending.future,
            throwsA(isA<SessionDownException>()),
          );
          expect(abandoned, isTrue);

          await session.close();
        },
      );

      test('a pending that completed normally is no longer tracked', () async {
        final t = FakeAgentTransport();
        final cache = await CachedSessionsStore.open();
        final session = ProjectSession(
          projectId: 'p',
          transport: t,
          mode: ProjectSessionMode.local,
          cachedSessionsStore: cache,
          onClose: t.dispose,
        );

        var abandoned = 0;
        final pending = session.newPending<int>(
          timeout: const Duration(seconds: 5),
          onAbandon: () => abandoned++,
        );
        pending.complete(1);
        expect(await pending.future, 1);

        // If the registry still tracked this reply, marking the session down
        // would call `fail` on it, which would run `onAbandon` again —
        // `whenComplete`'s removal is what this test actually pins.
        t.emitState(TransportState.disconnected);
        await Future<void>.delayed(Duration.zero);
        expect(abandoned, 0);

        await session.close();
      });

      test('newPending after close fails immediately rather than arming a '
          'live timer', () async {
        final t = FakeAgentTransport();
        final cache = await CachedSessionsStore.open();
        final session = ProjectSession(
          projectId: 'p',
          transport: t,
          mode: ProjectSessionMode.local,
          cachedSessionsStore: cache,
          onClose: t.dispose,
        );
        await session.close();

        final pending = session.newPending<int>(
          timeout: const Duration(seconds: 5),
        );
        await expectLater(pending.future, throwsA(isA<SessionDownException>()));
      });

      test('up after down lets a new pending proceed normally', () async {
        final t = FakeAgentTransport();
        final cache = await CachedSessionsStore.open();
        final session = ProjectSession(
          projectId: 'p',
          transport: t,
          mode: ProjectSessionMode.local,
          cachedSessionsStore: cache,
          onClose: t.dispose,
        );

        t.emitState(TransportState.disconnected);
        await Future<void>.delayed(Duration.zero);
        t.emitState(TransportState.connected);
        await Future<void>.delayed(Duration.zero);

        final pending = session.newPending<int>(
          timeout: const Duration(seconds: 5),
        );
        pending.complete(7);
        expect(await pending.future, 7);

        await session.close();
      });
    });

    group('link signals', () {
      Future<ProjectSession> build(
        FakeAgentTransport t, {
        Stream<SupervisorStatus?>? machineStatus,
        ProjectSessionMode mode = ProjectSessionMode.local,
        String projectId = 'p',
      }) async => ProjectSession(
        projectId: projectId,
        transport: t,
        mode: mode,
        cachedSessionsStore: await CachedSessionsStore.open(),
        onClose: t.dispose,
        machineStatus: machineStatus,
      );

      test('trySend reports accepted and rewrites a compound projectId', () async {
        final t = FakeAgentTransport();
        final session = await build(
          t,
          mode: ProjectSessionMode.relay,
          projectId: '6f05eb01-3b2b-4ffc-8a49-cd58d15c57ac.eec94f238a31d009',
        );

        final outcome = await session.trySend(
          createAbMessage('file:read', {
            'projectId': session.projectId,
            'path': 'README.md',
          }),
        );

        expect(outcome, SendOutcome.accepted);
        expect(t.sent.last['projectId'], 'eec94f238a31d009');
        await session.close();
      });

      test('trySend reports notConnected instead of dropping silently', () async {
        final t = FakeAgentTransport()..setEstablished(false);
        final session = await build(t);

        expect(
          await session.trySend(createAbMessage('file:read', {'path': 'a'})),
          SendOutcome.notConnected,
        );
        expect(t.sent.where((m) => m['type'] == 'file:read'), isEmpty);
        await session.close();
      });

      test('trySend on a closed session is notConnected', () async {
        final t = FakeAgentTransport();
        final session = await build(t);
        await session.close();

        expect(
          await session.trySend(createAbMessage('file:read', {'path': 'a'})),
          SendOutcome.notConnected,
        );
      });

      test('trySendForCheckout stamps a checkout-variable message', () async {
        final t = FakeAgentTransport();
        final session = await build(t);

        final outcome = await session.trySendForCheckout(
          'wt-1',
          createAbMessage('file:read', {'path': 'a'}),
        );

        expect(outcome, SendOutcome.accepted);
        expect(t.sent.last['checkoutId'], 'wt-1');
        await session.close();
      });

      test('isUp needs both the session and the transport', () async {
        final t = FakeAgentTransport();
        final session = await build(t);
        expect(session.isUp, isTrue);

        t.setEstablishedQuietly(false);
        expect(session.isUp, isFalse);
        t.setEstablishedQuietly(true);
        expect(session.isUp, isTrue);

        t.emitState(TransportState.disconnected);
        await Future<void>.delayed(Duration.zero);
        expect(session.isUp, isFalse);
        await session.close();
      });

      test('upChanges is deduplicated across both sources', () async {
        final t = FakeAgentTransport();
        final session = await build(t);
        final seen = <bool>[];
        final sub = session.upChanges.listen(seen.add);

        t.setEstablishedQuietly(false);
        await Future<void>.delayed(Duration.zero);
        // Already down on the transport: the session going down adds nothing.
        t.emitState(TransportState.disconnected);
        await Future<void>.delayed(Duration.zero);
        t.emitState(TransportState.connected);
        await Future<void>.delayed(Duration.zero);
        // Session is back but the transport is not established yet.
        expect(seen, [false]);
        t.setEstablishedQuietly(true);
        await Future<void>.delayed(Duration.zero);

        expect(seen, [false, true]);
        await sub.cancel();
        await session.close();
      });

      test('downEvents fires on each transition down and on close', () async {
        final t = FakeAgentTransport();
        final session = await build(t);
        var downs = 0;
        final sub = session.downEvents.listen((_) => downs++);

        t.emitState(TransportState.disconnected);
        t.emitState(TransportState.disconnected);
        await Future<void>.delayed(Duration.zero);
        expect(downs, 1);
        t.emitState(TransportState.connected);
        t.emitState(TransportState.error);
        await Future<void>.delayed(Duration.zero);
        expect(downs, 2);

        await session.close();
        expect(downs, 3, reason: 'close always wakes down-waiters');
        await sub.cancel();
      });

      test('downEvents fires on close of an up session', () async {
        final t = FakeAgentTransport();
        final session = await build(t);
        var downs = 0;
        final sub = session.downEvents.listen((_) => downs++);

        await session.close();

        expect(downs, 1);
        await sub.cancel();
      });

      test('awaitUp resolves up at once when up', () async {
        final t = FakeAgentTransport();
        final session = await build(t);

        expect(
          await session.awaitUp(const Duration(seconds: 5)),
          isA<ConnectUp>(),
        );
        await session.close();
      });

      test('awaitUp resolves up on the next up edge', () async {
        final t = FakeAgentTransport()..setEstablishedQuietly(false);
        final session = await build(t);

        final wait = session.awaitUp(const Duration(seconds: 5));
        await Future<void>.delayed(Duration.zero);
        t.setEstablishedQuietly(true);

        expect(await wait, isA<ConnectUp>());
        await session.close();
      });

      test('awaitUp times out when the machine never comes up', () async {
        final t = FakeAgentTransport()..setEstablishedQuietly(false);
        final session = await build(t);

        expect(
          await session.awaitUp(const Duration(milliseconds: 20)),
          isA<ConnectTimedOut>(),
        );
        await session.close();
      });

      test('awaitUp returns blocked the moment the supervisor blocks', () async {
        final t = FakeAgentTransport()..setEstablishedQuietly(false);
        final status = StreamController<SupervisorStatus?>.broadcast();
        final session = await build(t, machineStatus: status.stream);

        final wait = session.awaitUp(const Duration(seconds: 5));
        status.add(const Blocked(BlockReason.licenseExpired));

        final result = await wait;
        expect(result, isA<ConnectBlocked>());
        expect((result as ConnectBlocked).reason, BlockReason.licenseExpired);
        // Already blocked: a later wait returns without waiting.
        expect(
          await session.awaitUp(const Duration(seconds: 5)),
          isA<ConnectBlocked>(),
        );
        await session.close();
        await status.close();
      });

      test('a block that clears no longer short-circuits the wait', () async {
        final t = FakeAgentTransport()..setEstablishedQuietly(false);
        final status = StreamController<SupervisorStatus?>.broadcast();
        final session = await build(t, machineStatus: status.stream);
        status.add(const Blocked(BlockReason.handshakeFailing));
        await Future<void>.delayed(Duration.zero);
        status.add(const Climbing(ConnRung.coords));
        await Future<void>.delayed(Duration.zero);

        expect(
          await session.awaitUp(const Duration(milliseconds: 20)),
          isA<ConnectTimedOut>(),
        );
        await session.close();
        await status.close();
      });

      test('awaitUp resolves closed when the session closes', () async {
        final t = FakeAgentTransport()..setEstablishedQuietly(false);
        final session = await build(t);

        final wait = session.awaitUp(const Duration(seconds: 5));
        await Future<void>.delayed(Duration.zero);
        await session.close();

        expect(await wait, isA<ConnectClosed>());
      });

      test('newPending armed:false holds its timer until arm', () async {
        final t = FakeAgentTransport();
        final session = await build(t);

        final pending = session.newPending<int>(
          timeout: const Duration(milliseconds: 30),
          armed: false,
        );
        await Future<void>.delayed(const Duration(milliseconds: 80));
        expect(pending.isCompleted, isFalse);

        pending.arm();
        await expectLater(pending.future, throwsA(isA<TimeoutException>()));
        await session.close();
      });
    });
  });
}
