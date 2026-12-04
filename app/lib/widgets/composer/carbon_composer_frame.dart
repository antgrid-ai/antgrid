import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/widgets.dart';

/// The bordered "armed instrument" box shared by every Carbon composer.
///
/// The frame, not the editable inside it, carries interaction state: subtle
/// border at rest, strong on hover, Carbon's 2px focus colour while
/// [focusNode] has focus. The border is painted in the foreground so the
/// thicker focus edge never shifts the content.
class CarbonComposerFrame extends StatefulWidget {
  const CarbonComposerFrame({
    super.key,
    required this.focusNode,
    required this.child,
  });

  final FocusNode focusNode;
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
        : _hovered
        ? t.borderStrong(1)
        : t.borderSubtle(1);
    final frameWidth = _focused
        ? CarbonBorders.focus
        : CarbonBorders.hairline;

    return MouseRegion(
      onEnter: (_) => setState(() => _hovered = true),
      onExit: (_) => setState(() => _hovered = false),
      child: Container(
        color: t.layer(1),
        foregroundDecoration: BoxDecoration(
          border: Border.all(color: frameColor, width: frameWidth),
        ),
        // The frame is a layer-1 surface, so what sits on it is one layer up.
        child: CarbonLayer(level: 2, child: widget.child),
      ),
    );
  }
}
