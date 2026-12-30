import 'dart:async';

import 'package:flutter/widgets.dart';

/// The low-rate time source shared by looping indicators.
///
/// Flutter's desktop embedders redraw the whole window for every frame, so even
/// a 16px spinner costs a full-window raster each time it moves. An indicator
/// that can stay on screen for minutes follows this clock instead of its own
/// ticker: however many are visible, they share the same few frames a second.
///
/// The timer runs only while something listens and the app is visible. A
/// listener must detach itself under a disabled `TickerMode` or reduced motion,
/// which this clock cannot see.
class CarbonIndicatorClock extends ValueNotifier<Duration>
    with WidgetsBindingObserver {
  CarbonIndicatorClock._() : super(Duration.zero);

  static final CarbonIndicatorClock instance = CarbonIndicatorClock._();

  /// Time between updates.
  static const Duration interval = Duration(milliseconds: 100);

  Timer? _timer;

  @override
  void addListener(VoidCallback listener) {
    final first = !hasListeners;
    super.addListener(listener);
    if (first) {
      WidgetsBinding.instance.addObserver(this);
      _syncTimer(WidgetsBinding.instance.lifecycleState);
    }
  }

  @override
  void removeListener(VoidCallback listener) {
    super.removeListener(listener);
    if (!hasListeners) {
      _stopTimer();
      WidgetsBinding.instance.removeObserver(this);
      value = Duration.zero;
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) => _syncTimer(state);

  void _syncTimer(AppLifecycleState? state) {
    final visible = switch (state) {
      null || AppLifecycleState.resumed || AppLifecycleState.inactive => true,
      _ => false,
    };
    if (!visible) {
      _stopTimer();
      return;
    }
    _timer ??= Timer.periodic(interval, (timer) {
      value = interval * timer.tick;
    });
  }

  void _stopTimer() {
    _timer?.cancel();
    _timer = null;
  }
}
