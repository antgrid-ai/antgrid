import 'dart:io';

import 'package:antgrid/lead/lead_transcript_overlay.dart';
import 'package:antgrid/lead/lead_user_prefix.dart';
import 'package:flutter_test/flutter_test.dart';

const _path = '../bridge/src/lead/templates.ts';

void main() {
  late String source;
  setUpAll(() => source = File(_path).readAsStringSync());

  test('the user prefix pattern equals LEAD_USER_PREFIX_RE', () {
    final m = RegExp(
      r'LEAD_USER_PREFIX_RE\s*=\s*/(.+)/([a-z]*);',
    ).firstMatch(source);
    expect(m, isNotNull, reason: '$_path: LEAD_USER_PREFIX_RE literal missing');
    expect(m!.group(1), kLeadUserPrefixPattern);
  });

  test('the report template starts with kLeadReportPrefix', () {
    expect(
      source.contains('`$kLeadReportPrefix'),
      isTrue,
      reason: '$_path: no template literal starts with $kLeadReportPrefix',
    );
  });

  test('the question templates start with kLeadQuestionPrefix', () {
    expect(
      source.contains('`$kLeadQuestionPrefix'),
      isTrue,
      reason: '$_path: no template literal starts with $kLeadQuestionPrefix',
    );
  });

  test('the takeover prompt starts with kLeadTakeoverPrefix', () {
    expect(
      source.contains('`$kLeadTakeoverPrefix\${label}. Antgrid saved'),
      isTrue,
      reason: '$_path: no template literal starts with $kLeadTakeoverPrefix',
    );
  });

  test('the event template starts with kLeadEventPrefix', () {
    expect(
      source.contains('"$kLeadEventPrefix'),
      isTrue,
      reason: '$_path: no string literal starts with $kLeadEventPrefix',
    );
  });
}
