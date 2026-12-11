import 'dart:math' as math;

import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

import 'markup_marks.dart';

/// The pen palette. Held as a choice rather than a [Color] so a palette or
/// brightness switch re-resolves the selected swatch instead of leaving the
/// bar pointing at a colour that is no longer in it.
enum MarkupPen {
  red('Red'),
  yellow('Yellow'),
  green('Green'),
  blue('Blue'),
  contrast('Contrast');

  const MarkupPen(this.label);

  final String label;

  Color resolve(CarbonColors colors) => switch (this) {
    MarkupPen.red => colors.supportError,
    MarkupPen.yellow => colors.supportWarning,
    MarkupPen.green => colors.supportSuccess,
    MarkupPen.blue => colors.interactive,
    MarkupPen.contrast => colors.textPrimary,
  };
}
/// A round colour chip: the pen colour in the bar's picker button, the
/// palette's entries and the note editor's prefix.
class MarkupSwatch extends StatelessWidget {
  const MarkupSwatch({super.key, required this.color});

  final Color color;

  @override
  Widget build(BuildContext context) {
    final colors = CarbonTheme.of(context).colors;
    return SizedBox.square(
      dimension: CarbonSpacing.spacing04,
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: color,
          shape: BoxShape.circle,
          border: Border.all(color: colors.borderStrong01),
        ),
      ),
    );
  }
}

/// The floating bar: shape tools, then color, then the two ways out. Floats
/// over the page rather than docking above or below it, so arming the pencil
/// costs the preview no layout at all — nothing moves, nothing reflows, and
/// the page underneath is still exactly where it was.
class MarkupToolBar extends StatelessWidget {
  const MarkupToolBar({
    super.key,
    required this.tool,
    required this.pen,
    required this.busy,
    required this.canUndo,
    required this.canClear,
    required this.onTool,
    required this.onPen,
    required this.onUndo,
    required this.onClear,
    required this.onClose,
    required this.onPrimary,
    required this.primaryLabel,
    required this.primaryIcon,
    this.primarySemantic,
    this.leading,
    this.showTools = true,
    this.showClose = true,
  });

  final PreviewDrawTool tool;
  final MarkupPen pen;
  final bool busy;
  final bool canUndo;
  final bool canClear;
  final ValueChanged<PreviewDrawTool> onTool;
  final ValueChanged<MarkupPen> onPen;
  final VoidCallback onUndo;
  final VoidCallback onClear;
  final VoidCallback onClose;
  final VoidCallback onPrimary;

  /// The bar's one filled action, which is what the host does with the
  /// drawing (Send in the preview, Done in an editor). Below the compact
  /// width it collapses to [primaryIcon], labelled [primarySemantic] or, when
  /// that is null, [primaryLabel].
  final String primaryLabel;
  final CarbonIcons primaryIcon;
  final String? primarySemantic;

  /// Shown at the start of the tools group, before the shape tools, for a host
  /// that offers a mode switcher beside them.
  final Widget? leading;

  /// False leaves only the actions, for a host mode where drawing is not on
  /// offer (an editor's crop step).
  final bool showTools;

  /// False drops the bar's own Close for a host whose chrome already carries
  /// one.
  final bool showClose;

  static const _tools = <(PreviewDrawTool, CarbonIcons, String)>[
    (PreviewDrawTool.pen, CarbonIcons.draw, 'Freehand'),
    // Thin, not thick: at the icon size a thick stroke reads as a bar.
    (PreviewDrawTool.line, CarbonIcons.lineThin, 'Line'),
    (PreviewDrawTool.rect, CarbonIcons.squareOutline, 'Rectangle'),
    (PreviewDrawTool.ellipse, CarbonIcons.circleOutline, 'Ellipse'),
    (PreviewDrawTool.note, CarbonIcons.chat, 'Note'),
  ];

