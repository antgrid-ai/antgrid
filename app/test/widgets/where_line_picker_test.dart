import 'package:antgrid/design/ab_carbon.dart';
import 'package:antgrid/widgets/dashed_rule.dart';
import 'package:flutter/gestures.dart';
import 'package:antgrid/widgets/new_session/where_line_picker.dart';
import 'package:antgrid/widgets/picker_popup.dart';
import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

const _sections = [
  PickerPopupSection<String>(
    rows: [
      PickerPopupRow(value: 'a', label: 'alpha', secondary: 'first'),
      PickerPopupRow(value: 'b', label: 'beta'),
    ],
  ),
];

Widget _host({
  required Widget Function(List<String> picked, List<bool> opens) picker,
  List<String>? picked,
  List<bool>? opens,
  CarbonDensity density = CarbonDensity.compact,
}) {
  final p = picked ?? <String>[];
  final o = opens ?? <bool>[];
  return MaterialApp(
    home: Scaffold(
      body: Align(
        alignment: Alignment.topLeft,
        child: AbCarbonScope(density: density, child: picker(p, o)),
      ),
    ),
  );
}

WhereLinePicker<String> _picker(
  List<String> picked,
  List<bool> opens, {
  String label = 'main',
  bool enabled = true,
  bool attention = false,
  List<PickerPopupRow<Object?>> actions = const [],
  List<Object?>? actionPicked,
}) => WhereLinePicker<String>(
  icon: CarbonIcons.branch,
  label: label,
  field: 'Branch',
  sections: _sections,
  enabled: enabled,
  attention: attention,
  actions: actions,
  onAction: actionPicked?.add,
  onSelected: picked.add,
  onOpenChanged: opens.add,
);

