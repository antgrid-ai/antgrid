// Gate for the hand-mirrored Lead push event sets.
//
// The bridge's `LEAD_PUSH_EVENTS` is the source of truth for which events a
// Lead push can carry. The app splits them into those that always ring and
// those that follow the ordinary burst rule; an event in neither set would be
// silently treated as ordinary, and one in both would be ambiguous.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:antgrid/services/push_background_handler.dart';

final _compose = File('../bridge/src/push/compose.ts');

Set<String> _wireEvents(String source) {
  final match = RegExp(
    r'LEAD_PUSH_EVENTS\s*=\s*\[([^\]]*)\]',
  ).firstMatch(source);
  if (match == null) {
    throw StateError(
      'Could not find LEAD_PUSH_EVENTS in ${_compose.absolute.path} - it was '
      'renamed or moved, and this gate is scraping nothing.',
    );
  }
  return RegExp(
    r'"([^"]+)"',
  ).allMatches(match.group(1)!).map((m) => m.group(1)!).toSet();
}

void main() {
  test('always-ring and ordinary sets partition LeadPushEvent', () {
    final wire = _wireEvents(_compose.readAsStringSync());
    expect(wire, isNotEmpty);
    expect(kLeadAlwaysRingEvents.intersection(kLeadOrdinaryEvents), isEmpty);
    expect(kLeadAlwaysRingEvents.union(kLeadOrdinaryEvents), wire);
  });
}
