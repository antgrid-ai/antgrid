import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:antgrid/providers/project_work_status.dart';
import 'package:antgrid/providers/recent_sessions.dart';
import 'package:antgrid/services/control_plane_client.dart';

/// Container with the advert map seeded for [machineUuid]. The controller's
/// build() degrades to an empty map when the cached-sessions store isn't
/// overridden, so nothing else needs stubbing here.
ProviderContainer _seeded(
  String machineUuid,
  Map<String, AgentWorkStatus> statuses,
) {
  final container = ProviderContainer();
  addTearDown(container.dispose);
  container
      .read(remoteProjectStatusProvider.notifier)
      .setMachineStatuses(machineUuid, statuses);
  return container;
}

void main() {
  group('sessionRowStatus', () {
    AgentWorkStatus call({
      AgentWorkStatus? advert,
      Map<String, AgentWorkStatus>? perSession,
      String sessionId = 's1',
      bool running = true,
      AgentWorkStatus? live,
    }) => sessionRowStatus(
      advert: advert,
      perSession: perSession,
      sessionId: sessionId,
      running: running,
      live: live,
    );

    test('the open project\'s live stamp outranks a lagging advert', () {
      // The chat you are looking at moves on its own data plane; the Recent row
      // must not keep saying "done" until the machine's advert comes round.
      expect(
        call(
          live: AgentWorkStatus.working,
          perSession: const {'s1': AgentWorkStatus.done},
          running: false,
        ),
        AgentWorkStatus.working,
      );
    });

    test('a running session with no advert at all is done, not working', () {
      // The regression this guards: a merely-open session used to read
      // "Working" forever. Only the bridge's advert (a prompt in flight) can
      // say working now.
      expect(call(), AgentWorkStatus.done);
    });

    test('a stopped session is done even while the project is busy', () {
      expect(
        call(advert: AgentWorkStatus.working, running: false),
        AgentWorkStatus.done,
      );
    });

    test('a per-session entry outranks a stale cached running:false', () {
      // The bridge files a status only for sessions it lists as RUNNING, so the
      // entry proves liveness. `running` comes from the cached row, which loads
      // false from disk — masking on it blanked every Recent row after a
      // restart, including the session the agent was blocked on.
      expect(
        call(
          perSession: const {'s1': AgentWorkStatus.attention},
          running: false,
        ),
        AgentWorkStatus.attention,
      );
    });

    test('the session\'s own status wins over the project rollup', () {
      // The point of the per-session view: a sibling being blocked must not
      // paint this row amber.
      expect(
        call(
          advert: AgentWorkStatus.attention,
          perSession: const {
            's1': AgentWorkStatus.working,
            's2': AgentWorkStatus.attention,
          },
        ),
        AgentWorkStatus.working,
      );
    });

    test('a per-session map present but silent about this row reads done', () {
      // Present-but-missing means the bridge knows this project's sessions and
      // this one isn't among the running ones — NOT "fall back to the project".
      expect(
        call(advert: AgentWorkStatus.working, perSession: const {}),
        AgentWorkStatus.done,
      );
    });

    test('no per-session map falls back to the project advert', () {
      // Older bridge / cold project: the rollup is all we have.
      for (final s in AgentWorkStatus.values) {
        expect(call(advert: s), s);
      }
    });
  });

  group('sessionWorkStatusProvider', () {
    test('reads the per-session map, falling back to the project', () {
      final container = _seeded('m1', const {
        'm1.p': AgentWorkStatus.attention,
      });
      // No per-session data yet → the rollup.
      expect(
        container.read(
          sessionWorkStatusProvider((
            entryId: 'm1.p',
            sessionId: 's1',
            running: true,
          )),
        ),
        AgentWorkStatus.attention,
      );
      container
          .read(remoteSessionStatusProvider.notifier)
          .setMachineSessionStatuses('m1', const {
            'm1.p': {
              's1': AgentWorkStatus.working,
              's2': AgentWorkStatus.attention,
            },
          });
      expect(
        container.read(
          sessionWorkStatusProvider((
            entryId: 'm1.p',
            sessionId: 's1',
            running: true,
          )),
        ),
        AgentWorkStatus.working,
      );
      expect(
        container.read(
          sessionWorkStatusProvider((
            entryId: 'm1.p',
            sessionId: 's2',
            running: true,
          )),
        ),
        AgentWorkStatus.attention,
      );
    });

    test('a closed socket clears the machine\'s per-session entries', () {
      final container = ProviderContainer();
      addTearDown(container.dispose);
      final notifier = container.read(remoteSessionStatusProvider.notifier);
      notifier.setMachineSessionStatuses('m1', const {
        'm1.p': {'s1': AgentWorkStatus.working},
      });
      notifier.setMachineSessionStatuses('m1', const {});
      expect(container.read(remoteSessionStatusProvider), isEmpty);
    });

    test('an unchanged re-delivery keeps the SAME inner map instance', () {
      // Widgets select the inner map; a fresh-but-equal instance would rebuild
      // every session row on every advert re-push.
      final container = ProviderContainer();
      addTearDown(container.dispose);
      final notifier = container.read(remoteSessionStatusProvider.notifier);
      notifier.setMachineSessionStatuses('m1', {
        'm1.p': {'s1': AgentWorkStatus.working},
      });
      final first = container.read(remoteSessionStatusProvider)['m1.p'];
      notifier.setMachineSessionStatuses('m1', {
        'm1.p': {'s1': AgentWorkStatus.working},
      });
      expect(
        identical(container.read(remoteSessionStatusProvider)['m1.p'], first),
        isTrue,
      );
    });

    test('local (bare-key) writes do not disturb a machine\'s entries', () {
      final container = ProviderContainer();
      addTearDown(container.dispose);
      final notifier = container.read(remoteSessionStatusProvider.notifier);
      notifier.setMachineSessionStatuses('m1', const {
        'm1.p': {'s1': AgentWorkStatus.working},
      });
      notifier.setLocalSessionStatuses(const {
        'antgrid': {'s9': AgentWorkStatus.attention},
      });
      final state = container.read(remoteSessionStatusProvider);
      expect(state['m1.p'], const {'s1': AgentWorkStatus.working});
      expect(state['antgrid'], const {'s9': AgentWorkStatus.attention});
    });
  });
}
