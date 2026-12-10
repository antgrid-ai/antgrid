import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../config/environment.dart';
import 'terminal_clipboard_coordinator.dart';
import '../config/storage_scope.dart';
import '../design/theme_presets.dart';
import '../storage/scoped_prefs.dart';

final _kDefaultRelayUrl = scopedStorageKey('app.defaultRelayUrl');
final _kThemePreset = scopedStorageKey('app.theme.preset');
final _kCustomBg = scopedStorageKey('app.theme.custom.bg');
final _kCustomPrimary = scopedStorageKey('app.theme.custom.primary');
final _kCustomAccent = scopedStorageKey('app.theme.custom.accent');
final _kUiScale = scopedStorageKey('antgrid.ui_scale.v1');
final _kTerminalZoom = scopedStorageKey('antgrid.terminal_zoom.v1');
final _kReduceMotion = scopedStorageKey('antgrid.reduce_motion.v1');
final _kFollowSystemBrightness = scopedStorageKey(
  'antgrid.follow_system_brightness.v1',
);
final _kTerminalProgramCopies = scopedStorageKey('app.terminal.programCopies');
final _kTelemetryEnabled = scopedStorageKey('app.telemetry.enabled');
final _kSidebarHidden = scopedStorageKey('antgrid.sidebar_hidden.v1');
final _kSidebarGroupBy = scopedStorageKey('antgrid.sidebar_group_by.v1');
final _kHideGitIgnoredFiles = scopedStorageKey(
  'antgrid.hide_git_ignored_files.v1',
);

/// Every key AppSettings persists. The WithCache instance backing app settings
/// must allow exactly these — reads/writes of any other key throw.
final appSettingsPrefsKeys = <String>{
  _kDefaultRelayUrl,
  _kThemePreset,
  _kCustomBg,
  _kCustomPrimary,
  _kCustomAccent,
  _kUiScale,
  _kTerminalZoom,
  _kReduceMotion,
  _kFollowSystemBrightness,
  _kTelemetryEnabled,
  _kTerminalProgramCopies,
  _kSidebarHidden,
  _kSidebarGroupBy,
  _kHideGitIgnoredFiles,
};

/// How the session sidebar and the phone home arrange sessions.
enum SidebarGroupBy { date, project }

@immutable
class AppSettings {
  const AppSettings({
    this.defaultRelayUrl,
    this.preset = AbThemePreset.zinc,
    this.customBg,
    this.customPrimary,
    this.customAccent,
    this.uiScale = 1.0,
    this.terminalZoom = 1.0,
    this.reduceMotion = false,
    this.followSystemBrightness = true,
    this.telemetryEnabled = true,
    this.terminalProgramCopies = true,
    this.sidebarHidden = false,
    this.sidebarGroupBy = SidebarGroupBy.date,
    this.hideGitIgnoredFiles = false,
  });

  final String? defaultRelayUrl;
  final AbThemePreset preset;
  final Color? customBg;
  final Color? customPrimary;
  final Color? customAccent;
  final double uiScale;
  final double terminalZoom;
  final bool reduceMotion;
  final bool followSystemBrightness;
  final bool telemetryEnabled;
  final bool terminalProgramCopies;

  /// Desktop projects-drawer visibility. App-wide rather than per-project (as
  /// `ProjectPreferences.panelMode` is): the drawer is how you MOVE between
  /// projects, so scoping its visibility to the focused one would flip it on
  /// every switch.
  final bool sidebarHidden;

  /// App-wide for the same reason as [sidebarHidden]: the arrangement is how
  /// this person scans sessions, not a property of one project. The desktop
  /// sidebar and the phone home read the same value.
  final SidebarGroupBy sidebarGroupBy;

