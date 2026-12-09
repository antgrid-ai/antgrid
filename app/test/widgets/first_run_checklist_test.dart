import 'dart:async';

import 'package:antgrid/demo/demo_identity.dart';
import 'package:antgrid/design/ab_carbon.dart';
import 'package:antgrid/design/theme_presets.dart';
import 'package:antgrid/providers/account_agents.dart';
import 'package:antgrid/providers/first_run.dart';
import 'package:antgrid/providers/new_session_picker.dart';
import 'package:antgrid/providers/project_index.dart';
import 'package:antgrid/providers/recent_sessions.dart';
import 'package:antgrid/services/app_settings_service.dart';
import 'package:antgrid/storage/first_run_store.dart';
import 'package:antgrid/widgets/first_run_checklist.dart';
import 'package:antgrid/widgets/mobile_home.dart';
import 'package:antgrid/widgets/new_session/picker_sources.dart';
import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/carbon_guard.dart';
import '../helpers/prefs_test_mock.dart';
import '../helpers/test_store_overrides.dart';

// Carbon icon-only buttons carry their label as semantics, not a Tooltip.
final _dismiss = find.byWidgetPredicate(
  (w) => w is CarbonButton && w.semanticLabel == "Dismiss — won't show again",
);

Widget _wrap(
  Widget child, {
  required List<Override> overrides,
  bool carbon = true,
  Future<Map<String, String?>> Function()? scan,
}) {
  return ProviderScope(
    overrides: [
      localDetectedToolsProvider.overrideWith(
        (_) => scan?.call() ?? Future.value({}),
      ),
      ...overrides,
    ],
    child: MaterialApp(
      theme: ThemeData.dark().copyWith(
        extensions: <ThemeExtension<dynamic>>[kDefaultPalette],
      ),
      home: Scaffold(
        body: carbon ? AbCarbonScope(child: child) : child,
      ),
    ),
  );
}

List<FirstRunStep> _desktopSteps({
  bool signIn = false,
  bool openProject = false,
  bool startSession = false,
  bool connectPhone = false,
  bool detectAgent = false,
}) => [
  (id: FirstRunStepIds.signIn, label: 'Sign in', done: signIn),
  (id: FirstRunStepIds.openProject, label: 'Open a project', done: openProject),
  (
    id: FirstRunStepIds.startSession,
    label: 'Start a session',
    done: startSession,
  ),
  (
    id: FirstRunStepIds.connectPhone,
    label: 'Connect your phone',
    done: connectPhone,
  ),
  (
    id: FirstRunStepIds.detectAgent,
    label: 'Detect a supported coding agent',
    done: detectAgent,
  ),
];

