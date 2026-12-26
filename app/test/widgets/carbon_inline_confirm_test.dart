import 'package:antgrid/design/ab_carbon.dart';
import 'package:antgrid/widgets/carbon_inline_confirm.dart';
import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late int confirmed;
  late int cancelled;

  Future<void> pump(WidgetTester tester, {bool busy = false}) async {
    confirmed = cancelled = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: AbCarbonScope(
          child: CarbonInlineConfirm(
            title: 'Turn off Memory',
            body: 'Everything saved stays.',
            confirmLabel: 'Turn off',
            danger: true,
            busy: busy,
            onConfirm: () => confirmed++,
            onCancel: () => cancelled++,
          ),
        ),
      ),
    );
    await tester.pump();
  }

  testWidgets('opens on Cancel, so Enter does not destroy anything', (
    tester,
  ) async {
    await pump(tester);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();
    expect(confirmed, 0);
    expect(cancelled, 1);
  });

  testWidgets('Escape cancels', (tester) async {
    await pump(tester);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    expect(cancelled, 1);
  });

  testWidgets('the confirming button comes first', (tester) async {
    await pump(tester);
    expect(
      tester.getTopLeft(find.text('Turn off')).dx,
      lessThan(tester.getTopLeft(find.text('Cancel')).dx),
    );
    await tester.tap(find.text('Turn off'));
    expect(confirmed, 1);
  });

  testWidgets('while busy nothing answers twice or cancels', (tester) async {
    await pump(tester, busy: true);
    await tester.tap(find.byType(CarbonButton).first, warnIfMissed: false);
    await tester.tap(find.byType(CarbonButton).last, warnIfMissed: false);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    expect(confirmed, 0);
    expect(cancelled, 0);
  });
}
