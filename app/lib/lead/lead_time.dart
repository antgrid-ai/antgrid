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

/// The day a finished task is marked done by itself. A close the bridge is
/// still waiting to run (a worker mid-turn, the next hourly check) reads as
/// today, never as a day already past.
String leadCloseDay(DateTime closesAt, DateTime now) =>
    leadInlineDay(closesAt.isBefore(now) ? now : closesAt, now);

/// Whether the task is marked done by itself today, or is already due.
bool leadClosesToday(DateTime closesAt, DateTime now) =>
    closesAt.isBefore(now) || _sameDay(closesAt.toLocal(), now.toLocal());

/// A day that stands alone in a row: "Today", "Dec 22", "Dec 22, 2025".
String leadDayLabel(DateTime at, DateTime now) =>
    _sameDay(at.toLocal(), now.toLocal()) ? 'Today' : leadInlineDay(at, now);

/// [leadDayLabel] inside a sentence, where today is not capitalised.
String leadInlineDay(DateTime at, DateTime now) {
  final a = at.toLocal();
  final n = now.toLocal();
  if (_sameDay(a, n)) return 'today';
  return a.year == n.year ? monthDay(a) : '${monthDay(a)}, ${a.year}';
}

/// "today at 09:12", "Dec 22 at 09:12".
String leadDayAt(DateTime at, DateTime now) =>
    '${leadInlineDay(at, now)} at ${clockTime(at)}';

bool _sameDay(DateTime a, DateTime b) =>
    a.year == b.year && a.month == b.month && a.day == b.day;
