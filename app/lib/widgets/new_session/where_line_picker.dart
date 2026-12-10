import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/widgets.dart';

import '../dashed_rule.dart';
import '../picker_popup.dart';

/// Wide enough for a machine name and its second line; the popup grows to its
/// widest row up to [_popupMaxWidth].
const double _popupMinWidth = CarbonSpacing.spacing13 * 2;
const double _popupMaxWidth = CarbonSpacing.spacing13 * 3;

/// One value of the New Session "where" line (project, machine, branch): the
/// current value as mono text over a dashed rule, opening a [PickerPopup].
///
/// The dashed rule says "a default you can change", where a filled button
/// would read as a command. The trigger lays out at its content width, takes
/// a loose or unbounded width from its slot, and ellipsizes the label rather
/// than overflowing, so the composer can seat it in a flexible row.
class WhereLinePicker<T> extends StatefulWidget {
  const WhereLinePicker({
    super.key,
    required this.icon,
    required this.label,
    required this.field,
    required this.sections,
    required this.onSelected,
    this.filterPlaceholder,
    this.filter,
    this.footer = const [],
    this.onFooter,
    this.enabled = true,
    this.attention = false,
    this.onOpenChanged,
    this.loading = false,
    this.errorText,
    this.emptyText,
    this.popupMinWidth,
  });

  final CarbonIcons icon;

  /// The current value, drawn on the trigger.
  final String label;

  /// What the value is for; with [label] it names the trigger for assistive
  /// technology ("Project: antgrid").
  final String field;
  final List<PickerPopupSection<T>> sections;
  final ValueChanged<T> onSelected;
  final String? filterPlaceholder;
  final PickerPopupFilter<T>? filter;
  final List<PickerPopupRow<Object?>> footer;
  final ValueChanged<Object?>? onFooter;
  final bool enabled;

  /// Tints the glyph to draw the eye to a value that still needs a choice.
  final bool attention;

  /// Hosts gate expensive reads (capability cards, adverts) on this, so a
  /// composer that is merely on screen never dials a machine.
  final ValueChanged<bool>? onOpenChanged;
  final bool loading;
  final String? errorText;
  final String? emptyText;
  final double? popupMinWidth;

  @override
  State<WhereLinePicker<T>> createState() => _WhereLinePickerState<T>();
}

class _WhereLinePickerState<T> extends State<WhereLinePicker<T>> {
  final _controller = CarbonPopupController();
  final _focus = FocusNode(debugLabel: 'Where line picker');

  @override
  void initState() {
    super.initState();
    _controller.addListener(_onController);
  }

  @override
  void didUpdateWidget(WhereLinePicker<T> oldWidget) {
    super.didUpdateWidget(oldWidget);
    // A frozen row must not leave a menu hanging open under it.
    if (!widget.enabled && _controller.isOpen) _controller.close();
  }

  @override
  void dispose() {
    _controller.removeListener(_onController);
    _controller.dispose();
    _focus.dispose();
    super.dispose();
  }

  void _onController() {
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final t = CarbonTheme.of(context);
    final level = CarbonLayer.of(context);
    final open = _controller.isOpen;
    final enabled = widget.enabled;
    final iconColor = !enabled
        ? t.colors.iconDisabled
        : widget.attention
        ? t.colors.iconInteractive
        : t.colors.iconSecondary;
    final textColor = enabled ? t.colors.textPrimary : t.colors.textDisabled;

    final trigger = CarbonInteraction(
      focusNode: _focus,
      onPressed: enabled ? _controller.toggle : null,
      // The popup restores focus to whatever held it at open; without this a
      // pointer open sends it back to the prompt rather than the trigger.
      requestFocusOnTap: true,
      label: '${widget.field}: ${widget.label}',
      expanded: open,
      excludeChildSemantics: true,
      builder: (context, state, _) => CarbonFocusRing(
        visible: state.focusVisible,
        child: ConstrainedBox(
          constraints: BoxConstraints(minHeight: t.minTarget),
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: !enabled
                  ? null
                  : state.pressed
                  ? t.layerActive(level)
                  : (state.hovered || open)
                  ? t.layerHover(level)
                  : null,
            ),
            child: Padding(
              padding: const EdgeInsets.symmetric(
                horizontal: CarbonSpacing.spacing03,
              ),
              child: Center(
                widthFactor: 1,
                heightFactor: 1,
                child: DashedUnderline(
                  color: enabled
                      ? t.borderStrong(level)
                      : t.colors.borderDisabled,
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    spacing: CarbonSpacing.spacing03,
                    children: [
                      CarbonIcon(widget.icon, color: iconColor),
                      Flexible(
                        child: Text(
                          widget.label,
                          maxLines: 1,
                          softWrap: false,
                          overflow: TextOverflow.ellipsis,
                          style: t.typography.code.copyWith(color: textColor),
                        ),
                      ),
                      AnimatedRotation(
                        turns: open ? 0.5 : 0,
                        duration: CarbonMotion.resolve(
                          context,
                          CarbonMotion.fast02,
                        ),
                        curve: CarbonMotion.standard,
                        child: CarbonIcon(
                          CarbonIcons.chevronDown,
                          color: iconColor,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );

    return PickerPopup<T>(
      controller: _controller,
      sections: widget.sections,
      onSelected: widget.onSelected,
      filterPlaceholder: widget.filterPlaceholder,
      filter: widget.filter,
      footer: widget.footer,
      onFooter: widget.onFooter,
      loading: widget.loading,
      errorText: widget.errorText,
      emptyText: widget.emptyText,
      minWidth: widget.popupMinWidth ?? _popupMinWidth,
      maxWidth: _popupMaxWidth,
      onOpenChanged: widget.onOpenChanged,
      semanticLabel: widget.field,
      child: trigger,
    );
  }
}
