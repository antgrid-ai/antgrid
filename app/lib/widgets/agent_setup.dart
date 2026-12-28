import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../providers/account_agents.dart';
import '../providers/account_machines.dart';
import '../providers/agent_setup.dart';
import '../providers/new_session_picker.dart';
import '../providers/ui_attention_providers.dart';
import '../util/detached.dart';
import '../util/external_url.dart';
import '../utils/platform_utils.dart';
import 'carbon_confirm.dart';
import 'carbon_disclosure_button.dart';
import 'new_session/picker_sources.dart';

Future<void> showAgentSetup(BuildContext context, AgentSetupMachine machine) =>
    showCarbonConfirmModal<void>(
      context,
      builder: (_) => AgentSetupDialog(machine: machine),
    );

/// Running text for the setup surfaces: helper size in a compact sidebar,
/// body size on touch, where small text is hard to read.
TextStyle _setupText(CarbonThemeData t) =>
    (t.isTouch ? t.typography.body : t.typography.helper).copyWith(
      color: t.colors.textSecondary,
    );

class AgentSetupHelp extends ConsumerStatefulWidget {
  const AgentSetupHelp({
    super.key,
    this.tools,
    this.inDialog = false,
    this.showComputerChoice = true,
    this.compactButtons = true,
  });

  final AsyncValue<Map<String, String?>?>? tools;
  final bool inDialog;
  final bool showComputerChoice;
  final bool compactButtons;

  @override
  ConsumerState<AgentSetupHelp> createState() => _AgentSetupHelpState();
}

class _AgentSetupHelpState extends ConsumerState<AgentSetupHelp> {
  bool _troubleshooting = false;
  bool _retrying = false;
  String? _retryError;

  Future<void> _retry(AgentSetupMachine machine) async {
    final container = ref.container;
    setState(() {
      _retrying = true;
      _retryError = null;
    });
    try {
      await retryAgentSetup(container, machine);
    } catch (_) {
      if (mounted) {
        setState(
          () => _retryError = 'The check failed. Try troubleshooting below.',
        );
      }
    } finally {
      if (mounted) setState(() => _retrying = false);
    }
  }

  Future<void> _chooseComputer() {
    final container = ref.container;
    return showCarbonConfirmModal<void>(
      context,
      builder: (modalContext) {
        final t = CarbonTheme.of(modalContext);
        return CarbonModal.informational(
          title: 'Choose a computer',
          body: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _ComputerList(
                onSelected: (_) {
                  container
                      .read(workbenchSurfaceProvider.notifier)
                      .set(WorkbenchSurface.newSession);
                },
              ),
              const SizedBox(height: CarbonSpacing.spacing05),
              Text(
                'To add another computer, install Antgrid there, sign in with '
                'the same account, and turn on Remote.',
                style: t.typography.body.copyWith(
                  color: t.colors.textSecondary,
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final t = CarbonTheme.of(context);
    final machine = ref.watch(agentSetupMachineProvider);
    final AsyncValue<Map<String, String?>?> tools =
        widget.tools ?? ref.watch(agentSetupToolsProvider);
    final checking =
        _retrying ||
        tools.isLoading ||
        (!tools.hasError && tools.value == null);
    final failed = tools.hasError || _retryError != null;
    final found = !checking && !failed && (tools.value?.isNotEmpty ?? false);
    final names = tools.value?.entries.map((e) => e.value ?? e.key).join(', ');
    // Nothing can be installed on another computer from a phone, so a phone
    // looking at a remote machine gets no install guides or support page.
    final installElsewhere = isMobilePlatform && machine.uuid != null;
    final status = checking
        ? 'Checking agents on ${machine.label}…'
        : failed
        ? 'Couldn’t check agents on ${machine.label}.'
        : found
        ? '$names detected on ${machine.label}.'
        : installElsewhere
        ? 'No coding agent found on ${machine.label}. Install one on that '
              'computer, then check again.'
        : 'No coding agent found on ${machine.label}. Install one to start a session.';
    final size = widget.compactButtons ? CarbonButtonSize.small : null;
    const gap = SizedBox(height: CarbonSpacing.spacing03);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Semantics(
          liveRegion: true,
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (checking || failed || found) ...[
                SizedBox.square(
                  dimension: 16,
                  child: checking
                      ? const CarbonSpinner()
                      : CarbonIcon(
                          failed
                              ? CarbonIcons.errorFilled
                              : CarbonIcons.checkmarkFilled,
                          size: 16,
                          color: failed
                              ? t.colors.supportError
                              : t.colors.supportSuccess,
                        ),
                ),
                const SizedBox(width: CarbonSpacing.spacing03),
              ],
              Flexible(child: Text(status, style: _setupText(t))),
            ],
          ),
        ),
        gap,
        Wrap(
          spacing: CarbonSpacing.spacing03,
          runSpacing: CarbonSpacing.spacing03,
          children: [
            if (!widget.inDialog &&
                !installElsewhere &&
                !checking &&
                !failed &&
                !found)
              CarbonButton(
                label: 'Set up a coding agent',
                size: size,
                onPressed: () => detached(
                  'AgentSetup',
                  'open setup',
                  () => showAgentSetup(context, machine),
                ),
              ),
            CarbonButton(
              key: const ValueKey('agent-setup-retry'),
              label: checking
                  ? 'Checking…'
                  : failed
                  ? 'Retry'
                  : 'Check again',
              kind: CarbonButtonKind.tertiary,
              size: size,
              // Keeps keyboard focus while a scan changes the status above.
              focusableWhenDisabled: true,
              onPressed: checking
                  ? null
                  : () => detached(
                      'AgentSetup',
                      'retry detection',
                      () => _retry(machine),
                    ),
            ),
          ],
        ),
        gap,
        Wrap(
          spacing: CarbonSpacing.spacing05,
          runSpacing: CarbonSpacing.spacing03,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            if (!widget.inDialog && widget.showComputerChoice)
              CarbonLink(
                label: 'Use another computer',
                button: true,
                onPressed: () =>
                    detached('AgentSetup', 'choose computer', _chooseComputer),
              ),
            CarbonDisclosureButton(
              label: failed ? 'Troubleshoot' : 'Already installed?',
              // Flush only when nothing precedes it in the row.
              flushStart: widget.inDialog || !widget.showComputerChoice,
              size: CarbonButtonSize.small,
              open: _troubleshooting,
              onPressed: () =>
                  setState(() => _troubleshooting = !_troubleshooting),
            ),
          ],
        ),
        if (_troubleshooting) ...[
          gap,
          Text(
            machine.uuid == null
                ? 'Open the agent in a new terminal on this computer and finish '
                      'its sign-in. If it works there, check again. If Antgrid still '
                      'cannot find it, restart Antgrid to refresh its environment.'
                : 'Make sure ${machine.label} is awake, Antgrid is running, and '
                      'Remote is on. Install and sign in to the agent on that computer, '
                      'then check again here.',
            style: _setupText(t),
          ),
          if (!installElsewhere) ...[
            gap,
            CarbonLink(
              label: 'Open support',
              icon: const CarbonIcon(CarbonIcons.launch),
              onPressed: () => detached(
                'AgentSetup',
                'open support',
                () => openExternalUrl(context, 'https://antgrid.ai/support'),
              ),
            ),
          ],
        ],
      ],
    );
  }
}

