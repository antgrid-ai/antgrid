import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../design/ab_carbon.dart';
import '../models/ab_message.dart' show CommandInfo;
import '../models/command_models.dart';
import '../providers/providers.dart';
import '../util/detached.dart';
import 'carbon_confirm.dart';

class CommandTray extends ConsumerWidget {
  const CommandTray({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final commands = ref.watch(commandsProvider);
    // Outside any scope: the empty tray must stay a bare box so it costs the
    // panel nothing and mounts no Carbon theme.
    if (commands.isEmpty) return const SizedBox.shrink();

    return AbCarbonScope(
      child: Builder(
        builder: (context) {
          final theme = CarbonTheme.of(context);
          final colors = theme.colors;
          return Container(
            // The hairline is drawn inside the height, so a touch-sized
            // button needs it added or it overflows by that pixel.
            height: theme.minTarget + CarbonBorders.hairline,
            decoration: BoxDecoration(
              color: colors.background,
              border: Border(
                top: BorderSide(
                  color: colors.borderSubtle00,
                  width: CarbonBorders.hairline,
                ),
              ),
            ),
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(
                horizontal: CarbonSpacing.spacing03,
              ),
              child: SizedBox(
                height: theme.minTarget,
                child: Row(
                  children: [
                    for (final command in commands)
                      _CommandButton(command: command),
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

class _CommandButton extends ConsumerWidget {
  final CommandInfo command;
  const _CommandButton({required this.command});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final current = ref.watch(commandStateProvider).value?.current;
    final status = current?.commandName == command.name
        ? current?.status
        : null;
    final colors = CarbonTheme.of(context).colors;

    final (Widget? icon, String? hint) = switch (status) {
      CommandStatus.running => (
        const CarbonIcon(CarbonIcons.circleDash),
        'Running',
      ),
      CommandStatus.success => (
        CarbonIcon(CarbonIcons.checkmarkFilled, color: colors.supportSuccess),
        'Last run succeeded',
      ),
      CommandStatus.failed => (
        CarbonIcon(CarbonIcons.errorFilled, color: colors.supportError),
        'Last run failed',
      ),
      _ when command.confirm => (
        const CarbonIcon(CarbonIcons.security),
        'Asks for confirmation',
      ),
      _ => (null, null),
    };

    return CarbonTooltip(
      message: hint ?? '',
      enabled: hint != null,
      child: CarbonButton(
        label: command.name,
        kind: CarbonButtonKind.ghost,
        size: CarbonButtonSize.small,
        icon: icon,
        // Ignores presses while the command runs, as the tap was ignored
        // before.
        busy: status == CommandStatus.running,
        maxLines: 1,
        onPressed: () => _runCommand(context, ref),
      ),
    );
  }

  void _runCommand(BuildContext context, WidgetRef ref) {
    // The container, not `ref`: the confirm dialog's Run button fires after
    // this bar may have been rebuilt away, and a `WidgetRef` touched past that
    // point throws.
    final container = ref.container;

    if (command.confirm) {
      detached('CommandTray', 'confirm command run', () async {
        final confirmed = await showCarbonConfirm(
          context,
          title: 'Run "${command.name}"?',
          body: 'This command requires confirmation before executing.',
          confirmLabel: 'Run',
        );
        if (confirmed) _sendCommandRun(container, command, confirmed: true);
      });
    } else {
      _sendCommandRun(container, command);
    }
  }
}

void _sendCommandRun(
  ProviderContainer ref,
  CommandInfo command, {
  bool confirmed = false,
}) {
  // A focused project id was NOT a sufficient guard: it is exactly the state
  // in which the façade throws while the session resolves, and the confirmed
  // path fires after a dialog that can outlive the session entirely. Resolve
  // the service off the session instead — no id is passed in either way,
  // since CommandService derives the (bare) projectId from its own session.
  final svc = focusedCheckoutServiceOrNull(ref, (s) => s.commandService);
  svc?.runCommand(command.name, confirmed: confirmed);
}
