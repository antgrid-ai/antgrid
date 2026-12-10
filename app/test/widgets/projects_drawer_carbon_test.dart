// The phone's slide-in drawer is navigation plus the account; the full sidebar
// (sessions, needs-you, scope) stays on the docked touch-tablet pane.
import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';

import 'package:antgrid/providers/account_agents.dart';
import 'package:antgrid/providers/auth.dart';
import 'package:antgrid/services/account_agents_api.dart' show InventoryAgent;
import 'package:antgrid/widgets/account_footer.dart';
import 'package:antgrid/widgets/machine_scope_menu.dart';
import 'package:antgrid/widgets/projects_drawer.dart';

import '../helpers/carbon_guard.dart';
import '../helpers/prefs_test_mock.dart';
import '../helpers/test_store_overrides.dart';

Finder _navLink(String label) => find.byWidgetPredicate(
  (w) => w is CarbonSideNavLink && w.label == label,
  description: 'side nav link "$label"',
);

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

  List<Override> overrides() => [
    ...stores.overrides,
    accountAgentsProvider.overrideWith((_) async => <InventoryAgent>[]),
    currentUserProvider.overrideWith((_) async => null),
  ];

  Future<void> pump(WidgetTester tester, {required bool navOnly}) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: overrides(),
        child: MaterialApp(
          home: Scaffold(body: ProjectsDrawer(navOnly: navOnly)),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('the phone drawer is navigation and the account only', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    try {
      await pump(tester, navOnly: true);

      expect(_navLink('New session'), findsOneWidget);
      expect(_navLink('Scheduler'), findsOneWidget);
      expect(_navLink('Memory'), findsOneWidget);
      expect(find.byType(AccountFooter), findsOneWidget);
      expect(find.text('SESSIONS'), findsNothing);
      expect(find.text('No projects yet'), findsNothing);
      expect(find.byType(MachineScopeButton), findsNothing);
      expect(abWidgetsInScope(tester), isEmpty);
      await tester.pumpWidget(const SizedBox());
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });

  testWidgets('the docked touch-tablet pane keeps the sessions list', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    try {
      await pump(tester, navOnly: false);

      expect(_navLink('New session'), findsOneWidget);
      expect(find.text('SESSIONS'), findsOneWidget);
      expect(find.byType(MachineScopeButton), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });
}
