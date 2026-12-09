import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/widgets.dart';

/// Presents a [CarbonModal] as a sheet: full width, docked to the bottom edge
/// and sliding up, for the phone where a centred dialog wastes the width.
class CarbonBottomSheetPresentation extends CarbonModalPresentation {
  const CarbonBottomSheetPresentation({this.maxHeightFraction = 0.85});

  /// The tallest the sheet grows, as a share of the viewport height; the
  /// modal's body scrolls beyond it.
  final double maxHeightFraction;

  @override
  Widget build(
    BuildContext context,
    Animation<double> animation,
    Widget modal,
  ) {
    final media = MediaQuery.of(context);
    // The larger of the keyboard inset and the bottom safe area pads the
    // sheet: the keyboard already covers the gesture bar, so the two do not
    // stack, and a sheet with a field stays above the keyboard.
    final bottom = media.viewInsets.bottom > media.padding.bottom
        ? media.viewInsets.bottom
        : media.padding.bottom;
    final maxHeight = (media.size.height - media.viewInsets.bottom) *
        maxHeightFraction;
    final child = ConstrainedBox(
      constraints: BoxConstraints(
        maxWidth: media.size.width,
        maxHeight: maxHeight,
      ),
      child: CarbonModalFrame(fullScreen: false, child: modal),
    );
    return Padding(
      padding: EdgeInsets.only(bottom: bottom),
      child: Align(
        alignment: AlignmentDirectional.bottomCenter,
        child: CarbonMotion.reduced(context)
            ? child
            : SlideTransition(
                position: Tween<Offset>(
                  begin: const Offset(0, 1),
                  end: Offset.zero,
                ).animate(
                  CurvedAnimation(
                    parent: animation,
                    curve: const Cubic(0, 0, 0.3, 1),
                    reverseCurve: const Cubic(0.4, 0.14, 1, 1),
                  ),
                ),
                child: child,
              ),
      ),
    );
  }

  @override
  bool operator ==(Object other) =>
      other is CarbonBottomSheetPresentation &&
      other.maxHeightFraction == maxHeightFraction;

  @override
  int get hashCode => maxHeightFraction.hashCode;
}
