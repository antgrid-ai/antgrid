import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/agent_event.dart';
import 'capability_catalog.dart';
import 'demo_mode.dart';
import 'new_session_picker.dart';
import 'value_controller.dart';

/// A model/effort pick made on the New Session composer, tied to the catalog
/// it was picked from so switching machine or agent cannot carry an id into a
/// list that does not offer it.
typedef NewSessionModelDraft = ({
  String catalogKey,
  String? modelId,
  String? effortId,
});

final newSessionModelDraftProvider =
    NotifierProvider<
      ValueController<NewSessionModelDraft?>,
      NewSessionModelDraft?
    >(() => ValueController(null));

/// The capability-cache key for the composer's machine and agent, or null when
/// no model list can apply: no project, a custom command, or the demo — whose
/// tool and local target key into the same entry as the user's own sessions.
final newSessionCatalogKeyProvider = Provider.autoDispose<String?>((ref) {
  if (ref.watch(demoModeProvider)) return null;
  final tool = newSessionAgentToolKey(ref.watch(newSessionAgentProvider));
  if (tool == null) return null;
  final project = ref.watch(selectedTargetProjectProvider);
  if (project == null) return null;
  if (!project.isLocal && project.machineUuid == null) return null;
  final source = project.isLocal ? 'local' : 'machine:${project.machineUuid}';
  return capabilityCacheKey(source, tool);
});

/// The model and effort a chat session started from the composer would get,
/// shaped as capabilities so the session composer's own pickers render it.
///
/// Null until this machine has run a chat session of this agent: the list is
/// learned from one, and without it there is nothing to offer, so the session
/// starts on whatever the bridge would pick.
final newSessionModelCapabilitiesProvider =
    Provider.autoDispose<AgentCapabilities?>((ref) {
      final key = ref.watch(newSessionCatalogKeyProvider);
      if (key == null) return null;
      unawaited(
        ref.read(capabilityCatalogProvider.notifier).ensureHydrated(key),
      );
      final catalog = ref.watch(capabilityCatalogProvider)[key];
      if (catalog == null || catalog.models.isEmpty) return null;
      final draft = ref.watch(newSessionModelDraftProvider);
      final mine = draft?.catalogKey == key ? draft : null;
      AgentCapabilityModel? find(String? id) {
        for (final m in catalog.models) {
          if (m.id == id) return m;
        }
        return null;
      }

      final model = find(mine?.modelId) ?? find(catalog.lastModelId);
      final efforts = model?.efforts ?? const <String>[];
      final effort = [
        mine?.effortId,
        catalog.lastEffortId,
      ].where((e) => e != null && efforts.contains(e)).firstOrNull;
      return AgentCapabilities(
        sessionId: '',
        models: catalog.models,
        currentModelId: model?.id,
        currentEffortId: effort,
      );
    });

/// Records only the half being picked: the draft is what the user chose, and
/// only that is sent. An effort the new model does not offer is filtered when
/// the draft is read.
void setNewSessionModelPick(WidgetRef ref, String key, String value) {
  final catalogKey = ref.read(newSessionCatalogKeyProvider);
  if (catalogKey == null) return;
  final draft = ref.read(newSessionModelDraftProvider);
  final mine = draft?.catalogKey == catalogKey ? draft : null;
  ref.read(newSessionModelDraftProvider.notifier).set(switch (key) {
    'model' => (
      catalogKey: catalogKey,
      modelId: value,
      effortId: mine?.effortId,
    ),
    'effort' => (
      catalogKey: catalogKey,
      modelId: mine?.modelId,
      effortId: value,
    ),
    _ => mine,
  });
}

/// The `agent:set-config` picks to send before the start, model first: the
/// bridge validates an effort against the model it holds at that moment.
///
/// Only what the user picked on this composer, and only while the pickers still
/// show it. Anything untouched is left to the bridge, which carries the
/// project's last chat setup into a new session and otherwise lets the agent
/// choose; sending the remembered pick would pin every session to it.
List<(String, String)> newSessionModelPicks(
  AgentCapabilities? caps,
  NewSessionModelDraft? draft,
  String? catalogKey,
) {
  if (caps == null || draft == null || draft.catalogKey != catalogKey) {
    return const [];
  }
  final model = draft.modelId;
  final effort = draft.effortId;
  return [
    if (model != null && model == caps.currentModelId) ('model', model),
    if (effort != null && effort == caps.currentEffortId) ('effort', effort),
  ];
}
