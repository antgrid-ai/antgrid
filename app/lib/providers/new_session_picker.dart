import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../connection/supervisor_state.dart';
import '../demo/demo_identity.dart';
import '../demo/fixtures/demo_workspace_fixtures.dart';
import '../models/ab_project.dart';
import '../models/agent_descriptor.dart';
import '../models/branch_remote_status.dart';
import '../models/git_branch.dart';
import '../models/session_entry.dart';
import '../models/session_target.dart';
import '../navigation/nav_controller.dart';
import '../navigation/nav_location.dart';
import '../services/control_plane_client.dart';
import '../project/project_session_registry.dart';
import '../services/account_agents_api.dart';
import '../storage/recent_agents_store.dart';
import '../util/device_id.dart';
import '../utils/platform_utils.dart';
import '../launcher/host_control_client.dart';
import '../widgets/new_session/picker_sources.dart';
import 'account_agents.dart';
import 'agent_catalog.dart';
import 'agent_transport.dart';
import 'control_plane.dart';
import 'demo_mode.dart';
import 'device_provisioning.dart';
import 'host_status.dart' show hostUpGenerationProvider;
import 'machine_directory.dart' show machineDirectoryProvider, scopeCandidates;
import 'projects.dart';
import 'recent_agents.dart';
import 'new_session_attachments.dart';
import 'new_session_model_pick.dart';
import 'sessions.dart';
import 'supervisor_status.dart';
import 'ui_attention_providers.dart';
import 'value_controller.dart';

/// [newSessionStartInFlightProvider] is derived from the start-progress model
/// and lives beside it, but its readers have always imported it from here.
export 'new_session_start.dart' show newSessionStartInFlightProvider;

/// Bare device uuid of a `machine:<uuid>` source id; null for 'local' or the
/// 'machine:none' placeholder. Single source of truth for the source-id prefix
/// minted by [buildPickerSources] (`machine:$uuid` / `machine:none`).
String? machineUuidFromSourceId(String sourceId) {
  const prefix = 'machine:';
  if (!sourceId.startsWith(prefix)) return null;
  final uuid = sourceId.substring(prefix.length);
  return (uuid.isEmpty || uuid == 'none') ? null : uuid;
}

/// Pure grouping function for the New Session rail picker.
///
/// Produces a "Local" source first, then one source per remote MACHINE keyed by
/// bare deviceUuid (`id` == `machine:<uuid>`, `machineUuid` == that uuid). Remote
/// sources carry NO project rows — those arrive asynchronously over the control
/// plane and are expanded in the widget via `controlPlaneStateProvider(uuid)`.
/// Both previously-paired [recents] and account [inventory] agents contribute a
/// machine, so an OFFLINE (recents-only) agent still appears. A machine whose
/// bare deviceUuid already hosts a local project is shown only under "Local" and
/// is NOT duplicated as a remote source (mirrors `mergeDrawerEntries`). A
/// machine's display label resolves to, in order:
///   1. inventory [InventoryAgent.machineName] (trimmed, non-empty), else
///   2. the recents' [RecentAgent.hostMachineName] for that deviceUuid, else
///   3. the literal `'Remote'` bucket.
/// Colliding labels (e.g. two unnamed machines) get a short-uuid suffix so each
/// tab stays distinct. Machine sources are sorted by label; "Local" stays first.
List<PickerSource> buildPickerSources({
  required List<AbProject> localProjects,
  required List<RecentAgent> recents,
  required List<InventoryAgent> inventory,
  String? localDeviceUuid,
  bool includeLocal = true,
}) {
  // Mobile only allows remote agents — skip building the "Local" source there
  // so the rail and detail pane never surface local-folder affordances.
  final local = includeLocal
      ? PickerSource(
          id: 'local',
          label: 'Local',
          isLocal: true,
          projects: localProjects
              .map(
                (p) => PickerProject(
                  id: p.projectId,
                  name: p.displayName,
                  detail: p.folder,
                  isLocal: true,
                  lastActiveAt: p.lastOpenedAt,
                ),
              )
              .toList(),
        )
      : null;

  // An agent whose bare deviceUuid is already a local project's hostDeviceUuid
  // — or is THIS device's own host identity ([localDeviceUuid]) — belongs to
  // "Local", not a remote machine row (mirrors mergeDrawerEntries in
  // drawer_entries.dart). Seeding the device's own uuid keeps it from listing
  // itself as a phantom remote machine when no local project is open: the
  // locally-spawned agent registers in the account inventory under this uuid.
  final localHostUuids = <String>{
    ?localDeviceUuid,
    for (final p in localProjects)
      if (p.hostDeviceUuid != null) p.hostDeviceUuid!,
  };

  // Best machine label per bare deviceUuid: inventory machineName wins, else
  // recents hostMachineName. Missing → 'Remote' bucket at emit time.
  String? clean(String? s) =>
      (s != null && s.trim().isNotEmpty) ? s.trim() : null;
  final machineByUuid = <String, String>{};
  for (final r in recents) {
    final m = clean(r.hostMachineName);
    if (m != null) machineByUuid[baseDeviceUuid(r.agentDeviceId)] = m;
  }
  for (final a in inventory) {
    final m = clean(a.machineName);
    if (m != null) machineByUuid[a.deviceUuid] = m; // inventory wins
  }

  // One source per remote MACHINE (bare deviceUuid). Recents first so an OFFLINE
  // agent still appears; inventory fills in the rest. Rows are NOT built here —
  // the widget expands each machine via controlPlaneStateProvider(uuid).
  final remoteUuids = <String>[]; // insertion-ordered, deduped
  final emitted = <String>{};
  void consider(String uuid) {
    if (localHostUuids.contains(uuid) || !emitted.add(uuid)) return;
    remoteUuids.add(uuid);
  }

  for (final r in recents) {
    consider(baseDeviceUuid(r.agentDeviceId));
  }
  for (final a in inventory) {
    consider(a.deviceUuid);
  }

  // Resolve a display label per uuid; disambiguate collisions (e.g. two unnamed
  // machines both 'Remote') with a short-uuid suffix so each tab is distinct.
  final rawLabel = {
    for (final u in remoteUuids) u: (machineByUuid[u] ?? 'Remote'),
  };
  final labelCounts = <String, int>{};
  for (final l in rawLabel.values) {
    labelCounts[l] = (labelCounts[l] ?? 0) + 1;
  }
  String labelFor(String uuid) {
    final l = rawLabel[uuid]!;
    return (labelCounts[l]! > 1)
        ? '$l · ${uuid.substring(0, uuid.length.clamp(0, 6))}'
        : l;
  }

  final machineSources =
      remoteUuids
          .map(
            (uuid) => PickerSource(
              id: 'machine:$uuid',
              label: labelFor(uuid),
              isLocal: false,
              projects: const <PickerProject>[],
              machineUuid: uuid,
            ),
          )
          .toList()
        ..sort((x, y) => x.label.compareTo(y.label));

  final all = [?local, ...machineSources];
  // Guarantee at least one source so the picker view never needs a synthetic
  // fallback. Only reachable on mobile (includeLocal: false) before any machine
  // is paired — desktop always has the Local source.
  if (all.isEmpty) {
    return const [
      PickerSource(
        id: 'machine:none',
        label: 'Remote',
        isLocal: false,
        projects: <PickerProject>[],
        machineUuid: null,
      ),
    ];
  }
  return all;
}

