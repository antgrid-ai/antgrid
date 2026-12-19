import 'package:antgrid/models/session_entry.dart';
import 'package:antgrid/utils/notification_routing.dart';
import 'package:flutter_test/flutter_test.dart';

SessionEntry _entry([Map<String, dynamic> extra = const {}]) =>
    SessionEntry.fromJson({
      'id': 's1',
      'name': 'one',
      'createdAt': 1,
      'lastUsedAt': 2,
      'archived': false,
      ...extra,
    });

void main() {
  test('orchestrator-made workers and orchestrator rows are owned, other sessions are not', () {
    expect(leadOwnsAgentNotification(_entry({'leadTaskId': 't1'})), isTrue);
    expect(leadOwnsAgentNotification(_entry({'role': 'lead'})), isTrue);
    expect(leadOwnsAgentNotification(_entry()), isFalse);
    expect(leadOwnsAgentNotification(null), isFalse);
  });
}
