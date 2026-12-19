import 'dart:async';

import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../connection/supervisor_state.dart';
import '../launcher/host_controller.dart' show HostPhase;
import '../models/agent_work_status.dart';
import '../models/recent_session_row.dart';
import '../providers/account_machines.dart' show kLocalMachineKey;
import '../providers/control_plane.dart' show hostControllerProvider;
import '../providers/demo_mode.dart';
import '../providers/host_status.dart' show hostStatusProvider;
import '../providers/machine_directory.dart';
import '../providers/machine_scope.dart';
import '../providers/project_index.dart';
import '../providers/project_work_status.dart';
import '../providers/lead_sidebar.dart' show listedRecentSessionsProvider;
import '../providers/relay_connection.dart';
import '../providers/supervisor_status.dart';
import '../util/relative_time.dart';
import '../utils/platform_utils.dart';
import 'ab_status_helpers.dart' show connectionDisplayInfo;
import 'carbon_status_dot.dart';
import 'manage_machines_dialog.dart';

/// The machine's state in a few words: "2 running", "Online · idle",
/// "Offline · seen 1 day ago".
///
/// Counts every session on the machine, in scope or not: the menu is where an
/// unchecked machine has to say what the user is missing.
String machineStatusLine(
  MachineInfo m,
  List<RecentSessionRow> rows,
  Map<String, AgentWorkStatus> statuses,
) {
  if (!m.online) {
    final seen = m.lastSeenAt;
    return seen == null ? 'Offline' : 'Offline · seen ${relativeTime(seen)}';
  }
  final activity = machineActivityLine(m, rows, statuses);
  if (activity == null) return 'Online · idle';
  // The phone sheet routes the local machine through here too, and its row
  // reads as bare activity.
  return m.isLocal ? activity : 'Online · $activity';
}

/// What is running on [m] and what waits on the user there, e.g.
/// "2 running · 1 needs you"; null when nothing is.
String? machineActivityLine(
  MachineInfo m,
  List<RecentSessionRow> rows,
  Map<String, AgentWorkStatus> statuses,
) {
  var running = 0;
  var needs = 0;
  for (final r in rows) {
    if (machineIdOf(r.origin) != m.id) continue;
    final status =
        statuses[recentStatusKey(r.origin.registrationId, r.session.id)];
    if (status == null) continue;
    switch (sessionBucket(status)) {
      case SessionBucket.running:
        running++;
      case SessionBucket.needsYou:
        needs++;
      case SessionBucket.done:
        break;
    }
  }
  final parts = [
    if (running > 0) '$running running',
    if (needs > 0) '$needs need${needs == 1 ? 's' : ''} you',
  ];
  return parts.isEmpty ? null : parts.join(' · ');
}

/// "3 online · 1 running", or "3 online · idle" when nothing runs.
String machineScopeSummary(int online, int running) =>
    running > 0 ? '$online online · $running running' : '$online online · idle';

/// Where "Manage machines…" lands: the Machines dialog, which is the only
/// place a machine can be forgotten.
void openMachineManagement(BuildContext context) {
  unawaited(showManageMachinesDialog(context));
}

typedef MachineLiveness = ({
  DrawerLiveness liveness,
  String label,
  bool conflict,
});