class AgentSetupDialog extends ConsumerWidget {
  const AgentSetupDialog({
    super.key,
    required this.machine,
    this.openUrl = openExternalUrl,
  });

  final AgentSetupMachine machine;
  final Future<void> Function(BuildContext, String) openUrl;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = CarbonTheme.of(context);
    final text = t.typography.body.copyWith(color: t.colors.textSecondary);
    final catalog = ref.watch(agentSetupCatalogProvider);
    final guides = catalog.where((agent) {
      final uri = Uri.tryParse(agent.installUrl ?? '');
      return uri != null && uri.scheme == 'https' && uri.host.isNotEmpty;
    }).toList();
    CarbonContainedListRow guide(String title, String url) =>
        CarbonContainedListRow(
          title: title,
          trailing: CarbonIcon(
            CarbonIcons.launch,
            color: t.colors.linkPrimary,
          ),
          onPressed: () => detached(
            'AgentSetup',
            'open installation guide',
            () => openUrl(context, url),
          ),
        );
    return CarbonModal.informational(
      title: 'Set up a coding agent',
      body: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            'Install one agent on ${machine.label}. Choose a guide and follow '
            'the instructions for that computer’s operating system.',
            style: text,
          ),
          const SizedBox(height: CarbonSpacing.spacing05),
          CarbonContainedList(
            label: null,
            children: [
              for (final agent in guides)
                guide('${agent.label} installation guide', agent.installUrl!),
              if (guides.isEmpty)
                guide(
                  'Open getting-started guide',
                  'https://antgrid.ai/get-started',
                ),
            ],
          ),
          const SizedBox(height: CarbonSpacing.spacing05),
          Text(
            'After installing, open the agent in a terminal and finish signing '
            'in, then check again here.',
            style: text,
          ),
          const SizedBox(height: CarbonSpacing.spacing05),
          AgentSetupHelp(key: ValueKey(machine.uuid), inDialog: true),
        ],
      ),
    );
  }
}

/// Every source the New Session picker offers — this computer, then each
/// machine on the account — as rows to pick one from.
class _ComputerList extends ConsumerWidget {
  const _ComputerList({required this.onSelected});

  final void Function(PickerSource) onSelected;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = CarbonTheme.of(context);
    final sources = ref.watch(pickerSourcesProvider);
    final visibleId = ref.watch(visiblePickerSourceProvider)?.id;
    final rows = [
      ...sources.where((s) => s.isLocal),
      ...sources.where((s) => !s.isLocal && s.machineUuid != null),
    ];
    final inventory = ref.watch(machineInventoryStatusProvider);
    if (rows.isEmpty && inventory == MachineInventoryStatus.loading) {
      return const CarbonInlineLoading(
        status: CarbonInlineLoadingStatus.active,
        description: kMachinesLoadingCopy,
      );
    }
    if (rows.isEmpty && inventory == MachineInventoryStatus.failed) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            kMachinesFailedCopy,
            style: t.typography.body.copyWith(color: t.colors.textError),
          ),
          CarbonLink(
            label: 'Retry',
            button: true,
            onPressed: () => ref.invalidate(accountAgentsProvider),
          ),
        ],
      );
    }
    if (rows.isEmpty) {
      return Text(
        kNoMachinesCopy,
        style: t.typography.body.copyWith(color: t.colors.textSecondary),
      );
    }
    return CarbonContainedList(
      label: null,
      children: [
        for (final s in rows)
          CarbonContainedListRow(
            title: s.label,
            leading: CarbonIcon(
              s.isLocal ? CarbonIcons.screen : CarbonIcons.serverDns,
              color: t.colors.iconSecondary,
            ),
            selected: s.id == visibleId,
            onPressed: () {
              selectNewSessionSource(ref.container, s);
              onSelected(s);
              Navigator.of(context).pop();
            },
          ),
      ],
    );
  }
}
