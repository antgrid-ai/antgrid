import 'dart:async';

import 'package:antgrid/models/git_branch.dart';
import 'package:antgrid/models/session_entry.dart';
import 'package:antgrid/models/session_target.dart';
import 'package:antgrid/project/project_session.dart';
import 'package:antgrid/project/project_session_registry.dart';
import 'package:antgrid/design/app_toast.dart';
import 'package:antgrid/providers/agent_transport.dart';
import 'package:antgrid/navigation/nav_controller.dart';
import 'package:antgrid/navigation/nav_location.dart';
import 'package:antgrid/providers/app_toaster.dart';
import 'package:antgrid/providers/control_plane.dart';
import 'dart:typed_data';

import 'package:antgrid/providers/demo_mode.dart';
import 'package:antgrid/providers/new_session_action.dart';
import 'package:antgrid/providers/new_session_attachments.dart';
import 'package:antgrid/providers/session_opening_prompt.dart';
import 'package:antgrid/providers/session_start_hold.dart';
import 'package:antgrid/services/upload_service.dart';
import 'package:antgrid/providers/new_session_picker.dart';
import 'package:antgrid/providers/new_session_start.dart';
import 'package:antgrid/providers/providers.dart';
import 'package:antgrid/providers/recent_agents.dart';
import 'package:antgrid/providers/sessions.dart';
import 'package:antgrid/providers/ui_attention_providers.dart';
import 'package:antgrid/providers/value_controller.dart';
import 'package:antgrid/services/control_plane_client.dart';
import 'package:antgrid/services/pending_reply.dart';
import 'package:antgrid/services/remote_call.dart' show kUserActionConnectWait;
import 'package:antgrid/services/sessions_service.dart';
import 'package:antgrid/storage/cached_sessions_store.dart';
import 'package:antgrid/storage/recent_agents_store.dart';
import '../helpers/fake_agent_transport.dart';
import 'package:antgrid/widgets/new_session/picker_sources.dart';
import 'package:flutter/foundation.dart'
    show debugDefaultTargetPlatformOverride;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/prefs_test_mock.dart';
import '../helpers/test_store_overrides.dart';

const _machineUuid = 'M';
const _projectId = 'p1';
const _compoundId = 'M.p1';

RecentAgent _recentAgent() {
  final now = DateTime(2026, 1, 1);
  return RecentAgent(
    // Recents may carry a compound id; activation matches on the bare machine
    // prefix, so this row's baseDeviceUuid is the machine 'M'.
    agentDeviceId: '$_machineUuid.someproj',
    agentLabel: 'Remote Agent',
    agentEd25519Pubkey: '',
    relayUrl: 'wss://relay.example.test/ws',
    pairedAt: now,
    lastConnectedAt: now,
  );
}

/// Records sends and auto-acks `project:start` by emitting a running:true advert,
/// so [awaitProjectRunning] resolves immediately — mirrors the bridge
/// re-advertising agent:projects once a project's relay slot is up.
class _AutoStartTransport extends FakeAgentTransport {
  @override
  Future<void> send(
    Map<String, dynamic> message, {
    String channel = 'control',
  }) async {
    await super.send(message, channel: channel);
    if (message['type'] == 'project:start') {
      emit('agent:projects', {
        'projects': [
          {'projectId': message['projectId'], 'running': true},
        ],
      });
    }
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'selected remote branch fails when the control plane is unavailable',
    () async {
      final container = ProviderContainer(
        overrides: [
          selectedTargetProjectProvider.overrideWith(
            () => ValueController(
              const PickerProject(
                id: _compoundId,
                name: 'p1',
                detail: '',
                isLocal: false,
                machineUuid: _machineUuid,
                projectId: _projectId,
              ),
            ),
          ),
          newSessionBranchSelectionProvider.overrideWith(
            () => ValueController(
              const NewSessionBranchSelection(
                targetId: _compoundId,
                branch: 'dev',
              ),
            ),
          ),
          controlPlaneClientForProvider(
            _machineUuid,
          ).overrideWith((ref) async => null),
        ],
      );
      addTearDown(container.dispose);

      await expectLater(
        startNewSession(container),
        throwsA(
          isA<StateError>().having(
            (e) => e.message,
            'message',
            contains('cannot switch branch'),
          ),
        ),
      );
      expect(container.read(newSessionStartInFlightProvider), isFalse);
    },
  );

