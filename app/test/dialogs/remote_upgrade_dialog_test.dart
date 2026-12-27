import 'dart:async';

import 'package:antgrid/design/ab_carbon_theme.dart';
import 'package:antgrid/design/ab_theme.dart';
import 'package:antgrid/dialogs/remote_upgrade_dialog.dart';
import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('the billing dialog is a Carbon modal in the app theme', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(800, 600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    late BuildContext presenter;
    // Presented from outside any AbCarbonScope: the modal has to find the
    // user's theme on its own.
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAbTheme(
          scheme: CarbonThemeScheme.gray90,
          accent: AbAccent.purple,
        ),
        home: Builder(
          builder: (context) {
            presenter = context;
            return const SizedBox.expand();
          },
        ),
      ),
    );

    var closed = false;
    unawaited(
      showCrossPlatformBillingDialog(
        presenter,
        provider: 'paddle',
        licenseApiUrl: 'https://license.example',
      ).then((_) => closed = true),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));

    expect(find.byType(CarbonModal), findsOneWidget);
    expect(find.text('Manage subscription on the web'), findsWidgets);
    final ok = find.widgetWithText(CarbonButton, 'Close');
    expect(tester.widget<CarbonButton>(ok).kind, CarbonButtonKind.tertiary);
    final theme = CarbonTheme.of(tester.element(ok));
    expect(theme.scheme, CarbonThemeScheme.gray90);
    expect(
      theme.colors.buttonPrimary,
      carbonColorsFor(CarbonThemeScheme.gray90, AbAccent.purple).buttonPrimary,
    );

    await tester.tap(ok);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));
    expect(closed, isTrue);
    expect(find.byType(CarbonModal), findsNothing);
  });
}
