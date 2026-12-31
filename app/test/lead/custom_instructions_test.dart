import 'package:antgrid/lead/custom_instructions.dart';
import 'package:antgrid/lead/lead_strings.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('a malformed answer is an error, never an empty text', () {
    for (final json in [
      <String, dynamic>{},
      {'text': null, 'revision': 'none'},
      {'text': 'Ask first.'},
    ]) {
      expect(
        () => CustomInstructions.fromJson(json),
        throwsA(isA<CustomInstructionsException>()),
      );
    }
  });

  group('the block the bridge sends with a line', () {
    const header =
        '${kCustomInstructionsBlockStart}how they like to work.\n- Use them.';
    String block(String text) =>
        '$header\n$kCustomInstructionsFenceOpen\n$text\n$kCustomInstructionsFenceClose';

    test('comes off the front with the rest left as it was', () {
      const rest = '[Antgrid · message x]\nhello\n\nthere\n';
      expect(
        splitLeadingCustomInstructions('${block('Ask first.\n\nOne PR.')}\n\n$rest'),
        (text: rest, given: 'Ask first.\n\nOne PR.'),
      );
    });

    test('a text that holds the block itself comes off whole', () {
      // The bridge defuses the fences in it.
      final pasted = block('Ask first.').replaceAll('-----', '> -----');
      final given = 'Before.\n\n$pasted';
      expect(splitLeadingCustomInstructions('${block(given)}\n\nhello'), (
        text: 'hello',
        given: given,
      ));
      expect(splitTrailingCustomInstructions('report\n\n${block(given)}\n'), (
        text: 'report',
        given: given,
      ));
    });

    test('a report that quotes its first words keeps them', () {
      const report = 'I found this:\n\n${kCustomInstructionsBlockStart}hm.';
      expect(splitTrailingCustomInstructions('$report\n\n${block('Ask.')}'), (
        text: report,
        given: 'Ask.',
      ));
    });

    test('is not looked for anywhere else', () {
      for (final text in [
        'hello\n\n${block('Ask first.')}',
        'hello\n\n$kCustomInstructionsClearedNotice',
        '${kCustomInstructionsBlockStart}what are those?',
        '$kCustomInstructionsClearedNotice Is that so?',
        '$header\n$kCustomInstructionsFenceOpen\ncut off',
        '${block('Ask first.')} and more',
      ]) {
        expect(splitLeadingCustomInstructions(text), (text: text, given: null));
      }
      for (final text in [
        '${block('Ask first.')}\n\nreport',
        'report $kCustomInstructionsClearedNotice',
        'report\n$kCustomInstructionsFenceClose',
        'report\n\n----- BEGIN STATE -----\nx\n----- END STATE -----',
      ]) {
        expect(splitTrailingCustomInstructions(text), (text: text, given: null));
      }
    });
  });

  test('the preview is the first line with something on it', () {
    String preview(String text) =>
        CustomInstructions(text: text, revision: 'r').preview;
    expect(preview('\n  \n  Ask first.\nThen build.'), 'Ask first.');
    expect(preview(' \n'), '');
  });

  test('an addition goes at the end after a blank line, once', () {
    expect(
      appendCustomInstructions('Ask first.\n', ' One PR.\r\n'),
      'Ask first.\n\nOne PR.',
    );
    expect(appendCustomInstructions('  ', 'One PR.'), 'One PR.');
    expect(
      appendCustomInstructions('Ask first.\n\nOne PR.\n\nBe short.', 'One PR.'),
      'Ask first.\n\nOne PR.\n\nBe short.',
    );
    expect(
      appendCustomInstructions('Open a PR only for big changes.', 'Open a PR'),
      'Open a PR only for big changes.\n\nOpen a PR',
    );
  });

  test('the count groups thousands', () {
    expect(customInstructionsCount(0), '0/2,000');
    expect(customInstructionsCount(12345), '12,345/2,000');
  });
}