  testWidgets(
    'drill-in activation always promotes (project:start) even when running:true, '
    'sets RemoteProject, returns compound id, uses the MACHINE control plane',
    (tester) async {
      useInMemoryPrefs();
      final stores = await buildTestStoreOverrides();
      addTearDown(stores.close);

      final recent = _recentAgent();
      // `running:true` only means the host core is WARM, not relay-promoted. The
      // control-plane client records the project:start the activation must send
      // regardless, and auto-acks it so awaitProjectRunning resolves.
      final cpTransport = _AutoStartTransport();
      addTearDown(cpTransport.dispose);

      late String returnedId;
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            ...stores.overrides,
            recentAgentsProvider.overrideWith(
              () => _SeededRecentAgentsNotifier([recent]),
            ),
            // Keyed by the MACHINE uuid, never the compound target id: a
            // compound-keyed resolution would build the REAL control-plane
            // provider (and with it a real relay transport) and fail.
            controlPlaneClientForProvider(_machineUuid).overrideWith((
              ref,
            ) async {
              final c = ControlPlaneClient(transport: cpTransport);
              ref.onDispose(c.dispose);
              return c;
            }),
          ],
          child: MaterialApp(
            home: Scaffold(
              body: Consumer(
                builder: (context, ref, _) {
                  return TextButton(
                    key: const Key('go'),
                    onPressed: () async {
                      returnedId = await activateTargetProjectForTest(
                        ref.container,
                        const PickerProject(
                          id: _compoundId,
                          name: 'p1',
                          detail: '',
                          isLocal: false,
                          machineUuid: _machineUuid,
                          projectId: _projectId,
                          running: true,
                        ),
                      );
                    },
                    child: const Text('go'),
                  );
                },
              ),
            ),
          ),
        ),
      );

      final container = ProviderScope.containerOf(
        tester.element(find.byKey(const Key('go'))),
      );
      // Force-create the control-plane client and seed running:true so the
      // activation's awaitProjectRunning resolves immediately (the bridge would
      // re-advertise this once the slot is up). The activation must STILL send
      // project:start first — that's the regression asserted below.
      await container.read(controlPlaneClientForProvider(_machineUuid).future);
      cpTransport.emit('agent:projects', {
        'projects': [
          {'projectId': _projectId, 'running': true},
        ],
      });
      await tester.pump();

      await tester.tap(find.byKey(const Key('go')));
      await tester.pumpAndSettle();

      // 1. Selected target is the typed per-project RemoteProject.
      expect(
        container.read(selectedTargetProvider),
        const RemoteProject(machineUuid: _machineUuid, projectId: _projectId),
      );
      // 2. Returned id is the compound registrationId.
      expect(returnedId, _compoundId);
      // 3. Regression: activation ALWAYS sends project:start to promote the relay
      // slot, even though the project advertised running:true (warm ≠ promoted).
      // Skipping it here is what left the phone dialing an empty data-plane slot
      // and looping AGENT_OFFLINE.
      expect(
        cpTransport.sent.where((m) => m['type'] == 'project:start'),
        isNotEmpty,
      );
    },
  );

  group('awaitProjectRunning', () {
    test('running:true advertisement → completes true', () async {
      final t = FakeAgentTransport();
      final client = ControlPlaneClient(transport: t);
      final fut = awaitProjectRunning(
        client,
        'p1',
        timeout: const Duration(seconds: 2),
      );
      await Future<void>.delayed(Duration.zero); // let the listener subscribe
      t.emit('agent:projects', {
        'projects': [
          {'projectId': 'p1', 'running': true},
        ],
      });
      expect(await fut, isTrue);
      await client.dispose();
    });

    test(
      'already running in currentState → returns true immediately',
      () async {
        final t = FakeAgentTransport();
        final client = ControlPlaneClient(transport: t);
        t.emit('agent:projects', {
          'projects': [
            {'projectId': 'p1', 'running': true},
          ],
        });
        expect(
          await awaitProjectRunning(
            client,
            'p1',
            timeout: const Duration(seconds: 2),
          ),
          isTrue,
        );
        await client.dispose();
      },
    );

    test('error envelope → completes false (no throw)', () async {
      final t = FakeAgentTransport();
      final client = ControlPlaneClient(transport: t);
      final fut = awaitProjectRunning(
        client,
        'p1',
        timeout: const Duration(seconds: 2),
      );
      await Future<void>.delayed(Duration.zero);
      t.emitJson({
        'ok': false,
        'error': {'code': 'NOT_ALLOWED', 'message': 'no'},
      });
      expect(await fut, isFalse);
      await client.dispose();
    });

    test('timeout with no advertisement → completes false', () async {
      final t = FakeAgentTransport();
      final client = ControlPlaneClient(transport: t);
      expect(
        await awaitProjectRunning(
          client,
          'p1',
          timeout: const Duration(milliseconds: 100),
        ),
        isFalse,
      );
      await client.dispose();
    });
  });

  group('throwProjectStartFailure', () {
    test('any other control-plane error → generic StateError', () {
      expect(
        () => throwProjectStartFailure(
          'p1',
          'M',
          const ControlPlaneError(code: 'NOT_ALLOWED', message: 'no'),
        ),
        throwsA(isA<StateError>()),
      );
    });

    test('no error (timeout) → generic StateError', () {
      expect(
        () => throwProjectStartFailure('p1', 'M', null),
        throwsA(isA<StateError>()),
      );
    });
  });

  group('start progress', () {
    const localTarget = PickerProject(
      id: _projectId,
      name: 'p1',
      detail: '/tmp/p1',
      isLocal: true,
    );

    /// One local start, wired end to end: a real [ProjectSession] over a fake
    /// transport, and a [SessionsService] whose two wire calls are answered
    /// locally. Everything else is the production [startNewSession].
    Future<_Harness> harness({
      Future<void> Function(ProviderContainer container)? onCreate,
      Future<void> Function(ProviderContainer container)? onStart,
      Future<void> Function(ProviderContainer container)? onPrepare,
      Object? throwOnCreate,
      Object? throwOnDelete,
      List<Object?> startOutcomes = const [],
      AppToaster? toaster,
      Future<void> Function(
        ProviderContainer container,
        String fileName,
        UploadCancelToken? token,
      )?
      onUpload,
    }) async {
      useInMemoryPrefs();
      final stores = await buildTestStoreOverrides();
      addTearDown(stores.close);

      final transport = FakeAgentTransport();
      addTearDown(transport.dispose);
      final cache = await CachedSessionsStore.open();
      final session = ProjectSession(
        projectId: _projectId,
        transport: transport,
        mode: ProjectSessionMode.local,
        cachedSessionsStore: cache,
        onClose: transport.dispose,
      );
      addTearDown(session.close);

      late ProviderContainer container;
      final service = _StubSessionsService(
        session,
        cache,
        onCreate: () async => onCreate?.call(container),
        onStart: () async => onStart?.call(container),
        throwOnCreate: throwOnCreate,
        throwOnDelete: throwOnDelete,
      );
      service.startOutcomes.addAll(startOutcomes);
      final uploads = <String>[];

      container = ProviderContainer(
        overrides: [
          ...stores.overrides,
          if (toaster != null) appToasterProvider.overrideWithValue(toaster),
          newSessionUploaderProvider.overrideWithValue(
            (session, checkoutId) => _FakeUploader(
              session,
              checkoutId,
              uploads,
              (name, token) async => onUpload?.call(container, name, token),
            ),
          ),
          newSessionIsolationReadyProvider.overrideWithValue(true),
          selectedTargetProjectProvider.overrideWith(
            () => ValueController(localTarget),
          ),
          // Reading this resolves through the host controller, which would
          // spawn a real bridge just to answer a label question.
          newSessionChatCapableToolsProvider.overrideWith((ref) async => null),
          projectSessionFactoryProvider.overrideWithValue((
            Ref ref,
            String projectId,
          ) async {
            await onPrepare?.call(container);
            return session;
          }),
          sessionsServiceProvider.overrideWithValue(service),
        ],
      );
      addTearDown(container.dispose);

      final phases = <NewSessionStartPhase>[];
      container.listen(newSessionStartProgressProvider, (_, next) {
        if (next != null && (phases.isEmpty || phases.last != next.phase)) {
          phases.add(next.phase);
        }
      }, fireImmediately: true);

      return _Harness(container, service, phases, uploads);
    }

    test('walks the phases in order and disarms itself at the end', () async {
      final h = await harness();
      h.container.read(newSessionPromptProvider.notifier).set('fix the bug');
      // Send was pressed on the canvas: without this the surface defaults to
      // `workspace` and the start returns early at the walked-away guard,
      // which is a different path from the clean success this test names.
      h.container
          .read(workbenchSurfaceProvider.notifier)
          .set(WorkbenchSurface.newSession);

      await startNewSession(h.container);

      // `connecting` belongs to the remote activation alone, and
      // `switchingBranch` to an explicit non-isolated branch — a plain local
      // start walks the rest, in this order.
      expect(h.phases, [
        NewSessionStartPhase.activating,
        NewSessionStartPhase.preparing,
        NewSessionStartPhase.creating,
        NewSessionStartPhase.launching,
      ]);
      expect(h.service.created, 1);
      expect(h.service.started, ['s-new']);
      expect(h.container.read(newSessionStartInFlightProvider), isFalse);
      expect(h.container.read(newSessionStartAbortProvider), isNull);
      expect(h.container.read(activeSessionIdProvider), 's-new');
    });

    test(
      'Stop before session:create aborts, and says it was cancelled',
      () async {
        final h = await harness(
          onPrepare: (container) async {
            // Off the provider's synchronous build turn: Riverpod forbids a
            // provider writing to another while it is still building, and the
            // real Stop press arrives from a tap, not from this factory.
            await Future<void>.delayed(Duration.zero);
            container
                .read(newSessionStartProgressProvider.notifier)
                .requestCancel();
          },
        );

        await startNewSession(h.container);

        expect(
          h.container.read(newSessionStartAbortProvider)?.reason,
          NewSessionStartAbortReason.cancelled,
        );
        // The point of stopping early: nothing was put on the wire.
        expect(h.service.created, 0);
        expect(h.service.started, isEmpty);
        expect(h.container.read(newSessionStartInFlightProvider), isFalse);
      },
    );

    test(
      'Stop from session:create on is refused, and the start runs on',
      () async {
        var refusedCancel = false;
        final h = await harness(
          onCreate: (container) async {
            // Abandoning here would orphan a created-but-unstarted session on the
            // bridge, so the request is refused rather than deferred.
            refusedCancel = !container
                .read(newSessionStartProgressProvider.notifier)
                .requestCancel();
          },
        );
        // Send was pressed on the canvas, so the success is allowed to focus
        // the new session — without this the surface defaults to `workspace`
        // and this would be testing the walked-away path instead.
        h.container
            .read(workbenchSurfaceProvider.notifier)
            .set(WorkbenchSurface.newSession);

        await startNewSession(h.container);

        expect(refusedCancel, isTrue);
        expect(h.service.started, ['s-new']);
        expect(h.container.read(newSessionStartAbortProvider), isNull);
        expect(h.container.read(activeSessionIdProvider), 's-new');
      },
    );

    test(
      'a success while the user is elsewhere does not pull them back',
      () async {
        final h = await harness(
          onStart: (container) async {
            container
                .read(workbenchSurfaceProvider.notifier)
                .set(WorkbenchSurface.appSettings);
          },
        );
        h.container
            .read(workbenchSurfaceProvider.notifier)
            .set(WorkbenchSurface.newSession);

        await startNewSession(h.container);

        // The session was created and started, but nothing retargets the user:
        // TerminalScreen WATCHES activeSessionIdProvider, so writing it is
        // itself the yank this guard exists to prevent — the surface being left
        // alone is not enough on its own.
        expect(h.container.read(activeSessionIdProvider), isNull);
        expect(h.service.started, ['s-new']);
        expect(
          h.container.read(workbenchSurfaceProvider),
          WorkbenchSurface.appSettings,
        );
        expect(h.container.read(pendingActiveSessionIdProvider), isNull);
      },
    );

    group('with settings as a dialog over the canvas', () {
      setUp(() => debugDefaultTargetPlatformOverride = TargetPlatform.windows);
      tearDown(() => debugDefaultTargetPlatformOverride = null);

      Future<_Harness> startUnderSettings({
        List<Object?> startOutcomes = const [],
      }) async {
        final h = await harness(
          startOutcomes: startOutcomes,
          // Opened the way the account menu opens it, after this start focused
          // the project and so recorded its workspace in history.
          onStart: (container) async {
            container
                .read(workbenchSurfaceProvider.notifier)
                .set(WorkbenchSurface.appSettings);
            container
                .read(navControllerProvider.notifier)
                .commit(
                  NavLocation(
                    target: container.read(selectedTargetProvider),
                    surface: WorkbenchSurface.appSettings,
                  ),
                );
          },
        );
        h.container.listen(paneSurfaceProvider, (_, _) {});
        h.container
            .read(workbenchSurfaceProvider.notifier)
            .set(WorkbenchSurface.newSession);
        // The canvas on screen is AppShell having read the pane.
        expect(
          h.container.read(paneSurfaceProvider),
          WorkbenchSurface.newSession,
        );
        await startNewSession(h.container);
        // Handing off now would close the dialog the user is reading.
        expect(h.container.read(activeSessionIdProvider), isNull);
        expect(
          h.container.read(workbenchSurfaceProvider),
          WorkbenchSurface.appSettings,
        );
        return h;
      }

      test('closing it opens the new session', () async {
        final h = await startUnderSettings();

        closeAppSettings(h.container);
        await Future<void>.delayed(Duration.zero);

        expect(h.container.read(activeSessionIdProvider), 's-new');
        expect(h.container.read(pendingActiveSessionIdProvider), 's-new');
        expect(
          h.container.read(workbenchSurfaceProvider),
          WorkbenchSurface.workspace,
        );
      });

      test('an unconfirmed start still opens on close', () async {
        final h = await startUnderSettings(
          startOutcomes: [TimeoutException('no reply')],
        );

        closeAppSettings(h.container);
        await Future<void>.delayed(Duration.zero);

        expect(h.container.read(activeSessionIdProvider), 's-new');
      });

      test('a refused start leaves the user on the canvas', () async {
        final h = await startUnderSettings(
          startOutcomes: [const SessionOperationException('CAP', 'too many')],
        );

        h.container
            .read(workbenchSurfaceProvider.notifier)
            .set(WorkbenchSurface.newSession);
        await Future<void>.delayed(Duration.zero);

        expect(h.container.read(activeSessionIdProvider), isNull);
        expect(
          h.container.read(workbenchSurfaceProvider),
          WorkbenchSurface.newSession,
        );
      });

      test('leaving it for anywhere else drops the hand-off', () async {
        final h = await startUnderSettings();

        h.container
            .read(workbenchSurfaceProvider.notifier)
            .set(WorkbenchSurface.memory);
        await Future<void>.delayed(Duration.zero);
        h.container
            .read(workbenchSurfaceProvider.notifier)
            .set(WorkbenchSurface.newSession);
        await Future<void>.delayed(Duration.zero);

        expect(h.container.read(activeSessionIdProvider), isNull);
        expect(
          h.container.read(workbenchSurfaceProvider),
          WorkbenchSurface.newSession,
        );
      });

      test('a session a link chose meanwhile is not overridden', () async {
        final h = await startUnderSettings();

        h.container.read(activeSessionIdProvider.notifier).set('s-other');
        closeAppSettings(h.container);
        await Future<void>.delayed(Duration.zero);

        expect(h.container.read(activeSessionIdProvider), 's-other');
        expect(h.container.read(pendingActiveSessionIdProvider), isNull);
      });
    });

    test(
      'a project switch after session:create says the session was orphaned',
      () async {
        final h = await harness(
          onCreate: (container) async {
            container
                .read(selectedTargetProvider.notifier)
                .set(const LocalProject('other'));
          },
        );

        await startNewSession(h.container);

        // create landed and start never went out, so the generic
        // `intentChanged` copy ("nothing was created") would be a lie the user
        // cannot check against the bridge.
        expect(
          h.container.read(newSessionStartAbortProvider)?.reason,
          NewSessionStartAbortReason.abandonedAfterCreate,
        );
        expect(h.service.created, 1);
        expect(h.service.started, isEmpty);
      },
    );

    test('the transport going down during create aborts with sessionDown, '
        'not a bare timeout', () async {
      final h = await harness(throwOnCreate: const SessionDownException());

      await startNewSession(h.container);

      expect(
        h.container.read(newSessionStartAbortProvider)?.reason,
        NewSessionStartAbortReason.sessionDown,
      );
      // create's own throw happens before start is ever issued.
      expect(h.service.started, isEmpty);
      expect(h.container.read(newSessionStartInFlightProvider), isFalse);
    });

    test('a create nobody answered is resent under the same id', () async {
      final h = await harness(throwOnCreate: TimeoutException('no reply'));

      await startNewSession(h.container);
      await startNewSession(h.container);

      expect(h.service.createIds, hasLength(2));
      expect(h.service.createIds[0], isNotNull);
      expect(h.service.createIds[1], h.service.createIds[0]);
    });

    test('a changed draft gets a fresh id', () async {
      final h = await harness(throwOnCreate: TimeoutException('no reply'));

      await startNewSession(h.container);
      h.container.read(newSessionNameProvider.notifier).set('another task');
      await startNewSession(h.container);

      expect(h.service.createIds[1], isNot(h.service.createIds[0]));
    });

    test('a confirmed create leaves no id to reuse', () async {
      final h = await harness();
      h.container
          .read(newSessionUnknownCreateProvider.notifier)
          .set((fingerprint: 'another draft', requestId: 'stale'));

      await startNewSession(h.container);

      expect(h.service.createIds.single, isNot('stale'));
      expect(h.container.read(newSessionUnknownCreateProvider), isNull);
    });

    test('a refused create leaves no id to reuse', () async {
      final h = await harness(
        throwOnCreate: const SessionOperationException('CAP', 'too many'),
      );
      h.container
          .read(newSessionUnknownCreateProvider.notifier)
          .set((fingerprint: 'another draft', requestId: 'stale'));

      await expectLater(
        startNewSession(h.container),
        throwsA(isA<SessionOperationException>()),
      );

      expect(h.container.read(newSessionUnknownCreateProvider), isNull);
    });

    test('an unanswered create keeps its id for the next send', () async {
      final h = await harness(throwOnCreate: TimeoutException('no reply'));

      await startNewSession(h.container);

      expect(
        h.container.read(newSessionUnknownCreateProvider)?.requestId,
        h.service.createIds.single,
      );
    });

    test('a create that never left says so instead of blaming the wire',
        () async {
      final h = await harness(throwOnCreate: const NotConnectedException());

      await startNewSession(h.container);

      final abort = h.container.read(newSessionStartAbortProvider)!;
      expect(abort.reason, NewSessionStartAbortReason.notSent);
      expect(abort.detail, "Not sent — this computer isn't connected.");
      expect(abort.createUnanswered, isFalse);
    });

    // A send that never left proves nothing about the earlier attempt, which
    // may have made the session; dropping its id would let the next Send make
    // a second one.
    test('a create that never left keeps the id of an unanswered one',
        () async {
      final h = await harness(throwOnCreate: TimeoutException('no reply'));
      await startNewSession(h.container);
      final kept = h.container.read(newSessionUnknownCreateProvider)!;
      h.service.throwOnCreateOverride = const NotConnectedException();
      await startNewSession(h.container);

      expect(h.service.createIds[1], kept.requestId);
      expect(h.container.read(newSessionUnknownCreateProvider), kept);
    });

    test('an unanswered create is marked safe to send again', () async {
      final h = await harness(throwOnCreate: TimeoutException('no reply'));
      await startNewSession(h.container);
      final abort = h.container.read(newSessionStartAbortProvider)!;
      expect(abort.reason, NewSessionStartAbortReason.replyTimedOut);
      expect(abort.createUnanswered, isTrue);
    });

    test('a create lost with the connection is marked safe to send again',
        () async {
      final h = await harness(throwOnCreate: const SessionDownException());
      await startNewSession(h.container);
      final abort = h.container.read(newSessionStartAbortProvider)!;
      expect(abort.reason, NewSessionStartAbortReason.sessionDown);
      expect(abort.createUnanswered, isTrue);
    });

    // The session exists by then and its id is gone, so sending the draft
    // again would make a second one.
    test('an unanswered start is offered a Retry, not reported as an abort',
        () async {
      final toaster = _RecordingToaster();
      final h = await harness(
        startOutcomes: [TimeoutException('no reply')],
        toaster: toaster,
      );
      await startNewSession(h.container);
      expect(h.container.read(newSessionStartAbortProvider), isNull);
      expect(toaster.shown, hasLength(1));
      expect(toaster.shown.single.actionLabel, 'Retry');
    });

    group('an unconfirmed start', () {
      Future<_Harness> unconfirmed(
        _RecordingToaster toaster,
        List<Object?> outcomes,
      ) async {
        final h = await harness(startOutcomes: outcomes, toaster: toaster);
        h.container.read(newSessionPromptProvider.notifier).set('fix the bug');
        h.container
            .read(workbenchSurfaceProvider.notifier)
            .set(WorkbenchSurface.newSession);
        return h;
      }

      test('offers Retry naming the machine, with no composer mounted',
          () async {
        final toaster = _RecordingToaster();
        final h = await unconfirmed(toaster, [TimeoutException('no reply')]);

        await startNewSession(h.container);

        expect(toaster.shown, hasLength(1));
        expect(
          toaster.shown.single.title,
          "This computer didn't confirm the start.",
        );
        expect(h.container.read(newSessionStartAbortProvider), isNull);
        // The session exists and the user was already taken to it.
        expect(h.container.read(activeSessionIdProvider), 's-new');
      });

      test('Retry resends the same id, session and prompt without a second '
          'create', () async {
        final toaster = _RecordingToaster();
        final h = await unconfirmed(toaster, [TimeoutException('no reply')]);
        await startNewSession(h.container);

        toaster.shown.single.onAction!();
        await pumpEventQueue();

        expect(h.service.created, 1);
        expect(h.service.startIds, hasLength(2));
        expect(h.service.startIds[0], isNotNull);
        expect(h.service.startIds[1], h.service.startIds[0]);
        expect(h.service.started, ['s-new', 's-new']);
        expect(h.service.prompts, ['fix the bug', 'fix the bug']);
        expect(h.service.raiseRefusals, [true, true]);
        // A Retry is pressed by a user who may be watching the link come back,
        // so it waits for it like any other session action instead of failing
        // as not sent.
        expect(h.service.connectWaits[1], kUserActionConnectWait);
      });

      // The session exists, so the draft that made it is spent: left in the
      // form, its next Send would create a second session with a fresh id.
      test('a later Send does not make a second session', () async {
        final toaster = _RecordingToaster();
        final h = await unconfirmed(toaster, [TimeoutException('no reply')]);
        await startNewSession(h.container);

        await startNewSession(h.container);

        expect(h.service.created, 1);
        expect(h.container.read(newSessionPromptProvider), '');
        // The prompt still travels with the Retry, so it is not lost.
        toaster.shown.single.onAction!();
        await pumpEventQueue();
        expect(h.service.prompts, ['fix the bug', 'fix the bug']);
        // Neither the failure nor the confirmed Retry moves the focus.
        expect(h.container.read(activeSessionIdProvider), 's-new');
      });

      test('a draft the user moved on to is left alone', () async {
        final toaster = _RecordingToaster();
        var edited = false;
        final h = await harness(
          startOutcomes: [TimeoutException('no reply')],
          toaster: toaster,
          onStart: (container) async {
            await Future<void>.delayed(Duration.zero);
            if (edited) return;
            edited = true;
            container
                .read(newSessionPromptProvider.notifier)
                .set('something else');
          },
        );
        h.container.read(newSessionPromptProvider.notifier).set('fix the bug');
        await startNewSession(h.container);

        expect(h.container.read(newSessionPromptProvider), 'something else');
        toaster.shown.single.onAction!();
        await pumpEventQueue();
        expect(h.container.read(newSessionPromptProvider), 'something else');
      });

      test('a start lost with the connection offers the same Retry', () async {
        final toaster = _RecordingToaster();
        final h = await unconfirmed(toaster, [const SessionDownException()]);

        await startNewSession(h.container);

        expect(toaster.shown, hasLength(1));
        expect(toaster.shown.single.actionLabel, 'Retry');
        expect(h.container.read(newSessionStartAbortProvider), isNull);
      });

      // The create already landed, so the session exists: aborting would leave
      // a draft whose next Send makes a second one.
      test('a start that never left keeps the session and offers Retry',
          () async {
        final toaster = _RecordingToaster();
        final h = await unconfirmed(toaster, [const NotConnectedException()]);

        await startNewSession(h.container);

        expect(h.container.read(newSessionStartAbortProvider), isNull);
        expect(toaster.shown, hasLength(1));
        expect(toaster.shown.single.actionLabel, 'Retry');
        expect(toaster.shown.single.title, contains('created'));
        expect(toaster.shown.single.title, contains('not started'));
        expect(h.container.read(newSessionPromptProvider), '');

        await startNewSession(h.container);
        expect(h.service.created, 1);

        toaster.shown.single.onAction!();
        await pumpEventQueue();
        expect(h.service.created, 1);
        expect(h.service.startIds, hasLength(2));
        expect(h.service.startIds[1], h.service.startIds[0]);
        expect(h.service.started, ['s-new', 's-new']);
        expect(h.service.prompts, ['fix the bug', 'fix the bug']);
        expect(h.service.connectWaits[1], kUserActionConnectWait);
      });

      test('a refused Retry is reported like any start refusal', () async {
        final toaster = _RecordingToaster();
        final h = await unconfirmed(toaster, [
          TimeoutException('no reply'),
          const SessionOperationException('WORKTREE_MISSING', null),
        ]);
        await startNewSession(h.container);

        toaster.shown.single.onAction!();
        await pumpEventQueue();

        expect(toaster.shown, hasLength(2));
        expect(toaster.shown[1].actionLabel, isNull);
        expect(toaster.shown[1].kind, ToastKind.error);
        expect(toaster.shown[1].title, contains('delete the session'));
      });

      test('a Retry that is unanswered again offers another Retry', () async {
        final toaster = _RecordingToaster();
        final h = await unconfirmed(toaster, [
          TimeoutException('no reply'),
          TimeoutException('still nothing'),
        ]);
        await startNewSession(h.container);

        toaster.shown.single.onAction!();
        await pumpEventQueue();

        expect(toaster.shown, hasLength(2));
        expect(toaster.shown[1].actionLabel, 'Retry');
        toaster.shown[1].onAction!();
        await pumpEventQueue();
        expect(h.service.startIds, hasLength(3));
        expect(h.service.startIds.first, isNotNull);
        expect(h.service.startIds.toSet(), hasLength(1));
      });
    });

    test('a success with the user still on the canvas navigates', () async {
      final h = await harness();
      h.container
          .read(workbenchSurfaceProvider.notifier)
          .set(WorkbenchSurface.newSession);

      await startNewSession(h.container);

      expect(
        h.container.read(workbenchSurfaceProvider),
        WorkbenchSurface.workspace,
      );
      expect(h.container.read(pendingActiveSessionIdProvider), 's-new');
    });
  });

  group('start with attachments', () {
    Future<_Harness> harness({
      Object? throwOnDelete,
      Future<void> Function(
        ProviderContainer container,
        String fileName,
        UploadCancelToken? token,
      )?
      onUpload,
      Future<void> Function(ProviderContainer container)? onCreate,
    }) async {
      useInMemoryPrefs();
      final stores = await buildTestStoreOverrides();
      addTearDown(stores.close);
      final transport = FakeAgentTransport();
      addTearDown(transport.dispose);
      final cache = await CachedSessionsStore.open();
      final session = ProjectSession(
        projectId: _projectId,
        transport: transport,
        mode: ProjectSessionMode.local,
        cachedSessionsStore: cache,
        onClose: transport.dispose,
      );
      addTearDown(session.close);
      late ProviderContainer container;
      final service = _StubSessionsService(
        session,
        cache,
        onCreate: () async => onCreate?.call(container),
        onStart: () async {},
        throwOnDelete: throwOnDelete,
      );
      final uploads = <String>[];
      container = ProviderContainer(
        overrides: [
          ...stores.overrides,
          newSessionUploaderProvider.overrideWithValue(
            (s, checkoutId) => _FakeUploader(
              s,
              checkoutId,
              uploads,
              (name, token) async => onUpload?.call(container, name, token),
            ),
          ),
          newSessionIsolationReadyProvider.overrideWithValue(true),
          selectedTargetProjectProvider.overrideWith(
            () => ValueController(
              const PickerProject(
                id: _projectId,
                name: 'p1',
                detail: '/tmp/p1',
                isLocal: true,
              ),
            ),
          ),
          newSessionChatCapableToolsProvider.overrideWith((ref) async => null),
          projectSessionFactoryProvider.overrideWithValue(
            (Ref ref, String projectId) async => session,
          ),
          sessionsServiceProvider.overrideWithValue(service),
        ],
      );
      addTearDown(container.dispose);
      container.read(newSessionPromptProvider.notifier).set('fix');
      container
          .read(workbenchSurfaceProvider.notifier)
          .set(WorkbenchSurface.newSession);
      return _Harness(container, service, [], uploads);
    }

    void attach(ProviderContainer c, List<String> names) {
      for (final n in names) {
        c
            .read(newSessionAttachmentsProvider.notifier)
            .add(n, 10, Uint8List(10), null);
      }
    }

    test('copies in order after create and before start, and the prompt '
        'carries the staged paths', () async {
      late _Harness h;
      h = await harness(
        onUpload: (c, name, _) async => h.service.calls.add('upload:$name'),
      );
      attach(h.container, ['a.png', 'b.png']);

      await startNewSession(h.container);

      expect(h.uploads, ['a.png@co-1', 'b.png@co-1']);
      expect(h.service.calls, [
        'create',
        'upload:a.png',
        'upload:b.png',
        'start',
      ]);
      expect(
        h.service.prompts.single,
        'fix\n\nAttached file: /staged/a.png\nAttached file: /staged/b.png',
      );
      // The remembered goal is what the user typed, not the path block.
      expect(h.container.read(sessionOpeningPromptsProvider)['s-new'], 'fix');
      expect(h.container.read(newSessionAttachmentsProvider), isEmpty);
    });

    test('Stop mid-file cancels the token at once, deletes the isolated '
        'session and keeps the draft', () async {
      var cancelSeenWhileUploading = false;
      final h = await harness(
        onUpload: (c, name, token) async {
          if (name != 'a.png') return;
          c.read(newSessionStartProgressProvider.notifier).requestCancel();
          await token!.whenCancelled.timeout(
            const Duration(seconds: 2),
            onTimeout: () {},
          );
          cancelSeenWhileUploading = token.isCancelled;
        },
      );
      h.container.read(newSessionIsolatedProvider.notifier).set(true);
      attach(h.container, ['a.png', 'b.png']);

      await startNewSession(h.container);

      expect(cancelSeenWhileUploading, isTrue);
      expect(h.service.deletes.single, {
        'id': 's-new',
        'force': true,
        'removeCheckout': true,
        'deleteBranch': true,
      });
      expect(
        h.container.read(newSessionStartAbortProvider)?.reason,
        NewSessionStartAbortReason.cancelled,
      );
      expect(h.service.started, isEmpty);
      expect(h.container.read(newSessionAttachmentsProvider), hasLength(2));
      expect(h.container.read(newSessionPromptProvider), 'fix');
    });

    test('an upload failure deletes the session and names the file', () async {
      final h = await harness(
        onUpload: (c, name, _) async {
          if (name == 'b.png') throw const UploadException('TOO_LARGE', '');
        },
      );
      attach(h.container, ['a.png', 'b.png']);

      await startNewSession(h.container);

      final abort = h.container.read(newSessionStartAbortProvider)!;
      expect(abort.reason, NewSessionStartAbortReason.copyFailed);
      expect(
        abort.detail,
        uploadErrorText(const UploadException('TOO_LARGE', ''), 'b.png'),
      );
      expect(h.service.deletes, hasLength(1));
      expect(h.service.started, isEmpty);
    });

    test('a delete that throws says the session was left on the machine', () async {
      final h = await harness(
        throwOnDelete: StateError('boom'),
        onUpload: (c, name, _) async =>
            throw const UploadException('OFFLINE', ''),
      );
      attach(h.container, ['a.png']);

      await startNewSession(h.container);

      final abort = h.container.read(newSessionStartAbortProvider)!;
      expect(abort.reason, NewSessionStartAbortReason.copyFailed);
      expect(abort.detail, contains('The session was left on this computer'));
    });

    test('a project switch mid-copy still starts, without taking the '
        'focus', () async {
      final h = await harness(
        onUpload: (c, name, _) async {
          c
              .read(selectedTargetProvider.notifier)
              .set(const LocalProject('other'));
        },
      );
      attach(h.container, ['a.png']);

      await startNewSession(h.container);

      expect(h.service.started, ['s-new']);
      expect(h.service.prompts.single, contains('Attached file: /staged/a.png'));
      expect(h.container.read(activeSessionIdProvider), isNull);
    });

    test('the created id is held while copying and released after both '
        'outcomes', () async {
      var heldDuringCopy = false;
      final ok = await harness(
        onUpload: (c, name, _) async =>
            heldDuringCopy = c.read(sessionStartHoldProvider).contains('s-new'),
      );
      attach(ok.container, ['a.png']);
      await startNewSession(ok.container);
      expect(heldDuringCopy, isTrue);
      expect(ok.container.read(sessionStartHoldProvider), isEmpty);

      final failed = await harness(
        onUpload: (c, name, _) async =>
            throw const UploadException('OFFLINE', ''),
      );
      attach(failed.container, ['a.png']);
      await startNewSession(failed.container);
      expect(failed.container.read(sessionStartHoldProvider), isEmpty);
    });

    test('a too-large file refuses the start before anything is created', () async {
      final h = await harness();
      h.container
          .read(newSessionAttachmentsProvider.notifier)
          .add('big.zip', 21 * 1024 * 1024, null, null);

      await startNewSession(h.container);

      expect(h.service.created, 0);
      expect(
        h.container.read(newSessionStartAbortProvider)?.reason,
        NewSessionStartAbortReason.createRefused,
      );
    });

    test('the demo refuses attachments before creating', () async {
      final h = await harness();
      h.container.read(demoModeProvider.notifier).set(true);
      attach(h.container, ['a.png']);

      await startNewSession(h.container);

      expect(h.service.created, 0);
      expect(
        h.container.read(newSessionStartAbortProvider)?.reason,
        NewSessionStartAbortReason.createRefused,
      );
    });

    test('Stop is offered while copying and not while creating or '
        'launching', () {
      final container = ProviderContainer();
      addTearDown(container.dispose);
      final start = container.read(newSessionStartProgressProvider.notifier);
      start.begin(
        phase: NewSessionStartPhase.activating,
        targetId: _projectId,
        targetName: 'p1',
        deviceName: '',
        agentLabel: 'Claude Code',
        isolated: false,
        title: 't',
      );
      bool cancellable() =>
          container.read(newSessionStartProgressProvider)!.isCancellable;
      start.advance(NewSessionStartPhase.creating);
      expect(cancellable(), isFalse);
      start.advance(NewSessionStartPhase.copying);
      expect(cancellable(), isTrue);
      start.advance(NewSessionStartPhase.launching);
      expect(cancellable(), isFalse);
    });
  });

  group('start progress controller', () {
    test('advance never rewinds a start already past that phase', () {
      final container = ProviderContainer();
      addTearDown(container.dispose);
      final start = container.read(newSessionStartProgressProvider.notifier);
      start.begin(
        phase: NewSessionStartPhase.activating,
        targetId: _projectId,
        targetName: 'p1',
        deviceName: '',
        agentLabel: 'Claude Code',
        isolated: false,
        title: 'fix the bug',
      );
      start.advance(NewSessionStartPhase.creating);

      start.advance(NewSessionStartPhase.connecting);

      final progress = container.read(newSessionStartProgressProvider)!;
      expect(progress.phase, NewSessionStartPhase.creating);
      // The point of the guard: a rewind past the boundary would re-offer a
      // Stop the flow can no longer honour.
      expect(progress.isCancellable, isFalse);
    });

    test('a completed checkout rides on every later abort', () {
      final container = ProviderContainer();
      addTearDown(container.dispose);
      final start = container.read(newSessionStartProgressProvider.notifier);
      start.begin(
        phase: NewSessionStartPhase.switchingBranch,
        targetId: _projectId,
        targetName: 'p1',
        deviceName: '',
        agentLabel: 'Claude Code',
        isolated: false,
        title: 'fix the bug',
        branch: 'feature/x',
      );
      start.markBranchSwitched('feature/x');

      start.abort(NewSessionStartAbortReason.cancelled);

      // "Start cancelled." alone would be a lie: the checkout landed on the
      // bridge and moved the tree under every session in the folder.
      final abort = container.read(newSessionStartAbortProvider)!;
      expect(abort.reason, NewSessionStartAbortReason.cancelled);
      expect(abort.branchSwitchedTo, 'feature/x');
    });

    test('the next start does not inherit the previous checkout', () {
      final container = ProviderContainer();
      addTearDown(container.dispose);
      final start = container.read(newSessionStartProgressProvider.notifier);
      void arm() => start.begin(
        phase: NewSessionStartPhase.activating,
        targetId: _projectId,
        targetName: 'p1',
        deviceName: '',
        agentLabel: 'Claude Code',
        isolated: false,
        title: 'fix the bug',
      );
      arm();
      start.markBranchSwitched('feature/x');
      start.abort(NewSessionStartAbortReason.cancelled);
      start.end();

      arm();
      start.abort(NewSessionStartAbortReason.cancelled);

      expect(
        container.read(newSessionStartAbortProvider)!.branchSwitchedTo,
        isNull,
      );
    });
  });
}

