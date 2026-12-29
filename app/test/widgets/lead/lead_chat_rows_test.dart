import 'package:antgrid/design/ab_carbon.dart';
import 'package:antgrid/design/ab_theme.dart';
import 'package:antgrid/lead/lead_reply_actions.dart';
import 'package:antgrid/lead/lead_strings.dart';
import 'package:antgrid/lead/lead_tasks_tab.dart';
import 'package:antgrid/lead/lead_time.dart';
import 'package:antgrid/util/relative_time.dart' show clockTime;
import 'package:antgrid/lead/lead_ui_api.dart';
import 'package:antgrid/services/lead_service.dart' show LeadActionKind;
import 'package:antgrid/models/lead_state.dart';
import 'package:antgrid/models/lead_tasks_view.dart' show LeadTaskGroup;
import 'package:antgrid/models/session_entry.dart';
import 'package:antgrid/models/workspace_view.dart';
import 'package:antgrid/providers/agent_transport.dart'
    show selectedRegistrationIdProvider;
import 'package:antgrid/providers/sessions.dart' show activeSessionProvider;
import 'package:antgrid/providers/visible_surface.dart';
import 'package:antgrid/widgets/lead/lead_chat_rows.dart';
import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';

import '../../helpers/toast_host.dart';
import '../../lead/lead_fixtures.dart';

