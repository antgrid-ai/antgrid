import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../launcher/host_control_client.dart';
import '../models/ab_project.dart';
import '../models/session_target.dart';
import '../project/project_session.dart';
import '../project/project_session_registry.dart';
import '../services/pending_reply.dart' show NotConnectedException;
import '../storage/pending_forgets_store.dart';
import '../storage/project_store.dart';
import '../util/ab_log.dart';
import '../util/path_basename.dart';
import 'agent_transport.dart';
import 'control_plane.dart';
import 'entry_cleanup.dart';

/// Synchronous handle to the on-disk project store. The store is opened
/// eagerly in `main()` and injected via a Riverpod override; reading this
/// provider without that override throws.
final projectStoreProvider = Provider<ProjectStore>((_) {
  throw StateError('projectStoreProvider must be overridden in main()');
});

/// Synchronous handle to the pending-forgets tombstone. Opened alongside
/// [projectStoreProvider] in `main()` — see [PendingForgetsStore].
final pendingForgetsStoreProvider = Provider<PendingForgetsStore>((_) {
  throw StateError('pendingForgetsStoreProvider must be overridden in main()');
});

class ProjectsNotifier extends Notifier<List<AbProject>> {
  late final ProjectStore _store;
  late final PendingForgetsStore _pendingForgets;
  final Set<String> _removing = {};
  int _hostCatalogGeneration = 0;

  /// Ids [reconcileWithHost] has folded away (dropped as a duplicate, or
  /// retired by a rekey) plus any [backfillFromHost] itself has caught as an
  /// alias. The host catalog still names these forever — a forget is never
  /// sent for them — so without this memo the alias row would resurrect on
  /// the very next backfill tick and on every app restart.
  final Set<String> _foldedIds = {};

  /// Capture before fetching the host catalog; deletion invalidates older polls.
  int get hostCatalogGeneration => _hostCatalogGeneration;

  @override
  List<AbProject> build() {
    _store = ref.watch(projectStoreProvider);
    _pendingForgets = ref.watch(pendingForgetsStoreProvider);
    return _store.list();
  }

  Future<void> upsert(AbProject p) async {
    // `list()` is a full JSON decode that publishes a fresh List, which is
    // never `==` the old one — so every `projectsProvider` watcher rebuilds.
    // Skipped when the store refused the write (the sample project), whose
    // drawer row goes through here on every tap: it is the demo's primary
    // navigation gesture.
    if (!await _store.upsert(p)) return;
    state = _store.list();
  }

  /// Re-stamps every project recorded against [from] with [to].
  ///
  /// Called when this device's persisted host identity is replaced — see
  /// `ensureCurrentUserDeviceRecord`, the one place that happens. Only the
  /// local-open path ever writes `hostDeviceUuid`, so a row holding the
  /// outgoing uuid is a folder on THIS machine whose identity moved, never a
  /// project hosted elsewhere; left behind it fails `AbProject.isLocalFor` for
  /// good.
  Future<void> rehost({required String from, required String to}) async {
    if (from == to) return;
    var changed = false;
    for (final p in _store.list()) {
      if (p.hostDeviceUuid != from) continue;
      p.hostDeviceUuid = to;
      changed = await _store.upsert(p) || changed;
    }
    if (changed) state = _store.list();
  }

