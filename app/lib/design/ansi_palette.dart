/// ANSI palettes tuned for Antgrid's terminal backgrounds.
///
/// The renderer enforces a 4.5:1 minimum contrast floor per cell, which alone
/// makes stock Campbell readable — but the floor sees one color at a time and
/// only moves lightness, so any two colors that both fail get pushed into the
/// same lightness band. On Campbell that collapsed normal/bright pairs: black
/// and bright-black rendered as the *identical* value on every dark ground,
/// and blue/bright-blue landed 2.2 apart in Lab (below the ~2.3 just-noticeable
/// threshold). TUIs use that distinction as a semantic channel, so losing it
/// costs real information.
///
/// A palette can satisfy the joint constraint the floor structurally cannot:
/// pick 16 colors that already clear the floor *and* stay separated. These are
/// derived by holding each Campbell color's hue and saturation and solving for
/// lightness against three bounds simultaneously:
///
///  - >= 4.5:1 on the Carbon theme background the set serves;
///  - <= 15:1 on a dark one — past roughly that, high-luminance glyphs bloom
///    into the surround;
///  - >= 12 Lab distance between each normal/bright pair.
///
/// Hence one set per Carbon theme: Gray 90 and Gray 10 sit close enough to the
/// middle that the Gray 100 and White sets fall to about 4:1 on them.
///
/// The floor stays on regardless. TUIs paint their own cell backgrounds, and no
/// static palette can guarantee contrast against an arbitrary one; a tuned
/// palette only means the floor rarely fires against the *default* background,
/// which is exactly the case where it fired uniformly and did the damage above.
library;

import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/widgets.dart';
import 'package:ghostty_vte_flutter/ghostty_vte_flutter.dart';

/// ANSI colors for Carbon Gray 100 (#161616).
const List<Color> kAnsiDark = <Color>[
  // Index 0 keeps Campbell's near-black and is exempt from the floor solve: it
  // is the canonical *background* color (status bars, reverse video), and
  // lifting it to a readable gray would wreck every TUI that fills a bar with
  // it. Black-as-foreground stays the renderer floor's job — which means it
  // still converges on bright-black. That collision is inherent to a 16-color
  // palette serving both roles, not something a different value here fixes.
  Color(0xFF0C0C0C), // black
  Color(0xFFF03E4D), // red
  Color(0xFF13A10E), // green
  Color(0xFFC19C00), // yellow
  Color(0xFF4C7AFF), // blue
  Color(0xFFCE42E2), // magenta
  Color(0xFF3A96DD), // cyan
  Color(0xFFCCCCCC), // white
  Color(0xFF838383), // bright black
  Color(0xFFE8525F), // bright red
  Color(0xFF16C60C), // bright green
  Color(0xFFF4E661), // bright yellow
  Color(0xFF568BFF), // bright blue
  Color(0xFFED00D0), // bright magenta
  Color(0xFF61D6D6), // bright cyan
  // The ceiling binds here: Campbell's #F2F2F2 reads 18.8:1 on onyx and 16.5:1
  // on slate. Pulling it under 15:1 leaves only ~8 Lab from white above, short
  // of the 12 the other pairs hold. White cannot follow it down without
  // diverging from the default foreground, which Campbell defines as the same
  // color. Squeezed on purpose; bright-white vs white is subtle in most schemes.
  Color(0xFFE3E3E3), // bright white
];

/// Default foreground for [kAnsiDark] — Campbell's own, which is also index 7.
/// Keep the two in lockstep: unstyled text and SGR 37 rendering at different
/// brightnesses reads as a bug.
const Color kAnsiForegroundDark = Color(0xFFCCCCCC);

/// ANSI colors for Carbon White (#FFFFFF).
///
/// Roles invert. On a light background indices 7 and 15 are the canonical
/// backgrounds, so they keep Campbell's values and are exempt from the floor
/// the way index 0 is on dark; everything else darkens to meet it. Bright
/// variants sit *lighter* than their normal counterparts here — lower contrast
/// against a pale background is what "bright" has to mean — which is why the
/// bright yellows and cyans read as olive and teal rather than as tints.
///
/// No ceiling applies: halation is a light-on-dark effect.
const List<Color> kAnsiLight = <Color>[
  Color(0xFF0C0C0C), // black
  Color(0xFFB90E1D), // red
  Color(0xFF0D6F0A), // green
  Color(0xFF725C00), // yellow
  Color(0xFF0037DA), // blue
  Color(0xFF881798), // magenta
  Color(0xFF2078BB), // cyan
  Color(0xFFCCCCCC), // white
  Color(0xFF737373), // bright black
  Color(0xFFE21E30), // bright red
  Color(0xFF0F8608), // bright green
  Color(0xFF807509), // bright yellow
  Color(0xFF2367FF), // bright blue
  Color(0xFFB4009E), // bright magenta
  Color(0xFF218080), // bright cyan
  Color(0xFFF2F2F2), // bright white
];

/// Default foreground for [kAnsiLight]. Not index 7 — on a light background the
/// white-as-background exemption above means index 7 is unreadable as text.
const Color kAnsiForegroundLight = Color(0xFF1F2124);

