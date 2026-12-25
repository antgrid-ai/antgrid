import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

/// The onstage buttons named [labels], top to bottom and then left to right,
/// as "label: kind". Checks that each one is painted as its kind says: filled,
/// outlined or bare.
List<String> buttonLooks(WidgetTester tester, Set<String> labels) {
  final found = <(Offset, String)>[];
  for (final e in find.byType(CarbonButton).evaluate()) {
    final button = e.widget as CarbonButton;
    final name = button.label ?? button.semanticLabel ?? '';
    if (!labels.contains(name)) continue;
    final at = find.byElementPredicate((x) => identical(x, e));
    final box =
        tester
                .widgetList<DecoratedBox>(
                  find.descendant(of: at, matching: find.byType(DecoratedBox)),
                )
                .map((d) => d.decoration)
                .whereType<BoxDecoration>()
                .first;
    final painted = box.border != null
        ? 'outlined'
        : (box.color?.a ?? 0) > 0
        ? 'filled'
        : 'bare';
    expect(painted, switch (button.kind) {
      CarbonButtonKind.primary ||
      CarbonButtonKind.secondary ||
      CarbonButtonKind.danger => 'filled',
      CarbonButtonKind.tertiary || CarbonButtonKind.dangerTertiary => 'outlined',
      CarbonButtonKind.ghost || CarbonButtonKind.dangerGhost => 'bare',
    }, reason: name);
    found.add((tester.getTopLeft(at), '$name: ${button.kind.name}'));
  }
  found.sort((a, b) {
    final byRow = a.$1.dy.compareTo(b.$1.dy);
    return byRow != 0 ? byRow : a.$1.dx.compareTo(b.$1.dx);
  });
  return [for (final f in found) f.$2];
}
