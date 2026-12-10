// On a phone the commit controls dock at the bottom, where the thumb is, under
// a Changes / History switch; the History tab keeps the button and drops the
// box. The one-time swipe hint is wired from here, so its gates are pinned too.
import 'dart:async';

import 'package:antgrid/models/file_tree_models.dart';
import 'package:antgrid/providers/git_swipe_peek_seen.dart';
import 'package:antgrid/providers/providers.dart';
import 'package:antgrid/widgets/git_panel.dart';
import 'package:antgrid/widgets/workspace_tab_bar.dart';
import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/git_panel_harness.dart';

Map<String, Object?> _sync({int ahead = 0, int behind = 0}) => {
  'branch': 'main',
  'remote': 'origin',
  'remoteBranch': 'main',
  'ahead': ahead,
  'behind': behind,
  'hasUpstream': true,
  'hasRemote': true,
};

Map<String, Object?> _file(
  String path, {
  String status = 'M',
  bool staged = false,
}) => {'path': path, 'status': status, 'staged': staged};

CarbonSplitButton _split(WidgetTester tester) =>
    tester.widget<CarbonSplitButton>(find.byType(CarbonSplitButton));

Future<void> _desktop(Future<void> Function() body) async {
  debugDefaultTargetPlatformOverride = TargetPlatform.windows;
  try {
    await body();
  } finally {
    debugDefaultTargetPlatformOverride = null;
  }
}

/// Lets the hint run out so no timer outlives the tree.
Future<void> _settleHint(WidgetTester tester) async {
  await tester.pump(CarbonMotion.slow02 * 3);
  await tester.pumpAndSettle();
}

