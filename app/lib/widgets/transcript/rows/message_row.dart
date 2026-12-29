import 'dart:async';

import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../models/agent_event.dart';
import '../../../providers/now_ticker.dart';
import '../../../util/detached.dart';
import '../../../util/relative_time.dart';
import '../../carbon_disclosure_button.dart';
import '../markdown_body.dart';
import '../selection/block_source.dart';
import '../selection/transcript_selection_scope.dart';
import '../transcript_carbon_kit.dart';
import '../transcript_rows.dart';
import 'usage_footer_row.dart';

const _kUserCollapseLines = 8;
// A long single wrapped line has no newlines to count, so also collapse past a
// rough character budget (~8 lines of wrapped prose) — otherwise a pasted URL
// or minified blob overflows the line cap uncollapsed.
const _kUserCollapseChars = 400;

// A prompt reads as the user's turn by hugging the end edge; capped so it never
// spans the column like a reply.
const _kUserBlockWidthFactor = 0.8;

const _kCopiedFor = Duration(milliseconds: 1500);

const kCopyReplyLabel = 'Copy reply';
const _kReplyMenuLabel = 'Reply options';
const _kCopiedAnnouncement = 'Copied';

/// Builds the entries a reply's menu shows after Copy.
typedef ReplyMenuEntries =
    List<CarbonMenuEntry> Function(BuildContext context, WidgetRef ref);

class MessageRow extends StatefulWidget {
  final MessageRowData data;

  /// Puts Copy in a menu with these entries; null, or no entries, leaves it a
  /// plain button.
  final ReplyMenuEntries? replyMenu;
  final int rowIndex;
  final VoidCallback? onRevert;
  const MessageRow({
    super.key,
    required this.data,
    required this.rowIndex,
    this.onRevert,
    this.replyMenu,
  });

  @override
  State<MessageRow> createState() => _MessageRowState();
}

class _MessageRowState extends State<MessageRow> {
  bool _expanded = false;

  // The open menu sits outside this row, so hover alone would hide its trigger.
  bool _menuOpen = false;

  void _setMenuOpen(bool open) {
    if (mounted && open != _menuOpen) setState(() => _menuOpen = open);
  }

