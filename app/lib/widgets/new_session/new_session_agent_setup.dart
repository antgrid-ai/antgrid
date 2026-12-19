import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../providers/agent_setup.dart';
import '../../providers/new_session_picker.dart';
import '../agent_setup.dart';
import 'environment_menu.dart';

class NewSessionAgentSetup extends ConsumerStatefulWidget {
  const NewSessionAgentSetup({super.key});

  @override
  ConsumerState<NewSessionAgentSetup> createState() =>
      _NewSessionAgentSetupState();
}

class _NewSessionAgentSetupState extends ConsumerState<NewSessionAgentSetup> {
  late final TextEditingController _command;
  bool _customExpanded = false;

  @override
  void initState() {
    super.initState();
    _command = TextEditingController(
      text: ref.read(newSessionCustomCmdProvider),
    );
  }

  @override
  void dispose() {
    _command.dispose();
    super.dispose();
  }

  void _confirmCommand() {
    final command = _command.text.trim();
    if (command.isEmpty) return;
    ref.read(newSessionCustomCmdProvider.notifier).set(command);
    ref.read(newSessionAgentTouchedProvider.notifier).set(true);
    ref.read(newSessionAgentProvider.notifier).set(const CustomAgent());
  }

  @override
  Widget build(BuildContext context) {
    final tools = ref.watch(newSessionDetectedToolsProvider);
    final machine = ref.watch(agentSetupMachineProvider);
    final source = ref.watch(visiblePickerSourceProvider);
    final noComputer =
        ref.watch(selectedTargetProjectProvider) == null &&
        source?.isLocal != true &&
        source?.machineUuid == null;
    final checking =
        tools.isLoading || (!tools.hasError && tools.value == null);
    final t = CarbonTheme.of(context);
    const gap = SizedBox(height: CarbonSpacing.spacing04);
    // The composer's own frame, so the canvas keeps one shape when the
    // composer takes this panel's place.
    return Container(
      key: const Key('new-session-agent-setup'),
      decoration: BoxDecoration(
        color: t.layer(1),
        border: Border.all(color: t.borderSubtle(1)),
      ),
      padding: const EdgeInsets.all(CarbonSpacing.spacing05),
      child: CarbonLayer(
        level: 2,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              noComputer
                  ? 'Connect a computer to start coding'
                  : tools.hasError
                  ? 'Couldn’t check coding agents'
                  : checking
                  ? 'Checking coding agents'
                  : 'Set up an agent to start coding',
              style: t.typography.heading.copyWith(
                color: t.colors.textPrimary,
              ),
            ),
            gap,
            const EnvironmentDropdown(),
            gap,
            if (noComputer)
              Text(
                'Install Antgrid on your computer, sign in with the same account, '
                'and turn on Remote. Then select it here.',
                style: t.typography.body.copyWith(
                  color: t.colors.textSecondary,
                ),
              )
            else ...[
              AgentSetupHelp(
                key: ValueKey(machine.uuid),
                tools: tools,
                showComputerChoice: false,
                compactButtons: false,
              ),
              const SizedBox(height: CarbonSpacing.spacing03),
              CarbonButton(
                label: _customExpanded
                    ? 'Cancel custom command'
                    : 'Advanced: use a custom command',
                kind: CarbonButtonKind.ghost,
                neutral: true,
                flushStart: true,
                size: CarbonButtonSize.small,
                icon: CarbonIcon(
                  _customExpanded
                      ? CarbonIcons.chevronUp
                      : CarbonIcons.chevronDown,
                ),
                expanded: _customExpanded,
                onPressed: () =>
                    setState(() => _customExpanded = !_customExpanded),
              ),
              if (_customExpanded) ...[
                gap,
                CarbonTextInput(
                  key: const Key('new-session-setup-command'),
                  controller: _command,
                  label: 'Custom agent command',
                  placeholder: 'Agent command or executable path',
                  helperText:
                      'Enter the command for an agent installed on ${machine.label}.',
                  autofocus: true,
                  autocorrect: false,
                  enableSuggestions: false,
                  onChanged: (_) => setState(() {}),
                  onSubmitted: (_) => _confirmCommand(),
                ),
                gap,
                // Secondary, not primary: the panel's primary is setup.
                CarbonButton(
                  label: 'Use this command',
                  kind: CarbonButtonKind.secondary,
                  onPressed: _command.text.trim().isEmpty
                      ? null
                      : _confirmCommand,
                ),
              ],
            ],
          ],
        ),
      ),
    );
  }
}
