import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../config/environment.dart';
import 'terminal_clipboard_coordinator.dart';
import '../config/storage_scope.dart';
import '../design/ab_carbon_theme.dart';
import '../storage/scoped_prefs.dart';

final _kDefaultRelayUrl = scopedStorageKey('app.defaultRelayUrl');
final _kTheme = scopedStorageKey('antgrid.theme.v1');
final _kAccent = scopedStorageKey('antgrid.theme_accent.v1');
final _kUiScale = scopedStorageKey('antgrid.ui_scale.v1');
final _kTerminalZoom = scopedStorageKey('antgrid.terminal_zoom.v1');
final _kReduceMotion = scopedStorageKey('antgrid.reduce_motion.v1');

// The colour-preset settings [settleThemeChoice] converts and then deletes.
final _kLegacyPreset = scopedStorageKey('app.theme.preset');
final _kLegacyFollowSystem = scopedStorageKey(
  'antgrid.follow_system_brightness.v1',
);
final _kLegacyCustomColors = [
  scopedStorageKey('app.theme.custom.bg'),
  scopedStorageKey('app.theme.custom.primary'),
  scopedStorageKey('app.theme.custom.accent'),
];
final _kTerminalProgramCopies = scopedStorageKey('app.terminal.programCopies');
final _kTelemetryEnabled = scopedStorageKey('app.telemetry.enabled');
final _kSidebarHidden = scopedStorageKey('antgrid.sidebar_hidden.v1');
final _kSidebarGroupBy = scopedStorageKey('antgrid.sidebar_group_by.v1');
final _kHideGitIgnoredFiles = scopedStorageKey(
  'antgrid.hide_git_ignored_files.v1',
);
final _kShowLeadSessions = scopedStorageKey(
  'antgrid.show_lead_sessions.v1',
);
final _kLeadFirstApprovalSeen = scopedStorageKey(
  'antgrid.lead_first_approval_seen.v1',
);
final _kShowLeadRawTranscript = scopedStorageKey(
  'antgrid.show_lead_raw_transcript.v1',
);
final _kLastLeadTool = scopedStorageKey('antgrid.last_lead_tool.v1');

/// Every key AppSettings persists. The WithCache instance backing app settings
/// must allow exactly these — reads/writes of any other key throw.
final appSettingsPrefsKeys = <String>{
  _kDefaultRelayUrl,
  _kTheme,
  _kAccent,
  _kUiScale,
  _kTerminalZoom,
  _kReduceMotion,
  _kLegacyPreset,
  _kLegacyFollowSystem,
  ..._kLegacyCustomColors,
  _kTelemetryEnabled,
  _kTerminalProgramCopies,
  _kSidebarHidden,
  _kSidebarGroupBy,
  _kHideGitIgnoredFiles,
  _kLeadFirstApprovalSeen,
  _kShowLeadRawTranscript,
  _kShowLeadSessions,
  _kLastLeadTool,
};

/// How the session sidebar and the phone home arrange sessions.
enum SidebarGroupBy { date, project }

@immutable
class AppSettings {
  const AppSettings({
    this.defaultRelayUrl,
    this.theme = AbAppTheme.system,
    this.accent = AbAccent.blue,
    this.uiScale = 1.0,
    this.terminalZoom = 1.0,
    this.reduceMotion = false,
    this.telemetryEnabled = true,
    this.terminalProgramCopies = true,
    this.sidebarHidden = false,
    this.sidebarGroupBy = SidebarGroupBy.date,
    this.hideGitIgnoredFiles = false,
    this.leadFirstApprovalSeen = false,
    this.showLeadRawTranscript = false,
    this.showLeadSessions = false,
    this.lastLeadTool,
  });

  final String? defaultRelayUrl;
  final AbAppTheme theme;
  final AbAccent accent;
  final double uiScale;
  final double terminalZoom;
  final bool reduceMotion;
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

  /// Whether the one-time "it wants to run a command you haven't allowed" line
  /// has already been shown on an approval card. One-way: it is never cleared.
  final bool leadFirstApprovalSeen;