/// Maps a machine's advertised projects into compound-keyed picker rows.
/// Pure: the widget feeds it the live `controlPlaneState(uuid).projects`. The
/// row id is `RemoteProject(machineUuid, projectId).registrationId`, so picker
/// selection produces a typed RemoteProject (not the legacy bare-uuid shim).
List<PickerProject> buildRemoteProjectRows(
  String machineUuid,
  List<AdvertisedProject> advertised,
) {
  return advertised
      .map(
        (ap) => PickerProject(
          id: RemoteProject(
            machineUuid: machineUuid,
            projectId: ap.projectId,
          ).registrationId,
          name: (ap.label != null && ap.label!.isNotEmpty)
              ? ap.label!
              : ap.projectId,
          detail: ap.path ?? '',
          isLocal: false,
          machineUuid: machineUuid,
          projectId: ap.projectId,
          running: ap.running,
          lastActiveAt: ap.lastActiveAt != null
              ? DateTime.tryParse(ap.lastActiveAt!)
              : null,
        ),
      )
      .toList(growable: false);
}

/// Rail sources for the New Session canvas, fed from the same three sources the
/// dashboard merges (local projects, recent agents, account inventory).
final pickerSourcesProvider = Provider<List<PickerSource>>((ref) {
  // Demo: one Local source holding the sample project, and none of the real
  // sources watched — `accountAgentsProvider` reads the keychain and fetches
  // /account/agents. `includeLocal` is deliberately overridden: mobile hides
  // the Local rail because it has no folders to open, but the sample project is
  // the only thing the demo has to pick.
  if (ref.watch(demoModeProvider)) {
    return buildPickerSources(
      localProjects: [demoProject()],
      recents: const [],
      inventory: const [],
    );
  }

  final locals = ref.watch(projectsProvider);
  final recents = ref.watch(recentAgentsProvider);
  final inventory =
      ref.watch(accountAgentsProvider).value ?? const <InventoryAgent>[];
  final localUuid = ref.watch(localDeviceUuidProvider).value;
  return buildPickerSources(
    localProjects: locals,
    recents: recents,
    inventory: inventory,
    localDeviceUuid: localUuid,
    includeLocal: !isMobilePlatform,
  );
});

/// Ids of every selectable LOCAL project. Since the Task 3 restructure remote
/// sources carry no project rows, so this yields local project ids only (the
/// footer uses it on the `target.isLocal` branch). Memoized so the action bar's
/// stale-target check doesn't reallocate a Set on every keystroke.
final pickerProjectIdsProvider = Provider<Set<String>>((ref) {
  final sources = ref.watch(pickerSourcesProvider);
  return sources.expand((s) => s.projects).map((p) => p.id).toSet();
});

/// Bare deviceUuids of every remote MACHINE source. The footer's Start guard
/// validates a remote target down to its machine still being listed (the
/// project row's own presence is the finer gate, enforced when it renders /
/// start-on-open runs) — pure sources no longer carry remote project ids.
final pickerMachineUuidsProvider = Provider<Set<String>>((ref) {
  final sources = ref.watch(pickerSourcesProvider);
  return sources
      .where((s) => !s.isLocal && s.machineUuid != null)
      .map((s) => s.machineUuid!)
      .toSet();
});

/// Currently-selected rail source id (`'local'` or `'machine:<deviceUuid>'`).
final selectedSourceIdProvider =
    NotifierProvider<ValueController<String>, String>(
      () => ValueController('local'),
    );

/// The source the picker is actually rendering: the selected source when it is
/// still present, otherwise the first one a session could start on, otherwise
/// the first available source.
///
/// The fallback is what a phone opens on, having no Local source for the
/// default selection to name. Sources sort by label, so the first of them is
/// as likely as not a machine that is off, which only fails at Start.
final visiblePickerSourceProvider = Provider<PickerSource?>((ref) {
  final sources = ref.watch(pickerSourcesProvider);
  if (sources.isEmpty) return null;
  final selectedId = ref.watch(selectedSourceIdProvider);
  for (final s in sources) {
    if (s.id == selectedId) return s;
  }
  final usable = {
    for (final m in scopeCandidates(ref.watch(machineDirectoryProvider))) m.id,
  };
  return sources.firstWhere(
    (s) => s.isLocal || usable.contains(s.machineUuid),
    orElse: () => sources.first,
  );
});

/// Currently-selected target project within the active source.
final selectedTargetProjectProvider =
    NotifierProvider<ValueController<PickerProject?>, PickerProject?>(
      () => ValueController(null),
    );

final _draftProjectsBySourceProvider =
    NotifierProvider<
      ValueController<Map<String, PickerProject>>,
      Map<String, PickerProject>
    >(() => ValueController({}));

void selectNewSessionSource(ProviderContainer container, PickerSource source) {
  final target = container.read(selectedTargetProjectProvider);
  final drafts = {...container.read(_draftProjectsBySourceProvider)};
  if (target != null) {
    final previousSource = target.isLocal
        ? 'local'
        : 'machine:${target.machineUuid}';
    drafts[previousSource] = target;
  }
  container.read(_draftProjectsBySourceProvider.notifier).set(drafts);
  container.read(selectedSourceIdProvider.notifier).set(source.id);
  container.read(selectedTargetProjectProvider.notifier).set(drafts[source.id]);
}

/// Whether picker project [p] is the currently-focused project [focusId].
/// Local projects key by `projectId` (== focus id). Remote projects key by the
/// compound `<deviceUuid>.<projectId>` registration id, which equals the focus
/// id of an open remote project directly.
bool pickerMatchesFocus(PickerProject p, String? focusId) {
  if (focusId == null) return false;
  return p.id == focusId;
}

