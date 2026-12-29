import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:markdown_widget/markdown_widget.dart';

import '../../design/ab_tokens.dart';
import '../../providers/providers.dart';
import '../../providers/visible_surface.dart';
import '../../util/external_url.dart';
import '../carbon_code_style.dart';
import '../markdown_document_config.dart';
import '../markdown_heading_configs.dart';
import 'transcript_carbon_kit.dart';

/// Desktop fence leading. Touch takes the footnote role's own line instead.
const double _fenceHeight = 1.5;

/// Hands back the identical [TranscriptMarkdown] while its arguments are
/// unchanged. MarkdownBlock re-parses the whole text and highlights every fence
/// line in its own build, and the rows and pages around it rebuild on every
/// state emission; the identical instance lets Element.updateChild skip it. A
/// theme switch still restyles it, because TranscriptMarkdown reads the Carbon
/// theme through its own context dependency.
class TranscriptMarkdownCache {
  TranscriptMarkdown? _last;

  TranscriptMarkdown of(String data, {TextStyle? prose, bool flush = false}) {
    final last = _last;
    if (last != null &&
        last.data == data &&
        last.prose == prose &&
        last.flush == flush) {
      return last;
    }
    return _last = TranscriptMarkdown(data: data, prose: prose, flush: flush);
  }
}

/// Markdown for assistant messages: MarkdownBlock (non-scrollable — the
/// transcript ListView scrolls), on Carbon roles, code fences get a copy
/// button. Same family and palette as `markdown_document_config.dart`, the
/// file viewer's own config, on a tighter scale.
///
/// [prose] replaces the transcript's reading size on a page outside the chat.
class TranscriptMarkdown extends ConsumerWidget {
  final String data;
  final TextStyle? prose;

  /// Draws without the margin over and under each block.
  final bool flush;
  const TranscriptMarkdown({
    super.key,
    required this.data,
    this.prose,
    this.flush = false,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = CarbonTheme.of(context);
    final c = theme.colors;
    final type = theme.typography;
    final codeStyle = CarbonCodeStyle.of(context);
    final touch = theme.isTouch;
    final prose = this.prose ?? transcriptProseStyle(context);
    final body = markdownMergingStyle(prose);
    // Footnote leading on touch is what tightens the 13 code to its 18 line;
    // desktop keeps its own 1.5 and only takes the shared fence size.
    final fenceSize = touch ? null : AbTokens.transcriptFenceFont;
    final fenceLeading = touch ? type.helper.height : _fenceHeight;
    final fence = codeStyle.text.copyWith(
      fontSize: fenceSize,
      height: fenceLeading,
    );
    // Colourless: it is merged over every token's palette style, so a colour
    // here would flatten the highlighting to one hue.
    final fenceBase = CarbonCodeStyle.baseTextFor(
      theme,
    ).copyWith(fontSize: fenceSize, height: fenceLeading);
    // A cell is scanned, not read: it sits a step under the prose.
    final tableText = markdownMergingStyle(
      (touch ? type.label : type.body).copyWith(color: c.textPrimary),
    );
    // No heading reads smaller than the prose it introduces; hierarchy past
    // the first level is weight and colour.
    final proseRole = type.body.copyWith(fontSize: prose.fontSize);
    void open(String url) => openContentLink(
      context,
      url,
      fileService: () =>
          focusedCheckoutServiceOrNull(ref.container, (s) => s.fileService),
      previewService: () =>
          focusedCheckoutServiceOrNull(ref.container, (s) => s.previewService),
      revealView: (view) => revealWorkspaceView(ref, view),
    );
    TextStyle heading(TextStyle role, Color color) => markdownMergingStyle(
      role.copyWith(color: color, fontWeight: FontWeight.w600, height: 1.35),
    );

    return MarkdownBlock(
      data: data,
      selectable: false,
      generator: flush ? markdownValueGenerator : markdownTranscriptGenerator,
      config: MarkdownConfig(
        configs: [
          PConfig(textStyle: body),
          // `onTap` routes through the same file/preview/browser split every
          // other link-bearing surface uses — see [openContentLink].
          LinkConfig(
            style: body.copyWith(
              color: c.linkPrimary,
              decoration: TextDecoration.underline,
              decorationColor: c.linkPrimary,
            ),
            onTap: open,
          ),
          // A run of code sits a step under its sentence (the code role on
          // touch and under [prose], the compact body on desktop) on that
          // role's own line. The baselines of a smaller and a larger run share
          // one line, and only a role line shorter than the prose line keeps
          // the smaller run's box inside the prose box; the prose's own line
          // (24) would put the run's box off-centre and grow the line by a
          // pixel. Its tint box and selection highlight are shorter than the
          // words beside it, which on a phone is what keeps a sentence with
          // code readable.
          CodeConfig(
            style: markdownMergingStyle(
              (touch || this.prose != null
                      ? type.code
                      : type.code.copyWith(
                          fontSize: type.body.fontSize,
                          height: type.body.height,
                        ))
                  .copyWith(color: c.textPrimary, backgroundColor: c.layer01),
            ),
          ),
          TableConfig(bodyStyle: tableText),
          // The builder, not the package's own fence, so highlighting can be
          // cached: a streaming message rebuilds every fence on each update.
          PreConfig(
            builder: (code, language) => _TranscriptFence(
              code: code,
              language: language,
              codeStyle: codeStyle,
              baseStyle: fenceBase,
              plainStyle: fence,
            ),
          ),
          // Chat scale: headings lean on weight for hierarchy; the display
          // sizes the file viewer uses read as shouting in a transcript. H4-H6
          // are pinned too, else they fall back to the package's large
          // defaults when an agent emits `####`+.
          H1ConfigNoRule(style: heading(type.headingLarge, c.textPrimary)),
          H2ConfigNoRule(style: heading(proseRole, c.textPrimary)),
          H3ConfigNoRule(style: heading(proseRole, c.textPrimary)),
          H4Config(style: heading(proseRole, c.textSecondary)),
          H5Config(style: heading(proseRole, c.textSecondary)),
          H6Config(style: heading(proseRole, c.textSecondary)),
          markdownListConfig(prose: body),
          markdownCheckBoxConfig(prose: body),
          markdownImageConfig(onOpen: open),
        ],
      ),
    );
  }
}

// The span styles are keyed too, not just the palette: the cached spans carry
// them, and the transcript sets its fence size and leading over the palette's.
class _FenceKey {
  final String code;
  final String language;
  final CarbonCodeStyle style;
  final TextStyle baseStyle;
  final TextStyle plainStyle;
  const _FenceKey(
    this.code,
    this.language,
    this.style,
    this.baseStyle,
    this.plainStyle,
  );