  /// Registers every project the local bridge knows about but this store
  /// doesn't — the gap that opens when a session is started from another
  /// device's remote-control view of THIS machine: the bridge's seen-catalog
  /// picks it up (so a phone controlling this desktop lists it), but nothing
  /// ever ran the local "Open folder…" upsert that would land it here, so the
  /// desktop app's own drawer never showed it. [known] is this machine's full
  /// catalog (`HostControlClient.phonesList().knownProjects`, warm cores ∪
  /// seen-catalog hints); [hostUuid] is this device's own host identity
  /// ([localDeviceUuidProvider]).
  Future<void> backfillFromHost(
    List<KnownProject> known, {
    required String hostUuid,
    int? generation,
    Future<ResolvedLocalProject> Function(String folder)? resolve,
  }) async {
    final expectedGeneration = generation ?? _hostCatalogGeneration;
    if (expectedGeneration != _hostCatalogGeneration) return;
    // Retry-and-guard for anything the app deleted locally but couldn't
    // confirm the host forgot (see [PendingForgetsStore]). `known` was just
    // fetched live, so a pending id absent from it is already forgotten
    // (nothing to retry); one still present gets a fresh forget attempt.
    // Either way it is captured in [pending] BEFORE the merge below, so this
    // same call can never re-add a row it is in the middle of retiring.
    final pending = _pendingForgets.read();
    for (final id in pending) {
      if (expectedGeneration != _hostCatalogGeneration) return;
      if (_removing.contains(id)) continue;
      final stillKnown = known.any((p) => p.projectId == id);
      if (!stillKnown || await _forgetOnHost(id)) {
        if (expectedGeneration != _hostCatalogGeneration) return;
        await _pendingForgets.remove(id);
      }
    }
    for (final p in missingLocalProjects(
      locals: _store.list(),
      known: known,
      hostUuid: hostUuid,
    )) {
      if (expectedGeneration != _hostCatalogGeneration) return;
      if (pending.contains(p.projectId) ||
          _removing.contains(p.projectId) ||
          _pendingForgets.read().contains(p.projectId)) {
        continue;
      }
      if (_foldedIds.contains(p.projectId)) continue;
      if (resolve != null) {
        // The host catalog still names a folded alias forever (nobody ever
        // forgets it) — resolve it ONCE and memoize so a stale row doesn't
        // reappear on the next tick or after every restart. One git spawn per
        // alias per app process, not one per tick.
        final ResolvedLocalProject resolved;
        try {
          resolved = await resolve(p.folder);
        } catch (_) {
          continue;
        }
        if (expectedGeneration != _hostCatalogGeneration) return;
        if (resolved.projectId != p.projectId) {
          _foldedIds.add(p.projectId);
          continue;
        }
      }
      await upsert(p);
    }
  }

  /// One-time-per-host reconciliation for rows this app minted before a host
  /// resolver existed to fold managed-checkout folders onto their primary
  /// repository's id: for every LOCAL row, re-resolve its folder and either
  /// drop it (a survivor with the resolved id already exists) or rekey it (no
  /// survivor — the row itself just needs a new id). [resolve] is injected —
  /// not a `HostControlClient` — so callers control spawn behaviour (the
  /// widget seam may spawn a host; the poll in `app_shell.dart` must not) and
  /// tests can substitute a fake.
  ///
  /// Never touches a row hosted elsewhere, never stops live sessions (only
  /// evicts the warm registry entry — the survivor reopens the same
  /// worktree), and never calls `_forgetOnHost`/`PendingForgetsStore` (forget
  /// destroys the managed worktree and session store on the host; the
  /// resolved-away row's checkout is still in active use by the survivor).
  /// Generation-guarded exactly like [backfillFromHost] — captures
  /// [generation] once and re-checks it before starting work on each row,
  /// bailing without bumping it itself. Once a row's fold actually begins
  /// (the store row is about to be removed) it runs to completion regardless
  /// of a concurrent generation bump: a mid-fold abort would delete the row
  /// without ever reinserting it under its resolved id, which is worse than
  /// the stale-catalog race the guard exists to avoid.
  ///
  /// Returns `true` iff the sweep ran to completion; `false` iff it bailed
  /// early on a generation mismatch — callers gate one-time-per-host bookkeeping
  /// (`app_shell.dart`'s `_reconciledPort`) on that, so an aborted sweep is
  /// retried on the next tick instead of being mistaken for a finished one.
  /// Idempotent: a row already folded is gone from the store, so a second run
  /// sees nothing left to do for it.
  Future<bool> reconcileWithHost({
    required Future<ResolvedLocalProject> Function(String folder) resolve,
    required String hostUuid,
    int? generation,
  }) async {
    final expectedGeneration = generation ?? _hostCatalogGeneration;
    for (final row in _store.list()) {
      if (expectedGeneration != _hostCatalogGeneration) return false;
      if (!row.isLocalFor(hostUuid)) continue;
      if (_removing.contains(row.projectId)) continue;

      final ResolvedLocalProject resolved;
      try {
        resolved = await resolve(row.folder);
      } catch (_) {
        continue;
      }
      if (expectedGeneration != _hostCatalogGeneration) return false;
      if (resolved.projectId == row.projectId) continue;

      AbProject? survivor;
      for (final p in _store.list()) {
        if (p.projectId == resolved.projectId) {
          survivor = p;
          break;
        }
      }
      final wasSelected =
          ref.read(selectedRegistrationIdProvider) == row.projectId;

      // Atomic from here: evict the warm registry entry (never the live
      // sessions — see doc above), remove the old row and purge its
      // per-entry caches, then land the row in its final state (dropped or
      // rekeyed). No generation re-check inside this block — see doc above.
      await ref
          .read(projectSessionRegistryProvider.notifier)
          .forceEvictAndSettle(row.projectId);
      await _store.remove(row.projectId);
      state = _store.list();
      await purgeEntryState(ref, row.projectId);
      _foldedIds.add(row.projectId);

      if (survivor != null) {
        // DROP: the resolved id already has a row — this one was a duplicate.
        if (wasSelected) {
          ref
              .read(selectedTargetProvider.notifier)
              .set(LocalProject(survivor.projectId));
        }
      } else {
        // REKEY: no existing row to fold onto — reinsert this one under its
        // resolved id. Cache handling is delete (above), not move: nothing
        // carries the old cached sessions/status over to the new id.
        final rekeyed = AbProject(
          projectId: resolved.projectId,
          folder: resolved.repoPath,
          displayName: pathBasename(resolved.repoPath),
          hostDeviceUuid: row.hostDeviceUuid,
          hostMachineName: row.hostMachineName,
          lastOpenedAt: row.lastOpenedAt,
        );
        await upsert(rekeyed);
        if (wasSelected) {
          ref
              .read(selectedTargetProvider.notifier)
              .set(LocalProject(rekeyed.projectId));
        }
      }
    }
    return true;
  }