/// Tools installed on the selected target's MACHINE, as registry key -> display
/// label, driving the agent dropdown. Iteration order is the bridge's advert
/// order (registry declaration order) and is relied on by [firstInstalledAgent].
///
/// The label is null against a bridge predating the `label` field; callers fall
/// back to the persisted [agentCatalogProvider]. Keys are carried verbatim, so
/// an agent this app has never heard of still appears and is still named.
///
/// Control-plane sourced — no per-project data-plane session is opened to detect:
///   - remote target → the bare-deviceUuid control plane's `agent:tools`
///     ([controlPlaneStateProvider]);
///   - local target  → the loopback host's `tools:list` ([HostControlClient]).
///
/// Loading or null while the machine has not answered, an error when it could
/// not be asked; an empty map is its answer that nothing is installed.
///
/// The family's state passed through rather than awaited, which would carry
/// the previous target's map into a newly picked one's reload; and an error
/// rebuilt without the map Riverpod keeps beside it, which a machine that can
/// no longer be asked is not vouching for.
final newSessionDetectedToolsProvider =
    Provider<AsyncValue<Map<String, String?>?>>((ref) {
      final target = sessionTargetOf(ref.watch(selectedTargetProjectProvider));
      final AsyncValue<Map<String, String?>?> tools;
      if (target != null) {
        tools = !target.isLocal && !ref.watch(demoModeProvider)
            ? ref.watch(
                remoteDetectedToolsProvider(
                  baseDeviceUuid(target.registrationId),
                ),
              )
            : ref.watch(detectedToolsForProvider(target));
      } else {
        final source = ref.watch(visiblePickerSourceProvider);
        tools = source?.isLocal == true
            ? ref.watch(localDetectedToolsProvider)
            : source?.machineUuid != null
            ? ref.watch(remoteDetectedToolsProvider(source!.machineUuid!))
            : const AsyncData(null);
      }
      return tools.hasError
          ? AsyncError(tools.error!, tools.stackTrace!)
          : tools;
    });

/// The typed target a picker row addresses, or null for no row.
///
/// The bridge between the composer's own selection model and every provider
/// keyed by [SessionTarget] — which is what such a key has to be, since
/// [PickerProject] carries no value equality and so can never key a family.
SessionTarget? sessionTargetOf(PickerProject? project) {
  if (project == null) return null;
  if (project.isLocal) return LocalProject(project.id);
  return RemoteProject(
    machineUuid: project.machineUuid ?? baseDeviceUuid(project.id),
    projectId: project.projectId ?? baseProjectId(project.id),
  );
}

/// Machine-wide detection also serves onboarding before a project is opened.
final localToolsListProvider = FutureProvider<ToolsList>((ref) async {
  if (ref.watch(demoModeProvider)) {
    return const ToolsList(tools: [], agents: []);
  }
  ref.watch(hostUpGenerationProvider);
  final host = await ref.watch(hostControllerProvider).ensureHost();
  final client = HostControlClient(port: host.controlPort, token: host.token);
  try {
    return await client.toolsList();
  } finally {
    client.close();
  }
});

final localDetectedToolsProvider = FutureProvider<Map<String, String?>>((
  ref,
) async {
  if (ref.watch(demoModeProvider)) {
    return const <String, String?>{kDemoAgentTool: null};
  }
  final listed = await ref.watch(localToolsListProvider.future);
  return {for (final t in listed.tools) t.tool: t.label};
});

final remoteDetectedToolsProvider = Provider.autoDispose
    .family<AsyncValue<Map<String, String?>?>, String>((ref, machineUuid) {
      final plane = ref.watch(controlPlaneStateProvider(machineUuid));
      if (plane.hasError) return AsyncError(plane.error!, plane.stackTrace!);
      final state = plane.value;
      if (!plane.isLoading && state != null) {
        switch (state.toolsAdvert) {
          case AdvertStatus.received:
            return AsyncData({for (final t in state.tools) t.tool: t.label});
          case AdvertStatus.pending:
            return const AsyncLoading();
          case AdvertStatus.unknown || AdvertStatus.missing:
            break;
        }
      }

      final connection = ref.watch(supervisorStatusProvider(machineUuid));
      if (connection.hasError) {
        return AsyncError(connection.error!, connection.stackTrace!);
      }
      final status = connection.value;
      if (plane.isLoading &&
          (connection.isLoading || status is Climbing || status is Connected)) {
        return const AsyncLoading();
      }
      return AsyncError(
        StateError(
          status is Connected
              ? 'Coding agent advertisement unavailable'
              : 'Computer is not connected',
        ),
        StackTrace.current,
      );
    });

/// Tools installed on [target]'s MACHINE, keyed by the target rather than read
/// off the composer's current pick — [newSessionDetectedToolsProvider] above
/// holds what the map means and where each arm sources it.
///
/// Keyed, because a caller can ask about a machine the composer is not
/// pointing at: driving the composer's own selection to answer that would
/// silently change what the composer creates next.
final detectedToolsForProvider =
    FutureProvider.family<Map<String, String?>?, SessionTarget?>((
      ref,
      target,
    ) async {
      if (target == null) return null;

      // Before the local arm, same as [newSessionBranchCatalogProvider]: that arm
      // spawns the real bridge host, and the demo's own agent is canned.
      if (ref.watch(demoModeProvider)) {
        return const <String, String?>{kDemoAgentTool: null};
      }

      if (target.isLocal) {
        return ref.watch(localDetectedToolsProvider.future);
      }

      // Tools are per-MACHINE, so key the control-plane state by the bare
      // deviceUuid rather than by the compound registration id.
      final machineUuid = baseDeviceUuid(target.registrationId);
      final plane = ref.watch(controlPlaneStateProvider(machineUuid));
      // Ahead of the value: Riverpod keeps the last advert beside an error, and
      // an unreachable machine's old list is not what it has installed now.
      if (plane.hasError) {
        Error.throwWithStackTrace(plane.error!, plane.stackTrace!);
      }
      // Handoff owns a bounded wait for the first advert; onboarding instead
      // uses remoteDetectedToolsProvider so a missing advert offers Retry.
      final state = plane.value;
      if (plane.isLoading ||
          state == null ||
          state.toolsAdvert != AdvertStatus.received) {
        return null;
      }
      return {for (final t in state.tools) t.tool: t.label};
    });

/// [sourceTool] labelled for the fork dialog to show before [handoffTargetsFor]
/// answers.
({String tool, String label}) handoffSourceFor(
  ProviderContainer ref,
  String sourceTool,
) => (
  tool: sourceTool,
  label: newSessionAgentLabel(
    KnownAgent(sourceTool),
    null,
    ref.read(agentCatalogProvider),
  ),
);

/// The agents a session on [target]'s machine can be continued in, labelled for
/// the fork dialog: every tool installed there, plus [sourceTool] itself so the
/// same-agent choice survives the source agent having been uninstalled.
///
/// Throws [TimeoutException] when the machine does not answer within [timeout],
/// so the open dialog can say it could not list them instead of checking
/// forever on a machine that may be offline, and rethrows the lookup's own
/// failure when the machine could not be asked. Takes a [ProviderContainer]
/// because the caller is an activation handler that must not hold a `WidgetRef`
/// across the await.
Future<List<({String tool, String label})>> handoffTargetsFor(
  ProviderContainer ref,
  SessionTarget target, {
  required String sourceTool,
  Duration timeout = const Duration(seconds: 8),
}) async {
  final detected = await _detectedOnceAnswered(ref, target, timeout);
  final catalog = ref.read(agentCatalogProvider);
  String labelOf(String key) =>
      newSessionAgentLabel(KnownAgent(key), detected, catalog);
  return [
    for (final key in detected.keys) (tool: key, label: labelOf(key)),
    if (!detected.containsKey(sourceTool))
      (tool: sourceTool, label: labelOf(sourceTool)),
  ];
}

