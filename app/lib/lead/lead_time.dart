import '../util/relative_time.dart';

/// "just now" under a minute, else "3 min ago" / "2 h ago".
String leadAgo(DateTime at, DateTime now) {
  if (now.difference(at).inMinutes < 1) return 'just now';
  return '${shortAge(at, now: now)} ago';
}

/// When a task was asked for: "this morning, 10:02" on the same local day,
/// "yesterday, 23:40" the day before, else the day-aware clock.
String leadAskedLabel(DateTime at, DateTime now) {
  final a = at.toLocal();
  final n = now.toLocal();
  final clock = clockTime(a);
  if (_sameDay(a, n)) {
    final part = a.hour < 12
        ? 'this morning'
        : a.hour < 17
        ? 'this afternoon'
        : 'this evening';
    return '$part, $clock';
  }
  final yesterday = DateTime(n.year, n.month, n.day - 1);
  if (_sameDay(a, yesterday)) return 'yesterday, $clock';
  return dayAwareTime(a, now: n);
}

DateTime leadTime(num ms) => DateTime.fromMillisecondsSinceEpoch(ms.toInt());

/// The day a finished task closes by itself. A close the bridge is still
/// waiting to run (a worker mid-turn, the next hourly check) reads as today,
/// never as a day already past.
String leadCloseDay(DateTime closesAt, DateTime now) =>
    monthDay(closesAt.isBefore(now) ? now : closesAt);

bool _sameDay(DateTime a, DateTime b) =>
    a.year == b.year && a.month == b.month && a.day == b.day;
