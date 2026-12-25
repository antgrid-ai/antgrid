import 'dart:math' as math;

import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../design/ab_carbon.dart';
import '../design/ansi_palette.dart';
import '../models/agent_work_status.dart';
import '../models/terminal_models.dart';
import '../providers/ad_hoc_terminals.dart';
import '../providers/providers.dart';
import '../providers/session_workspace_state.dart';
import '../providers/terminal_compose_drafts.dart';
import '../services/terminal_service.dart';
import '../util/detached.dart';
import 'carbon_confirm.dart';
import 'carbon_empty_state.dart';
import 'carbon_status_dot.dart';
import 'terminal_attachment_uploader.dart';
import 'terminal_view_wrapper.dart';

/// The Terminals tab: the session's own shells, one at a time.
///
/// A tab strip of terminals across the top, and the active one filling the
/// panel below a toolbar naming the folder it runs in.
///
/// The strip, the toolbar and the empty states are Carbon, each in its own
/// scope. [TerminalViewWrapper], shared with the agent panel, carries its own
/// scope, so the pane is Carbon-themed without one here enclosing it.
class TerminalListView extends ConsumerStatefulWidget {
  const TerminalListView({super.key});

  @override
  ConsumerState<TerminalListView> createState() => _TerminalListViewState();
}

class _TerminalListViewState extends ConsumerState<TerminalListView> {
  static const int _maxAdHocTerminals = 10;

  // Not a focus target. It only lets this view find the open terminal's own
  // focus node among its descendants.
  final FocusNode _terminalHost = FocusNode(
    debugLabel: 'TerminalPane',
    canRequestFocus: false,
    skipTraversal: true,
  );

  SessionUiKey? get _uiKey => ref.read(activeSessionUiKeyProvider);

  @override
  void dispose() {
    _terminalHost.dispose();
    super.dispose();
  }

