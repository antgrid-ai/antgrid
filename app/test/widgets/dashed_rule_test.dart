import 'package:antgrid/widgets/dashed_rule.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('DashedOutline paints with its painter', (tester) async {
    await tester.pumpWidget(
      const Directionality(
        textDirection: TextDirection.ltr,
        child: DashedOutline(
          color: Color(0xFF0000FF),
          child: SizedBox(width: 80, height: 40),
        ),
      ),
    );
    final paint = tester.widget<CustomPaint>(
      find.descendant(
        of: find.byType(DashedOutline),
        matching: find.byType(CustomPaint),
      ),
    );
    expect(paint.foregroundPainter, isA<DashedOutlinePainter>());
  });

  testWidgets('DashedUnderline paints with its painter', (tester) async {
    await tester.pumpWidget(
      const Directionality(
        textDirection: TextDirection.ltr,
        child: DashedUnderline(
          color: Color(0xFF0000FF),
          child: SizedBox(width: 80, height: 40),
        ),
      ),
    );
    final paint = tester.widget<CustomPaint>(
      find.descendant(
        of: find.byType(DashedUnderline),
        matching: find.byType(CustomPaint),
      ),
    );
    expect(paint.foregroundPainter, isA<DashedUnderlinePainter>());
  });
}