  // A menu unmounted while open never reports that it closed.
  @override
  void didUpdateWidget(MessageRow oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.replyMenu == null) _menuOpen = false;
  }

  final _markdown = TranscriptMarkdownCache();

  // Copy source = what's on screen. When collapsed, the widget clips to
  // _kUserCollapseLines (unrendered tail is unselectable), so a cross-block
  // selection must not leak the hidden tail into Markdown/HTML output. Read at
  // copy time (via the lazy sourceBuilder) so expanding widens the copy too.
  // Approximate: line/char preview vs the renderer's wrapped-line clip.
  String _visibleText(String text, bool collapsible) {
    if (!collapsible || _expanded) return text;
    final preview = text.split('\n').take(_kUserCollapseLines).join('\n');
    if (preview.length <= _kUserCollapseChars) return preview;
    // Don't slice through a surrogate pair (an emoji straddling the budget) —
    // a lone surrogate corrupts the copied text.
    var end = _kUserCollapseChars;
    final unit = preview.codeUnitAt(end - 1);
    if (unit >= 0xD800 && unit <= 0xDBFF) end -= 1;
    return preview.substring(0, end);
  }

  @override
  Widget build(BuildContext context) {
    final theme = CarbonTheme.of(context);
    final touch = theme.isTouch;
    final text = widget.data.item.text ?? '';
    // The same inset a disclosure row pads its content with, so message text
    // and row titles share one left edge.
    const inset = EdgeInsets.symmetric(
      horizontal: CarbonSpacing.spacing03,
      vertical: CarbonSpacing.spacing02,
    );
    final selection = TranscriptSelectionScope.of(context);
    Widget revealed(Widget Function(bool revealed) content) => touch
        ? content(true)
        : TranscriptHoverReveal(builder: (_, revealed) => content(revealed));

    if (!widget.data.isUser) {
      final canCopy = widget.data.isReply && text.isNotEmpty;
      final actions = canCopy
          ? _ReplyActions(
              onCopy: () => selection.copySource(assistantSource(text)),
              menu: widget.replyMenu,
              menuOpen: _menuOpen,
              onMenuOpenChanged: _setMenuOpen,
            )
          : null;
      final markdown = SelectableBlock(
        order: widget.rowIndex * 1000,
        sourceBuilder: () => assistantSource(text),
        child: _markdown.of(text),
      );
      if (touch) {
        return Padding(
          padding: inset,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              markdown,
              if (actions != null) SelectionContainer.disabled(child: actions),
            ],
          ),
        );
      }
      return revealed(
        (show) => Padding(
          padding: inset,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              markdown,
              _RevealedMeta(
                visible: show || _menuOpen,
                child: _MessageMetaRow(
                  when: widget.data.timestamp,
                  usage: widget.data.usage,
                  actions: [?actions],
                ),
              ),
            ],
          ),
        ),
      );
    }

    final lines = '\n'.allMatches(text).length + 1;
    final collapsible =
        lines > _kUserCollapseLines || text.length > _kUserCollapseChars;
    final revert = widget.onRevert;
    return revealed(
      (show) => Padding(
        padding: inset,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            LayoutBuilder(
              builder: (context, constraints) => Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  if (revert != null) ...[
                    SelectionContainer.disabled(
                      child: CarbonButton.iconOnly(
                        icon: const CarbonIcon(CarbonIcons.undo),
                        semanticLabel: 'Revert conversation',
                        size: CarbonButtonSize.small,
                        onPressed: revert,
                      ),
                    ),
                    const SizedBox(width: CarbonSpacing.spacing03),
                  ],
                  Flexible(
                    child: ConstrainedBox(
                      constraints: BoxConstraints(
                        maxWidth: constraints.maxWidth * _kUserBlockWidthFactor,
                      ),
                      child: TranscriptBand(
                        padding: const EdgeInsets.symmetric(
                          horizontal: CarbonSpacing.spacing05,
                          vertical: CarbonSpacing.spacing04,
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            SelectableBlock(
                              order: widget.rowIndex * 1000,
                              sourceBuilder: () => plainTextSource(
                                _visibleText(text, collapsible),
                              ),
                              child: Text(
                                text,
                                // The default basis reports the full max width
                                // for wrapped text, so a short multi-line
                                // prompt would never hug its longest line.
                                textWidthBasis: TextWidthBasis.longestLine,
                                maxLines: collapsible && !_expanded
                                    ? _kUserCollapseLines
                                    : null,
                                overflow: collapsible && !_expanded
                                    ? TextOverflow.fade
                                    : TextOverflow.visible,
                                style: transcriptProseStyle(context),
                              ),
                            ),
                            if (collapsible)
                              // Chrome, not content: keep the toggle label out
                              // of any selection that spans this row (matches
                              // the tool-call Show-all links).
                              SelectionContainer.disabled(
                                child: Padding(
                                  padding: const EdgeInsets.only(
                                    top: CarbonSpacing.spacing02,
                                  ),
                                  child: CarbonDisclosureButton(
                                    label: _expanded
                                        ? 'Show less'
                                        : 'Show more',
                                    size: CarbonButtonSize.small,
                                    open: _expanded,
                                    onPressed: () =>
                                        setState(() => _expanded = !_expanded),
                                  ),
                                ),
                              ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
            if (!touch)
              _RevealedMeta(
                visible: show,
                child: _MessageMetaRow(
                  when: widget.data.timestamp,
                  alignEnd: true,
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// Keeps the meta line's space reserved while hidden so revealing it never
/// moves the list, and keeps its buttons focusable so Tab reaches them.
class _RevealedMeta extends StatelessWidget {
  const _RevealedMeta({required this.visible, required this.child});

  final bool visible;
  final Widget child;

  @override
  Widget build(BuildContext context) => Visibility(
    visible: visible,
    maintainState: true,
    maintainAnimation: true,
    maintainSize: true,
    maintainSemantics: true,
    maintainFocusability: true,
    child: child,
  );
}

/// Copies the whole reply and confirms with a checkmark and an announcement,
/// since the clipboard write is otherwise invisible. Copy leads the [menu] when
/// that has entries of its own.
class _ReplyActions extends StatefulWidget {
  const _ReplyActions({
    required this.onCopy,
    required this.menu,
    required this.menuOpen,
    required this.onMenuOpenChanged,
  });

  final Future<void> Function() onCopy;
  final ReplyMenuEntries? menu;
  final bool menuOpen;
  final ValueChanged<bool> onMenuOpenChanged;

  @override
  State<_ReplyActions> createState() => _ReplyActionsState();
}

class _ReplyActionsState extends State<_ReplyActions> {
  // Shared by the button and the menu's trigger, so focus stays put when a
  // correction empties the menu and one replaces the other.
  final _focusNode = FocusNode();
  Timer? _revert;
  bool _copied = false;

  @override
  void dispose() {
    _revert?.cancel();
    _focusNode.dispose();
    super.dispose();
  }

  void _copy() => detached('AgentTranscript', 'copy reply failed', () async {
    await widget.onCopy();
    if (!mounted) return;
    setState(() => _copied = true);
    unawaited(
      SemanticsService.sendAnnouncement(
        View.of(context),
        _kCopiedAnnouncement,
        Directionality.of(context),
      ),
    );
    _revert?.cancel();
    _revert = Timer(_kCopiedFor, () {
      if (mounted) setState(() => _copied = false);
    });
  });

  @override
  Widget build(BuildContext context) {
    final touch = CarbonTheme.of(context).isTouch;
    final size = touch ? CarbonButtonSize.small : CarbonButtonSize.extraSmall;
    final button = CarbonButton.iconOnly(
      icon: CarbonIcon(_copied ? CarbonIcons.checkmark : CarbonIcons.copy),
      semanticLabel: kCopyReplyLabel,
      size: size,
      focusNode: _focusNode,
      onPressed: _copy,
    );
    final menu = widget.menu;
    if (menu == null) return button;
    return Consumer(
      builder: (context, ref, _) {
        final entries = menu(context, ref);
        // An open menu stays until it closes, rather than vanishing under the
        // pointer.
        if (entries.isEmpty && !widget.menuOpen) return button;
        return CarbonOverflowMenu(
          semanticLabel: _kReplyMenuLabel,
          size: size,
          focusNode: _focusNode,
          // The touch trigger sits at the start edge of the reply.
          alignment: touch
              ? CarbonPopupAlignment.start
              : CarbonPopupAlignment.end,
          icon: _copied ? const CarbonIcon(CarbonIcons.checkmark) : null,
          onOpenChanged: widget.onMenuOpenChanged,
          entries: [
            CarbonMenuItem(label: kCopyReplyLabel, onPressed: _copy),
            if (entries.isNotEmpty) ...[const CarbonMenuDivider(), ...entries],
          ],
        );
      },
    );
  }
}

/// Relative-time/usage/action line under a message, refreshing relative time on
/// the minute via [nowMinuteProvider]. Renders nothing until metadata exists.
class _MessageMetaRow extends ConsumerWidget {
  final DateTime? when;
  final AgentTokenUsage? usage;
  final List<Widget> actions;
  final bool alignEnd;
  const _MessageMetaRow({
    required this.when,
    this.usage,
    this.actions = const [],
    this.alignEnd = false,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final ts = when;
    final hasUsage = usage != null && UsageFooterRow.hasContent(usage!);
    if (ts == null && !hasUsage && actions.isEmpty) {
      return const SizedBox.shrink();
    }
    final now = ref.watch(nowMinuteProvider).value ?? DateTime.now();
    // Chrome metadata: excluded from selection so a transcript copy that spans
    // this row never carries timestamps, token counts, or button labels.
    return SelectionContainer.disabled(
      child: Padding(
        padding: const EdgeInsets.only(top: CarbonSpacing.spacing02),
        child: Row(
          mainAxisAlignment: alignEnd
              ? MainAxisAlignment.end
              : MainAxisAlignment.start,
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            if (ts != null)
              CarbonTooltip(
                message: absoluteTime(ts),
                child: Text(
                  relativeTime(ts, now: now),
                  style: transcriptHelperStyle(context),
                ),
              )
            else
              const SizedBox.shrink(),
            if (hasUsage) ...[
              if (ts != null) const SizedBox(width: CarbonSpacing.spacing03),
              Expanded(child: UsageFooterRow(usage: usage!)),
            ],
            if (actions.isNotEmpty) ...[
              if (!hasUsage) const Spacer(),
              Row(mainAxisSize: MainAxisSize.min, children: actions),
            ],
          ],
        ),
      ),
    );
  }
}
