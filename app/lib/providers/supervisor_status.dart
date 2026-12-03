import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../connection/supervisor_state.dart';
import 'relay_connection.dart';

/// Read-only [SupervisorStatus] for [bareDeviceUuid]'s machine socket — `peek`
/// only, NEVER dials. Null when nothing has been dialed for this machine yet.
///
/// This is the ONE source of truth the workspace UI reads: every
/// connection-health surface (reachability, status chips, boot-screen phases,
/// blocked-state banners) reads the supervisor instead of the raw relay
/// `RelayConnectionState`, which stopped being able to say "the agent showed
/// up" once the pairing rung was deleted.
///
/// Subscribes to [MachineConnection.statusStream], never to `supervisor` — the
/// supervisor is built several awaits after the connection appears, so a
/// one-shot peek at it would dead-end on the normal cold-launch ordering.
final supervisorStatusProvider = StreamProvider.autoDispose
    .family<SupervisorStatus?, String>((ref, bareDeviceUuid) async* {
      ref.watch(relayConnectionChangesProvider);
      final conn = ref
          .read(relayConnectionManagerProvider)
          .peek(bareDeviceUuid);
      if (conn == null) {
        yield null;
        return;
      }
      yield* conn.statusStream;
    });

/// Central slot conflict is deliberately separate from native payload health.
final centralControlConflictProvider = StreamProvider.autoDispose
    .family<bool, String>((ref, bareDeviceUuid) async* {
      ref.watch(relayConnectionChangesProvider);
      final conn = ref
          .read(relayConnectionManagerProvider)
          .peek(bareDeviceUuid);
      if (conn == null) {
        yield false;
        return;
      }
      yield* conn.centralConflictStream;
    });

/// Whether the relay sees [bareDeviceUuid]'s machine (see
/// [MachineConnection.peerOnlineStream]); null when nothing has been dialed for
/// it or our own central socket is not admitted. `peek` only, never dials.
final machinePeerOnlineProvider = StreamProvider.autoDispose
    .family<bool?, String>((ref, bareDeviceUuid) async* {
      ref.watch(relayConnectionChangesProvider);
      final conn = ref
          .read(relayConnectionManagerProvider)
          .peek(bareDeviceUuid);
      if (conn == null) {
        yield null;
        return;
      }
      yield* conn.peerOnlineStream;
    });

/// The relay reports [bareDeviceUuid]'s machine gone while no native session
/// is up. The native dial never settles against an unreachable machine (it
/// climbs until awaitSession's 90 s timeout and then keeps climbing), so this
/// is every surface's earlier answer to "is it offline". A machine that has
/// only just gone to sleep stays false until the relay's liveness check drops
/// it.
final machineKnownOfflineProvider = Provider.autoDispose.family<bool, String>((
  ref,
  bareDeviceUuid,
) {
  if (ref.watch(supervisorStatusProvider(bareDeviceUuid)).value is Connected) {
    return false;
  }
  return ref.watch(machinePeerOnlineProvider(bareDeviceUuid)).value == false;
});
