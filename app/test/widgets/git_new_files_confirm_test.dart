import 'dart:async';

import 'package:antgrid/design/ab_carbon.dart';
import 'package:antgrid/design/ab_theme.dart';
import 'package:antgrid/models/ab_message.dart' show GitFileStatusEntry;
import 'package:antgrid/widgets/git_new_files_confirm.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

List<GitFileStatusEntry> _files(int n) => [
  for (var i = 0; i < n; i++)
    GitFileStatusEntry(
      path: 'logs/f$i.log',
      status: 'U',
      staged: false,
      additions: i + 1,
    ),
];

Future<void> _settle(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 600));
}

Future<void> _mount(WidgetTester tester) async {
  tester.view.physicalSize = const Size(800, 900);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      theme: buildAbTheme(),
      home: const Scaffold(body: AbCarbonScope(child: SizedBox.expand())),
    ),
  );
}

void main() {
  late GitNewFilesChoice? result;
  var closed = false;

  Future<void> ask(
    WidgetTester tester, {
    required int count,
    required bool hasEdits,
  }) async {
    result = null;
    closed = false;
    await _mount(tester);
    final context = tester.element(find.byType(SizedBox).first);
    unawaited(
      confirmIncludeNewFiles(
        context,
        untracked: _files(count),
        hasEdits: hasEdits,
      ).then((v) {
        result = v;
        closed = true;
      }),
    );
    await _settle(tester);
  }

  testWidgets('Include and commit answers includeAll', (tester) async {
    await ask(tester, count: 2, hasEdits: true);
    await tester.tap(find.text('Include and commit'));
    await _settle(tester);
    expect(closed, isTrue);
    expect(result, GitNewFilesChoice.includeAll);
  });

  testWidgets('Commit edits only answers editsOnly', (tester) async {
    await ask(tester, count: 2, hasEdits: true);
    await tester.tap(find.text('Commit edits only'));
    await _settle(tester);
    expect(result, GitNewFilesChoice.editsOnly);
  });

  testWidgets('Cancel (no edits) answers null', (tester) async {
    await ask(tester, count: 1, hasEdits: false);
    expect(find.text('Commit edits only'), findsNothing);
    await tester.tap(find.text('Cancel'));
    await _settle(tester);
    expect(closed, isTrue);
    expect(result, isNull);
  });

  testWidgets('the barrier answers null', (tester) async {
    await ask(tester, count: 1, hasEdits: true);
    await tester.tapAt(const Offset(4, 4));
    await _settle(tester);
    expect(closed, isTrue);
    expect(result, isNull);
  });

  testWidgets('more than five files overflow into "and K more"', (
    tester,
  ) async {
    await ask(tester, count: 8, hasEdits: true);
    expect(find.text('f4.log  logs'), findsOneWidget);
    expect(find.text('f5.log  logs'), findsNothing);
    expect(find.text('and 3 more'), findsOneWidget);
    await tester.tap(find.text('Commit edits only'));
    await _settle(tester);
  });

  testWidgets('Cancel beside edits commits nothing', (tester) async {
    await ask(tester, count: 2, hasEdits: true);
    await tester.tap(find.text('Cancel'));
    await _settle(tester);
    expect(closed, isTrue);
    expect(result, isNull);
  });
}