  /// Developer toggle: shows the lead's chat untouched (prefix lines,
  /// deliveries and work machinery included) for diagnosing it.
  final bool showLeadRawTranscript;

  /// Lists lead-made sessions in the session lists, which hide them by default.
  final bool showLeadSessions;

  /// The tool the user last started a Lead with, which the Leads screen's
  /// Start button offers first. App-wide: it is a preference about vendors,
  /// not about one project or machine.
  final String? lastLeadTool;

  static const defaults = AppSettings();

  AppSettings copyWith({
    String? defaultRelayUrl,
    bool clearDefaultRelayUrl = false,
    AbAppTheme? theme,
    AbAccent? accent,
    double? uiScale,
    double? terminalZoom,
    bool? reduceMotion,
    bool? telemetryEnabled,
    bool? terminalProgramCopies,
    bool? sidebarHidden,
    SidebarGroupBy? sidebarGroupBy,
    bool? hideGitIgnoredFiles,
    bool? leadFirstApprovalSeen,
    bool? showLeadRawTranscript,
    bool? showLeadSessions,
    String? lastLeadTool,
  }) {
    return AppSettings(
      defaultRelayUrl: clearDefaultRelayUrl
          ? null
          : (defaultRelayUrl ?? this.defaultRelayUrl),
      theme: theme ?? this.theme,
      accent: accent ?? this.accent,
      uiScale: uiScale ?? this.uiScale,
      terminalZoom: terminalZoom ?? this.terminalZoom,
      reduceMotion: reduceMotion ?? this.reduceMotion,
      telemetryEnabled: telemetryEnabled ?? this.telemetryEnabled,
      terminalProgramCopies:
          terminalProgramCopies ?? this.terminalProgramCopies,
      sidebarHidden: sidebarHidden ?? this.sidebarHidden,
      sidebarGroupBy: sidebarGroupBy ?? this.sidebarGroupBy,
      hideGitIgnoredFiles: hideGitIgnoredFiles ?? this.hideGitIgnoredFiles,
      leadFirstApprovalSeen:
          leadFirstApprovalSeen ?? this.leadFirstApprovalSeen,
      showLeadRawTranscript:
          showLeadRawTranscript ?? this.showLeadRawTranscript,
      showLeadSessions: showLeadSessions ?? this.showLeadSessions,
      lastLeadTool: lastLeadTool ?? this.lastLeadTool,
    );
  }

  static AppSettings fromPrefs(SharedPreferencesWithCache prefs) {
    const d = defaults;
    return AppSettings(
      defaultRelayUrl: prefs.getString(_kDefaultRelayUrl),
      theme: AbAppTheme.values.firstWhere(
        (t) => t.name == prefs.getString(_kTheme),
        orElse: () => d.theme,
      ),
      accent: AbAccent.values.firstWhere(
        (a) => a.name == prefs.getString(_kAccent),
        orElse: () => d.accent,
      ),
      uiScale: prefs.getDouble(_kUiScale) ?? d.uiScale,
      terminalZoom: prefs.getDouble(_kTerminalZoom) ?? d.terminalZoom,
      reduceMotion: prefs.getBool(_kReduceMotion) ?? d.reduceMotion,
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
      leadFirstApprovalSeen:
          prefs.getBool(_kLeadFirstApprovalSeen) ?? d.leadFirstApprovalSeen,
      showLeadRawTranscript:
          prefs.getBool(_kShowLeadRawTranscript) ?? d.showLeadRawTranscript,
      showLeadSessions:
          prefs.getBool(_kShowLeadSessions) ?? d.showLeadSessions,
      lastLeadTool: prefs.getString(_kLastLeadTool),
    );
  }
}

class AppSettingsService extends Notifier<AppSettings> {
  AppSettingsService(this._prefs, this._seed);

  final SharedPreferencesWithCache _prefs;
  final AppSettings _seed;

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

  Future<void> setTheme(AbAppTheme theme) async {
    state = state.copyWith(theme: theme);
    await _prefs.setString(_kTheme, theme.name);
  }

