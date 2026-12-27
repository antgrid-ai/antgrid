// Pins the conflict-first ordering a top-down read depends on and which
// affordance each input device gets: hover buttons on desktop; on touch a
// persistent menu button, with the swipe tray and long press as shortcuts.
import 'package:antgrid/design/ab_carbon.dart';
import 'package:antgrid/models/ab_message.dart';
import 'package:antgrid/models/git_status_index.dart';
import 'package:antgrid/widgets/carbon_diff_stat.dart';
import 'package:antgrid/widgets/carbon_status_dot.dart';
import 'package:antgrid/widgets/git_change_list.dart';
import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter_test/flutter_test.dart';

import '../helpers/carbon_fonts.dart';
import '../helpers/hover.dart';

void main() {
  Finder action(String label) => find.byWidgetPredicate(
    (w) => w is CarbonButton && (w.semanticLabel ?? w.label) == label,
    description: 'CarbonButton "$label"',
  );

  Future<void> pumpGroup(
    WidgetTester tester,
    List<GitFileStatusEntry> entries, {
    List<String>? staged,
    List<String>? discarded,
    List<String>? resolved,
    List<String>? unstaged,
    List<String>? opened,
    Widget Function(Widget list)? wrap,
    bool peekFirstRow = false,
    VoidCallback? onPeeked,
    bool reducedMotion = false,
  }) async {
    final list = AbCarbonScope(
      child: CustomScrollView(
        slivers: [
          GitChangeGroupSliver(
            index: GitStatusIndex(entries),
            selectedPath: null,
            onOpen: (p) => opened?.add(p),
            onStage: (p) => staged?.add(p),
            onUnstage: (p) => unstaged?.add(p),
            onDiscard: (p) => discarded?.add(p),
            onResolve: (p) => resolved?.add(p),
            peekFirstRow: peekFirstRow,
            onPeeked: onPeeked,
          ),
        ],
      ),
    );
    final body = Scaffold(body: wrap == null ? list : wrap(list));
    await tester.pumpWidget(
      MaterialApp(
        home: reducedMotion
            ? MediaQuery(
                data: const MediaQueryData(disableAnimations: true),
                child: body,
              )
            : body,
      ),
    );
    await tester.pump();
  }

  Future<void> onDesktop(Future<void> Function() body) async {
    try {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      await body();
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  }

  const entries = [
    GitFileStatusEntry(path: 'b.dart', status: 'M', staged: false),
    GitFileStatusEntry(path: 'A.dart', status: 'M', staged: false),
    GitFileStatusEntry(path: 'lib/z.dart', status: 'A', staged: false),
    GitFileStatusEntry(path: 'c.dart', status: '!', staged: false),
  ];

  testWidgets('conflicts sort first, the rest case-insensitively by path', (
    tester,
  ) async {
    await pumpGroup(tester, entries);

    final order = [
      for (final p in ['c.dart', 'A.dart', 'b.dart', 'lib/z.dart'])
        tester.getTopLeft(find.byKey(ValueKey(p))).dy,
    ];
    expect(order, [...order]..sort());
    expect(order.toSet(), hasLength(4));

    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a desktop row stages and discards from its hover buttons', (
    tester,
  ) async {
    await onDesktop(() async {
      final staged = <String>[];
      final discarded = <String>[];
      await pumpGroup(
        tester,
        const [GitFileStatusEntry(path: 'a.dart', status: 'M', staged: false)],
        staged: staged,
        discarded: discarded,
      );

      await hoverRow(tester, find.byKey(const ValueKey('a.dart')));
      await tester.tap(action('Stage changes'));
      await tester.pump();
      await tester.tap(action('Discard changes'));
      await tester.pump();

      expect(staged, ['a.dart']);
      expect(discarded, ['a.dart']);

      await tester.pumpWidget(const SizedBox());
    });
  });

  testWidgets('a conflict row offers only Resolve', (tester) async {
    await onDesktop(() async {
      await pumpGroup(tester, const [
        GitFileStatusEntry(path: 'c.dart', status: '!', staged: false),
      ]);

      await hoverRow(tester, find.byKey(const ValueKey('c.dart')));

      expect(action('Mark resolved').hitTestable(), findsOneWidget);
      expect(action('Stage changes'), findsNothing);
      expect(action('Discard changes'), findsNothing);

      await tester.pumpWidget(const SizedBox());
    });
  });

  testWidgets('a touch row has no hover buttons', (tester) async {
    await pumpGroup(tester, const [
      GitFileStatusEntry(path: 'a.dart', status: 'M', staged: false),
    ]);

    expect(action('Stage changes'), findsNothing);
    expect(action('Discard changes'), findsNothing);

    await tester.pumpWidget(const SizedBox());
  });

  group('quiet row', () {
    const one = [
      GitFileStatusEntry(
        path: 'app/lib/a.dart',
        status: 'M',
        staged: false,
        additions: 3,
        deletions: 1,
      ),
    ];
    final row = find.byKey(const ValueKey('app/lib/a.dart'));

    testWidgets('the diff stat rests in the trailing slot and hover swaps in '
        'Discard and Stage', (tester) async {
      await onDesktop(() async {
        await pumpGroup(tester, one);

        expect(find.descendant(of: find.byType(CarbonDiffStat), matching: find.byType(Text)).hitTestable(), findsWidgets);
        expect(action('Stage changes').hitTestable(), findsNothing);

        await hoverRow(tester, row);

        expect(action('Stage changes').hitTestable(), findsOneWidget);
        expect(action('Discard changes').hitTestable(), findsOneWidget);
        expect(find.descendant(of: find.byType(CarbonDiffStat), matching: find.byType(Text)).hitTestable(), findsNothing);

        await tester.pumpWidget(const SizedBox());
      });
    });

    testWidgets('guard: tabbing into the row reveals its actions', (tester) async {
      await onDesktop(() async {
        await pumpGroup(tester, one);
        expect(action('Stage changes').hitTestable(), findsNothing);

        await tester.sendKeyEvent(LogicalKeyboardKey.tab);
        await tester.pump();

        expect(action('Stage changes').hitTestable(), findsOneWidget);

        await tester.pumpWidget(const SizedBox());
      });
    });

    testWidgets('the whole touch row is the press target', (tester) async {
      final opened = <String>[];
      await pumpGroup(tester, one, opened: opened);

      final row = find.byKey(ValueKey(one.first.path));
      final rect = tester.getRect(row);
      // Near the top edge and on the diff stat, outside the press target.
      await tester.tapAt(rect.topLeft + const Offset(40, 2));
      await tester.tapAt(tester.getCenter(find.byType(CarbonDiffStat)));

      expect(opened, [one.first.path, one.first.path]);
      expect(
        tester.getSize(find.byType(CarbonInteraction).first).height,
        greaterThanOrEqualTo(CarbonTheme.of(tester.element(row)).minTarget),
      );
    });

    testWidgets('a screen reader reaches the actions with no pointer on the '
        'row, and the row names the file once', (tester) async {
      await onDesktop(() async {
        final handle = tester.ensureSemantics();
        await pumpGroup(tester, one);

        expect(find.bySemanticsLabel('Stage changes'), findsOneWidget);
        expect(find.bySemanticsLabel('Discard changes'), findsOneWidget);
        expect(
          find.bySemanticsLabel(RegExp(r'^a\.dart,.*modified')),
          findsOneWidget,
        );
        expect(find.bySemanticsLabel(RegExp('a.dart.*a.dart')), findsNothing);

        handle.dispose();
        await tester.pumpWidget(const SizedBox());
      });
    });

  });

  group('touch swipe tray', () {
    const file = [
      GitFileStatusEntry(path: 'a.dart', status: 'M', staged: false),
    ];
    Finder row() => find.text('a.dart');

    Future<void> swipe(WidgetTester tester, double dx) async {
      await tester.timedDrag(
        row(),
        Offset(dx, 0),
        const Duration(milliseconds: 300),
      );
      await tester.pumpAndSettle();
    }

    Future<void> openTray(WidgetTester tester) => swipe(tester, -120);

    testWidgets('a swipe reveals both actions and Stage runs on tap', (
      tester,
    ) async {
      final staged = <String>[];
      await pumpGroup(tester, file, staged: staged);

      await openTray(tester);
      expect(find.text('Stage'), findsOneWidget);
      expect(find.text('Discard'), findsOneWidget);

      await tester.tap(find.text('Stage'));
      await tester.pumpAndSettle();
      expect(staged, ['a.dart']);
      expect(find.text('Stage'), findsNothing);

      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('a staged row offers Unstage in the same slot', (tester) async {
      final unstaged = <String>[];
      await pumpGroup(tester, const [
        GitFileStatusEntry(path: 'a.dart', status: 'M', staged: true),
      ], unstaged: unstaged);

      await openTray(tester);
      expect(find.text('Stage'), findsNothing);
      await tester.tap(find.text('Unstage'));
      await tester.pumpAndSettle();

      expect(unstaged, ['a.dart']);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('Discard runs from the tray', (tester) async {
      final discarded = <String>[];
      await pumpGroup(tester, file, discarded: discarded);

      await openTray(tester);
      await tester.tap(find.text('Discard'));
      await tester.pumpAndSettle();

      expect(discarded, ['a.dart']);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('a short swipe snaps back and runs nothing', (tester) async {
      final staged = <String>[];
      final discarded = <String>[];
      await pumpGroup(tester, file, staged: staged, discarded: discarded);

      await swipe(tester, -20);

      expect(staged, isEmpty);
      expect(discarded, isEmpty);
      expect(find.text('Stage'), findsNothing);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('a full swipe stages, and never discards', (tester) async {
      final staged = <String>[];
      final discarded = <String>[];
      await pumpGroup(tester, file, staged: staged, discarded: discarded);

      await swipe(tester, -780);

      expect(staged, ['a.dart']);
      expect(discarded, isEmpty);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('a rightward swipe does nothing', (tester) async {
      final staged = <String>[];
      await pumpGroup(tester, file, staged: staged);

      await tester.fling(row(), const Offset(500, 0), 1200);
      await tester.pumpAndSettle();

      expect(staged, isEmpty);
      expect(find.text('Stage'), findsNothing);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('an open tray takes the row tap instead of opening the file', (
      tester,
    ) async {
      final opened = <String>[];
      await pumpGroup(tester, file, opened: opened);

      await openTray(tester);
      final rect = tester.getRect(find.byKey(const ValueKey('a.dart')));
      await tester.tapAt(Offset(rect.left + 40, rect.center.dy));
      await tester.pumpAndSettle();

      expect(opened, isEmpty);
      expect(find.text('Stage'), findsNothing);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('a tap on another row closes the open tray', (tester) async {
      final opened = <String>[];
      await pumpGroup(tester, const [
        GitFileStatusEntry(path: 'a.dart', status: 'M', staged: false),
        GitFileStatusEntry(path: 'b.dart', status: 'M', staged: false),
      ], opened: opened);

      await openTray(tester);
      expect(find.text('Stage'), findsOneWidget);

      await tester.tap(find.text('b.dart'));
      await tester.pumpAndSettle();

      expect(find.text('Stage'), findsNothing);
      expect(opened, ['b.dart']);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('a conflicted row trays Resolve, and only Resolve', (
      tester,
    ) async {
      final staged = <String>[];
      final discarded = <String>[];
      final resolved = <String>[];
      await pumpGroup(
        tester,
        const [GitFileStatusEntry(path: 'a.dart', status: '!', staged: false)],
        staged: staged,
        discarded: discarded,
        resolved: resolved,
      );

      await openTray(tester);
      expect(find.text('Stage'), findsNothing);
      expect(find.text('Unstage'), findsNothing);
      expect(find.text('Discard'), findsNothing);

      await tester.tap(find.text('Resolve'));
      await tester.pumpAndSettle();

      expect(resolved, ['a.dart']);
      expect(staged, isEmpty);
      expect(discarded, isEmpty);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('a row swipe beats the PageView the phone puts it in', (
      tester,
    ) async {
      final controller = PageController();
      addTearDown(controller.dispose);
      await pumpGroup(
        tester,
        file,
        wrap: (list) => PageView(
          controller: controller,
          children: [const SizedBox.expand(), list],
        ),
      );
      controller.jumpToPage(1);
      await tester.pumpAndSettle();

      await openTray(tester);

      expect(find.text('Stage'), findsOneWidget);
      expect(controller.page, 1, reason: 'the page must not slide back');
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('an untracked directory keeps the path git reported', (
      tester,
    ) async {
      final opened = <String>[];
      final staged = <String>[];
      await pumpGroup(
        tester,
        const [
          GitFileStatusEntry(
            path: 'assets/',
            status: 'U',
            staged: false,
            additions: 4,
          ),
        ],
        opened: opened,
        staged: staged,
      );

      expect(find.text('assets'), findsOneWidget);
      expect(find.text('+4'), findsOneWidget);

      await tester.tap(find.text('assets'));
      await tester.pumpAndSettle();
      expect(opened, ['assets/']);

      await tester.timedDrag(
        find.text('assets'),
        const Offset(-120, 0),
        const Duration(milliseconds: 300),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Stage'));
      await tester.pumpAndSettle();
      expect(staged, ['assets/']);
      await tester.pumpWidget(const SizedBox());
    });
  });

  group('swipe peek', () {
    const two = [
      GitFileStatusEntry(path: 'a.dart', status: 'M', staged: false),
      GitFileStatusEntry(path: 'b.dart', status: 'M', staged: false),
    ];

    testWidgets('opens the first row once, then closes itself', (tester) async {
      var peeked = 0;
      await pumpGroup(
        tester,
        two,
        peekFirstRow: true,
        onPeeked: () => peeked++,
      );
      await tester.pump();
      await tester.pump(CarbonMotion.moderate01);

      expect(find.text('Stage'), findsOneWidget);
      expect(find.text('Discard'), findsOneWidget);
      expect(peeked, 1);

      await tester.pump(CarbonMotion.slow02 * 2);
      await tester.pumpAndSettle();
      expect(find.text('Stage'), findsNothing);
      expect(find.text('Discard'), findsNothing);
      expect(peeked, 1);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('a drag during the peek cancels the auto-close', (
      tester,
    ) async {
      await pumpGroup(tester, two, peekFirstRow: true, onPeeked: () {});
      await tester.pump();
      await tester.pump(CarbonMotion.moderate01);
      expect(find.text('Stage'), findsOneWidget);

      final gesture = await tester.startGesture(tester.getCenter(find.text('a.dart')));
      await gesture.moveBy(const Offset(-30, 0));
      await tester.pump();
      await tester.pump(CarbonMotion.slow02 * 3);
      expect(find.text('Stage'), findsOneWidget);

      await gesture.up();
      await tester.pumpAndSettle();
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('reduced motion neither peeks nor reports it', (tester) async {
      var peeked = 0;
      await pumpGroup(
        tester,
        two,
        peekFirstRow: true,
        onPeeked: () => peeked++,
        reducedMotion: true,
      );
      await tester.pump();
      await tester.pump(CarbonMotion.moderate01);
      expect(find.text('Stage'), findsNothing);
      expect(peeked, 0);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('a rebuild with peek still set does not peek again', (
      tester,
    ) async {
      var peeked = 0;
      await pumpGroup(
        tester,
        two,
        peekFirstRow: true,
        onPeeked: () => peeked++,
      );
      await tester.pump();
      await tester.pump(CarbonMotion.slow02 * 2);
      await tester.pumpAndSettle();
      expect(peeked, 1);

      await pumpGroup(
        tester,
        two,
        peekFirstRow: true,
        onPeeked: () => peeked++,
      );
      await tester.pump();
      await tester.pump(CarbonMotion.slow02 * 3);
      await tester.pumpAndSettle();
      expect(peeked, 1);
      expect(find.text('Stage'), findsNothing);
      await tester.pumpWidget(const SizedBox());
    });
  });

  group('long-press menu', () {
    testWidgets('an unstaged row offers Stage, Discard and Copy path', (
      tester,
    ) async {
      await pumpGroup(tester, const [
        GitFileStatusEntry(path: 'a.dart', status: 'M', staged: false),
      ]);

      await tester.longPress(find.text('a.dart'));
      await tester.pumpAndSettle();

      expect(find.text('Stage changes'), findsOneWidget);
      expect(find.text('Discard changes'), findsOneWidget);
      expect(find.text('Copy path'), findsOneWidget);
      expect(find.text('Unstage changes'), findsNothing);
      expect(find.text('Mark resolved'), findsNothing);

      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('a staged row offers Unstage rather than Stage', (
      tester,
    ) async {
      await pumpGroup(tester, const [
        GitFileStatusEntry(path: 'a.dart', status: 'M', staged: true),
      ]);

      await tester.longPress(find.text('a.dart'));
      await tester.pumpAndSettle();

      expect(find.text('Unstage changes'), findsOneWidget);
      expect(find.text('Stage changes'), findsNothing);
      expect(find.text('Discard changes'), findsOneWidget);

      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('a conflict row offers only Mark Resolved and Copy path', (
      tester,
    ) async {
      await pumpGroup(tester, const [
        GitFileStatusEntry(path: 'a.dart', status: '!', staged: false),
      ]);

      await tester.longPress(find.text('a.dart'));
      await tester.pumpAndSettle();

      expect(find.text('Mark resolved'), findsOneWidget);
      expect(find.text('Copy path'), findsOneWidget);
      expect(find.text('Stage changes'), findsNothing);
      expect(find.text('Discard changes'), findsNothing);

      await tester.pumpWidget(const SizedBox());
    });
  });

  group('touch menu button', () {
    Finder menuButton(String name) => find.descendant(
      of: find.byType(CarbonOverflowMenu),
      matching: action('Actions for $name'),
    );

    Future<void> openMenu(WidgetTester tester, String name) async {
      await tester.tap(menuButton(name));
      await tester.pumpAndSettle();
    }

    /// Lays the list out in a [width] wide column at [textScale].
    Widget Function(Widget) sized(double width, {double textScale = 1}) =>
        (list) => Align(
          alignment: Alignment.topLeft,
          child: SizedBox(
            width: width,
            child: Builder(
              builder: (context) => MediaQuery(
                data: MediaQuery.of(
                  context,
                ).copyWith(textScaler: TextScaler.linear(textScale)),
                child: list,
              ),
            ),
          ),
        );

    const unstagedFile = [
      GitFileStatusEntry(path: 'lib/a.dart', status: 'M', staged: false),
    ];

    testWidgets('shows at rest on touch and is absent on desktop', (
      tester,
    ) async {
      final handle = tester.ensureSemantics();
      await pumpGroup(tester, unstagedFile);
      expect(menuButton('a.dart').hitTestable(), findsOneWidget);
      expect(find.bySemanticsLabel('Actions for a.dart'), findsOneWidget);
      handle.dispose();
      await tester.pumpWidget(const SizedBox());

      await onDesktop(() async {
        await pumpGroup(tester, unstagedFile);
        await hoverRow(tester, find.byKey(const ValueKey('lib/a.dart')));
        expect(find.byType(CarbonOverflowMenu), findsNothing);
        await tester.pumpWidget(const SizedBox());
      });
    });

    testWidgets('an unstaged row stages and discards without opening', (
      tester,
    ) async {
      final opened = <String>[];
      final staged = <String>[];
      final discarded = <String>[];
      await pumpGroup(
        tester,
        unstagedFile,
        opened: opened,
        staged: staged,
        discarded: discarded,
      );

      await openMenu(tester, 'a.dart');
      expect(find.text('Copy path'), findsOneWidget);
      expect(find.text('Unstage changes'), findsNothing);
      await tester.tap(find.text('Stage changes'));
      await tester.pumpAndSettle();
      await openMenu(tester, 'a.dart');
      await tester.tap(find.text('Discard changes'));
      await tester.pumpAndSettle();

      expect(staged, ['lib/a.dart']);
      expect(discarded, ['lib/a.dart']);
      expect(opened, isEmpty);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('a staged row unstages', (tester) async {
      final unstaged = <String>[];
      final opened = <String>[];
      await pumpGroup(
        tester,
        const [GitFileStatusEntry(path: 'a.dart', status: 'M', staged: true)],
        unstaged: unstaged,
        opened: opened,
      );

      await openMenu(tester, 'a.dart');
      expect(find.text('Stage changes'), findsNothing);
      await tester.tap(find.text('Unstage changes'));
      await tester.pumpAndSettle();

      expect(unstaged, ['a.dart']);
      expect(opened, isEmpty);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('a conflict row resolves and offers nothing else that writes', (
      tester,
    ) async {
      final resolved = <String>[];
      final opened = <String>[];
      await pumpGroup(
        tester,
        const [GitFileStatusEntry(path: 'a.dart', status: '!', staged: false)],
        resolved: resolved,
        opened: opened,
      );

      await openMenu(tester, 'a.dart');
      expect(find.text('Copy path'), findsOneWidget);
      expect(find.text('Stage changes'), findsNothing);
      expect(find.text('Discard changes'), findsNothing);
      await tester.tap(find.text('Mark resolved'));
      await tester.pumpAndSettle();

      expect(resolved, ['a.dart']);
      expect(opened, isEmpty);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('opening a menu closes the tray open on another row', (
      tester,
    ) async {
      await pumpGroup(tester, const [
        GitFileStatusEntry(path: 'a.dart', status: 'M', staged: false),
        GitFileStatusEntry(path: 'b.dart', status: 'M', staged: false),
      ]);
      await tester.timedDrag(
        find.text('a.dart'),
        const Offset(-120, 0),
        const Duration(milliseconds: 300),
      );
      await tester.pumpAndSettle();
      expect(find.text('Stage'), findsOneWidget);

      await openMenu(tester, 'b.dart');

      expect(find.text('Stage'), findsNothing);
      expect(find.text('Stage changes'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('a swipe that starts on the button opens the tray over it', (
      tester,
    ) async {
      final opened = <String>[];
      await pumpGroup(
        tester,
        unstagedFile,
        opened: opened,
        wrap: sized(320),
      );
      await tester.timedDrag(
        menuButton('a.dart'),
        const Offset(-120, 0),
        const Duration(milliseconds: 300),
      );
      await tester.pumpAndSettle();

      expect(find.bySemanticsLabel('Stage'), findsOneWidget);
      expect(find.text('Stage changes'), findsNothing);
      expect(menuButton('a.dart').hitTestable(), findsNothing);
      expect(opened, isEmpty);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('a swipe from the button of an open menu opens no tray', (
      tester,
    ) async {
      final staged = <String>[];
      final opened = <String>[];
      await pumpGroup(
        tester,
        unstagedFile,
        staged: staged,
        opened: opened,
        wrap: sized(320),
      );
      await openMenu(tester, 'a.dart');

      // The second is long enough to be a full swipe, which would stage.
      for (final travel in [-120.0, -270.0]) {
        await tester.timedDrag(
          menuButton('a.dart'),
          Offset(travel, 0),
          const Duration(milliseconds: 300),
        );
        await tester.pumpAndSettle();
        expect(find.text('Stage'), findsNothing);
        expect(find.text('Stage changes'), findsOneWidget);
      }
      expect(staged, isEmpty);
      expect(opened, isEmpty);

      await openMenu(tester, 'a.dart');
      expect(find.text('Stage changes'), findsNothing);
      await tester.timedDrag(
        menuButton('a.dart'),
        const Offset(-120, 0),
        const Duration(milliseconds: 300),
      );
      await tester.pumpAndSettle();
      expect(find.text('Stage'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('a long press on the button names it', (tester) async {
      await pumpGroup(tester, unstagedFile);
      expect(find.text('Actions for a.dart'), findsNothing);
      await tester.longPress(menuButton('a.dart'));
      await tester.pump(const Duration(milliseconds: 200));
      expect(find.text('Actions for a.dart'), findsOneWidget);
      expect(find.text('Stage changes'), findsNothing);
      await tester.pumpAndSettle();
      await tester.pumpWidget(const SizedBox());
    });

    const mixed = [
      GitFileStatusEntry(
        path: 'app/lib/widgets/new_session/a_very_long_file_name_view.dart',
        status: 'M',
        staged: false,
        additions: 1234,
        deletions: 987,
      ),
      GitFileStatusEntry(
        path: 'lib/b.dart',
        status: 'A',
        staged: false,
        additions: 3,
      ),
      GitFileStatusEntry(path: 'c.dart', status: '!', staged: false),
      GitFileStatusEntry(path: 'd.dart', status: 'R', staged: false),
    ];

    for (final width in [320.0, 390.0]) {
      testWidgets('at $width wide every part fits and trailing edges line up', (
        tester,
      ) async {
        await loadCarbonFonts();
        await pumpGroup(tester, mixed, wrap: sized(width));
        expect(tester.takeException(), isNull);

        final trailing = <double>{};
        final buttons = <Rect>[];
        for (final entry in mixed) {
          final row = find.byKey(ValueKey(entry.path));
          Finder inRow(Finder f) => find.descendant(of: row, matching: f);
          final button = tester.getRect(inRow(find.byType(CarbonOverflowMenu)));
          final title = tester.getRect(inRow(find.byType(GitPathTitle)));
          final letter = tester.getRect(inRow(find.byType(GitStatusLetter)));
          final stat = inRow(find.byType(CarbonDiffStat));
          final mark = tester.getRect(
            stat.evaluate().isEmpty ? inRow(find.byType(CarbonStatusDot)) : stat,
          );
          buttons.add(button);
          trailing.add(mark.right);
          expect(button.width, greaterThanOrEqualTo(44));
          expect(button.height, greaterThanOrEqualTo(44));
          expect(button.right, lessThanOrEqualTo(width));
          expect(letter.right, lessThanOrEqualTo(title.left));
          if (entry == mixed.first) expect(title.width, greaterThan(80));
          expect(title.right, lessThanOrEqualTo(mark.left));
          expect(mark.right, lessThanOrEqualTo(button.left));
        }
        expect(buttons.map((b) => b.left).toSet(), hasLength(1));
        expect(trailing, hasLength(1));
        await tester.pumpWidget(const SizedBox());
      });
    }

    testWidgets('at 320 wide and large text the stat drops under the name', (
      tester,
    ) async {
      await loadCarbonFonts();
      for (final scale in [1.3, 2.0, 3.1]) {
        await pumpGroup(tester, mixed, wrap: sized(320, textScale: scale));
        expect(tester.takeException(), isNull, reason: 'scale $scale');
        final row = find.byKey(ValueKey(mixed.first.path));
        final title = tester.getRect(
          find.descendant(of: row, matching: find.byType(GitPathTitle)),
        );
        final stat = tester.getRect(
          find.descendant(of: row, matching: find.byType(CarbonDiffStat)),
        );
        final button = tester.getRect(
          find.descendant(of: row, matching: find.byType(CarbonOverflowMenu)),
        );
        expect(title.width, greaterThan(80), reason: 'scale $scale');
        expect(stat.right, lessThanOrEqualTo(button.left));
        if (scale > 1.3) {
          expect(stat.top, greaterThanOrEqualTo(title.bottom));
          expect(stat.left, title.left);
        }
        await tester.pumpWidget(const SizedBox());
      }
    });
  });
}
