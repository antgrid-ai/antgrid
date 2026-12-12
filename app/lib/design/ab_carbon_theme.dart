import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/material.dart';

/// The theme picked in Appearance: one of Carbon's four, or the OS's light or
/// dark mode mapped to White or Gray 100.
enum AbAppTheme {
  system,
  white,
  gray10,
  gray90,
  gray100;

  String get label => switch (this) {
    AbAppTheme.system => 'System',
    AbAppTheme.white => 'White',
    AbAppTheme.gray10 => 'Gray 10',
    AbAppTheme.gray90 => 'Gray 90',
    AbAppTheme.gray100 => 'Gray 100',
  };

  CarbonThemeScheme schemeUnder(Brightness platformBrightness) =>
      switch (this) {
        AbAppTheme.system =>
          platformBrightness == Brightness.light
              ? CarbonThemeScheme.white
              : CarbonThemeScheme.gray100,
        AbAppTheme.white => CarbonThemeScheme.white,
        AbAppTheme.gray10 => CarbonThemeScheme.gray10,
        AbAppTheme.gray90 => CarbonThemeScheme.gray90,
        AbAppTheme.gray100 => CarbonThemeScheme.gray100,
      };
}

/// The interactive colour family. Each hue is a Carbon colour scale, so a pick
/// lands on the same steps Carbon uses for blue in every theme (60 on light,
/// 40 and 50 on dark) and keeps the contrast those steps were chosen for.
///
/// Red, orange and yellow are left out on purpose: Carbon spends them on error,
/// danger and warning, and a primary button in those hues reads as one.
enum AbAccent {
  blue(_blue),
  cyan(_cyan),
  teal(_teal),
  green(_green),
  purple(_purple),
  magenta(_magenta);

  const AbAccent(this._scale);

  /// Steps 10..100, then the hover steps 10..100, from `@carbon/colors`.
  final List<int> _scale;

  String get label => '${name[0].toUpperCase()}${name.substring(1)}';

  /// The swatch shown for this accent under [scheme]: the theme's own
  /// `interactive` step.
  Color swatchUnder(CarbonThemeScheme scheme) =>
      carbonColorsFor(scheme, this).interactive;
}

const _blue = [
  0xFFEDF5FF, 0xFFD0E2FF, 0xFFA6C8FF, 0xFF78A9FF, 0xFF4589FF, //
  0xFF0F62FE, 0xFF0043CE, 0xFF002D9C, 0xFF001D6C, 0xFF001141, //
  0xFFDBEBFF, 0xFFB8D3FF, 0xFF8AB6FF, 0xFF5C97FF, 0xFF1F70FF, //
  0xFF0050E6, 0xFF0053FF, 0xFF0039C7, 0xFF00258A, 0xFF001F75, //
];
const _cyan = [
  0xFFE5F6FF, 0xFFBAE6FF, 0xFF82CFFF, 0xFF33B1FF, 0xFF1192E8, //
  0xFF0072C3, 0xFF00539A, 0xFF003A6D, 0xFF012749, 0xFF061727, //
  0xFFCCEEFF, 0xFF99DAFF, 0xFF57BEFF, 0xFF059FFF, 0xFF0F7EC8, //
  0xFF005FA3, 0xFF0066BD, 0xFF00498A, 0xFF013360, 0xFF0B2947, //
];
const _teal = [
  0xFFD9FBFB, 0xFF9EF0F0, 0xFF3DDBD9, 0xFF08BDBA, 0xFF009D9A, //
  0xFF007D79, 0xFF005D5D, 0xFF004144, 0xFF022B30, 0xFF081A1C, //
  0xFFACF6F6, 0xFF57E5E5, 0xFF25CAC8, 0xFF07ABA9, 0xFF008A87, //
  0xFF006B68, 0xFF007070, 0xFF005357, 0xFF033940, 0xFF0F3034, //
];
const _green = [
  0xFFDEFBE6, 0xFFA7F0BA, 0xFF6FDC8C, 0xFF42BE65, 0xFF24A148, //
  0xFF198038, 0xFF0E6027, 0xFF044317, 0xFF022D0D, 0xFF071908, //
  0xFFB6F6C8, 0xFF74E792, 0xFF36CE5E, 0xFF3BAB5A, 0xFF208E3F, //
  0xFF166F31, 0xFF11742F, 0xFF05521C, 0xFF033B11, 0xFF0D300F, //
];
const _purple = [
  0xFFF6F2FF, 0xFFE8DAFF, 0xFFD4BBFF, 0xFFBE95FF, 0xFFA56EFF, //
  0xFF8A3FFC, 0xFF6929C4, 0xFF491D8B, 0xFF31135E, 0xFF1C0F30, //
  0xFFEDE5FF, 0xFFDCC7FF, 0xFFC5A3FF, 0xFFAE7AFF, 0xFF9352FF, //
  0xFF7822FB, 0xFF7C3DD6, 0xFF5B24AD, 0xFF40197B, 0xFF341C59, //
];
const _magenta = [
  0xFFFFF0F7, 0xFFFFD6E8, 0xFFFFAFD2, 0xFFFF7EB6, 0xFFEE5396, //
  0xFFD02670, 0xFF9F1853, 0xFF740937, 0xFF510224, 0xFF2A0A18, //
  0xFFFFE0EF, 0xFFFFBDDA, 0xFFFF94C3, 0xFFFF57A0, 0xFFE3176F, //
  0xFFB0215F, 0xFFBF1D63, 0xFF8E0B43, 0xFF68032E, 0xFF53142F, //
];

