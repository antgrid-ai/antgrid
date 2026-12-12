import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../connection/supervisor_state.dart';
import '../launcher/host_controller.dart';
import '../project/project_session_registry.dart';
import '../util/device_id.dart';
import 'account_machines.dart' show kLocalMachineName;
import 'agent_transport.dart' show selectedTargetProvider;
import 'host_status.dart';
import 'providers.dart' show focusedMachineNameProvider;
import 'supervisor_status.dart';

/// Where the focused project's link to its agent stands, in the order the
/// connection comes up: the machine, then the project's own stream on it.
enum LinkPhase { up, connectingMachine, startingProject, blocked, offline }

/// Whether [registrationId]'s project transport can carry a request. False
/// while the session is unresolved: nothing can be sent yet either.
final projectEstablishedProvider = StreamProvider.autoDispose
    .family<bool, String>((ref, registrationId) {
      // Watched synchronously: an async* body starts only on first listen,
      // which can come after the provider was disposed (a demo exit), and a
      // watch on that dead ref throws.
      final transport = ref
          .watch(projectSessionProvider(registrationId))
          .value
          ?.transport;
      if (transport == null) return Stream<bool>.value(false);
      return (() async* {
        yield transport.isEstablished;
        yield* transport.establishedChanges;
      })();
    });

final focusedLinkPhaseProvider = Provider.autoDispose<LinkPhase>((ref) {
  final target = ref.watch(selectedTargetProvider);
  if (target == null) return LinkPhase.up;
  final id = target.registrationId;
  final established =
      ref.watch(projectEstablishedProvider(id)).value ?? false;
  if (target.isLocal) {
    final hostUp =
        ref.watch(hostStatusProvider).value?.phase == HostPhase.up;
    if (!hostUp) return LinkPhase.connectingMachine;
    return established ? LinkPhase.up : LinkPhase.startingProject;
  }
  final machine = baseDeviceUuid(id);
  final status = ref.watch(supervisorStatusProvider(machine)).value;
  if (status is Blocked) return LinkPhase.blocked;
  if (ref.watch(machineKnownOfflineProvider(machine))) {
    return LinkPhase.offline;
  }
  if (status is! Connected) return LinkPhase.connectingMachine;
  return established ? LinkPhase.up : LinkPhase.startingProject;
});

/// Neutral copy for a wait that needs no action from the user. Callers show it
/// for the connecting phases only; blocked and offline have their own surfaces.
String connectingLabel(LinkPhase phase, String? machineName) =>
    phase == LinkPhase.startingProject
    ? 'Starting project…'
    : 'Connecting to ${machineName ?? kLocalMachineName}…';

final focusedConnectingLabelProvider = Provider.autoDispose<String>(
  (ref) => connectingLabel(
    ref.watch(focusedLinkPhaseProvider),
    ref.watch(focusedMachineNameProvider),
  ),
);
