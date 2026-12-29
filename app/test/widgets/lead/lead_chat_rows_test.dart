import 'package:antgrid/design/ab_carbon.dart';
import 'package:antgrid/design/ab_theme.dart';
import 'package:antgrid/lead/lead_reply_actions.dart';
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
  List<Override> overrides = const [],
}) async {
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
        ...overrides,
      ],
      child: MaterialApp(
        theme: buildAbTheme(),
        builder: appToastHostBuilder,
        home: Scaffold(
          body: AbCarbonScope(
            density: CarbonDensity.compact,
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
        leadTaskJson('t3', title: 'Third task', order: 3, short: 'Third'),
      ],
  userMessages: [message],
);

LeadTriageContent? _content(LeadStateModel state) =>
    leadTriageContent(state, state.userMessageById('um1')!);

Widget _line(LeadStateModel state) =>
    LeadTriageLine(content: _content(state)!);

Map<String, Object?> _msg({
  Map<String, Object?>? triage,
  String? taskId,
}) => leadUserMessageJson(
  'um1',
  taskId: taskId,
  binding: 'lead',
  triage: triage,
);

void main() {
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

    test('a discussion, a question or an unknown reading has no line', () {
      for (final triage in [
        leadTriageJson(),
        leadTriageJson(taskIds: ['t1']),
        leadTriageJson(outcome: 'unclear'),
        leadTriageJson(outcome: 'later'),
      ]) {
        expect(_content(_withMessage(_msg(triage: triage))), isNull);
      }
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

    testWidgets('new goal, new task, several tasks', (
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
        ),
      );
      expect(find.text(leadTriageNewTasks(2)), findsOneWidget);
    });

    test('an unread message has no line', () {
      expect(_content(_withMessage(_msg(taskId: 't1'))), isNull);
    });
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

  testWidgets('after Try again only the done line shows', (tester) async {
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
      ),
    );
    expect(find.text(kLeadTryAgainDone), findsOneWidget);
    expect(find.byType(CarbonTag), findsNothing);
    expect(find.textContaining('Assumed'), findsNothing);
  });

  testWidgets('the line offers no links', (tester) async {
    await _mount(
      tester,
      _line(
        _withMessage(
          _msg(triage: leadTriageJson(outcome: 'follow_up', taskIds: ['t1'])),
        ),
      ),
    );
    expect(find.byType(CarbonTag), findsOneWidget);
    expect(find.byType(CarbonLink), findsNothing);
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