void main() {
  const width = 400.0;

  testWidgets('the message box sits under the switch, the button on the floor', (
    tester,
  ) async {
    await pumpGitPanel(
      tester,
      width: width,
      files: [_file('a.dart')],
      sync: _sync(),
    );
    final panel = tester.getRect(find.byType(GitPanel));
    expect(
      tester.getRect(find.byType(TextField)).top,
      greaterThan(tester.getRect(find.text('Changes 1')).bottom),
    );
    expect(
      tester.getRect(find.byType(CarbonSplitButton)).bottom,
      panel.bottom - CarbonSpacing.spacing03,
    );
  });

  // A guard: the order held before the dock existed and must keep holding.
  testWidgets('a conflict notice sits above the message box', (tester) async {
    await pumpGitPanel(
      tester,
      width: width,
      files: [_file('a.dart', status: '!')],
      sync: _sync(),
    );
    expect(
      tester.getRect(find.text('1 conflict')).bottom,
      lessThanOrEqualTo(tester.getRect(find.byType(TextField)).top),
    );
  });

  testWidgets('the switch counts the changes', (tester) async {
    await pumpGitPanel(
      tester,
      width: width,
      files: [_file('a.dart')],
      sync: _sync(),
    );
    expect(find.text('Changes 1'), findsOneWidget);
    expect(find.text('Changes · 1'), findsNothing);
  });

  testWidgets('History has no box and only its own switch segment', (
    tester,
  ) async {
    await pumpGitPanel(
      tester,
      width: width,
      files: [_file('a.dart')],
      sync: _sync(),
    );
    await tester.tap(find.text('History'));
    await tester.pumpAndSettle();
    expect(find.byType(TextField), findsNothing);
    expect(find.text('History'), findsOneWidget);
    expect(find.text('Commit all'), findsOneWidget);
    expect(_split(tester).trailingLabel, '1');
  });

  testWidgets('Commit all on History with no message goes to the box', (
    tester,
  ) async {
    final h = await pumpGitPanel(
      tester,
      width: width,
      files: [_file('a.dart')],
      sync: _sync(),
    );
    await tester.tap(find.text('History'));
    await tester.pumpAndSettle();
    expect(find.text('a.dart').hitTestable(), findsNothing);
    await tester.tap(find.text('Commit all'));
    await tester.pumpAndSettle();

    expect(find.text('a.dart').hitTestable(), findsOneWidget);
    expect(find.byType(TextField), findsOneWidget);
    expect(
      tester.widget<EditableText>(find.byType(EditableText)).focusNode.hasFocus,
      isTrue,
    );
    expect(h.sent('git:stage'), isNull);
    expect(h.sent('git:commit'), isNull);
  });

  testWidgets('a clean tree that is ahead docks Push 2 and nothing else', (
    tester,
  ) async {
    await pumpGitPanel(tester, width: width, sync: _sync(ahead: 2));
    expect(find.byType(TextField), findsNothing);
    expect(_split(tester).label, 'Push');
    expect(_split(tester).trailingLabel, '2');
    expect(find.textContaining('Changes'), findsNothing);
    expect(
      tester.getRect(find.byType(CarbonSplitButton)).bottom,
      tester.getRect(find.byType(GitPanel)).bottom - CarbonSpacing.spacing03,
    );
  });

  testWidgets('a wide touch pane keeps the composer under the header', (
    tester,
  ) async {
    await pumpGitPanel(
      tester,
      width: 800,
      files: [_file('a.dart')],
      sync: _sync(),
    );
    final header = tester.getRect(find.text('main'));
    final box = tester.getRect(find.byType(TextField));
    expect(box.top, greaterThan(header.bottom));
    expect(box.top, lessThan(tester.getRect(find.text('a.dart')).top));
    expect(
      tester.getRect(find.byType(CarbonSplitButton)).top,
      lessThan(tester.getRect(find.text('a.dart')).top),
    );
  });

  testWidgets('a narrow mouse pane keeps the stacked column', (tester) async {
    await _desktop(() async {
      await pumpGitPanel(
        tester,
        width: width,
        files: [_file('a.dart')],
        sync: _sync(),
      );
      expect(find.text('Changes 1'), findsNothing);
      expect(find.text('History'), findsOneWidget);
      final split = tester.getRect(find.byType(CarbonSplitButton));
      expect(split.bottom, lessThan(tester.getRect(find.text('History')).top));
      expect(
        tester.getRect(find.byType(TextField)).top,
        lessThan(tester.getRect(find.text('a.dart')).top),
      );
    });
  });

  testWidgets('a clean tree level with upstream docks a dead Commit with Pull', (
    tester,
  ) async {
    await pumpGitPanel(tester, width: width, sync: _sync());
    final split = _split(tester);
    expect(split.label, 'Commit');
    expect(split.onPressed, isNull);
    final pull = split.entries.whereType<CarbonMenuItem>().singleWhere(
      (e) => e.label == 'Pull',
    );
    expect(pull.onPressed, isNotNull);
    expect(
      tester.getRect(find.byType(CarbonSplitButton)).bottom,
      tester.getRect(find.byType(GitPanel)).bottom - CarbonSpacing.spacing03,
    );
  });

  testWidgets('the dock targets are at least 44 tall', (tester) async {
    await pumpGitPanel(
      tester,
      width: width,
      files: [_file('a.dart')],
      sync: _sync(),
    );
    final buttons = find.descendant(
      of: find.byType(CarbonSplitButton),
      matching: find.byType(CarbonButton),
    );
    expect(buttons, findsWidgets);
    for (final b in buttons.evaluate()) {
      expect(tester.getSize(find.byWidget(b.widget)).height, greaterThanOrEqualTo(44));
    }
  });

  testWidgets('Staged and Changes still fold on a phone', (tester) async {
    await pumpGitPanel(
      tester,
      width: width,
      files: [_file('a.dart', staged: true), _file('b.dart')],
      sync: _sync(),
    );
    expect(find.text('a.dart'), findsOneWidget);
    await tester.tap(find.text('Staged'));
    await tester.pumpAndSettle();
    expect(find.text('a.dart'), findsNothing);
    expect(find.text('b.dart'), findsOneWidget);
  });

  testWidgets('the composer holds its place while the tree loads', (
    tester,
  ) async {
    final tree = StreamController<FileTreeState>();
    addTearDown(tree.close);
    await pumpGitPanel(
      tester,
      width: width,
      overrides: [fileTreeStateProvider.overrideWith((ref) => tree.stream)],
    );
    expect(find.text('Loading changes…'), findsOneWidget);
    final loading = tester.getRect(find.byType(CarbonSplitButton));
    expect(
      loading.bottom,
      tester.getRect(find.byType(GitPanel)).bottom - CarbonSpacing.spacing03,
    );

    tree.add(const FileTreeState());
    await tester.pump();
    expect(find.text('Loading changes…'), findsNothing);
    expect(tester.getRect(find.byType(CarbonSplitButton)), loading);
  });

  group('swipe hint', () {
    testWidgets('an unseen hint opens the first row on Changes, once', (
      tester,
    ) async {
      final h = await pumpGitPanel(
        tester,
        width: width,
        peekSeen: false,
        files: [_file('a.dart'), _file('b.dart')],
        sync: _sync(),
      );
      await tester.pump();
      await tester.pump(CarbonMotion.moderate01);
      expect(find.text('Stage'), findsOneWidget);
      expect(h.container.read(gitSwipePeekSeenProvider).value, isTrue);
      await _settleHint(tester);
      expect(find.text('Stage'), findsNothing);
    });

    testWidgets('it waits for the Changes tab', (tester) async {
      final h = await pumpGitPanel(
        tester,
        width: width,
        peekSeen: false,
        sync: _sync(),
      );
      // Clean tree: History is showing when the first change arrives.
      await h.emit('git:status', {
        'files': [_file('a.dart')],
      });
      await tester.pump();
      await tester.pump(CarbonMotion.moderate01);
      expect(find.text('Stage'), findsNothing);
      expect(await h.container.read(gitSwipePeekSeenProvider.future), isFalse);

      await tester.tap(find.text('Changes 1'));
      // One frame to show the tab, one for the hint to find its row.
      await tester.pump();
      await tester.pump();
      await tester.pump(CarbonMotion.moderate01);
      expect(find.text('Stage'), findsOneWidget);
      await _settleHint(tester);
    });

    testWidgets('it stays quiet off the Git tab', (tester) async {
      final h = await pumpGitPanel(
        tester,
        width: width,
        peekSeen: false,
        view: WorkspaceView.files,
        files: [_file('a.dart')],
        sync: _sync(),
      );
      await tester.pump(CarbonMotion.moderate01);
      expect(find.text('Stage'), findsNothing);
      expect(await h.container.read(gitSwipePeekSeenProvider.future), isFalse);
    });

    testWidgets('it stays quiet where there is no swipe', (tester) async {
      await _desktop(() async {
        final h = await pumpGitPanel(
          tester,
          width: width,
          peekSeen: false,
          files: [_file('a.dart')],
          sync: _sync(),
        );
        await tester.pump(CarbonMotion.moderate01);
        expect(find.text('Stage'), findsNothing);
        expect(await h.container.read(gitSwipePeekSeenProvider.future), isFalse);
      });
    });

    testWidgets('a seen hint never plays', (tester) async {
      await pumpGitPanel(
        tester,
        width: width,
        files: [_file('a.dart')],
        sync: _sync(),
      );
      await tester.pump(CarbonMotion.moderate01);
      expect(find.text('Stage'), findsNothing);
    });
  });
}