  @override
  bool operator ==(Object other) =>
      other is _FenceKey &&
      other.code == code &&
      other.language == language &&
      other.style == style &&
      other.baseStyle == baseStyle &&
      other.plainStyle == plainStyle;

  @override
  int get hashCode =>
      Object.hash(code, language, style, baseStyle, plainStyle);
}

const int _fenceCacheCap = 64;

// Insertion-ordered, so the first key is the oldest; a streaming message
// re-asks for its finished fences on every update and only the growing last
// one misses.
final Map<_FenceKey, List<List<InlineSpan>>> _fenceCache = {};

List<List<InlineSpan>> _highlightedLines(_FenceKey key) {
  final cached = _fenceCache.remove(key);
  if (cached != null) {
    _fenceCache[key] = cached;
    return cached;
  }
  final lines = key.code.trim().split(WidgetVisitor.defaultSplitRegExp);
  if (lines.isNotEmpty && lines.last.isEmpty) lines.removeLast();
  final spans = [
    for (final line in lines)
      () {
        try {
          return highLightSpans(
            line,
            // The package defaults an untagged fence to Dart.
            language: key.language.isEmpty ? 'plaintext' : key.language,
            theme: key.style.highlightTheme,
            textStyle: key.baseStyle,
            styleNotMatched: key.plainStyle,
          );
        } catch (_) {
          // An unregistered language name: show the line unhighlighted.
          return <InlineSpan>[TextSpan(text: line, style: key.plainStyle)];
        }
      }(),
  ];
  _fenceCache[key] = spans;
  if (_fenceCache.length > _fenceCacheCap) {
    _fenceCache.remove(_fenceCache.keys.first);
  }
  return spans;
}

/// A code fence with a copy button. On touch there is no hover and a floating
/// button would need an end gutter, so Copy sits in a header strip beside the
/// language and the code runs to the frame's edge. On desktop it floats over the
/// corner, follows pointer hover and focus, and keeps its size and
/// focusability while hidden so keyboard users still reach it.
class _TranscriptFence extends StatefulWidget {
  final String code;
  final String language;
  final CarbonCodeStyle codeStyle;
  final TextStyle baseStyle;
  final TextStyle plainStyle;
  const _TranscriptFence({
    required this.code,
    required this.language,
    required this.codeStyle,
    required this.baseStyle,
    required this.plainStyle,
  });

  @override
  State<_TranscriptFence> createState() => _TranscriptFenceState();
}

class _TranscriptFenceState extends State<_TranscriptFence> {
  bool _hovered = false;

  // Read live in build: a focused descendant that is disposed drops primary
  // focus without notifying its ancestors, so a cached flag would hold the
  // button revealed.
  final FocusNode _focus = FocusNode(
    canRequestFocus: false,
    skipTraversal: true,
    debugLabel: 'TranscriptCodeBlockFrame',
  );

  @override
  void dispose() {
    _focus.dispose();
    super.dispose();
  }

  void _setHover(bool value) {
    if (_hovered != value) setState(() => _hovered = value);
  }