void main() {
  testWidgets('sidebar section shows checked/unchecked markers from the steps '
      'and latches the done ones', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    useInMemoryPrefs();
    final store = await FirstRunStore.open();
    await tester.pumpWidget(
      _wrap(
        const FirstRunSetupSection(),
        overrides: [
          firstRunStoreProvider.overrideWithValue(store),
          desktopFirstRunStepsProvider.overrideWith(
            (_) => _desktopSteps(signIn: true),
          ),
        ],
      ),
    );
    await tester.pump(); // latch microtask

    expect(find.text('Setup · 1/5'), findsOneWidget);
    expect(
      tester.widgetList<CarbonIconIndicator>(find.byType(CarbonIconIndicator)).map((i) => i.kind),
      [
        CarbonIconIndicatorKind.succeeded,
        CarbonIconIndicatorKind.inProgress,
        CarbonIconIndicatorKind.notStarted,
        CarbonIconIndicatorKind.notStarted,
        CarbonIconIndicatorKind.notStarted,
      ],
    );
    // First unchecked step's contextual hint.
    expect(
      find.text('Open a folder to add your first project.'),
      findsOneWidget,
    );

    // The done step is latched into the persisted state.
    final container = ProviderScope.containerOf(
      tester.element(find.byType(FirstRunSetupSection)),
    );
    expect(container.read(firstRunProvider).completedSteps, {
      FirstRunStepIds.signIn,
    });
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets('dismiss hides the card and persists across a restart', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    useInMemoryPrefs();
    final store = await FirstRunStore.open();
    final overrides = [
      firstRunStoreProvider.overrideWithValue(store),
      desktopFirstRunStepsProvider.overrideWith((_) => _desktopSteps()),
    ];
    await tester.pumpWidget(
      _wrap(const FirstRunSetupSection(), overrides: overrides),
    );
    await tester.pump();
    expect(find.text('Setup · 0/5'), findsOneWidget);

    await tester.tap(_dismiss);
    await tester.pump();
    expect(find.text('Setup · 0/5'), findsNothing);
    expect(store.read().checklistDismissed, isTrue);

    // Fresh scope over the same prefs — an app restart — stays hidden.
    await tester.pumpWidget(
      _wrap(
        const FirstRunSetupSection(),
        overrides: [
          firstRunStoreProvider.overrideWithValue(await FirstRunStore.open()),
          desktopFirstRunStepsProvider.overrideWith((_) => _desktopSteps()),
        ],
      ),
    );
    await tester.pump();
    expect(find.text('Setup · 0/5'), findsNothing);
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets('all steps done marks completion, unmounts the card, and never '
      're-shows', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    useInMemoryPrefs();
    final store = await FirstRunStore.open();
    await tester.pumpWidget(
      _wrap(
        const FirstRunSetupSection(),
        overrides: [
          firstRunStoreProvider.overrideWithValue(store),
          desktopFirstRunStepsProvider.overrideWith(
            (_) => _desktopSteps(
              signIn: true,
              openProject: true,
              startSession: true,
              connectPhone: true,
              detectAgent: true,
            ),
          ),
        ],
      ),
    );
    // First frame renders; the microtask then writes checklistCompleted and
    // the card unmounts on the next pump.
    await tester.pump();
    expect(find.text('Setup · 5/5'), findsNothing);
    expect(store.read().checklistCompleted, isTrue);

    // Restart with every live signal regressed (steps unchecked): completion
    // is latched, so the card must not come back.
    await tester.pumpWidget(
      _wrap(
        const FirstRunSetupSection(),
        overrides: [
          firstRunStoreProvider.overrideWithValue(await FirstRunStore.open()),
          desktopFirstRunStepsProvider.overrideWith((_) => _desktopSteps()),
        ],
      ),
    );
    await tester.pump();
    expect(find.textContaining('Setup'), findsNothing);
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets('missing agent guidance renders when it is the first unchecked '
      'step', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    useInMemoryPrefs();
    final store = await FirstRunStore.open();
    await tester.pumpWidget(
      _wrap(
        const FirstRunSetupSection(),
        overrides: [
          firstRunStoreProvider.overrideWithValue(store),
          desktopFirstRunStepsProvider.overrideWith(
            (_) => _desktopSteps(
              signIn: true,
              openProject: true,
              startSession: true,
              connectPhone: true,
            ),
          ),
        ],
      ),
    );
    await tester.pump();

    expect(find.text('Setup · 4/5'), findsOneWidget);
    expect(
      find.text(
        'No coding agent found on this computer. Install one to start a session.',
      ),
      findsOneWidget,
    );
    expect(abWidgetsInScope(tester), isEmpty);
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets(
    'detection shows loading, failure, and retries without claiming completion',
    (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      useInMemoryPrefs();
      final store = await FirstRunStore.open();
      final scan = Completer<Map<String, String?>>();
      var attempts = 0;
      await tester.pumpWidget(
        _wrap(
          const FirstRunSetupSection(),
          scan: () {
            attempts++;
            return attempts == 1 ? scan.future : Future.value({});
          },
          overrides: [
            firstRunStoreProvider.overrideWithValue(store),
            desktopFirstRunStepsProvider.overrideWith(
              (_) => _desktopSteps(
                signIn: true,
                openProject: true,
                startSession: true,
                connectPhone: true,
              ),
            ),
          ],
        ),
      );
      expect(find.text('Checking agents on this computer…'), findsOneWidget);
      expect(find.text('Check again'), findsNothing);
      scan.completeError(StateError('host unavailable'));
      await tester.pump();
      expect(
        find.text('Couldn’t check agents on this computer.'),
        findsOneWidget,
      );
      expect(find.textContaining('No coding agent found'), findsNothing);
      expect(abWidgetsInScope(tester), isEmpty);
      await tester.tap(find.text('Retry'));
      await tester.pump();
      await tester.pump();
      expect(attempts, 2);
      expect(find.textContaining('No coding agent found'), findsOneWidget);
      expect(
        store.read().completedSteps,
        isNot(contains(FirstRunStepIds.detectAgent)),
      );
      debugDefaultTargetPlatformOverride = null;
    },
  );

  testWidgets('collapse folds the steps to the header row, leaves the count '
      'visible, and persists across a restart', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    useInMemoryPrefs();
    final store = await FirstRunStore.open();
    await tester.pumpWidget(
      _wrap(
        const FirstRunSetupSection(),
        overrides: [
          firstRunStoreProvider.overrideWithValue(store),
          desktopFirstRunStepsProvider.overrideWith(
            (_) => _desktopSteps(signIn: true),
          ),
        ],
      ),
    );
    await tester.pump();
    expect(find.text('Sign in'), findsOneWidget);

    // The header row itself is the toggle — tapping its label collapses.
    await tester.tap(find.text('Setup · 1/5'));
    await tester.pump();
    expect(find.text('Setup · 1/5'), findsOneWidget);
    expect(find.text('Sign in'), findsNothing);
    expect(find.text('Open a folder to add your first project.'), findsNothing);
    expect(store.read().checklistCollapsed, isTrue);
    // Collapse is not dismissal: the surface is still live.
    expect(store.read().checklistDismissed, isFalse);

    // Fresh scope over the same prefs — an app restart — stays collapsed.
    await tester.pumpWidget(
      _wrap(
        const FirstRunSetupSection(),
        overrides: [
          firstRunStoreProvider.overrideWithValue(await FirstRunStore.open()),
          desktopFirstRunStepsProvider.overrideWith(
            (_) => _desktopSteps(signIn: true),
          ),
        ],
      ),
    );
    await tester.pump();
    expect(find.text('Setup · 1/5'), findsOneWidget);
    expect(find.text('Sign in'), findsNothing);

    // Fold back open: collapse is a toggle, not a one-way retirement. Asserted
    // on the UI only — this scope holds a second FirstRunStore, and the first
    // one's WithCache cache never sees a write made through the second.
    await tester.tap(find.text('Setup · 1/5'));
    await tester.pump();
    expect(find.text('Sign in'), findsOneWidget);
    expect(
      find.text('Open a folder to add your first project.'),
      findsOneWidget,
    );
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets('dismissing from the header does not also toggle collapse', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    useInMemoryPrefs();
    final store = await FirstRunStore.open();
    await tester.pumpWidget(
      _wrap(
        const FirstRunSetupSection(),
        overrides: [
          firstRunStoreProvider.overrideWithValue(store),
          desktopFirstRunStepsProvider.overrideWith((_) => _desktopSteps()),
        ],
      ),
    );
    await tester.pump();

    // The ✕ is nested inside the collapse-toggling header row; the inner
    // recognizer must win the arena or a dismiss silently collapses too.
    await tester.tap(_dismiss);
    await tester.pump();
    expect(store.read().checklistDismissed, isTrue);
    expect(store.read().checklistCollapsed, isFalse);
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets('sidebar section renders nothing on mobile', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    useInMemoryPrefs();
    final store = await FirstRunStore.open();
    await tester.pumpWidget(
      _wrap(
        const FirstRunSetupSection(),
        overrides: [firstRunStoreProvider.overrideWithValue(store)],
      ),
    );
    await tester.pump();
    expect(find.textContaining('Setup'), findsNothing);
    debugDefaultTargetPlatformOverride = null;
  });

  for (final textScale in [1.0, 1.5]) {
    testWidgets('short mobile checklist scrolls at text scale $textScale', (
      tester,
    ) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      useInMemoryPrefs();
      final stores = await buildTestStoreOverrides();
      addTearDown(stores.close);
      await tester.pumpWidget(
        _wrap(
          MediaQuery(
            data: MediaQueryData(textScaler: TextScaler.linear(textScale)),
            child: const Align(
              alignment: Alignment.topLeft,
              child: SizedBox(
                width: 390,
                height: 180,
                child: MobileHome(),
              ),
            ),
          ),
          overrides: [
            recentSessionsProvider.overrideWith((_) => const []),
            projectViewsProvider.overrideWithValue(const []),
            ...stores.overrides,
            sidebarGroupByProvider.overrideWithValue(SidebarGroupBy.date),
            pickerSourcesProvider.overrideWithValue(const <PickerSource>[]),
            accountAgentsProvider.overrideWith((_) async => const []),
          ],
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      final scrollable = find.descendant(
        of: find.byType(MobileHome),
        matching: find.byType(Scrollable),
      );
      await tester.scrollUntilVisible(
        find.text(kDemoEntryLabel),
        100,
        scrollable: scrollable,
      );
      await tester.pumpAndSettle();
      expect(find.text(kDemoEntryLabel).hitTestable(), findsOneWidget);
      expect(tester.takeException(), isNull);
      debugDefaultTargetPlatformOverride = null;
    });
  }

  testWidgets('mobile checklist renders in the empty home for a '
      'no-machine account', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    useInMemoryPrefs();
    final stores = await buildTestStoreOverrides();
    addTearDown(stores.close);
    await tester.pumpWidget(
      _wrap(
        const MobileHome(),
        carbon: true,
        overrides: [
          recentSessionsProvider.overrideWith((_) => const []),
          projectViewsProvider.overrideWithValue(const []),
          ...stores.overrides,
          sidebarGroupByProvider.overrideWithValue(SidebarGroupBy.date),
          pickerSourcesProvider.overrideWithValue(const <PickerSource>[]),
          // No machines on the account → step 1 unchecked, no network.
          accountAgentsProvider.overrideWith((_) async => const []),
        ],
      ),
    );
    await tester.pump();
    expect(find.text('Connect a machine'), findsOneWidget);
    expect(
      find.text('Install Antgrid on your computer and sign in there'),
      findsOneWidget,
    );
    expect(
      find.text("Turn on Remote in that computer's title bar"),
      findsOneWidget,
    );
    // The first unchecked step reads as in progress, the rest as not started.
    final kinds = tester
        .widgetList<CarbonIconIndicator>(find.byType(CarbonIconIndicator))
        .map((i) => i.kind)
        .toList();
    expect(kinds, [
      CarbonIconIndicatorKind.inProgress,
      CarbonIconIndicatorKind.notStarted,
      CarbonIconIndicatorKind.notStarted,
    ]);
    expect(abWidgetsInScope(tester), isEmpty);
    expect(
      find.text("Pull down to refresh once you've done a step."),
      findsOneWidget,
    );
    expect(find.text('No projects yet'), findsNothing);

    // Dismissing swaps to the plain empty state and persists.
    await tester.tap(
      find.byWidgetPredicate(
        (w) =>
            w is CarbonButton && w.semanticLabel == "Dismiss — won't show again",
      ),
    );
    await tester.pump();
    expect(find.text('Connect a machine'), findsNothing);
    expect(find.text('No projects yet'), findsOneWidget);
    expect(
      ProviderScope.containerOf(tester.element(find.byType(MobileHome)))
          .read(firstRunStoreProvider)
          .read()
          .checklistDismissed,
      isTrue,
    );
    debugDefaultTargetPlatformOverride = null;
  });
}
