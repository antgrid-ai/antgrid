import 'dart:io';

import 'package:antgrid/widgets/brand_mark.dart';
import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  // The asset path is not observable on SvgPicture itself, only on the loader
  // it was built with.
  String assetOf(WidgetTester tester) {
    final svg = tester.widget<SvgPicture>(find.byType(SvgPicture));
    return (svg.bytesLoader as SvgAssetLoader).assetName;
  }

  Widget under(CarbonThemeScheme scheme, Widget child) => Directionality(
    textDirection: TextDirection.ltr,
    child: CarbonTheme(
      data: CarbonThemeData(scheme: scheme),
      child: Center(child: child),
    ),
  );

  testWidgets('.icon() renders the small mark at 18px', (tester) async {
    await tester.pumpWidget(
      under(CarbonThemeScheme.gray100, const BrandMark.icon()),
    );
    final svg = tester.widget<SvgPicture>(find.byType(SvgPicture));
    expect(BrandMark.iconHeight, 18);
    expect(svg.height, 18);
    expect(tester.getSize(find.byType(SvgPicture)).height, 18);
    expect(assetOf(tester), 'assets/logo/antgrid-mark-small.svg');
    expect(svg.colorFilter, isNull);
  });

  testWidgets('.icon() drops to the two-agent cut below 40px', (tester) async {
    await tester.pumpWidget(
      under(CarbonThemeScheme.gray100, const BrandMark.icon(height: 39)),
    );
    expect(assetOf(tester), 'assets/logo/antgrid-mark-small.svg');

    await tester.pumpWidget(
      under(CarbonThemeScheme.gray100, const BrandMark.icon(height: 40)),
    );
    expect(assetOf(tester), 'assets/logo/antgrid-mark-transparent.svg');
  });

  testWidgets('.lockup() renders the lockup at the height it is given', (
    tester,
  ) async {
    await tester.pumpWidget(
      under(CarbonThemeScheme.gray100, const BrandMark.lockup(height: 80)),
    );
    expect(tester.getSize(find.byType(SvgPicture)).height, 80);
    expect(assetOf(tester), 'assets/logo/antgrid-lockup.svg');
  });

  for (final (name, widget) in <(String, Widget)>[
    ('lockup', BrandMark.lockup(height: 80)),
    ('mark-small', BrandMark.icon()),
    ('mark-transparent', BrandMark.icon(height: 48)),
  ]) {
    testWidgets('$name follows the Carbon theme brightness', (tester) async {
      await tester.pumpWidget(under(CarbonThemeScheme.white, widget));
      expect(assetOf(tester), 'assets/logo/antgrid-$name-light.svg');

      await tester.pumpWidget(under(CarbonThemeScheme.gray100, widget));
      expect(assetOf(tester), 'assets/logo/antgrid-$name.svg');
    });
  }

  testWidgets('announces itself as Antgrid', (tester) async {
    await tester.pumpWidget(
      under(CarbonThemeScheme.gray100, const BrandMark.icon()),
    );
    final svg = tester.widget<SvgPicture>(find.byType(SvgPicture));
    expect(svg.semanticsLabel, 'Antgrid');
  });

  // flutter_svg fails at load, not at compile, so a name that does not ship is
  // a blank slot in the field.
  test('every resolvable asset is declared in pubspec assets/logo/', () {
    final declared = Directory(
      'assets/logo',
    ).listSync().map((e) => 'assets/logo/${e.uri.pathSegments.last}');
    for (final brightness in Brightness.values) {
      for (final (cut, height) in const [
        ('mark+word', 80.0),
        ('mark', 18.0),
        ('mark', 48.0),
      ]) {
        expect(
          declared,
          contains(BrandMark.assetFor(cut, brightness, height)),
          reason: '$cut @$height on $brightness',
        );
      }
    }
    expect(File('pubspec.yaml').readAsStringSync(), contains('assets/logo/'));
  });
}
