import 'package:antgrid/design/ab_carbon.dart';
import 'package:antgrid/lead/custom_instructions.dart';
import 'package:antgrid/models/lead_state.dart';
import 'package:antgrid/widgets/lead/custom_instructions_editor.dart';
import 'package:antgrid/widgets/lead/lead_decision_list.dart';
import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../helpers/toast_host.dart';
import '../../lead/lead_fixtures.dart';
import 'custom_instructions_fake.dart';

List<LeadDecisionModel> _models(List<Map<String, Object?>> json) => [
  for (final j in json) LeadDecisionModel.fromJson(Map<String, dynamic>.from(j))!,
];

Future<void> _pump(
  WidgetTester tester, {
  required List<Map<String, Object?>> live,
  List<Map<String, Object?>> ended = const [],
  LeadDecisionListMode mode = LeadDecisionListMode.task,
  List<Map<String, Object?>>? sent,
  bool phone = false,
  double height = 600,
  bool instructions = false,
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = phone ? const Size(390, 844) : const Size(1280, 800);
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        ...leadTestOverrides(state: leadStateFixture(), sentLog: sent),
        if (instructions)
          ...instructionsOverrides(
            const CustomInstructionsLoaded(
              CustomInstructions(text: '', revision: 'none'),
            ),
          ),
      ],
      child: MaterialApp(
        builder: appToastHostBuilder,
        home: AbCarbonScope(
          density: phone ? CarbonDensity.touch : CarbonDensity.compact,
          child: Scaffold(
            body: Align(
              alignment: Alignment.topLeft,
              child: SizedBox(
                width: phone ? 360 : 600,
                height: height,
                child: SingleChildScrollView(
                  child: LeadDecisionList(
                    live: _models(live),
                    ended: _models(ended),
                    mode: mode,
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pump();
}

Finder _menuButton() => find.byWidgetPredicate(
  (w) => w is CarbonButton && w.semanticLabel == 'Decision options',
);

Finder _link(String label) =>
    find.byWidgetPredicate((w) => w is CarbonLink && w.label == label);

Finder _button(String label) =>
    find.byWidgetPredicate((w) => w is CarbonButton && w.label == label);

void main() {
  testWidgets('an item shows its words, the quote in curly quotes and why', (
    tester,
  ) async {
    await _pump(
      tester,
      live: [leadDecisionJson('d1', why: 'tokens already exist')],
    );
    expect(find.text('Use the existing token set'), findsOneWidget);
    expect(find.text('“keep the existing tokens”'), findsOneWidget);
    expect(find.text('Why: “tokens already exist”'), findsOneWidget);
  });

  testWidgets('a quote the bridge clipped ends in an ellipsis', (tester) async {
    await _pump(
      tester,
      live: [
        {...leadDecisionJson('d1'), 'quoteClipped': true},
      ],
    );
    expect(find.text('“keep the existing tokens…”'), findsOneWidget);
  });

  testWidgets('no Why line when none is set', (tester) async {
    await _pump(tester, live: [leadDecisionJson('d1')]);
    expect(find.textContaining('Why:'), findsNothing);
  });

  testWidgets('read-only has no menu', (tester) async {
    await _pump(
      tester,
      live: [leadDecisionJson('d1')],
      mode: LeadDecisionListMode.readOnly,
    );
    expect(_menuButton(), findsNothing);
  });

  for (final (mode, scope) in [
    (LeadDecisionListMode.project, 'project'),
    (LeadDecisionListMode.lead, 'lead'),
  ]) {
    testWidgets('${mode.name} mode: the menu says it once for every project', (
      tester,
    ) async {
      await _pump(
        tester,
        live: [leadDecisionJson('d1', scope: scope, taskId: null)],
        mode: mode,
        instructions: true,
      );
      await tester.tap(_menuButton());
      await tester.pumpAndSettle();
      await tester.tap(find.text('For every project…'));
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<CustomInstructionsEditor>(
              find.byType(CustomInstructionsEditor),
            )
            .append,
        'keep the existing tokens',
      );
    });
  }

  testWidgets("a task's own decision cannot be said for every project", (
    tester,
  ) async {
    await _pump(tester, live: [leadDecisionJson('d1')], instructions: true);
    await tester.tap(_menuButton());
    await tester.pumpAndSettle();
    expect(find.text('Undo'), findsOneWidget);
    expect(find.text('For every project…'), findsNothing);
  });

  testWidgets('task mode: the menu offers For every task and Undo', (
    tester,
  ) async {
    final sent = <Map<String, Object?>>[];
    await _pump(tester, live: [leadDecisionJson('d1')], sent: sent);
    await tester.tap(_menuButton());
    await tester.pumpAndSettle();
    expect(find.text('Undo'), findsOneWidget);
    await tester.tap(find.text('For every task'));
    await tester.pumpAndSettle();
    expect(sent.single, {
      'kind': 'set_decision_scope',
      'decisionId': 'd1',
      'scope': 'project',
    });
  });

  testWidgets('the menu Undo sends undo_decision', (tester) async {
    final sent = <Map<String, Object?>>[];
    await _pump(tester, live: [leadDecisionJson('d1')], sent: sent);
    await tester.tap(_menuButton());
    await tester.pumpAndSettle();
    await tester.tap(find.text('Undo'));
    await tester.pumpAndSettle();
    expect(sent.single, {'kind': 'undo_decision', 'decisionId': 'd1'});
  });

  for (final c in [
    (LeadDecisionListMode.project, 'Only for a task…'),
    (LeadDecisionListMode.unused, 'Move to a task…'),
  ]) {
    testWidgets('${c.$1.name} mode: ${c.$2} opens a task menu and pins', (
      tester,
    ) async {
      final sent = <Map<String, Object?>>[];
      await _pump(
        tester,
        live: [leadDecisionJson('d1', scope: 'project', taskId: null)],
        mode: c.$1,
        sent: sent,
      );
      await tester.tap(_menuButton());
      await tester.pumpAndSettle();
      await tester.tap(find.text(c.$2));
      await tester.pumpAndSettle();
      expect(find.text('Dark mode tokens'), findsOneWidget);
      await tester.tap(find.text('Dark mode tokens'));
      await tester.pumpAndSettle();
      expect(sent.single, {
        'kind': 'set_decision_scope',
        'decisionId': 'd1',
        'scope': 'task',
        'taskId': 't2',
      });
    });
  }

  testWidgets('ended items sit behind a collapsed Earlier toggle', (
    tester,
  ) async {
    await _pump(
      tester,
      live: [leadDecisionJson('d1')],
      ended: [
        leadDecisionJson('d2', text: 'Use tabs', state: 'undone'),
        leadDecisionJson('d3', text: 'Ship it', state: 'dropped'),
      ],
    );
    CarbonIcons? earlierChevron() => (tester
        .widget<CarbonButton>(_button('Earlier · 2'))
        .icon as CarbonIcon?)
        ?.icon;
    expect(find.text('Use tabs'), findsNothing);
    expect(earlierChevron(), CarbonIcons.chevronDown);
    await tester.tap(_button('Earlier · 2'));
    await tester.pump();
    expect(find.text('Use tabs'), findsOneWidget);
    expect(earlierChevron(), CarbonIcons.chevronUp);
    expect(find.text('Undone'), findsOneWidget);
    expect(find.text('Removed'), findsOneWidget);
    final struck = tester.widget<Text>(find.text('Use tabs'));
    expect(struck.style?.decoration, TextDecoration.lineThrough);
    // Ended items cannot be changed.
    expect(_menuButton(), findsOneWidget);
    await tester.tap(_button('Earlier · 2'));
    await tester.pump();
    expect(find.text('Use tabs'), findsNothing);
  });

  testWidgets('no Earlier toggle without ended items', (tester) async {
    await _pump(tester, live: [leadDecisionJson('d1')]);
    expect(find.textContaining('Earlier'), findsNothing);
  });

  testWidgets('Replaced by scrolls the live replacement into view', (
    tester,
  ) async {
    await _pump(
      tester,
      height: 200,
      live: [
        leadDecisionJson('d-new', text: 'Use spaces', replaces: 'd-old'),
        for (var i = 0; i < 12; i++)
          leadDecisionJson('f$i', text: 'Filler $i', taskId: 't2'),
      ],
      ended: [
        leadDecisionJson(
          'd-old',
          text: 'Use tabs',
          state: 'replaced',
          replacedBy: 'd-new',
        ),
      ],
    );
    final scrollable = tester.state<ScrollableState>(
      find.byType(Scrollable).first,
    );
    await tester.ensureVisible(_button('Earlier · 1'));
    await tester.tap(_button('Earlier · 1'));
    await tester.pump();
    await tester.ensureVisible(_link('Replaced by: Use spaces'));
    await tester.pump();
    expect(scrollable.position.pixels, greaterThan(0));
    tester.widget<CarbonLink>(_link('Replaced by: Use spaces')).onPressed!();
    await tester.pumpAndSettle();
    expect(scrollable.position.pixels, 0);
  });

  testWidgets('phone menu button is at least 44x44', (tester) async {
    await _pump(tester, live: [leadDecisionJson('d1')], phone: true);
    final size = tester.getSize(_menuButton());
    expect(size.width, greaterThanOrEqualTo(44));
    expect(size.height, greaterThanOrEqualTo(44));
  });
}
