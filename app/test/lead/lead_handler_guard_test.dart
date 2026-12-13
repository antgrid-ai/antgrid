import 'package:antgrid/lead/lead_handler_guard.dart';
import 'package:antgrid/models/session_entry.dart';
import 'package:flutter_test/flutter_test.dart';

SessionEntry _entry({String? role, String? leadTaskId}) => SessionEntry(
  id: 's',
  name: 's',
  createdAt: 0,
  lastUsedAt: 0,
  archived: false,
  running: false,
  role: role,
  leadTaskId: leadTaskId,
);

void main() {
  test('a lead row and a worker row hide the Handler; a plain row does not', () {
    expect(leadHidesHandler(_entry(role: 'lead')), isTrue);
    expect(leadHidesHandler(_entry(leadTaskId: 't1')), isTrue);
    expect(leadHidesHandler(_entry()), isFalse);
    expect(leadHidesHandler(null), isFalse);
  });
}
