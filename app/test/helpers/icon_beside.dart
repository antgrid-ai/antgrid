import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

/// The glyph drawn in the same row as [text]: the chevron of a show/hide
/// toggle, or the arrow of a control that navigates.
CarbonIcons iconBeside(WidgetTester tester, Finder text) {
  final row = find.ancestor(of: text, matching: find.byType(Row)).first;
  return tester
      .widget<CarbonIcon>(
        find.descendant(of: row, matching: find.byType(CarbonIcon)),
      )
      .icon;
}
