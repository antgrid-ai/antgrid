import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:antgrid/design/ab_carbon_theme.dart';
import 'package:antgrid/design/ab_colors.dart';
import 'package:antgrid/design/ab_theme.dart';
import 'package:carbon_flutter/carbon_flutter.dart';

/// WCAG 2.x relative luminance (sRGB channels linearized per the spec).
/// Implemented independently of [Color.computeLuminance] so the assertion
/// doesn't inherit a framework regression.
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

String _hex(Color c) =>
    '#${(c.toARGB32() & 0xFFFFFF).toRadixString(16).padLeft(6, '0')}';

void _expectAtLeast(double floor, Color fg, Color bg, String label) {
  final ratio = _contrast(fg, bg);
  expect(
    ratio,
    greaterThanOrEqualTo(floor),
    reason:
        '$label: ${_hex(fg)} on ${_hex(bg)} is ${ratio.toStringAsFixed(2)}:1, '
        'below $floor:1',
  );
}

void main() {
  for (final scheme in CarbonThemeScheme.values) {
    for (final accent in AbAccent.values) {
      final name = '${scheme.name}/${accent.name}';
      final carbon = carbonColorsFor(scheme, accent);
      final p = buildAbTheme(
        scheme: scheme,
        accent: accent,
      ).extension<AbColors>()!;
      final surfaces = [('bgDeepest', p.bgDeepest), ('bgSurface', p.bgSurface)];

      group(name, () {
        // The accent swap only re-colours interactive roles, so every pair
        // Carbon checks for its own themes has to keep passing.
        test('passes Carbon\'s own contrast pairs', () {
          expect(CarbonContrast.validate(carbon), isEmpty);
        });

        // textDisabled is excluded: disabled controls are exempt (SC 1.4.3).
        test('text tokens >= 4.5:1 on core surfaces', () {
          for (final (token, color) in [
            ('textPrimary', p.textPrimary),
            ('textSecondary', p.textSecondary),
            ('textMuted', p.textMuted),
          ]) {
            for (final (surface, bg) in surfaces) {
              _expectAtLeast(4.5, color, bg, '$name $token on $surface');
            }
          }
        });

        // iconMuted and accentHighlight are only ever marks: SC 1.4.11's 3:1.
        test('non-text tiers >= 3:1 on core surfaces', () {
          for (final (surface, bg) in surfaces) {
            _expectAtLeast(3, p.iconMuted, bg, '$name iconMuted on $surface');
            _expectAtLeast(
              3,
              p.accentHighlight,
              bg,
              '$name accentHighlight on $surface',
            );
          }
        });

        test('the accent reads as text, and under its foreground', () {
          for (final (surface, bg) in surfaces) {
            _expectAtLeast(4.5, p.accent, bg, '$name accent on $surface');
          }
          _expectAtLeast(
            4.5,
            p.accentForeground,
            p.accent,
            '$name accentForeground on accent',
          );
        });

        test('git tones >= 4.5:1 on core surfaces', () {
          for (final (token, color) in [
            ('gitUntracked', p.gitUntracked),
            ('gitConflict', p.gitConflict),
          ]) {
            for (final (surface, bg) in surfaces) {
              _expectAtLeast(4.5, color, bg, '$name $token on $surface');
            }
          }
        });

        // Status tones label chips drawn on a 10% tint of the tone itself,
        // which costs contrast a plain-surface check does not see.
        test('status tones >= 4.5:1 on surfaces and their own tint', () {
          for (final (token, color) in [
            ('statusThinking', p.statusThinking),
            ('statusRunning', p.statusRunning),
            ('statusAttention', p.statusAttention),
          ]) {
            for (final (surface, bg) in surfaces) {
              _expectAtLeast(4.5, color, bg, '$name $token on $surface');
              _expectAtLeast(
                4.5,
                color,
                Color.alphaBlend(color.withAlpha(26), bg),
                '$name $token on its tint over $surface',
              );
            }
          }
        });
      });
    }
  }
}