/// [target]'s tools once its machine has answered. [detectedToolsForProvider]
/// reports "not heard yet" as null rather than waiting: right for a picker that
/// rebuilds, wrong for a one-shot read, which would take it as final.
Future<Map<String, String?>> _detectedOnceAnswered(
  ProviderContainer ref,
  SessionTarget target,
  Duration timeout,
) {
  final answered = Completer<Map<String, String?>>();
  final sub = ref.listen(detectedToolsForProvider(target), (_, next) {
    if (answered.isCompleted) return;
    // No retry follows an error here, so waiting would only run the clock out.
    // A rebuild under way still carries the previous error and is not one.
    if (next.hasError && !next.isLoading) {
      answered.completeError(next.error!, next.stackTrace);
    } else if (next.value case final tools?) {
      answered.complete(tools);
    }
  }, fireImmediately: true);
  return answered.future.timeout(timeout).whenComplete(sub.close);
}

/// Wire-advertised chat-capable tool keys for the selected target's MACHINE, or
/// `null` when the bridge hasn't told us (older bridge pre-dating the
/// `chatCapable` field, or no data yet — offline target / loading / error).
///
/// Mirrors the local-vs-remote sourcing of [newSessionDetectedToolsProvider]:
///   - local target  → the loopback host's `tools:list` ([HostControlClient]);
///   - remote target → the bare-deviceUuid control plane's `agent:tools`
///     ([controlPlaneStateProvider]).
///
/// A bridge that predates `chatCapable` sends every entry with the field
/// absent, which surfaces here as `null` (not an empty set) — [null] and
/// "advertised, capable of nothing" must stay distinguishable so callers know
/// to fall back to the persisted catalog rather than disabling Chat for every
/// agent.
/// `autoDispose` is load-bearing, not an optimization: a plain provider would
/// outlive the composer, staying subscribed to [controlPlaneStateProvider]
/// (which re-emits a non-`==` state on every control-plane push, so this stays
/// perpetually dirty). On the composer's next mount, `ref.listen` of this
/// provider flushes it mid-build and synchronously notifies its still-live
/// dependent [newSessionSupportsChatProvider], whose refresh is scheduled via
/// `setState` on the enclosing ProviderScope — illegal during build. Disposing
/// with the composer means each mount starts fresh, with no stale dependent to
/// notify. Keep this and [newSessionSupportsChatProvider] both autoDispose.
final newSessionChatCapableToolsProvider =
    FutureProvider.autoDispose<Set<String>?>(
      (ref) => ref.watch(
        chatCapableToolsForProvider(
          sessionTargetOf(ref.watch(selectedTargetProjectProvider)),
        ).future,
      ),
    );

/// Chat-capable tool keys on [target]'s MACHINE — the keyed form of
/// [newSessionChatCapableToolsProvider], whose doc holds both what a null means
/// and why `autoDispose` is load-bearing here as well.
final chatCapableToolsForProvider = FutureProvider.autoDispose
    .family<Set<String>?, SessionTarget?>((ref, target) async {
      if (target == null) return null;

      // Same host-spawn hazard as [detectedToolsForProvider] above.
      if (ref.watch(demoModeProvider)) {
        return const <String>{kDemoAgentTool};
      }

      if (target.isLocal) {
        try {
          final host = await ref.watch(hostControllerProvider).ensureHost();
          final client = HostControlClient(
            port: host.controlPort,
            token: host.token,
          );
          try {
            final listed = await client.toolsList();
            return chatCapableSetOrNull(
              listed.tools.map((t) => (t.tool, t.chatCapable)),
            );
          } finally {
            client.close();
          }
        } catch (_) {
          return null;
        }
      }

      final machineUuid = baseDeviceUuid(target.registrationId);
      final state = ref.watch(controlPlaneStateProvider(machineUuid)).value;
      if (state == null) return null;
      return chatCapableSetOrNull(
        state.tools.map((t) => (t.tool, t.chatCapable)),
      );
    });

/// Reduce (tool, chatCapable?) pairs to the set of chat-capable tool keys, or
/// `null` when every entry's `chatCapable` was absent (no wire signal at all —
/// an older bridge, or an empty advert).
Set<String>? chatCapableSetOrNull(Iterable<(String, bool?)> entries) {
  final list = entries.toList(growable: false);
  if (list.isEmpty || list.every((e) => e.$2 == null)) return null;
  return {
    for (final e in list)
      if (e.$2 == true) e.$1,
  };
}

// -- Ephemeral New Session form state --
//
// These hold the visible session-config selections (agent, custom command, CLI
// args, name). They survive navigation away from the canvas so a draft can be
// resumed, and reset only after a session starts successfully.

/// The agent chosen for the new session: either a bridge registry key, or
/// `custom`, which reveals a free-form command field
/// ([newSessionCustomCmdProvider]).
///
/// Deliberately not an enum. The set of agents lives in the bridge registry, and
/// an app-side enum could only ever be a stale copy of it: every key the enum
/// did not list collapsed onto Claude Code, so a newly-shipped agent was both
/// absent from the picker and mislabelled wherever a session already ran it.
/// Carrying the key itself makes the bridge authoritative — the same reason
/// [agentSupportsChatResolved] reads the wire and the bridge-fed catalog rather
/// than a table shipped here.
sealed class NewSessionAgent {
  const NewSessionAgent();
}

/// An agent identified by its bridge registry key (`claude-code`, `kilo`, ...).
final class KnownAgent extends NewSessionAgent {
  final String toolKey;
  const KnownAgent(this.toolKey);

  // Value equality is load-bearing: these flow through Riverpod state and
  // `options.contains(selected)`, both of which compare by `==`.
  @override
  bool operator ==(Object other) =>
      other is KnownAgent && other.toolKey == toolKey;

  @override
  int get hashCode => toolKey.hashCode;
}

/// The free-form-command flavor.
final class CustomAgent extends NewSessionAgent {
  const CustomAgent();

  @override
  bool operator ==(Object other) => other is CustomAgent;

  @override
  int get hashCode => (CustomAgent).hashCode;
}

/// Pre-detection seed only. Superseded by [firstInstalledAgent] as soon as a
/// target's tool list arrives; never used to interpret an agent the bridge
/// named.
///
/// Deliberately app-owned rather than sourced from the wire: it is the value of
/// a form field BEFORE a target is chosen, so there is no bridge to ask, and it
/// is a product choice ("we open on Claude Code") rather than a fact about any
/// machine.
const NewSessionAgent kDefaultSessionAgent = KnownAgent('claude-code');

