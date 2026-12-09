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

  /// Replace every session of [entryId] with [attention]. Null leaves the
  /// stored value alone: an older bridge never says, and wiping on its silence
  /// would blank detail a newer advert of the same project already gave.
  void setProject(String entryId, Map<String, SessionAttention>? attention) {
    if (attention == null || ref.read(demoModeProvider)) return;
    final prefix = '$entryId:';
    final next = <String, SessionAttention>{
      for (final e in state.entries)
        if (!e.key.startsWith(prefix)) e.key: e.value,
      for (final e in attention.entries)
        recentStatusKey(entryId, e.key): e.value,
    };
    _commit(next);
  }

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
        if (e.key.split(':').first.contains('.')) e.key: e.value,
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
