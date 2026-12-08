import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/widgets.dart';

import '../design/ab_carbon.dart';

/// A Carbon pane's own backdrop. The surface scopes Carbon itself so a caller
/// outside any [CarbonTheme] gets the right background, and the Antgrid chrome
/// around it stays out of Carbon's reach. A surface that already owns its
/// scope (the terminal wrapper) nests this harmlessly.
class CarbonPaneSurface extends StatelessWidget {
  const CarbonPaneSurface({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) => AbCarbonScope(
    child: Builder(
      builder: (context) => ColoredBox(
        color: CarbonTheme.of(context).colors.background,
        child: child,
      ),
    ),
  );
}

/// A wait with nothing to show yet, centred in the pane.
class CarbonPaneWait extends StatelessWidget {
  const CarbonPaneWait({super.key, required this.message});

  final String message;

  @override
  Widget build(BuildContext context) => CarbonPaneSurface(
    child: SizedBox.expand(
      child: Center(
        child: CarbonLoading(size: CarbonLoadingSize.small, message: message),
      ),
    ),
  );
}
