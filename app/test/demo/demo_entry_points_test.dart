// The demo exists because a reviewer with no account, and a tester whose
// desktop isn't set up yet, both land on a screen where nothing works. These
// tests pin the doors into it and the one way back out; a door that stops
// rendering is the whole rejection again.
import 'package:antgrid/demo/demo_identity.dart';
import 'package:antgrid/design/ab_carbon.dart';
import 'package:antgrid/design/ab_theme.dart';
import 'package:antgrid/models/session_target.dart';
import 'package:antgrid/navigation/nav_controller.dart';
import 'package:antgrid/providers/account_agents.dart';
import 'package:antgrid/providers/agent_transport.dart';
import 'package:antgrid/providers/auth.dart';
import 'package:antgrid/providers/demo_mode.dart';
import 'package:antgrid/providers/first_run.dart';
import 'package:antgrid/providers/new_session_picker.dart';
import 'package:antgrid/providers/project_index.dart';
import 'package:antgrid/providers/recent_sessions.dart';
import 'package:antgrid/providers/scheduler.dart';
import 'package:antgrid/providers/scheduler_timezone.dart';
import 'package:antgrid/providers/ui_attention_providers.dart';
import 'package:antgrid/screens/demo_home.dart';
import 'package:antgrid/screens/scheduler_screen.dart';
import 'package:antgrid/screens/sign_in_screen.dart';
import 'package:antgrid/services/app_settings_service.dart';
import 'package:antgrid/widgets/new_session/picker_sources.dart';
import 'package:antgrid/widgets/mobile_home.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';

import '../helpers/demo_harness.dart';
import '../helpers/prefs_test_mock.dart';
import '../helpers/test_store_overrides.dart';

const String _kDemoLink = 'Explore a sample project';
const String _kDemoBanner =
    'Sample project. Connect your computer to work on your own code.';

/// The empty phone home, pumped on its own: the two affordances there sit
/// behind provider state the full app would have to be talked into, and this
/// is the same harness `first_run_checklist_test.dart` uses for the surface.
Widget _wrapRecent(List<Override> overrides) => ProviderScope(
  overrides: [
    sidebarGroupByProvider.overrideWithValue(SidebarGroupBy.date),
    projectViewsProvider.overrideWithValue(const []),
    ...overrides,
  ],
  child: MaterialApp(
    theme: ThemeData.dark().copyWith(
      extensions: <ThemeExtension<dynamic>>[kDefaultPalette],
    ),
    home: const Scaffold(body: AbCarbonScope(child: MobileHome())),
  ),
);

/// Stands in for a host: answers every verb with `{}` unless told to fail, and
/// remembers what it was asked so a test can prove the screen asked nothing.
class _Recorder {
  _Recorder({this.error});

  final Object? error;
  final calls = <String>[];

  Future<Map<String, dynamic>> request(
    String method, [
    Map<String, dynamic> params = const {},
  ]) async {
    calls.add(method);
    if (error != null) throw error!;
    return {};
  }
}

ProviderContainer _containerOf(WidgetTester tester) =>
    ProviderScope.containerOf(tester.element(find.byType(MobileHome)));

