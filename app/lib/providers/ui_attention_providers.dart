import 'package:flutter/widgets.dart' show AppLifecycleState;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/pending_nav.dart';
import '../models/settings_section.dart';
import '../utils/agent_focus_coordinator.dart';
import '../utils/platform_utils.dart';
import 'providers.dart';
import 'value_controller.dart';
import 'terminal_demand.dart';

/// Current app lifecycle, mirrored from `AgentNotificationSurfacer`'s
/// `didChangeAppLifecycleState`. Defaults to resumed.
final appLifecycleStateProvider =
    NotifierProvider<ValueController<AppLifecycleState>, AppLifecycleState>(
      () => ValueController(AppLifecycleState.resumed),
    );

/// Whether the agent terminal surface is currently on screen. Always true on
/// desktop (the agent panel is part of the persistent 3-zone layout); on mobile
/// it tracks the PageView (true only while the agent page is showing). Mirrored
/// from `workspace_shell`.
final agentSurfaceVisibleProvider =
    NotifierProvider<ValueController<bool>, bool>(() => ValueController(true));

/// A surface on the mobile workspace page needs horizontal drags for itself
/// (a zoomed PDF panning), so the page-switching PageView must not claim them.
final pagerSwipeLockedProvider =
    NotifierProvider<ValueController<bool>, bool>(() => ValueController(false));

enum WorkbenchSurface {
  workspace,
  newSession,
  scheduler,
  memory,
  leads,
  appSettings,
  remoteDevices;

  /// About the machine rather than any one project, so it replaces the
  /// workspace even while a project is focused.
  bool get machineWide =>
      this == scheduler || this == memory || this == leads;
}

/// The top-level workbench surface rendered beside the project drawer.
final workbenchSurfaceProvider =
    NotifierProvider<ValueController<WorkbenchSurface>, WorkbenchSurface>(
      () => ValueController(WorkbenchSurface.workspace),
    );

/// Whether App settings presents as a modal over the workbench. Touch devices
/// keep the full-screen page: a phone has no room for the section list beside
/// the content, and a tablet keeps the touch layout the rest of the app uses.
bool get appSettingsOpensAsDialog => !isMobilePlatform;

/// The surface the workbench pane shows: [workbenchSurfaceProvider], except
/// that where settings opens as a dialog, appSettings floats over the pane and
/// the pane keeps the surface it was opened from.
///
/// Watch this, not [workbenchSurfaceProvider], for anything that asks what
/// stays mounted and live behind the dialog. Ask [workbenchSurfaceProvider]
/// instead whether the user is reading a session: a transcript under the
/// dialog is not being read, so its unread marks and notifications stand.
/// Routing the pane on appSettings would swap Memory, the Scheduler
/// or New Session for a WorkspaceShell behind the dialog; that unmounts the
/// widget focus returns to on close, and a mounting WorkspaceShell's session
/// bootstrap can rewrite the surface, which closes the dialog it opened under.
final paneSurfaceProvider = NotifierProvider<PaneSurface, WorkbenchSurface>(
  PaneSurface.new,
);

class PaneSurface extends Notifier<WorkbenchSurface> {
  // A field, not `stateOrNull`: the notifier outlives its rebuilds, and the
  // value must be the last surface actually shown, whatever build sees.
  WorkbenchSurface _shown = WorkbenchSurface.workspace;

  @override
  WorkbenchSurface build() {
    final surface = ref.watch(workbenchSurfaceProvider);
    if (surface != WorkbenchSurface.appSettings || !appSettingsOpensAsDialog) {
      _shown = surface;
    }
    return _shown;
  }
}

/// A settings block a navigation named, waiting for the settings screen to
/// scroll it into view.
///
/// Grouped with [workbenchSurfaceProvider] because it details one of those
/// surfaces. Handed over as pending state for the same reason as
/// `pendingWorkspaceViewProvider`: the nav layer writes the surface but cannot
/// reach the screen that surface mounts, which may not exist yet when a link
/// lands. `AppSettingsScreen` drains it on mount and on change, and clears it
/// on consumption.
///
/// Null is a written value, not just an absence: a location naming no section
/// writes null so a section left pending by an earlier one cannot scroll this
/// destination. The [PendingNav] stamp covers the other half — a project switch
/// that never goes through the nav layer at all.
final pendingSettingsSectionProvider =
    NotifierProvider<
      ValueController<PendingNav<SettingsSection>?>,
      PendingNav<SettingsSection>?
    >(() => ValueController(null));

/// Holds the single [AgentFocusCoordinator] instance. Kept in its own provider
/// so it survives every rebuild of [agentFocusBinderProvider] — the coordinator
/// is stateful (dedups repeat views and blurs the previously-viewed terminal),
/// so it must NOT be reconstructed each time a dependency changes.
final _agentFocusCoordinatorProvider = Provider<AgentFocusCoordinator>(
  (ref) => AgentFocusCoordinator(),
);

/// Keep-alive binder: watches lifecycle + surface visibility + the focused
/// agent terminal and drives [AgentFocusCoordinator]. The viewed terminal is
/// the focused project's running agent terminal, but only while the app is
/// resumed AND the agent surface is on screen.
///
/// Watched from `AppShell`, which outlives the New Session ↔ workspace route
/// swap. A listener that unmounts leaves this keep-alive binder stale, and the
/// remount's first `watch` then flushes it — and its terminal dependencies —
/// from inside build(), which crashes; see the comment at the watch site.
///
/// Uses `watch`, not `listen` + imperative `read`: a `read` of a dependency
/// that is dirty mid-frame (e.g. `agentTerminalProvider` during a project
/// switch) would force a nested synchronous rebuild if it fired inside a
/// `listen` callback triggered by a synchronous `Notifier.set` (lifecycle /
/// surface change) — Riverpod rejects that with "rebuilt multiple times in the
/// same frame". Watching lets the scheduler batch this recompute instead.
final agentFocusBinderProvider = Provider<void>((ref) {
  ref.watch(terminalDemandBinderProvider);
  final coordinator = ref.watch(_agentFocusCoordinatorProvider);
  final resumed =
      ref.watch(appLifecycleStateProvider) == AppLifecycleState.resumed;
  final onScreen = ref.watch(agentSurfaceVisibleProvider);
  final tab = ref.watch(agentTerminalProvider);
  final active = resumed && onScreen && tab != null;
  coordinator.setViewed(
    active ? tab.ghostty : null,
    active ? tab.ghostty.setFocused : null,
  );
});
