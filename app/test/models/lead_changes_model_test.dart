import 'package:antgrid/models/lead_state.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('a change count that is missing or wrong reads as unknown', () {
    expect(LeadTaskChanges.parse(null), isNull);
    expect(LeadTaskChanges.parse(<String, Object?>{}), isNull);
    expect(LeadTaskChanges.parse(<String, Object?>{'files': -1}), isNull);
    final none = LeadTaskChanges.parse(<String, Object?>{
      'files': 0,
      'additions': 0,
      'deletions': 0,
      'at': 5,
    });
    expect((none?.files, none?.at), (0, 5));
  });

  test('both replies are read, and one without its files is refused', () {
    final list = LeadChangeList.fromJson({
      'files': [
        <String, dynamic>{
          'id': 'ab',
          'path': 'a.dart',
          'status': 'R',
          'oldPath': 'b.dart',
          'additions': 2,
          'deletions': 1,
          'binary': true,
        },
      ],
      'totals': <String, dynamic>{'files': 3, 'additions': 2, 'deletions': 1},
      'notListed': 2,
    });
    expect((list?.files.single.id, list?.files.single.oldPath), ('ab', 'b.dart'));
    expect(list?.files.single.binary, isTrue);
    expect((list?.additions, list?.notListed), (2, 2));
    expect(LeadChangeList.fromJson({'notListed': 0}), isNull);

    final diff = LeadChangeDiff.fromJson({
      'path': 'a.dart',
      'diff': '',
      'truncated': true,
    });
    expect((diff?.path, diff?.truncated, diff?.oldPath), ('a.dart', true, null));
    expect(LeadChangeDiff.fromJson({'path': 'a.dart'}), isNull);
  });
}
