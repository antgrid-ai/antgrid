import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/widgets.dart';

/// One option of a single-choice setting, drawn as a Carbon selectable tile.
///
/// Each tile is its own tab stop and announces whether it is selected, so a
/// choice is never carried by the border colour alone: the selected tile also
/// carries a check mark. [preview] is painted above the label.
///
/// By default the tile is a fixed 148 wide on the first layer. [expand] fills
/// the available width instead, and [layerRelative] takes its fill from the
/// ambient [CarbonLayer] so the tile reads on a panel that is not layer 1.
class CarbonChoiceTile extends StatelessWidget {
  const CarbonChoiceTile({
    super.key,
    required this.label,
    required this.selected,
    required this.onPressed,
    this.detail,
    this.description,
    this.preview,
    this.expand = false,
    this.layerRelative = false,
    this.focusNode,
    this.onHoverChange,
    this.onFocusChange,
  });

  final String label;

  /// A monospace line under the label, for a value such as a font name.
  final String? detail;

  /// A sans helper line under the label that explains the option.
  final String? description;
  final bool selected;

  /// Null disables the tile.
  final VoidCallback? onPressed;
  final Widget? preview;
  final bool expand;
  final bool layerRelative;
  final FocusNode? focusNode;
  final ValueChanged<bool>? onHoverChange;
  final ValueChanged<bool>? onFocusChange;

  static const double _width = 148;

  @override
  Widget build(BuildContext context) {
    final t = CarbonTheme.of(context);
    final c = t.colors;
    final level = layerRelative ? CarbonLayer.of(context) : 1;
    final desc = description;
    return CarbonInteraction(
      onPressed: onPressed,
      label: desc == null ? label : '$label. $desc',
      selected: selected,
      inMutuallyExclusiveGroup: true,
      excludeChildSemantics: true,
      focusNode: focusNode,
      onHoverChange: onHoverChange,
      onFocusChange: onFocusChange,
      builder: (context, state, _) {
        // DecoratedBox paints its border over the child rather than insetting
        // it, so the thicker selected rule needs no padding compensation.
        final border = selected ? 2.0 : 1.0;
        return CarbonFocusRing(
          visible: state.focusVisible,
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: state.hovered ? t.layerHover(level) : t.layer(level),
              border: Border.all(
                color: selected ? c.borderInverse : c.borderTile01,
                width: border,
              ),
            ),
            child: ConstrainedBox(
              constraints: BoxConstraints(
                minWidth: expand ? 0 : _width,
                maxWidth: expand ? double.infinity : _width,
                minHeight: t.minTarget,
              ),
              child: Padding(
                padding: const EdgeInsets.all(CarbonSpacing.spacing04),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (preview case final p?) ...[
                      p,
                      const SizedBox(height: CarbonSpacing.spacing03),
                    ],
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Expanded(
                          child: Text(
                            label,
                            style: t.typography.control.copyWith(
                              color: c.textPrimary,
                              fontWeight: selected
                                  ? FontWeight.w600
                                  : FontWeight.w400,
                            ),
                          ),
                        ),
                        // The slot is held when unselected so selecting a
                        // tile never re-wraps its label or changes its height.
                        Visibility.maintain(
                          visible: selected,
                          child: CarbonIcon(
                            CarbonIcons.checkmarkFilled,
                            size: 16,
                            color: c.iconPrimary,
                          ),
                        ),
                      ],
                    ),
                    if (desc != null) ...[
                      const SizedBox(height: CarbonSpacing.spacing01),
                      Text(
                        desc,
                        style: t.typography.helper.copyWith(
                          color: c.textSecondary,
                        ),
                      ),
                    ],
                    if (detail != null) ...[
                      const SizedBox(height: CarbonSpacing.spacing01),
                      Text(
                        detail!,
                        style: t.typography.code.copyWith(
                          color: c.textSecondary,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }
}
