import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:antgrid/design/ab_carbon_theme.dart';
import 'package:antgrid/design/ab_colors.dart';
import 'package:antgrid/design/ab_theme.dart';
import 'package:antgrid/main.dart' show appThemesFor, systemBarStyleFor;
import 'package:antgrid/services/app_settings_service.dart';
import 'package:carbon_flutter/carbon_flutter.dart';

import '../helpers/prefs_test_mock.dart';

const _probeKey = Key('probe');

/// AbApp's theme wiring — [appThemesFor] under ThemeMode.system, with
/// [systemBarStyleFor] read off the resolved theme — without the auth/update
/// home subtree.
class _Harness extends ConsumerWidget {
  const _Harness();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final themes = appThemesFor(ref.watch(appSettingsServiceProvider));
    return MaterialApp(
      theme: themes.light,
      darkTheme: themes.dark,
      themeMode: ThemeMode.system,
      themeAnimationStyle: AnimationStyle.noAnimation,
      builder: (context, child) => AnnotatedRegion<SystemUiOverlayStyle>(
        value: systemBarStyleFor(context.antgrid),
        child: child!,
      ),
      home: const SizedBox.shrink(key: _probeKey),
    );
  }
}

AbColors _paletteOf(CarbonThemeScheme scheme) =>
    buildAbTheme(scheme: scheme).extension<AbColors>()!;

void main() {
  group('systemBarStyleFor', () {
    for (final scheme in [CarbonThemeScheme.gray90, CarbonThemeScheme.gray100]) {
      test('${scheme.name} -> light bar icons over transparent bars', () {
        final style = systemBarStyleFor(_paletteOf(scheme));
        expect(style.statusBarColor, Colors.transparent);
        expect(style.systemNavigationBarColor, Colors.transparent);
        expect(style.statusBarIconBrightness, Brightness.light);
        expect(style.systemNavigationBarIconBrightness, Brightness.light);
        // iOS semantics: brightness of the bar BACKGROUND, inverse of icons.
        expect(style.statusBarBrightness, Brightness.dark);
      });
    }

    for (final scheme in [CarbonThemeScheme.white, CarbonThemeScheme.gray10]) {
      test('${scheme.name} -> dark bar icons over transparent bars', () {
        final style = systemBarStyleFor(_paletteOf(scheme));
        expect(style.statusBarColor, Colors.transparent);
        expect(style.systemNavigationBarColor, Colors.transparent);
        expect(style.statusBarIconBrightness, Brightness.dark);
        expect(style.systemNavigationBarIconBrightness, Brightness.dark);
        expect(style.statusBarBrightness, Brightness.light);
      });
    }
  });

  group('appThemesFor', () {
    CarbonThemeScheme schemeOf(ThemeData theme) =>
        theme.extension<AbCarbonPalette>()!.scheme;

    test('System is White under OS light and Gray 100 under OS dark', () {
      final themes = appThemesFor(AppSettings.defaults);
      expect(AppSettings.defaults.theme, AbAppTheme.system);
      expect(schemeOf(themes.light), CarbonThemeScheme.white);
      expect(schemeOf(themes.dark), CarbonThemeScheme.gray100);
    });

    for (final theme in AbAppTheme.values.where((t) => t != AbAppTheme.system)) {
      test('${theme.label} is the same theme under either OS mode', () {
        final themes = appThemesFor(
          AppSettings.defaults.copyWith(theme: theme),
        );
        expect(themes.dark, same(themes.light));
        expect(schemeOf(themes.light), theme.schemeUnder(Brightness.light));
      });
    }

    test('the accent reaches both sides', () {
      final themes = appThemesFor(
        AppSettings.defaults.copyWith(accent: AbAccent.cyan),
      );
      for (final theme in [themes.light, themes.dark]) {
        final carbon = theme.extension<AbCarbonPalette>()!;
        expect(
          carbon.colors.interactive,
          carbonColorsFor(carbon.scheme, AbAccent.cyan).interactive,
        );
      }
    });
  });

  testWidgets('System tracks live OS flips; a fixed theme ignores them', (
    tester,
  ) async {
    useInMemoryPrefs();
    final prefs = await openAppSettingsPrefs();
    final service = AppSettingsService(prefs, AppSettings.fromPrefs(prefs));

    tester.platformDispatcher.platformBrightnessTestValue = Brightness.dark;
    addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [appSettingsServiceProvider.overrideWith(() => service)],
        child: const _Harness(),
      ),
    );

    Color ground() => Theme.of(
      tester.element(find.byKey(_probeKey)),
    ).extension<AbColors>()!.bgDeepest;
    Brightness barIcons() => tester
        .widget<AnnotatedRegion<SystemUiOverlayStyle>>(
          find.byType(AnnotatedRegion<SystemUiOverlayStyle>),
        )
        .value
        .statusBarIconBrightness!;

    expect(ground(), CarbonThemeScheme.gray100.colors.background);
    expect(barIcons(), Brightness.light);

    tester.platformDispatcher.platformBrightnessTestValue = Brightness.light;
    await tester.pump();
    expect(ground(), CarbonThemeScheme.white.colors.background);
    expect(barIcons(), Brightness.dark);

    await service.setTheme(AbAppTheme.gray90);
    await tester.pump();
    expect(ground(), CarbonThemeScheme.gray90.colors.background);
    expect(barIcons(), Brightness.light);

    tester.platformDispatcher.platformBrightnessTestValue = Brightness.dark;
    await tester.pump();
    expect(ground(), CarbonThemeScheme.gray90.colors.background);
  });
}
