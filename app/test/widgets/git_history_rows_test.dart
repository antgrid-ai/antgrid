// History rows are one quiet line each: subject, an unpushed dot, an author
// tag only for someone else, and a short age; the sha and date appear only
// once a commit is opened.
import 'package:antgrid/widgets/git_change_list.dart';
import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/git_panel_harness.dart';

const _subjectA = 'Fix the thing that was broken';
const _subjectB = 'Add the other thing';
const _subjectC = 'Bump dependencies';

List<Map<String, Object?>> _commits() => [
  logEntry(
    sha: 'aaaaaaa1111',
    subject: _subjectA,
    age: const Duration(days: 62),
  ),
  logEntry(
    sha: 'bbbbbbb2222',
    subject: _subjectB,
    age: const Duration(days: 63),
  ),
  logEntry(
    sha: 'ccccccc3333',
    subject: _subjectC,
    author: 'dependabot',
    email: 'bot@example.com',
    age: const Duration(days: 64),
  ),
];

const _identity = {'userName': 'Ada', 'userEmail': 'ada@example.com'};

void main() {
  Future<GitPanelHarness> pump(
    WidgetTester tester, {
    Map<String, Object?>? sync,
    bool hasMore = true,
    List<Map<String, Object?>>? commits,
  }) => pumpGitPanel(
    tester,
    width: 900,
    commits: commits ?? _commits(),
    hasMore: hasMore,
    sync: sync,
  );

  Future<void> desktop(
    WidgetTester tester,
    Future<void> Function() body,
  ) async {
    try {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      await body();
      await tester.pumpWidget(const SizedBox());
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  }

  testWidgets('a collapsed commit shows subject and age; opening it unwraps '
      'the subject and adds the sha and date', (tester) async {
    await desktop(tester, () async {
      final h = await pump(tester);
      expect(find.text(_subjectA), findsOneWidget);
      expect(find.text('2 mo'), findsWidgets);
      expect(find.textContaining('aaaaaaa'), findsNothing);

      await tester.tap(find.text(_subjectA));
      await tester.pump();

      expect(find.textContaining('aaaaaaa'), findsOneWidget);
      expect(find.textContaining('\u00b7'), findsOneWidget);
      expect(find.text(_subjectA), findsOneWidget);
      final text = tester.widget<Text>(find.text(_subjectA));
      expect(text.maxLines, isNull);

      await h.answerCommitFiles('aaaaaaa1111', const []);
    });
  });

  testWidgets('history rows carry no disclosure chevron', (tester) async {
    await desktop(tester, () async {
      await pump(tester);
      final chevron = find.byWidgetPredicate(
        (w) => w is CarbonIcon && w.icon == CarbonIcons.chevronRight,
      );
      expect(find.text(_subjectA), findsOneWidget);
      expect(
        find.descendant(of: find.byType(SliverList), matching: chevron),
        findsNothing,
      );
    });
  });

  testWidgets('the first `ahead` commits are marked not pushed, once each', (
    tester,
  ) async {
    final handle = tester.ensureSemantics();
    await desktop(tester, () async {
      await pump(
        tester,
        sync: {
          'branch': 'main',
          'hasUpstream': true,
          'hasRemote': true,
          'ahead': 2,
          'behind': 0,
          'unpushed': ['aaaaaaa1111', 'bbbbbbb2222'],
          ..._identity,
        },
      );
      final marked = find.bySemanticsLabel(RegExp('not pushed'));
      expect(marked, findsNWidgets(2));
      for (final subject in [_subjectA, _subjectB]) {
        final label = find.bySemanticsLabel(RegExp('^$subject, not pushed'));
        expect(label, findsOneWidget);
      }
      expect(
        find.bySemanticsLabel(RegExp('$_subjectC, not pushed')),
        findsNothing,
      );
      expect(find.bySemanticsLabel(RegExp(_subjectA)), findsOneWidget);
    });
    handle.dispose();
  });

  testWidgets('guard: a renamed file in an opened commit shows its old path', (
    tester,
  ) async {
    await desktop(tester, () async {
      final h = await pump(tester);
      await tester.tap(find.text(_subjectA));
      await tester.pump();
      await h.answerCommitFiles('aaaaaaa1111', [
        {
          'path': 'lib/new_name.dart',
          'oldPath': 'lib/old_name.dart',
          'status': 'R',
          'additions': 0,
          'deletions': 0,
        },
      ]);
      expect(find.text('lib/old_name.dart'), findsOneWidget);
    });
  });

  testWidgets('opened commit files are GitFileRows, not contained-list rows', (
    tester,
  ) async {
    await desktop(tester, () async {
      final h = await pump(tester);
      await tester.tap(find.text(_subjectA));
      await tester.pump();
      await h.answerCommitFiles('aaaaaaa1111', [
        {
          'path': 'lib/a.dart',
          'status': 'M',
          'additions': 3,
          'deletions': 1,
        },
      ]);
      final row = find.byType(GitFileRow);
      expect(row, findsOneWidget);
      expect(find.byType(CarbonContainedListRow), findsNothing);
    });
  });

  testWidgets('only a commit by someone else carries an author tag', (
    tester,
  ) async {
    await desktop(tester, () async {
      await pump(tester, sync: {..._identity, 'branch': 'main'});
      final tag = find.byType(CarbonTag);
      expect(tag, findsOneWidget);
      expect(find.widgetWithText(CarbonTag, 'dependabot'), findsOneWidget);
      expect(find.text('Ada'), findsNothing);
    });
  });

  testWidgets('guard: no author tag without a known identity', (tester) async {
    await desktop(tester, () async {
      await pump(tester);
      expect(find.byType(CarbonTag), findsNothing);
    });
  });

  testWidgets('the list ends without a "No more commits" line', (tester) async {
    await desktop(tester, () async {
      await pump(tester, hasMore: false);
      expect(find.text('No more commits'), findsNothing);
    });
  });
}
