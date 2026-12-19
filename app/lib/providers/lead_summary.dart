import 'package:collection/collection.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/lead_advert.dart';
import 'demo_mode.dart';

/// Per entry id: the Lead summary a warm project's bridge last advertised.
/// Filled only by the app_shell reaper, like `sessionAttentionProvider`, and
/// empty in demo mode.
final leadSummaryProvider =
    NotifierProvider<LeadSummaryController, Map<String, LeadAdvertSummary>>(
      LeadSummaryController.new,
    );

class LeadSummaryController extends Notifier<Map<String, LeadAdvertSummary>> {
  @override
  Map<String, LeadAdvertSummary> build() => const {};

  /// Replace everything under a machine's entry-id prefix (`'$uuid.'`) with
  /// what one advert reported, so a project that went cold or left the advert
  /// loses its summary instead of keeping a stale one.
  void setMachine(String prefix, Map<String, LeadAdvertSummary> byEntry) {
    if (ref.read(demoModeProvider)) return;
    _commit({
      for (final e in state.entries)
        if (!e.key.startsWith(prefix)) e.key: e.value,
      ...byEntry,
    });
  }

  /// Local counterpart of [setMachine]: replaces every bare entry id.
  void setLocal(Map<String, LeadAdvertSummary> byEntry) {
    if (ref.read(demoModeProvider)) return;
    _commit({
      for (final e in state.entries)
        if (_isRemoteKey(e.key)) e.key: e.value,
      ...byEntry,
    });
  }

  // A remote entry id is '$uuid.$projectId' and always contains a '.'.
  static bool _isRemoteKey(String key) => key.contains('.');

  void clearMachine(String prefix) => _commit({
    for (final e in state.entries)
      if (!e.key.startsWith(prefix)) e.key: e.value,
  });

  void clearLocal() => _commit({
    for (final e in state.entries)
      if (_isRemoteKey(e.key)) e.key: e.value,
  });

  void _commit(Map<String, LeadAdvertSummary> next) {
    if (const MapEquality<String, LeadAdvertSummary>().equals(state, next)) {
      return;
    }
    state = next;
  }
}
