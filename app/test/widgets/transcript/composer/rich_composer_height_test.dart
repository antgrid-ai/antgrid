// The chat editor grows with its text only up to a cap, then scrolls inside
// itself, so the composer's control row (and its send key) stays on screen
// however long the prompt gets.
import 'package:antgrid/widgets/transcript/composer/composer_controller.dart';
import 'package:antgrid/widgets/transcript/composer/rich_composer.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('a long prompt is capped and keeps the row below it visible', (
    tester,
  ) async {
    final controller = ComposerController();
    addTearDown(controller.dispose);
    const rowKey = Key('row-below');

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Align(
            alignment: Alignment.bottomCenter,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                RichComposer(controller: controller, onSend: () {}),
                const SizedBox(key: rowKey, height: 44),
              ],
            ),
          ),
        ),
      ),
    );
    controller.appendText(List.filled(60, 'a line of prompt text').join('\n'));
    await tester.pumpAndSettle();

    final editor = tester.getSize(find.byType(RichComposer));
    expect(editor.height, lessThanOrEqualTo(176));
    final screen = tester.getSize(find.byType(Scaffold));
    final row = tester.getRect(find.byKey(rowKey));
    expect(row.bottom, lessThanOrEqualTo(screen.height));
    expect(tester.takeException(), isNull);

    // Drains the editor's own timers before the binding checks for leftovers.
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 1));
  });
}
