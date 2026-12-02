import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';

import '../design/ab_carbon.dart';
import '../design/widgets/ab_window_controls.dart';
import '../window/window_capabilities.dart';
import 'window_title_bar.dart';

/// Neutral splash shown while sign-in state is unknown (cold start before
/// `currentUserProvider` resolves and no cached cookie was observed). Renders
/// in the design-system theme so there's no flash to a contrasting palette.
class AuthSplash extends StatelessWidget {
  const AuthSplash({super.key});

  static const double _lockupHeight = 80;

  @override
  Widget build(BuildContext context) {
    // Only the body is a Carbon surface: the title bar is shared chrome that
    // migrates on its own, so it stays outside the scope.
    final splash = AbCarbonScope(
      child: Builder(
        builder: (scoped) {
          final t = CarbonTheme.of(scoped);
          return ColoredBox(
            color: t.colors.background,
            child: Center(
              // Ease the wordmark in and show a spinner below it: this screen
              // can hold for seconds on a cold network start, and a static
              // popped-in frame reads as frozen.
              child: TweenAnimationBuilder<double>(
                tween: Tween(begin: 0.0, end: 1.0),
                duration: CarbonMotion.resolve(
                  scoped,
                  CarbonMotion.moderate02,
                ),
                builder: (context, opacity, child) =>
                    Opacity(opacity: opacity, child: child),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    // Two-tone artwork, so a light ground gets its own file
                    // rather than a tint.
                    SvgPicture.asset(
                      t.brightness == Brightness.light
                          ? 'assets/logo/antgrid-lockup-light.svg'
                          : 'assets/logo/antgrid-lockup.svg',
                      height: _lockupHeight,
                      semanticsLabel: 'Antgrid',
                    ),
                    const SizedBox(height: CarbonSpacing.spacing05),
                    const CarbonLoading(size: CarbonLoadingSize.small),
                  ],
                ),
              ),
            ),
          );
        },
      ),
    );
    if (!appOwnsWindowChrome) return splash;
    // The OS bar is already hidden by the time the first frame lands, so even
    // this pre-auth screen needs somewhere to drag from and a close button —
    // resolving the session can stall on a slow network. Bare chrome only: the
    // data-bearing contents watch project providers that have no meaning before
    // sign-in resolves.
    return Scaffold(
      body: Column(
        children: [
          const WindowTitleBar(
            child: Row(children: [Spacer(), AbWindowControls()]),
          ),
          Expanded(child: splash),
        ],
      ),
    );
  }
}
