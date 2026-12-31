import 'package:collection/collection.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../lead/lead_ui_api.dart' show leadComposerTargetProvider;
import '../models/lead_state.dart';
import 'lead.dart';
import 'lead_sidebar.dart' show leadSupportedForEntryProvider;
import 'project_index.dart';

/// The session attached to a project's orchestrator composer, not yet sent.
typedef LeadAttachedSession = ({String sessionId, String name});

/// Held outside any widget so the session stays attached while an orchestrator
/// is started first.
final leadAttachedSessionProvider =
    NotifierProvider.family<
      LeadAttachedSessionController,
      LeadAttachedSession?,
      String
    >(LeadAttachedSessionController.new);

class LeadAttachedSessionController extends Notifier<LeadAttachedSession?> {
  LeadAttachedSessionController(this.entryId);
  final String entryId;

  @override
  LeadAttachedSession? build() => null;

  void attach(String sessionId, String name) =>
      state = (sessionId: sessionId, name: name);

  void clear() => state = null;

  /// The message carrying the session is on its way. The task that takes it can
  /// arrive before the answer, and must not read as someone else's.
  bool sending = false;
}

typedef LeadSessionKey = ({String entryId, String sessionId});

/// The task that is about to take [LeadSessionKey.sessionId]. The session
/// itself says nothing until the restart, so only the task can tell.
final leadHandOverTaskProvider =
    Provider.autoDispose.family<LeadTaskModel?, LeadSessionKey>(
      (ref, key) => ref
          .watch(leadStateProvider(key.entryId))
          .value
          ?.tasks
          .firstWhereOrNull(
            (t) =>
                t.handOver?.sessionId == key.sessionId && leadHandOverShown(t),
          ),
    );

/// Whether [task] is waiting for its session, or failed to take it, and the
/// user has something to see or do about that.
bool leadHandOverShown(LeadTaskModel task) =>
    (task.handOver?.pending ?? false) &&
    task.state != LeadTaskState.paused &&
    task.state != LeadTaskState.done &&
    task.state != LeadTaskState.cancelled;

/// The task that holds [sessionId], so the bridge would refuse to hand it over
/// again. Wider than [leadHandOverTaskProvider]: a planned or paused task holds
/// its session too, though there is nothing to show for it.
LeadTaskModel? leadSessionTask(LeadStateModel? state, String sessionId) =>
    state?.tasks.firstWhereOrNull(
      (t) =>
          t.handOver?.sessionId == sessionId &&
          t.handOver!.step != LeadHandOverStep.released &&
          t.state != LeadTaskState.done &&
          t.state != LeadTaskState.cancelled,
    );

typedef LeadHandOverToolKey = ({String entryId, String tool});

/// Whether [LeadHandOverToolKey.tool] can be an orchestrator agent on the
/// machine holding the project.
final leadHandOverToolProvider = Provider.family<bool, LeadHandOverToolKey>((
  ref,
  key,
) {
  if (!ref.watch(leadSupportedForEntryProvider(key.entryId))) return false;
  final descriptors = ref.watch(machineAgentDescriptorsProvider);
  for (final g in ref.watch(projectGroupsProvider)) {
    for (final m in g.members) {
      if (m.entryId != key.entryId) continue;
      return descriptors[m.machineId]?.any(
            (d) => d.tool == key.tool && d.canLead,
          ) ??
          false;
    }
  }
  return false;
});

/// The sessions whose take back is still in flight.
final leadTakingBackProvider =
    NotifierProvider<LeadTakingBackController, Set<LeadSessionKey>>(
      LeadTakingBackController.new,
    );

class LeadTakingBackController extends Notifier<Set<LeadSessionKey>> {
  @override
  Set<LeadSessionKey> build() => const {};

  void add(LeadSessionKey key) => state = {...state, key};

  void remove(LeadSessionKey key) => state = {...state}..remove(key);
}

/// Points the next message at [taskId]. A message carries either a task or a
/// session to hand over, so picking one drops the other.
void leadPointComposerAtTask(
  ProviderContainer container, {
  required String? entryId,
  required String leadSessionId,
  required String taskId,
}) {
  if (entryId != null) {
    container.read(leadAttachedSessionProvider(entryId).notifier).clear();
  }
  container
      .read(leadComposerTargetProvider(leadSessionId).notifier)
      .set(taskId);
}
