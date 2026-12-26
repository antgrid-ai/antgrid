import 'dart:ui' show Tristate;

import 'package:antgrid/design/ab_carbon_theme.dart';
import 'package:antgrid/design/ab_theme.dart';
import 'package:antgrid/models/settings_section.dart';
import 'package:antgrid/providers/auth.dart';
import 'package:antgrid/screens/app_settings_screen.dart';
import 'package:antgrid/services/account_api.dart';
import 'package:antgrid/widgets/carbon_inline_confirm.dart';
import 'package:antgrid/services/app_settings_service.dart';
import 'package:antgrid/services/auth_service.dart';
import 'package:antgrid/widgets/carbon_choice_tile.dart';
import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/foundation.dart'
    show debugDefaultTargetPlatformOverride;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/carbon_guard.dart';
import '../helpers/prefs_test_mock.dart';

class _FakeAccountApi extends Fake implements AccountApi {
  _FakeAccountApi(this.result);

  final DeleteAccountResult result;
  int calls = 0;

  @override
  Future<DeleteAccountReply> deleteAccount() async {
    calls++;
    return (result: result, message: null);
  }
}

/// Pumps the screen on a desktop-density viewport and hands [body] the
/// container. The platform override is cleared inside the body: the binding
/// asserts every foundation debug variable is unset before tearDown.
Future<void> _withSettings(
  WidgetTester tester,
  Future<void> Function(ProviderContainer container) body, {
  Size size = const Size(1000, 800),
  VoidCallback? onClose,
  bool signedIn = true,
  AccountApi? account,
  Map<String, Object> seed = const {},
}) async {
  try {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    useInMemoryPrefs(seed);
    final prefs = await openAppSettingsPrefs();
    final service = AppSettingsService(prefs, AppSettings.fromPrefs(prefs));
    late ProviderContainer container;
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appSettingsServiceProvider.overrideWith(() => service),
          if (account != null) accountApiProvider.overrideWithValue(account),
          currentUserProvider.overrideWith(
            (ref) => signedIn
                ? CurrentUser(userId: 'u-1', email: 'a@b.test')
                : null,
          ),
        ],
        child: Consumer(
          builder: (context, ref, _) {
            container = ProviderScope.containerOf(context);
            return MaterialApp(
              theme: buildAbTheme(),
              home: AppSettingsScreen(onClose: onClose),
            );
          },
        ),
      ),
    );
    await tester.pumpAndSettle();
    await body(container);
  } finally {
    debugDefaultTargetPlatformOverride = null;
  }
}

Future<void> _tap(WidgetTester tester, Finder finder) async {
  await tester.ensureVisible(finder);
  await tester.pumpAndSettle();
  await tester.tap(finder);
  await tester.pumpAndSettle();
}

/// Whether the tile named [label] in [section] announces itself selected.
/// Scoped to a section, so a label is never ambiguous across sections.
Tristate _selected(
  WidgetTester tester,
  String label, {
  SettingsSection section = SettingsSection.uiSize,
}) => tester
    .getSemantics(
      find.descendant(
        of: find.byKey(settingsSectionKey(section)),
        matching: find.bySemanticsLabel(label),
      ),
    )
    .getSemanticsData()
    .flagsCollection
    .isSelected;

