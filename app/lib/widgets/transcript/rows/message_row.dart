import 'dart:async';

import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../models/agent_event.dart';
import '../../../providers/now_ticker.dart';
import '../../../util/detached.dart';
import '../../../util/relative_time.dart';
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

class MessageRow extends StatefulWidget {
  final MessageRowData data;
  final int rowIndex;
  final VoidCallback? onRevert;
  const MessageRow({
    super.key,
    required this.data,
    required this.rowIndex,
    this.onRevert,
  });

  @override
  State<MessageRow> createState() => _MessageRowState();
}

class _MessageRowState extends State<MessageRow> {
  bool _expanded = false;
  TranscriptMarkdown? _markdown;

  // Handed back as the identical instance while the text is unchanged.
  // MarkdownBlock re-parses the whole message and highlights every fence line
  // in its own build, and this row is rebuilt on every session-state emission
  // while another message streams; the identical instance lets
  // Element.updateChild skip it. A theme switch still restyles it, because
  // TranscriptMarkdown reads the Carbon theme through its own context
  // dependency. TranscriptMarkdown.data is the widget's only argument; one
  // added to it belongs in this comparison.
  TranscriptMarkdown _markdownFor(String text) {
    final cached = _markdown;
    if (cached != null && cached.data == text) return cached;
    return _markdown = TranscriptMarkdown(data: text);
  }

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
      final copy = canCopy
          ? _CopyReplyButton(
              size: touch
                  ? CarbonButtonSize.small
                  : CarbonButtonSize.extraSmall,
              onCopy: () => selection.copySource(assistantSource(text)),
            )
          : null;
      final markdown = SelectableBlock(
        order: widget.rowIndex * 1000,
        sourceBuilder: () => assistantSource(text),
        child: _markdownFor(text),
      );
      if (touch) {
        return Padding(
          padding: inset,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              markdown,
              if (copy != null) SelectionContainer.disabled(child: copy),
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
                visible: show,
                child: _MessageMetaRow(
                  when: widget.data.timestamp,
                  usage: widget.data.usage,
                  actions: [?copy],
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
                                  child: CarbonButton(
                                    label: _expanded
                                        ? 'Show less'
                                        : 'Show more',
                                    kind: CarbonButtonKind.ghost,
                                    neutral: true,
                                    flushStart: true,
                                    size: CarbonButtonSize.small,
                                    icon: CarbonIcon(
                                      _expanded
                                          ? CarbonIcons.chevronUp
                                          : CarbonIcons.chevronDown,
                                    ),
                                    expanded: _expanded,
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

/// Copies the whole reply and confirms with a checkmark for a moment, since the
/// clipboard write is otherwise invisible.
class _CopyReplyButton extends StatefulWidget {
  const _CopyReplyButton({required this.size, required this.onCopy});

  final CarbonButtonSize size;
  final Future<void> Function() onCopy;

  @override
  State<_CopyReplyButton> createState() => _CopyReplyButtonState();
}

class _CopyReplyButtonState extends State<_CopyReplyButton> {
  Timer? _revert;
  bool _copied = false;

  @override
  void dispose() {
    _revert?.cancel();
    super.dispose();
  }

  void _copy() => detached('AgentTranscript', 'copy reply failed', () async {
    await widget.onCopy();
    if (!mounted) return;
    setState(() => _copied = true);
    _revert?.cancel();
    _revert = Timer(_kCopiedFor, () {
      if (mounted) setState(() => _copied = false);
    });
  });

  @override
  Widget build(BuildContext context) => CarbonButton.iconOnly(
    icon: CarbonIcon(_copied ? CarbonIcons.checkmark : CarbonIcons.copy),
    semanticLabel: 'Copy reply',
    size: widget.size,
    onPressed: _copy,
  );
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