/// How reachable [uuid]'s machine is right now, for its liveness dot.
///
/// Peek-only ([supervisorStatusProvider] never dials), so a machine nothing
/// has dialled yet reads as not connected rather than failing.
MachineLiveness machineLivenessOf(WidgetRef ref, String uuid) {
  if (uuid == kLocalMachineKey) {
    // Mobile and demo have no local bridge. Idle/stopped stay neutral: the
    // host spawns on demand, so neither is a fault.
    final phase = isMobilePlatform || ref.watch(demoModeProvider)
        ? null
        : ref.watch(hostStatusProvider).value?.phase;
    return switch (phase) {
      HostPhase.starting || HostPhase.restarting => (
        liveness: DrawerLiveness.connecting,
        label: 'Bridge starting',
        conflict: false,
      ),
      HostPhase.failed => (
        liveness: DrawerLiveness.failed,
        label: 'Bridge failed',
        conflict: false,
      ),
      _ => (
        liveness: DrawerLiveness.connected,
        label: 'This machine',
        conflict: false,
      ),
    };
  }
  final conflict =
      ref.watch(centralControlConflictProvider(uuid)).value ?? false;
  final status = ref.watch(supervisorStatusProvider(uuid)).value;
  if (conflict) {
    return (
      liveness: DrawerLiveness.failed,
      label: 'Control connection conflict',
      conflict: true,
    );
  }
  if (status == null) {
    return (
      liveness: DrawerLiveness.offline,
      label: 'Not connected',
      conflict: false,
    );
  }
  // A ladder climbing toward a machine the relay says is gone would pulse
  // "connecting" for as long as the machine stays away.
  final absent =
      status is Climbing && ref.watch(machineKnownOfflineProvider(uuid));
  // A switch over the sealed type, so a new [SupervisorStatus] has to opt in
  // here rather than inherit a look nothing chose.
  final liveness = switch (status) {
    Connected() => DrawerLiveness.connected,
    Climbing() when absent => DrawerLiveness.offline,
    Climbing() => DrawerLiveness.connecting,
    Blocked() => DrawerLiveness.failed,
    Released() => DrawerLiveness.offline,
  };
  // Colour alone must not carry the only report that a machine is unreachable.
  final label = absent ? 'Offline' : connectionDisplayInfo(status).$2;
  return (liveness: liveness, label: label, conflict: false);
}

bool _hasProblem(MachineLiveness l) =>
    l.conflict || l.liveness == DrawerLiveness.failed;

/// The sidebar foot's machine scope switcher: what the scope shows, how much
/// of it is alive, and the menu that changes it.
class MachineScopeButton extends ConsumerStatefulWidget {
  const MachineScopeButton({super.key, this.onRefresh});

  /// Adds a "Refresh sessions" item, for a surface a mouse cannot
  /// pull-to-refresh.
  final VoidCallback? onRefresh;

  @override
  ConsumerState<MachineScopeButton> createState() => _MachineScopeButtonState();
}

class _MachineScopeButtonState extends ConsumerState<MachineScopeButton> {
  final CarbonPopupController _controller = CarbonPopupController();
  // The popup restores focus to what had it when the menu opened, and a
  // pointer press does not focus the trigger first, so name the target.
  final FocusNode _triggerFocus = FocusNode(debugLabel: 'MachineScopeButton');

  @override
  void initState() {
    super.initState();
    _controller.addListener(_onControllerChanged);
  }

  @override
  void dispose() {
    _controller
      ..removeListener(_onControllerChanged)
      ..dispose();
    _triggerFocus.dispose();
    super.dispose();
  }

