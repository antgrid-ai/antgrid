import 'dart:async';

import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../lead/lead_capability.dart';
import '../../lead/lead_strings.dart';
import '../../lead/lead_ui_api.dart';
import '../../lead/open_lead.dart' show openLeadChat;
import '../../models/lead_state.dart';
import '../../providers/agent_transport.dart'
    show selectedRegistrationIdProvider;
import '../../providers/sessions.dart';
import '../../services/lead_service.dart' show LeadActionKind;
import '../carbon_confirm.dart';

/// "Pause ▾" in the agent bar of the current Lead chat: pause or resume the
/// Lead, switch it to another tool, or stop all work. Renders nothing for any
/// other session.
class LeadPauseMenu extends ConsumerStatefulWidget {
  const LeadPauseMenu({super.key});

  @override
  ConsumerState<LeadPauseMenu> createState() => _LeadPauseMenuState();
}

class _LeadPauseMenuState extends ConsumerState<LeadPauseMenu> {
  bool _busy = false;

  /// Says what the choice stops and what keeps running before it is sent, so
  /// neither "Pause" nor "Stop all" is taken for the other.
  Future<void> _confirmThenRun(
    String kind, {
    required String title,
    required String body,
    required bool danger,
  }) async {
    if (_busy) return;
    final go = await showCarbonConfirm(
      context,
      title: title,
      body: body,
      confirmLabel: title,
      cancelLabel: kLeadCancel,
      danger: danger,
    );
    if (!go || !mounted) return;
    await _run(kind);
  }

  Future<void> _run(String kind) async {
    if (_busy) return;
    // Captured before the await so a reply after the bar is gone still toasts.
    final actions = LeadActions.of(context, ref);
    setState(() => _busy = true);
    try {
      await actions.send({'kind': kind});
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// One line on what changes; it names a loss only when there is one, the
  /// Lead's own open permission request, which dies with its run.
  Future<void> _confirmSwitch(String tool, String label) async {
    if (_busy) return;
    final state = ref.read(focusedLeadStateProvider);
    final losesRequest =
        state?.approvals.any(
          (a) =>
              a.kind == LeadApprovalKind.leadPrompt &&
              a.state == LeadApprovalState.open,
        ) ??
        false;
    final go = await showCarbonConfirm(
      context,
      title: leadSwitchTitle(label),
      body: losesRequest
          ? '${leadSwitchBody(label)} $kLeadSwitchLosesPermission'
          : leadSwitchBody(label),
      confirmLabel: leadSwitchConfirm(label),
      cancelLabel: kLeadSwitchCancel,
      danger: false,
    );
    if (!go || !mounted) return;
    final actions = LeadActions.of(context, ref);
    final container = ref.container;
    final entryId = ref.read(selectedRegistrationIdProvider);
    setState(() => _busy = true);
    try {
      final outcome = await actions.switchTool(tool);
      final next = outcome is LeadOk ? outcome.result['sessionId'] : null;
      // This chat just became a past one; the new Lead's chat takes its place.
      if (entryId != null && next is String) {
        await openLeadChat(
          mounted ? context : null,
          container,
          entryId: entryId,
          sessionId: next,
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final sessionId = ref.watch(activeSessionIdProvider);
    if (sessionId == null ||
        ref.watch(leadChatModeProvider(sessionId)) != LeadChatMode.current) {
      return const SizedBox.shrink();
    }
    final run = ref.watch(focusedLeadStateProvider)?.lead;
    if (run == null || run.status == LeadRunStatus.closed) {
      return const SizedBox.shrink();
    }
    final paused = run.status == LeadRunStatus.paused;
    final running = run.status == LeadRunStatus.running;
    final touch = CarbonTheme.of(context).isTouch;
    final agents = ref.watch(focusedMachineAgentsProvider);
    final others = [
      for (final d in leadCapableTools(agents))
        if (d.tool != run.tool) d,
    ];
    final cannot = leadIncapableTools(agents);
    final menu = CarbonMenuButton(
      label: kLeadPauseMenu,
      kind: CarbonButtonKind.ghost,
      neutral: true,
      enabled: !_busy,
      triggerSemanticLabel: touch ? kLeadPauseMenuPhoneLabel : null,
      entries: [
        // The bridge refuses to pause a Lead that is not running, so a stopped
        // or starting one offers neither.
        if (running || paused) ...[
          CarbonMenuItem(
            label: paused ? kLeadMenuResume : kLeadMenuPause,
            onPressed: () => unawaited(
              paused
                  ? _run(LeadActionKind.resumeLead)
                  : _confirmThenRun(
                      LeadActionKind.pauseLead,
                      title: kLeadMenuPause,
                      body: kLeadPauseLeadHelp,
                      danger: false,
                    ),
            ),
          ),
          const CarbonMenuDivider(),
        ],
        if (others.isNotEmpty || cannot.isNotEmpty) ...[
          CarbonMenuGroup(
            label: kLeadSwitchGroup,
            children: [
              for (final d in others)
                CarbonMenuItem(
                  label: leadSwitchItem(d.label),
                  onPressed: () => unawaited(_confirmSwitch(d.tool, d.label)),
                ),
              for (final d in cannot)
                CarbonMenuItem(
                  label: d.label,
                  disabledReason: d.leadUnavailable == 'not_yet'
                      ? kLeadUnavailableNotYet
                      : kLeadUnavailableNoReadOnly,
                ),
            ],
          ),
          const CarbonMenuDivider(),
        ],
        CarbonMenuItem(
          label: kLeadStopAll,
          kind: CarbonMenuItemKind.danger,
          onPressed: () => unawaited(
            _confirmThenRun(
              LeadActionKind.stopAll,
              title: kLeadStopAll,
              body: kLeadStopAllHelp,
              danger: true,
            ),
          ),
        ),
      ],
    );
    return touch
        ? menu
        : CarbonTooltip(message: kLeadPauseMenuTitle, child: menu);
  }
}
