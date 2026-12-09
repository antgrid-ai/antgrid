import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/widgets.dart';

import '../needs_you_card.dart' show needsYouStateLine;

/// The 20px heading role: `title` on compact density, where `headingLarge` is
/// only 16, and `headingLarge` on touch, where `title` would be 28.
TextStyle launchPadHeadingStyle(CarbonThemeData t) =>
    t.density == CarbonDensity.touch
        ? t.typography.headingLarge
        : t.typography.title;

double _lineHeight(TextStyle style, TextScaler scaler) =>
    scaler.scale(style.fontSize!) * (style.height ?? 1);

/// Height of [LaunchPadHeader]: two single lines and the gap between them.
///
/// Derived from the theme alone so the launch pad can place the composer from
/// it without measuring anything that depends on the cards below.
double launchPadHeaderExtent(
  CarbonThemeData t, {
  TextScaler textScaler = TextScaler.noScaling,
}) =>
    _lineHeight(launchPadHeadingStyle(t), textScaler) +
    CarbonSpacing.spacing03 +
    _lineHeight(t.typography.body, textScaler);

/// The launch pad's heading and one-line state summary.
///
/// Both lines stay single and ellipsised so the header is the same height in
/// every state, which is what lets the composer sit at a fixed y.
class LaunchPadHeader extends StatelessWidget {
  const LaunchPadHeader({super.key, required this.needsYouCount});

  final int needsYouCount;

  @override
  Widget build(BuildContext context) {
    final t = CarbonTheme.of(context);
    final scaler = MediaQuery.textScalerOf(context);
    return SizedBox(
      height: launchPadHeaderExtent(t, textScaler: scaler),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'What should an agent work on?',
            style: launchPadHeadingStyle(t).copyWith(color: t.colors.textPrimary),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          const SizedBox(height: CarbonSpacing.spacing03),
          Text(
            needsYouStateLine(needsYouCount),
            style: t.typography.body.copyWith(color: t.colors.textSecondary),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
        ],
      ),
    );
  }
}
