import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/material.dart';

import 'ab_carbon_theme.dart';
import 'ab_colors.dart';
import 'ab_tokens.dart';

/// Build the app's [ThemeData] from one Carbon theme and accent.
///
/// Both extensions come from the same Carbon palette: [AbCarbonPalette] themes
/// every Carbon surface (through `AbCarbonScope`), and [AbColors] keeps the
/// few pre-Carbon widgets and the Material fallbacks on the same colours, so
/// no surface can be left on a different theme from its neighbours.
ThemeData buildAbTheme({
  CarbonThemeScheme scheme = CarbonThemeScheme.gray100,
  AbAccent accent = AbAccent.blue,
}) {
  final carbon = carbonColorsFor(scheme, accent);
  final palette = abColorsFor(carbon, scheme.brightness);
  final isLight = scheme.brightness == Brightness.light;
  final colorScheme = ColorScheme(
    brightness: scheme.brightness,
    surface: palette.bgDeepest,
    onSurface: palette.textPrimary,
    primary: palette.accent,
    onPrimary: palette.accentForeground,
    primaryContainer: palette.accentMuted,
    onPrimaryContainer: palette.accentForeground,
    secondary: palette.textSecondary,
    onSecondary: palette.bgDeepest,
    error: palette.error,
    onError: isLight ? Colors.white : palette.bgDeepest,
    outline: palette.borderDefault,
    outlineVariant: palette.borderSubtle,
  );

  return ThemeData(
    useMaterial3: true,
    brightness: scheme.brightness,
    colorScheme: colorScheme,
    // Design rule: no ripples. Kills the Material splash animation on every
    // InkWell/button app-wide; hover and highlight states are unaffected.
    splashFactory: NoSplash.splashFactory,
    scaffoldBackgroundColor: palette.bgDeepest,
    fontFamily: AbTokens.fontSans,
    fontFamilyFallback: AbTokens.fontSansFallbacks,
    extensions: [
      palette,
      AbCarbonPalette(scheme: scheme, colors: carbon),
    ],

    appBarTheme: AppBarTheme(
      backgroundColor: palette.bgDeepest,
      elevation: 0,
      scrolledUnderElevation: 0,
      titleTextStyle: AbTokens.sansStyle(
        fontSize: AbTokens.fontLg,
        fontWeight: FontWeight.w600,
        color: palette.textPrimary,
      ),
    ),

    dialogTheme: DialogThemeData(
      backgroundColor: palette.bgSurface,
      shape: RoundedRectangleBorder(
        borderRadius: AbTokens.borderRadius8,
        side: BorderSide(color: palette.borderDefault),
      ),
    ),

    dividerTheme: DividerThemeData(
      color: palette.borderSubtle,
      thickness: 1,
      space: 1,
    ),

    textSelectionTheme: TextSelectionThemeData(
      cursorColor: palette.accent,
      selectionColor: carbon.highlight,
      selectionHandleColor: palette.accent,
    ),

    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: palette.bgSurface,
      border: OutlineInputBorder(
        borderRadius: AbTokens.borderRadius5,
        borderSide: BorderSide(color: palette.borderDefault),
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: AbTokens.borderRadius5,
        borderSide: BorderSide(color: palette.borderDefault),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: AbTokens.borderRadius5,
        borderSide: BorderSide(color: palette.accent),
      ),
      contentPadding: const EdgeInsets.symmetric(
        horizontal: AbTokens.space10,
        vertical: AbTokens.space8,
      ),
      hintStyle: AbTokens.sansStyle(color: palette.textMuted),
    ),
  );
}

/// The [AbColors] roles read off a Carbon palette.
///
/// Agent status, signal and git tones have no Carbon role, so they keep fixed
/// values per brightness: they are label text on a 10% tint of themselves, and
/// the dark set reads about 1.6:1 on a light surface.
AbColors abColorsFor(CarbonColors c, Brightness brightness) {
  final dark = brightness == Brightness.dark;
  return AbColors(
    bgDeepest: c.background,
    bgDeep: c.background,
    bgSurface: c.layer01,
    bgElevated: c.layer02,
    bgRaised: c.layer02,
    bgHover: c.layerHover01,
    bgPressed: c.layerActive01,
    bgSelected: c.layerSelected01,
    borderSubtle: c.borderSubtle00,
    borderDefault: c.borderSubtle01,
    borderStrong: c.borderStrong01,
    textPrimary: c.textPrimary,
    textSecondary: c.textSecondary,
    textMuted: c.textHelper,
    iconMuted: c.iconSecondary,
    textDisabled: c.textDisabled,
    // The pre-Carbon widgets draw the accent both as text on the ground and as
    // a fill under text. Only the link step clears 4.5:1 as text on the dark
    // grounds (the button step reads about 3.6:1 on Gray 100), and inverse
    // text clears it on that fill under every theme.
    accent: c.linkPrimary,
    accentHighlight: c.linkPrimaryHover,
    accentMuted: c.interactive,
    accentForeground: c.textInverse,
    statusIdle: const Color(0xFF61656D),
    statusThinking: Color(dark ? 0xFFE2C792 : 0xFF7A5C00),
    statusRunning: Color(dark ? 0xFF8FCFAE : 0xFF116932),
    statusAttention: Color(dark ? 0xFFE7A660 : 0xFFAE3A0B),
    success: c.supportSuccess,
    error: c.supportError,
    warning: c.supportWarning,
    signalMut: Color(dark ? 0xFFC6C6C6 : 0xFF9333EA),
    unread: Color(dark ? 0xFF38BDF8 : 0xFF0369A1),
    gitUntracked: Color(dark ? 0xFF2DD4BF : 0xFF0F766E),
    gitConflict: Color(dark ? 0xFFFB7B8E : 0xFFBE123C),
  );
}

/// The palette of the default theme (Gray 100, blue), for code and tests that
/// need [AbColors] outside a built theme.
final AbColors kDefaultPalette = abColorsFor(
  CarbonColors.gray100,
  Brightness.dark,
);