  Future<void> remove(String id) async {
    if (!_removing.add(id)) return;
    _hostCatalogGeneration++;
    try {
      // Persist before the local row disappears. The poll must neither restore
      // it during cleanup nor retry the host forget before eviction settles.
      await _pendingForgets.add(id);
      await _remove(id);
    } finally {
      _removing.remove(id);
      _hostCatalogGeneration++;
    }
  }

  Future<void> _remove(String id) async {
    // Only stop active sessions when the project is already warm — warming a
    // cold project just to stop sessions would block on the relay connect +
    // session handshake (3-5s if the agent is offline), which is exactly what
    // users feel as a slow delete. Cold projects have no live transport to tear
    // down; the agent's PTYs will keep running and can be stopped on reconnect.
    final open = ref.read(projectSessionRegistryProvider);
    if (open.contains(id)) {
      try {
        await _stopProjectSessions(id).timeout(const Duration(seconds: 10));
      } catch (e) {
        // Agent unreachable, slow, or already gone. Logged because when it was
        // merely unreachable its agent PTYs keep running after the removal.
        AbLog.warn('Projects', 'could not stop sessions of removed $id: $e');
      }
    }
    // Evict the warm session so its services + transport are disposed and the
    // agent's owner-lock released (otherwise reopening later can trip 4409).
    // `AndSettle` AWAITS the eviction's `onEvict`, which writes the final-status
    // cache file — so the `purgeEntryState` below (which deletes that very file)
    // runs strictly after the write and can't lose a race to it. Promptly
    // handles the already-warm case; a warm-up that resolves only after the
    // timeout is evicted by `_stopProjectSessions`' own `finally`.
    await ref
        .read(projectSessionRegistryProvider.notifier)
        .forceEvictAndSettle(id);

    await _store.remove(id);
    state = _store.list();
    // Clear every per-entry store keyed by this id (cached sessions, recent
    // ports, status cache) — no consumer left after the drawer entry
    // disappears, and stale data here resurrects on reopen.
    await purgeEntryState(ref, id);
    // Tell the bridge to forget the project too: its persisted `sessions.json`
    // is the AUTHORITATIVE session list (purgeEntryState only clears the app's
    // cache of it), so without this the old sessions reload when the same folder
    // is reopened — same projectId, same store on disk. This also destroys the
    // project's isolated working directories, which is why every caller of
    // `remove` must confirm first — see `projectForget`'s contract.
    if (await _forgetOnHost(id)) {
      await _pendingForgets.remove(id);
    }
    // If the removed project was active, clear the selection so the App
    // doesn't sit on a workspace shell with no transport.
    final selected = ref.read(selectedRegistrationIdProvider);
    if (selected == id) {
      ref.read(selectedTargetProvider.notifier).set(null);
    }
  }