  Future<void> setAccent(AbAccent accent) async {
    state = state.copyWith(accent: accent);
    await _prefs.setString(_kAccent, accent.name);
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

  Future<void> setLeadFirstApprovalSeen() async {
    if (state.leadFirstApprovalSeen) return;
    state = state.copyWith(leadFirstApprovalSeen: true);
    await _prefs.setBool(_kLeadFirstApprovalSeen, true);
  }

  Future<void> setShowLeadRawTranscript(bool on) async {
    state = state.copyWith(showLeadRawTranscript: on);
    await _prefs.setBool(_kShowLeadRawTranscript, on);
  }

  Future<void> setShowLeadSessions(bool value) async {
    state = state.copyWith(showLeadSessions: value);
    await _prefs.setBool(_kShowLeadSessions, value);
  }

  Future<void> setLastLeadTool(String tool) async {
    state = state.copyWith(lastLeadTool: tool);
    await _prefs.setString(_kLastLeadTool, tool);
  }

  /// Restores what the Appearance section shows — theme and accent — and
  /// nothing else. A button inside that section that also reached privacy or
  /// connection settings would silently undo an analytics opt-out for someone
  /// who only wanted their colours back.
  Future<void> resetAppearance() async {
    const d = AppSettings.defaults;
    state = state.copyWith(theme: d.theme, accent: d.accent);
    await Future.wait([
      // Written, not removed — see [reset].
      _prefs.setString(_kTheme, d.theme.name),
      _prefs.remove(_kAccent),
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
      // Written, not removed: an absent key is what [settleThemeChoice] reads
      // as "never decided", and on a used install it would settle that from
      // the legacy preset at the next launch.
      _prefs.setString(_kTheme, AppSettings.defaults.theme.name),
      _prefs.remove(_kAccent),
      _prefs.remove(_kUiScale),
      _prefs.remove(_kTerminalZoom),
      _prefs.remove(_kReduceMotion),
      _prefs.remove(_kTelemetryEnabled),
      _prefs.remove(_kTerminalProgramCopies),
      _prefs.remove(_kSidebarHidden),
      _prefs.remove(_kSidebarGroupBy),
      _prefs.remove(_kHideGitIgnoredFiles),
      _prefs.remove(_kLeadFirstApprovalSeen),
      _prefs.remove(_kShowLeadRawTranscript),
      _prefs.remove(_kShowLeadSessions),
      _prefs.remove(_kLastLeadTool),
    ]);
  }
}

/// Opens the WithCache instance scoped to the app-settings keys. Shared by
/// `main.dart` and test setup so the allowList lives in one place.
Future<SharedPreferencesWithCache> openAppSettingsPrefs() =>
    openScopedPrefs(appSettingsPrefsKeys);

/// Writes the theme key once, if absent, and deletes the colour-preset keys it
/// replaces.
///
/// An install that followed the system keeps doing so; one that did not keeps
/// its brightness — the Light preset becomes White and every dark preset Gray
/// 100, the theme their Carbon screens already showed. A fresh install
/// follows the system. An install from before follow-system existed has no
/// key for it, and is told apart from a fresh one by [hasPriorUse].
Future<void> settleThemeChoice(
  SharedPreferencesWithCache prefs, {
  required bool Function() hasPriorUse,
}) async {
  if (prefs.containsKey(_kTheme)) return;
  final follow = prefs.getBool(_kLegacyFollowSystem) ?? !hasPriorUse();
  final theme = follow
      ? AbAppTheme.system
      : prefs.getString(_kLegacyPreset) == 'light'
      ? AbAppTheme.white
      : AbAppTheme.gray100;
  await prefs.setString(_kTheme, theme.name);
  await Future.wait([
    prefs.remove(_kLegacyPreset),
    prefs.remove(_kLegacyFollowSystem),
    for (final key in _kLegacyCustomColors) prefs.remove(key),
  ]);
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

/// Whether the session lists include lead-made sessions.
final showLeadSessionsProvider = Provider<bool>(
  (ref) => ref.watch(appSettingsServiceProvider.select((s) => s.showLeadSessions)),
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
