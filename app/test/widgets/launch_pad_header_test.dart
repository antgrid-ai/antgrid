import 'package:antgrid/design/ab_carbon.dart';
import 'package:antgrid/design/ab_theme.dart';
import 'package:antgrid/widgets/new_session/launch_pad_header.dart';
import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('heading renders at the 20px title size and fills its extent', (
    tester,
  ) async {
    late CarbonThemeData t;
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAbTheme(),
        home: AbCarbonScope(
          density: CarbonDensity.compact,
          child: Builder(
            builder: (context) {
              t = CarbonTheme.of(context);
              return const Align(
                alignment: Alignment.topLeft,
                child: LaunchPadHeader(needsYouCount: 1),
              );
            },
          ),
        ),
      ),
    );
    final heading = tester.widget<Text>(
      find.text('What should an agent work on?'),
    );
    expect(heading.style!.fontSize, 20);
    expect(launchPadHeadingStyle(t).fontSize, 20);
    expect(
      tester.getSize(find.byType(LaunchPadHeader)).height,
      launchPadHeaderExtent(t),
    );
  });
}
