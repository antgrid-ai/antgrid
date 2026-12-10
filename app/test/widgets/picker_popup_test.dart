import 'package:antgrid/design/ab_carbon.dart';
import 'package:antgrid/widgets/picker_popup.dart';
import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/material.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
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
  final actions = <Object?>[];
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
              actions: const [
                PickerPopupRow<Object?>(value: 'open', label: 'Open folder…'),
              ],
              onAction: h.actions.add,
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
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    // Opens on Beta (the pick); Gamma is skipped on the way to Delta.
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

  testWidgets('action rows report through onAction', (tester) async {
    final h = await _pump(tester, filterPlaceholder: null);
    await _open(tester, h);
    await tester.tap(find.text('Open folder…'));
    await tester.pumpAndSettle();
    expect(h.actions, ['open']);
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

  Finder rowFill(String label) => find.ancestor(
    of: find.text(label),
    matching: find.byWidgetPredicate(
      (w) =>
        w is DecoratedBox &&
        (w.decoration as BoxDecoration).color != null &&
        (w.decoration as BoxDecoration).boxShadow == null,
    ),
  );

  testWidgets('opens with the selected row highlighted', (tester) async {
    final h = await _pump(tester);
    await _open(tester, h);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(h.selected, ['beta']);
  });

  testWidgets('hover moves the highlight so only one row is filled', (
    tester,
  ) async {
    final h = await _pump(tester);
    await _open(tester, h);
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: Offset.zero);
    addTearDown(mouse.removePointer);
    await mouse.moveTo(tester.getCenter(find.text('Delta')));
    await tester.pump();
    expect(rowFill('Delta'), findsWidgets);
    expect(rowFill('Beta'), findsNothing);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(h.selected, ['delta']);
  });

  testWidgets('a pointer press fills the row before it is chosen', (
    tester,
  ) async {
    final h = await _pump(tester);
    await _open(tester, h);
    final touch = await tester.startGesture(tester.getCenter(find.text('Alpha')));
    // A list long enough to scroll holds the press until it cannot be a drag.
    await tester.pump(kPressTimeout);
    expect(rowFill('Alpha'), findsWidgets);
    await touch.cancel();
    await tester.pumpAndSettle();
  });

  testWidgets('Tab closes the popup', (tester) async {
    final h = await _pump(tester);
    await _open(tester, h);
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pumpAndSettle();
    expect(h.controller.isOpen, isFalse);
    expect(h.selected, isEmpty);
  });

  testWidgets('no-filter list: Space chooses, Home/End and wrap navigate', (
    tester,
  ) async {
    final h = await _pump(tester, filterPlaceholder: null);
    await _open(tester, h);
    await tester.sendKeyEvent(LogicalKeyboardKey.home);
    await tester.sendKeyEvent(LogicalKeyboardKey.end);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await tester.pump();
    // End is Delta; Down wraps to the action row drawn at the top.
    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    await tester.pumpAndSettle();
    expect(h.actions, ['open']);
    expect(h.selected, isEmpty);
  });

  testWidgets('actions sit above the filter, which sits above the list', (
    tester,
  ) async {
    final h = await _pump(tester);
    await _open(tester, h);
    final action = tester.getRect(find.text('Open folder…'));
    final filter = tester.getRect(find.byType(CarbonSearch));
    final first = tester.getRect(find.text('Alpha'));
    expect(action.bottom, lessThanOrEqualTo(filter.top));
    expect(filter.bottom, lessThanOrEqualTo(first.top));
  });

  testWidgets('typing highlights the first match, not the action above it', (
    tester,
  ) async {
    final h = await _pump(tester);
    await _open(tester, h);
    await tester.enterText(find.byType(EditableText), 'a');
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(h.selected, ['alpha']);
    expect(h.actions, isEmpty);
  });

  testWidgets('a long list shows five and a half rows, then scrolls', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(800, 2000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final h = await _pump(
      tester,
      sections: [
        PickerPopupSection<String>(
          rows: [
            for (var i = 0; i < 30; i++)
              PickerPopupRow(value: 'row$i', label: 'Row $i'),
          ],
        ),
      ],
    );
    await _open(tester, h);
    final t = CarbonTheme.of(tester.element(find.text('Row 0')));
    final list = find.ancestor(
      of: find.text('Row 0'),
      matching: find.byType(SingleChildScrollView),
    );
    expect(
      tester.getSize(list).height,
      kPickerListMaxRows * t.controlHeight + CarbonSpacing.spacing02 * 2,
    );
    expect(find.text('Row 29').hitTestable(), findsNothing);
  });

  testWidgets('disabled rows show the forbidden cursor', (tester) async {
    final h = await _pump(tester);
    await _open(tester, h);
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: Offset.zero);
    addTearDown(mouse.removePointer);
    await mouse.moveTo(tester.getCenter(find.text('Gamma')));
    await tester.pump();
    expect(
      RendererBinding.instance.mouseTracker.debugDeviceActiveCursor(1),
      SystemMouseCursors.forbidden,
    );
  });
}
