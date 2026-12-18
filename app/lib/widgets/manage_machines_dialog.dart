import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:collection/collection.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/drawer_entry.dart';
import '../providers/drawer_entries.dart';
import '../providers/machine_directory.dart';
import '../providers/project_work_status.dart';
import '../providers/providers.dart' show machineConnectionProvider;
import '../providers/lead_sidebar.dart' show listedRecentSessionsProvider;
import 'carbon_confirm.dart';
import 'carbon_status_dot.dart';
import 'machine_scope_menu.dart';

/// Opens the Machines dialog over the root navigator.
Future<void> showManageMachinesDialog(BuildContext context) =>
    showCarbonConfirmModal<void>(
      context,
      builder: (_) => const ManageMachinesDialog(),
    );

/// Every machine on the account, offline ones included: a stale machine is
/// exactly what Forget is for. This is the only place a machine can be
/// forgotten.
class ManageMachinesDialog extends ConsumerWidget {
  const ManageMachinesDialog({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final machines = ref.watch(machineDirectoryProvider);
    return CarbonModal(
      title: 'Machines',
      size: CarbonModalSize.sm,
      body: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [for (final m in machines) _MachineRow(machine: m)],
      ),
      actions: [
        CarbonModalAction(
          label: 'Close',
          kind: CarbonButtonKind.secondary,
          onPressed: () => Navigator.of(context).pop(),
        ),
      ],
    );
  }
}

class _MachineRow extends ConsumerWidget {
  const _MachineRow({required this.machine});

  final MachineInfo machine;

  Future<void> _forget(BuildContext context, WidgetRef ref) async {
    // Captured before the confirm await: a confirmed Forget must still run if
    // this row was rebuilt away while the confirm was open.
    final container = ref.container;
    final scope = FocusScope.of(context);
    final entry = ref
        .read(drawerEntriesProvider)
        .firstWhereOrNull((e) => e.machineUuid == machine.id);
    final deviceId = entry is RemoteAgentEntry
        ? entry.agent.agentDeviceId
        : machine.id;
    final ok = await showCarbonConfirm(
      context,
      title: 'Forget ${machine.name}?',
      body:
          'This clears the cached sessions and connection details for this '
          'machine. It comes back on its own while it is signed in to your '
          'account.',
      confirmLabel: 'Forget',
      danger: true,
    );
    if (!ok) return;
    await container
        .read(machineConnectionProvider.notifier)
        .forgetMachine(deviceId);
    // The row, and the Forget button that had focus, are gone by the next
    // frame; without a new target the keyboard user is dropped out of the
    // dialog.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (scope.context?.mounted != true) return;
      final focused = FocusManager.instance.primaryFocus;
      if (focused != null &&
          focused != scope &&
          focused.ancestors.contains(scope)) {
        return;
      }
      scope.requestFocus();
    });
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = CarbonTheme.of(context);
    final c = t.colors;
    final liveness = machineLivenessOf(ref, machine.id);
    final status = machine.isLocal
        ? 'This machine'
        : machineStatusLine(
            machine,
            ref.watch(listedRecentSessionsProvider),
            ref.watch(recentSessionStatusesProvider),
          );
    return ConstrainedBox(
      constraints: BoxConstraints(minHeight: t.minTarget),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: CarbonSpacing.spacing02),
        child: Row(
          children: [
            CarbonLivenessDot(
              liveness: machine.online
                  ? liveness.liveness
                  : DrawerLiveness.offline,
              semanticLabel: machine.online ? liveness.label : 'Offline',
              hollowFill: c.background.withValues(alpha: 0),
            ),
            const SizedBox(width: CarbonSpacing.spacing04),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    machine.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: t.typography.body.copyWith(color: c.textPrimary),
                  ),
                  Text(
                    status,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: t.typography.helper.copyWith(
                      color: c.textSecondary,
                    ),
                  ),
                ],
              ),
            ),
            if (!machine.isLocal)
              CarbonButton(
                label: 'Forget',
                kind: CarbonButtonKind.dangerGhost,
                size: CarbonButtonSize.small,
                semanticLabel: 'Forget ${machine.name}',
                onPressed: () => _forget(context, ref),
              ),
          ],
        ),
      ),
    );
  }
}
