import 'dart:async';
import 'dart:math' as math;

import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/rendering.dart';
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

// Room enough beside a footer for the time, a usage figure and the actions.
// They keep it from a long footer only as far as they fill it.
const _kMetaWidth = 180.0;

const _kCopiedFor = Duration(milliseconds: 1500);

const kCopyReplyLabel = 'Copy reply';
const _kReplyMenuLabel = 'Reply options';
const _kCopiedAnnouncement = 'Copied';

/// Builds the entries a reply's menu shows after Copy.
typedef ReplyMenuEntries =
    List<CarbonMenuEntry> Function(BuildContext context, WidgetRef ref);

/// What sits under a reply, always visible. [note] has the full width; [line]
/// shares its last line with the reply's actions, so it keeps that line centred
/// in the last [transcriptFooterLineHeight] of its height.
typedef MessageFooter = ({Widget? note, Widget line});

class MessageRow extends StatefulWidget {
  final MessageRowData data;

  /// Puts Copy in a menu with these entries; null, or no entries, leaves it a
  /// plain button.
  final ReplyMenuEntries? replyMenu;

  final MessageFooter? footer;

  /// Puts a touch reply's actions at the end edge though it has no footer, for
  /// a chat whose other replies have one.
  final bool actionsAtEnd;
  final int rowIndex;
  final VoidCallback? onRevert;
  const MessageRow({
    super.key,
    required this.data,
    required this.rowIndex,
    this.onRevert,
    this.replyMenu,
    this.footer,
    this.actionsAtEnd = false,
  });

  @override
  State<MessageRow> createState() => _MessageRowState();
}

class _MessageRowState extends State<MessageRow> {
  bool _expanded = false;

  // A footer that comes or goes moves the actions in the tree; the key takes
  // their focus and open menu along.
  final _actionsKey = GlobalKey(debugLabel: 'reply actions');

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
      final footer = widget.footer;
      final actions = canCopy
          ? _ReplyActions(
              key: _actionsKey,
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
      final note = switch (footer?.note) {
        final note? => SelectionContainer.disabled(
          child: Padding(
            padding: const EdgeInsets.only(top: CarbonSpacing.spacing02),
            child: note,
          ),
        ),
        null => null,
      };
      if (touch) {
        final actionsAtEnd = footer != null || widget.actionsAtEnd;
        return Padding(
          padding: inset,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              markdown,
              ?note,
              if (actionsAtEnd && (footer != null || actions != null))
                SelectionContainer.disabled(
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      Expanded(child: footer?.line ?? const SizedBox.shrink()),
                      if (actions != null) ...[
                        const SizedBox(width: CarbonSpacing.spacing03),
                        ConstrainedBox(
                          constraints: BoxConstraints(
                            minHeight: transcriptFooterLineHeight(context),
                          ),
                          child: Center(
                            widthFactor: 1,
                            heightFactor: 1,
                            child: actions,
                          ),
                        ),
                      ],
                    ],
                  ),
                )
              else if (actions != null)
                SelectionContainer.disabled(child: actions),
            ],
          ),
        );
      }
      return revealed((show) {
        final meta = _RevealedMeta(
          visible: show || _menuOpen,
          child: _MessageMetaRow(
            when: widget.data.timestamp,
            usage: widget.data.usage,
            actions: [?actions],
            alignEnd: footer != null,
            lineHeight: footer == null
                ? null
                : transcriptFooterLineHeight(context),
          ),
        );
        return Padding(
          padding: inset,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              markdown,
              ?note,
              if (footer == null)
                meta
              else
                Padding(
                  padding: EdgeInsets.only(
                    top: note == null ? CarbonSpacing.spacing02 : 0,
                  ),
                  child: _FooterLine(
                    metaWidth: MediaQuery.textScalerOf(
                      context,
                    ).scale(_kMetaWidth),
                    line: SelectionContainer.disabled(child: footer.line),
                    meta: meta,
                  ),
                ),
            ],
          ),
        );
      });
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

