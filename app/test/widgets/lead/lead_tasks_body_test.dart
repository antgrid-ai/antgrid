import 'package:antgrid/design/ab_carbon.dart';
import 'package:antgrid/design/ab_theme.dart';
import 'package:antgrid/models/lead_state.dart';
import 'package:antgrid/providers/now_ticker.dart';
import 'package:antgrid/widgets/lead/lead_tasks_body.dart';
import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../lead/lead_fixtures.dart';

Future<void> _pump(
  WidgetTester tester, {
  required Size size,
  LeadStateModel? state,
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = size;
  addTearDown(tester.view.reset);
  final phone = size.width < 600;
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        ...leadTestOverrides(state: state ?? leadTasksViewFixture()),
        nowMinuteProvider.overrideWith(
          (ref) => Stream.value(DateTime(2026, 12, 12, 11, 2)),
        ),
      ],
      child: MaterialApp(
        theme: buildAbTheme(),
        home: AbCarbonScope(
          density: phone ? CarbonDensity.touch : CarbonDensity.compact,
          child: Scaffold(
            body: SingleChildScrollView(
              child: LeadTasksBody(
                state: state ?? leadTasksViewFixture(),
                sessionId: 's1',
              ),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pump();
  await tester.pump();
}

Finder _header(String label, {bool open = true}) => find.byWidgetPredicate(
  (w) => w is CarbonInteraction && w.label == label && w.expanded == open,
);

void main() {
  for (final entry in {
    'phone': const Size(390, 844),
    'desktop': const Size(1280, 800),
  }.entries) {
    group(entry.key, () {
      testWidgets('groups run in order with counts, closed folded', (
        tester,
      ) async {
        await _pump(
          tester,
          size: entry.value,
          state: leadStateFixture(
            tasks: [
              leadTaskJson('n1', state: 'needs_you', needsYouIds: ['ny1']),
              leadTaskJson('n2', state: 'needs_you', needsYouIds: ['ny2']),
              leadTaskJson('w1'),
              for (var i = 0; i < 4; i++) leadTaskJson('q$i', state: 'queued'),
              leadTaskJson('d1', state: 'done', finishedAt: leadAt(11, 0)),
            ],
            doneCount: 4,
          ),
        );
        final heads = [
          'Needs you · 2',
          'Working · 1',
          'Waiting · 4',
          'Ready for review · 1',
          'Done and cancelled · 4',
        ];
        Finder head(String h) => _header(h, open: h != heads.last);
        for (final h in heads) {
          expect(head(h), findsOneWidget, reason: h);
        }
        final ys = [for (final h in heads) tester.getTopLeft(head(h)).dy];
        expect([...ys]..sort(), ys);
        await tester.ensureVisible(head(heads.last));
        await tester.pump();
        await tester.tap(head(heads.last));
        await tester.pump();
        expect(_header(heads.last), findsOneWidget);
      });

      testWidgets('each waiting task states why', (tester) async {
        await _pump(tester, size: entry.value);
        expect(find.text('Waiting for a slot (3 of 3 in use)'), findsOneWidget);
        expect(find.text('Waits on Task t-work'), findsNWidgets(2));
        expect(find.text('a design call'), findsOneWidget);
        expect(find.textContaining('idle'), findsNothing);
        expect(find.textContaining('stuck'), findsNothing);
      });
    });
  }

  testWidgets('a paused orchestrator is the reason queued tasks wait', (
    tester,
  ) async {
    await _pump(
      tester,
      size: const Size(1280, 800),
      state: leadTasksViewFixture(
        lead: leadRunJson(status: 'paused', slotsUsed: 0),
      ),
    );
    expect(find.text('Waiting \u00b7 the orchestrator is paused'), findsWidgets);
    expect(find.textContaining('Waiting for a slot'), findsNothing);
  });

  testWidgets('waiting tasks are not counted under Needs you', (tester) async {
    await _pump(tester, size: const Size(1280, 800));
    expect(_header('Needs you \u00b7 2'), findsOneWidget);
    expect(_header('Waiting \u00b7 4'), findsOneWidget);
  });
}