/// Registry key for a known agent, or null for `custom`.
String? newSessionAgentToolKey(NewSessionAgent a) => switch (a) {
  KnownAgent(:final toolKey) => toolKey,
  CustomAgent() => null,
};

/// Inverse of [newSessionAgentToolKey]. Any non-empty key is taken at face
/// value — an unrecognised one is a newer bridge's agent, not an error, and
/// must not be folded onto some default.
NewSessionAgent newSessionAgentFromToolKey(String? key) =>
    (key == null || key.isEmpty) ? kDefaultSessionAgent : KnownAgent(key);

/// Pretty label for [a], preferring the target machine's [wireLabels] and then
/// the persisted [catalog].
///
/// Falls back to the raw registry key: showing `kilo` is honest, whereas the
/// old app-side enum showed such an agent as "Claude Code".
String newSessionAgentLabel(
  NewSessionAgent a, [
  Map<String, String?>? wireLabels,
  Map<String, AgentDescriptor>? catalog,
]) => switch (a) {
  CustomAgent() => 'Custom',
  KnownAgent(:final toolKey) =>
    wireLabels?[toolKey] ?? catalog?[toolKey]?.label ?? toolKey,
};

/// Display label for a cached session's agent (registry tool key or custom cmd).
///
/// Takes the merged [catalog], never a target-scoped tool list: a cached row
/// belongs to its own origin machine, and [newSessionDetectedToolsProvider] is
/// scoped to whatever target the New Session picker currently points at, so
/// passing that in would name a row from an unrelated machine's tool list. The
/// catalog is safe here precisely because it is machine-independent — a
/// projection of the bridge's static registry, not a probe of one box.
String sessionAgentDisplayLabel(
  SessionEntry session,
  Map<String, AgentDescriptor> catalog,
) {
  final tool = session.tool;
  if (tool != null && tool.isNotEmpty) {
    return newSessionAgentLabel(KnownAgent(tool), null, catalog);
  }
  final command = session.command?.trim();
  if (command != null && command.isNotEmpty) return command;
  return newSessionAgentLabel(kDefaultSessionAgent, null, catalog);
}

/// The agent the form should default to once detection reveals what is
/// installed. Keeps [current] when it is `custom` or already installed;
/// otherwise snaps to the first installed known agent so the default is
/// actually runnable (or keeps [current] if nothing is detected installed).
NewSessionAgent firstInstalledAgent(
  Map<String, String?> detected,
  NewSessionAgent current,
) {
  if (current is CustomAgent) return current;
  final key = newSessionAgentToolKey(current);
  if (key != null && detected.containsKey(key)) return current;
  // Key order is the bridge's advert order (registry declaration order), so the
  // "first installed" preference is the bridge's to define rather than a copy
  // of it held here.
  if (detected.isEmpty) return current;
  return KnownAgent(detected.keys.first);
}

/// Selected agent flavor. Defaults to Claude Code.
final newSessionAgentProvider =
    NotifierProvider<ValueController<NewSessionAgent>, NewSessionAgent>(
      () => ValueController(kDefaultSessionAgent),
    );

/// Free-form launch command, used when [newSessionAgentProvider] is `custom`.
final newSessionCustomCmdProvider =
    NotifierProvider<ValueController<String>, String>(
      () => ValueController(''),
    );

/// Optional CLI arguments appended to the agent launch command.
final newSessionCliArgsProvider =
    NotifierProvider<ValueController<String>, String>(
      () => ValueController(''),
    );

/// Optional session name.
final newSessionNameProvider =
    NotifierProvider<ValueController<String>, String>(
      () => ValueController(''),
    );

/// Selected session mode for the new session (`'terminal'` | `'chat'`). Chat is
/// only valid for agents known to be chat-capable; the toggle forces
/// `'terminal'` for every other agent, including one nothing has described yet
/// (see [agentSupportsChatResolved]).
final newSessionModeProvider =
    NotifierProvider<ValueController<String>, String>(
      () => ValueController('terminal'),
    );

final newSessionApprovalPolicyProvider =
    NotifierProvider<ValueController<String>, String>(
      () => ValueController('default'),
    );

final newSessionBypassSupportProvider = Provider.autoDispose<AgentDescriptor?>((
  ref,
) {
  final key = newSessionAgentToolKey(ref.watch(newSessionAgentProvider));
  if (key == null) return null;
  final descriptor = ref.watch(agentCatalogProvider)[key];
  if (descriptor == null) return null;
  final policies = ref.watch(newSessionModeProvider) == 'chat'
      ? descriptor.chatApprovalPolicies
      : descriptor.terminalApprovalPolicies;
  return policies.contains('bypass') ? descriptor : null;
});

/// Resolve whether [a] supports Chat mode, most specific source first:
///
/// 1. [wireChatCapable] — the TARGET machine's own advert. It alone knows what
///    is installed there, so it wins whenever the bridge spoke;
/// 2. [descriptor] — the merged [agentCatalogProvider] entry, i.e. what some
///    bridge said this agent IS. Machine-independent, so it answers for a
///    target whose bridge predates `chatCapable`;
/// 3. `null` — nobody has said yet. Callers must render Chat disabled WITH A
///    REASON: guessing `false` hides a working feature, and guessing `true`
///    offers a session the bridge will refuse.
///
/// A custom launch command is `false`, not unknown: it has no registry entry,
/// so there is nothing that could carry a driver.
bool? agentSupportsChatResolved(
  NewSessionAgent a, {
  required Set<String>? wireChatCapable,
  required AgentDescriptor? descriptor,
}) {
  final key = newSessionAgentToolKey(a);
  if (key == null) return false;
  if (wireChatCapable != null) return wireChatCapable.contains(key);
  return descriptor?.chatCapable;
}

/// Whether the selected agent supports Chat mode right now, or null when
/// neither the target nor the catalog has said (see [agentSupportsChatResolved]).
///
/// Derived so the composer can watch a stable value instead of
/// [newSessionChatCapableToolsProvider] directly: that FutureProvider allocates
/// a fresh `Set` and re-emits on EVERY control-plane push (heartbeat), which
/// would rebuild the whole composer subtree while idle. A `Provider` notifies
/// only when the resolved value actually flips.
/// autoDispose so it never outlives the composer as a stale, still-subscribed
/// dependent of [newSessionChatCapableToolsProvider] — see that provider's note.
final newSessionSupportsChatProvider = Provider.autoDispose<bool?>((ref) {
  final agent = ref.watch(newSessionAgentProvider);
  final wire = ref.watch(newSessionChatCapableToolsProvider).value;
  final key = newSessionAgentToolKey(agent);
  return agentSupportsChatResolved(
    agent,
    wireChatCapable: wire,
    descriptor: key == null ? null : ref.watch(agentCatalogProvider)[key],
  );
});

/// True once the user manually changed the agent dropdown during this New
/// Session visit. Suppresses target-driven re-defaulting so a manual pick is
/// never clobbered. Reset by [resetNewSessionForm].
final newSessionAgentTouchedProvider =
    NotifierProvider<ValueController<bool>, bool>(() => ValueController(false));