class _RecordingToaster extends AppToaster {
  final shown = <AppToast>[];

  @override
  void show(AppToast toast, {Duration duration = const Duration(seconds: 4)}) {
    shown.add(toast);
  }
}

class _Harness {
  _Harness(this.container, this.service, this.phases, this.uploads);

  /// `<file>@<checkoutId>` per upload, in call order.
  final List<String> uploads;
  final ProviderContainer container;
  final _StubSessionsService service;
  final List<NewSessionStartPhase> phases;
}

/// Answers `session:create` / `session:start` in process, and gives a test a
/// hook that runs INSIDE each call — the only place from which the cancel
/// boundary can be probed while the start is genuinely at that stage.
class _StubSessionsService extends SessionsService {
  _StubSessionsService(
    super.session,
    CachedSessionsStore cache, {
    required this.onCreate,
    required this.onStart,
    this.throwOnCreate,
    this.throwOnDelete,
  }) : super.fromSession(cache: cache);

  final Object? throwOnDelete;

  /// Every call in order, so a test can assert create < upload < start.
  final calls = <String>[];
  final prompts = <String?>[];
  final deletes = <Map<String, Object?>>[];

  @override
  Future<SessionDeleteAck> delete(
    String id, {
    bool? force,
    bool? removeCheckout,
    bool? deleteBranch,
    String? requestId,
  }) async {
    calls.add('delete');
    deletes.add({
      'id': id,
      'force': force,
      'removeCheckout': removeCheckout,
      'deleteBranch': deleteBranch,
    });
    final err = throwOnDelete;
    if (err != null) throw err;
    return SessionDeleteAck.deleted;
  }

