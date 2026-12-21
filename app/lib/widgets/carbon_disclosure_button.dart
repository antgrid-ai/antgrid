import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/widgets.dart';

/// A show/hide toggle: a neutral ghost button whose chevron points down while
/// what it reveals is hidden and up while it shows. The chevron and the
/// announced expanded state both come from [open], so they cannot disagree.
///
/// Flush with the text above it by default, so its label lines up with the
/// content it opens; pass `flushStart: false` when something precedes it in
/// the same row. Only for use inside an `AbCarbonScope`.
class CarbonDisclosureButton extends StatelessWidget {
  const CarbonDisclosureButton({
    super.key,
    required this.label,
    required this.open,
    required this.onPressed,
    this.size,
    this.flushStart = true,
  });

  final String label;
  final bool open;
  final VoidCallback? onPressed;
  final CarbonButtonSize? size;
  final bool flushStart;

  @override
  Widget build(BuildContext context) => CarbonButton(
    label: label,
    kind: CarbonButtonKind.ghost,
    neutral: true,
    flushStart: flushStart,
    size: size,
    icon: CarbonIcon(open ? CarbonIcons.chevronUp : CarbonIcons.chevronDown),
    expanded: open,
    onPressed: onPressed,
  );
}