/// The footer's [line] at the start and the revealed [meta] at the end of one
/// line.
///
/// A Row cannot share this width: [meta] shows more the more it is given, so
/// [line] may only be cut short by what [meta] fills of its first [metaWidth],
/// and [meta] then grows into what [line] left.
class _FooterLine extends MultiChildRenderObjectWidget {
  _FooterLine({
    required this.metaWidth,
    required Widget line,
    required Widget meta,
  }) : super(children: [line, meta]);

  final double metaWidth;

  @override
  RenderObject createRenderObject(BuildContext context) => _RenderFooterLine(
    metaWidth: metaWidth,
    textDirection: Directionality.of(context),
  );

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderFooterLine renderObject,
  ) => renderObject
    ..metaWidth = metaWidth
    ..textDirection = Directionality.of(context);
}

class _FooterLineParentData extends ContainerBoxParentData<RenderBox> {}

class _RenderFooterLine extends RenderBox
    with
        ContainerRenderObjectMixin<RenderBox, _FooterLineParentData>,
        RenderBoxContainerDefaultsMixin<RenderBox, _FooterLineParentData> {
  _RenderFooterLine({
    required double metaWidth,
    required TextDirection textDirection,
  }) : _metaWidth = metaWidth,
       _textDirection = textDirection;

  // The meta's largest share of a narrow line.
  static const _metaShare = 0.6;
  static const _gap = CarbonSpacing.spacing03;

  double _metaWidth;
  set metaWidth(double value) {
    if (value == _metaWidth) return;
    _metaWidth = value;
    markNeedsLayout();
  }

  TextDirection _textDirection;
  set textDirection(TextDirection value) {
    if (value == _textDirection) return;
    _textDirection = value;
    markNeedsLayout();
  }

  @override
  void setupParentData(RenderBox child) {
    if (child.parentData is! _FooterLineParentData) {
      child.parentData = _FooterLineParentData();
    }
  }

  @override
  void performLayout() {
    final line = firstChild!;
    final meta = lastChild!;
    final width = constraints.maxWidth;
    BoxConstraints upTo(double maxWidth) =>
        BoxConstraints(maxWidth: math.max(0, maxWidth));

    meta.layout(
      upTo(math.min(_metaWidth, width * _metaShare)),
      parentUsesSize: true,
    );
    line.layout(upTo(width - _gap - meta.size.width), parentUsesSize: true);
    meta.layout(upTo(width - _gap - line.size.width), parentUsesSize: true);

    size = constraints.constrain(
      Size(width, math.max(line.size.height, meta.size.height)),
    );
    final ltr = _textDirection == TextDirection.ltr;
    void place(RenderBox child, {required bool atStart}) =>
        (child.parentData! as _FooterLineParentData).offset = Offset(
          atStart == ltr ? 0 : size.width - child.size.width,
          size.height - child.size.height,
        );
    place(line, atStart: true);
    place(meta, atStart: false);
  }

  @override
  void paint(PaintingContext context, Offset offset) =>
      defaultPaint(context, offset);

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) =>
      defaultHitTestChildren(result, position: position);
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
    super.key,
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

  /// Null on a line of its own, which keeps a gap above.
  final double? lineHeight;
  const _MessageMetaRow({
    required this.when,
    this.usage,
    this.actions = const [],
    this.alignEnd = false,
    this.lineHeight,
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
      child: Container(
        padding: lineHeight == null
            ? const EdgeInsets.only(top: CarbonSpacing.spacing02)
            : EdgeInsets.zero,
        constraints: BoxConstraints(minHeight: lineHeight ?? 0),
        child: Row(
          mainAxisSize: alignEnd ? MainAxisSize.min : MainAxisSize.max,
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
              // Grouped at the end the line hugs what it shows.
              Flexible(
                fit: alignEnd ? FlexFit.loose : FlexFit.tight,
                child: UsageFooterRow(usage: usage!),
              ),
            ],
            if (actions.isNotEmpty) ...[
              if (alignEnd)
                const SizedBox(width: CarbonSpacing.spacing03)
              else if (!hasUsage)
                const Spacer(),
              Row(mainAxisSize: MainAxisSize.min, children: actions),
            ],
          ],
        ),
      ),
    );
  }
}
