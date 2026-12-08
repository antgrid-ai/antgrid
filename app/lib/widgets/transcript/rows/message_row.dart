import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../models/agent_event.dart';
import '../../../providers/now_ticker.dart';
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
    final text = widget.data.item.text ?? '';
    // The same inset a disclosure row pads its content with, so message text
    // and row titles share one left edge.
    const inset = EdgeInsets.symmetric(
      horizontal: CarbonSpacing.spacing03,
      vertical: CarbonSpacing.spacing02,
    );
    if (!widget.data.isUser) {
      return Padding(
        padding: inset,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SelectableBlock(
              order: widget.rowIndex * 1000,
              sourceBuilder: () => assistantSource(text),
              child: _markdownFor(text),
            ),
            _MessageMetaRow(
              when: widget.data.timestamp,
              usage: widget.data.usage,
            ),
          ],
        ),
      );
    }

    final lines = '\n'.allMatches(text).length + 1;
    final collapsible =
        lines > _kUserCollapseLines || text.length > _kUserCollapseChars;
    return Padding(
      padding: inset,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: double.infinity,
            child: TranscriptBand(
              rule: theme.colors.borderStrong01,
              padding: const EdgeInsets.symmetric(
                horizontal: CarbonSpacing.spacing05,
                vertical: CarbonSpacing.spacing04,
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SelectableBlock(
                    order: widget.rowIndex * 1000,
                    sourceBuilder: () =>
                        plainTextSource(_visibleText(text, collapsible)),
                    child: Text(
                      text,
                      maxLines: collapsible && !_expanded
                          ? _kUserCollapseLines
                          : null,
                      overflow: collapsible && !_expanded
                          ? TextOverflow.fade
                          : TextOverflow.visible,
                      style: transcriptTitleStyle(context),
                    ),
                  ),
                  if (collapsible)
                    // Chrome, not content: keep the toggle label out of any
                    // selection that spans this row (matches the tool-call
                    // Show-all links).
                    SelectionContainer.disabled(
                      child: Padding(
                        padding: const EdgeInsets.only(
                          top: CarbonSpacing.spacing02,
                        ),
                        child: CarbonLink(
                          label: _expanded ? 'Show less' : 'Show more',
                          size: CarbonLinkSize.small,
                          onPressed: () =>
                              setState(() => _expanded = !_expanded),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
          _MessageMetaRow(
            when: widget.data.timestamp,
            actions: [
              if (widget.onRevert != null)
                CarbonButton.iconOnly(
                  icon: const CarbonIcon(CarbonIcons.undo),
                  semanticLabel: 'Revert conversation',
                  size: CarbonButtonSize.small,
                  onPressed: widget.onRevert,
                ),
            ],
          ),
        ],
      ),
    );
  }
}

/// Relative-time/usage/action line under a message, refreshing relative time on
/// the minute via [nowMinuteProvider]. Renders nothing until metadata exists.
class _MessageMetaRow extends ConsumerWidget {
  final DateTime? when;
  final AgentTokenUsage? usage;
  final List<Widget> actions;
  const _MessageMetaRow({
    required this.when,
    this.usage,
    this.actions = const [],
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
