// DESIGN.md states the app's Carbon values for readers and design tools, which
// never see the code. Nothing else notices the two drifting apart.
import 'dart:io';

import 'package:antgrid/design/ab_carbon.dart';
import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

/// The front matter as `a.b.c` -> value. Reads only the YAML that file uses:
/// nested maps by two-space indent, and one-line `{ k: v }` maps.
Map<String, String> _frontMatter() {
  final lines = File('../DESIGN.md').readAsLinesSync();
  final end = lines.indexOf('---', 1);
  final out = <String, String>{};
  final path = <String>[];
  String unquote(String s) => s.trim().replaceAll('"', '');
  for (final line in lines.sublist(1, end)) {
    final depth = (line.length - line.trimLeft().length) ~/ 2;
    final colon = line.indexOf(':');
    path
      ..length = depth
      ..add(line.substring(0, colon).trim());
    final value = line.substring(colon + 1).trim();
    final key = path.join('.');
    if (value.startsWith('{')) {
      final fields = RegExp(r'(\w+): ("[^"]*"|[^,}]+)').allMatches(value);
      for (final m in fields) {
        out['$key.${m.group(1)}'] = unquote(m.group(2)!);
      }
    } else if (value.isNotEmpty) {
      out[key] = unquote(value);
    }
  }
  return out;
}

Map<String, String> _under(Map<String, String> all, String prefix) => {
  for (final e in all.entries)
    if (e.key.startsWith('$prefix.')) e.key.substring(prefix.length + 1): e.value,
};

String _hex(Color c) =>
    '#${(c.toARGB32() & 0xFFFFFF).toRadixString(16).padLeft(6, '0')}';

String _px(double v) => '${v.round()}px';

Map<String, String> _colors(CarbonColors c) => {
  'background': _hex(c.background),
  'layer-01': _hex(c.layer01),
  'layer-02': _hex(c.layer02),
  'layer-03': _hex(c.layer03),
  'field-01': _hex(c.field01),
  'border-subtle-00': _hex(c.borderSubtle00),
  'border-subtle-01': _hex(c.borderSubtle01),
  'border-strong-01': _hex(c.borderStrong01),
  'text-primary': _hex(c.textPrimary),
  'text-secondary': _hex(c.textSecondary),
  'text-helper': _hex(c.textHelper),
  'text-error': _hex(c.textError),
  'text-on-color': _hex(c.textOnColor),
  'link-primary': _hex(c.linkPrimary),
  'interactive': _hex(c.interactive),
  'focus': _hex(c.focus),
  'button-primary': _hex(c.buttonPrimary),
  'button-secondary': _hex(c.buttonSecondary),
  'button-tertiary': _hex(c.buttonTertiary),
  'button-danger-primary': _hex(c.buttonDangerPrimary),
  'support-error': _hex(c.supportError),
  'support-success': _hex(c.supportSuccess),
  'support-warning': _hex(c.supportWarning),
  'support-info': _hex(c.supportInfo),
};

Map<String, String> _typography(CarbonTypography t) => {
  for (final (role, style) in [
    ('label', t.label),
    ('helper', t.helper),
    ('control', t.control),
    ('body', t.body),
    ('heading', t.heading),
    ('heading-large', t.headingLarge),
    ('title', t.title),
    ('code', t.code),
  ]) ...{
    '$role.fontFamily': style.fontFamily!.split('/').last,
    '$role.fontSize': _px(style.fontSize!),
    '$role.lineHeight': _px(style.fontSize! * style.height!),
    '$role.fontWeight': '${style.fontWeight!.value}',
  },
};

Future<CarbonThemeData> _scopeTheme(
  WidgetTester tester,
  CarbonDensity density,
) async {
  late CarbonThemeData theme;
  await tester.pumpWidget(
    MaterialApp(
      home: AbCarbonScope(
        density: density,
        child: Builder(
          builder: (context) {
            theme = CarbonTheme.of(context);
            return const SizedBox();
          },
        ),
      ),
    ),
  );
  return theme;
}

void main() {
  final doc = _frontMatter();

  test('colours match the White and Gray 100 themes', () {
    expect(_under(doc, 'colors.light'), _colors(CarbonColors.white));
    expect(_under(doc, 'colors.dark'), _colors(CarbonColors.gray100));
    expect(doc['colors.primary'], _hex(CarbonColors.white.buttonPrimary));
  });

  for (final density in CarbonDensity.values) {
    testWidgets('${density.name} type and control height match the app', (
      tester,
    ) async {
      final theme = await _scopeTheme(tester, density);
      expect(
        _under(doc, 'typography.${density.name}'),
        _typography(theme.typography),
      );
      expect(
        doc['components.control-${density.name}.height'],
        _px(theme.controlHeight),
      );
    });
  }

  test('spacing, shape and motion match the package', () {
    expect(_under(doc, 'spacing'), {
      for (final (i, v) in [
        CarbonSpacing.spacing01,
        CarbonSpacing.spacing02,
        CarbonSpacing.spacing03,
        CarbonSpacing.spacing04,
        CarbonSpacing.spacing05,
        CarbonSpacing.spacing06,
        CarbonSpacing.spacing07,
        CarbonSpacing.spacing08,
        CarbonSpacing.spacing09,
        CarbonSpacing.spacing10,
      ].indexed)
        'spacing-${'${i + 1}'.padLeft(2, '0')}': _px(v),
    });
    expect(_under(doc, 'rounded'), {
      'none': _px(CarbonShape.none.x),
      'tooltip': _px(CarbonShape.tooltip.x),
      'toggle': _px(CarbonShape.toggle.x),
      'pill': _px(CarbonShape.pill.x),
    });
    final easing = CarbonMotion.standard as Cubic;
    String n(double v) => v == v.roundToDouble() ? '${v.round()}' : '$v';
    final curve =
        'cubic-bezier(${n(easing.a)}, ${n(easing.b)}, ${n(easing.c)}, ${n(easing.d)})';
    expect(_under(doc, 'motion'), {
      for (final (name, d) in [
        ('fast-01', CarbonMotion.fast01),
        ('fast-02', CarbonMotion.fast02),
        ('moderate-01', CarbonMotion.moderate01),
        ('moderate-02', CarbonMotion.moderate02),
        ('slow-01', CarbonMotion.slow01),
        ('slow-02', CarbonMotion.slow02),
      ]) ...{
        '$name.duration': '${d.inMilliseconds}ms',
        '$name.timingFunction': curve,
      },
    });
  });
}