  final Future<void> Function() onCreate;
  final Future<void> Function() onStart;

  /// Set to simulate `create()` failing the way `ProjectSession.newPending`'s
  /// down/up registry does — e.g. `SessionDownException()` — rather than
  /// answering with a session.
  final Object? throwOnCreate;
  Object? throwOnCreateOverride;

  int created = 0;
  final createIds = <String?>[];
  final started = <String>[];
  final startIds = <String?>[];
  final raiseRefusals = <bool>[];

  /// Consumed one per start call: null answers with the session, anything
  /// else is thrown.
  final startOutcomes = <Object?>[];
  final connectWaits = <Duration?>[];

  @override
  Future<SessionEntry?> create({
    String? name,
    String? tool,
    String? command,
    String? args,
    String? mode,
    String approvalPolicy = 'default',
    String isolation = 'shared',
    String? baseBranch,
    String? requestId,
  }) async {
    createIds.add(requestId);
    await onCreate();
    created++;
    calls.add('create');
    final err = throwOnCreateOverride ?? throwOnCreate;
    if (err != null) throw err;
    return _entry('s-new');
  }

  @override
  Future<SessionEntry?> start(
    String id, {
    String? initialPrompt,
    bool raiseRefusal = false,
    String? requestId,
    Duration? connectWait,
  }) async {
    await onStart();
    calls.add('start');
    prompts.add(initialPrompt);
    started.add(id);
    startIds.add(requestId);
    raiseRefusals.add(raiseRefusal);
    connectWaits.add(connectWait);
    if (startOutcomes.isNotEmpty) {
      final outcome = startOutcomes.removeAt(0);
      if (outcome != null) throw outcome;
    }
    return _entry(id);
  }