  /// Overrides the file tree's own `includeIgnored` default. Off means the
  /// tree shows everything, which is the out-of-the-box behavior — the tree,
  /// unlike `file:find`'s @-mention path, defaults to showing git-ignored
  /// entries.
  ///
  /// Machine-wide rather than per-project: it is a statement about how this
  /// person browses, not about a repository, so a `ProjectPreferences` entry
  /// would make them set it once per project. It reaches a checkout's
  /// FileService when `fileTreeStateProvider` resolves that checkout as the
  /// focused one, so a background checkout keeps the show-everything default
  /// until focus lands on it.
  final bool hideGitIgnoredFiles;

  static const defaults = AppSettings();

  AppSettings copyWith({
    String? defaultRelayUrl,
    bool clearDefaultRelayUrl = false,
    AbThemePreset? preset,
    Color? customBg,
    Color? customPrimary,
    Color? customAccent,
    bool clearCustomColors = false,
    double? uiScale,
    double? terminalZoom,
    bool? reduceMotion,
    bool? followSystemBrightness,
    bool? telemetryEnabled,
    bool? terminalProgramCopies,
    bool? sidebarHidden,
    SidebarGroupBy? sidebarGroupBy,
    bool? hideGitIgnoredFiles,
  }) {
    return AppSettings(
      defaultRelayUrl: clearDefaultRelayUrl
          ? null
          : (defaultRelayUrl ?? this.defaultRelayUrl),
      preset: preset ?? this.preset,
      customBg: clearCustomColors ? null : (customBg ?? this.customBg),
      customPrimary: clearCustomColors
          ? null
          : (customPrimary ?? this.customPrimary),
      customAccent: clearCustomColors
          ? null
          : (customAccent ?? this.customAccent),
      uiScale: uiScale ?? this.uiScale,
      terminalZoom: terminalZoom ?? this.terminalZoom,
      reduceMotion: reduceMotion ?? this.reduceMotion,
      followSystemBrightness:
          followSystemBrightness ?? this.followSystemBrightness,
      telemetryEnabled: telemetryEnabled ?? this.telemetryEnabled,
      terminalProgramCopies:
          terminalProgramCopies ?? this.terminalProgramCopies,
      sidebarHidden: sidebarHidden ?? this.sidebarHidden,
      sidebarGroupBy: sidebarGroupBy ?? this.sidebarGroupBy,
      hideGitIgnoredFiles: hideGitIgnoredFiles ?? this.hideGitIgnoredFiles,
    );
  }

  static AppSettings fromPrefs(SharedPreferencesWithCache prefs) {
    const d = defaults;
    final presetName = prefs.getString(_kThemePreset);
    final preset = AbThemePreset.values.firstWhere(
      (p) => p.name == presetName,
      orElse: () => d.preset,
    );
    Color? readColor(String key) {
      final v = prefs.getInt(key);
      return v == null ? null : Color(v);
    }

    return AppSettings(
      defaultRelayUrl: prefs.getString(_kDefaultRelayUrl),
      preset: preset,
      customBg: readColor(_kCustomBg),
      customPrimary: readColor(_kCustomPrimary),
      customAccent: readColor(_kCustomAccent),
      uiScale: prefs.getDouble(_kUiScale) ?? d.uiScale,
      terminalZoom: prefs.getDouble(_kTerminalZoom) ?? d.terminalZoom,
      reduceMotion: prefs.getBool(_kReduceMotion) ?? d.reduceMotion,
      followSystemBrightness:
          prefs.getBool(_kFollowSystemBrightness) ?? d.followSystemBrightness,
      telemetryEnabled: prefs.getBool(_kTelemetryEnabled) ?? d.telemetryEnabled,
      terminalProgramCopies:
          prefs.getBool(_kTerminalProgramCopies) ?? d.terminalProgramCopies,
      sidebarHidden: prefs.getBool(_kSidebarHidden) ?? d.sidebarHidden,
      sidebarGroupBy: SidebarGroupBy.values.firstWhere(
        (g) => g.name == prefs.getString(_kSidebarGroupBy),
        orElse: () => d.sidebarGroupBy,
      ),
      hideGitIgnoredFiles:
          prefs.getBool(_kHideGitIgnoredFiles) ?? d.hideGitIgnoredFiles,
    );
  }
}

