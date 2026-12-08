import 'package:flutter/foundation.dart';

import 'package:carbon_flutter/carbon_flutter.dart';

/// Whether the app draws its own title bar (the OS bar is hidden).
///
/// Linux is excluded deliberately: `gtk_window_set_decorated(false)` is inert in
/// GTK 3's Wayland backend, so hiding the OS bar there can leave two stacked
/// bars. Linux ships `TitleBarStyle.normal` until the custom path is verified on
/// real X11 and Wayland hardware — flip this predicate to change that.
bool get appOwnsWindowChrome {
  if (kIsWeb) return false;
  return switch (defaultTargetPlatform) {
    TargetPlatform.windows || TargetPlatform.macOS => true,
    _ => false,
  };
}

/// Whether we paint minimize/maximize/close ourselves.
///
/// macOS keeps its real `NSWindow` traffic lights — hover glyphs, Option-click
/// zoom, and long-press tiling all come free and cannot be reproduced.
bool get paintsWindowControls {
  if (kIsWeb) return false;
  return defaultTargetPlatform == TargetPlatform.windows;
}

/// Left padding reserved so bar content clears the macOS traffic lights, which
/// AppKit positions in window coordinates and which float above Flutter content.
///
/// Empirical: `getTitleBarHeight()` returns height only, and there is no API for
/// the button group's width.
double get titleBarLeftInset {
  if (kIsWeb) return 0;
  return defaultTargetPlatform == TargetPlatform.macOS ? 78.0 : 0.0;
}

/// Sized off the search field it centres: a small Carbon field with a
/// symmetric [CarbonSpacing.spacing02] margin top and bottom, so the bar shows
/// visibly dark above and below the field instead of the field filling it.
double get titleBarHeight =>
    CarbonFieldSize.small.height + CarbonSpacing.spacing02 * 2;