  static SessionEntry _entry(String id) => SessionEntry(
    id: id,
    name: 'fix the bug',
    createdAt: 0,
    lastUsedAt: 0,
    archived: false,
    running: true,
    checkoutId: 'co-1',
  );
}

/// Records each upload and lets a test hold it open until its token cancels.
class _FakeUploader extends UploadService {
  _FakeUploader(super.session, String checkoutId, this.log, this.behaviour)
    : super.fromSession(checkoutId: checkoutId);

  final List<String> log;
  final Future<void> Function(String fileName, UploadCancelToken? token)
  behaviour;

  @override
  Future<UploadResult> upload({
    required String fileName,
    required Uint8List bytes,
    String? mimeType,
    void Function(int sent, int total)? onProgress,
    UploadCancelToken? cancelToken,
  }) async {
    log.add('$fileName@$checkoutId');
    await behaviour(fileName, cancelToken);
    if (cancelToken?.isCancelled ?? false) {
      throw const UploadException('CANCELLED', 'Upload cancelled');
    }
    return UploadResult(path: '/staged/$fileName');
  }
}

class _SeededRecentAgentsNotifier extends RecentAgentsNotifier {
  _SeededRecentAgentsNotifier(this._seed);
  final List<RecentAgent> _seed;
  @override
  List<RecentAgent> build() {
    super.build(); // wire the store-change subscription
    return _seed;
  }
}
