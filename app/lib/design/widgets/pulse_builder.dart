import 'package:carbon_flutter/carbon_flutter.dart' show CarbonIndicatorClock;
import 'package:flutter/widgets.dart';

/// A bounded-rate breathing animation shared by small activity indicators.
class PulseBuilder extends StatelessWidget {
  const PulseBuilder({
    super.key,
    required this.builder,
    this.child,
    this.halfCycle = const Duration(milliseconds: 900),
    this.restingValue = 1,
  }) : assert(restingValue >= 0 && restingValue <= 1);

  final ValueWidgetBuilder<double> builder;
  final Widget? child;
  final Duration halfCycle;
  final double restingValue;

  @override
  Widget build(BuildContext context) {
    assert(halfCycle > Duration.zero);
    final animate =
        !MediaQuery.disableAnimationsOf(context) &&
        TickerMode.valuesOf(context).enabled;
    // Scale and color changes must not repaint a surrounding row or workspace.
    return RepaintBoundary(
      child: ValueListenableBuilder<Duration>(
        valueListenable: animate
            ? CarbonIndicatorClock.instance
            : const AlwaysStoppedAnimation(Duration.zero),
        builder: (context, elapsed, child) {
          final phase = animate
              ? (elapsed.inMicroseconds % (halfCycle.inMicroseconds * 2)) /
                    halfCycle.inMicroseconds
              : restingValue;
          final value = phase <= 1 ? phase : 2 - phase;
          return builder(context, Curves.easeInOut.transform(value), child);
        },
        child: child,
      ),
    );
  }
}
