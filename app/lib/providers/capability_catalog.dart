import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/agent_event.dart';
import '../models/capability_catalog.dart';
import '../models/session_target.dart';
import '../services/capability_catalog_cache.dart';
import '../util/device_id.dart';
import 'agent_transport.dart';

/// Cache-key source segment for a focused target. Catalogs differ per machine
/// (installed model set / auth), so remote targets key by bare deviceUuid; a
/// null target defaults to 'local' (harmless — no catalog is written for it).
String capabilitySourceKey(SessionTarget? target) {
  if (target == null || target.isLocal) return 'local';
  return 'machine:${baseDeviceUuid(target.registrationId)}';
}

/// Composite cache key: `<sourceKey>__<toolKey>`.
String capabilityCacheKey(String sourceKey, String toolKey) =>
    '${sourceKey}__$toolKey';

/// Swappable disk store so tests can inject a temp-rooted instance.
final capabilityCatalogCacheProvider = Provider<CapabilityCatalogCache>(
  (ref) => CapabilityCatalogCache(),
);

/// In-memory catalog map keyed by [capabilityCacheKey], lazily hydrated from
/// disk and updated on every successful (`ready`, non-empty) capabilities frame.
class CapabilityCatalogNotifier
    extends Notifier<Map<String, CapabilityCatalog>> {
  final Set<String> _hydrating = {};
  // Keys whose disk read has completed (loaded OR confirmed-absent). Distinct
  // from `_hydrating` (in-flight only): without this, a key with no file on disk
  // never enters `state`, so `containsKey` stays false and every rebuild re-hits
  // the disk. A later catalog for such a key only ever arrives via `remember`,
  // which writes `state` directly and takes precedence over this set.
  final Set<String> _read = {};

  @override
  Map<String, CapabilityCatalog> build() => const {};

  CapabilityCatalogCache get _cache => ref.read(capabilityCatalogCacheProvider);

  /// Load [key] from disk into memory once, if absent. Idempotent and safe to
  /// call from a build method (the returned future is for tests to await).
  Future<void> ensureHydrated(String key) async {
    if (state.containsKey(key) || _read.contains(key) || !_hydrating.add(key)) {
      return;
    }
    try {
      final c = await _cache.read(key);
      // A live frame may have landed while we read — don't clobber it.
      if (c != null && !state.containsKey(key)) {
        state = {...state, key: c};
      }
      // read() swallows its own errors and returns null, so reaching here means
      // the read genuinely completed — mark it done so an absent file isn't
      // re-read on every rebuild.
      _read.add(key);
    } catch (_) {
      // A backstop, not the mechanism: read() holds the "never throws" contract
      // itself, and this only catches a `state =` write failing on a notifier
      // disposed mid-read. Every caller starts this from a build method and
      // discards the future, so anything escaping here surfaces as an unhandled
      // async failure in the zone rather than anywhere a user could see.
      // Deliberately NOT latched into _read: a later build gets to try again.
    } finally {
      _hydrating.remove(key);
    }
  }

  /// Persist a freshly-discovered catalog (memory + disk). No-ops on empty.
  void remember(String key, CapabilityCatalog catalog) {
    if (catalog.isEmpty) return;
    state = {...state, key: catalog};
    unawaited(_cache.write(key, catalog));
  }

  /// Record a selection made before any session reported it, so the next New
  /// Session composer for [key] opens on it. No-ops without a catalog to hold it.
  void rememberSelection(
    String key, {
    required String modelId,
    String? effortId,
  }) {
    final catalog = state[key];
    if (catalog == null) return;
    remember(
      key,
      catalog.withLastSelection(modelId: modelId, effortId: effortId),
    );
  }
}

final capabilityCatalogProvider =
    NotifierProvider<CapabilityCatalogNotifier, Map<String, CapabilityCatalog>>(
      CapabilityCatalogNotifier.new,
    );

/// The models [tool] is known to offer on the focused target, or empty when
/// nobody has heard that CLI list them.
///
/// Hydration is kicked off from build the way every other reader of this cache
/// does it — the notifier is idempotent and no-ops once a key has been read.
/// Empty is a real answer, not a loading state: a machine that has only ever
/// run this agent in a terminal has no catalog, which is why every caller owes
/// a free-text way to name a model.
List<AgentCapabilityModel> cachedModelsFor(WidgetRef ref, String tool) =>
    cachedModelsForSource(
      ref,
      capabilitySourceKey(ref.watch(selectedTargetProvider)),
      tool,
    );

/// The models [tool] is known to offer on the machine [sourceKey] names.
///
/// Split out from [cachedModelsFor] so a surface can read ANOTHER machine's
/// catalog without focusing it — naming a model for a machine the app is not
/// looking at is a directory-shaped question, and the key is already
/// per-machine ([capabilitySourceKey]), so the cache has the answer without a
/// round trip.
List<AgentCapabilityModel> cachedModelsForSource(
  WidgetRef ref,
  String sourceKey,
  String tool,
) {
  final key = capabilityCacheKey(sourceKey, tool);
  ref.read(capabilityCatalogProvider.notifier).ensureHydrated(key);
  return ref.watch(capabilityCatalogProvider)[key]?.models ??
      const <AgentCapabilityModel>[];
}
