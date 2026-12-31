import 'dart:io';

import 'package:antgrid/lead/custom_instructions.dart';
import 'package:antgrid/lead/lead_transcript_overlay.dart';
import 'package:flutter_test/flutter_test.dart';

const _path = '../bridge/src/lead/templates.ts';
const _fences = '../bridge/src/session-bus/delivery.ts';
const _placing = '../bridge/src/lead/state-header.ts';

void main() {
  late String source;
  setUpAll(() => source = File(_path).readAsStringSync());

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

  test('the custom instructions block reads as the app looks for it', () {
    expect(
      source,
      contains('"$kCustomInstructionsBlockStart'),
      reason: '$_path: the block starts with other words',
    );
    expect(source, contains('fence: "CUSTOM INSTRUCTIONS"'));
    final fences = File(
      _fences,
    ).readAsStringSync().replaceAll(r'${kind}', 'CUSTOM INSTRUCTIONS');
    for (final fence in [
      kCustomInstructionsFenceOpen,
      kCustomInstructionsFenceClose,
    ]) {
      expect(fences, contains('`$fence`'), reason: '$_fences: $fence');
    }
    expect(
      source,
      contains('"$kCustomInstructionsClearedNotice"'),
      reason: '$_path: the note that they are gone has other words',
    );
  });

  test('a blank line sets the block off, before a message and after a report', () {
    final placing = File(_placing).readAsStringSync();
    expect(placing, contains(r'`${block}\n\n${line.text}`'));
    expect(placing, contains(r'`${line.text}\n\n${block}`'));
  });
}