  @override
  Widget build(BuildContext context) {
    final theme = CarbonTheme.of(context);
    return DecoratedBox(
      decoration: BoxDecoration(
        boxShadow: <BoxShadow>[
          BoxShadow(
            color: theme.colors.shadow,
            blurRadius: 6,
            offset: const Offset(0, 2),
          ),
        ],
      ),
      child: CarbonLayerSurface(
        border: true,
        padding: const EdgeInsets.symmetric(
          horizontal: CarbonSpacing.spacing03,
          vertical: CarbonSpacing.spacing02,
        ),
        child: LayoutBuilder(
          builder: (context, constraints) => _buildRow(
            // The primary label is the widest pinned control; below this width it
            // gives way to an icon so the tools keep a usable viewport.
            compact: constraints.maxWidth < _kCompactBarWidth,
          ),
        ),
      ),
    );
  }

  Widget _buildRow({required bool compact}) {
    // Every control stays on screen: when the tools and the actions cannot
    // share a row they stack, rather than one group scrolling out of view.
    // Controls reachable only by swiping the bar read as simply missing.
    return _ToolBarLayout(
      tools: !showTools
          ? const SizedBox.shrink()
          : _EdgeFadeScroll(
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (leading case final lead?) ...[lead, const _BarDivider()],
            CarbonContentSwitcher<PreviewDrawTool>(
              size: CarbonContentSwitcherSize.small,
              iconOnly: true,
              semanticLabel: 'Drawing tools',
              value: tool,
              onChanged: onTool,
              options: [
                for (final (kind, icon, label) in _tools)
                  CarbonOption<PreviewDrawTool>(
                    value: kind,
                    label: label,
                    icon: CarbonIcon(icon),
                  ),
              ],
            ),
            const _BarDivider(),
            _ColorPickerCell(pen: pen, onPen: onPen),
          ],
        ),
      ),
      divider: showTools ? const _BarDivider() : const SizedBox.shrink(),
      actions: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          CarbonButton.iconOnly(
            icon: const CarbonIcon(CarbonIcons.undo),
            semanticLabel: 'Undo',
            onPressed: canUndo ? onUndo : null,
          ),
          CarbonButton.iconOnly(
            icon: const CarbonIcon(CarbonIcons.erase),
            semanticLabel: 'Clear',
            onPressed: canClear ? onClear : null,
          ),
          const _BarDivider(),
          if (showClose)
            CarbonButton.iconOnly(
              icon: const CarbonIcon(CarbonIcons.close),
              semanticLabel: 'Close',
              onPressed: onClose,
            ),
          const SizedBox(width: CarbonSpacing.spacing03),
          if (compact)
            CarbonButton.iconOnly(
              icon: CarbonIcon(primaryIcon),
              semanticLabel: primarySemantic ?? primaryLabel,
              kind: CarbonButtonKind.primary,
              busy: busy,
              onPressed: onPrimary,
            )
          else
            CarbonButton(
              label: primaryLabel,
              busy: busy,
              onPressed: onPrimary,
            ),
        ],
      ),
    );
  }
}

const double _kCompactBarWidth = 360;

/// The bar's two groups, [tools] (shapes and colour) and [actions] (Undo,
/// Clear and the two ways out), on one row split by [divider] when both fit
/// at their natural width; otherwise stacked tools-over-actions with the
/// divider dropped, each row centred.
///
/// Decided from the groups' intrinsic widths rather than a fixed breakpoint,
/// because those move with density, text scale and the Send label.
class _ToolBarLayout extends MultiChildRenderObjectWidget {
  _ToolBarLayout({
    required Widget tools,
    required Widget divider,
    required Widget actions,
  }) : super(children: <Widget>[tools, divider, actions]);

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderToolBarLayout();
}

class _ToolBarParentData extends ContainerBoxParentData<RenderBox> {}

