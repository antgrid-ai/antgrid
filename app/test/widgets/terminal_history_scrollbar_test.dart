import 'package:antgrid/design/ab_carbon.dart';
import 'package:antgrid/design/theme_presets.dart';
import 'package:antgrid/widgets/terminal_history_scrollbar.dart';
import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

/// The scrollbar over a widget that records every touch reaching it, in a
/// Stack the way the wrapper mounts it. The rail is as wide as the density's
/// own rail so the geometry under test is the shipped one.
Future<
  ({
    List<int> seeks,
    List<Offset> underneath,
    Rect rail,
    ValueNotifier<int> position,
  })
>
_mount(
  WidgetTester tester, {
  CarbonDensity? density,
  int position = 11000,
  double height = 400,
}) async {
  final seeks = <int>[];
  final underneath = <Offset>[];
  final pos = ValueNotifier<int>(position);
  addTearDown(pos.dispose);
  await tester.pumpWidget(
    MaterialApp(
      theme: ThemeData(extensions: [kDefaultPalette]),
      home: Align(
        alignment: Alignment.topLeft,
        child: SizedBox(
          width: 200,
          height: height,
          child: AbCarbonScope(
            density: density,
            child: Builder(
              builder: (context) => Stack(
                children: [
                  Positioned.fill(
                    child: Listener(
                      behavior: HitTestBehavior.translucent,
                      onPointerDown: (e) => underneath.add(e.position),
                    ),
                  ),
                  Positioned(
                    top: 0,
                    bottom: 0,
                    right: 0,
                    width: terminalHistoryRailWidth(CarbonTheme.of(context)),
                    child: ValueListenableBuilder<int>(
                      valueListenable: pos,
                      builder: (context, value, _) => TerminalHistoryScrollbar(
                        firstRow: 1000,
                        liveRow: 11000,
                        position: value,
                        viewportRows: 24,
                        onSeek: (row) {
                          seeks.add(row);
                          pos.value = row;
                        },
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    ),
  );
  return (
    seeks: seeks,
    underneath: underneath,
    rail: tester.getRect(find.byType(TerminalHistoryScrollbar)),
    position: pos,
  );
}

void main() {
  testWidgets('a desktop track seeks across the full archive and reaches live', (
    tester,
  ) async {
    final m = await _mount(tester);
    final rect = m.rail;
    await tester.tapAt(rect.center);
    expect(m.seeks.single, closeTo(6000, 1));
    await tester.tapAt(Offset(rect.center.dx, rect.top + 1));
    expect(m.seeks.last, 1000);
    await tester.tapAt(Offset(rect.center.dx, rect.bottom - 1));
    expect(m.seeks.last, 11000);
    expect(m.underneath, isEmpty, reason: 'the strip owns every touch in it');
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

  testWidgets('on touch the empty track is not a target: it seeks nothing '
      'and the touch reaches the terminal underneath', (tester) async {
    final m = await _mount(tester, density: CarbonDensity.touch);
    final rail = m.rail;
    // Live: the thumb sits at the bottom, so the top and middle are empty
    // track.
    final empty = [
      Offset(rail.center.dx, rail.top + 10),
      Offset(rail.center.dx, rail.center.dy),
    ];
    for (final at in empty) {
      await tester.tapAt(at);
    }
    expect(m.seeks, isEmpty);
    expect(m.underneath, empty);
    expect(rail.width, AbCarbonScope.touchTarget);

    // A drag that starts on the empty track belongs to the terminal as well.
    m.underneath.clear();
    final drag = await tester.startGesture(Offset(rail.center.dx, rail.top + 50));
    await drag.moveBy(const Offset(0, 80));
    await drag.up();
    expect(m.seeks, isEmpty);
    expect(m.underneath, [Offset(rail.center.dx, rail.top + 50)]);
  });

  testWidgets('on touch the target is the thumb: at least the minimum target '
      'tall, centred on the thumb, clamped inside the track, and a drag on it '
      'seeks', (tester) async {
    final m = await _mount(tester, density: CarbonDensity.touch);
    final target = find.byKey(TerminalHistoryScrollbar.thumbKey);
    final live = tester.getRect(target);
    expect(live.width, AbCarbonScope.touchTarget);
    expect(live.height, greaterThanOrEqualTo(AbCarbonScope.touchTarget));
    expect(live.bottom, closeTo(m.rail.bottom, 0.01));
    expect(live.right, closeTo(m.rail.right, 0.01));

    final drag = await tester.startGesture(live.center);
    await drag.moveBy(const Offset(0, -150));
    await drag.up();
    await tester.pump();
    expect(m.seeks, isNotEmpty);
    expect(m.seeks.last, lessThan(11000));
    expect(m.position.value, m.seeks.last);

    final moved = tester.getRect(target);
    expect(moved.center.dy, lessThan(live.center.dy));
    expect(moved.top, greaterThanOrEqualTo(m.rail.top));
    expect(moved.bottom, lessThanOrEqualTo(m.rail.bottom));
  });

  testWidgets('on touch a touch beside the thumb passes through while one on '
      'the thumb does not', (tester) async {
    final m = await _mount(tester, density: CarbonDensity.touch);
    final thumb = tester.getRect(find.byKey(TerminalHistoryScrollbar.thumbKey));
    // Just clear of the thumb's 44 target, still on the rail.
    final beside = Offset(thumb.center.dx, thumb.top - 8);
    await tester.tapAt(beside);
    expect(m.underneath, [beside]);
    m.underneath.clear();
    await tester.tapAt(thumb.center);
    expect(m.underneath, isEmpty);
  });

  testWidgets('drag mapping is stable while new output expands the archive', (
    tester,
  ) async {
    var end = 10000;
    var position = 10000;
    late StateSetter rebuild;
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(extensions: [kDefaultPalette]),
        home: StatefulBuilder(
          builder: (context, setState) {
            rebuild = setState;
            return Align(
              alignment: Alignment.topLeft,
              child: SizedBox(
                width: AbCarbonScope.touchTarget,
                height: 400,
                child: AbCarbonScope(
                  density: CarbonDensity.touch,
                  child: TerminalHistoryScrollbar(
                    firstRow: 0,
                    liveRow: end,
                    position: position,
                    viewportRows: 24,
                    onSeek: (row) => setState(() => position = row),
                  ),
                ),
              ),
            );
          },
        ),
      ),
    );
    final thumb = tester.getRect(find.byKey(TerminalHistoryScrollbar.thumbKey));
    final drag = await tester.startGesture(thumb.center);
    await drag.moveBy(const Offset(0, -100));
    await tester.pump();
    final before = position;
    rebuild(() => end = 20000);
    await tester.pump();
    await drag.moveBy(const Offset(0, -1));
    await tester.pump();
    expect((position - before).abs(), lessThan(50));
    await drag.up();
  });
}
