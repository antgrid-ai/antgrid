import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart'
    show SharedPreferencesWithCache;
import 'package:antgrid/design/ab_carbon_theme.dart';
import 'package:antgrid/services/app_settings_service.dart';

import '../helpers/prefs_test_mock.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('AppSettings.uiScale', () {
    test('defaults to 1.0 when no key is set', () async {
      useInMemoryPrefs();
      final prefs = await openAppSettingsPrefs();

      final settings = AppSettings.fromPrefs(prefs);

      expect(settings.uiScale, 1.0);
    });

    test('round-trips through SharedPreferences', () async {
      useInMemoryPrefs({'antgrid.ui_scale.v1': 1.15});
      final prefs = await openAppSettingsPrefs();

      final settings = AppSettings.fromPrefs(prefs);

      expect(settings.uiScale, 1.15);
    });

    test('setUiScale persists the value', () async {
      useInMemoryPrefs();
      final prefs = await openAppSettingsPrefs();
      final container = ProviderContainer(
        overrides: [
          appSettingsServiceProvider.overrideWith(
            () => AppSettingsService(prefs, AppSettings.fromPrefs(prefs)),
          ),
        ],
      );
      addTearDown(container.dispose);
      final service = container.read(appSettingsServiceProvider.notifier);

      await service.setUiScale(1.3);

      expect(prefs.getDouble('antgrid.ui_scale.v1'), 1.3);
      expect(service.state.uiScale, 1.3);
    });

    test('reset() clears uiScale back to 1.0', () async {
      useInMemoryPrefs({'antgrid.ui_scale.v1': 1.3});
      final prefs = await openAppSettingsPrefs();
      final container = ProviderContainer(
        overrides: [
          appSettingsServiceProvider.overrideWith(
            () => AppSettingsService(prefs, AppSettings.fromPrefs(prefs)),
          ),
        ],
      );
      addTearDown(container.dispose);
      final service = container.read(appSettingsServiceProvider.notifier);

      await service.reset();

      expect(service.state.uiScale, 1.0);
      expect(prefs.getDouble('antgrid.ui_scale.v1'), isNull);
    });
  });

  group('AppSettings.terminalZoom', () {
    Future<AppSettingsService> makeService({
      Map<String, Object> seed = const {},
    }) async {
      useInMemoryPrefs(seed);
      final prefs = await openAppSettingsPrefs();
      final container = ProviderContainer(
        overrides: [
          appSettingsServiceProvider.overrideWith(
            () => AppSettingsService(prefs, AppSettings.fromPrefs(prefs)),
          ),
        ],
      );
      addTearDown(container.dispose);
      return container.read(appSettingsServiceProvider.notifier);
    }

    test('defaults to 1.0 when no key is set', () async {
      useInMemoryPrefs();
      final prefs = await openAppSettingsPrefs();

      final settings = AppSettings.fromPrefs(prefs);

      expect(settings.terminalZoom, 1.0);
    });

    test('round-trips through SharedPreferences', () async {
      useInMemoryPrefs({'antgrid.terminal_zoom.v1': 1.5});
      final prefs = await openAppSettingsPrefs();

      final settings = AppSettings.fromPrefs(prefs);

      expect(settings.terminalZoom, 1.5);
    });

    test('setTerminalZoom persists the value', () async {
      final service = await makeService();

      await service.setTerminalZoom(1.5);

      expect(service.state.terminalZoom, 1.5);
    });

    test('setTerminalZoom clamps below the 0.5 floor', () async {
      final service = await makeService();

      await service.setTerminalZoom(0.2);

      expect(service.state.terminalZoom, 0.5);
    });

    test('setTerminalZoom clamps above the 3.0 ceiling', () async {
      final service = await makeService();

      await service.setTerminalZoom(9.0);

      expect(service.state.terminalZoom, 3.0);
    });

    test('reset() clears terminalZoom back to 1.0', () async {
      final service = await makeService(
        seed: {'antgrid.terminal_zoom.v1': 2.0},
      );
      expect(service.state.terminalZoom, 2.0);

      await service.reset();

      expect(service.state.terminalZoom, 1.0);
    });
  });

  Future<AppSettingsService> makeService({
    Map<String, Object> seed = const {},
  }) async {
    useInMemoryPrefs(seed);
    final prefs = await openAppSettingsPrefs();
    final container = ProviderContainer(
      overrides: [
        appSettingsServiceProvider.overrideWith(
          () => AppSettingsService(prefs, AppSettings.fromPrefs(prefs)),
        ),
      ],
    );
    addTearDown(container.dispose);
    return container.read(appSettingsServiceProvider.notifier);
  }

  group('AppSettings.reduceMotion', () {
    test('defaults to false when no key is set', () async {
      useInMemoryPrefs();
      final prefs = await openAppSettingsPrefs();

      final settings = AppSettings.fromPrefs(prefs);

      expect(settings.reduceMotion, isFalse);
    });

    test('round-trips through SharedPreferences', () async {
      useInMemoryPrefs({'antgrid.reduce_motion.v1': true});
      final prefs = await openAppSettingsPrefs();

      final settings = AppSettings.fromPrefs(prefs);

      expect(settings.reduceMotion, isTrue);
    });

    test('setReduceMotion persists the value', () async {
      final service = await makeService();

      await service.setReduceMotion(true);

      expect(service.state.reduceMotion, isTrue);
    });

    test('reset() clears reduceMotion back to false', () async {
      final service = await makeService(
        seed: {'antgrid.reduce_motion.v1': true},
      );
      expect(service.state.reduceMotion, isTrue);

      await service.reset();

      expect(service.state.reduceMotion, isFalse);
    });
  });

  group('AppSettings.theme and accent', () {
    test('default to System and Blue when no key is set', () async {
      useInMemoryPrefs();
      final settings = AppSettings.fromPrefs(await openAppSettingsPrefs());

      expect(settings.theme, AbAppTheme.system);
      expect(settings.accent, AbAccent.blue);
    });

    test('an unknown stored name reads as the default', () async {
      useInMemoryPrefs({
        'antgrid.theme.v1': 'sepia',
        'antgrid.theme_accent.v1': 'orange',
      });
      final settings = AppSettings.fromPrefs(await openAppSettingsPrefs());

      expect(settings.theme, AbAppTheme.system);
      expect(settings.accent, AbAccent.blue);
    });

    test('setTheme and setAccent persist', () async {
      final service = await makeService();

      await service.setTheme(AbAppTheme.gray10);
      await service.setAccent(AbAccent.purple);

      final persisted = AppSettings.fromPrefs(await openAppSettingsPrefs());
      for (final s in [service.state, persisted]) {
        expect(s.theme, AbAppTheme.gray10);
        expect(s.accent, AbAccent.purple);
      }
    });

    test('reset() writes System back rather than removing the key', () async {
      final service = await makeService(
        seed: {'antgrid.theme.v1': 'gray90', 'antgrid.theme_accent.v1': 'teal'},
      );

      await service.reset();
      expect(service.state.theme, AbAppTheme.system);
      expect(service.state.accent, AbAccent.blue);

      // An absent key would let the next launch's settle, on an install with
      // prior use, pick a fixed theme instead.
      final prefs = await openAppSettingsPrefs();
      await settleThemeChoice(prefs, hasPriorUse: () => true);
      expect(AppSettings.fromPrefs(prefs).theme, AbAppTheme.system);
    });
  });

  group('settleThemeChoice', () {
    Future<(AbAppTheme, SharedPreferencesWithCache)> settle({
      Map<String, Object> seed = const {},
      required bool hasPriorUse,
    }) async {
      useInMemoryPrefs(seed);
      final prefs = await openAppSettingsPrefs();
      await settleThemeChoice(prefs, hasPriorUse: () => hasPriorUse);
      return (AppSettings.fromPrefs(prefs).theme, prefs);
    }

    test('a fresh install follows the system', () async {
      expect((await settle(hasPriorUse: false)).$1, AbAppTheme.system);
    });

    test('an install from before follow-system keeps its brightness', () async {
      expect((await settle(hasPriorUse: true)).$1, AbAppTheme.gray100);
      expect(
        (await settle(
          seed: {'app.theme.preset': 'light'},
          hasPriorUse: true,
        )).$1,
        AbAppTheme.white,
      );
    });

    // (legacy preset, legacy follow-system, theme it becomes)
    for (final (preset, follow, theme) in [
      ('zinc', true, AbAppTheme.system),
      ('light', true, AbAppTheme.system),
      ('light', false, AbAppTheme.white),
      ('midnight', false, AbAppTheme.gray100),
      ('custom', false, AbAppTheme.gray100),
    ]) {
      test('$preset with follow-system $follow becomes ${theme.name}', () async {
        final (settled, _) = await settle(
          seed: {
            'app.theme.preset': preset,
            'antgrid.follow_system_brightness.v1': follow,
          },
          hasPriorUse: true,
        );
        expect(settled, theme);
      });
    }

    test('converts once and deletes the preset keys', () async {
      final (_, prefs) = await settle(
        seed: {
          'app.theme.preset': 'custom',
          'app.theme.custom.bg': 0xFF202020,
          'app.theme.custom.primary': 0xFF303030,
          'app.theme.custom.accent': 0xFF404040,
          'antgrid.follow_system_brightness.v1': false,
        },
        hasPriorUse: true,
      );
      for (final key in [
        'app.theme.preset',
        'app.theme.custom.bg',
        'app.theme.custom.primary',
        'app.theme.custom.accent',
        'antgrid.follow_system_brightness.v1',
      ]) {
        expect(prefs.containsKey(key), isFalse, reason: key);
      }
    });

    test('a chosen theme is never overwritten', () async {
      final (settled, _) = await settle(
        seed: {
          'antgrid.theme.v1': 'gray90',
          'app.theme.preset': 'light',
          'antgrid.follow_system_brightness.v1': true,
        },
        hasPriorUse: false,
      );
      expect(settled, AbAppTheme.gray90);
    });

    test('the fresh-install answer latches once prior use appears', () async {
      useInMemoryPrefs();
      final prefs = await openAppSettingsPrefs();
      await settleThemeChoice(prefs, hasPriorUse: () => false);
      await settleThemeChoice(prefs, hasPriorUse: () => true);

      expect(AppSettings.fromPrefs(prefs).theme, AbAppTheme.system);
    });
  });

  group('AppSettings.hideGitIgnoredFiles', () {
    test('defaults to false when no key is set', () async {
      useInMemoryPrefs();
      final prefs = await openAppSettingsPrefs();

      final settings = AppSettings.fromPrefs(prefs);

      // The tree shows everything out of the box — the decision most
      // likely to be "tidied" into the opposite by someone who finds a
      // show-everything tree surprising.
      expect(settings.hideGitIgnoredFiles, isFalse);
    });

    test('round-trips through SharedPreferences', () async {
      useInMemoryPrefs({'antgrid.hide_git_ignored_files.v1': true});
      final prefs = await openAppSettingsPrefs();

      final settings = AppSettings.fromPrefs(prefs);

      expect(settings.hideGitIgnoredFiles, isTrue);
    });

    test('setHideGitIgnoredFiles persists the value', () async {
      final service = await makeService();

      await service.setHideGitIgnoredFiles(true);

      expect(service.state.hideGitIgnoredFiles, isTrue);
    });

    test('reset() clears hideGitIgnoredFiles back to false', () async {
      final service = await makeService(
        seed: {'antgrid.hide_git_ignored_files.v1': true},
      );
      expect(service.state.hideGitIgnoredFiles, isTrue);

      await service.reset();

      expect(service.state.hideGitIgnoredFiles, isFalse);
    });
  });

  group('AppSettings.sidebarGroupBy', () {
    Future<(AppSettingsService, ProviderContainer)> make({
      Map<String, Object> seed = const {},
    }) async {
      useInMemoryPrefs(seed);
      final prefs = await openAppSettingsPrefs();
      final container = ProviderContainer(
        overrides: [
          appSettingsServiceProvider.overrideWith(
            () => AppSettingsService(prefs, AppSettings.fromPrefs(prefs)),
          ),
        ],
      );
      addTearDown(container.dispose);
      return (container.read(appSettingsServiceProvider.notifier), container);
    }

    test('defaults to date', () async {
      final (service, _) = await make();

      expect(service.state.sidebarGroupBy, SidebarGroupBy.date);
    });

    test('an unknown stored value falls back to date', () async {
      final (service, _) = await make(
        seed: {'antgrid.sidebar_group_by.v1': 'by-colour'},
      );

      expect(service.state.sidebarGroupBy, SidebarGroupBy.date);
    });

    test('survives a fresh service over the same prefs', () async {
      useInMemoryPrefs();
      final prefs = await openAppSettingsPrefs();
      final first = ProviderContainer(
        overrides: [
          appSettingsServiceProvider.overrideWith(
            () => AppSettingsService(prefs, AppSettings.fromPrefs(prefs)),
          ),
        ],
      );
      addTearDown(first.dispose);
      await first
          .read(appSettingsServiceProvider.notifier)
          .setSidebarGroupBy(SidebarGroupBy.project);

      expect(
        AppSettings.fromPrefs(prefs).sidebarGroupBy,
        SidebarGroupBy.project,
      );
    });

    test('reset() clears it back to date', () async {
      final (service, _) = await make(
        seed: {'antgrid.sidebar_group_by.v1': 'project'},
      );
      expect(service.state.sidebarGroupBy, SidebarGroupBy.project);

      await service.reset();

      expect(service.state.sidebarGroupBy, SidebarGroupBy.date);
    });

    test('sidebarGroupByProvider follows the setting', () async {
      final (service, container) = await make();
      expect(container.read(sidebarGroupByProvider), SidebarGroupBy.date);

      await service.setSidebarGroupBy(SidebarGroupBy.project);

      expect(container.read(sidebarGroupByProvider), SidebarGroupBy.project);
    });
  });

  group('resetAppearance', () {
    const seed = <String, Object>{
      'antgrid.theme.v1': 'gray10',
      'antgrid.theme_accent.v1': 'magenta',
      'app.telemetry.enabled': false,
      'app.defaultRelayUrl': 'wss://relay.example.com',
      'antgrid.ui_scale.v1': 1.3,
      'antgrid.terminal_zoom.v1': 2.0,
      'antgrid.reduce_motion.v1': true,
      'app.terminal.programCopies': false,
      'antgrid.sidebar_hidden.v1': true,
      'antgrid.hide_git_ignored_files.v1': true,
    };

    test('restores the theme and accent', () async {
      final service = await makeService(seed: seed);

      await service.resetAppearance();

      for (final s in [
        service.state,
        AppSettings.fromPrefs(await openAppSettingsPrefs()),
      ]) {
        expect(s.theme, AbAppTheme.system);
        expect(s.accent, AbAccent.blue);
      }
    });

    test('leaves the analytics opt-out and every other setting alone', () async {
      final service = await makeService(seed: seed);

      await service.resetAppearance();

      for (final s in [
        service.state,
        AppSettings.fromPrefs(await openAppSettingsPrefs()),
      ]) {
        expect(s.telemetryEnabled, isFalse);
        expect(s.defaultRelayUrl, 'wss://relay.example.com');
        expect(s.uiScale, 1.3);
        expect(s.terminalZoom, 2.0);
        expect(s.reduceMotion, isTrue);
        expect(s.terminalProgramCopies, isFalse);
        expect(s.sidebarHidden, isTrue);
        expect(s.hideGitIgnoredFiles, isTrue);
      }
    });
  });
}
