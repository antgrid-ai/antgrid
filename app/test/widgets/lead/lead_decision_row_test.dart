import 'package:antgrid/design/ab_carbon.dart';
import 'package:antgrid/lead/lead_strings.dart';
import 'package:antgrid/models/lead_state.dart';
import 'package:antgrid/widgets/lead/lead_decision_row.dart';
import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../helpers/toast_host.dart';
import '../../lead/lead_fixtures.dart';

Future<void> _pump(
  WidgetTester tester,
  LeadStateModel state,
  String decisionId, {
  List<Map<String, Object?>>? sent,
  bool phone = false,
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = phone ? const Size(390, 844) : const Size(1280, 800);
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    ProviderScope(
      overrides: leadTestOverrides(state: state, sentLog: sent),
      child: MaterialApp(
        builder: appToastHostBuilder,
        home: AbCarbonScope(
          density: phone ? CarbonDensity.touch : CarbonDensity.compact,
          child: Scaffold(
            body: Align(
              alignment: Alignment.topLeft,
              child: SizedBox(
                width: phone ? 360 : 700,
                child: LeadDecisionChatRow(
                  decision: state.decisionById(decisionId)!,
                  state: state,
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

Finder _link(String label) =>
    find.byWidgetPredicate((w) => w is CarbonLink && w.label == label);

LeadStateModel _state(List<Map<String, Object?>> decisions) =>
    leadStateFixture(decisions: decisions);

void main() {
  testWidgets('a task decision names the task by its short name', (tester) async {
    final s = _state([leadDecisionJson('d1', taskId: 't2')]);
    await _pump(tester, s, 'd1');
    expect(find.text('Noted for Dark mode: Use the existing token set'), findsOneWidget);
  });

  testWidgets('a decision on a confirmed plan item names the item', (
    tester,
  ) async {
    final s = leadStateFixture(
      decisions: [leadDecisionJson('d1', taskId: 'b2')],
      todos: leadTodosJson(
        items: [
          leadTodoItemJson(
            'b2',
            title: 'Export logs',
            short: 'Logs',
            confirmedAt: leadAt(9, 12),
          ),
        ],
      ),
    );
    await _pump(tester, s, 'd1');
    expect(
      find.text('Noted for Logs: Use the existing token set'),
      findsOneWidget,
    );
  });

  testWidgets('a project decision reads for every task', (tester) async {
    final s = _state([leadDecisionJson('d1', scope: 'project', taskId: null)]);
    await _pump(tester, s, 'd1');
    expect(find.text('Noted for every task: Use the existing token set'), findsOneWidget);
  });

  testWidgets('a decision about how the orchestrator reports offers only Undo', (
    tester,
  ) async {
    final sent = <Map<String, Object?>>[];
    final s = _state([leadDecisionJson('d1', scope: 'lead', taskId: null)]);
    await _pump(tester, s, 'd1', sent: sent);
    expect(
      find.text(leadDecisionNotedLead('Use the existing token set')),
      findsOneWidget,
    );
    expect(_link('For every task'), findsNothing);
    expect(_link('Only for a task…'), findsNothing);
    await tester.tap(_link('Undo'));
    await tester.pump();
    expect(sent.single, {'kind': 'undo_decision', 'decisionId': 'd1'});
  });

  testWidgets('a decision no task has taken yet reads plain Noted', (tester) async {
    final s = _state([leadDecisionJson('d1', taskId: null)]);
    await _pump(tester, s, 'd1');
    expect(find.text('Noted: Use the existing token set'), findsOneWidget);
  });

  testWidgets('a decision that replaces another names both', (tester) async {
    final s = _state([
      leadDecisionJson('d0', text: 'Use tabs', state: 'replaced', replacedBy: 'd1'),
      leadDecisionJson('d1', text: 'Use spaces', replaces: 'd0'),
    ]);
    await _pump(tester, s, 'd1');
    expect(find.text('Replaced: Use tabs → Use spaces'), findsOneWidget);
  });

  testWidgets('a live decision has no Edit control', (tester) async {
    await _pump(tester, _state([leadDecisionJson('d1', text: 'Use tabs')]), 'd1');
    expect(_link('Edit'), findsNothing);
    expect(_link('Undo'), findsOneWidget);
  });

  testWidgets('a live task decision offers For every task and Undo', (
    tester,
  ) async {
    final sent = <Map<String, Object?>>[];
    final s = _state([leadDecisionJson('d1', taskId: 't2')]);
    await _pump(tester, s, 'd1', sent: sent);
    expect(_link('Only for a task…'), findsNothing);
    await tester.tap(_link('For every task'));
    await tester.pump();
    expect(sent.single, {
      'kind': 'set_decision_scope',
      'decisionId': 'd1',
      'scope': 'project',
    });
    await tester.tap(_link('Undo'));
    await tester.pump();
    expect(sent.last, {'kind': 'undo_decision', 'decisionId': 'd1'});
  });

  testWidgets('a project decision picks a task from a menu of open tasks', (
    tester,
  ) async {
    final sent = <Map<String, Object?>>[];
    final s = _state([leadDecisionJson('d1', scope: 'project', taskId: null)]);
    await _pump(tester, s, 'd1', sent: sent);
    await tester.tap(_link('Only for a task…'));
    await tester.pumpAndSettle();
    expect(find.text('Dark mode tokens'), findsOneWidget);
    expect(find.text('Review PR #371'), findsNothing);
    await tester.tap(find.text('Dark mode tokens'));
    await tester.pumpAndSettle();
    expect(sent.single, {
      'kind': 'set_decision_scope',
      'decisionId': 'd1',
      'scope': 'task',
      'taskId': 't2',
    });
  });

  testWidgets('an unused decision also picks a task', (tester) async {
    final s = _state([leadDecisionJson('d1', taskId: null)]);
    await _pump(tester, s, 'd1');
    expect(_link('Only for a task…'), findsOneWidget);
    expect(_link('For every task'), findsNothing);
  });

  for (final c in [
    ('replaced', 'Replaced'),
    ('undone', 'Undone'),
    ('dropped', 'Removed'),
  ]) {
    testWidgets('a decision that is ${c.$1} shows ${c.$2} and no links', (tester) async {
      final s = _state([leadDecisionJson('d1', taskId: 't2', state: c.$1)]);
      await _pump(tester, s, 'd1');
      expect(find.text(c.$2), findsOneWidget);
      expect(_link('Undo'), findsNothing);
      expect(_link('For every task'), findsNothing);
    });
  }

  testWidgets('phone links sit under the text and are at least 44x44', (
    tester,
  ) async {
    final s = _state([leadDecisionJson('d1', taskId: 't2')]);
    await _pump(tester, s, 'd1', phone: true);
    final text = tester.getBottomLeft(
      find.text('Noted for Dark mode: Use the existing token set'),
    );
    for (final label in ['For every task', 'Undo']) {
      final size = tester.getSize(_link(label));
      expect(size.height, greaterThanOrEqualTo(44), reason: label);
      expect(size.width, greaterThanOrEqualTo(44), reason: label);
      expect(tester.getTopLeft(_link(label)).dy, greaterThanOrEqualTo(text.dy));
    }
  });
}
