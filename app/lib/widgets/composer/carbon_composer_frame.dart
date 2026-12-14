import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/widgets.dart';

/// The bordered "armed instrument" box shared by every Carbon composer.
///
/// The frame, not the editable inside it, carries interaction state: subtle
/// border at rest, strong on hover, Carbon's 2px focus colour while
/// [focusNode] has focus. The border is painted in the foreground so the
/// thicker focus edge never shifts the content.
///
/// [quiet] drops the border and hover entirely, leaving the layer fill alone:
/// on a phone there is no pointer to hover with, and the caret and keyboard
/// already say where typing goes, so the frame would only add chrome.
class CarbonComposerFrame extends StatefulWidget {
  const CarbonComposerFrame({
    super.key,
    required this.focusNode,
    required this.child,
    this.enabled = true,
    this.quiet = false,
  });

  final FocusNode focusNode;

  /// False when the prompt cannot take focus; the frame then shows no hover.
  final bool enabled;
  final bool quiet;
  final Widget child;

  @override
  State<CarbonComposerFrame> createState() => _CarbonComposerFrameState();
}

class _CarbonComposerFrameState extends State<CarbonComposerFrame> {
  bool _hovered = false;
  late bool _focused = widget.focusNode.hasFocus;

  @override
  void initState() {
    super.initState();
    widget.focusNode.addListener(_onFocusChanged);
  }

  @override
  void didUpdateWidget(CarbonComposerFrame oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.focusNode == widget.focusNode) return;
    oldWidget.focusNode.removeListener(_onFocusChanged);
    widget.focusNode.addListener(_onFocusChanged);
    _focused = widget.focusNode.hasFocus;
  }

  @override
  void dispose() {
    widget.focusNode.removeListener(_onFocusChanged);
    super.dispose();
  }

  void _onFocusChanged() {
    if (widget.focusNode.hasFocus == _focused) return;
    setState(() => _focused = widget.focusNode.hasFocus);
  }

  @override
  Widget build(BuildContext context) {
    final t = CarbonTheme.of(context);
    final frameColor = _focused
        ? t.colors.focus
        : (_hovered && widget.enabled)
        ? t.borderStrong(1)
        : t.borderSubtle(1);
    final frameWidth = _focused
        ? CarbonBorders.focus
        : CarbonBorders.hairline;

    return MouseRegion(
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      // The frame reads as one field, so a tap on any part of it no child
      // claims focuses the prompt. Phones included: a one-line prompt there
      // leaves most of the frame outside the field, and a tap that opened no
      // keyboard read as a composer refusing input.
      child: GestureDetector(
        behavior: HitTestBehavior.translucent,
        onTap: () {
          if (widget.enabled) widget.focusNode.requestFocus();
        },
        child: Container(
          color: t.layer(1),
          foregroundDecoration: widget.quiet
              ? null
              : BoxDecoration(
                  border: Border.all(color: frameColor, width: frameWidth),
                ),
          // The frame is a layer-1 surface, so what sits on it is one layer up.
          child: CarbonLayer(level: 2, child: widget.child),
        ),
      ),
    );
  }
}
