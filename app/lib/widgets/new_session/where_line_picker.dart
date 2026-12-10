import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/widgets.dart';

import '../picker_popup.dart';
import 'context_picker.dart';

/// Wide enough for a machine name and its second line; the popup grows to its
/// widest row up to [_popupMaxWidth].
const double _popupMinWidth = CarbonSpacing.spacing13 * 2;
const double _popupMaxWidth = CarbonSpacing.spacing13 * 3;

/// One value of the New Session "where" line (project, machine, branch): a
/// neutral ghost menu button naming the current value, opening a
/// [PickerPopup].
///
/// It is drawn exactly as the composer's agent and mode pickers are, so the
/// whole composer has one kind of picker. The trigger lays out at its content
/// width, takes a loose or unbounded width from its slot, and ellipsizes the
/// label rather than overflowing, so the composer can seat it in a flexible
/// row.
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
    this.actions = const [],
    this.onAction,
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
  final List<PickerPopupRow<Object?>> actions;
  final ValueChanged<Object?>? onAction;
  final bool enabled;

  /// Draws the label and glyph in the link colour, for a value that still
  /// needs a choice.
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
    final open = _controller.isOpen;
    final enabled = widget.enabled;
    // A value still to choose reads as a link: blue label and glyph.
    final attention = enabled && widget.attention;

    final name = '${widget.field}: ${widget.label}';
    final onPressed = enabled ? _controller.toggle : null;
    final glyph = CarbonIcon(
      widget.icon,
      color: attention ? t.colors.linkPrimary : null,
    );

    final full = CarbonButton(
      label: widget.label,
      semanticLabel: name,
      kind: CarbonButtonKind.ghost,
      neutral: !attention,
      maxLines: 1,
      focusNode: _focus,
      expanded: open,
      leading: glyph,
      icon: AnimatedRotation(
        turns: open ? 0.5 : 0,
        duration: CarbonMotion.resolve(context, CarbonMotion.fast02),
        curve: CarbonMotion.standard,
        child: const CarbonIcon(CarbonIcons.chevronDown),
      ),
      onPressed: onPressed,
    );

    // Too narrow to name the value: shed to the glyph, as the agent and mode
    // pickers do, and scale that down rather than overflow a tighter slot.
    final trigger = LayoutBuilder(
      builder: (context, constraints) {
        final width = constraints.maxWidth;
        if (!width.isFinite || width >= contextPickerFullMinWidth(t)) {
          return full;
        }
        final glyphOnly = CarbonButton.iconOnly(
          icon: glyph,
          semanticLabel: name,
          focusNode: _focus,
          expanded: open,
          onPressed: onPressed,
        );
        if (width >= contextPickerGlyphWidth(t)) return glyphOnly;
        return SizedBox(
          width: width,
          height: t.controlHeight,
          child: FittedBox(fit: BoxFit.scaleDown, child: glyphOnly),
        );
      },
    );

    return PickerPopup<T>(
      controller: _controller,
      sections: widget.sections,
      onSelected: widget.onSelected,
      filterPlaceholder: widget.filterPlaceholder,
      filter: widget.filter,
      actions: widget.actions,
      onAction: widget.onAction,
      loading: widget.loading,
      errorText: widget.errorText,
      emptyText: widget.emptyText,
      minWidth: widget.popupMinWidth ?? _popupMinWidth,
      maxWidth: _popupMaxWidth,
      onOpenChanged: widget.onOpenChanged,
      semanticLabel: widget.field,
      // A pointer open leaves focus on the prompt; close returns it here.
      restoreFocus: _focus,
      child: trigger,
    );
  }
}
