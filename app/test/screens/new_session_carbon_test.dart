// Screen-level guard for the New Session canvas: one Carbon scope, no `Ab*`
// widget anywhere under it, touch-sized targets, and the launch pad's fixed
// composer position. It spans every composition of the shell (phone drawer,
// touch tablet, narrow mouse desktop, wide mouse desktop) because the top bar
// swaps places between them.
import 'dart:math' as math;

import 'package:antgrid/design/ab_carbon.dart';
import 'package:antgrid/models/agent_work_status.dart';
import 'package:antgrid/models/recent_session_row.dart';
import 'package:antgrid/models/session_entry.dart';
import 'package:antgrid/models/project_catalog.dart' show kLocalMachineKey;
import 'package:antgrid/providers/machine_directory.dart';
import 'package:antgrid/providers/project_index.dart';
import 'package:antgrid/providers/ui_attention_providers.dart';
import 'package:antgrid/providers/recent_sessions.dart';
import 'package:antgrid/screens/new_session_screen.dart';
import 'package:antgrid/design/theme_presets.dart';
import 'package:antgrid/widgets/drawer/drawer_metrics.dart';
import 'package:antgrid/widgets/needs_you_card.dart';
import 'package:antgrid/widgets/new_session/launch_pad_header.dart';
import 'package:antgrid/widgets/new_session/new_session_composer.dart';
import 'package:antgrid/widgets/new_session/new_session_content.dart';
import 'package:antgrid/widgets/new_session/remote_access_nudge_banner.dart';
import 'package:antgrid/widgets/projects_drawer.dart';
import 'package:antgrid/widgets/machine_scope_sheet.dart' show MobileScopeButton;
import 'package:antgrid/widgets/mobile_home.dart';
import 'package:antgrid/widgets/session_search_modal.dart';
import 'package:antgrid/widgets/sidebar/sidebar_group_by_menu.dart';
import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/carbon_guard.dart';
import '../helpers/prefs_test_mock.dart';
import '../helpers/test_store_overrides.dart';
import 'workspace_shell_carbon_test.dart'
    show phoneEnv, pumpMidnightApp, tabletEnv, desktopEnv;

RecentSessionRow _row(String name) => RecentSessionRow(
  session: SessionEntry(
    id: 'id-$name',
    name: name,
    createdAt: 0,
    lastUsedAt: 0,
    archived: false,
    running: false,
  ),
  origin: const RecentOrigin(
    isLocal: true,
    registrationId: 'antgrid',
    projectId: 'antgrid',
    machineUuid: null,
    projectName: 'antgrid',
    deviceName: 'this-device',
  ),
);

final _phoneProject = ProjectView(
  group: const ProjectGroup(key: 'name:antgrid', name: 'antgrid', members: []),
  members: const [],
  machines: const [],
  hasSessionsAnywhere: true,
  sessions: const [],
  liveCount: 0,
  needsYouCount: 0,
);

/// One composition of the shell's inputs to [NewSessionContent].
class _Layout {
  const _Layout(
    this.name, {
    required this.size,
    required this.platform,
    this.drawer = false,
    this.search = false,
    this.phoneHome = false,
  });

  final String name;
  final Size size;
  final TargetPlatform platform;
  final bool drawer;
  final bool search;
  final bool phoneHome;

  bool get touch =>
      platform == TargetPlatform.android || platform == TargetPlatform.iOS;
}

const _layouts = [
  _Layout(
    'phone',
    size: Size(390, 844),
    platform: TargetPlatform.android,
    drawer: true,
    phoneHome: true,
  ),
  _Layout(
    'tablet',
    size: Size(1024, 768),
    platform: TargetPlatform.iOS,
    drawer: true,
  ),
  _Layout(
    'narrow desktop',
    size: Size(700, 800),
    platform: TargetPlatform.windows,
    search: true,
  ),
  _Layout('wide desktop', size: Size(1400, 900), platform: TargetPlatform.windows),
];

const _desktop1280 = _Layout(
  'desktop 1280',
  size: Size(1280, 760),
  platform: TargetPlatform.windows,
);

