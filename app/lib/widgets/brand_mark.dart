import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_svg/flutter_svg.dart';

/// The Antgrid brand, in the two cuts the app shell draws.
///
/// The mark is Converge: four chevrons, one per agent, closing on a single
/// accent target. The target keeps its #D2542A on every ground; only the ink
/// flips, so each cut ships as an ink/paper pair and this widget picks by
/// [CarbonThemeData.brightness]. Paper ink on a paper surface is invisible.
///
/// Needs a scoped context (see `AbCarbonScope`): without one the theme falls
/// back to Carbon White and a dark surface gets the ink that vanishes on it.
class BrandMark extends StatelessWidget {
  /// Square mark for slots too narrow for type, such as the window title bar.
  ///
  /// Uses a tileless variant: the plated `antgrid-mark.svg` paints a #101418
  /// tile on a #09090B bar, which reads as elevation. Applies the reduction
  /// rule itself rather than making callers know it.
  const BrandMark.icon({super.key, this.height = iconHeight}) : _cut = 'mark';

  /// Mark plus wordmark, for slots with room to give it (sign-in, the auth
  /// splash).
  const BrandMark.lockup({super.key, required this.height})
    : _cut = 'mark+word';

  /// Default height of [BrandMark.icon], and its width, the mark being square.
  /// Exposed so a layout that reserves room for the mark can add it up without
  /// measuring (the window title bar's centred search box does).
  static const double iconHeight = 18;

  /// The empty space left of the first chevron in [BrandMark.lockup], in the
  /// artwork's own proportions (its viewBox is 145.33 high), so a layout can
  /// line up the drawn mark rather than its box.
  static double lockupInset(double height) => height * 15.45 / 145.33;

  /// Below this the four chevrons smear into each other and the two-agent cut
  /// reads better. Same threshold the generator tiers its rasters on
  /// (`tierFor` in `scripts/gen-brand-icons.ts`), keep them in lockstep.
  static const double _fourAgentFloor = 40;

  final double height;
  final String _cut;

  /// The asset a cut resolves to at [height] under [brightness].
  ///
  /// Public so a test can name the expected file without restating the naming
  /// scheme.
  static String assetFor(String cut, Brightness brightness, double height) {
    final base = switch (cut) {
      'mark' => height < _fourAgentFloor ? 'mark-small' : 'mark-transparent',
      _ => 'lockup',
    };
    final onLight = brightness == Brightness.light;
    return 'assets/logo/antgrid-$base${onLight ? '-light' : ''}.svg';
  }

  @override
  Widget build(BuildContext context) {
    // No colorFilter: every cut is two-tone (ink chevrons, #D2542A target) and
    // tinting would flatten it, hence a second file per cut instead.
    return SvgPicture.asset(
      assetFor(_cut, CarbonTheme.of(context).brightness, height),
      height: height,
      semanticsLabel: 'Antgrid',
    );
  }
}