/// The composer's prompt text. Non-empty text becomes the session's first
/// message (chat) or launch argv (terminal) via `session:start.initialPrompt`.
final newSessionPromptProvider =
    NotifierProvider<ValueController<String>, String>(
      () => ValueController(''),
    );

/// Whether the picked target is still valid to start against: a local target's
/// project must still exist; a remote target's machine must still be listed
/// (the project row's own presence is the finer gate, enforced when it
/// renders / start-on-open runs). Relocated from the old form footer.
final newSessionHasValidTargetProvider = Provider<bool>((ref) {
  final target = ref.watch(selectedTargetProjectProvider);
  if (target == null) return false;
  if (target.isLocal) {
    return ref.watch(pickerProjectIdsProvider).contains(target.id);
  }
  return target.machineUuid != null &&
      ref.watch(pickerMachineUuidsProvider).contains(target.machineUuid);
});

/// How long a local read that failed before the host's first start of this
/// launch keeps reading as loading.
const Duration kHostWarmupGrace = Duration(seconds: 20);

/// Completes after [kHostWarmupGrace], or never once [ref] is disposed — a
/// rebuild has replaced the run waiting on it, and a timer left behind would
/// outlive the provider.
Future<void> _hostWarmupGrace(Ref ref) {
  final done = Completer<void>();
  final timer = Timer(kHostWarmupGrace, done.complete);
  ref.onDispose(timer.cancel);
  return done.future;
}

final newSessionBranchCatalogProvider =
    FutureProvider.autoDispose<GitBranchCatalog?>((ref) async {
      final target = ref.watch(selectedTargetProjectProvider);
      if (target == null) return null;

      // Before the local branch: `ensureHost()` SPAWNS the real bridge host, and
      // the sample project is presented under a banner saying nothing is
      // connected. Its branches are canned like the rest of it.
      if (ref.watch(demoModeProvider)) {
        return const GitBranchCatalog(
          isRepository: true,
          current: kDemoBranch,
          branches: kDemoBranches,
          // Stated, not defaulted. `worktreeSessionsSupported` is what
          // `newSessionIsolationReadyProvider` reads, and the isolated chip's
          // disabled tooltip is a claim about the user's OWN machine — "check
          // that its Antgrid is up to date" — which the demo is in no position
          // to make about a bridge it never spoke to.
          worktreeSessionsSupported: true,
        );
      }

      if (target.isLocal) {
        // A pick at launch can beat the host's first start. Watched so that
        // start re-runs the read; null until then.
        final hostUp = ref.watch(hostUpGenerationProvider);
        try {
          final host = await ref.watch(hostControllerProvider).ensureHost();
          final client = HostControlClient(
            port: host.controlPort,
            token: host.token,
          );
          try {
            return await client.gitBranches(
              projectId: target.id,
              projectPath: target.detail,
            );
          } finally {
            client.close();
          }
        } catch (error, stack) {
          if (hostUp != null) rethrow;
          // Still loading, not unavailable: the host is starting, and its
          // first `up` replaces this run. Bounded, so a host that never
          // comes up still says so.
          await _hostWarmupGrace(ref);
          Error.throwWithStackTrace(error, stack);
        }
      }

      final machineUuid = target.machineUuid ?? baseDeviceUuid(target.id);
      final client = await ref.watch(
        controlPlaneClientForProvider(machineUuid).future,
      );
      if (client == null) {
        throw StateError('Machine control plane unavailable');
      }
      return await client.gitBranches(projectId: target.projectId ?? target.id);
    });

/// The branch this session will actually use: the explicit pick when it is
/// still valid for the selected target, else the project's current branch.
/// Single source of truth for that fallback — the chip label and the
/// remote-state advisory must never disagree about which branch they describe.
final newSessionEffectiveBranchProvider = Provider.autoDispose<String?>((ref) {
  final target = ref.watch(selectedTargetProjectProvider);
  final catalog = ref.watch(newSessionBranchCatalogProvider).value;
  if (target == null || catalog == null || !catalog.isRepository) return null;
  final selection = ref.watch(newSessionBranchSelectionProvider);
  if (selection != null &&
      selection.targetId == target.id &&
      catalog.branches.contains(selection.branch)) {
    return selection.branch;
  }
  return catalog.current;
});

/// Advisory only: whether the branch this session starts from has fallen behind
/// the remote. NEVER gates Start — [startNewSession] does not read it, and the
/// composer hides it once a start is in flight, so a late answer cannot argue
/// with a session that already launched.
///
/// Unlike every other git call in the picker this one reaches the network
/// (~1.6s against GitHub, measured), because the cheap local answer —
/// `refs/remotes/*` — only moves on fetch and reports "in sync" against an
/// arbitrarily old snapshot. Hence the debounce (arrowing through the branch
/// list must not fire a request per row), the family key (one answer per
/// branch, so re-picking a branch reuses it while the composer is open), and
/// the failure contract: any error resolves to null and renders nothing rather
/// than surfacing as an error state.
///
/// Nothing here outlives its watcher — no keepAlive, and the debounce is a
/// cancellable Timer rather than a `Future.delayed`. A verdict is only ever
/// wanted by the composer that is on screen, and a pending timer that survives
/// the tree is a leak the widget tests fail on.
final newSessionBranchRemoteStatusProvider = FutureProvider.autoDispose
    .family<BranchRemoteStatus?, ({String targetId, String branch})>((
      ref,
      key,
    ) async {
      final target = ref.watch(selectedTargetProjectProvider);
      if (target == null || target.id != key.targetId) return null;
      // Before the debounce timer, not just before the request: the sample
      // project's branches are fixtures with no remote behind them, and the
      // local arm below would spawn the bridge host to ask about one.
      if (ref.watch(demoModeProvider)) return null;

      // Settles only after the user stops moving through branches. Disposal during
      // the wait — composer closed, start pressed, branch changed again — cancels
      // the timer and releases the gate, so the request never reaches the network
      // and no timer is left pending behind the tree.
      var cancelled = false;
      final gate = Completer<void>();
      final debounce = Timer(
        const Duration(milliseconds: 250),
        () => gate.isCompleted ? null : gate.complete(),
      );
      ref.onDispose(() {
        cancelled = true;
        debounce.cancel();
        if (!gate.isCompleted) gate.complete();
      });
      await gate.future;
      if (cancelled) return null;

      try {
        if (target.isLocal) {
          final host = await ref.watch(hostControllerProvider).ensureHost();
          final client = HostControlClient(
            port: host.controlPort,
            token: host.token,
          );
          try {
            return await client.gitRemoteState(
              projectId: target.id,
              projectPath: target.detail,
              branch: key.branch,
            );
          } finally {
            client.close();
          }
        }
        final machineUuid = target.machineUuid ?? baseDeviceUuid(target.id);
        final client = await ref.watch(
          controlPlaneClientForProvider(machineUuid).future,
        );
        if (client == null) return null;
        return await client.gitRemoteState(
          projectId: target.projectId ?? target.id,
          branch: key.branch,
        );
      } catch (_) {
        // Offline, credentials needed, bridge too old to know the verb — all of it
        // is "we cannot say", and an advisory that cannot say anything says nothing.
        return null;
      }
    });

