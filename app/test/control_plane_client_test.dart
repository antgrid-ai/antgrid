import 'dart:async';

import 'package:flutter_test/flutter_test.dart';

import 'package:antgrid_relay_client/antgrid_relay_client.dart'
    show RpcException, SnapshotEnd;
import 'package:antgrid/services/control_plane_client.dart';
import 'helpers/fake_agent_transport.dart';

void main() {
  test('service-backed agents do not need an executable path', () {
    final tool = AdvertisedTool.fromJson({'tool': 'service', 'label': 'Service'});
    expect(tool?.tool, 'service');
    expect(tool?.path, isNull);
    expect(AdvertisedTool.fromJson({'tool': 'service', 'path': 12}), isNull);
  });
  test('agent:projects populates the projects list', () async {
    final t = FakeAgentTransport();
    final client = ControlPlaneClient(transport: t);

    t.emit('agent:projects', {
      'projects': [
        {
          'projectId': 'projA',
          'label': 'Project A',
          'path': '/home/u/a',
          'running': true,
        },
        {'projectId': 'projB', 'label': 'Project B', 'running': false},
      ],
    });
    await Future<void>.delayed(Duration.zero);

    final projects = client.currentState.projects;
    expect(projects, hasLength(2));
    expect(projects[0].projectId, 'projA');
    expect(projects[0].label, 'Project A');
    expect(projects[0].path, '/home/u/a');
    expect(projects[0].running, isTrue);
    expect(projects[1].projectId, 'projB');
    expect(projects[1].label, 'Project B');
    expect(projects[1].running, isFalse);
    expect(projects[1].path, isNull);

    await client.dispose();
  });

  test(
    'agent:projects parses the work status, null when absent/unknown',
    () async {
      final t = FakeAgentTransport();
      final client = ControlPlaneClient(transport: t);
      addTearDown(client.dispose);

      t.emit('agent:projects', {
        'projects': [
          {'projectId': 'a', 'running': true, 'status': 'working'},
          {'projectId': 'b', 'running': true, 'status': 'attention'},
          {'projectId': 'c', 'running': false, 'status': 'error'},
          {'projectId': 'd', 'running': false, 'status': 'done'},
          {'projectId': 'e', 'running': false, 'status': 'bogus'},
          {'projectId': 'f', 'running': false},
        ],
      });
      await Future<void>.delayed(Duration.zero);

      final byId = {
        for (final p in client.currentState.projects) p.projectId: p.status,
      };
      expect(byId['a'], AgentWorkStatus.working);
      expect(byId['b'], AgentWorkStatus.attention);
      expect(byId['c'], AgentWorkStatus.error);
      expect(byId['d'], AgentWorkStatus.done);
      // Unknown value (newer bridge) and a missing field both degrade to null —
      // the app falls back to `running`.
      expect(byId['e'], isNull);
      expect(byId['f'], isNull);
    },
  );

  test(
    'agent:projects parses runningSessions, null when absent (older bridge)',
    () async {
      final t = FakeAgentTransport();
      final client = ControlPlaneClient(transport: t);
      addTearDown(client.dispose);

      t.emit('agent:projects', {
        'projects': [
          {'projectId': 'a', 'running': true, 'runningSessions': 2},
          {'projectId': 'b', 'running': true, 'runningSessions': 0},
          {'projectId': 'c', 'running': false},
        ],
      });
      await Future<void>.delayed(Duration.zero);

      final byId = {
        for (final p in client.currentState.projects)
          p.projectId: p.runningSessions,
      };
      expect(byId['a'], 2);
      expect(byId['b'], 0);
      expect(byId['c'], isNull);
    },
  );

  group('machine-level remoteAccessEnabled', () {
    test('false parses (switch off — empty projects with a reason)', () async {
      final t = FakeAgentTransport();
      final client = ControlPlaneClient(transport: t);
      addTearDown(client.dispose);

      t.emit('agent:projects', {
        'projects': <Object>[],
        'remoteAccessEnabled': false,
      });
      await Future<void>.delayed(Duration.zero);

      expect(client.currentState.projects, isEmpty);
      expect(client.currentState.remoteAccessEnabled, isFalse);
    });

    test('true parses (online, genuinely no projects)', () async {
      final t = FakeAgentTransport();
      final client = ControlPlaneClient(transport: t);
      addTearDown(client.dispose);

      t.emit('agent:projects', {
        'projects': <Object>[],
        'remoteAccessEnabled': true,
      });
      await Future<void>.delayed(Duration.zero);

      expect(client.currentState.remoteAccessEnabled, isTrue);
    });

    test(
      'absent key → null, and a keyless advert resets a stale flag',
      () async {
        final t = FakeAgentTransport();
        final client = ControlPlaneClient(transport: t);
        addTearDown(client.dispose);

        // Older bridge: no key at all → unknown, never assumed off.
        t.emit('agent:projects', {'projects': <Object>[]});
        await Future<void>.delayed(Duration.zero);
        expect(client.currentState.remoteAccessEnabled, isNull);

        // A new-bridge advert sets the flag…
        t.emit('agent:projects', {
          'projects': <Object>[],
          'remoteAccessEnabled': false,
        });
        await Future<void>.delayed(Duration.zero);
        expect(client.currentState.remoteAccessEnabled, isFalse);

        // …and a subsequent keyless advert (bridge downgrade / mixed replay)
        // clears it back to unknown rather than leaving the stale flag.
        t.emit('agent:projects', {'projects': <Object>[]});
        await Future<void>.delayed(Duration.zero);
        expect(client.currentState.remoteAccessEnabled, isNull);
      },
    );

    test('clearAdvert() resets the flag to unknown', () async {
      final t = FakeAgentTransport();
      final client = ControlPlaneClient(transport: t);
      addTearDown(client.dispose);

      t.emit('agent:projects', {
        'projects': <Object>[],
        'remoteAccessEnabled': true,
      });
      await Future<void>.delayed(Duration.zero);
      expect(client.currentState.remoteAccessEnabled, isTrue);

      // A dropped peer says nothing about its switch — back to neutral copy.
      client.clearAdvert();
      expect(client.currentState.remoteAccessEnabled, isNull);
    });
  });

  test('startProject sends a project:start with the projectId', () async {
    final t = FakeAgentTransport();
    final client = ControlPlaneClient(transport: t);

    await client.startProject('projA');

    final sent = t.sent.firstWhere((m) => m['type'] == 'project:start');
    expect(sent['projectId'], 'projA');

    await client.dispose();
  });

  test('startProject fails fast (no silent drop) when the session is not '
      'established', () async {
    final t = FakeAgentTransport();
    final client = ControlPlaneClient(transport: t);

    // Keyless window: the stream reads connected but a send would silently drop
    // (sendOnStream no-ops without keys). Tier-2 fail-fast so awaitProjectRunning
    // never burns the full 30s on an undeliverable start.
    t.setEstablished(false);

    await expectLater(
      client.startProject('projA'),
      throwsA(isA<RpcException>()),
    );
    // Nothing was pushed onto the wire — the caller gets to retry, not strand.
    expect(t.sent.any((m) => m['type'] == 'project:start'), isFalse);

    await client.dispose();
  });

  test('NOT_ALLOWED error response surfaces error state, no throw', () async {
    final t = FakeAgentTransport();
    final client = ControlPlaneClient(transport: t);

    // Agent error shape: { ok:false, error:{ code, message } }.
    t.emitJson({
      'type': 'project:start',
      'ok': false,
      'error': {
        'code': 'NOT_ALLOWED',
        'message': 'mobile access is disabled on this machine',
      },
    });
    await Future<void>.delayed(Duration.zero);

    expect(client.currentState.lastError, isNotNull);
    expect(client.currentState.lastError!.code, 'NOT_ALLOWED');
    expect(
      client.currentState.lastError!.message,
      'mobile access is disabled on this machine',
    );

    await client.dispose();
  });

  // An empty tool list is both "not heard yet" and "nothing installed"; only
  // the status lets a one-shot reader wait for the first.
  test('an agent:tools advert marks tools received; clearAdvert marks both '
      'missing', () async {
    final transport = FakeAgentTransport();
    final client = ControlPlaneClient(transport: transport);
    addTearDown(client.dispose);
    expect(client.currentState.toolsAdvert, AdvertStatus.unknown);

    transport.emit('agent:tools', {'tools': <Object>[]});
    await Future<void>.delayed(Duration.zero);
    expect(client.currentState.toolsAdvert, AdvertStatus.received);
    expect(client.currentState.tools, isEmpty);

    client.clearAdvert();
    expect(client.currentState.toolsAdvert, AdvertStatus.missing);
    expect(client.currentState.projectsAdvert, AdvertStatus.missing);
  });

  group('advert sync', () {
    void endPull(FakeAgentTransport t, {bool answered = true}) {
      final m = SnapshotEnd(answered: answered).toMessage();
      t.emitJson(m.json, channel: m.channel);
    }

    ({AdvertStatus tools, AdvertStatus projects}) statuses(
      ControlPlaneClient c,
    ) => (
      tools: c.currentState.toolsAdvert,
      projects: c.currentState.projectsAdvert,
    );

    test('a connected machine is pending until its pull ends', () async {
      final t = FakeAgentTransport();
      final presence = StreamController<bool>.broadcast();
      addTearDown(presence.close);
      final client = ControlPlaneClient(
        transport: t,
        peerPresence: presence.stream,
      );
      addTearDown(client.dispose);

      presence.add(true);
      await pumpEventQueue();
      expect(statuses(client), (
        tools: AdvertStatus.pending,
        projects: AdvertStatus.pending,
      ));

      t.emit('agent:tools', {'tools': <Object>[]});
      await pumpEventQueue();
      expect(statuses(client), (
        tools: AdvertStatus.received,
        projects: AdvertStatus.pending,
      ));

      // The pull carried no projects advert: it is not coming from this pull.
      endPull(t);
      await pumpEventQueue();
      expect(statuses(client), (
        tools: AdvertStatus.received,
        projects: AdvertStatus.missing,
      ));

      // A live advert later still lands.
      t.emit('agent:projects', {'projects': <Object>[]});
      await pumpEventQueue();
      expect(client.currentState.projectsAdvert, AdvertStatus.received);
    });

    test('an unanswered pull marks what never came missing', () async {
      final t = FakeAgentTransport();
      final client = ControlPlaneClient(transport: t, present: true);
      addTearDown(client.dispose);
      endPull(t, answered: false);
      await pumpEventQueue();
      expect(statuses(client), (
        tools: AdvertStatus.missing,
        projects: AdvertStatus.missing,
      ));
    });

    test('a client built for a connected machine starts pending', () {
      final client = ControlPlaneClient(
        transport: FakeAgentTransport(),
        present: true,
      );
      addTearDown(client.dispose);
      expect(statuses(client), (
        tools: AdvertStatus.pending,
        projects: AdvertStatus.pending,
      ));
    });

    // A client built after the pull is replayed its frames and end marker
    // from the transport's cache, and they can beat presence's first value.
    test('a pull that ended before presence keeps its verdict', () async {
      final t = FakeAgentTransport();
      final presence = StreamController<bool>.broadcast();
      addTearDown(presence.close);
      final client = ControlPlaneClient(
        transport: t,
        peerPresence: presence.stream,
      );
      addTearDown(client.dispose);

      t.emit('agent:projects', {'projects': <Object>[]});
      endPull(t);
      await pumpEventQueue();
      presence.add(true);
      await pumpEventQueue();
      expect(statuses(client), (
        tools: AdvertStatus.missing,
        projects: AdvertStatus.received,
      ));
    });

    test('a drop resets to unknown and a reconnect is pending again', () async {
      final t = FakeAgentTransport();
      final presence = StreamController<bool>.broadcast();
      addTearDown(presence.close);
      final client = ControlPlaneClient(
        transport: t,
        peerPresence: presence.stream,
        present: true,
      );
      addTearDown(client.dispose);
      endPull(t);
      await pumpEventQueue();
      expect(client.currentState.toolsAdvert, AdvertStatus.missing);

      presence.add(false);
      await pumpEventQueue();
      expect(statuses(client), (
        tools: AdvertStatus.unknown,
        projects: AdvertStatus.unknown,
      ));

      presence.add(true);
      await pumpEventQueue();
      expect(statuses(client), (
        tools: AdvertStatus.pending,
        projects: AdvertStatus.pending,
      ));
    });

    // The supervisor can drop to Climbing and back while the session stays
    // up (re-resolving coordinates): the drop wipes the lists, and no new pull
    // follows it.
    group('presence that returns on the same session', () {
      Future<(FakeAgentTransport, ControlPlaneClient)> blip(
        StreamController<bool> presence,
      ) async {
        final t = FakeAgentTransport();
        final client = ControlPlaneClient(
          transport: t,
          peerPresence: presence.stream,
          present: true,
        );
        addTearDown(client.dispose);
        t.emit('agent:tools', {'tools': <Object>[]});
        t.emit('agent:projects', {'projects': <Object>[]});
        endPull(t);
        await pumpEventQueue();
        presence.add(false);
        await pumpEventQueue();
        return (t, client);
      }

      test('re-asks for the advert', () async {
        final presence = StreamController<bool>.broadcast();
        addTearDown(presence.close);
        final (t, client) = await blip(presence);
        t.requestHandler = (_, _) => {
          'frames': [
            {'type': 'agent:tools', 'tools': <Object>[]},
            {'type': 'agent:projects', 'projects': <Object>[]},
          ],
        };
        presence.add(true);
        await pumpEventQueue();
        expect(t.requests.map((r) => r.method), ['state.snapshot']);
        expect(statuses(client), (
          tools: AdvertStatus.received,
          projects: AdvertStatus.received,
        ));
      });

      test('reads as missing when the re-ask fails', () async {
        final presence = StreamController<bool>.broadcast();
        addTearDown(presence.close);
        final (t, client) = await blip(presence);
        t.requestHandler = (_, _) =>
            throw RpcException('E_TIMEOUT', 'timed out');
        presence.add(true);
        await pumpEventQueue();
        expect(statuses(client), (
          tools: AdvertStatus.missing,
          projects: AdvertStatus.missing,
        ));
      });

      test('a new establishment waits for its own pull instead', () async {
        final presence = StreamController<bool>.broadcast();
        addTearDown(presence.close);
        final (t, client) = await blip(presence);
        t.setEstablishedQuietly(false);
        t.setEstablishedQuietly(true);
        await pumpEventQueue();
        presence.add(true);
        await pumpEventQueue();
        expect(t.requests, isEmpty);
        expect(statuses(client), (
          tools: AdvertStatus.pending,
          projects: AdvertStatus.pending,
        ));
      });
    });

    test('an answered refresh marks what its reply left out missing', () async {
      final t = FakeAgentTransport();
      final client = ControlPlaneClient(transport: t, present: true);
      addTearDown(client.dispose);
      t.requestHandler = (_, _) => {
        'frames': [
          {'type': 'agent:tools', 'tools': <Object>[]},
        ],
      };
      await client.refresh();
      expect(statuses(client), (
        tools: AdvertStatus.received,
        projects: AdvertStatus.missing,
      ));
    });
  });

  test('parses agent:tools into the tools set', () async {
    final transport = FakeAgentTransport();
    final client = ControlPlaneClient(transport: transport);
    addTearDown(client.dispose);

    // FakeAgentTransport.emit(type, [extra]) stamps `type` + id/timestamp and
    // emits on the 'control' channel — do NOT pass 'control' as the first arg.
    transport.emit('agent:tools', {
      'tools': [
        {'tool': 'claude-code', 'path': '/usr/bin/claude'},
        {'tool': 'codex', 'path': '/usr/bin/codex'},
      ],
    });
    await Future<void>.delayed(Duration.zero);

    expect(client.currentState.tools.map((t) => t.tool).toSet(), {
      'claude-code',
      'codex',
    });
  });

  test(
    'parses agent:tools chatCapable when present, null when absent',
    () async {
      final transport = FakeAgentTransport();
      final client = ControlPlaneClient(transport: transport);
      addTearDown(client.dispose);

      transport.emit('agent:tools', {
        'tools': [
          {
            'tool': 'claude-code',
            'path': '/usr/bin/claude',
            'chatCapable': true,
          },
          {
            'tool': 'github-copilot',
            'path': '/usr/bin/copilot',
            'chatCapable': false,
          },
          {'tool': 'cursor-agent', 'path': '/usr/bin/cursor-agent'},
        ],
      });
      await Future<void>.delayed(Duration.zero);

      final byTool = {for (final t in client.currentState.tools) t.tool: t};
      expect(byTool['claude-code']!.chatCapable, isTrue);
      expect(byTool['github-copilot']!.chatCapable, isFalse);
      expect(byTool['cursor-agent']!.chatCapable, isNull);
    },
  );

  test(
    'refresh() re-pulls state.snapshot and applies the response frames',
    () async {
      final t = FakeAgentTransport();
      final client = ControlPlaneClient(transport: t);
      addTearDown(client.dispose);

      // Simulate the bridge recompute: the snapshot RESPONSE carries the fresh
      // advert (a project that wasn't there at connect). The bus dedups an
      // unchanged live push, so refresh must read these response frames directly.
      t.requestHandler = (method, params) => {
        'frames': [
          {
            'type': 'agent:projects',
            'projects': [
              {'projectId': 'late', 'label': 'Late Project', 'running': false},
            ],
          },
        ],
      };

      await client.refresh();

      expect(t.requests, hasLength(1));
      expect(t.requests.single.method, 'state.snapshot');
      expect(client.currentState.projects, hasLength(1));
      expect(client.currentState.projects.single.projectId, 'late');
    },
  );

  test('refresh() swallows an RpcException and keeps current state', () async {
    final t = FakeAgentTransport();
    final client = ControlPlaneClient(transport: t);
    addTearDown(client.dispose);

    t.emit('agent:projects', {
      'projects': [
        {'projectId': 'p1', 'running': true},
      ],
    });
    await Future<void>.delayed(Duration.zero);

    // Offline/pre-RPC agent: request throws. refresh must not rethrow, and the
    // previously-advertised projects must remain.
    t.requestHandler = (_, _) => throw RpcException('E_TIMEOUT', 'timed out');
    await client.refresh();

    expect(client.currentState.projects, hasLength(1));
    expect(client.currentState.projects.single.projectId, 'p1');
  });

  test('peerPresence=false clears the cached advert (reactive offline)', () async {
    final t = FakeAgentTransport();
    final presence = StreamController<bool>.broadcast();
    addTearDown(presence.close);
    final client = ControlPlaneClient(
      transport: t,
      peerPresence: presence.stream,
    );
    addTearDown(client.dispose);

    t.emit('agent:projects', {
      'projects': [
        {'projectId': 'p1', 'running': true},
      ],
    });
    await Future<void>.delayed(Duration.zero);
    expect(client.currentState.projects, hasLength(1));

    // The control-plane peer drops (desktop closed). The relay transport emits
    // no disconnect, so the presence signal is what flips the client to offline.
    presence.add(false);
    await Future<void>.delayed(Duration.zero);
    expect(
      client.currentState.projects,
      isEmpty,
      reason: 'a peer disconnect must clear the stale advert reactively',
    );

    // A re-advert after the peer returns repopulates without a manual refresh.
    presence.add(true);
    t.emit('agent:projects', {
      'projects': [
        {'projectId': 'p2', 'running': true},
      ],
    });
    await Future<void>.delayed(Duration.zero);
    expect(client.currentState.projects.single.projectId, 'p2');
  });

  test('state stream emits on agent:projects', () async {
    final t = FakeAgentTransport();
    final client = ControlPlaneClient(transport: t);

    final future = client.stateStream.first;
    t.emit('agent:projects', {
      'projects': [
        {'projectId': 'p1', 'running': true},
      ],
    });

    final state = await future;
    expect(state.projects, hasLength(1));
    expect(state.projects.first.projectId, 'p1');

    await client.dispose();
  });

  group('listSessions', () {
    test('returns parsed sessions from the sessions.list response', () async {
      final t = FakeAgentTransport();
      final client = ControlPlaneClient(transport: t);
      addTearDown(client.dispose);

      t.requestHandler = (method, params) => {
        'sessions': [
          {
            'id': 's1',
            'name': 'Session 1',
            'createdAt': 1,
            'lastUsedAt': 2,
            'archived': false,
            'running': false,
          },
        ],
      };

      final sessions = await client.listSessions('p1');

      expect(t.requests.single.method, 'sessions.list');
      expect(t.requests.single.params, {
        'projectId': 'p1',
        'includeArchived': false,
      });
      expect(sessions, hasLength(1));
      expect(sessions.single.id, 's1');
    });

    test('propagates a NOT_ALLOWED RpcException', () async {
      final t = FakeAgentTransport();
      final client = ControlPlaneClient(transport: t);
      addTearDown(client.dispose);

      t.requestHandler = (_, _) => throw RpcException('NOT_ALLOWED', 'no');

      await expectLater(
        () => client.listSessions('p1'),
        throwsA(
          isA<RpcException>().having((e) => e.code, 'code', 'NOT_ALLOWED'),
        ),
      );
    });
  });

  group('gitBranches & gitCheckout', () {
    test('gitBranches sends git.branches RPC and returns catalog', () async {
      final t = FakeAgentTransport();
      final client = ControlPlaneClient(transport: t);
      addTearDown(client.dispose);

      t.requestHandler = (method, params) => {
        'isRepository': true,
        'current': 'main',
        'branches': ['main', 'dev'],
      };

      final catalog = await client.gitBranches(projectId: 'p1');
      expect(catalog.isRepository, isTrue);
      expect(catalog.current, 'main');
      expect(catalog.branches, ['main', 'dev']);
      expect(t.requests.single.method, 'git.branches');
      expect(t.requests.single.params, {'projectId': 'p1'});
    });

    test(
      'gitCheckout sends git.checkout RPC with allowActiveSessions',
      () async {
        final t = FakeAgentTransport();
        final client = ControlPlaneClient(transport: t);
        addTearDown(client.dispose);

        t.requestHandler = (method, params) => {'current': 'dev'};

        final current = await client.gitCheckout(
          projectId: 'p1',
          branch: 'dev',
          allowActiveSessions: true,
        );
        expect(current, 'dev');
        expect(t.requests.single.method, 'git.checkout');
        expect(t.requests.single.params, {
          'projectId': 'p1',
          'branch': 'dev',
          'allowActiveSessions': true,
        });
      },
    );
  });

  group('capabilityCard', () {
    Map<String, dynamic> card() => {
      'os': {'name': 'Windows', 'version': '10.0.26200', 'arch': 'x64'},
      'projects': {
        'p1': {
          'label': 'antgrid',
          'remote': 'github.com/owner/repo',
          'branch': 'development',
        },
        'p2': {'label': 'scratch', 'remote': null, 'branch': null},
      },
    };

    test('asks about the whole catalog when no ids are given', () async {
      final t = FakeAgentTransport();
      final client = ControlPlaneClient(transport: t);
      addTearDown(client.dispose);

      t.requestHandler = (method, params) => card();

      final result = await client.capabilityCard();

      expect(t.requests.single.method, 'machine.capability-card');
      // Omitted, not sent as null: the absent field is what asks for every
      // project the machine has seen.
      expect(t.requests.single.params, isEmpty);
      expect(result.os.name, 'Windows');
      expect(result.os.version, '10.0.26200');
      expect(result.os.arch, 'x64');
      expect(result.projects['p1']!.remote, 'github.com/owner/repo');
      expect(result.projects['p1']!.branch, 'development');
      expect(result.projects['p1']!.label, 'antgrid');
    });

    test('a project with no origin and no branch parses as nulls', () async {
      final t = FakeAgentTransport();
      final client = ControlPlaneClient(transport: t);
      addTearDown(client.dispose);

      t.requestHandler = (method, params) => card();

      final result = await client.capabilityCard(projectIds: ['p1', 'p2']);

      expect(t.requests.single.params, {
        'projectIds': ['p1', 'p2'],
      });
      expect(result.projects['p2']!.remote, isNull);
      expect(result.projects['p2']!.branch, isNull);
      expect(result.projects['p2']!.label, 'scratch');
    });

    // A newer bridge widening the card must not cost the caller the fields it
    // does understand, and an id the machine does not know is simply absent.
    test('unknown keys are ignored and omitted projects stay omitted', () async {
      final t = FakeAgentTransport();
      final client = ControlPlaneClient(transport: t);
      addTearDown(client.dispose);

      t.requestHandler = (method, params) => {
        'os': {
          'name': 'macOS',
          'version': '15.0',
          'arch': 'arm64',
          'kernel': 'Darwin',
        },
        'projects': {
          'p1': {'remote': 'github.com/owner/repo', 'dirty': true},
        },
        'agents': ['claude'],
      };

      final result = await client.capabilityCard(projectIds: ['p1', 'gone']);
      expect(result.os.name, 'macOS');
      expect(result.projects.keys, ['p1']);
      expect(result.projects['p1']!.remote, 'github.com/owner/repo');
      expect(result.projects['p1']!.label, isNull);
    });

    test('a response with no OS is a BAD_RESPONSE, not a half card', () async {
      final t = FakeAgentTransport();
      final client = ControlPlaneClient(transport: t);
      addTearDown(client.dispose);

      t.requestHandler = (method, params) => {'projects': {}};

      await expectLater(
        client.capabilityCard(),
        throwsA(
          isA<RpcException>().having((e) => e.code, 'code', 'BAD_RESPONSE'),
        ),
      );
    });

    // The case every caller has to degrade around: a bridge predating the card
    // answers E_UNKNOWN_METHOD (the generic unrecognised-RPC-method reply),
    // and the dialog above this shows no card rather than refusing to open.
    test('propagates E_UNKNOWN_METHOD from a bridge predating the card', () async {
      final t = FakeAgentTransport();
      final client = ControlPlaneClient(transport: t);
      addTearDown(client.dispose);

      t.requestHandler = (_, _) => throw RpcException('E_UNKNOWN_METHOD', 'no');

      await expectLater(
        client.capabilityCard(),
        throwsA(
          isA<RpcException>().having((e) => e.code, 'code', 'E_UNKNOWN_METHOD'),
        ),
      );
    });
  });

  test('capabilityCard sends projectIds and repoKeys under the bridge names', () async {
    final t = FakeAgentTransport();
    final client = ControlPlaneClient(transport: t);
    addTearDown(client.dispose);

    t.requestHandler = (method, params) => {
      'os': {'name': 'Windows', 'version': '10.0.26200', 'arch': 'x64'},
      'projects': <String, dynamic>{},
    };

    await client.capabilityCard(
      projectIds: ['p1'],
      repoKeys: ['github.com/owner/repo'],
    );

    // Spelled out rather than derived: Zod drops a key the bridge does not
    // declare without erroring, so a rename on either side degrades to an
    // unasked card rather than to a failure.
    expect(t.requests.single.method, 'machine.capability-card');
    expect(t.requests.single.params, {
      'projectIds': ['p1'],
      'repoKeys': ['github.com/owner/repo'],
    });
  });
}
