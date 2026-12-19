import 'dart:io';

import 'package:antgrid/lead/lead_user_prefix.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('Dart prefix pattern equals LEAD_USER_PREFIX_RE', () {
    final source = File('../bridge/src/lead/templates.ts').readAsStringSync();
    final m = RegExp(
      r'LEAD_USER_PREFIX_RE\s*=\s*/(.+)/([a-z]*);',
    ).firstMatch(source);
    expect(m, isNotNull, reason: 'LEAD_USER_PREFIX_RE literal not found');
    expect(m!.group(2), isEmpty, reason: 'TS flags must stay empty');
    expect(m.group(1), kLeadUserPrefixPattern);
    expect(kLeadUserPrefixRe.isCaseSensitive, isTrue);
    expect(kLeadUserPrefixRe.isMultiLine, isFalse);
  });
}