class AppSettingsService extends Notifier<AppSettings> {
  AppSettingsService(
    this._prefs,
    this._seed, {
    Brightness Function()? platformBrightness,
  }) : _platformBrightness =
           platformBrightness ??
           (() => WidgetsBinding.instance.platformDispatcher.platformBrightness);

  final SharedPreferencesWithCache _prefs;
  final AppSettings _seed;
  final Brightness Function() _platformBrightness;

  @override
  AppSettings build() {
    TerminalClipboardCoordinator.instance.allowed = _seed.terminalProgramCopies;
    return _seed;
  }

  Future<void> setTerminalProgramCopies(bool enabled) async {
    state = state.copyWith(terminalProgramCopies: enabled);
    TerminalClipboardCoordinator.instance.allowed = enabled;
    await _prefs.setBool(_kTerminalProgramCopies, enabled);
  }

  /// Persists the relay URL. Returns `null` on success, or a human-readable
  /// error message if the URL is malformed — caught at input rather than
  /// surfacing later as a stuck "Enabling…" button.
  Future<String?> setDefaultRelayUrl(String? url) async {
    final trimmed = url?.trim();
    final empty = trimmed == null || trimmed.isEmpty;
    if (!empty) {
      final error = _validateRelayUrl(trimmed);
      if (error != null) return error;
    }
    state = state.copyWith(
      defaultRelayUrl: empty ? null : trimmed,
      clearDefaultRelayUrl: empty,
    );
    if (empty) {
      await _prefs.remove(_kDefaultRelayUrl);
    } else {
      await _prefs.setString(_kDefaultRelayUrl, trimmed);
    }
    return null;
  }

  /// Mirrors the agent-side check in `startRelay`. `http(s)` is allowed
  /// alongside `ws(s)` because some dev setups upgrade at connect time.
  static String? _validateRelayUrl(String url) {
    final uri = Uri.tryParse(url);
    if (uri == null || !uri.hasScheme || uri.host.isEmpty) {
      return 'Relay URL must include a scheme and host, e.g. wss://relay.example.com';
    }
    const allowed = {'ws', 'wss', 'http', 'https'};
    if (!allowed.contains(uri.scheme.toLowerCase())) {
      return 'Relay URL scheme "${uri.scheme}" is not supported. Use wss:// or ws://.';
    }
    return null;
  }

  Future<void> setPreset(AbThemePreset preset) async {
    await _pick(state.copyWith(preset: preset), [
      _prefs.setString(_kThemePreset, preset.name),
    ]);
  }

  Future<void> setCustomColors({
    Color? bg,
    Color? primary,
    Color? accent,
  }) async {
    await _pick(
      state.copyWith(
        preset: AbThemePreset.custom,
        customBg: bg ?? state.customBg,
        customPrimary: primary ?? state.customPrimary,
        customAccent: accent ?? state.customAccent,
      ),
      [
        _prefs.setString(_kThemePreset, AbThemePreset.custom.name),
        if (bg != null) _prefs.setInt(_kCustomBg, _argb(bg)),
        if (primary != null) _prefs.setInt(_kCustomPrimary, _argb(primary)),
        if (accent != null) _prefs.setInt(_kCustomAccent, _argb(accent)),
      ],
    );
  }

  /// A theme pick is an explicit choice: if follow-system would render
  /// something else right now, following is switched off in the same update so
  /// the pick shows instead of being saved invisibly.
  Future<void> _pick(AppSettings next, List<Future<void>> writes) async {
    final hidden =
        renderedPreset(next, _platformBrightness()) != next.preset;
    state = hidden ? next.copyWith(followSystemBrightness: false) : next;
    await Future.wait([
      ...writes,
      if (hidden) _prefs.setBool(_kFollowSystemBrightness, false),
    ]);
  }