  void _onControllerChanged() {
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    if (ref.watch(demoModeProvider)) return const SizedBox.shrink();
    final candidates = scopeCandidates(ref.watch(machineDirectoryProvider));
    final lives = {
      for (final m in candidates) m.id: machineLivenessOf(ref, m.id),
    };
    final problem = lives.values.any(_hasProblem);
    if (candidates.length <= 1 && !problem) return const SizedBox.shrink();

    final scope = ref.watch(machineScopeProvider);
    final notifier = ref.read(machineScopeProvider.notifier);
    final rows = ref.watch(listedRecentSessionsProvider);
    final statuses = ref.watch(recentSessionStatusesProvider);
    final running = ref
        .watch(projectViewsProvider)
        .fold<int>(0, (n, v) => n + v.liveCount);
    final label = machineScopeLabel(candidates, scope);
    final summary = machineScopeSummary(candidates.length, running);

    final t = CarbonTheme.of(context);
    final c = t.colors;
    final navScope = CarbonSideNavScope.of(context);
    final open = _controller.isOpen;

    final entries = <CarbonMenuEntry>[
      CarbonMenuGroup(
        label: 'Machines',
        children: [
          for (final m in candidates)
            CarbonMenuCheckItem(
              label: m.name,
              checked: scope.isChecked(m.id),
              onChanged: (_) => notifier.toggle(m.id),
              icon: CarbonLivenessDot(
                liveness: lives[m.id]!.liveness,
                semanticLabel: lives[m.id]!.label,
                hollowFill: c.background.withValues(alpha: 0),
              ),
              shortcut: lives[m.id]!.conflict
                  ? 'Connection conflict'
                  : m.isLocal
                  ? [
                      'This machine',
                      ?machineActivityLine(m, rows, statuses),
                    ].join(' · ')
                  : machineStatusLine(m, rows, statuses),
            ),
        ],
      ),
      if (problem)
        CarbonMenuGroup(
          label: 'Connection',
          children: [
            for (final m in candidates)
              if (_hasProblem(lives[m.id]!))
                if (m.id == kLocalMachineKey)
                  CarbonMenuItem(
                    label: 'Restart bridge',
                    onPressed: () =>
                        unawaited(ref.read(hostControllerProvider).retryNow()),
                  )
                else
                  CarbonMenuItem(
                    label: 'Retry ${m.name}',
                    onPressed: () => ref
                        .read(relayConnectionManagerProvider)
                        .peek(m.id)
                        ?.retry(),
                  ),
          ],
        ),
      const CarbonMenuDivider(),
      CarbonMenuItem(label: 'Select all', onPressed: notifier.selectAll),
      if (widget.onRefresh != null)
        CarbonMenuItem(label: 'Refresh sessions', onPressed: widget.onRefresh),
      CarbonMenuItem(
        label: 'Manage machines…',
        onPressed: () => openMachineManagement(context),
      ),
    ];

    return Padding(
      padding: EdgeInsetsDirectional.only(
        start: navScope.inset,
        end: navScope.endInset,
        top: CarbonSpacing.spacing03,
        bottom: CarbonSpacing.spacing02,
      ),
      child: CarbonMenu(
        controller: _controller,
        restoreFocus: _triggerFocus,
        preferAbove: true,
        closeOnToggle: false,
        entries: entries,
        child: CarbonInteraction(
          focusNode: _triggerFocus,
          onPressed: _controller.toggle,
          label:
              'Machine scope: $label, $summary'
              '${problem ? ', connection problem' : ''}',
          expanded: open,
          excludeChildSemantics: true,
          builder: (context, state, _) => CarbonFocusRing(
            visible: state.focusVisible,
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: state.pressed
                    ? c.backgroundActive
                    : state.hovered
                    ? c.backgroundHover
                    : null,
                border: Border.all(
                  color: t.borderStrong(1),
                  width: CarbonBorders.hairline,
                ),
              ),
              child: ConstrainedBox(
                constraints: BoxConstraints(minHeight: t.minTarget),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: CarbonSpacing.spacing03,
                    vertical: CarbonSpacing.spacing02,
                  ),
                  child: Row(
                    children: [
                      CarbonIcon(CarbonIcons.screen, color: c.iconSecondary),
                      const SizedBox(width: CarbonSpacing.spacing03),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              label,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: t.typography.control.copyWith(
                                color: c.textPrimary,
                              ),
                            ),
                            Text(
                              summary,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: t.typography.helper.copyWith(
                                color: c.textSecondary,
                              ),
                            ),
                          ],
                        ),
                      ),
                      if (problem) ...[
                        CarbonIcon(
                          CarbonIcons.warningAltFilled,
                          color: c.supportError,
                        ),
                        const SizedBox(width: CarbonSpacing.spacing02),
                      ],
                      AnimatedRotation(
                        turns: open ? 0.5 : 0,
                        duration: CarbonMotion.resolve(
                          context,
                          CarbonMotion.fast02,
                        ),
                        curve: CarbonMotion.standard,
                        child: CarbonIcon(
                          CarbonIcons.chevronDown,
                          color: c.iconSecondary,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
