import 'dart:async';

import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/rendering.dart' show SelectedContent;
import 'package:flutter/widgets.dart';
import 'package:flutter/material.dart' show SelectionArea;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../design/ab_carbon.dart';
import '../models/command_models.dart';
import '../providers/agent_transport.dart';
import '../providers/providers.dart';
import '../providers/sessions.dart';
import '../services/command_service.dart';
import '../util/detached.dart';
import 'carbon_code_style.dart';
import 'carbon_selection_menu.dart';
import 'carbon_send_to_agent_button.dart';
import 'send_capture_to_agent.dart';
import 'send_to_agent_comment.dart';

/// Height of the collapsed command bar: the platform's minimum touch target plus
/// the strip's own vertical padding. Resolved from the platform density rather
/// than from [CarbonTheme] because it is read outside the Carbon scope.
double _collapsedHeight(BuildContext context) =>
    CarbonThemeData.forBrightness(
      Brightness.light,
      density: AbCarbonScope.platformDensity,
      touchTarget: AbCarbonScope.touchTarget,
    ).minTarget +
    CarbonSpacing.spacing02 * 2;

/// What "Send to Agent" hands over. A trimmed run says so up front: the dropped
/// head is often where a failing build printed its first error, and an agent
/// given a mid-run start would read it as the whole run.
@visibleForTesting
String commandOutputForAgent(CommandOutput output) =>
    output.trimmed ? '[earlier output trimmed]\n${output.text}' : output.text;

/// The running/last project command, pinned to the bottom of the terminal
/// Stack.
///
/// Opaque and full-width, so it paints over whatever else sits on that edge;
/// the mount in `AgentPanel` decides the stacking order.
class CommandOutputOverlay extends ConsumerStatefulWidget {
  const CommandOutputOverlay({super.key});

  @override
  ConsumerState<CommandOutputOverlay> createState() =>
      _CommandOutputOverlayState();
}

class _CommandOutputOverlayState extends ConsumerState<CommandOutputOverlay> {
  bool _expanded = true;
  Timer? _autoHideTimer;

  final ScrollController _scrollController = ScrollController();
  bool _scrollPending = false;

  /// What the output's [SelectionArea] holds right now. Kept as text because
  /// the floating send button must hand over the selection, never the whole
  /// run; [_hasOutputSelection] is the only part that needs a rebuild.
  String _selectedText = '';
  bool _hasOutputSelection = false;

  /// Anchor the follow-up comment popover under the control that opened it
  /// instead of the window's centre — see [showSendToAgentComment]'s
  /// `anchorLink`. One per control: the header's action is not where the
  /// floating button sits, and a link nothing leads is no anchor at all.
  final LayerLink _sendToAgentLink = LayerLink();
  final LayerLink _headerSendLink = LayerLink();

  /// The project and checkout [_lastState] came from. [commandStateProvider]
  /// follows focus, so states from different checkouts must not be compared.
  (String?, String)? _stateSource;
  CommandState? _lastState;

  /// The focused project's [CommandService], or null while its session is
  /// (re-)resolving. Every use below fires from a timer or a tap, where the
  /// throwing façade would land outside any `build()` as an unhandled error.
  CommandService? get _commandService =>
      focusedCheckoutServiceOrNull(ref.container, (s) => s.commandService);

  @override
  void dispose() {
    _autoHideTimer?.cancel();
    _scrollController.dispose();
    super.dispose();
  }

  void _onCommandStateChanged(AsyncValue<CommandState> value) {
    // The re-subscribe after a focus switch passes through loading with the
    // previous checkout's state still attached; it says nothing new.
    if (value.isLoading) return;
    final next = value.value ?? const CommandState();
    final source = (
      ref.read(selectedRegistrationIdProvider),
      ref.read(focusedCheckoutIdProvider),
    );
    final prev = source == _stateSource ? _lastState : null;
    _stateSource = source;
    _lastState = next;

    final prevExec = prev?.current;
    final current = next.current;

    if (current == null) {
      _autoHideTimer?.cancel();
      return;
    }

    if (prevExec == null || prevExec.output != current.output) {
      _autoHideTimer?.cancel();
      _forgetSelection();
      setState(() => _expanded = true);
    }

    if (current.status == CommandStatus.success &&
        prevExec?.status == CommandStatus.running) {
      _autoHideTimer?.cancel();
      setState(() => _expanded = false);
      // The checkout that finished, not whichever is focused in three seconds.
      final owner = _commandService;
      _autoHideTimer = Timer(const Duration(seconds: 3), () {
        if (mounted) owner?.dismiss();
      });
    }

    if (current.status == CommandStatus.failed &&
        prevExec?.status == CommandStatus.running) {
      _autoHideTimer?.cancel();
      setState(() => _expanded = true);
    }
  }

