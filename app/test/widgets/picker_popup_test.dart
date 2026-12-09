import 'package:antgrid/design/ab_carbon.dart';
import 'package:antgrid/widgets/picker_popup.dart';
import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

const _sections = [
  PickerPopupSection<String>(
    header: 'Recent',
    rows: [
      PickerPopupRow(value: 'alpha', label: 'Alpha', secondary: 'first one'),
      PickerPopupRow(value: 'beta', label: 'Beta', selected: true),
    ],
  ),
  PickerPopupSection<String>(
    header: 'Other',
    rows: [
      PickerPopupRow(
        value: 'gamma',
        label: 'Gamma',
        enabled: false,
        disabledReason: 'Offline',
      ),
      PickerPopupRow(value: 'delta', label: 'Delta'),
    ],
  ),
];

class _Harness {
  final controller = CarbonPopupController();
  final trigger = FocusNode();
  final selected = <String>[];
  final footer = <Object?>[];
  final opens = <bool>[];
}

Future<_Harness> _pump(
  WidgetTester tester, {
  List<PickerPopupSection<String>> sections = _sections,
  String? filterPlaceholder = 'Filter',
  bool loading = false,
  String? errorText,
  String? emptyText = 'Nothing here',
}) async {
  final h = _Harness();
  addTearDown(h.controller.dispose);
  addTearDown(h.trigger.dispose);
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: AbCarbonScope(
          child: Align(
            alignment: Alignment.topLeft,
            child: PickerPopup<String>(
              controller: h.controller,
              sections: sections,
              filterPlaceholder: filterPlaceholder,
              loading: loading,
              errorText: errorText,
              emptyText: emptyText,
              semanticLabel: 'Pick one',
              footer: const [
                PickerPopupRow<Object?>(value: 'open', label: 'Open folder…'),
              ],
              onFooter: h.footer.add,
              onSelected: h.selected.add,
              onOpenChanged: h.opens.add,
              child: CarbonButton(
                focusNode: h.trigger,
                label: 'Trigger',
                onPressed: h.controller.toggle,
              ),
            ),
          ),
        ),
      ),
    ),
  );
  h.trigger.requestFocus();
  await tester.pump();
  return h;
}

Future<void> _open(WidgetTester tester, _Harness h) async {
  h.controller.open();
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('renders sections, headers, second lines and the checkmark', (
    tester,
  ) async {
    final h = await _pump(tester);
    await _open(tester, h);
    expect(find.text('Recent'), findsOneWidget);
    expect(find.text('Other'), findsOneWidget);
    expect(find.text('first one'), findsOneWidget);
    expect(find.text('Open folder…'), findsOneWidget);
    expect(
      find.byWidgetPredicate(
        (w) => w is CarbonIcon && w.icon == CarbonIcons.checkmark,
      ),
      findsOneWidget,
    );
  });

  testWidgets('filter narrows rows and shows emptyText when none match', (
    tester,
  ) async {
    final h = await _pump(tester);
    await _open(tester, h);
    await tester.enterText(find.byType(EditableText), 'del');
    await tester.pumpAndSettle();
    expect(find.text('Delta'), findsOneWidget);
    expect(find.text('Alpha'), findsNothing);
    expect(find.text('Open folder…'), findsOneWidget);
    await tester.enterText(find.byType(EditableText), 'zzz');
    await tester.pumpAndSettle();
    expect(find.text('Nothing here'), findsOneWidget);
  });

  testWidgets('arrow keys and Enter select, skipping disabled rows', (
    tester,
  ) async {
    final h = await _pump(tester);
    await _open(tester, h);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    // Alpha -> Beta -> (Gamma skipped) Delta.
    expect(h.selected, ['delta']);
    expect(h.controller.isOpen, isFalse);
  });

  testWidgets('Escape closes and returns focus to the trigger', (tester) async {
    final h = await _pump(tester);
    await _open(tester, h);
    expect(h.trigger.hasFocus, isFalse);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await tester.pumpAndSettle();
    expect(h.controller.isOpen, isFalse);
    expect(h.trigger.hasFocus, isTrue);
  });

  testWidgets('disabled rows are not tappable', (tester) async {
    final h = await _pump(tester);
    await _open(tester, h);
    await tester.tap(find.text('Gamma'));
    await tester.pumpAndSettle();
    expect(h.selected, isEmpty);
    expect(h.controller.isOpen, isTrue);
    await tester.tap(find.text('Alpha'));
    await tester.pumpAndSettle();
    expect(h.selected, ['alpha']);
  });

  testWidgets('footer rows report through onFooter', (tester) async {
    final h = await _pump(tester, filterPlaceholder: null);
    await _open(tester, h);
    await tester.tap(find.text('Open folder…'));
    await tester.pumpAndSettle();
    expect(h.footer, ['open']);
    expect(h.selected, isEmpty);
  });

  testWidgets('onOpenChanged fires true then false', (tester) async {
    final h = await _pump(tester);
    await _open(tester, h);
    h.controller.close();
    await tester.pumpAndSettle();
    expect(h.opens, [true, false]);
  });

  testWidgets('loading and error states render', (tester) async {
    final h = await _pump(tester, loading: true, errorText: 'Could not load');
    h.controller.open();
    // The active spinner animates forever, so settling never completes.
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('Loading…'), findsOneWidget);
    expect(find.text('Could not load'), findsOneWidget);
  });
}