  Future<void> setUiScale(double scale) async {
    state = state.copyWith(uiScale: scale);
    await _prefs.setDouble(_kUiScale, scale);
  }

  /// Bounds mirror the terminal pinch/step zoom range: below 0.5 text is
  /// unreadable, above 3.0 a single cell dwarfs the viewport.
  static const double minTerminalZoom = 0.5;
  static const double maxTerminalZoom = 3.0;

  Future<void> setTerminalZoom(double zoom) async {
    final clamped = zoom.clamp(minTerminalZoom, maxTerminalZoom);
    state = state.copyWith(terminalZoom: clamped);
    await _prefs.setDouble(_kTerminalZoom, clamped);
  }

  Future<void> setReduceMotion(bool enabled) async {
    state = state.copyWith(reduceMotion: enabled);
    await _prefs.setBool(_kReduceMotion, enabled);
  }

  Future<void> setFollowSystemBrightness(bool enabled) async {
    state = state.copyWith(followSystemBrightness: enabled);
    await _prefs.setBool(_kFollowSystemBrightness, enabled);
  }

  Future<void> setTelemetryEnabled(bool enabled) async {
    state = state.copyWith(telemetryEnabled: enabled);
    await _prefs.setBool(_kTelemetryEnabled, enabled);
  }

  Future<void> setSidebarHidden(bool hidden) async {
    state = state.copyWith(sidebarHidden: hidden);
    await _prefs.setBool(_kSidebarHidden, hidden);
  }

  Future<void> setSidebarGroupBy(SidebarGroupBy groupBy) async {
    state = state.copyWith(sidebarGroupBy: groupBy);
    await _prefs.setString(_kSidebarGroupBy, groupBy.name);
  }

  Future<void> setHideGitIgnoredFiles(bool hidden) async {
    state = state.copyWith(hideGitIgnoredFiles: hidden);
    await _prefs.setBool(_kHideGitIgnoredFiles, hidden);
  }

  /// Restores what the Appearance section shows — preset, custom colours and
  /// follow-system — and nothing else. A button inside that section that also
  /// reached privacy or connection settings would silently undo an analytics
  /// opt-out for someone who only wanted their colours back.
  Future<void> resetAppearance() async {
    const d = AppSettings.defaults;
    state = state.copyWith(
      preset: d.preset,
      clearCustomColors: true,
      followSystemBrightness: d.followSystemBrightness,
    );
    await Future.wait([
      _prefs.remove(_kThemePreset),
      _prefs.remove(_kCustomBg),
      _prefs.remove(_kCustomPrimary),
      _prefs.remove(_kCustomAccent),
      // Written, not removed — see [reset].
      _prefs.setBool(_kFollowSystemBrightness, d.followSystemBrightness),
    ]);
  }

  /// Every setting back to its default, privacy and connection included. No
  /// surface offers this today; one that does must say what it resets and ask
  /// first.
  Future<void> reset() async {
    state = AppSettings.defaults;
    TerminalClipboardCoordinator.instance.allowed = true;
    await Future.wait([
      _prefs.remove(_kDefaultRelayUrl),
      _prefs.remove(_kThemePreset),
      _prefs.remove(_kCustomBg),
      _prefs.remove(_kCustomPrimary),
      _prefs.remove(_kCustomAccent),
      _prefs.remove(_kUiScale),
      _prefs.remove(_kTerminalZoom),
      _prefs.remove(_kReduceMotion),
      // Written, not removed: an absent key is what
      // [settleFollowSystemDefault] reads as "never decided", and on a
      // used install it would settle that as off at the next launch.
      _prefs.setBool(
        _kFollowSystemBrightness,
        AppSettings.defaults.followSystemBrightness,
      ),
      _prefs.remove(_kTelemetryEnabled),
      _prefs.remove(_kTerminalProgramCopies),
      _prefs.remove(_kSidebarHidden),
      _prefs.remove(_kSidebarGroupBy),
      _prefs.remove(_kHideGitIgnoredFiles),
    ]);
  }
}