  /// Best-effort: ask the local bridge host to erase the project's persisted
  /// store (sessions.json + seen-catalog entry). Bounded
  /// + swallowed so a slow/unreachable host never blocks or fails the delete —
  /// the app-side removal already succeeded. Uses `peekHost` (NOT `ensureHost`):
  /// a delete must never cold-SPAWN a host. The common delete happens with the
  /// host live (it was spawned when the project opened), so this connects. When
  /// no host is running (remote-only user, or it already exited) we skip rather
  /// than boot one — that would add delete latency AND leave a host the
  /// teardown-on-close must then reap. Returns whether the host actually
  /// confirmed the forget; a caller that got `false` back must keep the id in
  /// [PendingForgetsStore] so [backfillFromHost] both retries it later and
  /// refuses to resurrect it meanwhile.
  Future<bool> _forgetOnHost(String id) async {
    HostControlClient? client;
    try {
      final host = await ref
          .read(hostControllerProvider)
          .peekHost()
          .timeout(const Duration(seconds: 5));
      if (host == null) return false; // no live host — nothing to reach.
      client = HostControlClient(port: host.controlPort, token: host.token);
      await client.projectForget(id).timeout(const Duration(seconds: 5));
      return true;
    } catch (_) {
      // Host down, slow, or version-skewed (no project:forget verb) — the
      // on-disk store survives until a retry reaches a live host. Nothing
      // actionable here.
      return false;
    } finally {
      client?.close();
    }
  }

  /// Warm the (possibly cold) ProjectSession and stop every non-archived
  /// session. `requestList()` defaults to non-archived; archived sessions
  /// already had their PTY killed on archive, and stopping an already-stopped
  /// session is a no-op on the agent. Linear by design — [remove] bounds it
  /// with a timeout + catch.
  Future<void> _stopProjectSessions(String id) async {
    try {
      final session = await ref.read(projectSessionProvider(id).future);
      // A warm project can still be re-establishing, and a list fails at once
      // while the session is down; kept inside [remove]'s 10s bound.
      final up = await session.awaitUp(const Duration(seconds: 8));
      if (up is! ConnectUp) throw const NotConnectedException();
      final sessions = await session.sessionsService.requestList();
      await Future.wait([
        for (final s in sessions) session.sessionsService.stopSession(s.id),
      ]);
    } finally {
      // Evict whatever warm session this read created, even if [remove]'s outer
      // timeout already abandoned the await — otherwise the FutureProvider's
      // late `registry.touch(id)` (it runs only once the slow factory resolves)
      // would re-add the just-removed project as an orphan holding the
      // owner-lock. `AndSettle` so the eviction's status-cache write completes
      // before [remove] reaches `purgeEntryState` (which deletes that file).
      await ref
          .read(projectSessionRegistryProvider.notifier)
          .forceEvictAndSettle(id);
    }
  }
}

/// In-memory mirror of [ProjectStore].
final projectsProvider = NotifierProvider<ProjectsNotifier, List<AbProject>>(
  ProjectsNotifier.new,
);

/// Pure helper behind [ProjectsNotifier.backfillFromHost]: [known] entries
/// whose id isn't already in [locals], turned into rows ready to [upsert].
/// A hint with no `path` is skipped — nothing to open it with.
List<AbProject> missingLocalProjects({
  required List<AbProject> locals,
  required List<KnownProject> known,
  required String hostUuid,
}) {
  final existing = {for (final p in locals) p.projectId};
  return [
    for (final p in known)
      if (!existing.contains(p.projectId) && p.path != null)
        AbProject(
          projectId: p.projectId,
          folder: p.path!,
          displayName: p.label ?? pathBasename(p.path!),
          hostDeviceUuid: hostUuid,
          hostMachineName: '',
          lastOpenedAt: DateTime.tryParse(p.lastActiveAt ?? '') ?? DateTime.now(),
        ),
  ];
}
