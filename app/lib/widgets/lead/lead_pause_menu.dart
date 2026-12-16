import 'dart:async';

import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../lead/lead_strings.dart';
import '../../lead/lead_ui_api.dart';
import '../../models/lead_state.dart';
import '../../providers/sessions.dart';
import '../../services/lead_service.dart' show LeadActionKind;
import '../carbon_confirm.dart';

/// "Pause ▾" in the agent bar of the current Lead chat: pause or resume the
/// Lead, or stop all work. Renders nothing for any other session.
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