final newSessionBranchSelectionProvider =
    NotifierProvider<
      ValueController<NewSessionBranchSelection?>,
      NewSessionBranchSelection?
    >(() => ValueController<NewSessionBranchSelection?>(null));

/// Ephemeral opt-in for a new managed worktree. It is intentionally not a
/// preference: the capability belongs to the selected host/project and the
/// choice must never leak to a later New Session visit or target.
final newSessionIsolatedProvider =
    NotifierProvider<ValueController<bool>, bool>(() => ValueController(false));

/// True only after the catalog for the current target explicitly advertises the
/// completed checkout-routing capability. An absent/old field is false.
final newSessionIsolationReadyProvider = Provider<bool>((ref) {
  final target = ref.watch(selectedTargetProjectProvider);
  final catalog = ref.watch(newSessionBranchCatalogProvider).value;
  return target != null &&
      catalog != null &&
      catalog.isRepository &&
      catalog.worktreeSessionsSupported;
});

/// Reset the New Session form + selection to defaults after a successful start.
///
/// Takes the container, not a `WidgetRef`: the session-activation callers reach
/// here after an await, by which point the row that started it may be gone.
void resetNewSessionForm(ProviderContainer ref) {
  ref.read(newSessionAgentProvider.notifier).set(kDefaultSessionAgent);
  ref.read(newSessionCustomCmdProvider.notifier).set('');
  ref.read(newSessionCliArgsProvider.notifier).set('');
  ref.read(newSessionNameProvider.notifier).set('');
  ref.read(newSessionModeProvider.notifier).set('terminal');
  ref.read(newSessionApprovalPolicyProvider.notifier).set('default');
  ref.read(selectedTargetProjectProvider.notifier).set(null);
  ref.read(_draftProjectsBySourceProvider.notifier).set({});
  ref.read(selectedSourceIdProvider.notifier).set('local');
  ref.read(newSessionAgentTouchedProvider.notifier).set(false);
  ref.read(newSessionPromptProvider.notifier).set('');
  ref.read(newSessionBranchSelectionProvider.notifier).set(null);
  ref.read(newSessionIsolatedProvider.notifier).set(false);
  ref.read(newSessionAttachmentsProvider.notifier).clear();
  ref.read(newSessionCopyProgressProvider.notifier).clear();
  ref.read(newSessionModelDraftProvider.notifier).set(null);
}

/// Leave the New Session page while preserving its draft, then record the
/// return to workspace. Callers are the genuine "exit New Session" sites
/// (Cancel / Esc / back).
void leaveNewSession(ProviderContainer ref) {
  // Record a history entry ONLY when we were actually on the New Session
  // surface. A session tap that dismisses the page records its own precise
  // session entry rather than calling this helper.
  final wasNewSession =
      ref.read(workbenchSurfaceProvider) == WorkbenchSurface.newSession;
  ref.read(workbenchSurfaceProvider.notifier).set(WorkbenchSurface.workspace);
  if (wasNewSession) {
    ref
        .read(navControllerProvider.notifier)
        .commit(
          NavLocation(
            target: ref.read(selectedTargetProvider),
            surface: WorkbenchSurface.workspace,
            sessionId: ref.read(activeSessionIdProvider),
          ),
        );
  }
}

/// Default the New Session form to [target]'s configured agent (from the
/// project's cached agent:hello), unless the user already overrode the dropdown
/// this visit. Maps `agentHello.tool` to the dropdown; if the project is
/// configured with a custom `command` (no tool), selects `custom` and seeds the
/// command field; otherwise defaults to claudeCode. The configured `flags` seed
/// the CLI-args field so keeping the default agent re-applies them (a per-session
/// tool/command launch does not inherit antgrid.yaml flags otherwise).
///
/// Best-effort: a missing/loading status (common for a remote target keyed by
/// bare deviceUuid) yields claudeCode with empty command/args. Never throws.
void seedNewSessionAgentForTarget(
  ProviderContainer ref,
  PickerProject? target,
) {
  if (ref.read(newSessionAgentTouchedProvider)) return;
  final hello = target == null
      ? null
      : ref.read(projectStatusProvider(target.id)).value?.agentHello;
  final tool = hello?.tool;
  final command = hello?.command;

  if (tool != null && tool.isNotEmpty) {
    ref
        .read(newSessionAgentProvider.notifier)
        .set(newSessionAgentFromToolKey(tool));
    ref.read(newSessionCustomCmdProvider.notifier).set('');
  } else if (command != null && command.isNotEmpty) {
    ref.read(newSessionAgentProvider.notifier).set(const CustomAgent());
    ref.read(newSessionCustomCmdProvider.notifier).set(command);
  } else {
    ref.read(newSessionAgentProvider.notifier).set(kDefaultSessionAgent);
    ref.read(newSessionCustomCmdProvider.notifier).set('');
  }
  ref
      .read(newSessionCliArgsProvider.notifier)
      .set((hello?.flags ?? const <String>[]).join(' '));
}

/// Default the New Session form to mirror an existing [session]'s launch config
/// (agent/command/args), unless the user already overrode the dropdown this
/// visit. Used when "New Session" is tapped from inside a workspace so the new
/// session inherits the one you were just looking at — `tool` maps to the
/// dropdown; a custom (toolless) `command` selects `custom` and seeds the command
/// field; `args` seeds the CLI-args field. Falls back to claudeCode when the
/// session carries neither a tool nor a command.
void seedNewSessionAgentFromSession(
  ProviderContainer ref,
  SessionEntry session,
) {
  if (ref.read(newSessionAgentTouchedProvider)) return;
  final tool = session.tool;
  final command = session.command;

  if (tool != null && tool.isNotEmpty) {
    ref
        .read(newSessionAgentProvider.notifier)
        .set(newSessionAgentFromToolKey(tool));
    ref.read(newSessionCustomCmdProvider.notifier).set('');
  } else if (command != null && command.isNotEmpty) {
    ref.read(newSessionAgentProvider.notifier).set(const CustomAgent());
    ref.read(newSessionCustomCmdProvider.notifier).set(command);
  } else {
    ref.read(newSessionAgentProvider.notifier).set(kDefaultSessionAgent);
    ref.read(newSessionCustomCmdProvider.notifier).set('');
  }
  ref.read(newSessionCliArgsProvider.notifier).set(session.args ?? '');
}

