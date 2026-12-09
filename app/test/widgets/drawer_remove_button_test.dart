// DrawerRemoveButton owns two guarantees that no row test sees: focus lands
// back on its trigger however the menu or the confirm modal closes, and the
// hover latch it took is released even when the trigger unmounts under an open
// menu. Hosted bare, with a recording latch, so the assertions are about the
// button and not about whichever row mounts it.
import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/foundation.dart'
    show debugDefaultTargetPlatformOverride, TargetPlatform;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show LogicalKeyboardKey;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';

import 'package:antgrid/design/ab_carbon.dart';
import 'package:antgrid/models/ab_project.dart';
import 'package:antgrid/models/drawer_entry.dart';
import 'package:antgrid/providers/projects.dart';
import 'package:antgrid/widgets/drawer_entry_row.dart';

import '../helpers/prefs_test_mock.dart';
import '../helpers/test_store_overrides.dart';

const _projectId = 'beta-local';
const _projectName = 'Beta local';

AbProject _project() => AbProject(
  projectId: _projectId,
  folder: '/tmp/$_projectId',
  displayName: _projectName,
  hostDeviceUuid: _projectId,
  hostMachineName: '',
  lastOpenedAt: DateTime(2026, 1, 1),
);

class _SpyProjects extends ProjectsNotifier {
  static final removed = <String>[];

  @override
  List<AbProject> build() => [_project()];

  @override
  Future<void> remove(String id) async {
    removed.add(id);
  }
}

Finder _trigger() => find.byWidgetPredicate(
  (w) =>
      w is CarbonOverflowMenu &&
      w.semanticLabel == 'Actions for $_projectName',
  description: 'overflow menu "Actions for $_projectName"',
);

bool _focusIsWithin(Finder trigger) {
  final focused = FocusManager.instance.primaryFocus?.context;
  if (focused == null) return false;
  final target = trigger.evaluate().single;
  var inside = false;
  focused.visitAncestorElements((e) {
    if (e == target) inside = true;
    return !inside;
  });
  return inside;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late TestStoreOverrides stores;
  late List<bool> latches;
  late ValueNotifier<bool> mounted;

  setUp(() async {
    useInMemoryPrefs();
    stores = await buildTestStoreOverrides();
    _SpyProjects.removed.clear();
    latches = [];
    mounted = ValueNotifier(true);
  });

  tearDown(() async {
    mounted.dispose();
    await stores.close();
  });

  Future<void> pumpButton(WidgetTester tester) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          ...stores.overrides,
          projectsProvider.overrideWith(_SpyProjects.new),
        ],
        child: MaterialApp(
          home: AbCarbonScope(
            child: Scaffold(
              body: Align(
                alignment: Alignment.topLeft,
                child: ValueListenableBuilder<bool>(
                  valueListenable: mounted,
                  builder: (context, show, _) => show
                      ? DrawerRemoveButton(
                          entry: LocalProjectEntry(_project()),
                          onLatch: latches.add,
                        )
                      : const SizedBox.shrink(),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
  }

  Future<void> openMenuAndChoose(WidgetTester tester) async {
    await tester.tap(_trigger());
    await tester.pumpAndSettle();
    await tester.tap(find.text('Remove from history'));
    await tester.pumpAndSettle();
  }

  Future<void> tabToTrigger(WidgetTester tester) async {
    for (var i = 0; i < 8 && !_focusIsWithinSafe(); i++) {
      await tester.sendKeyEvent(LogicalKeyboardKey.tab);
      await tester.pump();
    }
    expect(_focusIsWithin(_trigger()), isTrue, reason: 'Tab never reached it');
  }

  for (final platform in [TargetPlatform.android, TargetPlatform.windows]) {
    testWidgets('Cancel returns focus to the trigger and frees the latch on '
        '$platform', (tester) async {
      debugDefaultTargetPlatformOverride = platform;
      try {
        await pumpButton(tester);

        await openMenuAndChoose(tester);
        expect(find.text('Remove $_projectName?'), findsOneWidget);
        await tester.tap(find.text('Cancel'));
        await tester.pumpAndSettle();

        expect(_SpyProjects.removed, isEmpty);
        // The menu and the modal each restore a focus target that no longer
        // exists as they unwind; only the second, post-frame request in
        // _restoreFocus lands on the live trigger after they finish.
        expect(_focusIsWithin(_trigger()), isTrue);
        // Dropping _releaseLatchAfterFrame leaves the last event true and the
        // row revealed forever.
        expect(latches.last, isFalse);
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    });
  }

  testWidgets('Confirm removes once and frees the latch', (tester) async {
    await pumpButton(tester);
    await openMenuAndChoose(tester);
    await tester.tap(find.text('Remove'));
    await tester.pumpAndSettle();

    expect(_SpyProjects.removed, [_projectId]);
    expect(latches.last, isFalse);
  });

  testWidgets('the latch is held for as long as the menu is open', (
    tester,
  ) async {
    await pumpButton(tester);
    await tester.tap(_trigger());
    await tester.pumpAndSettle();

    expect(latches, [true]);
  });

  testWidgets('Escape on an open menu returns focus to the trigger', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    try {
      await pumpButton(tester);
      await tester.tap(_trigger());
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(find.text('Remove from history'), findsNothing);
      // Without _restoreFocus on close, focus stays on the overlay scope that
      // just unmounted and the keyboard user loses their place.
      expect(_focusIsWithin(_trigger()), isTrue);
      expect(latches.last, isFalse);
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });

  testWidgets('keyboard opens the menu, chooses the item, Escape cancels', (
    tester,
  ) async {
    await pumpButton(tester);
    await tabToTrigger(tester);

    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(find.text('Remove from history'), findsOneWidget);

    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(find.text('Remove $_projectName?'), findsOneWidget);

    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();

    expect(find.text('Remove $_projectName?'), findsNothing);
    expect(_SpyProjects.removed, isEmpty);
    expect(_focusIsWithin(_trigger()), isTrue);
  });

  testWidgets('Space opens the menu too', (tester) async {
    await pumpButton(tester);
    await tabToTrigger(tester);

    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    await tester.pumpAndSettle();

    expect(find.text('Remove from history'), findsOneWidget);
  });

  testWidgets('a trigger unmounted under its open menu releases the latch', (
    tester,
  ) async {
    await pumpButton(tester);
    await tester.tap(_trigger());
    await tester.pumpAndSettle();
    expect(latches, [true]);

    // The package reports no close when the trigger unmounts under an open
    // menu, so only dispose can free the latch. Removing the `_menuOpen`
    // release in dispose leaves the list at [true].
    mounted.value = false;
    await tester.pumpAndSettle();

    expect(_trigger(), findsNothing);
    expect(latches.last, isFalse);
  });
}

bool _focusIsWithinSafe() {
  final finder = _trigger();
  return finder.evaluate().isNotEmpty && _focusIsWithin(finder);
}
