import 'package:antgrid/design/ab_carbon.dart';
import 'package:antgrid/design/ab_theme.dart';
import 'package:antgrid/lead/lead_strings.dart';
import 'package:antgrid/lead/lead_time.dart';
import 'package:antgrid/util/relative_time.dart' show clockTime;
import 'package:antgrid/lead/lead_ui_api.dart';
import 'package:antgrid/services/lead_service.dart' show LeadActionKind;
import 'package:antgrid/models/lead_state.dart';
import 'package:antgrid/models/session_entry.dart';
import 'package:antgrid/providers/agent_transport.dart'
    show selectedRegistrationIdProvider;
import 'package:antgrid/providers/sessions.dart' show activeSessionProvider;
import 'package:antgrid/widgets/lead/lead_chat_rows.dart';
import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';

import '../../helpers/toast_host.dart';
import '../../lead/lead_fixtures.dart';

Future<List<Map<String, Object?>>> _mount(
  WidgetTester tester,
  Widget child, {
  bool phone = false,
  List<Override> overrides = const [],
}) async {
  final sent = <Map<String, Object?>>[];
  tester.view.physicalSize = phone ? const Size(390, 844) : const Size(800, 900);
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
        ...overrides,
      ],
      child: MaterialApp(
        theme: buildAbTheme(),
        builder: appToastHostBuilder,
        home: Scaffold(
          body: AbCarbonScope(
            density: phone ? CarbonDensity.touch : CarbonDensity.compact,
            child: Align(child: child),
          ),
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

LeadStateModel _withMessage(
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

Widget _line(
  LeadStateModel state, {
  String? currentTaskId,
  bool draft = false,
  bool menu = false,
}) => LeadTriageLine(
  userMessageId: 'um1',
  currentTaskId: currentTaskId,
  isNewTaskDraft: draft,
  wrongTaskMenu: menu,
  state: state,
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

void main() {
  testWidgets('wrong task picker lists open tasks then Make it a separate task',
      (tester) async {
    final sent = await _mount(
      tester,
      _line(
        _withMessage(_msg(taskId: 't1')),
        currentTaskId: 't1',
        menu: true,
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

  testWidgets('an orchestrator-bound message moves to the picked task', (tester) async {
    final sent = await _mount(
      tester,
      _line(_withMessage(_msg()), menu: true),
    );
    await tester.tap(find.text(kLeadWrongTask));
    await tester.pumpAndSettle();
    await tester.tap(find.text(leadPickerRow('Third task', kLeadStateWorking)));
    await tester.pumpAndSettle();
    expect(sent.single['kind'], LeadActionKind.rebindMessage);
    expect(sent.single['taskId'], 't3');
  });

  testWidgets('the wrong-task link is absent without the menu flag', (
    tester,
  ) async {
    await _mount(
      tester,
      _line(
        _withMessage(_msg(taskId: 't1', binding: 'explicit')),
        currentTaskId: 't1',
      ),
    );
    expect(find.text(kLeadWrongTask), findsNothing);
    expect(find.text(kLeadMakePartOfAnother), findsNothing);
  });

  testWidgets('new-task draft link omits the separate-task row', (tester) async {
    await _mount(
      tester,
      _line(
        _withMessage(_msg(taskId: 'draft')),
        currentTaskId: 'draft',
        draft: true,
        menu: true,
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
      _line(
        _withMessage(_msg(taskId: 'draft'), tasks: const []),
        currentTaskId: 'draft',
        draft: true,
        menu: true,
      ),
    );
    expect(find.text(kLeadMakePartOfAnother), findsNothing);
  });

  group('triage tag', () {
    Future<void> tag(
      WidgetTester tester,
      Map<String, Object?> triage,
      String expected, {
      List<Map<String, Object?>>? tasks,
    }) async {
      await _mount(
        tester,
        _line(_withMessage(_msg(triage: triage), tasks: tasks)),
      );
      expect(find.text(expected), findsOneWidget);
    }

    testWidgets('discussion with and without a task', (tester) async {
      await tag(tester, leadTriageJson(), kLeadTriageDiscussion);
      await tag(
        tester,
        leadTriageJson(taskIds: ['t1']),
        leadTriageDiscussionOn('First'),
      );
    });

    testWidgets('follow up, before and after it was sent', (tester) async {
      await tag(
        tester,
        leadTriageJson(outcome: 'follow_up', taskIds: ['t1']),
        leadTriageMoreFor('First'),
      );
      await tag(
        tester,
        leadTriageJson(outcome: 'follow_up', taskIds: ['t1'], forwardedAt: 5),
        leadTriageMoreForSent('First'),
      );
    });

    testWidgets('new goal, new task, several tasks, research, asking', (
      tester,
    ) async {
      await tag(
        tester,
        leadTriageJson(outcome: 'new_goal', taskIds: ['t3']),
        leadTriageNewGoalOn('Third'),
      );
      await tag(
        tester,
        leadTriageJson(outcome: 'new_ask', taskIds: ['t1']),
        kLeadTriageNewTask,
      );
      await tag(
        tester,
        leadTriageJson(outcome: 'new_ask', taskIds: ['t1', 't3']),
        leadTriageNewTasks(2),
      );
      await tag(
        tester,
        leadTriageJson(outcome: 'unclear'),
        kLeadTriageAsking,
      );
    });

    testWidgets('a reading on a to-do names the item', (tester) async {
      await _mount(
        tester,
        _line(
          leadStateFixture(
            tasks: const [],
            userMessages: [
              _msg(
                triage: leadTriageJson(outcome: 'follow_up', taskIds: ['b1']),
              ),
            ],
            todos: leadTodosJson(
              items: [leadTodoItemJson('b1', short: 'Search')],
            ),
          ),
        ),
      );
      expect(find.text(leadTriageMoreFor('Search')), findsOneWidget);
    });

    testWidgets('a message that started several tasks counts them all', (
      tester,
    ) async {
      await _mount(
        tester,
        _line(
          _withMessage(
            leadUserMessageJson(
              'um1',
              taskId: 't1',
              binding: 'lead',
              alsoTaskIds: ['t3'],
              triage: leadTriageJson(outcome: 'new_ask', taskIds: ['t3']),
            ),
          ),
          currentTaskId: 't1',
        ),
      );
      expect(find.text(leadTriageNewTasks(2)), findsOneWidget);
    });

    testWidgets('an unread message on a task shows no tag', (tester) async {
      await _mount(
        tester,
        _line(_withMessage(_msg(taskId: 't1')), currentTaskId: 't1', menu: true),
      );
      expect(find.byType(CarbonTag), findsNothing);
      expect(find.text(kLeadWrongTask), findsOneWidget);
    });

    testWidgets('an unread, unbound chat message reads as a discussion', (
      tester,
    ) async {
      final sent = await _mount(
        tester,
        _line(
          _withMessage(
            leadUserMessageJson('um1', binding: 'x')..remove('binding'),
          ),
        ),
      );
      expect(find.text(kLeadTriageDiscussion), findsOneWidget);
      expect(find.text(kLeadNotThis), findsOneWidget);
      await tester.tap(find.text(kLeadMakeThisATask));
      await tester.pump();
      expect(sent.single['kind'], LeadActionKind.makeTaskFrom);
    });

    testWidgets('an unknown reading shows no tag', (tester) async {
      await _mount(
        tester,
        _line(_withMessage(_msg(triage: leadTriageJson(outcome: 'later')))),
      );
      expect(find.byType(CarbonTag), findsNothing);
    });
  });

  testWidgets('Not this sends notThis', (tester) async {
    final sent = await _mount(
      tester,
      _line(
        _withMessage(
          _msg(triage: leadTriageJson(outcome: 'follow_up', taskIds: ['t1'])),
        ),
      ),
    );
    await tester.tap(find.text(kLeadNotThis));
    await tester.pump();
    expect(sent.single['kind'], LeadActionKind.notThis);
    expect(sent.single['userMessageId'], 'um1');
  });

  testWidgets('Make this a task sends makeTaskFrom for a taskless discussion', (
    tester,
  ) async {
    final sent = await _mount(
      tester,
      _line(_withMessage(_msg(triage: leadTriageJson(), binding: 'lead'))),
    );
    await tester.tap(find.text(kLeadMakeThisATask));
    await tester.pump();
    expect(sent.single['kind'], LeadActionKind.makeTaskFrom);
    expect(sent.single['userMessageId'], 'um1');
  });

  testWidgets('Add this to moves a discussion onto its task', (tester) async {
    final sent = await _mount(
      tester,
      _line(
        _withMessage(_msg(triage: leadTriageJson(taskIds: ['t1']))),
      ),
    );
    expect(find.text(kLeadMakeThisATask), findsNothing);
    await tester.tap(find.text(leadAddThisTo('First')));
    await tester.pump();
    expect(sent.single['kind'], LeadActionKind.rebindMessage);
    expect(sent.single['taskId'], 't1');
  });

  testWidgets('the Assumed line shows what the orchestrator took for granted', (
    tester,
  ) async {
    await _mount(
      tester,
      _line(
        _withMessage(
          _msg(
            triage: leadTriageJson(
              outcome: 'new_ask',
              taskIds: ['t1'],
              assumed: 'the staging server',
            ),
          ),
        ),
      ),
    );
    expect(find.text(leadAssumed('the staging server')), findsOneWidget);
  });

  testWidgets('after Not this only the done line shows', (tester) async {
    await _mount(
      tester,
      _line(
        _withMessage(
          _msg(
            triage: leadTriageJson(
              outcome: 'follow_up',
              taskIds: ['t1'],
              assumed: 'x',
              notThisAt: 9,
            ),
          ),
        ),
        menu: true,
      ),
    );
    expect(find.text(kLeadNotThisDone), findsOneWidget);
    expect(find.text(kLeadNotThis), findsNothing);
    expect(find.text(kLeadWrongTask), findsNothing);
    expect(find.byType(CarbonTag), findsNothing);
    expect(find.textContaining('Assumed'), findsNothing);
  });

  testWidgets('phone links are at least 44 tall', (tester) async {
    await _mount(
      tester,
      _line(
        _withMessage(
          _msg(triage: leadTriageJson(taskIds: ['t1'])),
        ),
        menu: true,
      ),
      phone: true,
    );
    for (final label in [leadAddThisTo('First'), kLeadNotThis, kLeadWrongTask]) {
      final link = find.ancestor(
        of: find.text(label),
        matching: find.byType(CarbonLink),
      );
      expect(
        tester.getSize(link).height,
        greaterThanOrEqualTo(44),
        reason: label,
      );
    }
  });

  group('orchestrator answered line', () {
    LeadStateModel answered({Map<String, Object?>? basis}) => leadStateFixture(
      tasks: [leadTaskJson('t1', short: 'Log export')],
      leadAnswers: [
        leadAnswerJson(
          summary: 'keep the old endpoint',
          basis: basis ?? {'kind': 'user_words', 'at': leadAt(9, 40)},
          agentQuestion: 'Which endpoint?',
          reason: 'You said so',
        ),
      ],
    );

    Widget line(LeadStateModel s) =>
        LeadAnsweredLine(answer: s.leadAnswers.single, task: s.tasks.single);

    testWidgets('names the task, the answer and a local time', (tester) async {
      final s = answered();
      await _mount(tester, line(s));
      final time = clockTime(leadTime(leadAt(9, 40)));
      expect(
        find.text(
          "Answered Log export's agent: keep the old endpoint "
          '(your words $time)',
        ),
        findsOneWidget,
      );
      expect(find.byType(CarbonLink), findsNothing);
    });

    testWidgets('See question expands the question and the reason', (
      tester,
    ) async {
      await _mount(tester, line(answered()));
      expect(find.text('Which endpoint?'), findsNothing);
      CarbonIcons? chevron(String label) => (tester
          .widget<CarbonButton>(
            find.byWidgetPredicate(
              (w) => w is CarbonButton && w.label == label,
            ),
          )
          .icon as CarbonIcon?)
          ?.icon;
      expect(chevron(kLeadSeeQuestion), CarbonIcons.chevronDown);
      await tester.tap(find.text(kLeadSeeQuestion));
      await tester.pump();
      expect(chevron(kLeadHideAgentsQuestion), CarbonIcons.chevronUp);
      expect(find.text('Which endpoint?'), findsOneWidget);
      expect(find.text('You said so'), findsOneWidget);
    });

    testWidgets('goal and its-call bases read differently', (tester) async {
      await _mount(
        tester,
        line(answered(basis: {'kind': 'goal', 'goalTitle': 'Ship it'})),
      );
      expect(
        find.text(
          leadAnsweredLine(
            'Log export',
            'keep the old endpoint',
            leadBasisGoal('Ship it'),
          ),
        ),
        findsOneWidget,
      );
      await _mount(tester, line(answered(basis: {'kind': 'your_call'})));
      expect(find.text(leadAnsweredItsCall('Log export')), findsOneWidget);
    });
  });

  testWidgets('the answer caption quotes the question', (tester) async {
    await _mount(tester, const LeadAnswerCaption(question: 'Which one?'));
    expect(find.text(leadAnswerTo('Which one?')), findsOneWidget);
  });

  LeadNeedsYouModel ny() => LeadNeedsYouModel.fromJson(
    leadNeedsYouJson(
      id: 'ny9',
      kind: 'cancel_confirm',
      detail: const {'commits': 2, 'branches': 'orchestrator/a, orchestrator/b'},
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
      find.text(leadCancelConfirmBody(2, ['orchestrator/a', 'orchestrator/b'])),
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
          'branches': 'orchestrator/a, orchestrator/b',
          'base': 'main',
        },
      ),
    )!;
    await _mount(
      tester,
      LeadCancelConfirmCard(needsYou: withBase, task: task()),
    );
    expect(
      find.text(leadCancelConfirmBody(2, ['orchestrator/a', 'orchestrator/b'], base: 'main')),
      findsOneWidget,
    );
  });

  group('took over from another tool', () {
    final at = DateTime(2026, 12, 12, 10, 31);
    List<Override> forkedFrom(String? earlier) => [
      selectedRegistrationIdProvider.overrideWithValue('p1'),
      activeSessionProvider.overrideWithValue(
        SessionEntry(
          id: 's-lead',
          name: 's-lead',
          createdAt: 0,
          lastUsedAt: 0,
          archived: false,
          running: true,
          role: 'lead',
          forkedFromSessionId: earlier,
        ),
      ),
    ];

    testWidgets('names the old tool and the time, and links the earlier chat', (
      tester,
    ) async {
      await _mount(
        tester,
        LeadSwitchedCaption(from: 'Claude Code', at: at),
        overrides: forkedFrom('s-old'),
      );
      expect(
        find.text('${leadSwitchedFrom('Claude Code')} · ${clockTime(at)}'),
        findsOneWidget,
      );
      expect(find.text(kLeadEarlierConversation), findsOneWidget);
    });

    testWidgets('no link while the earlier chat is unknown', (tester) async {
      await _mount(
        tester,
        LeadSwitchedCaption(from: 'Claude Code', at: at),
        overrides: forkedFrom(null),
      );
      expect(find.text(kLeadEarlierConversation), findsNothing);
    });

    testWidgets('a fresh start says so and links the previous chat', (
      tester,
    ) async {
      await _mount(
        tester,
        const LeadStartedFreshCaption(),
        overrides: forkedFrom('s-old'),
      );
      expect(find.text(kLeadStartedFresh), findsOneWidget);
      expect(find.text(kLeadPreviousChat), findsOneWidget);
    });

    testWidgets('a fresh start has no link while the previous chat is unknown', (
      tester,
    ) async {
      await _mount(
        tester,
        const LeadStartedFreshCaption(),
        overrides: forkedFrom(null),
      );
      expect(find.text(kLeadStartedFresh), findsOneWidget);
      expect(find.text(kLeadPreviousChat), findsNothing);
    });
  });
}
