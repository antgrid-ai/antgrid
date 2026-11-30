import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:markdown_widget/markdown_widget.dart';

import '../../providers/providers.dart';
import '../../providers/visible_surface.dart';
import '../../util/external_url.dart';
import '../carbon_code_style.dart';
import '../markdown_document_config.dart';
import '../markdown_heading_configs.dart';

/// Prose leading, not the font's default (~1.2). Body copy is the one run in a
/// transcript that gets read rather than scanned. Inline code tracks it so a
/// run of code shares the line box of the sentence around it.
const double _proseHeight = 1.55;

const double _fenceHeight = 1.5;

/// Markdown for assistant messages: MarkdownBlock (non-scrollable — the
/// transcript ListView scrolls), on Carbon roles, code fences get a copy
/// button. Same family and palette as `markdown_document_config.dart`, the
/// file viewer's own config, on a tighter scale.
class TranscriptMarkdown extends ConsumerWidget {
  final String data;
  const TranscriptMarkdown({super.key, required this.data});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = CarbonTheme.of(context);
    final c = theme.colors;
    final type = theme.typography;
    final codeStyle = CarbonCodeStyle.of(context);
    final body = markdownMergingStyle(
      type.body.copyWith(color: c.textPrimary, height: _proseHeight),
    );
    final fence = codeStyle.text.copyWith(height: _fenceHeight);
    // Colourless: it is merged over every token's palette style, so a colour
    // here would flatten the highlighting to one hue.
    final fenceBase = CarbonCodeStyle.baseTextFor(
      theme,
    ).copyWith(height: _fenceHeight);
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
      generator: markdownAntgridGenerator,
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
          // Body size and leading, not the code role's own: BoxHeightStyle.tight
          // sizes each selection rect to raw glyph metrics, so a smaller inline
          // font paints a shorter highlight box on the same line.
          CodeConfig(
            style: markdownMergingStyle(
              type.code.copyWith(
                fontSize: type.body.fontSize,
                color: c.textPrimary,
                height: _proseHeight,
                backgroundColor: c.layer01,
              ),
            ),
          ),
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
          // Chat scale: headings stay within a step of the body and lean on
          // weight for hierarchy; the display sizes the file viewer uses read
          // as shouting in a transcript. H4-H6 are pinned too, else they fall
          // back to the package's large defaults when an agent emits `####`+.
          H1ConfigNoRule(style: heading(type.headingLarge, c.textPrimary)),
          H2ConfigNoRule(style: heading(type.heading, c.textPrimary)),
          H3ConfigNoRule(style: heading(type.heading, c.textPrimary)),
          H4Config(style: heading(type.body, c.textSecondary)),
          H5Config(style: heading(type.body, c.textSecondary)),
          H6Config(style: heading(type.body, c.textSecondary)),
          markdownListConfig(),
          markdownCheckBoxConfig(),
          markdownImageConfig(onOpen: open),
        ],
      ),
    );
  }
}

class _FenceKey {
  final String code;
  final String language;
  final CarbonCodeStyle style;
  const _FenceKey(this.code, this.language, this.style);

  @override
  bool operator ==(Object other) =>
      other is _FenceKey &&
      other.code == code &&
      other.language == language &&
      other.style == style;

  @override
  int get hashCode => Object.hash(code, language, style);
}

const int _fenceCacheCap = 64;

// Insertion-ordered, so the first key is the oldest; a streaming message
// re-asks for its finished fences on every update and only the growing last
// one misses.
final Map<_FenceKey, List<List<InlineSpan>>> _fenceCache = {};

List<List<InlineSpan>> _highlightedLines(
  _FenceKey key,
  TextStyle baseStyle,
  TextStyle plainStyle,
) {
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
            textStyle: baseStyle,
            styleNotMatched: plainStyle,
          );
        } catch (_) {
          // An unregistered language name: show the line unhighlighted.
          return <InlineSpan>[TextSpan(text: line, style: plainStyle)];
        }
      }(),
  ];
  _fenceCache[key] = spans;
  if (_fenceCache.length > _fenceCacheCap) {
    _fenceCache.remove(_fenceCache.keys.first);
  }
  return spans;
}

/// A code fence with a copy button hung over it. Touch has no hover, so the
/// button is always shown there; on desktop it follows pointer hover and focus,
/// and keeps its size and focusability while hidden so keyboard users still
/// reach it.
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
    final touch = theme.isTouch;
    final lines = _highlightedLines(
      _FenceKey(widget.code, widget.language, widget.codeStyle),
      widget.baseStyle,
      widget.plainStyle,
    );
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
      decoration: BoxDecoration(
        color: theme.colors.layer01,
        border: Border.all(color: theme.colors.borderSubtle01),
      ),
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            for (final line in lines)
              Text.rich(TextSpan(children: line), style: widget.baseStyle),
          ],
        ),
      ),
    );
    final button = CarbonButton.iconOnly(
      icon: const CarbonIcon(CarbonIcons.copy),
      semanticLabel: 'Copy',
      size: CarbonButtonSize.small,
      onPressed: () => Clipboard.setData(ClipboardData(text: widget.code)),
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
              child: touch
                  ? button
                  : Visibility(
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
