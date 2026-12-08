import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../connection/supervisor_state.dart';
import '../../providers/agent_setup.dart';
import '../../providers/new_session_picker.dart';
import '../../providers/supervisor_status.dart';
import '../../util/detached.dart';

/// Where the composer's remote machine stands while it has not reported its
/// agents, shown above the composer.
///
/// Connecting gets no button: the connection supervisor is already retrying,
/// and a manual retry would only restart its climb. The user gets Reconnect
/// once the relay reports the machine absent, or the dial has given up; a
/// machine that is connected but never advertised its agents gets Retry.
class NewSessionRemoteStatus extends ConsumerStatefulWidget {
  const NewSessionRemoteStatus({super.key});

  @override
  ConsumerState<NewSessionRemoteStatus> createState() =>
      _NewSessionRemoteStatusState();
}

class _NewSessionRemoteStatusState
    extends ConsumerState<NewSessionRemoteStatus> {
  bool _retrying = false;

  Future<void> _retry(AgentSetupMachine machine) async {
    final container = ref.container;
    setState(() => _retrying = true);
    try {
      await retryAgentSetup(container, machine);
    } finally {
      if (mounted) setState(() => _retrying = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final machine = ref.watch(newSessionRemoteMachineProvider);
    if (machine == null) return const SizedBox.shrink();
    final tools = ref.watch(newSessionDetectedToolsProvider);
    if (!_retrying && !tools.hasError && tools.value != null) {
      return const SizedBox.shrink();
    }
    final connected =
        ref.watch(supervisorStatusProvider(machine.uuid!)).value is Connected;
    final absent = ref.watch(machineKnownOfflineProvider(machine.uuid!));
    final t = CarbonTheme.of(context);
    final Widget status;
    if (!_retrying && !tools.hasError && !absent) {
      status = Semantics(
        liveRegion: true,
        child: Row(
          children: [
            const CarbonSpinner(),
            const SizedBox(width: CarbonSpacing.spacing03),
            Flexible(
              child: Text(
                connected
                    ? 'Checking agents on ${machine.label}…'
                    : 'Connecting to ${machine.label}…',
                style:
                    (t.isTouch ? t.typography.body : t.typography.helper)
                        .copyWith(color: t.colors.textSecondary),
              ),
            ),
          ],
        ),
      );
    } else {
      status = CarbonNotification(
        key: const Key('new-session-remote-offline'),
        kind: CarbonNotificationKind.warning,
        title: connected
            ? 'Couldn’t check coding agents on ${machine.label}'
            : '${machine.label} is offline',
        subtitle: connected
            ? null
            : 'Make sure it is awake, Antgrid is running, and Remote is on.',
        action: CarbonNotificationAction(
          label: _retrying
              ? (connected ? 'Checking…' : 'Reconnecting…')
              : (connected ? 'Retry' : 'Reconnect'),
          onPressed: _retrying
              ? null
              : () => detached(
                  'NewSessionRemoteStatus',
                  'reconnect',
                  () => _retry(machine),
                ),
        ),
      );
    }
    return Padding(
      padding: const EdgeInsets.only(bottom: CarbonSpacing.spacing03),
      child: status,
    );
  }
}
