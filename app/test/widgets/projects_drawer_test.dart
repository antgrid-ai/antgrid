// The drawer as a whole: what the demo hides, how a single-machine desktop
// still refreshes, the empty state per platform, and that opening the
// Scheduler dismisses a phone drawer.
import 'dart:async';

import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';

import 'package:antgrid/providers/account_agents.dart';
import 'package:antgrid/providers/auth.dart';
import 'package:antgrid/providers/demo_mode.dart';
import 'package:antgrid/providers/ui_attention_providers.dart';
import 'package:antgrid/services/account_agents_api.dart' show InventoryAgent;
import 'package:antgrid/widgets/account_footer.dart';
import 'package:antgrid/widgets/machine_scope_menu.dart';
import 'package:antgrid/widgets/projects_drawer.dart';
import 'package:antgrid/widgets/update_row.dart';

import '../helpers/carbon_guard.dart';
import '../helpers/demo_harness.dart';
import '../helpers/prefs_test_mock.dart';
import '../helpers/test_store_overrides.dart';

Finder _button(String label) => find.byWidgetPredicate(
  (w) => w is CarbonButton && w.semanticLabel == label,
  description: 'button "$label"',
);

Finder _navLink(String label) => find.byWidgetPredicate(
  (w) => w is CarbonSideNavLink && w.label == label,
  description: 'side nav link "$label"',
);

