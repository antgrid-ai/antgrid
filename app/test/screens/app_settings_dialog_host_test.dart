// On desktop the appSettings surface is a modal over the workbench, not a pane.
// The surface provider stays the source of truth (deep links, history and the
// account footer all write it), so the host has to keep exactly one dialog
// route in step with it in both directions.
import 'package:antgrid/design/ab_carbon.dart';
import 'package:antgrid/design/ab_theme.dart';
import 'package:antgrid/providers/auth.dart';
import 'package:antgrid/providers/ui_attention_providers.dart';
import 'package:antgrid/providers/value_controller.dart';
import 'package:antgrid/screens/app_settings_dialog.dart';
import 'package:antgrid/screens/app_settings_screen.dart';
import 'package:antgrid/services/app_settings_service.dart';
import 'package:antgrid/services/auth_service.dart';
import 'package:flutter/foundation.dart'
    show debugDefaultTargetPlatformOverride;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/prefs_test_mock.dart';

final _dialog = find.byType(AppSettingsScreen, skipOffstage: false);

/// Mounts the host over a placeholder workbench and hands [body] the container
/// and a context that sits under the navigator.
Future<void> _withHost(
  WidgetTester tester,
  Future<void> Function(ProviderContainer container, BuildContext context)
  body, {
  WorkbenchSurface initial = WorkbenchSurface.workspace,
}) async {
  try {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    tester.view.physicalSize = const Size(1000, 700);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    useInMemoryPrefs();
    final prefs = await openAppSettingsPrefs();
    final service = AppSettingsService(prefs, AppSettings.fromPrefs(prefs));
    late ProviderContainer container;
    late BuildContext hostContext;
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appSettingsServiceProvider.overrideWith(() => service),
          currentUserProvider.overrideWith(
            (ref) => CurrentUser(userId: 'u-1', email: 'a@b.test'),
          ),
          workbenchSurfaceProvider.overrideWith(
            () => ValueController(initial),
          ),
        ],
        child: MaterialApp(
          theme: buildAbTheme(),
          home: AbCarbonScope(
            child: Builder(
              builder: (context) {
                container = ProviderScope.containerOf(context);
                hostContext = context;
                return const AppSettingsDialogHost(
                  child: Scaffold(body: Text('workbench')),
                );
              },
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await body(container, hostContext);
  } finally {
    debugDefaultTargetPlatformOverride = null;
  }
}

void _setSurface(ProviderContainer c, WorkbenchSurface s) =>
    c.read(workbenchSurfaceProvider.notifier).set(s);

void main() {
  testWidgets('writing appSettings opens the dialog over the workbench', (
    tester,
  ) async {
    await _withHost(tester, (c, _) async {
      expect(_dialog, findsNothing);
      _setSurface(c, WorkbenchSurface.appSettings);
      await tester.pumpAndSettle();
      expect(_dialog, findsOneWidget);
      // Onstage: an opaque route would have taken the workbench offstage.
      expect(find.text('workbench'), findsOneWidget);
    });
  });

  testWidgets('a surface already appSettings at mount opens after first frame', (
    tester,
  ) async {
    await _withHost(
      tester,
      initial: WorkbenchSurface.appSettings,
      (c, _) async {
        expect(_dialog, findsOneWidget);
      },
    );
  });

  testWidgets('Escape closes the dialog and moves the surface off settings', (
    tester,
  ) async {
    await _withHost(tester, (c, _) async {
      _setSurface(c, WorkbenchSurface.appSettings);
      await tester.pumpAndSettle();
      expect(_dialog, findsOneWidget);

      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();

      expect(_dialog, findsNothing);
      expect(c.read(workbenchSurfaceProvider), isNot(WorkbenchSurface.appSettings));
    });
  });

  testWidgets('a scrim tap closes the dialog and moves the surface', (
    tester,
  ) async {
    await _withHost(tester, (c, _) async {
      _setSurface(c, WorkbenchSurface.appSettings);
      await tester.pumpAndSettle();

      await tester.tapAt(const Offset(2, 2));
      await tester.pumpAndSettle();

      expect(_dialog, findsNothing);
      expect(c.read(workbenchSurfaceProvider), isNot(WorkbenchSurface.appSettings));
    });
  });

  testWidgets('the surface leaving appSettings removes the dialog', (
    tester,
  ) async {
    await _withHost(tester, (c, _) async {
      _setSurface(c, WorkbenchSurface.appSettings);
      await tester.pumpAndSettle();
      expect(_dialog, findsOneWidget);

      _setSurface(c, WorkbenchSurface.memory);
      await tester.pumpAndSettle();

      expect(_dialog, findsNothing);
      expect(c.read(workbenchSurfaceProvider), WorkbenchSurface.memory);
    });
  });

  testWidgets('a route stacked above the dialog survives its removal', (
    tester,
  ) async {
    await _withHost(tester, (c, context) async {
      _setSurface(c, WorkbenchSurface.appSettings);
      await tester.pumpAndSettle();

      Navigator.of(context, rootNavigator: true).push(
        MaterialPageRoute<void>(
          builder: (_) => const Scaffold(body: Text('above')),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('above'), findsOneWidget);

      _setSurface(c, WorkbenchSurface.workspace);
      await tester.pumpAndSettle();

      expect(_dialog, findsNothing);
      expect(find.text('above'), findsOneWidget);
    });
  });

  testWidgets('settings can be reopened after being closed', (tester) async {
    await _withHost(tester, (c, _) async {
      _setSurface(c, WorkbenchSurface.appSettings);
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(_dialog, findsNothing);

      _setSurface(c, WorkbenchSurface.appSettings);
      await tester.pumpAndSettle();
      expect(_dialog, findsOneWidget);
    });
  });

  // Two settings screens mounted together would collide on their global
  // section keys, which throws.
  testWidgets('reopening during the exit transition waits for it to finish', (
    tester,
  ) async {
    await _withHost(tester, (c, _) async {
      _setSurface(c, WorkbenchSurface.appSettings);
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pump(const Duration(milliseconds: 40));
      expect(_dialog, findsOneWidget, reason: 'still animating out');

      _setSurface(c, WorkbenchSurface.appSettings);
      for (var i = 0; i < 4; i++) {
        await tester.pump(const Duration(milliseconds: 20));
        expect(_dialog, findsOneWidget);
      }
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(_dialog, findsOneWidget);
      expect(c.read(workbenchSurfaceProvider), WorkbenchSurface.appSettings);
    });
  });
}
