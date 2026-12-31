import 'package:antgrid/models/session_entry.dart';
import 'package:flutter_test/flutter_test.dart';

Map<String, dynamic> _json({Map<String, dynamic> extra = const {}}) => {
  'id': 's1',
  'name': 'one',
  'createdAt': 1,
  'lastUsedAt': 2,
  'archived': false,
  ...extra,
};

void main() {
  test('role and leadTaskId round-trip through toJson', () {
    final e = SessionEntry.fromJson(
      _json(extra: {'role': 'lead', 'leadTaskId': 't1'}),
    );
    expect(e.role, 'lead');
    expect(e.leadTaskId, 't1');
    expect(e.isLeadRow, isTrue);
    expect(e.leadOwned, isTrue);
    final back = SessionEntry.fromJson(e.toJson());
    expect(back, e);
    final plain = SessionEntry.fromJson(_json());
    expect(plain.toJson().containsKey('role'), isFalse);
    expect(plain.toJson().containsKey('leadTaskId'), isFalse);
    expect(plain.isLeadRow, isFalse);
    expect(plain.leadOwned, isFalse);
  });

  test('a damaged field keeps the row contained', () {
    final e = SessionEntry.fromJson(
      _json(extra: {'role': '', 'leadTaskId': 4}),
    );
    expect(e.isLeadRow, isTrue);
    expect(e.leadOwned, isTrue);
    final absent = SessionEntry.fromJson(_json(extra: {'role': null}));
    expect(absent.isLeadRow, isFalse);
  });

  test('an unknown role is kept', () {
    expect(
      SessionEntry.fromJson(_json(extra: {'role': 'future'})).isLeadRow,
      isTrue,
    );
  });

  test('equality includes the orchestrator fields', () {
    final a = SessionEntry.fromJson(_json(extra: {'role': 'lead'}));
    final b = SessionEntry.fromJson(_json());
    final c = SessionEntry.fromJson(_json(extra: {'leadTaskId': 't'}));
    expect(a, isNot(b));
    expect(b, isNot(c));
    expect(a, SessionEntry.fromJson(_json(extra: {'role': 'lead'})));
    expect(a.hashCode, isNot(b.hashCode));
  });

  test('copyWith keeps the orchestrator fields', () {
    final e = SessionEntry.fromJson(
      _json(extra: {'role': 'lead', 'leadTaskId': 't1'}),
    );
    final c = e.copyWith(name: 'renamed', running: true);
    expect(c.role, 'lead');
    expect(c.leadTaskId, 't1');
  });

  test('a handed-over session round-trips and is told apart', () {
    final e = SessionEntry.fromJson(
      _json(extra: {'leadTaskId': 't1', 'leadHandedOver': true}),
    );
    final made = SessionEntry.fromJson(_json(extra: {'leadTaskId': 't1'}));
    expect(e.leadHandedOver, isTrue);
    expect(made.leadHandedOver, isFalse);
    expect(made.toJson().containsKey('leadHandedOver'), isFalse);
    expect(SessionEntry.fromJson(e.toJson()), e);
    expect(e, isNot(made));
    expect(e.hashCode, isNot(made.hashCode));
    expect(e.copyWith(name: 'renamed').leadHandedOver, isTrue);
  });
}
