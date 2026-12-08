// The sample project's "Sample" tag must show whole or not at all: clipped to
// "S…" it reads as noise and costs the name its room. Asserts rendered
// geometry, since the semantic name carries "(sample)" either way.
import 'dart:math' as math;

import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:antgrid/demo/demo_identity.dart' show kDemoBaseName;
import 'package:antgrid/design/ab_carbon.dart';
import 'package:antgrid/providers/demo_mode.dart';
import 'package:antgrid/widgets/drawer_entry_row.dart';
import 'package:antgrid/widgets/projects_drawer.dart';
import 'package:antgrid/widgets/yielding_pair.dart';

import '../helpers/demo_harness.dart';

const _tagKey = Key('drawer-sample-tag');

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 10; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

/// The tag's width when nothing constrains it.
Future<double> _naturalTagWidth(WidgetTester tester) async {
  await tester.pumpWidget(
    const MaterialApp(
      home: Scaffold(
        body: AbCarbonScope(
          child: Align(
            alignment: Alignment.topLeft,
            child: CarbonTag(
              key: _tagKey,
              label: 'Sample',
              size: CarbonTagSize.small,
              color: CarbonTagColor.outline,
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pump();
  final width = tester.getSize(find.byKey(_tagKey)).width;
  await tester.pumpWidget(const SizedBox());
  return width;
}

Future<ProviderContainer> _demo() async {
  final container = await demoContainer();
  container.read(demoModeProvider.notifier).set(true);
  return container;
}

Future<void> _pumpDrawer(
  WidgetTester tester,
  ProviderContainer container,
  double width,
) async {
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        home: Scaffold(
          body: Align(
            alignment: Alignment.topLeft,
            child: SizedBox(width: width, child: const ProjectsDrawer()),
          ),
        ),
      ),
    ),
  );
  await _settle(tester);
}

RenderParagraph _nameParagraph(WidgetTester tester) => tester.renderObject(
  find.descendant(
    of: find.byType(DrawerEntryRow),
    matching: find.text(kDemoBaseName),
  ),
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('narrow drawer widths: the tag is whole or absent, never '
      'clipped, and the name keeps its floor', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    try {
      final natural = await _naturalTagWidth(tester);
      final container = await _demo();
      var dropped = 0;
      for (var width = 240.0; width <= 420; width += 8) {
        await _pumpDrawer(tester, container, width);

        final tag = tester.getSize(find.byKey(_tagKey, skipOffstage: false));
        expect(
          tag.width == 0 || tag.width >= natural - 0.5,
          isTrue,
          reason: 'at $width the tag painted at ${tag.width} of $natural',
        );
        if (tag.width == 0) dropped++;

        final pair = tester.getSize(
          find.ancestor(
            of: find.byKey(_tagKey, skipOffstage: false),
            matching: find.byType(YieldingPair),
          ),
        );
        final name = _nameParagraph(tester);
        final nameNatural = name.getMaxIntrinsicWidth(double.infinity);
        final floor = math.min(
          nameNatural,
          math.min(CarbonSpacing.spacing08, pair.width / 2),
        );
        expect(
          name.size.width,
          greaterThanOrEqualTo(floor - 0.5),
          reason: 'at $width the name got ${name.size.width} of $nameNatural',
        );
      }
      // Without a width that drops the tag the sweep would also pass on code
      // that clips it, so the drop path must be proven to run.
      expect(dropped, greaterThan(0), reason: 'no width exercised the drop');
      await tester.pumpWidget(const SizedBox());
      await tester.pump();
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });

  testWidgets('wide sidebar: name and whole tag both show', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    try {
      final natural = await _naturalTagWidth(tester);
      final container = await _demo();
      await _pumpDrawer(tester, container, 600);

      final tag = tester.getSize(find.byKey(_tagKey));
      expect(tag.width, greaterThanOrEqualTo(natural - 0.5));

      final name = _nameParagraph(tester);
      expect(
        name.size.width,
        greaterThanOrEqualTo(name.getMaxIntrinsicWidth(double.infinity) - 0.5),
      );
      await tester.pumpWidget(const SizedBox());
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });
}
