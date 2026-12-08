import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:antgrid/widgets/yielding_pair.dart';

Widget _pair() => YieldingPair(
  leading: const SizedBox(width: 100, height: 10),
  trailing: const SizedBox(width: 50, height: 20),
  yielding: YieldingSide.leading,
  keep: 30,
  keepFraction: 0.5,
);

Widget _host(Widget child) => Directionality(
  textDirection: TextDirection.ltr,
  child: Align(alignment: Alignment.topLeft, child: child),
);

void main() {
  testWidgets('dry layout agrees with real layout when the pair yields', (
    tester,
  ) async {
    await tester.pumpWidget(_host(SizedBox(width: 120, child: _pair())));
    final box = tester.renderObject<RenderBox>(find.byType(YieldingPair));

    expect(box.size, const Size(120, 20));
    expect(
      box.getDryLayout(const BoxConstraints(maxWidth: 120)),
      box.size,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('reports intrinsics as one line of both children', (
    tester,
  ) async {
    await tester.pumpWidget(_host(IntrinsicWidth(child: _pair())));
    final box = tester.renderObject<RenderBox>(find.byType(YieldingPair));

    expect(tester.takeException(), isNull);
    expect(box.getMaxIntrinsicWidth(double.infinity), 150);
    expect(box.getMinIntrinsicHeight(double.infinity), 20);
    expect(box.size, const Size(150, 20));
  });

  // A tight width is clamped by loose constraints, so this shrinks to whatever
  // it is offered like a clipped tag, while still supporting dry layout.
  const holderKey = Key('holder');
  Widget shrinking() => const SizedBox(key: holderKey, width: 60, height: 20);

  Widget dropPair({required bool drop}) => YieldingPair(
    leading: const SizedBox(width: 100, height: 10),
    trailing: shrinking(),
    yielding: YieldingSide.leading,
    keep: 30,
    keepFraction: 0.5,
    dropHolderUnlessWhole: drop,
  );

  Size trailingSize(WidgetTester tester) =>
      tester.getSize(find.byKey(holderKey));

  testWidgets('without dropHolderUnlessWhole a squeezed holder is clipped', (
    tester,
  ) async {
    await tester.pumpWidget(
      _host(SizedBox(width: 80, child: dropPair(drop: false))),
    );
    expect(trailingSize(tester).width, 50);
  });

  testWidgets('dropHolderUnlessWhole drops a holder that cannot fit whole', (
    tester,
  ) async {
    await tester.pumpWidget(
      _host(SizedBox(width: 80, child: dropPair(drop: true))),
    );
    final box = tester.renderObject<RenderBox>(find.byType(YieldingPair));

    expect(trailingSize(tester).width, 0);
    expect(
      tester
          .getSize(
            find.byWidgetPredicate((w) => w is SizedBox && w.height == 10),
          )
          .width,
      80,
      reason: 'the yielding child takes the room the holder gave up',
    );
    expect(box.size.width, 80);
    expect(
      box.getDryLayout(const BoxConstraints(maxWidth: 80)).width,
      80,
    );
  });

  testWidgets('dropHolderUnlessWhole keeps a holder that fits whole', (
    tester,
  ) async {
    await tester.pumpWidget(
      _host(SizedBox(width: 100, child: dropPair(drop: true))),
    );
    expect(trailingSize(tester).width, 60);
  });
}
