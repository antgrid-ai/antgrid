import 'package:antgrid/design/ab_carbon.dart';
import 'package:antgrid/lead/lead_ui_api.dart';
import 'package:antgrid/models/lead_state.dart';
import 'package:antgrid/widgets/lead/lead_confirm_card.dart';
import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../helpers/toast_host.dart';
import '../../lead/lead_fixtures.dart';

Future<LeadTaskModel> _pump(
  WidgetTester tester, {
  bool full = true,
  List<Map<String, Object?>>? sent,
  LeadOutcome Function(Map<String, Object?>)? reply,
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = const Size(1280, 800);
  addTearDown(tester.view.reset);
  final task = leadStateFixture(tasks: [leadDraftJson()]).tasks.single;
  await tester.pumpWidget(
    ProviderScope(
      overrides: leadTestOverrides(sentLog: sent, reply: reply),
      child: MaterialApp(
        builder: appToastHostBuilder,
        home: AbCarbonScope(
          density: CarbonDensity.compact,
          child: Scaffold(
            body: SingleChildScrollView(
              child: Center(
                child: SizedBox(
                  width: 700,
                  child: LeadConfirmCard(task: task, full: full),
                ),
              ),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pump();
  return task;
}

Finder _button(String label) => find.byWidgetPredicate(
  (w) => w is CarbonButton && w.label == label,
);

Finder _link(String label) =>
    find.byWidgetPredicate((w) => w is CarbonLink && w.label == label);

void main() {
  testWidgets('full card lists goals with quotes and Start right of Cancel', (
    tester,
  ) async {
    await _pump(tester);
    expect(
      find.text('1 · Add the toggle “add a settings toggle”'),
      findsOneWidget,
    );
    expect(find.text('Only after goals 1 are done'), findsOneWidget);
    expect(
      find.text("Here's how I read it. Nothing runs until you press Start."),
      findsOneWidget,
    );
    expect(
      tester.getTopLeft(_button('Start')).dx,
      greaterThan(tester.getTopLeft(_button('Cancel')).dx),
    );
  });

  testWidgets('merge goal reads Merge with no Edit or Remove', (tester) async {
    await _pump(tester);
    expect(find.text('2 · Merge'), findsOneWidget);
    // Only the ordinary goal offers either action.
    expect(_link('Edit'), findsOneWidget);
    expect(_link('Remove'), findsOneWidget);
    final merge = tester.getCenter(find.text('2 · Merge'));
    expect(tester.getCenter(_link('Edit')).dy, lessThan(merge.dy));
  });

  testWidgets('Start sends start_task', (tester) async {
    final sent = <Map<String, Object?>>[];
    await _pump(tester, sent: sent);
    await tester.tap(_button('Start'));
    await tester.pump();
    expect(sent.single, {'kind': 'start_task', 'taskId': 'd1'});
  });

  testWidgets('rename edits the title through edit_draft', (tester) async {
    final sent = <Map<String, Object?>>[];
    await _pump(tester, sent: sent);
    await tester.tap(_link('Rename'));
    await tester.pump();
    await tester.enterText(find.byType(EditableText), 'Settings toggle');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pump();
    expect(sent.single, {
      'kind': 'edit_draft',
      'taskId': 'd1',
      'title': 'Settings toggle',
    });
    await tester.pump();
    expect(find.byType(EditableText), findsNothing);
  });

  testWidgets('editing a goal sends its new title', (tester) async {
    final sent = <Map<String, Object?>>[];
    await _pump(tester, sent: sent);
    await tester.tap(_link('Edit'));
    await tester.pump();
    await tester.enterText(find.byType(EditableText), 'Add the switch');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pump();
    expect(sent.single['kind'], 'edit_draft');
    expect(sent.single['goalEdits'], [
      {'goalId': 'd1-g1', 'title': 'Add the switch'},
    ]);
  });

  testWidgets('removing a goal sends its id', (tester) async {
    final sent = <Map<String, Object?>>[];
    await _pump(tester, sent: sent);
    await tester.tap(_link('Remove'));
    await tester.pump();
    expect(sent.single['removeGoalIds'], ['d1-g1']);
  });

  testWidgets('adding a goal sends add_goal', (tester) async {
    final sent = <Map<String, Object?>>[];
    await _pump(tester, sent: sent);
    await tester.tap(_link('+ Add a goal'));
    await tester.pump();
    await tester.enterText(find.byType(EditableText), 'Write docs');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pump();
    expect(sent.single, {
      'kind': 'add_goal',
      'taskId': 'd1',
      'text': 'Write docs',
    });
  });

  testWidgets('removing an allowed command sends edit_draft removeAllowedCommands', (
    tester,
  ) async {
    final sent = <Map<String, Object?>>[];
    await _pump(tester, sent: sent);
    expect(find.text('bun test'), findsOneWidget);
    await tester.tap(
      find.byWidgetPredicate(
        (w) => w is CarbonButton && w.semanticLabel == 'Remove',
      ),
    );
    await tester.pump();
    expect(sent.single, {
      'kind': 'edit_draft',
      'taskId': 'd1',
      'removeAllowedCommands': ['bun test'],
    });
  });

  testWidgets('compact card expands in place on Details', (tester) async {
    await _pump(tester, full: false);
    expect(find.text('2 goals · Add the toggle'), findsOneWidget);
    expect(find.text('Or reply to change anything'), findsNothing);
    await tester.tap(_link('Details ▸'));
    await tester.pump();
    expect(find.text('Or reply to change anything'), findsOneWidget);
    expect(find.text('2 goals · Add the toggle'), findsNothing);
  });

  testWidgets('busy start keeps the card and toasts', (tester) async {
    await _pump(tester, reply: (_) => const LeadRefused('TASK_BUSY'));
    await tester.tap(_button('Start'));
    await tester.pump();
    await tester.pump();
    expect(
      find.text('Antgrid is still working on this task. Try again in a moment.'),
      findsOneWidget,
    );
    expect(_button('Start'), findsOneWidget);
    expect(
      tester.widget<CarbonButton>(_button('Start')).onPressed,
      isNotNull,
    );
  });
}
