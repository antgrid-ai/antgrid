import 'package:antgrid/design/ab_carbon.dart';
import 'package:antgrid/design/ab_theme.dart';
import 'package:antgrid/lead/lead_strings.dart';
import 'package:antgrid/models/lead_state.dart';
import 'package:antgrid/services/lead_service.dart' show LeadActionKind;
import 'package:antgrid/widgets/lead/lead_reply_menu.dart';
import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../helpers/toast_host.dart';
import '../../lead/lead_fixtures.dart';

Future<List<Map<String, Object?>>> _mount(
  WidgetTester tester,
  LeadStateModel? state, {
  String target = 'um1',
}) async {
  final sent = <Map<String, Object?>>[];
  tester.view.physicalSize = const Size(800, 900);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    ProviderScope(
      overrides: leadTestOverrides(state: state, sentLog: sent),
      child: MaterialApp(
        theme: buildAbTheme(),
        builder: appToastHostBuilder,
        home: Scaffold(
          body: AbCarbonScope(
            density: CarbonDensity.compact,
            child: Align(
              child: Consumer(
                builder: (context, ref, _) => CarbonOverflowMenu(
                  semanticLabel: 'menu',
                  entries: [
                    CarbonMenuItem(label: 'Copy', onPressed: () {}),
                    ...leadReplyMenuEntries(context, ref, target),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    ),
  );
  return sent;
}

Future<void> _open(WidgetTester tester) async {
  await tester.tap(find.byType(CarbonOverflowMenu));
  await tester.pumpAndSettle();
}

Future<void> _pick(WidgetTester tester, String label) async {
  await tester.tap(find.text(label));
  await tester.pumpAndSettle();
}

LeadStateModel _state(
  Map<String, Object?> message, {
  List<Map<String, Object?>>? tasks,
}) => leadStateFixture(
  tasks:
      tasks ??
      [
        leadTaskJson('t1', title: 'First task', order: 1, short: 'First'),
        leadTaskJson(
          't2',
          title: 'Second task',
          order: 2,
          state: 'paused',
          short: 'Second',
        ),
        leadTaskJson('t3', title: 'Third task', order: 3, short: 'Third'),
        leadTaskJson('t4', title: 'Finished task', order: 4, state: 'done'),
      ],
  userMessages: [message],
);

Map<String, Object?> _msg({
  Map<String, Object?>? triage,
  String? taskId,
  String binding = 'lead',
}) => leadUserMessageJson(
  'um1',
  taskId: taskId,
  binding: binding,
  triage: triage,
);

void _expectNoCorrections() {
  expect(find.text('Copy'), findsOneWidget);
  for (final label in [
    kLeadMakeThisATask,
    kLeadTryAgain,
    kLeadChangeTask,
    kLeadMakePartOfAnother,
    leadAddThisTo('First'),
  ]) {
    expect(find.text(label), findsNothing, reason: label);
  }
}

void main() {
  testWidgets('the change-task submenu lists open tasks then a separate task', (
    tester,
  ) async {
    final sent = await _mount(tester, _state(_msg(taskId: 't1')));
    await _open(tester);
    await _pick(tester, kLeadChangeTask);

    final second = find.text(leadPickerRow('Second task', kLeadStatePaused));
    final third = find.text(leadPickerRow('Third task', kLeadStateWorking));
    final separate = find.text(kLeadMakeSeparateTask);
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

    await _pick(tester, kLeadMakeSeparateTask);
    expect(sent.single['kind'], LeadActionKind.rebindMessage);
    expect(sent.single['userMessageId'], 'um1');
    expect(sent.single['taskId'], isNull);
  });

  testWidgets('the submenu moves a message to the picked task', (tester) async {
    final sent = await _mount(tester, _state(_msg()));
    await _open(tester);
    await _pick(tester, kLeadChangeTask);
    await _pick(tester, leadPickerRow('Third task', kLeadStateWorking));
    expect(sent.single['kind'], LeadActionKind.rebindMessage);
    expect(sent.single['taskId'], 't3');
  });

  testWidgets('a message the bridge will not move has no submenu', (
    tester,
  ) async {
    await _mount(
      tester,
      _state(
        _msg(
          taskId: 't1',
          binding: 'explicit',
          triage: leadTriageJson(outcome: 'follow_up', taskIds: ['t1']),
        ),
      ),
    );
    await _open(tester);
    expect(find.text(kLeadTryAgain), findsOneWidget);
    expect(find.text(kLeadChangeTask), findsNothing);
    expect(find.text(kLeadMakePartOfAnother), findsNothing);
  });

  testWidgets('the message that started a task has no submenu', (tester) async {
    await _mount(
      tester,
      _state(
        _msg(
          taskId: 't1',
          triage: leadTriageJson(outcome: 'follow_up', taskIds: ['t1']),
        ),
        tasks: [
          leadTaskJson('t1', firstMessageId: 'um1'),
          leadTaskJson('t2', state: 'paused'),
        ],
      ),
    );
    await _open(tester);
    expect(find.text(kLeadTryAgain), findsOneWidget);
    expect(find.text(kLeadChangeTask), findsNothing);
    expect(find.text(kLeadMakePartOfAnother), findsNothing);
  });

  testWidgets('a new-task draft omits the separate-task row', (tester) async {
    await _mount(
      tester,
      _state(
        _msg(taskId: 'd1'),
        tasks: [
          leadDraftJson(),
          leadTaskJson('t2', title: 'Second task', state: 'paused'),
        ],
      ),
    );
    await _open(tester);
    await _pick(tester, kLeadMakePartOfAnother);
    expect(find.text(kLeadMakeSeparateTask), findsNothing);
    expect(
      find.text(leadPickerRow('Second task', kLeadStatePaused)),
      findsOneWidget,
    );
  });

  testWidgets('a new-task draft with no open task has no submenu', (
    tester,
  ) async {
    await _mount(tester, _state(_msg(taskId: 'd1'), tasks: [leadDraftJson()]));
    await _open(tester);
    expect(find.text(kLeadMakePartOfAnother), findsNothing);
  });

  testWidgets('Try again sends notThis', (tester) async {
    final sent = await _mount(
      tester,
      _state(
        _msg(triage: leadTriageJson(outcome: 'follow_up', taskIds: ['t1'])),
      ),
    );
    await _open(tester);
    await _pick(tester, kLeadTryAgain);
    expect(sent.single['kind'], LeadActionKind.notThis);
    expect(sent.single['userMessageId'], 'um1');
  });

  testWidgets('an unread, unbound chat message can be made a task', (
    tester,
  ) async {
    final sent = await _mount(
      tester,
      _state(leadUserMessageJson('um1')..remove('binding')),
    );
    await _open(tester);
    expect(find.text(kLeadTryAgain), findsOneWidget);
    await _pick(tester, kLeadMakeThisATask);
    expect(sent.single['kind'], LeadActionKind.makeTaskFrom);
    expect(sent.single['userMessageId'], 'um1');
  });

  testWidgets('Add this to moves a discussion onto its task', (tester) async {
    final sent = await _mount(
      tester,
      _state(_msg(triage: leadTriageJson(taskIds: ['t1']))),
    );
    await _open(tester);
    expect(find.text(kLeadMakeThisATask), findsNothing);
    await _pick(tester, leadAddThisTo('First'));
    expect(sent.single['kind'], LeadActionKind.rebindMessage);
    expect(sent.single['taskId'], 't1');
  });

  testWidgets('after Try again nothing is left to correct', (tester) async {
    await _mount(
      tester,
      _state(
        _msg(
          triage: leadTriageJson(taskIds: ['t1'], notThisAt: 9),
        ),
      ),
    );
    await _open(tester);
    _expectNoCorrections();
  });

  testWidgets('a reply answering no message has no corrections', (tester) async {
    await _mount(tester, _state(_msg()), target: '');
    await _open(tester);
    _expectNoCorrections();
  });

  testWidgets('with no orchestrator state there are no corrections', (
    tester,
  ) async {
    await _mount(tester, null);
    await _open(tester);
    _expectNoCorrections();
  });
}
