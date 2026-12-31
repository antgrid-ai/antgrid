import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../design/ab_carbon.dart';
import '../design/app_toast.dart';
import '../providers/agent_transport.dart'
    show selectedRegistrationIdProvider;
import '../providers/providers.dart';
import '../providers/sessions.dart';
import '../util/detached.dart';
import 'lead/lead_session_menu.dart';
import 'session_mode_control.dart';

/// Overflow trigger for everything about the session that has no inline home:
/// the git branch, the terminal/chat mode switch and the terminal clipboard
/// rows. The branch is here rather than beside the session title because the
/// bar already names the machine, and two place names plus their glyphs crowd
/// it. Mounted unconditionally on both breakpoints — the mode switch is always
/// present, so every session has a kebab.
class SessionOverflowButton extends StatelessWidget {
  const SessionOverflowButton({super.key, required this.compact});

  /// True for the phone header, which owns its own spacing.
  final bool compact;

  @override
  Widget build(BuildContext context) => AbCarbonScope(
    // The leading gap belongs to this button rather than to the bar: on
    // desktop it sits directly after WorkspaceMenuButton with no bar-level
    // spacer between them, and the button — not the bar — is the one that
    // knows it needs its own.
    child: Padding(
      padding: EdgeInsets.only(left: compact ? 0 : CarbonSpacing.spacing03),
      child: const _SessionOverflowMenu(),
    ),
  );
}

/// The kebab and its rows. The entries are built here, inside the consumer
/// that owns the trigger, so a provider change rebuilds them and an open menu
/// follows live state.
///
/// Rows that present UI do so from this widget's context, which sits under the
/// Carbon scope and outlives the menu: [CarbonMenuItem.onPressed] runs after
/// the menu has closed, and the menu is an overlay rather than a route, so no
/// row pops anything.
class _SessionOverflowMenu extends ConsumerWidget {
  const _SessionOverflowMenu();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final terminalState = ref.watch(terminalStateProvider).value;
    final branch = terminalState?.gitBranch;
    final entryId = ref.watch(selectedRegistrationIdProvider);
    final session = ref.watch(activeSessionProvider);
    final rows = <CarbonMenuEntry>[
      if (branch != null) _copyBranchEntry(context, branch),
      ?sessionModeMenuEntry(context, ref),
      if (entryId != null && session != null)
        ...leadSessionMenuEntries(
          context,
          ref,
          entryId: entryId,
          session: session,
        ),
      ..._terminalClipboardEntries(ref),
    ];
    return CarbonOverflowMenu(
      semanticLabel: 'Session options',
      entries: [
        if (branch != null)
          CarbonMenuGroup(
            label: branchStatusLabel(
              branch,
              behind: terminalState?.gitBehind ?? 0,
              ahead: terminalState?.gitAhead ?? 0,
            ),
            children: rows,
          )
        else
          ...rows,
      ],
    );
  }
}

/// The branch as the menu heading shows it, with how far it is behind and
/// ahead of its upstream. Behind before ahead, the order every SCM status line
/// uses.
String branchStatusLabel(
  String branch, {
  required int behind,
  required int ahead,
}) => [
  branch,
  if (behind > 0) '\u2193$behind',
  if (ahead > 0) '\u2191$ahead',
].join(' ');

/// Copies the branch the heading above it names. The toast presents from the
/// kebab's context, which outlives the closed menu.
CarbonMenuEntry _copyBranchEntry(BuildContext context, String branch) =>
    CarbonMenuItem(
      label: 'Copy branch name',
      icon: const CarbonIcon(CarbonIcons.copy),
      onPressed: () => detached('SessionOverflowMenu', 'copy branch name', () async {
        await Clipboard.setData(ClipboardData(text: branch));
        if (!context.mounted) return;
        showAppToast(
          context,
          'Copied "$branch"',
          kind: ToastKind.success,
          duration: const Duration(seconds: 2),
        );
      }),
    );

/// Attach file, Select text, Paste and Copy host clipboard for the agent
/// terminal. Absent when nothing is published, i.e. a session without a terminal
/// on screen.
List<CarbonMenuEntry> _terminalClipboardEntries(WidgetRef ref) {
  final actions = ref.watch(terminalClipboardActionsProvider);
  if (actions == null) return const [];
  final copyHost = actions.copyHostClipboard();
  final attach = actions.attach();
  return [
    if (attach != null)
      CarbonMenuItem(
        label: 'Attach file',
        icon: const CarbonIcon(CarbonIcons.attachment),
        onPressed: attach,
      ),
    CarbonMenuItem(
      label: 'Select text',
      icon: const CarbonIcon(CarbonIcons.stringText),
      onPressed: actions.selectText,
    ),
    CarbonMenuItem(
      label: 'Paste',
      icon: const CarbonIcon(CarbonIcons.paste),
      onPressed: actions.paste,
    ),
    if (copyHost != null)
      CarbonMenuItem(
        label: 'Copy host clipboard',
        icon: const CarbonIcon(CarbonIcons.copy),
        onPressed: copyHost,
      ),
  ];
}
