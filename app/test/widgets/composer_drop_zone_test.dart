import 'package:antgrid/design/ab_carbon.dart';
import 'package:antgrid/design/ab_theme.dart';
import 'package:antgrid/widgets/dashed_rule.dart';
import 'package:antgrid/widgets/new_session/composer_drop_zone.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:super_drag_and_drop/super_drag_and_drop.dart';

Widget _host(Widget child) => MaterialApp(
  theme: buildAbTheme(),
  home: Scaffold(body: AbCarbonScope(child: child)),
);

void main() {
  testWidgets('overlay shows the drop copy and the hint', (tester) async {
    await tester.pumpWidget(
      _host(const SizedBox(width: 300, height: 200, child: ComposerDropOverlay(hint: 'Copied to the project'))),
    );
    expect(find.text('Drop to attach'), findsOneWidget);
    expect(find.text('Copied to the project'), findsOneWidget);
    expect(find.byType(DashedOutline), findsOneWidget);
  });

  testWidgets('mobile returns the child without a drop region', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    await tester.pumpWidget(
      _host(
        ComposerDropZone(
          enabled: true,
          hint: 'h',
          onFiles: (_) {},
          child: const Text('inner'),
        ),
      ),
    );
    expect(find.text('inner'), findsOneWidget);
    expect(find.byType(DropRegion), findsNothing);
    debugDefaultTargetPlatformOverride = null;
  });

  testWidgets('toggling enabled keeps the child mounted', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    Widget zone(bool enabled) => _host(
      ComposerDropZone(
        enabled: enabled,
        hint: 'h',
        onFiles: (_) {},
        child: const _Counter(),
      ),
    );
    await tester.pumpWidget(zone(true));
    await tester.tap(find.byType(_Counter));
    await tester.pump();
    expect(find.text('1'), findsOneWidget);

    await tester.pumpWidget(zone(false));
    expect(find.byType(DropRegion), findsOneWidget);
    expect(find.text('1'), findsOneWidget);
    debugDefaultTargetPlatformOverride = null;
  });
}

class _Counter extends StatefulWidget {
  const _Counter();

  @override
  State<_Counter> createState() => _CounterState();
}

class _CounterState extends State<_Counter> {
  int _n = 0;

  @override
  Widget build(BuildContext context) => GestureDetector(
    onTap: () => setState(() => _n++),
    child: Text('$_n'),
  );
}
