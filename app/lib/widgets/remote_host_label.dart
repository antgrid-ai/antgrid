import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../design/ab_carbon.dart';
import '../models/ab_message.dart' show createAbMessage;
import '../models/device_stats.dart';
import '../project/project_session_registry.dart' show projectStatusProvider;
import '../providers/account_agents.dart';
import '../providers/agent_coordinates.dart';
import '../providers/agent_transport.dart';
import '../providers/device_provisioning.dart';
import '../providers/projects.dart';
import '../providers/providers.dart' show focusedServiceOrNull;
import '../providers/recent_agents.dart';
import '../util/detached.dart';
import '../util/device_id.dart';
import '../utils/platform_utils.dart';

/// The machine hosting the focused project, or null when it is this one (or
/// undecidable yet).
///
/// Two sources, because a project reaches the focus by two routes. A LOCAL
/// store record answers for a folder this app opened — including the legacy
/// case of one recorded against another device. Everything else is a remote
/// focus that was never upserted locally: a machine's advertised project, whose
/// id is `<machineUuid>.<projectId>`, or a machine itself. Asking only the
/// local store meant the name never rendered for the route that actually
/// carries remote projects, so driving another machine looked exactly like
/// driving your own.
({String name, String? platform})? focusedRemoteHost(WidgetRef ref) {
  // Every session on a phone or tablet runs on another machine, so the name
  // would sit on every session and set none apart.
  if (isMobilePlatform) return null;
  final selectedId = ref.watch(selectedRegistrationIdProvider);
  if (selectedId == null) return null;
  // Until the local uuid resolves, local-vs-remote is undecidable — withhold
  // the name rather than flashing the wrong one.
  final localUuid = ref.watch(localDeviceUuidProvider).value;
  if (localUuid == null) return null;

  for (final project in ref.watch(projectsProvider)) {
    if (project.projectId != selectedId) continue;
    return project.isLocalFor(localUuid)
        ? null
        : (name: project.hostMachineName, platform: null);
  }

  final base = baseDeviceUuid(selectedId);
  if (base == localUuid) return null;
  return resolveMachineDisplay(
    base: base,
    inventory: ref.watch(accountAgentsProvider).value,
    recents: ref.watch(recentAgentsProvider),
  );
}

/// [RemoteHostLabel] fed with the focused project's host figures. A cold
/// project reads the status cache, which never holds them, so its tooltip
/// names the machine alone.
class FocusedRemoteHostLabel extends ConsumerWidget {
  const FocusedRemoteHostLabel({super.key, required this.host});

  final ({String name, String? platform}) host;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final selectedId = ref.watch(selectedRegistrationIdProvider);
    final stats = selectedId == null
        ? null
        : ref.watch(
            projectStatusProvider(
              selectedId,
            ).select((s) => s.value?.machineStats),
          );
    // Captured now: the hover fires long after this build, and a WidgetRef
    // read on a disposed element throws.
    final container = ref.container;
    return RemoteHostLabel(
      hostMachineName: host.name,
      platform: host.platform,
      ram: stats == null
          ? null
          : ramLine(total: stats.ramTotalBytes, free: stats.ramAvailableBytes),
      cpuPercent: stats?.cpuPercent,
      // The host samples nothing until asked; the answer lands in
      // machineStats. A passive hover, so a project with no live session is
      // not warmed for it.
      onRequestStats: () =>
          detached('RemoteHostLabel', 'machine:stats request failed', () async {
            await focusedServiceOrNull(
              container,
              (s) => s.send(createAbMessage('machine:stats:request', const {})),
            );
          }),
    );
  }
}

/// The machine a remote session runs on, beside the branch in the agent bar.
/// It sits there and not by the title bar's remote-access control because
/// that control is about THIS computer, and a remote machine's name next to
/// "Remote off" read as that machine being off.
///
/// A label, not a button: nothing in the app shows one machine's details, and
/// a click target that does nothing promises one.
///
/// [platform] is null when nothing has said — the machine is known only from
/// the reconnect list, which caches coordinates and not a platform.
class RemoteHostLabel extends StatelessWidget {
  final String hostMachineName;
  final String? platform;

  /// `RAM 18.2 / 32.0 GB`, from the host's latest `machine:stats`; null
  /// until a bridge new enough to send one has.
  final String? ram;

  /// Host CPU busy share, 0-100, from the same `machine:stats` as [ram].
  final int? cpuPercent;

  /// Called when the pointer enters the label: the host reports its load only
  /// on request, and the tooltip it feeds appears on this same hover.
  final VoidCallback? onRequestStats;

  const RemoteHostLabel({
    super.key,
    required this.hostMachineName,
    required this.platform,
    this.ram,
    this.cpuPercent,
    this.onRequestStats,
  });

  /// Unstated reads as desktop, not unknown: every machine that can host an
  /// agent is a desktop-class one, so the server glyph is reserved for a
  /// platform the inventory named and this build does not recognise.
  CarbonIcons get _icon => switch (platform) {
    'ios' || 'android' => CarbonIcons.mobile,
    'macos' || 'linux' || 'windows' || null => CarbonIcons.laptop,
    _ => CarbonIcons.serverDns,
  };

  @override
  Widget build(BuildContext context) {
    final label = hostMachineName.isEmpty ? 'Remote host' : hostMachineName;
    return AbCarbonScope(
      child: Builder(
        builder: (context) {
          final t = CarbonTheme.of(context);
          return MouseRegion(
            onEnter: (_) => onRequestStats?.call(),
            child: CarbonTooltip(
              // The bar is crowded enough; the figures are a hover-only detail.
              message: [
                'Running on $label',
                ?(cpuPercent == null ? null : 'CPU $cpuPercent%'),
                ?ram,
              ].join('\n'),
              child: Padding(
                padding: const EdgeInsetsDirectional.symmetric(
                  horizontal: CarbonSpacing.spacing03,
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  spacing: CarbonSpacing.spacing03,
                  children: [
                    CarbonIcon(_icon, size: 16, color: t.colors.iconSecondary),
                    Flexible(
                      child: Text(
                        label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: t.typography.control.copyWith(
                          color: t.colors.textSecondary,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}
