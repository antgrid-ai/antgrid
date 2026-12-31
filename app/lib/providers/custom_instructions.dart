import 'package:antgrid_relay_client/antgrid_relay_client.dart'
    show RpcException;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../demo/demo_identity.dart' show kDemoRefusalCode, kDemoRefusalText;
import '../launcher/host_control_client.dart';
import '../lead/custom_instructions.dart';
import '../models/memory.dart' show MemoryTarget;
import '../services/remote_call.dart';
import '../utils/platform_utils.dart';
import 'account_machines.dart' show machineConnectedProvider;
import 'control_plane.dart';
import 'demo_mode.dart';

typedef CustomInstructionsRequest =
    Future<Map<String, dynamic>> Function(Map<String, dynamic> request);

/// Resolves the transport at call time and watches nothing, as
/// `memoryRequestProvider` does, but never starts this computer's host: a text
/// can wait until something else needs the host up.
final customInstructionsRequestProvider = Provider.autoDispose
    .family<CustomInstructionsRequest, MemoryTarget>((ref, target) {
      final container = ref.container;
      return (request) async {
        if (container.read(demoModeProvider)) {
          throw const CustomInstructionsException(
            kDemoRefusalCode,
            kDemoRefusalText,
          );
        }
        const notConnected = CustomInstructionsException(
          'NOT_CONNECTED',
          'The machine is not connected.',
        );
        if (target.machineId case final machineId?) {
          final client = await connectedControlPlaneClient(
            container,
            machineId,
          );
          if (client == null) throw notConnected;
          final result = await remoteRequest(
            client.transport,
            'customInstructions.request',
            params: request,
            // Matches the loopback path.
            deadline: const Duration(seconds: 15),
          );
          return switch (result) {
            RemoteConfirmed(:final value) => value,
            RemoteNotSent() => throw notConnected,
            RemoteNoAnswer() => throw const CustomInstructionsException(
              'E_TIMEOUT',
              'The machine did not answer.',
            ),
            RemoteLostAfterSend() => throw const CustomInstructionsException(
              'TRANSPORT',
              'The connection dropped before the machine answered.',
            ),
            RemoteRefused(:final error) => throw error,
          };
        }
        if (isMobilePlatform) throw notConnected;
        final host = await container.read(hostControllerProvider).peekHost();
        if (host == null) throw notConnected;
        final client = HostControlClient(
          port: host.controlPort,
          token: host.token,
        );
        try {
          return await client.customInstructionsRequest(request);
        } finally {
          client.close();
        }
      };
    });

String customInstructionsErrorCode(Object error) => switch (error) {
  CustomInstructionsException(:final code) ||
  RpcException(:final code) ||
  HostControlException(:final code) => code,
  _ => '',
};

/// A machine's custom instructions, read again whenever it connects. Asks only
/// a machine that is already connected, so watching this never dials one.
final customInstructionsProvider = FutureProvider.autoDispose
    .family<CustomInstructionsRead, MemoryTarget>((ref, target) async {
      if (ref.watch(demoModeProvider)) {
        return const CustomInstructionsUnsupported();
      }
      if (!ref.watch(machineConnectedProvider(target.machineId))) {
        return const CustomInstructionsNotConnected();
      }
      final request = ref.watch(customInstructionsRequestProvider(target));
      try {
        return CustomInstructionsLoaded(
          CustomInstructions.fromJson(await request({'op': 'get'})),
        );
      } catch (error) {
        // A `get` carries nothing a bridge could find fault with, so the
        // loopback listener's BAD_REQUEST means it does not know the verb.
        if (const {
          'BAD_REQUEST',
          'E_UNKNOWN_METHOD',
        }.contains(customInstructionsErrorCode(error))) {
          return const CustomInstructionsUnsupported();
        }
        rethrow;
      }
    });

/// The user asked again, so this may do what watching must not: start this
/// computer's host, or dial a remote machine, whose settled dial failure is
/// cached. A connected machine is only asked again.
Future<void> retryCustomInstructions(
  RefreshRef ref,
  MemoryTarget target,
) async {
  if (!ref.read(machineConnectedProvider(target.machineId))) {
    if (target.machineId case final machineId?) {
      await retryMachineControlPlane(ref, machineId);
    } else if (!isMobilePlatform) {
      await ref.read(hostControllerProvider).ensureHost();
    }
    if (!ref.mounted) return;
  }
  ref.invalidate(customInstructionsProvider(target));
}