/// Enter the New Session page with a specific advertised remote [project]
/// (under machine [machineUuid]) preselected, so a `+` tapped on a project row
/// in the drawer lands the user on New Session already targeting THAT project —
/// they only pick the agent and hit Start. Mirrors the remote branch of
/// [enterNewSession] but sources the target from the drawer's advert instead of
/// the current focus (the tapped project need not be focused, or even warm).
void enterNewSessionForRemoteProject(
  ProviderContainer ref, {
  required String machineUuid,
  required AdvertisedProject project,
}) {
  ref.read(workbenchSurfaceProvider.notifier).set(WorkbenchSurface.newSession);

  final regId = RemoteProject(
    machineUuid: machineUuid,
    projectId: project.projectId,
  ).registrationId;
  final label = project.label;
  final target = PickerProject(
    id: regId,
    name: (label != null && label.isNotEmpty) ? label : project.projectId,
    detail: project.path ?? '',
    isLocal: false,
    machineUuid: machineUuid,
    projectId: project.projectId,
    running: project.running,
  );
  // This shortcut can change the target while the composer is unmounted, so
  // its target listener cannot clear state that belongs only to the old folder.
  if (ref.read(selectedTargetProjectProvider)?.id != target.id) {
    ref.read(newSessionBranchSelectionProvider.notifier).set(null);
    ref.read(newSessionIsolatedProvider.notifier).set(false);
  }
  ref.read(selectedSourceIdProvider.notifier).set('machine:$machineUuid');
  ref.read(selectedTargetProjectProvider.notifier).set(target);
  seedNewSessionAgentForTarget(ref, target);

  ref
      .read(navControllerProvider.notifier)
      .commit(
        NavLocation(
          target: ref.read(selectedTargetProvider),
          surface: WorkbenchSurface.newSession,
        ),
      );
}

/// Enter the New Session page, preselecting the currently-focused project when
/// one is active (e.g. "New Session" tapped from inside a workspace). Reverse-
/// looks up [selectedRegistrationIdProvider] in the live picker sources and, on a
/// match, seeds [selectedTargetProjectProvider] + [selectedSourceIdProvider] so
/// the user can hit Start immediately. No match (or no active project — the
/// first-launch landing) leaves the defaults ('local' source, no target).
///
/// Matching mirrors the id namespaces the picker uses: local targets key by
/// `projectId` (direct), remote targets key by the compound registration id
/// `<deviceUuid>.<projectId>` (matches the focus id directly).
///
/// [retarget] is for entry points that just ACTIVATED a specific project on the
/// user's behalf (a drawer row's `+`): there the focused project is the stated
/// intent and must win over a draft left pointing at the project they came
/// from, or Start creates the session in the wrong folder. Plain navigation
/// back to the canvas leaves it false so the draft keeps its own target.
void enterNewSession(ProviderContainer ref, {bool retarget = false}) {
  ref.read(workbenchSurfaceProvider.notifier).set(WorkbenchSurface.newSession);
  seedNewSessionDraftFromFocus(ref, retarget: retarget);
  ref
      .read(navControllerProvider.notifier)
      .commit(
        NavLocation(
          target: ref.read(selectedTargetProvider),
          surface: WorkbenchSurface.newSession,
        ),
      );
}

/// The draft half of [enterNewSession], without the surface write or the
/// history entry: a deep link to New session does both of those itself and
/// still owes the composer the project it names.
void seedNewSessionDraftFromFocus(
  ProviderContainer ref, {
  bool retarget = false,
}) {
  // A returned draft owns its target. Only seed from the workspace focus for a
  // genuinely blank form, otherwise moving between the canvas and a session
  // would silently replace the folder and branch the user had selected.
  final draftTarget = ref.read(selectedTargetProjectProvider);
  final focusId = ref.read(selectedRegistrationIdProvider);
  final hasDraftTarget =
      draftTarget != null &&
      (!retarget || pickerMatchesFocus(draftTarget, focusId));
  // Dropped BEFORE the seed attempt, not left for it to overwrite: a retarget
  // whose focus resolves to no picker row (a machine still connecting) would
  // otherwise leave the previous project selected. An empty picker is a prompt;
  // a stale one is a session started in the folder the user tapped away from.
  if (!hasDraftTarget && draftTarget != null) {
    ref.read(selectedTargetProjectProvider.notifier).set(null);
  }
  if (!hasDraftTarget && focusId != null) {
    final localMatch = ref
        .read(pickerSourcesProvider)
        .where((s) => s.isLocal)
        .expand((s) => s.projects)
        .where((p) => pickerMatchesFocus(p, focusId))
        .firstOrNull;
    if (localMatch != null) {
      ref.read(selectedSourceIdProvider.notifier).set('local');
      ref.read(selectedTargetProjectProvider.notifier).set(localMatch);
    } else {
      // Remote sources no longer carry rows, so synthesize the focused remote
      // target from its compound registration id (<deviceUuid>.<projectId>):
      // select the matching machine tab and prime the target so Start works
      // before the control-plane advertisement re-materializes the row.
      final base = baseDeviceUuid(focusId);
      final machine = ref
          .read(pickerSourcesProvider)
          .where((s) => s.machineUuid == base)
          .firstOrNull;
      if (machine != null && focusId.length > base.length + 1) {
        final projId = focusId.substring(base.length + 1);
        final cpState = ref.read(controlPlaneStateProvider(base)).value;
        final advertised = cpState?.projects
            .where((p) => p.projectId == projId)
            .firstOrNull;
        ref.read(selectedSourceIdProvider.notifier).set(machine.id);
        final label = advertised?.label;
        ref
            .read(selectedTargetProjectProvider.notifier)
            .set(
              PickerProject(
                id: focusId,
                name: (label != null && label.isNotEmpty) ? label : projId,
                detail: advertised?.path ?? '',
                isLocal: false,
                machineUuid: base,
                projectId: projId,
                running: advertised?.running ?? true,
              ),
            );
      }
    }
  }

  // Prefer the focused session's actual launch config (agent/command/args) so a
  // "New Session" tapped from inside a workspace inherits what you were just
  // looking at. The preselected target is, by construction, the focused project
  // (it's only set above when it matched the focus id), so the active session
  // belongs to it. With no active session, fall back to the project's configured
  // default (agent:hello).
  if (!hasDraftTarget) {
    final target = ref.read(selectedTargetProjectProvider);
    // Same rule as enterNewSessionForRemoteProject: this can replace the target
    // while the composer is unmounted, so its own target listener is not there
    // to clear the branch and isolation that belonged to the old folder.
    if (target?.id != draftTarget?.id) {
      ref.read(newSessionBranchSelectionProvider.notifier).set(null);
      ref.read(newSessionIsolatedProvider.notifier).set(false);
    }
    final active = ref.read(activeSessionProvider);
    if (target != null && active != null) {
      seedNewSessionAgentFromSession(ref, active);
    } else {
      seedNewSessionAgentForTarget(ref, target);
    }
  }
}
