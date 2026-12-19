import 'dart:async';

import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../providers/machine_directory.dart';
import '../providers/machine_scope.dart';
import '../providers/project_index.dart';
import '../providers/project_work_status.dart';
import '../providers/lead_sidebar.dart' show listedRecentSessionsProvider;
import 'carbon_bottom_sheet.dart';
import 'carbon_status_dot.dart';
import 'machine_scope_menu.dart';

/// Opens the machine scope sheet from the phone's top bar.
Future<void> showMachineScopeSheet(BuildContext context) =>
    showCarbonModal<void>(
      context,
      presentation: const CarbonBottomSheetPresentation(),
      builder: (_) => MachineScopeSheet(hostContext: context),
    );

/// The phone's machine scope trigger. It is the top bar's title, so unlike the
/// desktop button it stays visible with a single machine.
class MobileScopeButton extends ConsumerWidget {
  const MobileScopeButton({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // The phone refuses every verb of a remote-off machine, so it is never a
    // candidate here whatever platform the widget is built on.
    final candidates = scopeCandidates(
      ref.watch(machineDirectoryProvider),
      mobile: true,
    );
    final scope = ref.watch(machineScopeProvider);
    final running = ref
        .watch(projectViewsProvider)
        .fold<int>(0, (n, v) => n + v.liveCount);
    final label = machineScopeLabel(candidates, scope);
    final summary = machineScopeSummary(candidates.length, running);

    final t = CarbonTheme.of(context);
    final c = t.colors;
    return CarbonInteraction(
      onPressed: () => unawaited(showMachineScopeSheet(context)),
      requestFocusOnTap: true,
      label: 'Machine scope: $label, $summary',
      excludeChildSemantics: true,
      builder: (context, state, _) => CarbonFocusRing(
        visible: state.focusVisible,
        child: ColoredBox(
          color: state.pressed
              ? c.backgroundActive
              : state.hovered
              ? c.backgroundHover
              : const Color(0x00000000),
          child: ConstrainedBox(
            constraints: BoxConstraints(minHeight: t.minTarget),
            child: Padding(
              padding: const EdgeInsets.symmetric(
                horizontal: CarbonSpacing.spacing03,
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
                          style: t.typography.body.copyWith(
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
                  const SizedBox(width: CarbonSpacing.spacing03),
                  CarbonIcon(CarbonIcons.chevronDown, color: c.iconSecondary),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// The sheet body: which machines the phone's views show.
///
/// Lists every online machine, including one whose remote-access switch is
/// off. The phone cannot drive that machine, so it shows locked with the
/// reason rather than vanishing and leaving the user to wonder.
class MachineScopeSheet extends ConsumerWidget {
  const MachineScopeSheet({super.key, this.hostContext});

  /// The context the sheet was opened from. "Manage machines…" opens its
  /// dialog from there because the sheet's own context is gone once it closes.
  final BuildContext? hostContext;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final online = [
      for (final m in ref.watch(machineDirectoryProvider))
        if (m.online) m,
    ];
    final scope = ref.watch(machineScopeProvider);
    final notifier = ref.read(machineScopeProvider.notifier);
    final rows = ref.watch(listedRecentSessionsProvider);
    final statuses = ref.watch(recentSessionStatusesProvider);

    return CarbonModal.informational(
      title: 'Machines',
      size: CarbonModalSize.lg,
      body: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (final m in online)
            if (m.remoteAccessEnabled == false)
              _LockedRow(machine: m)
            else
              _MachineRow(
                machine: m,
                checked: scope.isChecked(m.id),
                statusLine: machineStatusLine(m, rows, statuses),
                onChanged: (_) => notifier.toggle(m.id),
              ),
          _LinkRow(label: 'Select all', onPressed: notifier.selectAll),
          _LinkRow(
            label: 'Manage machines…',
            onPressed: () {
              final host = hostContext ?? context;
              Navigator.of(context).pop();
              if (host.mounted) openMachineManagement(host);
            },
          ),
        ],
      ),
    );
  }
}

class _MachineRow extends StatelessWidget {
  const _MachineRow({
    required this.machine,
    required this.checked,
    required this.statusLine,
    required this.onChanged,
  });

  final MachineInfo machine;
  final bool checked;
  final String statusLine;
  final ValueChanged<bool?> onChanged;

  @override
  Widget build(BuildContext context) {
    final t = CarbonTheme.of(context);
    final c = t.colors;
    return ConstrainedBox(
      constraints: BoxConstraints(minHeight: t.minTarget),
      child: Align(
        alignment: AlignmentDirectional.centerStart,
        child: CarbonCheckbox(
          value: checked,
          onChanged: onChanged,
          label: Row(
            children: [
              const CarbonLivenessDot(
                liveness: DrawerLiveness.connected,
                semanticLabel: 'Online',
              ),
              const SizedBox(width: CarbonSpacing.spacing04),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      machine.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: t.typography.code.copyWith(color: c.textPrimary),
                    ),
                    Text(
                      statusLine,
                      style: t.typography.helper.copyWith(
                        color: c.textSecondary,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _LockedRow extends StatelessWidget {
  const _LockedRow({required this.machine});

  final MachineInfo machine;

  @override
  Widget build(BuildContext context) {
    final t = CarbonTheme.of(context);
    final c = t.colors;
    return MergeSemantics(
      child: ConstrainedBox(
        constraints: BoxConstraints(minHeight: t.minTarget),
        child: Row(
          children: [
            // The lock stands in for the checkbox: its 3px box inset, 16px
            // indicator and 11px label gap, then the liveness-dot slot of the
            // rows above, so names start at the same x.
            const SizedBox(width: 3),
            CarbonIcon(CarbonIcons.locked, size: 16, color: c.iconSecondary),
            const SizedBox(width: 11),
            const SizedBox(width: CarbonSpacing.spacing03),
            const SizedBox(width: CarbonSpacing.spacing04),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    machine.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: t.typography.code.copyWith(color: c.textDisabled),
                  ),
                  Text(
                    'Remote access is off on this machine',
                    style: t.typography.helper.copyWith(
                      color: c.textSecondary,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _LinkRow extends StatelessWidget {
  const _LinkRow({required this.label, required this.onPressed});

  final String label;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    final t = CarbonTheme.of(context);
    return ConstrainedBox(
      constraints: BoxConstraints(minHeight: t.minTarget),
      child: Align(
        alignment: AlignmentDirectional.centerStart,
        child: CarbonLink(button: true, label: label, onPressed: onPressed),
      ),
    );
  }
}
