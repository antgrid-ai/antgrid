import 'package:antgrid/design/ab_carbon.dart';
import 'package:antgrid/design/ab_theme.dart';
import 'package:antgrid/widgets/attach_progress.dart';
import 'package:antgrid/widgets/terminal_upload_strip.dart';
import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

Widget _harness(AttachProgress progress) => MaterialApp(
  theme: buildAbTheme(),
  home: AbCarbonScope(
    child: Scaffold(
      body: Align(
        alignment: Alignment.topLeft,
        child: TerminalUploadStrip(progress: progress),
      ),
    ),
  ),
);

void main() {
  testWidgets('leads with the status, so a long name cannot push it off', (
    tester,
  ) async {
    const name = 'screenshot-2026-11-05-at-16.52.49-from-the-phone.png';
    await tester.pumpWidget(_harness(const AttachProgress.staging(name)));

    final text = tester.widget<Text>(find.textContaining(name));
    expect(text.data, startsWith('uploading…'));
    expect(text.overflow, TextOverflow.ellipsis);
    expect(tester.takeException(), isNull);
  });

  testWidgets('shows the percent and a determinate bar while sending', (
    tester,
  ) async {
    await tester.pumpWidget(
      _harness(
        const AttachProgress.tick(fileName: 'a.png', sent: 50, total: 100),
      ),
    );

    expect(find.textContaining('50%'), findsOneWidget);
    final bar = tester.widget<CarbonProgressBar>(find.byType(CarbonProgressBar));
    expect(bar.value, 0.5);
    expect(bar.status, CarbonProgressBarStatus.active);
  });

  testWidgets('finishing rests static and done ends on a finished bar', (
    tester,
  ) async {
    await tester.pumpWidget(
      _harness(
        const AttachProgress.tick(fileName: 'a.png', sent: 100, total: 100),
      ),
    );
    var bar = tester.widget<CarbonProgressBar>(find.byType(CarbonProgressBar));
    expect(bar.value, isNull);
    expect(bar.animateIndeterminate, isFalse);

    await tester.pumpWidget(
      _harness(
        const AttachProgress(
          fileName: 'a.png',
          phase: AttachPhase.done,
          sent: 100,
          total: 100,
        ),
      ),
    );
    bar = tester.widget<CarbonProgressBar>(find.byType(CarbonProgressBar));
    expect(bar.status, CarbonProgressBarStatus.finished);
    expect(
      find.byWidgetPredicate(
        (w) => w is CarbonIcon && w.icon == CarbonIcons.checkmarkFilled,
      ),
      findsOneWidget,
    );
  });
}
