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
import '../util/ab_log.dart';
import '../util/detached.dart';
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
class ManageMachinesDialog extends ConsumerStatefulWidget {
  const ManageMachinesDialog({super.key});

  @override
  ConsumerState<ManageMachinesDialog> createState() =>
      _ManageMachinesDialogState();
}

/// Captured when Forget is pressed, so the confirmed action does not depend on
/// the row still being there.
typedef _Pending = ({String machineId, String name, String deviceId});

class _ManageMachinesDialogState extends ConsumerState<ManageMachinesDialog> {
  _Pending? _pending;
  bool _forgetting = false;
  String? _error;
  final _rowNodes = <String, FocusNode>{};

  FocusNode _rowNode(String id) => _rowNodes.putIfAbsent(id, FocusNode.new);

  @override
  void dispose() {
    for (final node in _rowNodes.values) {
      node.dispose();
    }
    super.dispose();
  }

  void _ask(MachineInfo machine) {
    final entry = ref
        .read(drawerEntriesProvider)
        .firstWhereOrNull((e) => e.machineUuid == machine.id);
    setState(() {
      _error = null;
      _pending = (
        machineId: machine.id,
        name: machine.name,
        deviceId: entry is RemoteAgentEntry
            ? entry.agent.agentDeviceId
            : machine.id,
      );
    });
  }

  /// The question and the list are separate subtrees, so whatever had focus is
  /// gone after a swap; without a new target the keyboard user is dropped out of
  /// the dialog.
  void _backToList(String? focusId) {
    setState(() {
      _pending = null;
      _forgetting = false;
      _error = null;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final node =
          _rowNodes[focusId] ??
          ref
              .read(machineDirectoryProvider)
              .where((m) => !m.isLocal)
              .map((m) => _rowNodes[m.id])
              .nonNulls
              .firstOrNull;
      node?.requestFocus();
    });
  }

  Future<void> _forget(_Pending pending) async {
    if (_forgetting) return;
    final container = ref.container;
    setState(() {
      _forgetting = true;
      _error = null;
    });
    try {
      await container
          .read(machineConnectionProvider.notifier)
          .forgetMachine(pending.deviceId);
    } catch (e) {
      AbLog.warn('Machines', 'forget failed', fields: {'error': '$e'});
      if (!mounted) return;
      setState(() {
        _forgetting = false;
        _error = "Couldn't forget ${pending.name}. Try again.";
      });
      return;
    }
    if (!mounted) return;
    _rowNodes.remove(pending.machineId)?.dispose();
    _backToList(null);
  }

  @override
  Widget build(BuildContext context) {
    final machines = ref.watch(machineDirectoryProvider);
    final pending = _pending;
    return PopScope(
      // Escape answers the question before it closes the dialog.
      canPop: pending == null,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop && !_forgetting) _backToList(_pending?.machineId);
      },
      child: pending != null
          ? _question(context, pending)
          : CarbonModal(
              key: const ValueKey('machines'),
              title: 'Machines',
              size: CarbonModalSize.sm,
              body: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  for (final m in machines)
                    _MachineRow(
                      key: ValueKey(m.id),
                      machine: m,
                      focusNode: _rowNode(m.id),
                      onForget: () => _ask(m),
                    ),
                ],
              ),
            ),
    );
  }

  Widget _question(BuildContext context, _Pending pending) {
    final t = CarbonTheme.of(context);
    void cancel() => _backToList(pending.machineId);
    return CarbonModal(
      key: const ValueKey('forget'),
      title: 'Forget ${pending.name}',
      size: CarbonModalSize.sm,
      onClose: _forgetting ? () {} : cancel,
      body: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            'This clears the cached sessions and connection details for this '
            'machine. It comes back on its own while it is signed in to your '
            'account.',
            style: t.typography.body.copyWith(color: t.colors.textPrimary),
          ),
          if (_error != null) ...[
            const SizedBox(height: CarbonSpacing.spacing05),
            CarbonNotification(
              kind: CarbonNotificationKind.error,
              subtitle: _error,
            ),
          ],
        ],
      ),
      actions: [
        CarbonModalAction(
          label: 'Cancel',
          kind: CarbonButtonKind.secondary,
          autofocus: true,
          onPressed: _forgetting ? null : cancel,
        ),
        CarbonModalAction(
          label: 'Forget',
          kind: CarbonButtonKind.danger,
          busy: _forgetting,
          onPressed: () =>
              detached('Machines', 'forget', () => _forget(pending)),
        ),
      ],
    );
  }
}

class _MachineRow extends ConsumerWidget {
  const _MachineRow({
    super.key,
    required this.machine,
    required this.focusNode,
    required this.onForget,
  });

  final MachineInfo machine;
  final FocusNode focusNode;
  final VoidCallback onForget;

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
                focusNode: focusNode,
                onPressed: onForget,
              ),
          ],
        ),
      ),
    );
  }
}
