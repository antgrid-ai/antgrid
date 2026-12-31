import 'dart:ui' show Color;

import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:antgrid/design/ansi_palette.dart';

/// The ANSI set tuned for each Carbon theme, written out rather than read
/// from [ansiPaletteFor] so a wrong mapping there fails below instead of
/// being compared with itself.
const _sets = <CarbonThemeScheme, List<Color>>{
  CarbonThemeScheme.white: kAnsiLight,
  CarbonThemeScheme.gray10: kAnsiGray10,
  CarbonThemeScheme.gray90: kAnsiGray90,
  CarbonThemeScheme.gray100: kAnsiDark,
};

void main() {
  for (final MapEntry(key: scheme, value: ansi) in _sets.entries) {
    test('Carbon resolves the set tuned for ${scheme.name}', () {
      final colors = TerminalColors.carbon(CarbonThemeData(scheme: scheme));
      expect(colors.palette, same(ansiPaletteFor(scheme)));
      expect(colors.palette.ansi, same(ansi));
      expect(colors.foreground, ansiForegroundFor(scheme));
    });
  }
}
