import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

// Every user-visible string for a session that works in its own copy of the
// project says "own worktree". Identifiers and comments may keep the older
// word, so this scans quoted literals only.
const _files = [
  'lib/widgets/ab_status_helpers.dart',
  'lib/widgets/carbon_session_badges.dart',
  'lib/widgets/session_badge_rules.dart',
  'lib/widgets/session_delete_flow.dart',
  'lib/widgets/new_session/worktree_setup_nudge.dart',
  'lib/widgets/drawer_entry_row.dart',
  'lib/widgets/new_session/new_session_composer.dart',
];

final _literal = RegExp(
  '"(?:[^"\\\\\\n]|\\\\.)*"|\'(?:[^\'\\\\\\n]|\\\\.)*\'',
);

String _withoutComments(String source) => source
    .split('\n')
    .map((line) {
      final trimmed = line.trimLeft();
      return trimmed.startsWith('//') ? '' : line;
    })
    .join('\n');

void main() {
  for (final path in _files) {
    test('$path has no "isolated" in a string literal', () {
      final source = _withoutComments(File(path).readAsStringSync());
      final offenders = _literal
          .allMatches(source)
          .map((m) => m.group(0)!)
          .where((s) => s.toLowerCase().contains('isolated'))
          .toList();
      expect(offenders, isEmpty);
    });
  }
}