class _RenderToolBarLayout extends RenderBox
    with
        ContainerRenderObjectMixin<RenderBox, _ToolBarParentData>,
        RenderBoxContainerDefaultsMixin<RenderBox, _ToolBarParentData> {
  static const double _rowGap = CarbonSpacing.spacing02;

  @override
  void setupParentData(RenderBox child) {
    if (child.parentData is! _ToolBarParentData) {
      child.parentData = _ToolBarParentData();
    }
  }

  (RenderBox, RenderBox, RenderBox) get _groups {
    final tools = firstChild!;
    final divider = childAfter(tools)!;
    return (tools, divider, childAfter(divider)!);
  }

  @override
  double computeMinIntrinsicWidth(double height) {
    final (tools, _, actions) = _groups;
    return math.max(
      tools.getMinIntrinsicWidth(double.infinity),
      actions.getMinIntrinsicWidth(double.infinity),
    );
  }

  @override
  double computeMaxIntrinsicWidth(double height) {
    final (tools, divider, actions) = _groups;
    return tools.getMaxIntrinsicWidth(double.infinity) +
        divider.getMaxIntrinsicWidth(double.infinity) +
        actions.getMaxIntrinsicWidth(double.infinity);
  }

  @override
  void performLayout() {
    final (tools, divider, actions) = _groups;
    final loose = BoxConstraints(maxWidth: constraints.maxWidth);
    // Half a pixel of slack: intrinsic and laid-out widths can differ by
    // rounding, which must not flip a bar that exactly fits into two rows.
    final stacked =
        computeMaxIntrinsicWidth(double.infinity) > constraints.maxWidth + 0.5;
    tools.layout(loose, parentUsesSize: true);
    actions.layout(loose, parentUsesSize: true);
    divider.layout(
      stacked ? BoxConstraints.tight(Size.zero) : loose,
      parentUsesSize: true,
    );
    final toolsData = tools.parentData! as _ToolBarParentData;
    final dividerData = divider.parentData! as _ToolBarParentData;
    final actionsData = actions.parentData! as _ToolBarParentData;
    if (stacked) {
      final width = math.max(tools.size.width, actions.size.width);
      toolsData.offset = Offset((width - tools.size.width) / 2, 0);
      dividerData.offset = Offset.zero;
      actionsData.offset = Offset(
        (width - actions.size.width) / 2,
        tools.size.height + _rowGap,
      );
      size = constraints.constrain(
        Size(width, tools.size.height + _rowGap + actions.size.height),
      );
      return;
    }
    final height = math.max(
      tools.size.height,
      math.max(divider.size.height, actions.size.height),
    );
    var x = 0.0;
    for (final (child, data) in [
      (tools, toolsData),
      (divider, dividerData),
      (actions, actionsData),
    ]) {
      data.offset = Offset(x, (height - child.size.height) / 2);
      x += child.size.width;
    }
    size = constraints.constrain(Size(x, height));
  }

  @override
  void paint(PaintingContext context, Offset offset) =>
      defaultPaint(context, offset);

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) =>
      defaultHitTestChildren(result, position: position);
}

/// A horizontal scroller that fades whichever edge has content beyond it.
///
/// The tool cluster scrolls only in a panel narrower than the cluster itself,
/// such as a quarter-width touch pane. Clipped hard there, it cuts the content
/// switcher mid-cell and reads as a stray rule rather than as more tools.
class _EdgeFadeScroll extends StatefulWidget {
  const _EdgeFadeScroll({required this.child});

  final Widget child;

  @override
  State<_EdgeFadeScroll> createState() => _EdgeFadeScrollState();
}

class _EdgeFadeScrollState extends State<_EdgeFadeScroll> {
  bool _fadeStart = false;
  bool _fadeEnd = false;

  bool _onMetrics(ScrollMetrics m) {
    final start = m.extentBefore > 0;
    final end = m.extentAfter > 0;
    if (start != _fadeStart || end != _fadeEnd) {
      setState(() {
        _fadeStart = start;
        _fadeEnd = end;
      });
    }
    return false;
  }

