import 'package:collection/collection.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../lead/lead_capability.dart';
import '../models/agent_descriptor.dart';
import '../models/lead_state.dart';
import '../models/project_catalog.dart' show kLocalMachineKey;
import '../project/project_session_registry.dart';
import '../services/lead_service.dart';
import 'demo_mode.dart';
import 'seeded_stream.dart';

/// The Lead service of a WARM project, or null. Never warms one: a cold project
/// has no Lead state to read, and watching [projectSessionProvider] for a cold
/// id would open a connection.
final leadServiceProvider = Provider.family<LeadService?, String>((
  ref,
  entryId,
) {
  if (!ref.watch(projectSessionRegistryProvider).contains(entryId)) {
    return null;
  }
  // AsyncLoading keeps the previous value, so a session closed by an
  // invalidation would otherwise hand out its disposed service.
  final session = ref.watch(projectSessionProvider(entryId)).value;
  if (session == null || session.isClosed) return null;
  return session.leadService;
});

/// Latest full `lead:state` of a warm project (null while cold or before the
/// first frame).
final leadStateProvider = StreamProvider.family<LeadStateModel?, String>((
  ref,
  entryId,
) {
  final service = ref.watch(leadServiceProvider(entryId));
  if (service == null) return Stream.value(null);
  return seededStream<LeadStateModel?>(
    () => service.currentState,
    service.stateStream,
  );
});

typedef LeadTaskKey = ({String entryId, String taskId});

/// One task of a warm project's Lead (the light summary).
final leadTaskProvider = Provider.family<LeadTaskModel?, LeadTaskKey>(
  (ref, key) =>
      ref.watch(leadStateProvider(key.entryId)).value?.taskById(key.taskId),
);

/// The full task (`get_task`). A draft answers from its own wire detail with no
/// round-trip; a started task is fetched again only when its summary changes.
/// Not kept alive: the detail is large and only an open panel needs it.
final leadTaskDetailProvider = FutureProvider.autoDispose
    .family<LeadTaskDetailModel?, LeadTaskKey>((ref, key) async {
      // Watching only the hash: the whole state changes on every frame.
      final hash = ref.watch(
        leadTaskProvider(key).select((t) => t?.summaryHash),
      );
      if (hash == null) return null;
      final task = ref.read(leadTaskProvider(key));
      if (task == null) return null;
      if (task.draft != null) return task.draft;
      final service = ref.read(leadServiceProvider(key.entryId));
      if (service == null) return null;
      return service.getTask(key.taskId);
    });

/// Per machine ([kLocalMachineKey] or a machine uuid): the agent descriptors
/// its bridge last advertised. Written only by the control-plane reaper; the
/// merged agent catalog cannot answer a per-machine question.
final machineAgentDescriptorsProvider =
    NotifierProvider<
      MachineAgentDescriptorsController,
      Map<String, List<AgentDescriptor>>
    >(MachineAgentDescriptorsController.new);

class MachineAgentDescriptorsController
    extends Notifier<Map<String, List<AgentDescriptor>>> {
  static const _lists = ListEquality<AgentDescriptor>();
  static const _maps = MapEquality<String, List<AgentDescriptor>>(
    values: _lists,
  );

  @override
  Map<String, List<AgentDescriptor>> build() => const {};

  void setMachine(String machineId, List<AgentDescriptor> agents) {
    if (ref.read(demoModeProvider)) return;
    _commit({...state, machineId: List.unmodifiable(agents)});
  }

  void clearMachine(String machineId) {
    if (ref.read(demoModeProvider)) return;
    if (!state.containsKey(machineId)) return;
    _commit({
      for (final e in state.entries)
        if (e.key != machineId) e.key: e.value,
    });
  }

  /// Sign-out and machine loss: every remote bridge goes, the local one stays.
  void clearRemote() {
    if (ref.read(demoModeProvider)) return;
    final local = state[kLocalMachineKey];
    _commit({kLocalMachineKey: ?local});
  }

  void _commit(Map<String, List<AgentDescriptor>> next) {
    if (_maps.equals(state, next)) return;
    state = next;
  }
}

/// Per machine: whether its bridge can run a Lead. Absent reads as false.
final machineLeadSupportProvider = Provider<Map<String, bool>>(
  (ref) => {
    for (final e in ref.watch(machineAgentDescriptorsProvider).entries)
      e.key: machineSupportsLead(e.value),
  },
);

bool leadSupportedOn(Map<String, bool> support, String machineId) =>
    support[machineId] ?? false;