/// ANSI colors for Carbon Gray 90 (#262626): [kAnsiDark] lifted until every
/// color but index 0 clears the floor there, with the same exemptions.
const List<Color> kAnsiGray90 = <Color>[
  Color(0xFF0C0C0C), // black
  Color(0xFFF25965), // red
  Color(0xFF13A50E), // green
  Color(0xFFC19C00), // yellow
  Color(0xFF5E88FF), // blue
  Color(0xFFD45AE6), // magenta
  Color(0xFF3A96DD), // cyan
  Color(0xFFCCCCCC), // white
  Color(0xFF8E8E8E), // bright black
  Color(0xFFEC6D77), // bright red
  Color(0xFF16C60C), // bright green
  Color(0xFFF4E661), // bright yellow
  Color(0xFF6A99FF), // bright blue
  Color(0xFFFF0BE1), // bright magenta
  Color(0xFF61D6D6), // bright cyan
  Color(0xFFE3E3E3), // bright white
];

/// ANSI colors for Carbon Gray 10 (#F4F4F4): [kAnsiLight] darkened until every
/// color but indices 7 and 15 clears the floor there. Where a bright twin had
/// to darken, its normal one darkened too, so the bright stays the paler one.
const List<Color> kAnsiGray10 = <Color>[
  Color(0xFF0C0C0C), // black
  Color(0xFFB20D1C), // red
  Color(0xFF0D6B0A), // green
  Color(0xFF6D5800), // yellow
  Color(0xFF0037DA), // blue
  Color(0xFF881798), // magenta
  Color(0xFF1F72B2), // cyan
  Color(0xFFCCCCCC), // white
  Color(0xFF6E6E6E), // bright black
  Color(0xFFD81C2D), // bright red
  Color(0xFF0E8008), // bright green
  Color(0xFF7A7009), // bright yellow
  Color(0xFF185FFF), // bright blue
  Color(0xFFB4009E), // bright magenta
  Color(0xFF207A7A), // bright cyan
  Color(0xFFF2F2F2), // bright white
];

const GhosttyTerminalPalette kAnsiPaletteDark = GhosttyTerminalPalette(
  ansi: kAnsiDark,
);
const GhosttyTerminalPalette kAnsiPaletteGray90 = GhosttyTerminalPalette(
  ansi: kAnsiGray90,
);
const GhosttyTerminalPalette kAnsiPaletteLight = GhosttyTerminalPalette(
  ansi: kAnsiLight,
);
const GhosttyTerminalPalette kAnsiPaletteGray10 = GhosttyTerminalPalette(
  ansi: kAnsiGray10,
);

/// The ANSI palette tuned for [scheme]'s background.
GhosttyTerminalPalette ansiPaletteFor(CarbonThemeScheme scheme) =>
    switch (scheme) {
      CarbonThemeScheme.white => kAnsiPaletteLight,
      CarbonThemeScheme.gray10 => kAnsiPaletteGray10,
      CarbonThemeScheme.gray90 => kAnsiPaletteGray90,
      CarbonThemeScheme.gray100 => kAnsiPaletteDark,
    };

/// The default terminal foreground to pair with [ansiPaletteFor]'s result.
Color ansiForegroundFor(CarbonThemeScheme scheme) =>
    scheme.brightness == Brightness.light
    ? kAnsiForegroundLight
    : kAnsiForegroundDark;

/// Every colour the terminal grid paints with, resolved once so the live pane,
/// its underlay, the letterboxes and the scrollback reader share one ground.
/// Separately resolved fills show up as a strip or a flip when scrolling into
/// history.
@immutable
class TerminalColors {
  const TerminalColors({
    required this.background,
    required this.foreground,
    required this.palette,
    required this.cursor,
    required this.unfocusedCursor,
    required this.selection,
    required this.hyperlink,
    required this.scrollbarThumb,
  });

  /// The terminal is part of the Carbon theme: its ground, cursor, selection
  /// and links come from the theme and accent, and the ANSI set is the
  /// one tuned for the theme's background.
  factory TerminalColors.carbon(CarbonThemeData theme) {
    final c = theme.colors;
    return TerminalColors(
      background: c.background,
      foreground: ansiForegroundFor(theme.scheme),
      palette: ansiPaletteFor(theme.scheme),
      cursor: c.textPrimary,
      unfocusedCursor: c.textSecondary,
      selection: c.highlight,
      hyperlink: c.linkPrimary,
      scrollbarThumb: c.borderStrong01,
    );
  }

  final Color background;
  final Color foreground;
  final GhosttyTerminalPalette palette;
  final Color cursor;
  final Color unfocusedCursor;
  final Color selection;
  final Color hyperlink;
  final Color scrollbarThumb;

  @override
  bool operator ==(Object other) =>
      other is TerminalColors &&
      other.background == background &&
      other.foreground == foreground &&
      identical(other.palette, palette) &&
      other.cursor == cursor &&
      other.unfocusedCursor == unfocusedCursor &&
      other.selection == selection &&
      other.hyperlink == hyperlink &&
      other.scrollbarThumb == scrollbarThumb;

  @override
  int get hashCode => Object.hash(
    background,
    foreground,
    identityHashCode(palette),
    cursor,
    unfocusedCursor,
    selection,
    hyperlink,
    scrollbarThumb,
  );
}

/// Resolves [TerminalColors] below an `AbCarbonScope`.
///
/// Kept free of any provider read so it can sit beneath the scope, where
/// `CarbonTheme.of` sees the real theme and the caller's own context does not.
class TerminalColorsBuilder extends StatelessWidget {
  const TerminalColorsBuilder({super.key, required this.builder});

  final Widget Function(BuildContext context, TerminalColors colors) builder;

  @override
  Widget build(BuildContext context) =>
      builder(context, TerminalColors.carbon(CarbonTheme.of(context)));
}