/// [testWidgets] that clears the platform override inside the body: the
/// binding checks foundation debug variables before any tearDown runs.
void testScreen(String description, WidgetTesterCallback body) {
  testWidgets(description, (tester) async {
    try {
      await body(tester);
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(useInMemoryPrefs);

  late ProviderContainer container;

  Future<void> pump(
    WidgetTester tester,
    _Layout layout, {
    int needsYou = 0,
  }) async {
    debugDefaultTargetPlatformOverride = layout.platform;
    tester.view.physicalSize = layout.size;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() {
      tester.view.reset();
      debugDefaultTargetPlatformOverride = null;
    });
    final stores = await buildTestStoreOverrides();
    addTearDown(stores.close);

    await tester.pumpWidget(
      ProviderScope(
        // A fresh scope per call: reusing one would swap the stores under a
        // notifier that binds its store once.
        key: UniqueKey(),
        overrides: [
          ...stores.overrides,
          needsYouProvider.overrideWithValue([
            for (var i = 0; i < needsYou; i++)
              NeedsYouItem(
                row: _row('Waiting $i'),
                status: AgentWorkStatus.attention,
                machineName: 'this-device',
                projectName: 'antgrid',
              ),
          ]),
          recentSessionsProvider.overrideWithValue([
            _row('Refactor the relay'),
            _row('Ship the installer'),
          ]),
          // The phone home lists projects; with none it shows the first-run
          // checklist, which fetches the account's machines.
          if (layout.phoneHome) ...[
            machineDirectoryProvider.overrideWithValue(const [
              MachineInfo(
                id: kLocalMachineKey,
                name: 'this-device',
                isLocal: true,
                online: true,
              ),
            ]),
            projectViewsProvider.overrideWithValue([_phoneProject]),
            inScopeProjectViewsProvider.overrideWithValue([_phoneProject]),
          ],
        ],
        child: MaterialApp(
          home: Scaffold(
            body: NewSessionContent(
              onOpenDrawer: layout.drawer ? () {} : null,
              showSearchButton: layout.search,
              phoneHome: layout.phoneHome,
            ),
          ),
        ),
      ),
    );
    // Bounded pumps: Carbon spinners never settle.
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    container = ProviderScope.containerOf(
      tester.element(find.byType(NewSessionContent)),
    );
  }

  for (final layout in _layouts) {
    group(layout.name, () {
      testScreen('is one Carbon scope with no Ab widget under it', (
        tester,
      ) async {
        await pump(tester, layout);

        final scope = find.descendant(
          of: find.byType(NewSessionContent),
          matching: find.byType(AbCarbonScope),
        );
        expect(scope, findsOneWidget);
        expect(
          abWidgetsInScope(
            tester,
            scope: scope,
          ),
          isEmpty,
        );
      });

      testScreen('top bar buttons match the layout', (tester) async {
        await pump(tester, layout);

        final menu = find.byWidgetPredicate(
          (w) => w is CarbonButton && w.semanticLabel == 'Open drawer',
        );
        expect(menu, layout.drawer ? findsOneWidget : findsNothing);
        expect(
          find.byType(SessionSearchButton),
          layout.drawer || layout.search ? findsOneWidget : findsNothing,
        );
      });

      if (layout.touch) {
        testScreen('every top bar button is a 44pt target', (tester) async {
          await pump(tester, layout);

          final buttons = find.descendant(
            of: find.byType(NewSessionContent),
            matching: find.byWidgetPredicate(
              (w) =>
                  w is CarbonButton &&
                  (w.semanticLabel == 'Open drawer' ||
                      w.semanticLabel == 'Search sessions'),
            ),
          );
          expect(buttons, findsNWidgets(2));
          for (final e in buttons.evaluate()) {
            final size = tester.getSize(find.byWidget(e.widget));
            expect(size.width, greaterThanOrEqualTo(44));
            expect(size.height, greaterThanOrEqualTo(44));
          }
        });
      }
    });
  }

  testScreen('every target is 44pt on iOS', (tester) async {
    await pump(tester, _layouts[1]);

    final undersized = <String>[];
    for (final e in find
        .descendant(
          of: find.byType(NewSessionContent),
          matching: find.byType(CarbonButton),
        )
        .evaluate()) {
      final size = tester.getSize(find.byWidget(e.widget));
      if (size.height < 44) {
        undersized.add(
          '${(e.widget as CarbonButton).semanticLabel ?? (e.widget as CarbonButton).label}: $size',
        );
      }
    }
    expect(undersized, isEmpty);
  });

  for (final layout in _layouts) {
    testScreen('${layout.name}: the top bar carries no group-by control', (
      tester,
    ) async {
      await pump(tester, layout);

      expect(tester.takeException(), isNull);
      final bar = layout.drawer || layout.search;
      if (!bar) return;
      expect(find.byType(SessionSearchButton), findsOneWidget);
      // The phone's home carries its own group-by menu, so only the wider
      // canvases, which have no list, can assert none exists.
      if (layout.size.width < 600) return;
      expect(find.byType(SidebarGroupByMenu), findsNothing);
      expect(find.byType(CarbonMenuButton), findsNothing);
    });
  }

  group('a narrow canvas beside a docked sidebar', () {
    // The sidebar already lists the sessions, so the canvas must not.
    const narrow = _Layout(
      'narrow canvas',
      size: Size(400, 800),
      platform: TargetPlatform.windows,
      search: true,
    );

    testScreen('gets the launch pad, not the phone home', (tester) async {
      await pump(tester, narrow, needsYou: 2);

      expect(find.byType(MobileHome), findsNothing);
      expect(find.byType(MobileScopeButton), findsNothing);
      expect(find.byType(LaunchPadHeader), findsOneWidget);
      expect(find.byType(NewSessionComposer), findsOneWidget);
      expect(find.byType(SessionSearchButton), findsOneWidget);
    });
  });

  group('launch pad', () {
    double composerTop(WidgetTester tester) =>
        tester.getTopLeft(find.byType(NewSessionComposer)).dy;

    testScreen('the column is 768 wide inside its 800 maximum and centred', (tester) async {
      await pump(tester, _desktop1280);

      final composer = tester.getRect(find.byType(NewSessionComposer));
      final header = tester.getRect(find.byType(LaunchPadHeader));
      for (final r in [composer, header]) {
        expect(r.width, closeTo(768, 1));
        expect(r.center.dx, closeTo(640, 1));
      }
    });

    testScreen('the composer top is the same with 0, 1, 3 and 9 cards', (
      tester,
    ) async {
      final tops = <double>[];
      for (final n in [0, 1, 3, 9]) {
        await pump(tester, _desktop1280, needsYou: n);
        final t = CarbonTheme.of(tester.element(find.byType(LaunchPadHeader)));
        final canvas = tester.getSize(find.byType(NewSessionContent)).height;
        final expected = math.max(
          canvas * kLaunchPadComposerTopFraction,
          launchPadHeaderExtent(t) + CarbonSpacing.spacing07,
        );
        expect(composerTop(tester), closeTo(expected, 1), reason: '$n cards');
        tops.add(composerTop(tester));
      }
      expect(tops.every((y) => (y - tops.first).abs() < 1), isTrue);
    });

    testScreen('every card is reachable below the composer', (tester) async {
      await pump(tester, _desktop1280, needsYou: 9);

      final region = find
          .ancestor(
            of: find.byType(NeedsYouCard).first,
            matching: find.byType(SingleChildScrollView),
          )
          .first;
      await tester.drag(region, const Offset(0, -3000));
      await tester.pump();

      final last = tester.getRect(find.byType(NeedsYouCard).last);
      expect(last.bottom, lessThanOrEqualTo(_desktop1280.size.height));
      expect(
        last.top,
        greaterThanOrEqualTo(
          tester.getRect(find.byType(NewSessionComposer)).bottom,
        ),
      );
    });

    testScreen('scrolling the cards leaves the composer where it is', (
      tester,
    ) async {
      await pump(tester, _desktop1280, needsYou: 9);
      final before = composerTop(tester);

      final region = find
          .ancestor(
            of: find.byType(NeedsYouCard).first,
            matching: find.byType(SingleChildScrollView),
          )
          .first;
      await tester.drag(region, const Offset(0, -3000));
      await tester.pump();

      expect(composerTop(tester), closeTo(before, 0.5));
    });

    testScreen('the heading shows in both states with its state line', (
      tester,
    ) async {
      for (final (n, line) in [
        (0, 'Nothing is waiting on you.'),
        (1, '1 session needs you.'),
        (3, '3 sessions need you.'),
      ]) {
        await pump(tester, _desktop1280, needsYou: n);
        expect(find.text('What should an agent work on?'), findsOneWidget);
        expect(find.text(line), findsOneWidget, reason: '$n');
      }
    });

    testScreen('cards sit below the composer, two to a row at 1280', (
      tester,
    ) async {
      await pump(tester, _desktop1280, needsYou: 3);

      final composer = tester.getRect(find.byType(NewSessionComposer));
      final cards = [
        for (final e in find.byType(NeedsYouCard).evaluate())
          tester.getRect(find.byWidget(e.widget)),
      ];
      expect(cards, hasLength(3));
      for (final c in cards) {
        expect(c.top, greaterThan(composer.bottom));
      }
      expect(cards[0].top, cards[1].top);
      expect(cards[2].top, greaterThan(cards[0].top));
      expect(find.text('NEEDS YOU · 3'), findsOneWidget);
    });

    testScreen('the nudges sit between the composer and the cards', (
      tester,
    ) async {
      await pump(tester, _desktop1280, needsYou: 2);

      final composer = tester.getRect(find.byType(NewSessionComposer));
      final nudge = tester.getRect(find.byType(RemoteAccessNudgeBanner));
      final label = tester.getRect(find.text('NEEDS YOU · 2'));
      expect(nudge.top, greaterThanOrEqualTo(composer.bottom));
      expect(label.top, greaterThanOrEqualTo(nudge.bottom));
    });

    for (final layout in [_layouts[1], _layouts[3]]) {
      testScreen('${layout.name} has no phone home', (tester) async {
        await pump(tester, layout);
        expect(find.byType(MobileHome), findsNothing);
        expect(find.byType(MobileScopeButton), findsNothing);
      });
    }

    testScreen('a phone-width canvas shows the phone home', (tester) async {
      await pump(tester, _layouts[0]);
      expect(find.byType(MobileHome), findsOneWidget);
      expect(find.byType(LaunchPadHeader), findsNothing);
    });

    testScreen('the phone top bar sits between the menu and search and names the scope', (
      tester,
    ) async {
      await pump(tester, _layouts[0]);

      final bar = find.descendant(
        of: find.byType(NewSessionContent),
        matching: find.byType(MobileScopeButton),
      );
      expect(bar, findsOneWidget);
      expect(find.text('All online machines'), findsOneWidget);
      final menu = tester.getRect(
        find.byWidgetPredicate(
          (w) => w is CarbonButton && w.semanticLabel == 'Open drawer',
        ),
      );
      final search = tester.getRect(find.byType(SessionSearchButton));
      final scope = tester.getRect(bar);
      expect(scope.left, greaterThanOrEqualTo(menu.right));
      expect(scope.right, lessThanOrEqualTo(search.left));
      expect(scope.height, greaterThanOrEqualTo(44));
    });

    testScreen('a composer grown past the room under its top scrolls', (
      tester,
    ) async {
      await pump(
        tester,
        const _Layout(
          'low',
          size: Size(1280, 360),
          platform: TargetPlatform.windows,
        ),
        needsYou: 3,
      );

      await tester.pump();

      expect(tester.takeException(), isNull);
      // The no-project state mounts the agent setup, which is taller than the
      // room left under the composer's fixed top in this window.
      final composer = tester.getRect(find.byType(NewSessionComposer));
      expect(composer.height, greaterThan(360 - composer.top));
    });

    testScreen('a window too short for the composer scrolls as one column', (
      tester,
    ) async {
      await pump(
        tester,
        const _Layout(
          'short',
          size: Size(1280, 300),
          platform: TargetPlatform.windows,
        ),
        needsYou: 3,
      );

      expect(tester.takeException(), isNull);
      expect(find.byType(NewSessionComposer), findsOneWidget);
    });
  });

  testScreen('the composer insets by spacing05 with no bottom on a phone', (
    tester,
  ) async {
    await pump(tester, _layouts[0]);

    final composer = tester.getRect(find.byType(NewSessionComposer));
    expect(composer.left, CarbonSpacing.spacing05);
    expect(
      tester.view.physicalSize.width - composer.right,
      CarbonSpacing.spacing05,
    );
    expect(tester.view.physicalSize.height, composer.bottom);
  });

  group('screen frame under Midnight', () {
    final scaffold = find
        .descendant(
          of: find.byType(NewSessionScreen),
          matching: find.byType(Scaffold),
        )
        .first;
    final dark = CarbonThemeData.forBrightness(Brightness.dark).colors;

    for (final env in [phoneEnv, tabletEnv, desktopEnv]) {
      testScreen('${env.name}: the Scaffold paints the Carbon background', (
        tester,
      ) async {
        await pumpMidnightApp(tester, env, withProject: false);

        expect(find.byType(NewSessionScreen), findsOneWidget);
        final color = tester.widget<Scaffold>(scaffold).backgroundColor;
        expect(color, dark.background);
        expect(color, isNot(kPresets[AbThemePreset.midnight]!.bgDeepest));
      });
    }

    testScreen('the phone drawer is square, grounded and scrimmed by overlay', (
      tester,
    ) async {
      await pumpMidnightApp(tester, phoneEnv, withProject: false);

      expect(tester.widget<Scaffold>(scaffold).drawerScrimColor, dark.overlay);

      tester.state<ScaffoldState>(scaffold).openDrawer();
      for (var i = 0; i < 4; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }

      final drawer = tester.widget<Drawer>(find.byType(Drawer));
      expect(drawer.backgroundColor, dark.background);
      expect(drawer.shape, const RoundedRectangleBorder());
      expect(tester.getSize(find.byType(Drawer)).width, kDrawerTouchPaneWidth);

      // The nav-only drawer is the touch phone's; the sidebar body is gone.
      final drawerProjects = tester.widget<ProjectsDrawer>(
        find.descendant(
          of: find.byType(Drawer),
          matching: find.byType(ProjectsDrawer),
        ),
      );
      expect(drawerProjects.navOnly, isTrue);
      expect(
        find.descendant(of: find.byType(Drawer), matching: find.text('SESSIONS')),
        findsNothing,
      );
    });

    testScreen('the tablet sidebar is the touch width', (tester) async {
      await pumpMidnightApp(tester, tabletEnv, withProject: false);

      expect(
        tester.getSize(find.byType(ProjectsDrawer)).width,
        kDrawerTouchPaneWidth,
      );
    });
  });

  testScreen('Esc on the canvas leaves New Session', (tester) async {
    await pump(tester, _layouts[2]);
    container
        .read(workbenchSurfaceProvider.notifier)
        .set(WorkbenchSurface.newSession);

    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pump();

    expect(container.read(workbenchSurfaceProvider), WorkbenchSurface.workspace);
  });

  testScreen('the Esc shortcut host is not a Tab stop', (tester) async {
    await pump(tester, _layouts[2]);

    final host = tester.widget<Focus>(
      find
          .descendant(
            of: find.descendant(
              of: find.byType(NewSessionContent),
              matching: find.byType(CallbackShortcuts),
            ).first,
            matching: find.byWidgetPredicate((w) => w is Focus && w.autofocus),
          )
          .first,
    );
    expect(host.autofocus, isTrue);
    expect(host.skipTraversal, isTrue);
  });
}