// No `debugDefaultTargetPlatformOverride` anywhere below, unlike the other
// mobile-shaped suites: under FLUTTER_TEST `defaultTargetPlatform` already
// reports android, and setting the override trips the binding's end-of-body
// invariant unless every test restores it by hand.
void main() {
  group('the sign-in screen', () {
    testWidgets('offers the sample project with no account', (tester) async {
      final container = await pumpDemoApp(tester);

      expect(find.byType(SignInScreen), findsOneWidget);
      expect(find.text(_kDemoLink), findsOneWidget);
      expect(container.read(demoModeProvider), isFalse);
    });

    testWidgets('tapping it opens the demo instead of the workspace', (
      tester,
    ) async {
      final container = await pumpDemoApp(tester);
      await tester.ensureVisible(find.text(_kDemoLink));
      await tester.tap(find.text(_kDemoLink));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      expect(container.read(demoModeProvider), isTrue);
      expect(find.byType(DemoHome), findsOneWidget);
      expect(find.byType(SignInScreen), findsNothing);
      // The door the reviewer used must not have signed anybody in on the way.
      expect(container.read(currentUserProvider).value, isNull);
      expect(
        container.read(selectedTargetProvider),
        const LocalProject(kDemoProjectId),
      );
    });
  });

  group('the empty phone home', () {
    testWidgets('offers the sample project from the first-run checklist', (
      tester,
    ) async {
      useInMemoryPrefs();
      final stores = await buildTestStoreOverrides();
      addTearDown(stores.close);

      await tester.pumpWidget(
        _wrapRecent([
          ...stores.overrides,
          recentSessionsProvider.overrideWith((_) => const []),
          pickerSourcesProvider.overrideWithValue(const <PickerSource>[]),
          accountAgentsProvider.overrideWith((_) async => const []),
        ]),
      );
      await tester.pump();

      // Every other step on that checklist needs the desktop the tester
      // doesn't have in front of them.
      expect(find.text('Connect a machine'), findsOneWidget);
      expect(find.text(_kDemoLink), findsOneWidget);

      final container = _containerOf(tester);
      await tester.ensureVisible(find.text(_kDemoLink));
      await tester.tap(find.text(_kDemoLink));
      await tester.pump();

      expect(container.read(demoModeProvider), isTrue);
    });

    testWidgets(
      'offers it from the plain empty state while nothing is picked',
      (tester) async {
        useInMemoryPrefs();
        final stores = await buildTestStoreOverrides();
        addTearDown(stores.close);

        await tester.pumpWidget(
          _wrapRecent([
            ...stores.overrides,
            recentSessionsProvider.overrideWith((_) => const []),
            accountAgentsProvider.overrideWith((_) async => const []),
            firstRunChecklistVisibleProvider.overrideWithValue(false),
            newSessionHasValidTargetProvider.overrideWithValue(false),
          ]),
        );
        await tester.pump();

        expect(find.text('No projects yet'), findsOneWidget);
        expect(find.text(_kDemoLink), findsOneWidget);

        final container = _containerOf(tester);
        await tester.ensureVisible(find.text(_kDemoLink));
        await tester.tap(find.text(_kDemoLink));
        await tester.pump();

        expect(container.read(demoModeProvider), isTrue);
      },
    );

    testWidgets('withholds it once a real project is picked', (tester) async {
      useInMemoryPrefs();
      final stores = await buildTestStoreOverrides();
      addTearDown(stores.close);

      await tester.pumpWidget(
        _wrapRecent([
          ...stores.overrides,
          recentSessionsProvider.overrideWith((_) => const []),
          accountAgentsProvider.overrideWith((_) async => const []),
          firstRunChecklistVisibleProvider.overrideWithValue(false),
          newSessionHasValidTargetProvider.overrideWithValue(true),
        ]),
      );
      await tester.pump();

      expect(find.text('No projects yet'), findsOneWidget);
      expect(find.text(_kDemoLink), findsNothing);
    });
  });

  group('the Scheduler with no machine', () {
    // Mirrors scheduler_ux_test.dart: on android `schedulerTargetProvider`
    // would otherwise read `recentAgentsProvider`, whose store throws when it
    // is not overridden.
    Future<ProviderContainer> pumpScheduler(
      WidgetTester tester, {
      required Map<String, String> machines,
      required String? target,
      required _Recorder recorder,
    }) async {
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            schedulerLocalTimezoneProvider.overrideWith((_) async => null),
            currentUserProvider.overrideWith((_) async => null),
            schedulerMachinesProvider.overrideWithValue(machines),
            schedulerTargetProvider.overrideWithValue(target),
            schedulerConnectedProvider.overrideWithValue(false),
            schedulerRequestProvider.overrideWithValue(recorder.request),
          ],
          child: MaterialApp(
            theme: buildAbTheme(),
            home: const Scaffold(body: SchedulerScreen()),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));
      return ProviderScope.containerOf(tester.element(find.byType(SchedulerScreen)));
    }

    testWidgets('a viewer with none lands on the sample Scheduler', (
      tester,
    ) async {
      useInMemoryPrefs();
      final recorder = _Recorder();
      final container = await pumpScheduler(
        tester,
        machines: const {},
        target: null,
        recorder: recorder,
      );

      expect(find.text('Connect a machine to schedule tasks'), findsOneWidget);
      await tester.ensureVisible(find.text(_kDemoLink));
      await tester.tap(find.text(_kDemoLink));
      await tester.pump();

      expect(container.read(demoModeProvider), isTrue);
      expect(
        container.read(workbenchSurfaceProvider),
        WorkbenchSurface.scheduler,
      );
      expect(
        container.read(navControllerProvider).current?.surface,
        WorkbenchSurface.scheduler,
      );
      expect(
        container.read(selectedTargetProvider),
        const LocalProject(kDemoProjectId),
      );
      expect(recorder.calls, isEmpty);
    });

    testWidgets('a phone whose machine is offline can still reach it', (
      tester,
    ) async {
      useInMemoryPrefs();
      final recorder = _Recorder(
        error: StateError('Machine unavailable. Connect it to manage schedules.'),
      );
      final container = await pumpScheduler(
        tester,
        machines: const {'m1': 'Studio'},
        target: 'm1',
        recorder: recorder,
      );

      expect(find.text('Machine unavailable'), findsOneWidget);
      expect(find.text(_kDemoLink), findsOneWidget);

      await tester.ensureVisible(find.text(_kDemoLink));
      await tester.tap(find.text(_kDemoLink));
      await tester.pump();

      expect(container.read(demoModeProvider), isTrue);
      expect(
        container.read(workbenchSurfaceProvider),
        WorkbenchSurface.scheduler,
      );
    });
  });

  group('inside the demo', () {
    testWidgets('the sample data is labelled on every route', (tester) async {
      await pumpDemoApp(tester, enterDemo: true);
      await tester.pump(const Duration(milliseconds: 100));

      expect(find.byType(DemoHome), findsOneWidget);
      expect(find.text(_kDemoBanner), findsOneWidget);
      expect(find.text('Exit sample'), findsOneWidget);
    });

    testWidgets('Exit sample hands the app back', (tester) async {
      final container = await pumpDemoApp(tester, enterDemo: true);
      await tester.pump(const Duration(milliseconds: 100));

      await tester.tap(find.text('Exit sample'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 100));

      expect(container.read(demoModeProvider), isFalse);
      expect(find.byType(DemoHome), findsNothing);
      expect(find.text(_kDemoBanner), findsNothing);
      // Back to the reviewer's real starting point, with the door still open.
      expect(find.byType(SignInScreen), findsOneWidget);
      expect(find.text(_kDemoLink), findsOneWidget);
      expect(container.read(selectedTargetProvider), isNull);
    });
  });
}