void main() {
  testWidgets('the screen draws no Ab widget inside its Carbon scope', (
    tester,
  ) async {
    await _withSettings(tester, (_) async {
      expect(abWidgetsInScope(tester), isEmpty);
    });
  });

  testWidgets('the header names the surface and closes it', (tester) async {
    var closed = 0;
    await _withSettings(tester, onClose: () => closed++, (_) async {
      expect(find.text('App settings'), findsOneWidget);
      await tester.tap(
        find.byWidgetPredicate(
          (w) => w is CarbonButton && w.semanticLabel == 'Close settings',
        ),
      );
      await tester.pumpAndSettle();
      expect(closed, 1);
    });
  });

  testWidgets('the body is one eager scroller with sentence-case titles', (
    tester,
  ) async {
    await _withSettings(tester, (_) async {
      expect(find.byType(SingleChildScrollView), findsOneWidget);
      for (final title in [
        'Appearance',
        'UI size',
        'Accessibility',
        'Files',
        'Privacy',
        'Account',
      ]) {
        expect(find.text(title), findsOneWidget, reason: title);
      }
      expect(find.text('APPEARANCE'), findsNothing);
    });
  });

  testWidgets('the column is start-aligned and no wider than 672', (
    tester,
  ) async {
    await _withSettings(tester, (_) async {
      final rect = tester.getRect(find.byType(CarbonFormSection).first);
      expect(rect.width, lessThanOrEqualTo(672));
      expect(rect.left, lessThan(40));
    });
  });

  testWidgets('a UI size tile applies its scale and announces selection', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    await _withSettings(tester, (container) async {
      expect(_selected(tester, 'Default'), Tristate.isTrue);
      expect(_selected(tester, 'Large'), Tristate.isFalse);

      await _tap(tester, find.text('Large'));

      expect(container.read(appSettingsServiceProvider).uiScale, 1.30);
      expect(_selected(tester, 'Large'), Tristate.isTrue);
      expect(_selected(tester, 'Default'), Tristate.isFalse);
    });
    semantics.dispose();
  });

  testWidgets('a theme tile applies its Carbon theme', (tester) async {
    final semantics = tester.ensureSemantics();
    await _withSettings(tester, (container) async {
      expect(_selected(tester, 'System', section: SettingsSection.appearance), Tristate.isTrue);
      await _tap(tester, find.text('Gray 90'));
      expect(
        container.read(appSettingsServiceProvider).theme,
        AbAppTheme.gray90,
      );
      expect(_selected(tester, 'Gray 90', section: SettingsSection.appearance), Tristate.isTrue);
      expect(_selected(tester, 'System', section: SettingsSection.appearance), Tristate.isFalse);
    });
    semantics.dispose();
  });

  testWidgets('an accent tile applies its accent', (tester) async {
    final semantics = tester.ensureSemantics();
    await _withSettings(tester, (container) async {
      expect(_selected(tester, 'Blue', section: SettingsSection.appearance), Tristate.isTrue);
      await _tap(tester, find.text('Teal'));
      expect(
        container.read(appSettingsServiceProvider).accent,
        AbAccent.teal,
      );
      expect(_selected(tester, 'Teal', section: SettingsSection.appearance), Tristate.isTrue);
    });
    semantics.dispose();
  });

  testWidgets('every tile owns a focusable interaction of its own', (
    tester,
  ) async {
    await _withSettings(tester, (_) async {
      final tiles = find.byType(CarbonChoiceTile);
      final count =
          AbAppTheme.values.length + AbAccent.values.length + 4; // + UI sizes
      expect(tiles, findsNWidgets(count));
      expect(
        find.descendant(of: tiles, matching: find.byType(CarbonInteraction)),
        findsNWidgets(count),
      );
    });
  });

  testWidgets('Reset appearance restores the theme and nothing else', (
    tester,
  ) async {
    await _withSettings(
      tester,
      seed: {'app.telemetry.enabled': false, 'antgrid.reduce_motion.v1': true},
      (container) async {
        await _tap(tester, find.text('Gray 10'));
        await _tap(tester, find.text('Magenta'));
        final before = container.read(appSettingsServiceProvider);
        expect(before.theme, AbAppTheme.gray10);
        expect(before.accent, AbAccent.magenta);

        await _tap(tester, find.text('Reset appearance'));
        final settings = container.read(appSettingsServiceProvider);
        expect(settings.theme, AppSettings.defaults.theme);
        expect(settings.accent, AppSettings.defaults.accent);
        expect(settings.telemetryEnabled, isFalse);
        expect(settings.reduceMotion, isTrue);
      },
    );
  });

  testWidgets('signed out, the Account section is not offered', (
    tester,
  ) async {
    await _withSettings(tester, signedIn: false, (_) async {
      expect(find.text('Delete account'), findsNothing);
      expect(find.text('Manage password'), findsNothing);
      expect(
        find.byKey(settingsSectionKey(SettingsSection.account)),
        findsNothing,
      );
    });
  });

  CarbonButton deleteButton(WidgetTester tester) => tester.widget<CarbonButton>(
    find.widgetWithText(CarbonButton, 'Delete account'),
  );

  testWidgets('Delete account asks in place, and needs the exact word', (
    tester,
  ) async {
    final api = _FakeAccountApi(DeleteAccountResult.blockedByTeam);
    await _withSettings(tester, account: api, (_) async {
      await _tap(tester, find.text('Delete account'));
      expect(find.byType(CarbonModal), findsNothing);
      expect(find.byType(CarbonInlineConfirm), findsOneWidget);
      expect(find.text('Type DELETE to confirm'), findsOneWidget);
      final field = find.descendant(
        of: find.byType(CarbonInlineConfirm),
        matching: find.byType(EditableText),
      );
      expect(tester.widget<EditableText>(field).focusNode.hasFocus, isTrue);
      expect(deleteButton(tester).onPressed, isNull);

      await tester.enterText(field, 'delete');
      await tester.pump();
      expect(deleteButton(tester).onPressed, isNull);

      await tester.enterText(field, 'DELETE');
      await tester.pump();
      await _tap(tester, find.widgetWithText(CarbonButton, 'Delete account'));

      // The server's refusal is explained where the question was.
      expect(api.calls, 1);
      expect(find.byType(CarbonInlineConfirm), findsNothing);
      expect(find.byType(CarbonModal), findsNothing);
      expect(
        find.textContaining(
          'Remove your team members first',
          findRichText: true,
        ),
        findsOneWidget,
      );
      expect(find.text('Manage team'), findsOneWidget);
    });
  });

  testWidgets('Escape leaves the delete question and refocuses its button', (
    tester,
  ) async {
    final api = _FakeAccountApi(DeleteAccountResult.error);
    await _withSettings(tester, account: api, (_) async {
      await _tap(tester, find.text('Delete account'));
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(find.byType(CarbonInlineConfirm), findsNothing);
      expect(api.calls, 0);
      expect(deleteButton(tester).focusNode!.hasFocus, isTrue);
    });
  });

  testWidgets('a failed delete stays on the question', (tester) async {
    final api = _FakeAccountApi(DeleteAccountResult.error);
    await _withSettings(tester, account: api, (_) async {
      await _tap(tester, find.text('Delete account'));
      await tester.enterText(
        find.descendant(
          of: find.byType(CarbonInlineConfirm),
          matching: find.byType(EditableText),
        ),
        'DELETE',
      );
      await tester.pump();
      await _tap(tester, find.widgetWithText(CarbonButton, 'Delete account'));
      expect(
        find.textContaining('Could not delete account', findRichText: true),
        findsOneWidget,
      );
      expect(find.byType(CarbonInlineConfirm), findsOneWidget);
      expect(deleteButton(tester).onPressed, isNotNull);
    });
  });

  testWidgets('a phone lays the tiles out without overflow', (tester) async {
    await _withSettings(tester, size: const Size(390, 844), (_) async {
      await tester.ensureVisible(find.text('Large'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(tester.getRect(find.text('Large')).right, lessThanOrEqualTo(390));
    });
  });
}