void main() {
  testWidgets('the trigger is drawn as the agent and mode pickers are', (
    tester,
  ) async {
    await tester.pumpWidget(_host(picker: (p, o) => _picker(p, o)));
    await tester.pumpAndSettle();

    final t = CarbonTheme.of(tester.element(find.byType(WhereLinePicker<String>)));
    final button = tester.widget<CarbonButton>(
      find.descendant(
        of: find.byType(WhereLinePicker<String>),
        matching: find.byType(CarbonButton),
      ),
    );
    expect(button.kind, CarbonButtonKind.ghost);
    expect(button.neutral, isTrue);
    final text = tester.widget<Text>(find.text('main'));
    expect(text.style?.fontFamily, t.typography.control.fontFamily);
    expect(text.style?.color, t.colors.textPrimary);
    expect(
      find.byWidgetPredicate(
        (w) => w is CustomPaint && w.foregroundPainter is DashedUnderlinePainter,
      ),
      findsNothing,
    );
  });

  testWidgets('the trigger names its field for assistive technology', (
    tester,
  ) async {
    final handle = tester.ensureSemantics();
    await tester.pumpWidget(_host(picker: (p, o) => _picker(p, o)));
    await tester.pumpAndSettle();

    expect(find.bySemanticsLabel('Branch: main'), findsOneWidget);
    handle.dispose();
  });

  testWidgets('opening lists the rows below the trigger and a pick reports', (
    tester,
  ) async {
    final picked = <String>[];
    final opens = <bool>[];
    await tester.pumpWidget(
      _host(picked: picked, opens: opens, picker: (p, o) => _picker(p, o)),
    );
    await tester.pumpAndSettle();

    final trigger = tester.getRect(find.byType(WhereLinePicker<String>));
    await tester.tap(find.byType(WhereLinePicker<String>));
    await tester.pumpAndSettle();

    expect(opens, [true]);
    expect(tester.getTopLeft(find.text('alpha')).dy, greaterThan(trigger.bottom));

    await tester.tap(find.text('beta'));
    await tester.pumpAndSettle();

    expect(picked, ['b']);
    expect(opens, [true, false]);
    expect(find.text('alpha'), findsNothing);
  });

  testWidgets('an action row reports without selecting', (tester) async {
    final picked = <String>[];
    final actionPicked = <Object?>[];
    await tester.pumpWidget(
      _host(
        picked: picked,
        picker: (p, o) => _picker(
          p,
          o,
          actions: const [
            PickerPopupRow<Object?>(value: 'open', label: 'Open folder…'),
          ],
          actionPicked: actionPicked,
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byType(WhereLinePicker<String>));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Open folder…'));
    await tester.pumpAndSettle();

    expect(actionPicked, ['open']);
    expect(picked, isEmpty);
  });

  testWidgets('a disabled trigger does not open', (tester) async {
    final opens = <bool>[];
    await tester.pumpWidget(
      _host(opens: opens, picker: (p, o) => _picker(p, o, enabled: false)),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byType(WhereLinePicker<String>));
    await tester.pumpAndSettle();

    expect(opens, isEmpty);
    expect(find.text('alpha'), findsNothing);
  });

  testWidgets('a long label ellipsizes in a narrow flexible slot', (
    tester,
  ) async {
    await tester.pumpWidget(
      _host(
        picker: (p, o) => SizedBox(
          width: 160,
          child: Row(
            children: [
              Flexible(
                child: _picker(
                  p,
                  o,
                  label: 'a-very-long-branch-name-that-cannot-fit/feature',
                ),
              ),
            ],
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(
      tester.getSize(find.byType(WhereLinePicker<String>)).width,
      lessThanOrEqualTo(160),
    );
    expect(
      tester
          .widget<Text>(find.textContaining('a-very-long'))
          .overflow,
      TextOverflow.ellipsis,
    );
  });

  testWidgets('a slot below the labelled minimum sheds to the glyph alone', (
    tester,
  ) async {
    await tester.pumpWidget(
      _host(
        picker: (p, o) => SizedBox(
          width: 100,
          child: Row(
            children: [
              Flexible(
                child: _picker(
                  p,
                  o,
                  label: 'a-very-long-branch-name-that-cannot-fit/feature',
                ),
              ),
            ],
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(
      tester.getSize(find.byType(WhereLinePicker<String>)).width,
      lessThanOrEqualTo(100),
    );
    expect(find.textContaining('a-very-long'), findsNothing);
    expect(find.byType(CarbonButton), findsOneWidget);
  });

  testWidgets('the trigger lays out inside an unbounded width', (tester) async {
    await tester.pumpWidget(
      _host(
        picker: (p, o) => SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Row(children: [_picker(p, o)]),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
  });

  testWidgets('a value still to choose draws its label and glyph as a link', (
    tester,
  ) async {
    await tester.pumpWidget(
      _host(picker: (p, o) => _picker(p, o, attention: true)),
    );
    await tester.pumpAndSettle();
    final t = CarbonTheme.of(tester.element(find.byType(WhereLinePicker<String>)));
    CarbonIcon glyph() =>
        tester.widget<CarbonIcon>(find.byWidgetPredicate(
          (w) => w is CarbonIcon && w.icon == CarbonIcons.branch,
        ));
    expect(tester.widget<Text>(find.text('main')).style?.color, t.colors.linkPrimary);
    expect(glyph().color, t.colors.linkPrimary);

    await tester.pumpWidget(
      _host(
        picker: (p, o) => _picker(p, o, attention: true, enabled: false),
      ),
    );
    await tester.pumpAndSettle();
    expect(tester.widget<Text>(find.text('main')).style?.color, t.colors.textDisabled);
    expect(glyph().color, isNot(t.colors.linkPrimary));
  });

  testWidgets('the chevron turns half a revolution while open', (tester) async {
    await tester.pumpWidget(_host(picker: (p, o) => _picker(p, o)));
    await tester.pumpAndSettle();
    AnimatedRotation chevron() => tester.widget<AnimatedRotation>(
      find.descendant(
        of: find.byType(WhereLinePicker<String>),
        matching: find.byType(AnimatedRotation),
      ),
    );
    expect(chevron().turns, 0);

    await tester.tap(find.byType(WhereLinePicker<String>));
    await tester.pumpAndSettle();
    expect(chevron().turns, 0.5);
  });

  testWidgets('hover and press fill with the ghost button colours', (
    tester,
  ) async {
    await tester.pumpWidget(
      _host(
        picker: (p, o) => CarbonLayer(level: 2, child: _picker(p, o)),
      ),
    );
    await tester.pumpAndSettle();
    final t = CarbonTheme.of(tester.element(find.byType(WhereLinePicker<String>)));

    Color? fill() => tester
        .widgetList<DecoratedBox>(
          find.descendant(
            of: find.byType(WhereLinePicker<String>),
            matching: find.byType(DecoratedBox),
          ),
        )
        .map((d) => d.decoration)
        .whereType<BoxDecoration>()
        .map((d) => d.color)
        .whereType<Color>()
        .firstOrNull;

    final center = tester.getCenter(find.byType(WhereLinePicker<String>));
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: Offset.zero);
    addTearDown(mouse.removePointer);
    await mouse.moveTo(center);
    await tester.pump();
    expect(fill(), t.colors.backgroundHover);

    await mouse.down(center);
    await tester.pump();
    expect(fill(), t.colors.backgroundActive);
    await mouse.up();
    await tester.pumpAndSettle();
  });

  testWidgets('focus returns to the trigger after a pointer open and a pick', (
    tester,
  ) async {
    await tester.pumpWidget(
      _host(
        picker: (p, o) => Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const SizedBox(width: 200, child: TextField(autofocus: true)),
            _picker(p, o),
          ],
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byType(WhereLinePicker<String>));
    await tester.pumpAndSettle();
    await tester.tap(find.text('beta'));
    await tester.pumpAndSettle();

    expect(
      FocusManager.instance.primaryFocus?.debugLabel,
      'Where line picker',
    );
  });

  for (final density in CarbonDensity.values) {
    testWidgets('${density.name}: the trigger is at least one target tall', (
      tester,
    ) async {
      await tester.pumpWidget(
        _host(density: density, picker: (p, o) => _picker(p, o)),
      );
      await tester.pumpAndSettle();

      final t = CarbonTheme.of(
        tester.element(find.byType(WhereLinePicker<String>)),
      );
      expect(
        tester.getSize(find.byType(WhereLinePicker<String>)).height,
        greaterThanOrEqualTo(t.minTarget),
      );
      // Under loose bounds the trigger hugs its content instead of filling the
      // slot, so a popup anchored to it opens beside it, not off-screen.
      expect(
        tester.getSize(find.byType(WhereLinePicker<String>)).height,
        lessThan(t.minTarget * 2),
      );
    });
  }
}
