// What each drawer carries: navigation and the account over the phone home,
// the session list over a phone session, and the full sidebar (sessions,
// needs-you, scope) on the docked touch-tablet pane.
import 'package:carbon_flutter/carbon_flutter.dart';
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

  Future<void> pump(
    WidgetTester tester, {
    required DrawerContent content,
  }) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: overrides(),
        child: MaterialApp(
          home: Scaffold(body: ProjectsDrawer(content: content)),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Finder refreshButton() => find.byWidgetPredicate(
    (w) => w is CarbonButton && w.semanticLabel == 'Refresh sessions',
  );

  final android = TargetPlatformVariant.only(TargetPlatform.android);

  testWidgets('the phone home drawer is navigation and the account only', (
    tester,
  ) async {
    await pump(tester, content: DrawerContent.navOnly);

    expect(_navLink('New session'), findsOneWidget);
    expect(_navLink('Scheduler'), findsOneWidget);
    expect(_navLink('Memory'), findsOneWidget);
    expect(find.byType(AccountFooter), findsOneWidget);
    expect(find.text('Sessions'), findsNothing);
    expect(find.text('No projects yet'), findsNothing);
    expect(find.byType(MachineScopeButton), findsNothing);
    expect(abWidgetsInScope(tester), isEmpty);
    await tester.pumpWidget(const SizedBox());
  }, variant: android);

  testWidgets('the docked touch-tablet pane keeps the sessions list', (
    tester,
  ) async {
    await pump(tester, content: DrawerContent.full);

    expect(_navLink('New session'), findsOneWidget);
    expect(find.text('Sessions'), findsOneWidget);
    expect(find.byType(MachineScopeButton), findsOneWidget);
    // A one-machine account hides the scope menu, so the header carries the
    // refresh it would have.
    expect(refreshButton(), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  }, variant: android);

  testWidgets(
    'the drawer over a phone session lists sessions but leaves the scope '
    'switch to the phone home',
    (tester) async {
      await pump(tester, content: DrawerContent.sessions);

      expect(_navLink('New session'), findsOneWidget);
      expect(find.text('Sessions'), findsOneWidget);
      expect(find.byType(AccountFooter), findsOneWidget);
      expect(find.byType(MachineScopeButton), findsNothing);
      // Pull to refresh covers it, and the button is too small for a finger.
      expect(refreshButton(), findsNothing);
      expect(abWidgetsInScope(tester), isEmpty);
      await tester.pumpWidget(const SizedBox());
    },
    variant: android,
  );
}
