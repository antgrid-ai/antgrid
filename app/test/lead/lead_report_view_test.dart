import 'package:antgrid/lead/lead_report_view.dart';
import 'package:flutter_test/flutter_test.dart';

/// A paragraph long enough that no other block fits beside it in the opening.
final _long = List.filled(70, 'word word').join(' ');

void main() {
  group('the closing lines', () {
    test('are read with plain or bold labels, and keep their Markdown', () {
      for (final report in [
        'Done.\n\nNot verified: the `phone` layout.\nNot done: the docs.',
        'Done.\n\n**Not verified:** the `phone` layout.\n'
            '**Not done**: the docs.',
        'Done.\r\n\r\n- Not verified: the `phone` layout.\r\n\r\n'
            '- Not done: the docs.\r\n',
      ]) {
        final view = leadReportView(report);
        expect(view.notVerified, 'the `phone` layout.', reason: report);
        expect(view.notDone, 'the docs.', reason: report);
        expect(view.opening, 'Done.', reason: report);
        expect(view.hasMore, isFalse, reason: report);
      }
    });

    test('a value may run on, or be a list after the label', () {
      final view = leadReportView(
        'Done.\n\nNot verified:\n\n- iOS\n- Android\n\n'
        'Not done: the docs,\nbecause none were asked for.',
      );
      expect(view.notVerified, '- iOS\n- Android');
      expect(view.notDone, 'the docs,\nbecause none were asked for.');
    });

    test('one of the two may be missing', () {
      final view = leadReportView('Done.\n\nNot done: the docs.');
      expect(view.notVerified, isNull);
      expect(view.notDone, 'the docs.');
    });

    test('the bare word none hides a row, more than that does not', () {
      for (final value in ['none', 'None.', '**none**', '- none;']) {
        expect(
          leadReportView('Done.\n\nNot done: $value').notDone,
          isNull,
          reason: value,
        );
      }
      expect(
        leadReportView('Done.\n\nNot done: none. Nothing was pushed.').notDone,
        'none. Nothing was pushed.',
      );
    });

    test('the last line with a label is the one that counts', () {
      const report =
          'Not done: the first pass.\n\nThen I finished it.\n\n'
          'Not verified: the phone.\nNot done: none';
      final view = leadReportView(report);
      expect(view.notDone, isNull);
      expect(view.notVerified, 'the phone.');
      expect(view.opening, contains('Not done: the first pass.'));
    });

    test('text after an open point does not hide it, and is not lost', () {
      final between = leadReportView(
        'Not verified: first para.\n\n'
        'Second para on what was not verified.\n\nNot done: docs',
      );
      expect(between.notVerified, 'first para.');
      expect(between.notDone, 'docs');
      expect(between.opening, 'Second para on what was not verified.');

      final after = leadReportView(
        'Done.\n\nNot verified: phone\nNot done: docs\n\n'
        'Let me know if you want more.',
      );
      expect(after.notVerified, 'phone');
      expect(after.notDone, 'docs');
      expect(after.opening, contains('Let me know if you want more.'));
      expect(after.opening, isNot(contains('docs')));
    });

    test('a line that is bold from end to end leaves no marks', () {
      expect(
        leadReportView('Done.\n\n**Not verified: a phone.**').notVerified,
        'a phone.',
      );
      expect(
        leadReportView('Done.\n\n__Not done: the docs__').notDone,
        'the docs',
      );
      expect(
        leadReportView('Done.\n\n**Not done:** the **docs**').notDone,
        'the **docs**',
      );
    });

    test('a labelled list item stops at the next item', () {
      final view = leadReportView('- Not verified: the phone\n- Tests pass');
      expect(view.notVerified, 'the phone');
      expect(view.opening, '- Tests pass');
    });

    test('a fence in a value stays whole', () {
      final view = leadReportView(
        'Not verified:\n\n```\na\n\nb\n```\n\nThe rest.',
      );
      expect(view.notVerified, '```\na\n\nb\n```');
      expect(view.body, 'The rest.');
    });

    test('the body drops them all, the full text only those saying none', () {
      final view = leadReportView('Done.\n\nNot verified: iOS\nNot done: none');
      expect(view.body, 'Done.');
      expect(view.full, 'Done.\n\nNot verified: iOS');
    });

    test('a label inside a code fence is code', () {
      final view = leadReportView('Done.\n\n```\nNot done: x\n```');
      expect(view.notDone, isNull);
      expect(view.body, 'Done.\n\n```\nNot done: x\n```');
    });
  });

  group('the opening', () {
    test('takes whole blocks up to about its length', () {
      final report = 'First.\n\n$_long\n\nThird.';
      final view = leadReportView(report);
      expect(view.opening, 'First.');
      expect(view.full, report);
      expect(view.hasMore, isTrue);
    });

    test('is the first block however long that is', () {
      final view = leadReportView('$_long\n\nSecond.');
      expect(view.opening, _long);
      expect(view.hasMore, isTrue);
    });

    test('never stops inside a fence or a list', () {
      final fence = '```\n$_long\n\n$_long\n```';
      expect(leadReportView('$fence\n\nAfter.').opening, fence);
      final list = '- $_long\n\n- $_long\n\n  more';
      expect(leadReportView('$list\n\nAfter.').opening, list);
    });

    test('a heading alone takes the block after it', () {
      expect(
        leadReportView('## Result\n\n$_long\n\nThird.').opening,
        '## Result\n\n$_long',
      );
    });

    test('never ends with a heading cut from its text', () {
      for (final heading in ['## Checks', '**Checks**', '**Checks:**']) {
        final view = leadReportView('First.\n\n$heading\n\n$_long');
        expect(view.opening, 'First.', reason: heading);
        expect(view.hasMore, isTrue, reason: heading);
      }
      expect(
        leadReportView('First.\n\nAll **good**\n\n$_long').opening,
        'First.\n\nAll **good**',
      );
    });

    test('two headings on top take the text under them', () {
      expect(
        leadReportView('# Report\n\n## Result\n\n$_long\n\nLast.').opening,
        '# Report\n\n## Result\n\n$_long',
      );
    });

    test('ends where the detail starts, however short it is', () {
      for (final detail in [
        '**What changed**\n\n- one',
        '## Checks\n\nPassed.',
        '| a | b |\n|---|---|\n| 1 | 2 |',
        '```\nbun test\n```',
      ]) {
        final view = leadReportView('One.\n\nTwo.\n\n$detail');
        expect(view.opening, 'One.\n\nTwo.', reason: detail);
        expect(view.hasMore, isTrue, reason: detail);
      }
    });

    test('a short report is all opening', () {
      final view = leadReportView('One.\n\nTwo.');
      expect(view.opening, 'One.\n\nTwo.');
      expect(view.hasMore, isFalse);
    });

    test('is empty for a report that is only its closing lines', () {
      final view = leadReportView('Not verified: none\nNot done: the docs.');
      expect(view.opening, isEmpty);
      expect(view.hasMore, isFalse);
      expect(view.notDone, 'the docs.');
    });
  });
}
