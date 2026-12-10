import 'package:collection/collection.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/session_attention.dart';
import 'demo_mode.dart';
import 'project_work_status.dart';

/// Per-session attention detail (message and entry time) from the bridge's
/// adverts, keyed by [recentStatusKey]. Filled imperatively by the app_shell
/// control-plane reaper, the same single writer as `remoteSessionStatusProvider`
/// and the project status map, and retired with them when a socket closes.
///
/// Demo mode reads as empty: nothing in the offline sample is waiting on anyone.
final sessionAttentionProvider =
    NotifierProvider<SessionAttentionController, Map<String, SessionAttention>>(
      SessionAttentionController.new,
    );

class SessionAttentionController
    extends Notifier<Map<String, SessionAttention>> {
  @override
  Map<String, SessionAttention> build() => const {};

  /// Replace everything under a machine's entry-id prefix (`'$uuid.'`) with
  /// exactly what one advert reported, keyed by entry id. A project that left
  /// the advert, or whose core went cold and stopped reporting, loses its
  /// entries; a bridge that never says leaves nothing stale to keep.
  void setMachine(
    String prefix,
    Map<String, Map<String, SessionAttention>> byEntry,
  ) {
    if (ref.read(demoModeProvider)) return;
    _commit({
      for (final e in state.entries)
        if (!e.key.startsWith(prefix)) e.key: e.value,
      for (final p in byEntry.entries)
        for (final a in p.value.entries) recentStatusKey(p.key, a.key): a.value,
    });
  }

  /// Local counterpart of [setMachine]: replaces every LOCAL (bare entry id)
  /// entry with what one `project:list` poll reported.
  void setLocal(Map<String, Map<String, SessionAttention>> byEntry) {
    if (ref.read(demoModeProvider)) return;
    _commit({
      for (final e in state.entries)
        if (_isRemoteKey(e.key)) e.key: e.value,
      for (final p in byEntry.entries)
        for (final a in p.value.entries) recentStatusKey(p.key, a.key): a.value,
    });
  }

  static bool _isRemoteKey(String key) => key.split(':').first.contains('.');

  /// Drop everything under a machine's entry-id prefix (`'$uuid.'`).
  void clearMachine(String prefix) {
    final next = <String, SessionAttention>{
      for (final e in state.entries)
        if (!e.key.startsWith(prefix)) e.key: e.value,
    };
    _commit(next);
  }

  /// Drop every LOCAL (bare entry id) project's detail, for a host that is no
  /// longer there. A compound remote entry id always contains a `.`.
  void clearLocal() {
    final next = <String, SessionAttention>{
      for (final e in state.entries)
        if (_isRemoteKey(e.key)) e.key: e.value,
    };
    _commit(next);
  }

  void _commit(Map<String, SessionAttention> next) {
    if (const MapEquality<String, SessionAttention>().equals(state, next)) {
      return;
    }
    state = next;
  }
}
