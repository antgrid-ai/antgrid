import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/recent_session_row.dart';
import 'demo_mode.dart';
import 'machine_directory.dart';
import 'project_index.dart' show machineIdOf;
import 'recent_sessions.dart';

/// The date buckets a session list is divided into, newest first.
enum SessionDateGroup {
  today('Today'),
  yesterday('Yesterday'),
  previous7Days('Previous 7 days'),
  older('Older');

  const SessionDateGroup(this.label);
  final String label;
}

/// Which bucket [epochMs] falls in, counted in local calendar days from [now].
///
/// Calendar days, not 24 h spans: a session from 23:59 last night belongs to
/// Yesterday at 00:01, however few minutes ago it was.
SessionDateGroup sessionDateGroupOf(int epochMs, DateTime now) {
  final day = DateTime.fromMillisecondsSinceEpoch(epochMs);
  // Built from y/m/d, then compared as UTC: subtracting local midnights across
  // a DST change would yield 23 or 25 hours and truncate to the wrong day.
  final today = DateTime.utc(now.year, now.month, now.day);
  final then = DateTime.utc(day.year, day.month, day.day);
  final days = today.difference(then).inDays;
  if (days <= 0) return SessionDateGroup.today;
  if (days == 1) return SessionDateGroup.yesterday;
  if (days <= 7) return SessionDateGroup.previous7Days;
  return SessionDateGroup.older;
}

@immutable
class SessionDateBucket {
  const SessionDateBucket({required this.group, required this.rows});

  final SessionDateGroup group;
  final List<RecentSessionRow> rows;
}

/// [rows] split into date buckets, each sorted most recent first. Empty
/// buckets are omitted. Pure.
List<SessionDateBucket> groupSessionsByDate(
  Iterable<RecentSessionRow> rows,
  DateTime now,
) {
  final byGroup = <SessionDateGroup, List<RecentSessionRow>>{};
  for (final r in rows) {
    (byGroup[sessionDateGroupOf(r.session.recency, now)] ??= []).add(r);
  }
  return [
    for (final g in SessionDateGroup.values)
      if (byGroup[g] case final list?)
        SessionDateBucket(
          group: g,
          rows: List.unmodifiable(
            list..sort((a, b) => b.session.recency.compareTo(a.session.recency)),
          ),
        ),
  ];
}

/// Recent sessions on the machines the current scope shows, most recent first.
///
/// The demo's rows carry no real machine, so scope has nothing to say about
/// them.
final scopedRecentSessionsProvider = Provider<List<RecentSessionRow>>((ref) {
  final rows = ref.watch(recentSessionsProvider);
  if (ref.watch(demoModeProvider)) return rows;
  final scoped = ref.watch(scopedMachineIdsProvider);
  return List.unmodifiable([
    for (final r in rows)
      if (scoped.contains(machineIdOf(r.origin))) r,
  ]..sort((a, b) => b.session.recency.compareTo(a.session.recency)));
});

/// The current local date, advanced at each local midnight so a list left open
/// overnight re-buckets without a data change.
final sessionDayProvider = NotifierProvider<SessionDayNotifier, DateTime>(
  SessionDayNotifier.new,
);

class SessionDayNotifier extends Notifier<DateTime> {
  Timer? _timer;

  @override
  DateTime build() {
    ref.onDispose(() => _timer?.cancel());
    final now = DateTime.now();
    _arm(now);
    return now;
  }

  void _arm(DateTime now) {
    _timer?.cancel();
    final nextMidnight = DateTime(now.year, now.month, now.day + 1);
    _timer = Timer(nextMidnight.difference(now), () {
      final fired = DateTime.now();
      state = fired;
      _arm(fired);
    });
  }
}

final sessionDateBucketsProvider = Provider<List<SessionDateBucket>>((ref) {
  return groupSessionsByDate(
    ref.watch(scopedRecentSessionsProvider),
    ref.watch(sessionDayProvider),
  );
});
