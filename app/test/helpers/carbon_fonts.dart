import 'package:flutter/services.dart';

/// Loads Carbon's own fonts, for tests about what fits on a line: the test
/// font's square glyphs measure about twice as wide.
Future<void> loadCarbonFonts() async {
  const dir = 'packages/carbon_flutter/assets/fonts';
  for (final (family, files) in [
    ('IBM Plex Sans', ['Regular', 'SemiBold']),
    ('IBM Plex Mono', ['Regular']),
  ]) {
    final loader = FontLoader('packages/carbon_flutter/$family');
    for (final weight in files) {
      loader.addFont(
        rootBundle.load('$dir/${family.replaceAll(' ', '')}-$weight.ttf'),
      );
    }
    await loader.load();
  }
}
