// The Git tab leads with ONE split button whose label is the next thing to do,
// and "Commit all" stages before it commits. These pin what each path sends,
// in what order, and the questions asked on the way.
import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter_test/flutter_test.dart';

import '../helpers/carbon_guard.dart';
import '../helpers/git_panel_harness.dart';

Map<String, Object?> _sync({
  int ahead = 0,
  int behind = 0,
  bool hasUpstream = true,
}) => {
  'branch': 'main',
  'remote': 'origin',
  'remoteBranch': 'main',
  'ahead': ahead,
  'behind': behind,
  'hasUpstream': hasUpstream,
  'hasRemote': true,
};

Map<String, Object?> _file(
  String path, {
  String status = 'M',
  bool staged = false,
}) => {'path': path, 'status': status, 'staged': staged};

/// The header's unpushed count: a labelled readout, never a control.
Finder _notPushed(String label) => find.byWidgetPredicate(
  (w) => w is Semantics && w.properties.label == label,
  description: 'Semantics "$label"',
);

Finder _trigger() => find
    .descendant(
      of: find.byType(CarbonSplitButton),
      matching: find.byType(CarbonButton),
    )
    .last;

CarbonSplitButton _split(WidgetTester tester) =>
    tester.widget<CarbonSplitButton>(find.byType(CarbonSplitButton));

CarbonMenuItem _item(WidgetTester tester, String label) => _split(tester)
    .entries
    .whereType<CarbonMenuItem>()
    .singleWhere((e) => e.label == label);

Future<void> _openMenu(WidgetTester tester) async {
  await tester.tap(_trigger());
  await tester.pumpAndSettle();
}

Future<void> _desktop(Future<void> Function() body) async {
  debugDefaultTargetPlatformOverride = TargetPlatform.windows;
  try {
    await body();
  } finally {
    debugDefaultTargetPlatformOverride = null;
  }
}

