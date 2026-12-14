import 'package:antgrid/design/ab_carbon.dart';
import 'package:antgrid/design/ab_theme.dart';
import 'package:antgrid/lead/lead_strings.dart';
import 'package:antgrid/lead/lead_ui_api.dart';
import 'package:antgrid/services/lead_service.dart' show LeadActionKind;
import 'package:antgrid/models/lead_state.dart';
import 'package:antgrid/widgets/lead/lead_chat_rows.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../helpers/toast_host.dart';
import '../../lead/lead_fixtures.dart';

Future<List<Map<String, Object?>>> _mount(
  WidgetTester tester,
  Widget child,
) async {
  final sent = <Map<String, Object?>>[];
  tester.view.physicalSize = const Size(800, 900);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        leadRequestFnProvider.overrideWith((ref) {
          return (action) async {
            sent.add(action);
            return const LeadOk({});
          };
        }),
      ],
      child: MaterialApp(
        theme: buildAbTheme(),
        builder: appToastHostBuilder,
        home: Scaffold(
          body: AbCarbonScope(child: Align(child: child)),
        ),
      ),
    ),
  );
  return sent;
}

LeadStateModel _state() => leadStateFixture(
  tasks: [
    leadTaskJson('t1', title: 'First task', order: 1),
    leadTaskJson('t2', title: 'Second task', order: 2, state: 'paused'),
    leadTaskJson('t3', title: 'Third task', order: 3),
    leadTaskJson('t4', title: 'Finished task', order: 4, state: 'done'),
  ],
);

void main() {
  testWidgets('wrong task picker lists open tasks then Make it a separate task',
      (tester) async {
    final sent = await _mount(
      tester,
      LeadWrongTaskLink(
        userMessageId: 'um1',
        currentTaskId: 't1',
        isNewTaskDraft: false,
        state: _state(),
      ),
    );
    await tester.tap(find.text(kLeadWrongTask));
    await tester.pumpAndSettle();

    final second = find.text(leadPickerRow('Second task', kLeadStatePaused));
    final third = find.text(leadPickerRow('Third task', kLeadStateWorking));
    final separate = find.text(kLeadMakeSeparateTask);
    expect(second, findsOneWidget);
    expect(third, findsOneWidget);
    expect(separate, findsOneWidget);
    expect(find.textContaining('First task'), findsNothing);
    expect(find.textContaining('Finished task'), findsNothing);
    expect(
      tester.getTopLeft(second).dy,
      lessThan(tester.getTopLeft(third).dy),
    );
    expect(
      tester.getTopLeft(third).dy,
      lessThan(tester.getTopLeft(separate).dy),
    );

    await tester.tap(separate);
    await tester.pumpAndSettle();
    expect(sent.single['kind'], LeadActionKind.rebindMessage);
    expect(sent.single['userMessageId'], 'um1');
    expect(sent.single['taskId'], isNull);
  });

  testWidgets('new-task draft link omits the separate-task row', (tester) async {
    await _mount(
      tester,
      LeadWrongTaskLink(
        userMessageId: 'um1',
        currentTaskId: 'draft',
        isNewTaskDraft: true,
        state: _state(),
      ),
    );
    await tester.tap(find.text(kLeadMakePartOfAnother));
    await tester.pumpAndSettle();
    expect(find.text(kLeadMakeSeparateTask), findsNothing);
    expect(
      find.text(leadPickerRow('Second task', kLeadStatePaused)),
      findsOneWidget,
    );
  });

  testWidgets('new-task draft link hides when no task is open', (tester) async {
    await _mount(
      tester,
      LeadWrongTaskLink(
        userMessageId: 'um1',
        currentTaskId: 'draft',
        isNewTaskDraft: true,
        state: leadStateFixture(tasks: const []),
      ),
    );
    expect(find.text(kLeadMakePartOfAnother), findsNothing);
  });

  LeadNeedsYouModel ny() => LeadNeedsYouModel.fromJson(
    leadNeedsYouJson(
      id: 'ny9',
      kind: 'cancel_confirm',
      detail: const {'commits': 2, 'branches': 'lead/a, lead/b'},
    ),
  )!;
  LeadTaskModel task() => _state().tasks.first;

  testWidgets('cancel confirm Keep working sends keep_working', (tester) async {
    final sent = await _mount(
      tester,
      LeadCancelConfirmCard(needsYou: ny(), task: task()),
    );
    expect(find.text(leadCancelConfirmTitle(task().short)), findsOneWidget);
    expect(
      find.text(leadCancelConfirmBody(2, ['lead/a', 'lead/b'])),
      findsOneWidget,
    );
    await tester.tap(find.text(kLeadKeepWorking));
    await tester.pump();
    expect(sent.single['kind'], LeadActionKind.answerNeedsYou);
    expect(sent.single['needsYouId'], 'ny9');
    expect(sent.single['choice'], 'keep_working');
  });

  testWidgets('cancel confirm Cancel task answers cancel_task', (tester) async {
    final sent = await _mount(
      tester,
      LeadCancelConfirmCard(needsYou: ny(), task: task()),
    );
    await tester.tap(find.text(kLeadCancelTask));
    await tester.pump();
    expect(sent.single['choice'], 'cancel_task');
  });

  testWidgets('cancel confirm without a base reads the unmerged body', (
    tester,
  ) async {
    await _mount(
      tester,
      LeadCancelConfirmCard(needsYou: ny(), task: task()),
    );
    expect(find.textContaining("aren't merged"), findsOneWidget);
  });

  testWidgets('cancel confirm names the base the detail carries', (
    tester,
  ) async {
    final withBase = LeadNeedsYouModel.fromJson(
      leadNeedsYouJson(
        id: 'ny9',
        kind: 'cancel_confirm',
        detail: const {
          'commits': 2,
          'branches': 'lead/a, lead/b',
          'base': 'main',
        },
      ),
    )!;
    await _mount(
      tester,
      LeadCancelConfirmCard(needsYou: withBase, task: task()),
    );
    expect(
      find.text(leadCancelConfirmBody(2, ['lead/a', 'lead/b'], base: 'main')),
      findsOneWidget,
    );
  });
}
