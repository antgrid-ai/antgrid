import 'dart:math' as math;

import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:antgrid/design/ansi_palette.dart';

/// WCAG 2.x relative luminance, implemented independently of
/// [Color.computeLuminance] so the assertion doesn't inherit a framework
/// regression — same reasoning as palette_contrast_test.dart.
double _relativeLuminance(Color c) {
  double linearize(double ch) => ch <= 0.03928
      ? ch / 12.92
      : math.pow((ch + 0.055) / 1.055, 2.4) as double;
  return 0.2126 * linearize(c.r) +
      0.7152 * linearize(c.g) +
      0.0722 * linearize(c.b);
}

double _contrast(Color a, Color b) {
  final la = _relativeLuminance(a) + 0.05;
  final lb = _relativeLuminance(b) + 0.05;
  return la > lb ? la / lb : lb / la;
}

/// CIELAB (D65). Only used as the input to [_deltaE].
List<double> _lab(Color c) {
  double linearize(double ch) => ch <= 0.03928
      ? ch / 12.92
      : math.pow((ch + 0.055) / 1.055, 2.4) as double;
  final r = linearize(c.r), g = linearize(c.g), b = linearize(c.b);
  final x = (0.4124 * r + 0.3576 * g + 0.1805 * b) / 0.95047;
  final y = 0.2126 * r + 0.7152 * g + 0.0722 * b;
  final z = (0.0193 * r + 0.1192 * g + 0.9505 * b) / 1.08883;
  double f(double t) =>
      t > 0.008856 ? math.pow(t, 1 / 3) as double : 7.787 * t + 16 / 116;
  final fx = f(x), fy = f(y), fz = f(z);
  return [116 * fy - 16, 500 * (fx - fy), 200 * (fy - fz)];
}

/// CIE76 color difference. ~2.3 is the just-noticeable difference.
double _deltaE(Color a, Color b) {
  final la = _lab(a), lb = _lab(b);
  return math.sqrt(
    math.pow(la[0] - lb[0], 2) +
        math.pow(la[1] - lb[1], 2) +
        math.pow(la[2] - lb[2], 2),
  );
}

String _hex(Color c) =>
    '#${(c.toARGB32() & 0xFFFFFF).toRadixString(16).padLeft(6, '0')}';

const _names = [
  'black',
  'red',
  'green',
  'yellow',
  'blue',
  'magenta',
  'cyan',
  'white',
];
String _name(int i) => '${i > 7 ? 'bright ' : ''}${_names[i % 8]}';

/// The ANSI set tuned for each Carbon theme, written out rather than read
/// from [ansiPaletteFor] so a wrong mapping there fails below instead of
/// being measured against itself.
const _sets = <CarbonThemeScheme, List<Color>>{
  CarbonThemeScheme.white: kAnsiLight,
  CarbonThemeScheme.gray10: kAnsiGray10,
  CarbonThemeScheme.gray90: kAnsiGray90,
  CarbonThemeScheme.gray100: kAnsiDark,
};

void main() {
  for (final MapEntry(key: scheme, value: ansi) in _sets.entries) {
    final ground = scheme.colors.background;
    final dark = scheme.brightness == Brightness.dark;
    // The background-role colors, exempt from the floor: ANSI 0 on a dark
    // ground, 7 and 15 on a light one. The renderer's per-cell floor covers
    // them when a TUI paints them as text.
    final exempt = dark ? const {0} : const {7, 15};

    group('${scheme.name} ANSI set', () {
      test('every color but the background roles clears 4.5:1', () {
        for (var i = 0; i < ansi.length; i++) {
          if (exempt.contains(i)) continue;
          final ratio = _contrast(ansi[i], ground);
          expect(
            ratio,
            greaterThanOrEqualTo(4.5),
            reason:
                '${_name(i)}: ${_hex(ansi[i])} on ${_hex(ground)} is '
                '${ratio.toStringAsFixed(2)}:1, below WCAG AA — the renderer '
                'floor would have to lift it, and lifting is what collapses '
                'normal/bright pairs',
          );
        }
      });

      if (dark) {
        test('no color exceeds the 15:1 halation ceiling', () {
          for (var i = 0; i < ansi.length; i++) {
            final ratio = _contrast(ansi[i], ground);
            expect(
              ratio,
              lessThanOrEqualTo(15.0),
              reason:
                  '${_name(i)}: ${_hex(ansi[i])} on ${_hex(ground)} is '
                  '${ratio.toStringAsFixed(2)}:1',
            );
          }
        });
      }

      test('normal and bright stay distinguishable', () {
        for (var i = 0; i < 8; i++) {
          // White is squeezed on a dark ground: the ceiling caps bright white,
          // and white cannot follow it down without diverging from the
          // default foreground, which Campbell defines as the same color.
          final floor = dark && i == 7 ? 8.0 : 12.0;
          final d = _deltaE(ansi[i], ansi[i + 8]);
          expect(
            d,
            greaterThanOrEqualTo(floor),
            reason:
                '${_names[i]} vs bright ${_names[i]}: ${_hex(ansi[i])} vs '
                '${_hex(ansi[i + 8])} is only ${d.toStringAsFixed(1)} dE '
                'apart (2.3 is the just-noticeable threshold)',
          );
        }
      });

      test('the default foreground is readable', () {
        expect(
          _contrast(ansiForegroundFor(scheme), ground),
          greaterThanOrEqualTo(7),
        );
      });

      test('Carbon resolves the set tuned for this ground', () {
        final colors = TerminalColors.carbon(CarbonThemeData(scheme: scheme));
        expect(colors.palette, same(ansiPaletteFor(scheme)));
        expect(colors.palette.ansi, same(ansi));
        expect(colors.foreground, ansiForegroundFor(scheme));
      });
    });
  }

  // Unstyled text and SGR 37 rendering at different brightnesses reads as a
  // bug; Campbell defines them as one color. On a light ground index 7 is a
  // background role, so the light foreground is its own color.
  test('the dark foreground is ANSI 7 in both dark sets', () {
    expect(kAnsiForegroundDark, kAnsiDark[7]);
    expect(kAnsiForegroundDark, kAnsiGray90[7]);
  });
}
