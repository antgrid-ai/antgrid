import 'dart:math' as math;

import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/widgets.dart';

/// The phone composers' one-line summary of their settings: a single
/// full-height target that opens a sheet laying every setting out, shared so
/// the launch pad and the chat composer stay one design.
class ComposerSummaryButton extends StatelessWidget {
  const ComposerSummaryButton({
    super.key,
    required this.label,
    required this.onPressed,
    required this.child,
    this.requestFocusOnTap = false,
  });

  /// The whole summary for screen readers; the visible line is abbreviated.
  final String label;
  final VoidCallback onPressed;
  final bool requestFocusOnTap;
  final Widget child;

  /// Secondary metadata, not a control label: the label role keeps a long
  /// name from crowding the rest of the line out.
  static TextStyle textStyle(CarbonThemeData t) =>
      t.typography.label.copyWith(color: t.colors.textSecondary);

  @override
  Widget build(BuildContext context) {
    final t = CarbonTheme.of(context);
    final c = t.colors;
    return CarbonInteraction(
      onPressed: onPressed,
      requestFocusOnTap: requestFocusOnTap,
      label: label,
      excludeChildSemantics: true,
      builder: (context, state, _) => CarbonFocusRing(
        visible: state.focusVisible,
        child: ColoredBox(
          color: state.pressed
              ? c.backgroundActive
              : state.hovered
              ? c.backgroundHover
              : const Color(0x00000000),
          child: ConstrainedBox(
            constraints: BoxConstraints(minHeight: t.minTarget),
            child: Padding(
              padding: const EdgeInsets.symmetric(
                horizontal: CarbonSpacing.spacing03,
              ),
              child: child,
            ),
          ),
        ),
      ),
    );
  }
}

/// The label column width for a summary's sheet. Sized from the labels, not a
/// constant: the body face and the user's text scale both change how wide a
/// label is, and a fixed column clipped the longest. Pass every label the
/// sheet can show, not only those on screen, so the column does not jump as
/// rows come and go.
double composerSheetLabelWidth(BuildContext context, Iterable<String> labels) {
  final style = CarbonTheme.of(context).typography.body;
  var width = CarbonSpacing.spacing11 + CarbonSpacing.spacing05;
  for (final label in labels) {
    width = math.max(
      width,
      measureTextWidth(context, label, style).ceilToDouble(),
    );
  }
  return width;
}

/// One labelled row of a summary's sheet.
class ComposerSheetRow extends StatelessWidget {
  const ComposerSheetRow({
    super.key,
    required this.label,
    required this.labelWidth,
    required this.trigger,
  });

  final String label;
  final double labelWidth;
  final Widget trigger;

  @override
  Widget build(BuildContext context) {
    final t = CarbonTheme.of(context);
    return ConstrainedBox(
      constraints: BoxConstraints(minHeight: t.minTarget),
      child: Row(
        children: [
          SizedBox(
            width: labelWidth,
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: t.typography.body.copyWith(color: t.colors.textSecondary),
            ),
          ),
          Expanded(
            child: Align(
              alignment: AlignmentDirectional.centerStart,
              child: trigger,
            ),
          ),
        ],
      ),
    );
  }
}

/// [text]'s single-line width in [style] at the user's text scale.
double measureTextWidth(BuildContext context, String text, TextStyle style) {
  final painter = TextPainter(
    text: TextSpan(text: text, style: style),
    textDirection: Directionality.of(context),
    textScaler: MediaQuery.textScalerOf(context),
    maxLines: 1,
  )..layout();
  final width = painter.width;
  painter.dispose();
  return width;
}