/// Lifts [platform] inside the body: flutter_test asserts every foundation
/// debug var is unset the moment the body returns, before teardown runs.
Future<void> _onPlatform(
  TargetPlatform platform,
  Future<void> Function() body,
) async {
  debugDefaultTargetPlatformOverride = platform;
  try {
    await body();
  } finally {
    debugDefaultTargetPlatformOverride = null;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late TestStoreOverrides stores;

  setUp(() async {
    useInMemoryPrefs();
    stores = await buildTestStoreOverrides();
  });

  tearDown(() async {
    await stores.close();
  });

  List<Override> inventory(void Function() onFetch) => [
    ...stores.overrides,
    accountAgentsProvider.overrideWith((_) async {
      onFetch();
      return <InventoryAgent>[];
    }),
    currentUserProvider.overrideWith((_) async => null),
  ];

  Future<void> pumpEmpty(WidgetTester tester, void Function() onFetch) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: inventory(onFetch),
        child: const MaterialApp(home: Scaffold(body: ProjectsDrawer())),
      ),
    );
    await tester.pumpAndSettle();
  }

  group('empty drawer', () {
    testWidgets('a phone is pointed at connecting a machine', (tester) async {
      await _onPlatform(TargetPlatform.android, () async {
        await pumpEmpty(tester, () {});
        expect(find.text('No projects yet'), findsOneWidget);
        expect(
          find.text('Connect a machine to see its projects here.'),
          findsOneWidget,
        );
        expect(find.text('Open folder'), findsNothing);
        expect(abWidgetsInScope(tester), isEmpty);
        await tester.pumpWidget(const SizedBox());
      });
    });

    testWidgets('a desktop is offered the folder picker in place', (
      tester,
    ) async {
      await _onPlatform(TargetPlatform.windows, () async {
        await pumpEmpty(tester, () {});
        expect(find.text('No projects yet'), findsOneWidget);
        expect(find.text('Open folder'), findsOneWidget);
        expect(abWidgetsInScope(tester), isEmpty);
        await tester.pumpWidget(const SizedBox());
      });
    });

    testWidgets('pulling down with no sessions re-fetches the inventory', (
      tester,
    ) async {
      await _onPlatform(TargetPlatform.android, () async {
        var fetches = 0;
        await pumpEmpty(tester, () => fetches++);
        expect(fetches, 1);

        await tester.drag(find.text('No projects yet'), const Offset(0, 400));
        await tester.pumpAndSettle();
        expect(fetches, 2);
        await tester.pumpWidget(const SizedBox());
      });
    });
  });

  testWidgets('a one-machine desktop still has a refresh in the Sessions '
      'header', (tester) async {
    await _onPlatform(TargetPlatform.windows, () async {
      var fetches = 0;
      await pumpEmpty(tester, () => fetches++);
      // The scope button hides itself with nothing to switch between.
      expect(find.byType(MachineScopeButton), findsOneWidget);
      expect(
        tester.getSize(find.byType(MachineScopeButton)).height,
        0,
        reason: 'one machine leaves the scope menu with nothing to show',
      );
      final before = fetches;

      await tester.tap(_button('Refresh sessions'));
      await tester.pumpAndSettle();
      expect(fetches, greaterThan(before));
      await tester.pumpWidget(const SizedBox());
    });
  });

  testWidgets('the header refresh goes busy while the fetch is in flight and '
      'ignores repeat clicks', (tester) async {
    await _onPlatform(TargetPlatform.windows, () async {
      var fetches = 0;
      final gate = Completer<List<InventoryAgent>>();
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            ...stores.overrides,
            accountAgentsProvider.overrideWith((_) {
              fetches++;
              return fetches == 1
                  ? Future.value(<InventoryAgent>[])
                  : gate.future;
            }),
            currentUserProvider.overrideWith((_) async => null),
          ],
          child: const MaterialApp(home: Scaffold(body: ProjectsDrawer())),
        ),
      );
      await tester.pumpAndSettle();
      bool busy() =>
          tester.widget<CarbonButton>(_button('Refresh sessions')).busy;
      expect(busy(), isFalse);

      await tester.tap(_button('Refresh sessions'));
      await tester.pump();
      expect(busy(), isTrue);
      final during = fetches;
      await tester.tap(_button('Refresh sessions'), warnIfMissed: false);
      await tester.pump();
      expect(fetches, during);

      gate.complete(<InventoryAgent>[]);
      await tester.pumpAndSettle();
      expect(busy(), isFalse);
      await tester.pumpWidget(const SizedBox());
    });
  });

  group('sample project', () {
    Future<ProviderContainer> pumpDemo(WidgetTester tester) async {
      final container = await demoContainer();
      container.read(demoModeProvider.notifier).set(true);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: const MaterialApp(home: Scaffold(body: ProjectsDrawer())),
        ),
      );
      await tester.pump();
      return container;
    }

    testWidgets('hides the scope button, refresh, account footer and update '
        'row', (tester) async {
      await _onPlatform(TargetPlatform.windows, () async {
        final container = await pumpDemo(tester);

        expect(_navLink('Scheduler'), findsOneWidget);
        expect(_button('Refresh sessions'), findsNothing);
        expect(find.byType(MachineScopeButton), findsNothing);
        expect(find.byType(AccountFooter), findsNothing);
        expect(find.byType(UpdateRow), findsNothing);
        expect(abWidgetsInScope(tester), isEmpty);
        await tester.pumpWidget(const SizedBox());
        // Its midnight timer would otherwise outlive the test.
        container.dispose();
      });
    });
  });

  testWidgets('Scheduler closes the phone drawer it was opened from', (
    tester,
  ) async {
    await _onPlatform(TargetPlatform.android, () async {
      final scaffoldKey = GlobalKey<ScaffoldState>();
      final container = await demoContainer(
        extraOverrides: [
          currentUserProvider.overrideWith((_) async => null),
          accountAgentsProvider.overrideWith((_) async => <InventoryAgent>[]),
        ],
      );
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp(
            home: Scaffold(
              key: scaffoldKey,
              drawer: const Drawer(child: ProjectsDrawer()),
              body: const SizedBox(),
            ),
          ),
        ),
      );
      scaffoldKey.currentState!.openDrawer();
      await tester.pumpAndSettle();
      expect(scaffoldKey.currentState!.isDrawerOpen, isTrue);

      await tester.tap(_navLink('Scheduler'));
      await tester.pumpAndSettle();

      expect(
        container.read(workbenchSurfaceProvider),
        WorkbenchSurface.scheduler,
      );
      expect(
        scaffoldKey.currentState!.isDrawerOpen,
        isFalse,
        reason: 'the destination would stay hidden behind the open drawer',
      );
      await tester.pumpWidget(const SizedBox());
      container.dispose();
    });
  });
}
