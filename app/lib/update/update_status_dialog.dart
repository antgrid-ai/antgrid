import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../util/detached.dart';
import '../widgets/carbon_confirm.dart';
import 'update_check_controller.dart';
import 'update_check_result.dart';
import 'update_install_controller.dart';
import 'update_strategy.dart';

Future<void> showUpdateStatusDialog(
  BuildContext context,
  ProviderContainer container, {
  FocusNode? returnFocus,
}) async {
  final controller = container.read(updateCheckControllerProvider.notifier);
  if (!controller.claimDialog()) return;
  bool? install;
  try {
    detached('UpdateCheck', 'manual check', controller.checkManually);
    install = await showCarbonConfirmModal<bool>(
      context,
      builder: (_) => UncontrolledProviderScope(
        container: container,
        child: const UpdateStatusDialog(),
      ),
    );
  } finally {
    controller.releaseDialog();
    if (returnFocus?.context != null) returnFocus!.requestFocus();
  }
  if (install == true && context.mounted) {
    await container
        .read(updateInstallControllerProvider.notifier)
        .start(context);
  }
}

class UpdateStatusDialog extends ConsumerWidget {
  const UpdateStatusDialog({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final state = ref.watch(updateCheckControllerProvider);
    final installing = !ref.watch(updateInstallControllerProvider).canStart;
    final strategy = ref.watch(updateStrategyProvider);
    final result = state.result;
    final busy = installing || result?.status == UpdateCheckStatus.downloading;
    final title = state.checking
        ? 'Checking for updates…'
        : busy
        ? 'Update in progress'
        : switch (result?.status) {
            UpdateCheckStatus.upToDate => 'You’re up to date',
            UpdateCheckStatus.available => 'Update available',
            UpdateCheckStatus.restartReady => 'Update ready to restart',
            UpdateCheckStatus.failed => 'Couldn’t check for updates',
            _ => 'Updates unavailable',
          };
    final message = state.checking
        ? 'Contacting the update service.'
        : busy
        ? 'The platform update is already in progress.'
        : result?.message ??
              switch (result?.status) {
                UpdateCheckStatus.upToDate =>
                  'You’re running the latest available version.',
                UpdateCheckStatus.available =>
                  'A new version is available to install.',
                UpdateCheckStatus.restartReady =>
                  'The update has downloaded. Restart to install it.',
                UpdateCheckStatus.failed =>
                  'Try again when the update service is reachable.',
                _ => UpdateCheckResult.unsupported.message!,
              };
    final t = CarbonTheme.of(context);
    final actionable =
        !state.checking &&
        !busy &&
        (result?.actionable == true ||
            result?.status == UpdateCheckStatus.failed);
    return CarbonModal(
      size: CarbonModalSize.xs,
      label: 'Check for updates',
      title: title,
      body: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // The modal title is not a live region, so the message carries the
          // announcement of each state change.
          Semantics(
            liveRegion: true,
            child: Text(
              message,
              style: t.typography.body.copyWith(color: t.colors.textPrimary),
            ),
          ),
          if (!state.checking && result?.version != null) ...[
            const SizedBox(height: CarbonSpacing.spacing03),
            Text(
              'Version ${result!.version}',
              style: t.typography.code.copyWith(color: t.colors.textSecondary),
            ),
          ],
          if (state.checking || busy) ...[
            const SizedBox(height: CarbonSpacing.spacing05),
            const CarbonProgressBar(
              value: null,
              size: CarbonProgressBarSize.small,
              hideLabel: true,
              label: 'Checking for updates',
            ),
          ],
        ],
      ),
      actions: [
        if (actionable)
          CarbonModalAction(
            label: result!.status == UpdateCheckStatus.failed
                ? 'Retry'
                : strategy!.actionLabel(result),
            onPressed: () {
              if (result.status == UpdateCheckStatus.failed) {
                final controller = ref.read(
                  updateCheckControllerProvider.notifier,
                );
                detached(
                  'UpdateCheck',
                  'retry manual check',
                  controller.checkManually,
                );
              } else {
                Navigator.of(context).pop(true);
              }
            },
          ),
      ],
    );
  }
}