int _argb(Color c) =>
    ((c.a * 255).round() << 24) |
    ((c.r * 255).round() << 16) |
    ((c.g * 255).round() << 8) |
    (c.b * 255).round();

/// Opens the WithCache instance scoped to the app-settings keys. Shared by
/// `main.dart` and test setup so the allowList lives in one place.
Future<SharedPreferencesWithCache> openAppSettingsPrefs() =>
    openScopedPrefs(appSettingsPrefsKeys);

/// The preset actually rendered under [platformBrightness]. With follow-system
/// on, OS-light shows only the light preset, and OS-dark shows any preset but
/// light — which would glare in a dark room — falling back to the default.
AbThemePreset renderedPreset(
  AppSettings settings,
  Brightness platformBrightness,
) {
  final preset = settings.preset;
  if (!settings.followSystemBrightness) return preset;
  if (platformBrightness == Brightness.light) return AbThemePreset.light;
  return preset == AbThemePreset.light ? AbThemePreset.zinc : preset;
}

/// Writes the follow-system key once, if absent: on for a fresh install, off
/// for one with prior use, so an upgrade keeps the theme it had. Settled once,
/// so a first project added later cannot flip it.
Future<void> settleFollowSystemDefault(
  SharedPreferencesWithCache prefs, {
  required bool Function() hasPriorUse,
}) async {
  if (prefs.containsKey(_kFollowSystemBrightness)) return;
  await prefs.setBool(
    _kFollowSystemBrightness,
    !hasPriorUse() && AppSettings.defaults.followSystemBrightness,
  );
}

/// Overridden in `main.dart` with a prefs-seeded instance — calling the
/// default impl is a programmer error.
final appSettingsServiceProvider =
    NotifierProvider<AppSettingsService, AppSettings>(
      () => throw UnimplementedError(
        'appSettingsServiceProvider must be overridden in ProviderScope with a '
        'prefs-seeded AppSettingsService instance.',
      ),
    );

/// The sidebar arrangement alone, so a widget (or a test) depends on this
/// answer rather than on the prefs-seeded settings service.
final sidebarGroupByProvider = Provider<SidebarGroupBy>(
  (ref) => ref.watch(appSettingsServiceProvider.select((s) => s.sidebarGroupBy)),
);

/// The user's crash/telemetry consent, as a single boolean.
///
/// Carried into the bridge host's stdin bootstrap on every spawn — the host has
/// no settings store of its own, so this read is the whole of its consent (see
/// `bridge/src/crash-reporting.ts`). Split out from the settings notifier so a
/// spawn path depends on the ANSWER rather than on the prefs-seeded service,
/// which is also what lets a test container override it with a plain value.
final telemetryEnabledProvider = Provider<bool>(
  (ref) => ref.watch(appSettingsServiceProvider).telemetryEnabled,
);

/// Compile-time relay URL baked in via `--dart-define=RELAY_URL=...`. Lets a
/// build point at a specific relay (e.g. staging) without anyone touching App
/// Settings. Empty (the default) means "no compile-time default".
const String relayUrlFromEnv = String.fromEnvironment('RELAY_URL');

/// Canonical relay URL source. Precedence: an explicit App Settings value the
/// user saved wins; otherwise the `RELAY_URL` dart-define; otherwise the
/// build-mode default (release → prod, debug/profile → staging). Always returns
/// a non-empty URL, so callers don't need their own fallback. For the local
/// full-stack loop pass `--dart-define=RELAY_URL=ws://localhost:3000`.
final defaultRelayUrlProvider = Provider<String>((ref) {
  final fromSettings = ref.watch(appSettingsServiceProvider).defaultRelayUrl;
  if (fromSettings != null && fromSettings.isNotEmpty) return fromSettings;
  if (relayUrlFromEnv.isNotEmpty) return relayUrlFromEnv;
  return AppEnvironment.relayUrl;
});
