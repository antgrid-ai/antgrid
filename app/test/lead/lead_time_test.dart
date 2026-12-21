import 'package:antgrid/lead/lead_time.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final now = DateTime(2026, 12, 12, 12, 0);

  test('leadAgo under a minute is just now', () {
    expect(leadAgo(now.subtract(const Duration(seconds: 30)), now), 'just now');
  });

  test('leadAgo three minutes', () {
    expect(leadAgo(now.subtract(const Duration(minutes: 3)), now), '3 min ago');
    expect(leadAgo(now.subtract(const Duration(hours: 2)), now), '2 h ago');
  });

  test('asked label this morning', () {
    expect(leadAskedLabel(DateTime(2026, 12, 12, 10, 2), now), 'this morning, 10:02');
    expect(
      leadAskedLabel(DateTime(2026, 12, 12, 14, 30), now),
      'this afternoon, 14:30',
    );
    expect(
      leadAskedLabel(DateTime(2026, 12, 12, 18, 5), now),
      'this evening, 18:05',
    );
  });

  test('asked label yesterday', () {
    expect(
      leadAskedLabel(DateTime(2026, 12, 11, 23, 40), now),
      'yesterday, 23:40',
    );
    expect(leadAskedLabel(DateTime(2026, 12, 9, 9, 0), now), 'Dec 9 09:00');
  });

  test('leadCloseDay names the day, and an overdue close reads as today', () {
    final today = DateTime(2026, 12, 21, 11);
    expect(leadCloseDay(DateTime(2026, 12, 28, 10), today), 'Dec 28');
    expect(leadCloseDay(DateTime(2026, 12, 20, 10), today), 'Dec 21');
  });

  test('leadTime reads epoch milliseconds', () {
    expect(leadTime(1000), DateTime.fromMillisecondsSinceEpoch(1000));
  });
}