Future<List<Map<String, Object?>>> _mount(
  WidgetTester tester,
  Widget child, {
  List<Override> overrides = const [],
  CarbonDensity density = CarbonDensity.compact,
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
            density: density,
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

Widget _line(LeadStateModel state) => _Footer(_content(state)!);

class _Footer extends StatelessWidget {
  const _Footer(this.content);

  final LeadTriageContent content;

  @override
  Widget build(BuildContext context) {
    final (:note, :line) = leadTriageFooter('s-lead', content);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [?note, line],
    );
  }
}

LeadTasksTabState _tab(WidgetTester tester) => ProviderScope.containerOf(
  tester.element(find.byType(_Footer)),
).read(leadTasksTabProvider('s-lead'));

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
  group('the line under a reply', () {
    final short = {
      't1': leadTaskJson('t1', order: 1, short: 'First'),
      't3': leadTaskJson('t3', order: 3, short: 'Third'),
      'd1': leadDraftJson(id: 'd1', order: 4),
    };
    LeadStateModel read(
      String outcome,
      List<String> taskIds, {
      int? forwardedAt,
      String? assumed,
    }) => _withMessage(
      _msg(
        triage: leadTriageJson(
          outcome: outcome,
          taskIds: taskIds,
          forwardedAt: forwardedAt,
          assumed: assumed,
        ),
      ),
      tasks: [...short.values],
    );

    test('a discussion, a question or an unknown reading has none', () {
      for (final outcome in ['discussion', 'unclear', 'later']) {
        expect(_content(read(outcome, ['t1'])), isNull, reason: outcome);
      }
    });

    test('an unread message has none', () {
      expect(_content(_withMessage(_msg(taskId: 't1'))), isNull);
    });

    test('a draft or an unknown task has none, whatever the reading', () {
      expect(
        read('new_ask', ['d1']).taskById('d1')?.state,
        LeadTaskState.draft,
      );
      for (final outcome in ['new_ask', 'follow_up', 'new_goal']) {
        for (final id in ['d1', 'gone']) {
          expect(_content(read(outcome, [id])), isNull, reason: '$outcome $id');
        }
      }
    });

    test('a draft is left out of the count', () {
      final one = _content(read('new_ask', ['d1', 't1']))!;
      expect(one.task, (prefix: 'New task:', name: 'First', openId: 't1'));
      expect(one.newTasks, isNull);
      final two = _content(read('new_ask', ['d1', 't1', 't3', 'gone']))!;
      expect(two.task, isNull);
      expect(two.newTasks, 2);
    });

    test('an older task the same message added to is not a new one', () {
      LeadTriageContent? line(int oldAsked, {String first = 'm-t1'}) =>
          _content(
            leadStateFixture(
              tasks: [
                leadTaskJson(
                  't1',
                  order: 1,
                  short: 'First',
                  asked: oldAsked,
                  firstMessageId: first,
                ),
                leadTaskJson(
                  't3',
                  order: 3,
                  short: 'Third',
                  asked: leadAt(10, 6),
                ),
              ],
              userMessages: [
                leadUserMessageJson(
                  'um1',
                  at: leadAt(10, 5),
                  taskId: 't1',
                  binding: 'lead',
                  alsoTaskIds: ['t3'],
                  triage: leadTriageJson(outcome: 'new_ask', taskIds: ['t3']),
                ),
              ],
            ),
          );
      expect(line(leadAt(9, 0))?.task?.name, 'Third');
      expect(line(leadAt(10, 6))?.newTasks, 2);
      expect(line(leadAt(9, 0), first: 'um1')?.newTasks, 2);
    });

    test('a to-do the message added to beside a new task is not counted', () {
      final content = _content(
        leadStateFixture(
          tasks: [leadTaskJson('t1', short: 'First')],
          todos: leadTodosJson(
            items: [leadTodoItemJson('b1', short: 'Search')],
          ),
          userMessages: [
            leadUserMessageJson(
              'um1',
              taskId: 'b1',
              binding: 'lead',
              alsoTaskIds: ['t1'],
              triage: leadTriageJson(outcome: 'new_ask', taskIds: ['t1']),
            ),
          ],
        ),
      );
      expect(content?.task?.name, 'First');
    });

    test('equal readings make equal lines', () {
      expect(
        _content(read('new_ask', ['t1'], assumed: 'x')),
        _content(read('new_ask', ['t1'], assumed: 'x')),
      );
    });

    for (final (outcome, forwardedAt, prefix) in [
      ('new_ask', null, 'New task:'),
      ('follow_up', null, 'More for'),
      ('follow_up', 5, 'Sent to'),
      ('new_goal', null, 'New goal on'),
    ]) {
      testWidgets('"$prefix" and a link that opens the task', (tester) async {
        final semantics = tester.ensureSemantics();
        await _mount(
          tester,
          _line(read(outcome, ['t3'], forwardedAt: forwardedAt)),
        );
        expect(find.text(prefix), findsOneWidget);
        expect(find.byType(CarbonTag), findsNothing);
        // One phrase for a screen reader, not two fragments.
        expect(find.bySemanticsLabel('$prefix Third'), findsOneWidget);
        expect(find.bySemanticsLabel(prefix), findsNothing);
        semantics.dispose();

        await tester.tap(find.widgetWithText(CarbonLink, 'Third'));
        expect(_tab(tester).taskId, 't3');
      });
    }

    testWidgets('several new tasks are one link to the list', (tester) async {
      await _mount(tester, _line(read('new_ask', ['t1', 't3'])));
      final container = ProviderScope.containerOf(
        tester.element(find.byType(_Footer)),
      );
      container.read(leadTasksTabProvider('s-lead').notifier).openTask('t1');
      await tester.tap(find.widgetWithText(CarbonLink, '2 new tasks'));
      expect(_tab(tester).taskId, isNull);
      expect(container.read(pendingWorkspaceViewProvider)?.value, WorkspaceView.tasks);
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

    test('an older to-do a new ask only names is not a new task', () {
      LeadTriageContent? content({String? taskId, String firstMessage = 'um0'}) =>
          _content(
            leadStateFixture(
              tasks: const [],
              userMessages: [
                _msg(
                  taskId: taskId,
                  triage: leadTriageJson(outcome: 'new_ask', taskIds: ['b1']),
                ),
              ],
              todos: leadTodosJson(
                items: [
                  {...leadTodoItemJson('b1'), 'firstMessageId': firstMessage},
                ],
              ),
            ),
          );
      expect(content(), isNull);
      expect(content(firstMessage: 'um1')?.task?.name, 'Ib1');
      // The second of two messages that asked for it together.
      expect(content(taskId: 'b1')?.task?.name, 'Ib1');
    });

    testWidgets('a to-do has no page, so its link opens where it is listed', (
      tester,
    ) async {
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
      expect(find.text('More for'), findsOneWidget);
      await tester.tap(find.widgetWithText(CarbonLink, 'Search'));
      expect(_tab(tester).taskId, isNull);
      expect(_tab(tester).jumpTo, LeadTaskGroup.upNext);
    });

    testWidgets('the space before the name grows with the text', (
      tester,
    ) async {
      tester.platformDispatcher.textScaleFactorTestValue = 2;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      await _mount(tester, _line(read('new_ask', ['t1'])));
      expect(
        tester.getTopLeft(find.byType(CarbonLink)).dx -
            tester.getTopRight(find.text('New task:')).dx,
        2 * CarbonSpacing.spacing02,
      );
    });

    testWidgets('what it assumed sits above the task', (tester) async {
      await _mount(
        tester,
        _line(read('new_ask', ['t1'], assumed: 'the staging server')),
      );
      expect(
        tester.getBottomLeft(find.text(leadAssumed('the staging server'))).dy,
        lessThanOrEqualTo(tester.getTopLeft(find.text('New task:')).dy),
      );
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
      expect(find.byType(CarbonLink), findsNothing);
      expect(find.textContaining('Assumed'), findsNothing);
    });

    // The row centres its actions on a line of this height.
    for (final density in CarbonDensity.values) {
      testWidgets('its last line is centred in a small control, $density', (
        tester,
      ) async {
        for (final (state, last) in [
          (read('new_ask', ['t1']), 'First'),
          (read('new_ask', ['t1', 't3']), '2 new tasks'),
          (read('new_ask', ['t1'], assumed: 'x'), 'First'),
          (read('discussion', [], assumed: 'x'), leadAssumed('x')),
        ]) {
          await _mount(tester, _line(state), density: density);
          final height = density == CarbonDensity.touch ? 44 : 24;
          expect(
            tester.getBottomLeft(find.byType(_Footer)).dy -
                tester.getCenter(find.text(last)).dy,
            closeTo(height / 2, 1),
            reason: last,
          );
        }
      });
    }

    for (final density in CarbonDensity.values) {
      testWidgets('the words and the name share a baseline, $density', (
        tester,
      ) async {
        await _mount(tester, _line(read('new_ask', ['t1'])), density: density);
        double baseline(String text) {
          final p = tester.renderObject<RenderParagraph>(
            find.descendant(
              of: find.text(text),
              matching: find.byType(RichText),
            ),
          );
          return p.localToGlobal(Offset.zero).dy +
              p.computeDryBaseline(p.constraints, TextBaseline.alphabetic);
        }

        expect(baseline('New task:'), closeTo(baseline('First'), 0.01));
      });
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