void main() {
  testWidgets('Commit all stages the unstaged path, then commits', (
    tester,
  ) async {
    final h = await pumpGitPanel(tester, files: [_file('a.dart')]);
    expect(find.text('Commit all'), findsOneWidget);

    await tester.enterText(find.byType(TextField), 'fix: it');
    await tester.tap(find.text('Commit all'));
    await tester.pump();
    expect(h.sent('git:stage')?['files'], ['a.dart']);
    expect(h.sent('git:commit'), isNull);

    await h.finishStage(files: ['a.dart']);
    expect(h.sent('git:commit')?['message'], 'fix: it');
    await h.finishCommit();
    expect(tester.widget<TextField>(find.byType(TextField)).controller!.text, '');
  });

  group('new files', () {
    final files = [_file('a.dart'), _file('scratch.log', status: 'U')];

    Future<GitPanelHarness> open(WidgetTester tester) async {
      final h = await pumpGitPanel(tester, files: files);
      await tester.enterText(find.byType(TextField), 'msg');
      await tester.tap(find.text('Commit all'));
      await tester.pumpAndSettle();
      expect(find.text('Include 1 new file?'), findsOneWidget);
      return h;
    }

    testWidgets('Commit edits only stages the tracked path alone', (
      tester,
    ) async {
      final h = await open(tester);
      await tester.tap(find.text('Commit edits only'));
      // pump, not settle: the busy spinner never stops animating.
      await tester.pump();
      await tester.pump();
      expect(h.sent('git:stage')?['files'], ['a.dart']);
      await h.finishStage(files: ['a.dart']);
      await h.finishCommit();
    });

    testWidgets('Include and commit stages both', (tester) async {
      final h = await open(tester);
      await tester.tap(find.text('Include and commit'));
      // pump, not settle: the busy spinner never stops animating.
      await tester.pump();
      await tester.pump();
      expect(h.sent('git:stage')?['files'], ['a.dart', 'scratch.log']);
      await h.finishStage(files: ['a.dart', 'scratch.log']);
      await h.finishCommit();
    });

    testWidgets('closing the dialog sends nothing', (tester) async {
      final h = await open(tester);
      await tester.tapAt(const Offset(4, 4));
      await tester.pumpAndSettle();
      expect(h.sent('git:stage'), isNull);
      expect(h.sent('git:commit'), isNull);
    });

    testWidgets('a file that vanished while asking is not staged', (
      tester,
    ) async {
      final h = await open(tester);
      await h.emit('git:status', {
        'files': [_file('a.dart')],
      });
      await tester.pump();
      await tester.tap(find.text('Include and commit'));
      // pump, not settle: the busy spinner never stops animating.
      await tester.pump();
      await tester.pump();
      expect(h.sent('git:stage')?['files'], ['a.dart']);
      await h.finishStage(files: ['a.dart']);
      await h.finishCommit();
    });
  });

  testWidgets('all-untracked changes offer Cancel, not edits only', (
    tester,
  ) async {
    final h = await pumpGitPanel(
      tester,
      files: [_file('new.dart', status: 'U')],
    );
    await tester.enterText(find.byType(TextField), 'msg');
    await tester.tap(find.text('Commit all'));
    await tester.pumpAndSettle();
    expect(find.text('Cancel'), findsOneWidget);
    expect(find.text('Commit edits only'), findsNothing);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(h.sent('git:stage'), isNull);
  });

  testWidgets('an empty message focuses the box and sends nothing', (
    tester,
  ) async {
    final h = await pumpGitPanel(tester, files: [_file('a.dart')]);
    await tester.tap(find.text('Commit all'));
    await tester.pump();
    expect(h.sent('git:stage'), isNull);
    expect(h.sent('git:commit'), isNull);
    expect(
      tester.widget<TextField>(find.byType(TextField)).focusNode!.hasFocus,
      isTrue,
    );
  });

  testWidgets('Ctrl+Enter with nothing staged runs Commit all', (tester) async {
    await _desktop(() async {
      final h = await pumpGitPanel(tester, files: [_file('a.dart')]);
      await tester.enterText(find.byType(TextField), 'feat: key');
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pump();
      expect(h.sent('git:stage')?['files'], ['a.dart']);
      await h.finishStage(files: ['a.dart']);
      await h.finishCommit();
    });
  });

  group('header', () {
    testWidgets('ahead shows as a plain count that pushes nothing', (
      tester,
    ) async {
      final h = await pumpGitPanel(
        tester,
        files: [_file('a.dart', staged: true)],
        sync: _sync(ahead: 2),
      );
      expect(find.text('Commit'), findsOneWidget);
      expect(_notPushed('2 commits not pushed'), findsOneWidget);
      expect(h.action('2 commits not pushed'), findsNothing);
      await tester.tap(find.text('2'), warnIfMissed: false);
      await tester.pump();
      expect(h.sent('git:sync'), isNull);
    });

    testWidgets('one unpushed commit is singular', (tester) async {
      await pumpGitPanel(
        tester,
        files: [_file('a.dart', staged: true)],
        sync: _sync(ahead: 1),
      );
      expect(_notPushed('1 commit not pushed'), findsOneWidget);
    });

    testWidgets('a clean tree that is ahead has no arrow, only Push 2', (
      tester,
    ) async {
      await pumpGitPanel(tester, sync: _sync(ahead: 2));
      expect(
        find.descendant(
          of: find.byType(CarbonSplitButton),
          matching: find.text('Push'),
        ),
        findsOneWidget,
      );
      expect(find.text('Pull'), findsNothing);
      expect(_notPushed('2 commits not pushed'), findsNothing);
    });

    testWidgets('behind keeps the count and holds Push back', (tester) async {
      final h = await pumpGitPanel(
        tester,
        files: [_file('a.dart', staged: true)],
        sync: _sync(ahead: 2, behind: 1),
      );
      expect(_notPushed('2 commits not pushed'), findsOneWidget);
      expect(h.action('2 commits not pushed'), findsNothing);
      await _openMenu(tester);
      await tester.tap(find.text('Push'), warnIfMissed: false);
      await tester.pumpAndSettle();
      expect(h.sent('git:sync'), isNull);
      expect(_item(tester, 'Push').onPressed, isNull);
      expect(_item(tester, 'Push').disabledReason, 'Pull first');
    });
  });

  group('menu', () {
    testWidgets('lists all five commands', (tester) async {
      await pumpGitPanel(tester, files: [_file('a.dart')], sync: _sync());
      await _openMenu(tester);
      for (final label in [
        'Push',
        'Pull',
        'Commit and push',
        'Stage all',
        'Publish branch',
      ]) {
        expect(find.text(label), findsOneWidget, reason: label);
      }
    });

    testWidgets('behind and clean: only what applies is live', (tester) async {
      final h = await pumpGitPanel(tester, sync: _sync(ahead: 1, behind: 1));
      expect(find.text('Pull'), findsOneWidget);
      await _openMenu(tester);
      await tester.tap(find.text('Commit and push'), warnIfMissed: false);
      await tester.tap(find.text('Stage all'), warnIfMissed: false);
      await tester.pumpAndSettle();
      expect(h.sentTypes.where((t) => t == 'git:stage'), isEmpty);
      await tester.tap(find.text('Push'), warnIfMissed: false);
      await tester.pumpAndSettle();
      expect(h.sent('git:sync'), isNull);
      expect(_item(tester, 'Commit and push').onPressed, isNull);
      expect(_item(tester, 'Commit and push').disabledReason,
          'Nothing to commit');
      expect(_item(tester, 'Stage all').onPressed, isNull);
      expect(_item(tester, 'Stage all').disabledReason, 'Nothing to stage');
      expect(_item(tester, 'Push').disabledReason, 'Pull first');
    });

    testWidgets('Stage all asks before staging an unresolved conflict', (
      tester,
    ) async {
      final h = await pumpGitPanel(
        tester,
        files: [_file('a.dart', status: '!')],
        sync: _sync(),
      );
      await _openMenu(tester);
      await tester.tap(find.text('Stage all'));
      await tester.pumpAndSettle();
      expect(find.text('Stage merge conflicts'), findsOneWidget);
      expect(h.sent('git:stage'), isNull);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
    });

    testWidgets('Commit and push pushes after the commit lands', (
      tester,
    ) async {
      final h = await pumpGitPanel(
        tester,
        files: [_file('a.dart', staged: true)],
        sync: _sync(),
      );
      await tester.enterText(find.byType(TextField), 'msg');
      await _openMenu(tester);
      await tester.tap(find.text('Commit and push'));
      // pump, not settle: the busy spinner never stops animating.
      await tester.pump();
      expect(h.sent('git:commit')?['message'], 'msg');
      expect(h.sent('git:sync'), isNull);
      await h.finishCommit();
      expect(h.sent('git:sync')?['op'], 'push');
      await h.finishSync('push');
    });

    testWidgets('Commit and push still pushes when the composer unmounts', (
      tester,
    ) async {
      final h = await pumpGitPanel(
        tester,
        files: [_file('a.dart', staged: true)],
        sync: _sync(),
      );
      await tester.enterText(find.byType(TextField), 'msg');
      await _openMenu(tester);
      await tester.tap(find.text('Commit and push'));
      // pump, not settle: the busy spinner never stops animating.
      await tester.pump();
      // A compact-width diff replaces the whole column, composer included.
      await tester.tap(find.text('a.dart'));
      await tester.pump();
      expect(find.byType(CarbonSplitButton), findsNothing);
      await h.finishCommit();
      expect(h.sent('git:sync')?['op'], 'push');
      await h.finishSync('push');
      await tester.pump(const Duration(seconds: 20)); // the diff request's timeout
    });

    testWidgets('a refused commit is not followed by a push', (tester) async {
      final h = await pumpGitPanel(
        tester,
        files: [_file('a.dart', staged: true)],
        sync: _sync(),
      );
      await tester.enterText(find.byType(TextField), 'msg');
      await _openMenu(tester);
      await tester.tap(find.text('Commit and push'));
      // pump, not settle: the busy spinner never stops animating.
      await tester.pump();
      await h.finishCommit(success: false);
      expect(h.sent('git:sync'), isNull);
    });
  });

  group('busy', () {
    testWidgets('committing disables the primary and the sync commands', (
      tester,
    ) async {
      final h = await pumpGitPanel(
        tester,
        files: [_file('a.dart', staged: true)],
        sync: _sync(ahead: 1),
      );
      await tester.enterText(find.byType(TextField), 'msg');
      await tester.tap(find.text('Commit'));
      await tester.pump();
      expect(find.text('Committing…'), findsOneWidget);
      expect(find.byType(CarbonSpinner), findsOneWidget);
      await tester.tap(find.text('Committing…'), warnIfMissed: false);
      await tester.pump();
      expect(h.sent('git:sync'), isNull);
      expect(h.sentTypes.where((t) => t == 'git:commit'), hasLength(1));
      expect(_split(tester).onPressed, isNotNull);
      expect(_split(tester).busy, isTrue);
      expect(_split(tester).trailingLabel, '');
      // Painted, not just laid out: a hidden label would still be found.
      expect(
        find.ancestor(
          of: find.text('Committing…'),
          matching: find.byWidgetPredicate(
            (w) => w is Visibility && !w.visible,
          ),
        ),
        findsNothing,
      );
      // The trigger is dead while busy, so no menu can start a second op.
      final trigger = tester.widget<CarbonButton>(_trigger());
      expect(trigger.onPressed, isNull);
      for (final l in ['Push', 'Pull', 'Commit and push']) {
        expect(_item(tester, l).onPressed, isNull, reason: l);
      }
      await h.finishCommit();
    });

    testWidgets('pushing reads Pushing…', (tester) async {
      final h = await pumpGitPanel(tester, sync: _sync(ahead: 1));
      await tester.tap(find.text('Push'));
      await tester.pump();
      expect(find.text('Pushing…'), findsOneWidget);
      await h.finishSync('push');
    });
  });

  group('the split button', () {
    testWidgets('keeps the count in the trailing slot, not the label', (
      tester,
    ) async {
      await pumpGitPanel(
        tester,
        files: [_file('a.dart', staged: true), _file('b.dart', staged: true)],
        sync: _sync(),
      );
      final split = _split(tester);
      expect(split.label, 'Commit');
      expect(split.trailingLabel, '2');
      expect(find.bySemanticsLabel('Commit, 2'), findsOneWidget);
    });

    testWidgets('fills the column however wide it is', (tester) async {
      await pumpGitPanel(
        tester,
        width: 300,
        files: [_file('a.dart', staged: true)],
        sync: _sync(),
      );
      expect(_split(tester).expand, isTrue);
      final box = tester.getRect(find.byType(CarbonSplitButton));
      final field = tester.getRect(find.byType(CarbonTextInput));
      expect(box.width, field.width);
    });

    testWidgets('a clean level branch keeps a dead Commit and a live Pull', (
      tester,
    ) async {
      await pumpGitPanel(tester, sync: _sync());
      final split = _split(tester);
      expect(split.label, 'Commit');
      expect(split.onPressed, isNull);
      expect(split.trailingLabel, isNull);
      expect(_item(tester, 'Pull').onPressed, isNotNull);
      expect(_item(tester, 'Push').disabledReason, 'Nothing to push');
    });

    testWidgets('a conflict leaves Commit dead and the menu live', (
      tester,
    ) async {
      await pumpGitPanel(
        tester,
        files: [_file('a.dart', status: '!')],
        sync: _sync(),
      );
      expect(_split(tester).onPressed, isNull);
      expect(tester.widget<CarbonButton>(_trigger()).onPressed, isNotNull);
    });

    testWidgets('busy shows the spinner and kills the trigger', (tester) async {
      final h = await pumpGitPanel(tester, sync: _sync(ahead: 1));
      await tester.tap(find.text('Push'));
      await tester.pump();
      expect(_split(tester).busy, isTrue);
      expect(_split(tester).trailingLabel, '');
      expect(tester.widget<CarbonButton>(_trigger()).onPressed, isNull);
      await h.finishSync('push');
    });
  });

  for (final width in [260.0, 300.0]) {
    testWidgets('Commit all 12 fits a $width wide column', (tester) async {
      await pumpGitPanel(
        tester,
        width: width,
        files: [for (var i = 0; i < 12; i++) _file('f$i.dart')],
        sync: _sync(ahead: 1),
      );
      expect(find.text('Commit all'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }

  for (final platform in [TargetPlatform.android, TargetPlatform.windows]) {
    testWidgets('the menu and the dialog build no Ab widget '
        '(${platform.name})', (tester) async {
      debugDefaultTargetPlatformOverride = platform;
      try {
        await pumpGitPanel(
          tester,
          files: [_file('a.dart'), _file('b.log', status: 'U')],
          sync: _sync(),
        );
        await _openMenu(tester);
        expect(abWidgetsInScope(tester), isEmpty);
        await tester.tapAt(const Offset(4, 4));
        await tester.pumpAndSettle();

        await tester.enterText(find.byType(TextField), 'msg');
        await tester.tap(find.text('Commit all'));
        await tester.pumpAndSettle();
        expect(find.text('Include 1 new file?'), findsOneWidget);
        expect(abWidgetsInScope(tester), isEmpty);
        await tester.tapAt(const Offset(4, 4));
        await tester.pumpAndSettle();
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    });
  }
}
