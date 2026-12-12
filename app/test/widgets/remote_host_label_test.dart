import 'package:antgrid/design/ab_theme.dart';
import 'package:antgrid/widgets/remote_host_label.dart';
import 'package:antgrid/design/widgets/ab_icon.dart';
import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

Future<void> _pump(WidgetTester tester, RemoteHostLabel label) =>
    tester.pumpWidget(
      MaterialApp(
        theme: buildAbTheme(),
        home: Scaffold(body: Center(child: label)),
      ),
    );

/// The label's own tooltip, found by its text so a tooltip added inside the
/// label later does not make a bare type finder match two.
final _hostTooltip = find.byWidgetPredicate(
  (w) => w is CarbonTooltip && w.message.startsWith('Running on'),
);

void main() {
  testWidgets('the host RAM shows on hover only, never in the label', (
    tester,
  ) async {
    await _pump(
      tester,
      const RemoteHostLabel(
        hostMachineName: 'DESKTOP-TMDH9M9',
        platform: 'windows',
        ram: 'RAM 20.0 GB / 32.0 GB',
      ),
    );

    expect(find.text('DESKTOP-TMDH9M9'), findsOneWidget);
    expect(find.textContaining('RAM'), findsNothing);
    final tooltip = tester.widget<CarbonTooltip>(_hostTooltip);
    expect(tooltip.message, 'Running on DESKTOP-TMDH9M9\nRAM 20.0 GB / 32.0 GB');
  });

  testWidgets('the host CPU is in the tooltip, never in the label', (
    tester,
  ) async {
    await _pump(
      tester,
      const RemoteHostLabel(
        hostMachineName: 'DESKTOP-TMDH9M9',
        platform: 'windows',
        ram: 'RAM 20.0 GB / 32.0 GB',
        cpuPercent: 37,
      ),
    );

    expect(find.text('DESKTOP-TMDH9M9'), findsOneWidget);
    expect(find.textContaining('%'), findsNothing);
    final tooltip = tester.widget<CarbonTooltip>(_hostTooltip);
    expect(
      tooltip.message,
      'Running on DESKTOP-TMDH9M9\nCPU 37%\nRAM 20.0 GB / 32.0 GB',
    );
  });

  testWidgets('hovering the label asks the host for its stats', (tester) async {
    var requests = 0;
    await _pump(
      tester,
      RemoteHostLabel(
        hostMachineName: 'DESKTOP-TMDH9M9',
        platform: 'windows',
        onRequestStats: () => requests++,
      ),
    );

    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: Offset.zero);
    addTearDown(mouse.removePointer);
    await mouse.moveTo(tester.getCenter(find.byType(RemoteHostLabel)));
    await tester.pump();

    expect(requests, 1);
  });

  testWidgets('a host that has not reported names itself alone on hover', (
    tester,
  ) async {
    await _pump(
      tester,
      const RemoteHostLabel(hostMachineName: 'DESKTOP-TMDH9M9', platform: null),
    );

    final tooltip = tester.widget<CarbonTooltip>(_hostTooltip);
    expect(tooltip.message, 'Running on DESKTOP-TMDH9M9');
  });

  CarbonIcons glyph(WidgetTester tester) => tester
      .widget<CarbonIcon>(
        find.descendant(
          of: find.byType(RemoteHostLabel),
          matching: find.byType(CarbonIcon),
        ),
      )
      .icon;

  for (final (platform, expected) in <(String?, CarbonIcons)>[
    (null, CarbonIcons.laptop),
    ('windows', CarbonIcons.laptop),
    ('macos', CarbonIcons.laptop),
    ('ios', CarbonIcons.mobile),
    ('android', CarbonIcons.mobile),
    ('plan9', CarbonIcons.serverDns),
  ]) {
    testWidgets('the glyph for platform $platform is $expected', (tester) async {
      await _pump(
        tester,
        RemoteHostLabel(hostMachineName: 'box', platform: platform),
      );
      expect(glyph(tester), expected);
    });
  }

  testWidgets('it is a quiet label, nothing to press, with no Antgrid pieces', (
    tester,
  ) async {
    await _pump(
      tester,
      const RemoteHostLabel(hostMachineName: 'box', platform: 'linux'),
    );

    expect(find.text('box'), findsOneWidget);
    expect(find.byType(CarbonButton), findsNothing);
    expect(find.byType(GestureDetector), findsNothing);
    expect(find.byType(AbIcon), findsNothing);
  });

  testWidgets('an empty name degrades to "Remote host"', (tester) async {
    await _pump(
      tester,
      const RemoteHostLabel(hostMachineName: '', platform: null),
    );
    expect(find.text('Remote host'), findsOneWidget);
  });
}
