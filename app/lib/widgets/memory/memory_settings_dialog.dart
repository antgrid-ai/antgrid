import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../models/memory.dart';
import '../../providers/memory.dart';
import '../../util/detached.dart';
import 'memory_error.dart';
import 'memory_mutation.dart';

/// [context] must sit under an `AbCarbonScope`: the modal route takes its theme
/// and density from the presenting context.
Future<void> showMemorySettings(
  BuildContext context, {
  required MemoryTarget target,
  required Future<void> Function() onExportAll,
  String? machineName,
}) => showCarbonModal<void>(
  context,
  builder: (_) => MemorySettingsDialog(
    target: target,
    onExportAll: onExportAll,
    machineName: machineName,
  ),
);

class MemorySettingsDialog extends ConsumerStatefulWidget {
  const MemorySettingsDialog({
    super.key,
    required this.target,
    required this.onExportAll,
    this.machineName,
  });

  final MemoryTarget target;
  final Future<void> Function() onExportAll;

  /// Null for the local machine.
  final String? machineName;

  @override
  ConsumerState<MemorySettingsDialog> createState() =>
      _MemorySettingsDialogState();
}

class _MemorySettingsDialogState extends ConsumerState<MemorySettingsDialog>
    with MemoryMutation<MemorySettingsDialog> {
  @override
  MemoryTarget get mutationTarget => widget.target;

  @override
  String? get mutationMachineName => widget.machineName;

  String get _machine => widget.machineName ?? 'this machine';

  /// The dialog's content becomes the question, so no second modal is stacked
  /// on this one.
  bool _confirmingOff = false;
  final _turnOffNode = FocusNode(debugLabel: 'memory turn off');

  @override
  void dispose() {
    _turnOffNode.dispose();
    super.dispose();
  }

  void _askTurnOff() => setState(() {
    mutationError = null;
    _confirmingOff = true;
  });

  void _cancelTurnOff() {
    if (busy) return;
    setState(() {
      mutationError = null;
      _confirmingOff = false;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _turnOffNode.requestFocus();
    });
  }

  Future<void> _turnOff() async {
    if (await sendMutation({'op': 'settings', 'enabled': false}) && mounted) {
      // Not maybePop: the question still being shown would veto it.
      Navigator.of(context).pop();
    }
  }

  Widget _loadFailed(Object error, VoidCallback onRetry) => CarbonNotification(
    key: ValueKey(error),
    kind: CarbonNotificationKind.error,
    title: "Couldn't load these settings",
    subtitle: memoryErrorCopy(error, machine: widget.machineName),
    action: CarbonNotificationAction(label: 'Retry', onPressed: onRetry),
  );

  Widget _body(
    AsyncValue<MemoryStatus> statusAsync,
    AsyncValue<MemoryProjects> projectsAsync,
  ) {
    final t = CarbonTheme.of(context);
    final status = statusAsync.value;
    final projects = projectsAsync.value;
    final statusError = status == null && !statusAsync.isLoading
        ? statusAsync.error
        : null;
    final projectsError = projects == null && !projectsAsync.isLoading
        ? projectsAsync.error
        : null;
    void retry() {
      ref.invalidate(memoryStatusProvider(widget.target));
      ref.invalidate(memoryProjectsProvider(widget.target));
    }

    // One failure usually takes both reads with it, and one Retry asks for
    // both, so it is said once.
    if (statusError != null) return _loadFailed(statusError, retry);
    final machinePaused = status?.paused ?? false;
    final live = [
      for (final p in projects?.projects ?? const <MemoryProjectSummary>[])
        if (!p.removed) p,
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (mutationError case final error?) ...[
          CarbonNotification(
            key: ValueKey(error),
            kind: CarbonNotificationKind.error,
            subtitle: error,
          ),
          const SizedBox(height: CarbonSpacing.spacing05),
        ],
        if (status == null)
          const Center(child: CarbonLoading(size: CarbonLoadingSize.small))
        else ...[
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: CarbonToggle(
              labelText: 'Let agents save memories',
              value: !status.paused,
              onChanged: busy
                  ? null
                  : (v) => detached(
                      'Memory',
                      'pause toggle failed',
                      () => sendMutation({'op': 'settings', 'paused': !v}),
                    ),
            ),
          ),
          const SizedBox(height: CarbonSpacing.spacing02),
          Text(
            "When this is off, agents can still recall what's saved, and you can still edit and forget memories.",
            style: t.typography.helper.copyWith(color: t.colors.textSecondary),
          ),
        ],
        const SizedBox(height: CarbonSpacing.spacing05),
        if (machinePaused) ...[
          Text(
            'Saving is paused for every project.',
            style: t.typography.helper.copyWith(color: t.colors.textSecondary),
          ),
          const SizedBox(height: CarbonSpacing.spacing03),
        ],
        if (projectsError != null)
          _loadFailed(projectsError, retry)
        else
          CarbonContainedList(
          label: 'Saving by project',
          variant: CarbonContainedListVariant.disclosed,
          status: projects == null
              ? CarbonContainedListStatus.loading
              : CarbonContainedListStatus.content,
          emptyContent: Text(
            'No projects yet.',
            style: t.typography.body.copyWith(color: t.colors.textSecondary),
          ),
          children: [
            for (final p in live)
              CarbonContainedListRow(
                key: ValueKey(p.projectId),
                title: p.displayName,
                actions: [
                  CarbonToggle(
                    small: true,
                    value: !machinePaused && !p.paused,
                    semanticLabel: 'Saving for ${p.displayName}',
                    onText: 'Saving',
                    offText: 'Paused',
                    onChanged: busy || machinePaused
                        ? null
                        : (v) => detached(
                            'Memory',
                            'project pause toggle failed',
                            () => sendMutation({
                              'op': 'settings',
                              'project_id': p.projectId,
                              'project_paused': !v,
                            }),
                          ),
                  ),
                ],
              ),
          ],
        ),
        const SizedBox(height: CarbonSpacing.spacing05),
        Text(
          "Memories stay on $_machine. Agents treat them as notes, not instructions: your repository's own docs always win.",
          style: t.typography.body.copyWith(color: t.colors.textSecondary),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final status = ref.watch(memoryStatusProvider(widget.target));
    final projects = ref.watch(memoryProjectsProvider(widget.target));
    return PopScope(
      // Escape answers the question before it closes the dialog.
      canPop: !_confirmingOff,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) _cancelTurnOff();
      },
      child: _confirmingOff ? _question() : _settings(status, projects),
    );
  }

  Widget _question() {
    final t = CarbonTheme.of(context);
    return CarbonModal(
      key: const ValueKey('turn-off'),
      title: 'Turn off Memory',
      onClose: _cancelTurnOff,
      body: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            'Agents stop saving and recalling memories. Everything saved stays on $_machine, and you can turn Memory back on here.',
            style: t.typography.body.copyWith(color: t.colors.textPrimary),
          ),
          if (mutationError case final error?) ...[
            const SizedBox(height: CarbonSpacing.spacing05),
            CarbonNotification(
              key: ValueKey(error),
              kind: CarbonNotificationKind.error,
              subtitle: error,
            ),
          ],
        ],
      ),
      actions: [
        CarbonModalAction(
          label: 'Cancel',
          kind: CarbonButtonKind.secondary,
          autofocus: true,
          onPressed: busy ? null : _cancelTurnOff,
        ),
        CarbonModalAction(
          label: 'Turn off',
          kind: CarbonButtonKind.danger,
          busy: busy,
          onPressed: () => detached('Memory', 'turn off failed', _turnOff),
        ),
      ],
    );
  }

  Widget _settings(
    AsyncValue<MemoryStatus> status,
    AsyncValue<MemoryProjects> projects,
  ) {
    return CarbonModal(
      key: const ValueKey('settings'),
      title: 'Memory settings',
      body: _body(status, projects),
      actions: [
        CarbonModalAction(
          label: 'Export all memories',
          kind: CarbonButtonKind.secondary,
          onPressed: () {
            final export = widget.onExportAll;
            Navigator.of(context).pop();
            detached('Memory', 'export failed', export);
          },
        ),
        CarbonModalAction(
          label: 'Turn off Memory',
          kind: CarbonButtonKind.danger,
          focusNode: _turnOffNode,
          onPressed: busy ? null : _askTurnOff,
        ),
      ],
    );
  }
}