  /// A [SelectableRegion] that unmounts with text selected never reports the
  /// selection cleared, so wherever the pane goes away (collapsed, dismissed,
  /// replaced by a new run) the remembered text must go with it, or the
  /// floating button would offer a selection that is no longer on screen.
  void _forgetSelection() {
    _selectedText = '';
    _hasOutputSelection = false;
  }

  void _toggleExpanded() {
    _autoHideTimer?.cancel();
    setState(() => _expanded = !_expanded);
  }

  void _dismiss() {
    _autoHideTimer?.cancel();
    _commandService?.dismiss();
  }

  void _rerun() {
    final current = ref.read(commandStateProvider).value?.current;
    if (current == null) return;
    _autoHideTimer?.cancel();
    _commandService?.runCommand(current.commandName);
  }

  /// Routed through [sendCaptureToAgent] — see the same doc on
  /// `TerminalViewWrapper._onSendToAgent` for why this no longer resolves a
  /// terminal service and sends by hand.
  Future<void> _sendTextToAgent(String text, LayerLink link) async {
    final current = ref.read(commandStateProvider).value?.current;
    if (current == null) return;

    final sourceLabel = '[from command: ${current.commandName}]';
    final message = await showSendToAgentComment(
      context: context,
      selectedText: text,
      sourceLabel: sourceLabel,
      anchorLink: link,
      // This panel is docked at the bottom of its pane.
      above: true,
    );

    if (message == null || !mounted) return;
    await sendCaptureToAgent(
      context: context,
      container: ref.container,
      text: message,
    );
  }

  void _sendFullOutputToAgent() {
    final current = ref.read(commandStateProvider).value?.current;
    if (current == null) return;
    final output = current.output;
    if (output.isEmpty) return;
    final outputText = commandOutputForAgent(output);
    detached(
      'CommandOutputOverlay',
      'send to agent failed',
      () => _sendTextToAgent(outputText, _headerSendLink),
    );
  }

  void _sendSelectionToAgent() {
    final text = _selectedText;
    if (text.trim().isEmpty) return;
    detached(
      'CommandOutputOverlay',
      'send selection to agent failed',
      () => _sendTextToAgent(text, _sendToAgentLink),
    );
  }

  void _onSelectionChanged(SelectedContent? value) {
    final text = value?.plainText ?? '';
    _selectedText = text;
    final hasSelection = text.isNotEmpty;
    if (hasSelection != _hasOutputSelection) {
      setState(() => _hasOutputSelection = hasSelection);
    }
  }