  /// A Carbon tab or button keeps focus once pressed, and the terminal only
  /// autofocuses when nothing holds it, so without this typing after a press
  /// would go to the control. After the frame so a terminal mounted by the same
  /// press already exists.
  void _focusTerminal() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final live = _terminalHost.descendants
          .where((n) => n.debugLabel == 'TerminalLiveView')
          .firstOrNull;
      if (live != null && live.canRequestFocus && !live.hasFocus) {
        live.requestFocus();
      }
    });
    WidgetsBinding.instance.scheduleFrame();
  }

  void _setSelectedTerminal(String? id) {
    final key = _uiKey;
    if (key == null) return;
    ref
        .read(sessionWorkspaceStateProvider(key).notifier)
        .update(
          (s) => s.copyWith(
            selectedTerminalId: id,
            clearSelectedTerminalId: id == null,
          ),
        );
  }

  String _nextAdHocTerminalId(Set<String> existingIds) {
    for (var i = 1; i <= _maxAdHocTerminals; i++) {
      final id = 'terminal-$i';
      if (!existingIds.contains(id)) return id;
    }
    return 'terminal-${DateTime.now().millisecondsSinceEpoch}';
  }

  void _createTerminal(TerminalService service, List<TerminalTab> tabs) {
    if (tabs.length >= _maxAdHocTerminals) return;
    final id = _nextAdHocTerminalId(tabs.map((t) => t.terminalId).toSet());
    service.createAdHocTerminal(id, name: 'Terminal ${id.split('-').last}');
    _setSelectedTerminal(id);
    _focusTerminal();
  }

  void _select(TerminalService service, String id) {
    // Focusing the terminal clears its unread mark.
    service.setActiveTerminal(id);
    _setSelectedTerminal(id);
  }

  /// Kills [id] and lands on its left neighbour, so closing a tab never leaves
  /// the panel blank while others are still open.
  ///
  /// [shown] is about the tab on screen, which is not always a recorded pick —
  /// after a restart it is the service's focus — and killing it must move on
  /// just the same.
  void _kill(
    TerminalService service,
    List<TerminalTab> tabs,
    String id, {
    required bool shown,
  }) {
    final index = tabs.indexWhere((t) => t.terminalId == id);
    final rest = [
      for (final t in tabs)
        if (t.terminalId != id) t,
    ];
    if (rest.isEmpty) {
      _setSelectedTerminal(null);
    } else if (shown) {
      _select(service, rest[(index - 1).clamp(0, rest.length - 1)].terminalId);
    }
    service.deleteTerminal(id);
    // The board outlives every view of the terminal on purpose (a reconnect
    // rebuilds them), so only an explicit close can say a waiting image has
    // nowhere left to go.
    ref
        .read(terminalAttachBoardProvider)
        .close(
          TerminalComposeDrafts.keyFor(
            projectId: service.projectId,
            checkoutId: service.checkoutId,
            terminalId: id,
          ),
        );
  }

  /// The pick, or without one recorded for this session (none made yet, or no
  /// session key to file one under) the service's own focus, which New and a
  /// tab tap both move, then the first tab.
  TerminalTab? _openTab(
    List<TerminalTab> tabs, {
    required String? picked,
    required String? focused,
  }) =>
      tabs.where((t) => t.terminalId == picked).firstOrNull ??
      tabs.where((t) => t.terminalId == focused).firstOrNull ??
      tabs.firstOrNull;

  /// Asks before killing a terminal that may have something running in it; one
  /// that has already exited has nothing to lose.
  Future<void> _requestKill(
    TerminalService service,
    TerminalTab tab,
  ) async {
    if (tab.sessionState != TerminalSessionState.exited) {
      final confirmed = await showCarbonConfirm(
        context,
        title: 'Kill terminal',
        body: 'This stops ${tab.name} and anything running in it.',
        confirmLabel: 'Kill',
        danger: true,
      );
      if (!mounted) return;
      if (!confirmed) {
        _focusTerminal();
        return;
      }
    }
    // Read after the wait: tabs come and go, and focus moves, while the
    // question is on screen.
    final tabs = ref.read(adHocTerminalsProvider);
    final key = _uiKey;
    final open = _openTab(
      tabs,
      picked: key == null
          ? null
          : ref.read(sessionWorkspaceStateProvider(key)).selectedTerminalId,
      focused: service.currentState.activeTerminalId,
    );
    if (tabs.any((t) => t.terminalId == tab.terminalId)) {
      _kill(
        service,
        tabs,
        tab.terminalId,
        shown: tab.terminalId == open?.terminalId,
      );
    }
    _focusTerminal();
  }

  @override
  Widget build(BuildContext context) {
    final key = ref.watch(activeSessionUiKeyProvider);
    final selectedId = key == null
        ? null
        : ref.watch(sessionWorkspaceStateProvider(key)).selectedTerminalId;
    final service = serviceWhenReady(ref, terminalServiceProvider);
    if (service == null) {
      return const AbCarbonScope(
        child: _Surface(
          child: Center(
            child: CarbonInlineLoading(
              status: CarbonInlineLoadingStatus.active,
              description: 'Loading terminals…',
            ),
          ),
        ),
      );
    }
    final tabs = ref.watch(adHocTerminalsProvider);
    // Only these fields: TerminalState has no ==, so watching the whole value
    // repainted the pane on every emission.
    final (:attach, :activeTerminalId, :checkoutPath) = ref.watch(
      terminalStateProvider.select((s) {
        final state = s.value;
        return (
          attach: state?.attach ?? CheckoutAttachStatus.unknown,
          activeTerminalId: state?.activeTerminalId,
          checkoutPath: state?.checkoutPath,
        );
      }),
    );

    final picked = tabs.where((t) => t.terminalId == selectedId).firstOrNull;
    // Only once the tab list is the bridge's answer: a reconnect starts a fresh
    // service whose list is empty until agent:status, and forgetting the pick
    // then would land the user on another terminal when the tabs come back.
    if (selectedId != null &&
        picked == null &&
        key != null &&
        attach == CheckoutAttachStatus.ready) {
      // Deleted or gone from the bridge: forget it after this frame.
      WidgetsBinding.instance.addPostFrameCallback(
        (_) => ref
            .read(sessionWorkspaceStateProvider(key).notifier)
            .update((s) => s.copyWith(clearSelectedTerminalId: true)),
      );
    }
    final active = _openTab(
      tabs,
      picked: selectedId,
      focused: activeTerminalId,
    );

    final atLimit = tabs.length >= _maxAdHocTerminals;
    // The empty state carries its own New terminal button, so the strip's
    // would be a second control for one action. Attaching shows none, so the
    // strip keeps its button then.
    final emptyStateOffersNew =
        active == null && attach != CheckoutAttachStatus.attaching;

    // One scope covers the host fill and every Carbon piece, so the backdrop
    // is the same terminal ground the pane paints and shows no seam around
    // it. The slots keep fixed positions so the pane below is never
    // re-parented by the toolbar coming and going.
    return AbCarbonScope(
      child: TerminalColorsBuilder(
        builder: (_, colors) => ColoredBox(
          color: colors.background,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _TabStrip(
                ground: colors.background,
                tabs: tabs,
                activeId: active?.terminalId,
                onSelect: (id) {
                  _select(service, id);
                  _focusTerminal();
                },
                onKill: (id) => detached(
                  'TerminalListView',
                  'kill terminal',
                  () => _requestKill(
                    service,
                    tabs.firstWhere((t) => t.terminalId == id),
                  ),
                ),
                showNew: !emptyStateOffersNew,
                onNew: atLimit ? null : () => _createTerminal(service, tabs),
              ),
              active == null
                  ? const SizedBox.shrink()
                  : _ActiveToolbar(
                      ground: colors.background,
                      // Empty from an older bridge, which does not report it.
                      path: checkoutPath ?? '',
                      onClear: () {
                        service.clearTerminal(active.terminalId);
                        _focusTerminal();
                      },
                      onRestart: () {
                        service.restartTerminal(active.terminalId);
                        _focusTerminal();
                      },
                      onKill: () => detached(
                        'TerminalListView',
                        'kill terminal',
                        () => _requestKill(service, active),
                      ),
                    ),
              Expanded(
                child: active != null
                    ? Focus(
                        focusNode: _terminalHost,
                        child: TerminalViewWrapper(
                          // Switching tabs mounts the next terminal's own view
                          // rather than retargeting this one's state at it.
                          key: ValueKey(active.terminalId),
                          tab: active,
                          terminalService: service,
                        ),
                      )
                    : _Surface(
                        child: _buildEmptyOrAttaching(service, tabs, attach),
                      ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// The nothing-to-show surface, forked on whether the checkout has actually
  /// finished attaching: "No terminals" is a claim about the project, so it
  /// may only be made once the app knows there are none.
  Widget _buildEmptyOrAttaching(
    TerminalService service,
    List<TerminalTab> tabs,
    CheckoutAttachStatus attach,
  ) {
    switch (attach) {
      case CheckoutAttachStatus.attaching:
        return const Center(
          child: CarbonInlineLoading(
            status: CarbonInlineLoadingStatus.active,
            description: 'Attaching terminals…',
          ),
        );
      case CheckoutAttachStatus.failed:
        // Retry re-asks for the checkout's status, not one terminal's screen:
        // a checkout-wide failure means no `agent:status` ever arrived.
        return CarbonEmptyState(
          error: true,
          heading: "Couldn't load terminals",
          body: 'No answer from the agent yet.',
          // A button set, not a Row: two buttons do not fit a split view at
          // its narrowest, and the set stacks itself.
          action: CarbonButtonSet(
            children: [
              CarbonButton(
                label: 'New terminal',
                kind: CarbonButtonKind.ghost,
                icon: const CarbonIcon(CarbonIcons.add),
                onPressed: () => _createTerminal(service, tabs),
              ),
              CarbonButton(
                label: 'Retry',
                onPressed: () => detached(
                  'TerminalListView',
                  'retry checkout attach failed',
                  service.retryCheckoutAttach,
                ),
              ),
            ],
          ),
        );
      case CheckoutAttachStatus.unknown:
      case CheckoutAttachStatus.ready:
        return CarbonEmptyState(
          icon: CarbonIcons.terminal,
          heading: 'No terminals running',
          action: CarbonButton(
            label: 'New terminal',
            kind: CarbonButtonKind.primary,
            icon: const CarbonIcon(CarbonIcons.add),
            onPressed: () => _createTerminal(service, tabs),
          ),
        );
    }
  }
}

/// A Carbon piece's own backdrop.
class _Surface extends StatelessWidget {
  const _Surface({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) => DecoratedBox(
    decoration: BoxDecoration(color: CarbonTheme.of(context).colors.background),
    child: child,
  );
}

/// The terminals as contained, dismissible tabs. New stays pinned outside the
/// tabs' own scrolling, so opening a terminal never means scrolling to find
/// the button.
///
/// The band is a layer surface and the selected tab is filled with [ground],
/// so the open terminal, its toolbar and its tab read as one surface.
///
/// Activation is manual: every terminal a tab selects mounts its own keyed
/// view, so arrowing across the strip must not mount each one on the way.
class _TabStrip extends StatelessWidget {
  const _TabStrip({
    required this.ground,
    required this.tabs,
    required this.activeId,
    required this.onSelect,
    required this.onKill,
    required this.showNew,
    required this.onNew,
  });

  /// The terminal's own background, which follows the colour preset.
  final Color ground;
  final List<TerminalTab> tabs;
  final String? activeId;
  final ValueChanged<String> onSelect;
  final ValueChanged<String> onKill;
  final bool showNew;

  /// Null at the terminal cap.
  final VoidCallback? onNew;

  @override
  Widget build(BuildContext context) {
    // No tabs and the empty state offering New: a strip would be an empty
    // band above the pane. The slot stays so the pane is not re-parented.
    if (tabs.isEmpty && !showNew) return const SizedBox.shrink();
    final t = CarbonTheme.of(context);
    // The tabs' own height, held while attaching (no tabs yet, New shown) so
    // the strip does not resize when the first tab arrives.
    final minHeight = math.max(
      t.isTouch ? t.touchTarget : CarbonSizes.md,
      t.minTarget,
    );
    return CarbonLayerSurface(
      child: ConstrainedBox(
        constraints: BoxConstraints(minHeight: minHeight),
        child: Row(
          children: [
            Expanded(
              child: tabs.isEmpty
                  ? const SizedBox.shrink()
                  : CarbonTabs<String>(
                      variant: CarbonTabsVariant.contained,
                      joinedTo: ground,
                      activation: CarbonActivationMode.manual,
                      semanticLabel: 'Terminals',
                      value: activeId,
                      onChanged: onSelect,
                      // Re-pressing the open tab hands typing back to it.
                      onReselect: onSelect,
                      // Mice with no horizontal wheel can still reach every tab.
                      wheelScrollsSideways: true,
                      onClose: onKill,
                      closeLabelBuilder: (name) => 'Kill $name',
                      tabs: [
                        for (final tab in tabs)
                          CarbonOption<String>(
                            value: tab.terminalId,
                            label: tab.name,
                            semanticLabel: '${tab.name}, ${_stateLabel(tab)}',
                            leading: _TabDots(
                              tab: tab,
                              active: tab.terminalId == activeId,
                            ),
                          ),
                      ],
                    ),
            ),
            if (showNew)
              Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: CarbonSpacing.spacing03,
                ),
                child: _NewButton(onTap: onNew),
              ),
          ],
        ),
      ),
    );
  }
}

String _stateLabel(TerminalTab tab) => switch (tab.sessionState) {
  TerminalSessionState.running => 'running',
  TerminalSessionState.starting => 'starting',
  TerminalSessionState.exited =>
    tab.exitCode == null ? 'exited' : 'exited (${tab.exitCode})',
};

/// The run state as a dot, and a second one while the terminal has output
/// nobody has seen. The tab's spoken name carries the state, so the dots are
/// decoration.
class _TabDots extends StatelessWidget {
  const _TabDots({required this.tab, required this.active});

  final TerminalTab tab;
  final bool active;

  @override
  Widget build(BuildContext context) {
    final c = CarbonTheme.of(context).colors;
    final color = switch (tab.sessionState) {
      TerminalSessionState.running => c.supportSuccess,
      TerminalSessionState.exited => c.supportError,
      TerminalSessionState.starting => c.iconSecondary,
    };
    return Row(
      mainAxisSize: MainAxisSize.min,
      spacing: CarbonSpacing.spacing02,
      children: [
        CarbonStatusDot(color: color),
        if (tab.unread && !active)
          const CarbonWorkStatusDot(status: AgentWorkStatus.unread),
      ],
    );
  }
}

class _NewButton extends StatelessWidget {
  const _NewButton({required this.onTap});

  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final enabled = onTap != null;
    // Focusable while disabled so the reason is reachable from the keyboard.
    return CarbonTooltip(
      message: enabled ? 'New terminal' : 'Max terminals reached',
      child: CarbonButton(
        label: 'New',
        semanticLabel: 'New terminal',
        kind: CarbonButtonKind.ghost,
        size: CarbonButtonSize.small,
        icon: const CarbonIcon(CarbonIcons.add),
        onPressed: onTap,
        focusableWhenDisabled: true,
      ),
    );
  }
}

class _ActiveToolbar extends StatelessWidget {
  const _ActiveToolbar({
    required this.ground,
    required this.path,
    required this.onClear,
    required this.onRestart,
    required this.onKill,
  });

  final Color ground;
  final String path;
  final VoidCallback onClear;
  final VoidCallback onRestart;
  final VoidCallback onKill;

  @override
  Widget build(BuildContext context) {
    final t = CarbonTheme.of(context);
    return ColoredBox(
      color: ground,
      child: LayoutBuilder(
        builder: (context, constraints) {
          // Three labelled buttons beside a path stop fitting in a narrow pane.
          final folded = constraints.maxWidth < CarbonSpacing.spacing09 * 8;
          return Row(
            children: [
              Expanded(
                child: Padding(
                  padding: const EdgeInsetsDirectional.only(
                    start: CarbonSpacing.spacing05,
                    end: CarbonSpacing.spacing03,
                  ),
                  child: Text(
                    path,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: t.typography.code.copyWith(
                      color: t.colors.textSecondary,
                    ),
                  ),
                ),
              ),
              if (folded)
                CarbonOverflowMenu(
                  horizontal: true,
                  semanticLabel: 'Terminal actions',
                  entries: [
                    CarbonMenuItem(label: 'Clear', onPressed: onClear),
                    CarbonMenuItem(label: 'Restart', onPressed: onRestart),
                    CarbonMenuItem(
                      label: 'Kill',
                      kind: CarbonMenuItemKind.danger,
                      onPressed: onKill,
                    ),
                  ],
                )
              else ...[
                CarbonButton(
                  label: 'Clear',
                  kind: CarbonButtonKind.ghost,
                  size: CarbonButtonSize.small,
                  onPressed: onClear,
                ),
                CarbonButton(
                  label: 'Restart',
                  kind: CarbonButtonKind.ghost,
                  size: CarbonButtonSize.small,
                  onPressed: onRestart,
                ),
                CarbonButton(
                  label: 'Kill',
                  kind: CarbonButtonKind.dangerGhost,
                  size: CarbonButtonSize.small,
                  onPressed: onKill,
                ),
              ],
            ],
          );
        },
      ),
    );
  }
}
