import 'package:flutter_test/flutter_test.dart';
import 'package:antgrid/util/relative_time.dart';

void main() {
  final now = DateTime(2026, 6, 13, 12, 0, 0);

  test('monthDay is month first with no clock', () {
    expect(monthDay(DateTime(2026, 12, 28, 23, 59)), 'Dec 28');
    expect(monthDay(DateTime(2027, 1, 3)), 'Jan 3');
  });

  test('just now under a minute', () {
    expect(
      relativeTime(now.subtract(const Duration(seconds: 5)), now: now),
      'just now',
    );
  });

  test('minutes', () {
    expect(
      relativeTime(now.subtract(const Duration(minutes: 1)), now: now),
      '1 min ago',
    );
    expect(
      relativeTime(now.subtract(const Duration(minutes: 2)), now: now),
      '2 mins ago',
    );
  });

  test('hours', () {
    expect(
      relativeTime(now.subtract(const Duration(hours: 1)), now: now),
      '1 hour ago',
    );
    expect(
      relativeTime(now.subtract(const Duration(hours: 5)), now: now),
      '5 hours ago',
    );
  });

  test('days, weeks, months and years', () {
    expect(
      relativeTime(now.subtract(const Duration(days: 2)), now: now),
      '2 days ago',
    );
    expect(
      relativeTime(now.subtract(const Duration(days: 21)), now: now),
      '3 weeks ago',
    );
    expect(
      relativeTime(now.subtract(const Duration(days: 30)), now: now),
      '1 month ago',
    );
    expect(
      relativeTime(now.subtract(const Duration(days: 365)), now: now),
      '1 year ago',
    );
  });

  test('future or zero clamps to just now', () {
    expect(
      relativeTime(now.add(const Duration(minutes: 5)), now: now),
      'just now',
    );
  });

  group('compactRelativeTime', () {
    String c(Duration d) => compactRelativeTime(now.subtract(d), now: now);
    test('buckets', () {
      expect(c(const Duration(seconds: 59)), 'now');
      expect(c(const Duration(minutes: 5)), '5m ago');
      expect(c(const Duration(hours: 3)), '3h ago');
      expect(c(const Duration(days: 6)), '6d ago');
      expect(c(const Duration(days: 14)), '2w ago');
      expect(c(const Duration(days: 60)), '2mo ago');
      expect(c(const Duration(days: 800)), '2y ago');
    });
    test('future clamps to now', () {
      expect(c(const Duration(minutes: -5)), 'now');
    });
  });

  group('compactAge', () {
    String c(Duration d) => compactAge(now.subtract(d), now: now);
    test('buckets without "ago"', () {
      expect(c(const Duration(seconds: 59)), 'now');
      expect(c(const Duration(minutes: 20)), '20m');
      expect(c(const Duration(hours: 3)), '3h');
      expect(c(const Duration(days: 14)), '2w');
      expect(c(const Duration(days: 60)), '2mo');
      expect(c(const Duration(minutes: -5)), 'now');
    });
  });

  group('absoluteTime', () {
    test('afternoon uses 12-hour PM', () {
      expect(
        absoluteTime(DateTime(2026, 7, 3, 14, 45)),
        'Jul 3, 2026, 2:45 PM',
      );
    });
    test('after midnight reads 12:xx AM with padded minutes', () {
      expect(absoluteTime(DateTime(2026, 1, 9, 0, 5)), 'Jan 9, 2026, 12:05 AM');
    });
    test('noon reads 12:00 PM', () {
      expect(
        absoluteTime(DateTime(2026, 12, 25, 12, 0)),
        'Dec 25, 2026, 12:00 PM',
      );
    });
  });

  group('dayAwareTime', () {
    test('today is the bare clock', () {
      expect(dayAwareTime(DateTime(2026, 6, 13, 9, 4), now: now), '09:04');
    });

    // The whole point: a Handler log is written while the user is away and read
    // afterwards, so last night's 23:40 and tonight's must not be four
    // identical characters.
    test('yesterday carries its date even at the same clock time', () {
      final lastNight = DateTime(2026, 6, 12, 23, 40);
      final tonight = DateTime(2026, 6, 13, 23, 40);
      expect(dayAwareTime(lastNight, now: now), 'Jun 12 23:40');
      expect(dayAwareTime(tonight, now: now), '23:40');
    });

    // Same day-of-month, a month apart — a date-only comparison on `day` would
    // call this today.
    test('a month back is not today', () {
      expect(
        dayAwareTime(DateTime(2026, 5, 13, 12, 0), now: now),
        'May 13 12:00',
      );
    });

    test('a year back is not today', () {
      expect(
        dayAwareTime(DateTime(2025, 6, 13, 12, 0), now: now),
        'Jun 13 12:00',
      );
    });
  });

  group('shortAge', () {
    String age(Duration d) => shortAge(now.subtract(d), now: now);

    test('now under a minute and for future dates', () {
      expect(age(const Duration(seconds: 59)), 'now');
      expect(age(const Duration(hours: -3)), 'now');
    });

    test('minutes up to the hour boundary', () {
      expect(age(const Duration(minutes: 1)), '1 min');
      expect(age(const Duration(minutes: 59)), '59 min');
      expect(age(const Duration(minutes: 60)), '1 h');
    });

    test('hours up to the day boundary', () {
      expect(age(const Duration(hours: 23, minutes: 59)), '23 h');
      expect(age(const Duration(hours: 24)), '1 d');
    });

    test('weeks, months and years switch at their boundaries', () {
      expect(age(const Duration(days: 7)), '1 wk');
      expect(age(const Duration(days: 35)), '1 mo');
      expect(age(const Duration(days: 360)), '1 yr');
    });
  });
}
