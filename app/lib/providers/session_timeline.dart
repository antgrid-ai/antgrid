import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/recent_session_row.dart';
import 'demo_mode.dart';
import 'machine_directory.dart';
import 'project_index.dart' show machineIdOf;
import 'lead_sidebar.dart' show listedRecentSessionsProvider;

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
  final rows = ref.watch(listedRecentSessionsProvider);
  if (ref.watch(demoModeProvider)) return rows;
  final scoped = ref.watch(scopedMachineIdsProvider);
  return List.unmodifiable([
    for (final r in rows)
      if (scoped.contains(machineIdOf(r.origin))) r,
  ]..sort((a, b) => b.session.recency.compareTo(a.session.recency)));
});

/// The wall clock the day check reads; overridden in tests.
final sessionClockProvider = Provider<DateTime Function()>((ref) => DateTime.now);

/// How often the wall-clock date is compared with the held one.
const kSessionDayCheckInterval = Duration(minutes: 1);

/// The current local date, advanced when the wall-clock date changes so a list
/// left open overnight re-buckets without a data change.
///
/// Polls instead of arming a timer for midnight: Dart timers run on a
/// monotonic clock that stops while a phone or lid-closed laptop sleeps, so a
/// midnight timer fires hours late after wake. State changes only on a new
/// date, so the poll costs nothing downstream.
final sessionDayProvider = NotifierProvider<SessionDayNotifier, DateTime>(
  SessionDayNotifier.new,
);

class SessionDayNotifier extends Notifier<DateTime> {
  @override
  DateTime build() {
    final clock = ref.read(sessionClockProvider);
    final timer = Timer.periodic(kSessionDayCheckInterval, (_) => refresh());
    ref.onDispose(timer.cancel);
    return clock();
  }

  /// Adopts the wall-clock date if it differs from the held one.
  void refresh() {
    final now = ref.read(sessionClockProvider)();
    if (now.year != state.year ||
        now.month != state.month ||
        now.day != state.day) {
      state = now;
    }
  }
}

final sessionDateBucketsProvider = Provider<List<SessionDateBucket>>((ref) {
  return groupSessionsByDate(
    ref.watch(scopedRecentSessionsProvider),
    ref.watch(sessionDayProvider),
  );
});
