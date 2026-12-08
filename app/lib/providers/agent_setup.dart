import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/agent_descriptor.dart';
import '../util/device_id.dart';
import 'agent_catalog.dart';
import 'agent_transport.dart';
import 'control_plane.dart';
import 'demo_mode.dart';
import 'new_session_picker.dart';
import 'ui_attention_providers.dart';

typedef AgentSetupMachine = ({String? uuid, String label});

final agentSetupMachineProvider = Provider<AgentSetupMachine>((ref) {
  final inComposer =
      ref.watch(workbenchSurfaceProvider) == WorkbenchSurface.newSession;
  final focused = inComposer ? null : ref.watch(selectedTargetProvider);
  final target =
      focused ?? sessionTargetOf(ref.watch(selectedTargetProjectProvider));
  final source = inComposer ? ref.watch(visiblePickerSourceProvider) : null;
  final uuid = target != null
      ? target.isLocal
            ? null
            : baseDeviceUuid(target.registrationId)
      : inComposer
      ? source?.machineUuid
      : machineUuidFromSourceId(ref.watch(selectedSourceIdProvider));
  if (uuid == null) return (uuid: null, label: 'this computer');
  return (uuid: uuid, label: _machineLabel(ref, uuid));
});

String _machineLabel(Ref ref, String uuid) {
  for (final source in ref.watch(pickerSourcesProvider)) {
    if (source.machineUuid == uuid) return source.label;
  }
  return 'the selected computer';
}

/// The remote machine the New Session composer points at, or null for this
/// computer, the demo, or no pick. Sourced the same way as
/// [newSessionDetectedToolsProvider], so the two always describe one machine.
final newSessionRemoteMachineProvider =
    Provider.autoDispose<AgentSetupMachine?>((ref) {
      final target = sessionTargetOf(ref.watch(selectedTargetProjectProvider));
      final String? uuid;
      if (target != null) {
        uuid = target.isLocal || ref.watch(demoModeProvider)
            ? null
            : baseDeviceUuid(target.registrationId);
      } else {
        final source = ref.watch(visiblePickerSourceProvider);
        uuid = source?.isLocal == true ? null : source?.machineUuid;
      }
      if (uuid == null) return null;
      return (uuid: uuid, label: _machineLabel(ref, uuid));
    });

/// True while the composer's remote machine has not reported its agents:
/// still connecting, unreachable, or connected without an advert. Nothing can
/// start until it does; the status above the composer says which it is.
final newSessionRemoteWaitingProvider = Provider.autoDispose<bool>((ref) {
  final tools = ref.watch(newSessionDetectedToolsProvider);
  if (!tools.hasError && tools.value != null) return false;
  return ref.watch(newSessionRemoteMachineProvider) != null;
});

final agentSetupToolsProvider =
    Provider.autoDispose<AsyncValue<Map<String, String?>?>>((ref) {
      if (ref.watch(workbenchSurfaceProvider) == WorkbenchSurface.newSession) {
        return ref.watch(newSessionDetectedToolsProvider);
      }
      final machine = ref.watch(agentSetupMachineProvider);
      return machine.uuid == null
          ? ref.watch(localDetectedToolsProvider)
          : ref.watch(remoteDetectedToolsProvider(machine.uuid!));
    });

final agentSetupCatalogProvider = Provider.autoDispose<List<AgentDescriptor>>((
  ref,
) {
  final machine = ref.watch(agentSetupMachineProvider);
  final advertised = machine.uuid == null
      ? ref.watch(localToolsListProvider).value?.agents
      : ref.watch(controlPlaneStateProvider(machine.uuid!)).value?.agents;
  return advertised != null && advertised.isNotEmpty
      ? advertised
      : ref.watch(agentCatalogProvider).values.toList();
});

Future<void> retryAgentSetup(
  ProviderContainer container,
  AgentSetupMachine machine,
) async {
  if (machine.uuid == null) {
    container.invalidate(localToolsListProvider);
    container.invalidate(localDetectedToolsProvider);
    await container.read(localDetectedToolsProvider.future);
  } else {
    await retryMachineControlPlane(
      RefreshRef.ofContainer(container),
      machine.uuid!,
    );
  }
}

/// A custom command is usable only after the user has supplied it explicitly.
final newSessionNeedsAgentSetupProvider = Provider.autoDispose<bool>((ref) {
  if (ref.watch(newSessionStartInFlightProvider)) return false;
  if (ref.watch(newSessionAgentProvider) is CustomAgent &&
      ref.watch(newSessionCustomCmdProvider).trim().isNotEmpty) {
    return false;
  }
  // A remote machine that has not answered says nothing about its agents, and
  // on a phone that is every connect: the composer stays, with the remote
  // status above it, rather than an install prompt for a connection problem.
  if (ref.watch(newSessionRemoteWaitingProvider)) return false;
  final tools = ref.watch(newSessionDetectedToolsProvider);
  return tools.hasError || (tools.value?.isEmpty ?? true);
});