  void _scheduleScroll() {
    if (_scrollPending) return;
    _scrollPending = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _scrollPending = false;
      if (_scrollController.hasClients) {
        _scrollController.jumpTo(_scrollController.position.maxScrollExtent);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(commandStateProvider, (_, next) => _onCommandStateChanged(next));

    final current = ref.watch(commandStateProvider).value?.current;
    if (current == null || !_expanded) _forgetSelection();
    if (current == null) return const SizedBox.shrink();

    final agentTab = ref.watch(agentTerminalProvider);
    // Read here, outside the scope, because the platform density is resolved
    // before the Carbon scope below exists.
    final collapsedHeight = _collapsedHeight(context);

    return Positioned(
      left: 0,
      right: 0,
      bottom: 0,
      // The scope sits here, between the Positioned and the panel, and never
      // around the terminal this floats over: that carries its own.
      child: AbCarbonScope(
        child: Builder(
          builder: (context) {
            final theme = CarbonTheme.of(context);
            return Listener(
              // Opaque over the panel's whole box: mouse reporting is always
              // on in an agent session, so a pointer this lets through is a
              // click delivered into the agent's own TUI.
              behavior: HitTestBehavior.opaque,
              child: AnimatedContainer(
                key: const ValueKey<String>('command-output-panel'),
                duration: CarbonMotion.resolve(
                  context,
                  CarbonMotion.moderate02,
                ),
                curve: CarbonMotion.standard,
                height: _expanded ? 280 : collapsedHeight,
                decoration: BoxDecoration(
                  color: theme.layer(1),
                  border: Border(
                    top: BorderSide(
                      color: theme.borderSubtle(1),
                      width: CarbonBorders.hairline,
                    ),
                  ),
                ),
                child: Column(
                  children: [
                    GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      // The title button carries this action for assistive
                      // technology; the bare bar is a pointer shortcut.
                      excludeFromSemantics: true,
                      onTap: _toggleExpanded,
                      child: SizedBox(
                        // The hairline above takes its pixel out of the
                        // collapsed height.
                        height: collapsedHeight - CarbonBorders.hairline,
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: CarbonSpacing.spacing05,
                          ),
                          child: _header(context, current, agentTab != null),
                        ),
                      ),
                    ),
                    if (_expanded)
                      Expanded(child: _outputPane(context, current, agentTab)),
                  ],
                ),
              ),
            );
          },
        ),
      ),
    );
  }

  Widget _header(
    BuildContext context,
    CommandExecution current,
    bool hasAgentTerminal,
  ) {
    final theme = CarbonTheme.of(context);
    final colors = theme.colors;
    final prefix = switch (current.status) {
      CommandStatus.running => 'Running',
      CommandStatus.success => 'Success',
      CommandStatus.failed => 'Failed',
      CommandStatus.idle => '',
    };
    final glyph = switch (current.status) {
      CommandStatus.running => CarbonSpinner(size: theme.iconSize),
      CommandStatus.success => CarbonIcon(
        CarbonIcons.checkmarkFilled,
        color: colors.supportSuccess,
      ),
      CommandStatus.failed => CarbonIcon(
        CarbonIcons.errorFilled,
        color: colors.supportError,
      ),
      CommandStatus.idle => CarbonIcon(
        CarbonIcons.circleDash,
        color: colors.iconSecondary,
      ),
    };
    final done =
        current.status == CommandStatus.success ||
        current.status == CommandStatus.failed;
    // Labelled on compact, icon-only on touch: three labelled buttons would
    // crowd a phone's header out of its title.
    final labelled = !theme.isTouch;

    final title = Row(
      children: [
        glyph,
        const SizedBox(width: CarbonSpacing.spacing03),
        Expanded(
          child: Row(
            children: [
              Flexible(
                child: Semantics(
                  liveRegion: true,
                  child: Text(
                    '$prefix: ${current.commandName}',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.typography.body.copyWith(
                      color: colors.textPrimary,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ),
              if (current.exitCode != null) ...[
                const SizedBox(width: CarbonSpacing.spacing03),
                CarbonTag(
                  label: 'exit ${current.exitCode}',
                  size: CarbonTagSize.small,
                ),
              ],
            ],
          ),
        ),
        const SizedBox(width: CarbonSpacing.spacing03),
        CarbonIcon(
          _expanded ? CarbonIcons.chevronDown : CarbonIcons.chevronUp,
          color: colors.iconSecondary,
        ),
      ],
    );

    return Row(
      children: [
        Expanded(
          child: CarbonInteraction(
            key: const ValueKey<String>('command-output-toggle'),
            expanded: _expanded,
            hint: _expanded ? 'Collapse output' : 'Expand output',
            onPressed: _toggleExpanded,
            builder: (context, state, child) =>
                CarbonFocusRing(visible: state.focusVisible, child: child!),
            child: SizedBox(height: theme.minTarget, child: title),
          ),
        ),
        const SizedBox(width: CarbonSpacing.spacing03),
        if (current.status == CommandStatus.failed && hasAgentTerminal)
          CompositedTransformTarget(
            link: _headerSendLink,
            child: _action(
              labelled,
              'Send to agent',
              CarbonIcons.send,
              CarbonButtonKind.primary,
              _sendFullOutputToAgent,
              const ValueKey<String>('command-output-send'),
            ),
          ),
        if (done)
          _action(
            labelled,
            'Re-run',
            CarbonIcons.restart,
            CarbonButtonKind.ghost,
            _rerun,
            const ValueKey<String>('command-output-rerun'),
          ),
        CarbonTooltip(
          message: 'Close',
          alignment: CarbonTooltipAlignment.end,
          child: CarbonButton.iconOnly(
            key: const ValueKey<String>('command-output-close'),
            icon: const CarbonIcon(CarbonIcons.close),
            semanticLabel: 'Close',
            size: CarbonButtonSize.small,
            onPressed: _dismiss,
          ),
        ),
      ],
    );
  }

  Widget _action(
    bool labelled,
    String label,
    CarbonIcons icon,
    CarbonButtonKind kind,
    VoidCallback onPressed,
    Key key,
  ) => labelled
      ? CarbonButton(
          key: key,
          label: label,
          kind: kind,
          size: CarbonButtonSize.small,
          icon: CarbonIcon(icon),
          maxLines: 1,
          onPressed: onPressed,
        )
      : CarbonTooltip(
          message: label,
          alignment: CarbonTooltipAlignment.end,
          child: CarbonButton.iconOnly(
            key: key,
            icon: CarbonIcon(icon),
            semanticLabel: label,
            kind: kind,
            size: CarbonButtonSize.small,
            onPressed: onPressed,
          ),
        );

  Widget _outputPane(
    BuildContext context,
    CommandExecution current,
    Object? agentTab,
  ) {
    final theme = CarbonTheme.of(context);
    return Container(
      width: double.infinity,
      decoration: BoxDecoration(
        color: theme.colors.background,
        border: Border(
          top: BorderSide(
            color: theme.borderSubtle(1),
            width: CarbonBorders.hairline,
          ),
        ),
      ),
      child: ListenableBuilder(
        listenable: current.output,
        builder: (context, _) {
          _scheduleScroll();
          final output = current.output;
          final outputStyle = CarbonCodeStyle.of(context).text;
          final showSendButton = _hasOutputSelection && agentTab != null;
          return Stack(
            children: [
              SingleChildScrollView(
                controller: _scrollController,
                padding: const EdgeInsets.all(CarbonSpacing.spacing04),
                child: SelectionArea(
                  contextMenuBuilder: (_, state) =>
                      CarbonSelectionMenu.region(host: context, state: state),
                  onSelectionChanged: _onSelectionChanged,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      // Output past the cap is gone, and a view that starts
                      // mid-run without saying so reads as the whole run.
                      if (output.trimmed)
                        SelectionContainer.disabled(
                          key: const ValueKey<String>('trimmed'),
                          child: Padding(
                            padding: const EdgeInsets.only(
                              bottom: CarbonSpacing.spacing02,
                            ),
                            child: Text(
                              'Earlier output trimmed',
                              style: theme.typography.helper.copyWith(
                                color: theme.colors.textHelper,
                              ),
                            ),
                          ),
                        ),
                      _OutputBlocks(
                        key: const ValueKey<String>('blocks'),
                        output: output,
                        style: outputStyle,
                      ),
                    ],
                  ),
                ),
              ),
              if (showSendButton)
                CarbonSendToAgentButton(
                  link: _sendToAgentLink,
                  onPressed: _sendSelectionToAgent,
                ),
            ],
          );
        },
      ),
    );
  }
}