  @override
  Widget build(BuildContext context) {
    final theme = CarbonTheme.of(context);
    final c = theme.colors;
    final touch = theme.isTouch;
    final lines = _highlightedLines(
      _FenceKey(
        widget.code,
        widget.language,
        widget.codeStyle,
        widget.baseStyle,
        widget.plainStyle,
      ),
    );
    final code = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (final line in lines)
          Text.rich(TextSpan(children: line), style: widget.baseStyle),
      ],
    );
    final button = CarbonButton.iconOnly(
      icon: const CarbonIcon(CarbonIcons.copy),
      semanticLabel: 'Copy',
      size: CarbonButtonSize.small,
      onPressed: () => Clipboard.setData(ClipboardData(text: widget.code)),
    );
    final decoration = BoxDecoration(
      color: c.layer01,
      border: Border.all(color: c.borderSubtle01),
    );
    if (touch) {
      return Container(
        width: double.infinity,
        margin: const EdgeInsets.symmetric(vertical: CarbonSpacing.spacing03),
        decoration: decoration,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            DecoratedBox(
              decoration: BoxDecoration(
                border: Border(bottom: BorderSide(color: c.borderSubtle01)),
              ),
              child: Row(
                children: [
                  const SizedBox(width: CarbonSpacing.spacing04),
                  Expanded(
                    // The label is chrome: a selection spanning the fence
                    // must not copy the language name into the code.
                    child: SelectionContainer.disabled(
                      child: Text(
                        widget.language,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: widget.plainStyle.copyWith(
                          color: c.textSecondary,
                        ),
                      ),
                    ),
                  ),
                  button,
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsetsDirectional.only(
                start: CarbonSpacing.spacing04,
                top: CarbonSpacing.spacing04,
                bottom: CarbonSpacing.spacing04,
              ),
              // The end air lives inside the scroll, so clipped text runs to
              // the frame's edge under the fade.
              child: _FenceScroll(
                endPadding: CarbonSpacing.spacing04,
                child: code,
              ),
            ),
          ],
        ),
      );
    }
    final child = Container(
      width: double.infinity,
      margin: const EdgeInsets.symmetric(vertical: CarbonSpacing.spacing03),
      // The end gutter keeps the copy button, which floats over the frame's
      // corner, clear of the code on every line.
      padding: EdgeInsetsDirectional.only(
        start: CarbonSpacing.spacing04,
        top: CarbonSpacing.spacing04,
        bottom: CarbonSpacing.spacing04,
        end: theme.minTarget + CarbonSpacing.spacing02,
      ),
      decoration: decoration,
      child: _FenceScroll(endPadding: 0, child: code),
    );
    return MouseRegion(
      onEnter: (_) => _setHover(true),
      onExit: (_) => _setHover(false),
      child: Focus(
        focusNode: _focus,
        onFocusChange: (_) => setState(() {}),
        child: Stack(
          children: [
            child,
            Positioned(
              // Inside the frame, past the margin the box is inset by.
              top: CarbonSpacing.spacing03 + CarbonSpacing.spacing02,
              right: CarbonSpacing.spacing02,
              child: Visibility(
                visible: _hovered || _focus.hasFocus,
                maintainState: true,
                maintainAnimation: true,
                maintainSize: true,
                maintainSemantics: true,
                maintainFocusability: true,
                child: button,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// A fence's sideways scroll, fading its end edge while more code lies beyond
/// it: a hard cut reads as the end of the line, and the fade is the only sign
/// there is more to the side.
class _FenceScroll extends StatefulWidget {
  const _FenceScroll({required this.child, required this.endPadding});

  final Widget child;
  final double endPadding;

  @override
  State<_FenceScroll> createState() => _FenceScrollState();
}

class _FenceScrollState extends State<_FenceScroll> {
  final ScrollController _controller = ScrollController();
  bool _clipped = false;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  bool _update(ScrollMetrics metrics) {
    final clipped = metrics.extentAfter > 0;
    if (clipped != _clipped && mounted) setState(() => _clipped = clipped);
    return false;
  }

  @override
  Widget build(BuildContext context) {
    final fill = CarbonTheme.of(context).colors.layer01;
    return NotificationListener<ScrollMetricsNotification>(
      onNotification: (n) => _update(n.metrics),
      child: NotificationListener<ScrollNotification>(
        onNotification: (n) => _update(n.metrics),
        // Full width regardless of the code's: a horizontal viewport shrinks
        // to its content under loose constraints, which would park the fade
        // mid-frame on a short fence.
        child: SizedBox(
          width: double.infinity,
          child: Stack(
            fit: StackFit.passthrough,
            children: [
              SingleChildScrollView(
                controller: _controller,
                scrollDirection: Axis.horizontal,
                padding: EdgeInsetsDirectional.only(end: widget.endPadding),
                child: widget.child,
              ),
              if (_clipped)
                PositionedDirectional(
                  top: 0,
                  bottom: 0,
                  end: 0,
                  width: CarbonSpacing.spacing07,
                  child: IgnorePointer(
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        gradient: LinearGradient(
                          begin: AlignmentDirectional.centerStart,
                          end: AlignmentDirectional.centerEnd,
                          colors: [fill.withValues(alpha: 0), fill],
                        ),
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}