/// [scheme]'s palette with its blue interactive family moved to [accent].
///
/// Only the interactive roles move. `supportInfo` and the info notification
/// stay blue whatever the accent: they mean "information", not "actionable".
CarbonColors carbonColorsFor(CarbonThemeScheme scheme, AbAccent accent) {
  final base = scheme.colors;
  if (accent == AbAccent.blue) return base;
  final swap = <int, int>{
    for (var i = 0; i < _blue.length; i++) _blue[i]: accent._scale[i],
  };
  Color s(Color c) {
    final to = swap[c.toARGB32()];
    return to == null ? c : Color(to);
  }

  return base.copyWith(
    backgroundBrand: s(base.backgroundBrand),
    borderInteractive: s(base.borderInteractive),
    interactive: s(base.interactive),
    iconInteractive: s(base.iconInteractive),
    focus: s(base.focus),
    focusInverse: s(base.focusInverse),
    highlight: s(base.highlight),
    linkPrimary: s(base.linkPrimary),
    linkPrimaryHover: s(base.linkPrimaryHover),
    linkSecondary: s(base.linkSecondary),
    linkInverse: s(base.linkInverse),
    linkInverseHover: s(base.linkInverseHover),
    buttonPrimary: s(base.buttonPrimary),
    buttonPrimaryHover: s(base.buttonPrimaryHover),
    buttonPrimaryActive: s(base.buttonPrimaryActive),
    buttonTertiary: s(base.buttonTertiary),
    buttonTertiaryHover: s(base.buttonTertiaryHover),
    buttonTertiaryActive: s(base.buttonTertiaryActive),
  );
}

/// The Carbon palette the app theme was built from, carried on [ThemeData] so
/// `AbCarbonScope` can theme every Carbon surface from it without reading a
/// provider.
@immutable
class AbCarbonPalette extends ThemeExtension<AbCarbonPalette> {
  const AbCarbonPalette({required this.scheme, required this.colors});

  final CarbonThemeScheme scheme;
  final CarbonColors colors;

  @override
  AbCarbonPalette copyWith({
    CarbonThemeScheme? scheme,
    CarbonColors? colors,
  }) => AbCarbonPalette(
    scheme: scheme ?? this.scheme,
    colors: colors ?? this.colors,
  );

  // A theme switch is instant (MaterialApp runs with no theme animation), and
  // a Carbon palette has no meaningful midpoint between two schemes.
  @override
  AbCarbonPalette lerp(AbCarbonPalette? other, double t) =>
      other == null || t < 0.5 ? this : other;

  @override
  bool operator ==(Object other) =>
      other is AbCarbonPalette &&
      other.scheme == scheme &&
      other.colors == colors;

  @override
  int get hashCode => Object.hash(scheme, colors);
}