class _OutputBlocks extends StatefulWidget {
  const _OutputBlocks({super.key, required this.output, required this.style});

  final CommandOutput output;
  final TextStyle style;

  @override
  State<_OutputBlocks> createState() => _OutputBlocksState();
}

class _OutputBlocksState extends State<_OutputBlocks> {
  final _BlockLineJoiner _joiner = _BlockLineJoiner();
  final List<Widget> _blockWidgets = [];
  int _blockWidgetsFirstSeq = 0;

  @override
  void didUpdateWidget(covariant _OutputBlocks oldWidget) {
    super.didUpdateWidget(oldWidget);
    // A new run's blocks reuse the same absolute numbers, so a stale cache
    // would show the previous run.
    if (oldWidget.output != widget.output || oldWidget.style != widget.style) {
      _blockWidgets.clear();
    }
  }

  @override
  void dispose() {
    // SelectionContainer never disposes the delegate it is handed.
    _joiner.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final output = widget.output;
    final blocks = output.blocks;
    final first = output.firstBlockSeq;
    // Sealed blocks never change, so each block's Text is built once and
    // handed back as the identical instance. The element tree skips an
    // identical widget outright, which keeps a flush's rebuild to the tail
    // however many blocks are kept.
    final stale = (first - _blockWidgetsFirstSeq).clamp(
      0,
      _blockWidgets.length,
    );
    _blockWidgets.removeRange(0, stale);
    _blockWidgetsFirstSeq = first;
    for (var i = _blockWidgets.length; i < blocks.length; i++) {
      // Keyed by absolute number, so dropping the oldest blocks leaves every
      // survivor's paragraph laid out. Matched by position, each survivor
      // would be handed its neighbour's text.
      _blockWidgets.add(
        Text(blocks[i], key: ValueKey<int>(first + i), style: widget.style),
      );
    }
    return SelectionContainer(
      delegate: _joiner,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          ..._blockWidgets,
          Text(
            output.isEmpty ? ' ' : output.tail,
            key: const ValueKey<String>('tail'),
            style: widget.style,
          ),
        ],
      ),
    );
  }
}

/// Flutter concatenates sibling paragraphs' selections with nothing between
/// them (`MultiSelectableSelectionContainerDelegate.getSelectedContent`), so
/// without this a copy spanning two blocks would run two lines together. Every
/// block boundary used up exactly one line break. A boundary that used up
/// '\r\n' copies as '\n', because the delegate knows a boundary is there, not
/// which terminator it was.
class _BlockLineJoiner extends StaticSelectionContainerDelegate {
  @override
  SelectedContent? getSelectedContent() {
    final parts = <String>[
      for (final selectable in selectables)
        if (selectable.getSelectedContent() case final SelectedContent content)
          content.plainText,
    ];
    if (parts.isEmpty) return null;
    return SelectedContent(plainText: parts.join('\n'));
  }
}
