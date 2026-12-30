import 'dart:ui' show PointerDeviceKind;

import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

/// Long enough for a held press to count while another recognizer wants it too.
const Duration leadHold = Duration(milliseconds: 200);

CarbonColors _colors(WidgetTester tester, Finder row) =>
    CarbonTheme.of(tester.element(row)).colors;

/// What [row] paints first: its own fill, before anything inside it.
void expectLeadRowFill(
  WidgetTester tester,
  Finder row,
  Color Function(CarbonColors c) color,
) => expect(
  tester.renderObject(row),
  paints..rect(color: color(_colors(tester, row))),
);

void expectNoLeadRowFill(WidgetTester tester, Finder row) {
  final c = _colors(tester, row);
  for (final fill in [c.layerHover01, c.layerActive01]) {
    expect(tester.renderObject(row), isNot(paints..rect(color: fill)));
  }
}

/// Whether [row] paints the focus ring round itself, not round a link in it.
bool _ringed(WidgetTester tester, Finder row) {
  final focus = _colors(tester, row).focus;
  final box = tester.renderObject<RenderBox>(row);
  final ring = paints..something((method, args) {
    if (method != #drawRect) return false;
    final rect = args[0] as Rect;
    final paint = args[1] as Paint;
    return paint.style == PaintingStyle.stroke &&
        paint.color.toARGB32() == focus.toARGB32() &&
        rect.width > box.size.width - 4;
  });
  return wrapMatcher(ring).matches(box, <Object?, Object?>{});
}

/// Moves the keyboard focus on until [row] has it.
Future<void> leadTabTo(WidgetTester tester, Finder row) async {
  for (var i = 0; i < 30 && !_ringed(tester, row); i++) {
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pump();
  }
  expect(_ringed(tester, row), isTrue, reason: 'the row takes keyboard focus');
}

/// Puts [row] through hover, press, keyboard focus, click, Enter and Space, or
/// through a touch on a phone. [acted] runs after each of them that should act
/// and checks that the row acted once.
Future<void> expectLeadRowStates(
  WidgetTester tester,
  Finder row, {
  required bool phone,
  required void Function(String how) acted,
}) async {
  expectNoLeadRowFill(tester, row);
  if (phone) {
    final finger = await tester.startGesture(tester.getCenter(row));
    await tester.pump(leadHold);
    expectLeadRowFill(tester, row, (c) => c.layerActive01);
    await finger.up();
    await tester.pump();
    acted('touch');
    expectNoLeadRowFill(tester, row);
    return;
  }
  final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
  await mouse.addPointer(location: const Offset(-1, -1));
  await mouse.moveTo(tester.getCenter(row));
  await tester.pump();
  expectLeadRowFill(tester, row, (c) => c.layerHover01);
  await mouse.down(tester.getCenter(row));
  await tester.pump(leadHold);
  expectLeadRowFill(tester, row, (c) => c.layerActive01);
  await mouse.up();
  await tester.pump();
  acted('click');
  expect(_ringed(tester, row), isFalse, reason: 'a click leaves no ring');
  expectLeadRowFill(tester, row, (c) => c.layerHover01);
  await mouse.removePointer();
  await tester.pump();
  expectNoLeadRowFill(tester, row);

  await leadTabTo(tester, row);
  for (final (key, name) in [
    (LogicalKeyboardKey.enter, 'Enter'),
    (LogicalKeyboardKey.space, 'Space'),
  ]) {
    await tester.sendKeyEvent(key);
    await tester.pump();
    acted(name);
  }
}

/// Holds a press on [link] inside [row]: the link acts and the row neither
/// shows the press as its own nor acts.
Future<void> expectLeadLinkPressIsItsOwn(
  WidgetTester tester, {
  required Finder row,
  required Finder link,
  required void Function() acted,
}) async {
  final mouse = await tester.startGesture(
    tester.getCenter(link),
    kind: PointerDeviceKind.mouse,
  );
  await tester.pump(leadHold);
  final active = _colors(tester, row).layerActive01;
  expect(tester.renderObject(row), isNot(paints..rect(color: active)));
  await mouse.up();
  await tester.pump();
  acted();
  // The next press on the row itself is the row's again.
  final again = await tester.startGesture(
    tester.getTopLeft(row) + const Offset(3, 3),
    kind: PointerDeviceKind.mouse,
  );
  await tester.pump(leadHold);
  expectLeadRowFill(tester, row, (c) => c.layerActive01);
  await again.cancel();
  await mouse.removePointer();
  await tester.pump();
}