  @override
  Widget build(BuildContext context) {
    final scroller = NotificationListener<ScrollMetricsNotification>(
      onNotification: (n) => _onMetrics(n.metrics),
      child: NotificationListener<ScrollNotification>(
        onNotification: (n) => _onMetrics(n.metrics),
        child: SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: widget.child,
        ),
      ),
    );
    // Always masked, even with nothing to fade: swapping the wrapper in and
    // out would remount the scroller and drop its offset mid-drag.
    // dstIn keeps only the mask's alpha, so any opaque token serves as "show".
    final show = CarbonTheme.of(context).colors.textPrimary;
    const hide = Color(0x00000000);
    return ShaderMask(
      blendMode: BlendMode.dstIn,
      shaderCallback: (bounds) {
        final stop = bounds.width <= 0
            ? 0.0
            : (CarbonSpacing.spacing06 / bounds.width).clamp(0.0, 0.5);
        return LinearGradient(
          colors: [
            _fadeStart ? hide : show,
            show,
            show,
            _fadeEnd ? hide : show,
          ],
          stops: [0, stop, 1 - stop, 1],
        ).createShader(bounds);
      },
      child: scroller,
    );
  }
}

class _BarDivider extends StatelessWidget {
  const _BarDivider();

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: CarbonSpacing.spacing02),
    child: SizedBox(
      width: CarbonBorders.hairline,
      height: CarbonSpacing.spacing05,
      child: ColoredBox(color: CarbonTheme.of(context).colors.borderStrong01),
    ),
  );
}

/// Current pen color as a single swatch button that opens the palette in a
/// popup, rather than laying all five swatches inline in the toolbar row.
///
/// The inline row used to sit inside the same scrollable cluster as the
/// tools, so on a narrow preview panel it was squeezed out of the visible
/// width entirely — reachable only by swiping the toolbar itself, which read
/// as the palette simply being gone. One fixed-width trigger has nothing left
/// to squeeze out.
class _ColorPickerCell extends StatefulWidget {
  const _ColorPickerCell({required this.pen, required this.onPen});

  final MarkupPen pen;
  final ValueChanged<MarkupPen> onPen;

  @override
  State<_ColorPickerCell> createState() => _ColorPickerCellState();
}

class _ColorPickerCellState extends State<_ColorPickerCell> {
  final CarbonPopupController _popup = CarbonPopupController();

  /// The popup binds Escape on its anchor's subtree, and a tap on an icon
  /// button does not move focus, so the trigger takes it explicitly or Escape
  /// would miss the popup and reach the overlay.
  final FocusNode _triggerFocus = FocusNode(debugLabel: 'PenColorTrigger');

  @override
  void dispose() {
    _triggerFocus.dispose();
    _popup.dispose();
    super.dispose();
  }

  void _pick(MarkupPen pen) {
    _popup.close();
    widget.onPen(pen);
  }

  @override
  Widget build(BuildContext context) {
    final colors = CarbonTheme.of(context).colors;
    return CarbonAnchoredPopup(
      controller: _popup,
      preferAbove: true,
      gap: CarbonSpacing.spacing02,
      popupBuilder: (popupContext, available) {
        final theme = CarbonTheme.of(popupContext);
        final level = CarbonLayer.of(popupContext);
        return DecoratedBox(
          decoration: BoxDecoration(
            color: theme.layer(level),
            border: Border.all(color: theme.borderSubtle(level)),
            boxShadow: <BoxShadow>[
              BoxShadow(
                color: theme.colors.shadow,
                blurRadius: 6,
                offset: const Offset(0, 2),
              ),
            ],
          ),
          child: Padding(
            padding: const EdgeInsets.all(CarbonSpacing.spacing02),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (final option in MarkupPen.values)
                  CarbonButton.iconOnly(
                    icon: MarkupSwatch(color: option.resolve(theme.colors)),
                    semanticLabel: option.label,
                    selected: option == widget.pen,
                    onPressed: () => _pick(option),
                  ),
              ],
            ),
          ),
        );
      },
      child: CarbonButton.iconOnly(
        icon: MarkupSwatch(color: widget.pen.resolve(colors)),
        semanticLabel: 'Pen color',
        focusNode: _triggerFocus,
        onPressed: () {
          _triggerFocus.requestFocus();
          _popup.toggle();
        },
      ),
    );
  }
}
