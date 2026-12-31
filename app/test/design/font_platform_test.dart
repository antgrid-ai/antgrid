import 'package:antgrid/design/ab_tokens.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

Future<Size> _renderedSize(WidgetTester tester) async {
  await tester.pumpWidget(
    Directionality(
      textDirection: TextDirection.ltr,
      child: Align(
        alignment: Alignment.topLeft,
        child: Text('W', key: const Key('w'), style: AbTokens.sansStyle()),
      ),
    ),
  );
  return tester.getSize(find.byKey(const Key('w')));
}

void main() {
  tearDown(() => debugDefaultTargetPlatformOverride = null);

  testWidgets('body text lays out taller on mobile than on desktop', (
    tester,
  ) async {
    // Reset inside the body: the binding checks for a leaked override before
    // any tearDown runs.
    try {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      expect(AbTokens.sansStyle().fontSize, 17);
      final mobileSize = await _renderedSize(tester);

      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      expect(AbTokens.sansStyle().fontSize, 14);
      expect(AbTokens.monoStyle().fontSize, 14);
      final desktopSize = await _renderedSize(tester);

      expect(mobileSize.height, greaterThan(desktopSize.height));
      expect(mobileSize.width / desktopSize.width, closeTo(17 / 14, 0.02));
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });
}
