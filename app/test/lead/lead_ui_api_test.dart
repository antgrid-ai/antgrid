import 'package:antgrid/lead/lead_open_task.dart';
import 'package:antgrid/lead/lead_tasks_tab.dart';
import 'package:antgrid/models/lead_tasks_view.dart';
import 'package:antgrid/models/workspace_view.dart';
import 'package:antgrid/providers/agent_transport.dart' show selectedTargetProvider;
import 'package:antgrid/providers/visible_surface.dart';
import 'package:antgrid/lead/lead_strings.dart';
import 'package:antgrid/lead/lead_ui_api.dart';
import 'package:antgrid/models/lead_state.dart';
import 'package:antgrid/models/session_entry.dart';
import 'package:antgrid/providers/sessions.dart';
import 'package:antgrid/services/lead_service.dart' show LeadActionKind;
import 'package:antgrid/services/sessions_service.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';

import '../helpers/toast_host.dart';
import 'lead_fixtures.dart';

SessionEntry _entry(String id, {String? role}) => SessionEntry(
  id: id,
  name: id,
  createdAt: 0,
  lastUsedAt: 0,
  archived: false,
  running: false,
  role: role,
);

/// Pumps a button that runs [run] with a [LeadActions] built from the scope.
Future<void> _pump(
  WidgetTester tester,
  List<Override> overrides,
  Future<void> Function(LeadActions a) run,
) async {
  late LeadActions actions;
  await tester.pumpWidget(
    ProviderScope(
      overrides: overrides,
      child: MaterialApp(
        builder: appToastHostBuilder,
        home: Consumer(
          builder: (context, ref, _) {
            actions = LeadActions.of(context, ref);
            return const SizedBox.shrink();
          },
        ),
      ),
    ),
  );
  await run(actions);
  await tester.pump();
  await tester.pump();
}

void main() {
  testWidgets('say encodes text and targetTaskId only', (tester) async {
    final sent = <Map<String, Object?>>[];
    await _pump(tester, leadTestOverrides(sentLog: sent), (a) async {
      await a.say('hello', targetTaskId: 't1');
    });
    expect(sent.single.keys.toSet(), {'kind', 'text', 'targetTaskId'});
    expect(sent.single['kind'], 'say');
    expect(sent.single['text'], 'hello');
  });

  testWidgets('setCleanupAfter sends the days, and a null days for never', (
    tester,
  ) async {
    final sent = <Map<String, Object?>>[];
    await _pump(tester, leadTestOverrides(sentLog: sent), (a) async {
      await a.setCleanupAfter(LeadCleanupAfter.threeDays);
      await a.setCleanupAfter(LeadCleanupAfter.never);
    });
    expect(sent.first, {'kind': 'set_cleanup_after', 'days': 3});
    expect(sent.last.containsKey('days'), isTrue);
    expect(sent.last['days'], isNull);
  });

  test('the close preview reads what goes, the branches kept and why', () async {
    final sent = <Map<String, Object?>>[];
    final container = ProviderContainer(
      overrides: leadTestOverrides(
        sentLog: sent,
        reply: (_) => const LeadOk({
          'removable': 2,
          'branchesKept': ['orchestrator/a', 'orchestrator/b', 7],
          'kept': [
            {'branch': 'orchestrator/c', 'reason': 'uncommitted'},
            {'branch': 'orchestrator/d', 'reason': 'no_branch'},
            {'branch': 'x', 'reason': 'held'},
          ],
        }),
      ),
    );
    addTearDown(container.dispose);
    const key = (taskId: 't1', sig: '');
    final sub = container.listen(leadClosePreviewProvider(key), (_, _) {});
    addTearDown(sub.close);
    final p = (await container.read(leadClosePreviewProvider(key).future))!;
    expect(p.removable, 2);
    expect(p.branchesKept, ['orchestrator/a', 'orchestrator/b']);
    expect(p.keptFor(LeadCopyKeptReason.uncommitted), 1);
    expect(p.keptFor(LeadCopyKeptReason.noBranch), 1);
    expect(p.keptFor(LeadCopyKeptReason.unknown), 1);
    expect(sent, [
      {'kind': 'close_preview', 'taskId': 't1'},
    ]);
  });

  test('a preview without branchesKept reads as none', () async {
    final container = ProviderContainer(
      overrides: leadTestOverrides(
        reply: (_) => const LeadOk({'removable': 1, 'kept': []}),
      ),
    );
    addTearDown(container.dispose);
    const key = (taskId: 't1', sig: '');
    final sub = container.listen(leadClosePreviewProvider(key), (_, _) {});
    addTearDown(sub.close);
    final p = (await container.read(leadClosePreviewProvider(key).future))!;
    expect(p.branchesKept, isEmpty);
  });

  testWidgets('say without a target omits the key', (tester) async {
    final sent = <Map<String, Object?>>[];
    await _pump(tester, leadTestOverrides(sentLog: sent), (a) async {
      await a.say('hello');
    });
    expect(sent.single.keys.toSet(), {'kind', 'text'});
  });

  testWidgets('compactLead and startFresh send their kind alone', (
    tester,
  ) async {
    final sent = <Map<String, Object?>>[];
    await _pump(tester, leadTestOverrides(sentLog: sent), (a) async {
      await a.compactLead();
      await a.startFresh();
    });
    expect(sent, [
      {'kind': LeadActionKind.compactLead},
      {'kind': LeadActionKind.startFresh},
    ]);
    expect(LeadActionKind.compactLead, 'compact_lead');
    expect(LeadActionKind.startFresh, 'start_fresh');
  });

  testWidgets('a busy or incapable orchestrator says why compacting failed', (
    tester,
  ) async {
    await _pump(
      tester,
      leadTestOverrides(reply: (_) => const LeadRefused('LEAD_TURN_OPEN')),
      (a) async => a.compactLead(),
    );
    expect(find.text(kLeadCompactDisabled), findsOneWidget);
    expect(leadErrorText('LEAD_CANNOT_COMPACT'), kLeadCannotCompact);
  });

  testWidgets('refusal toasts mapped text', (tester) async {
    await _pump(
      tester,
      leadTestOverrides(reply: (_) => const LeadRefused('UNKNOWN_TASK')),
      (a) async => a.startTask('t1'),
    );
    expect(find.text("That's no longer there."), findsOneWidget);
  });

  testWidgets('already answered shows no toast', (tester) async {
    await _pump(
      tester,
      leadTestOverrides(reply: (_) => const LeadRefused('ALREADY_ANSWERED')),
      (a) async => a.answerApproval('a1', LeadApprovalDecision.deny),
    );
    expect(find.text(leadErrorText('ALREADY_ANSWERED')), findsNothing);
    expect(find.text(kLeadRequestRefused), findsNothing);
  });

  testWidgets('unreachable toasts Couldn\'t reach your computer.', (
    tester,
  ) async {
    await _pump(
      tester,
      leadTestOverrides(reply: (_) => const LeadUnreachable()),
      (a) async => a.startTask('t1'),
    );
    expect(find.text("Couldn't reach your computer."), findsOneWidget);
  });

  testWidgets('a failure is not sent again', (tester) async {
    final sent = <Map<String, Object?>>[];
    await _pump(
      tester,
      leadTestOverrides(
        sentLog: sent,
        reply: (_) => const LeadUnreachable(),
      ),
      (a) async => a.startTask('t1'),
    );
    expect(sent, hasLength(1));
  });

  testWidgets('toastOnFailure false stays silent', (tester) async {
    await _pump(
      tester,
      leadTestOverrides(reply: (_) => const LeadUnreachable()),
      (a) async => a.send({'kind': 'get_task', 'taskId': 't1'}, toastOnFailure: false),
    );
    expect(find.text(kLeadCouldNotReach), findsNothing);
  });

  testWidgets('cancel_confirm answers encode cancel_task and keep_working', (
    tester,
  ) async {
    final sent = <Map<String, Object?>>[];
    await _pump(tester, leadTestOverrides(sentLog: sent), (a) async {
      await a.answerNeedsYou('ny1', 'cancel_task');
      await a.answerNeedsYou('ny1', 'keep_working');
    });
    expect(sent[0], {
      'kind': 'answer_needs_you',
      'needsYouId': 'ny1',
      'choice': 'cancel_task',
    });
    expect(sent[1]['choice'], 'keep_working');
  });

  testWidgets('edit_draft encodes only what changed', (tester) async {
    final sent = <Map<String, Object?>>[];
    await _pump(tester, leadTestOverrides(sentLog: sent), (a) async {
      await a.editDraft('d1', title: 'New');
      await a.answerApproval('a1', LeadApprovalDecision.approveOnce);
    });
    expect(sent[0], {'kind': 'edit_draft', 'taskId': 'd1', 'title': 'New'});
    expect(sent[1]['decision'], 'approve_once');
  });

  group('leadChatModeProvider', () {
    ProviderContainer container({
      required SessionEntry entry,
      bool supported = true,
      Map<String, Object?>? lead,
    }) {
      final c = ProviderContainer(
        overrides: [
          ...leadTestOverrides(
            supported: supported,
            state: leadStateFixture(lead: lead),
          ),
          freshSessionsStateProvider.overrideWithValue(
            SessionsState(projectId: 'p', sessions: [entry]),
          ),
        ],
      );
      addTearDown(c.dispose);
      return c;
    }

    test('current, past, none', () {
      expect(
        container(
          entry: _entry('s-lead', role: 'lead'),
        ).read(leadChatModeProvider('s-lead')),
        LeadChatMode.current,
      );
      expect(
        container(
          entry: _entry('s-old', role: 'lead'),
        ).read(leadChatModeProvider('s-old')),
        LeadChatMode.past,
      );
      expect(
        container(
          entry: _entry('s-lead', role: 'lead'),
          lead: {
            'sessionId': 's-lead',
            'tool': 'claude',
            'status': 'closed',
            'concurrency': 3,
          },
        ).read(leadChatModeProvider('s-lead')),
        LeadChatMode.past,
      );
      expect(
        container(entry: _entry('plain')).read(leadChatModeProvider('plain')),
        LeadChatMode.none,
      );
    });

    test('none when the machine has no Orchestrator support', () {
      expect(
        container(
          entry: _entry('s-lead', role: 'lead'),
          supported: false,
        ).read(leadChatModeProvider('s-lead')),
        LeadChatMode.none,
      );
    });
  });

  test('task predicates and current goal', () {
    final s = leadStateFixture();
    expect(leadTaskFinished(s.taskById('t5')!), isTrue);
    expect(leadTaskActive(s.taskById('t5')!), isFalse);
    expect(leadTaskActive(s.taskById('t1')!), isTrue);
    expect(leadCurrentGoal(s.taskById('t1')!)!.id, 't1-g2');
    expect(leadCurrentGoal(s.taskById('t4')!)!.id, 't4-g1');
    expect(leadTaskTakesMessages(s.taskById('t5')!), isTrue);
  });

  test('message targets are open tasks, then finished ones', () {
    final s = leadStateFixture(
      tasks: [
        leadTaskJson('ready', state: 'done', order: 1),
        leadTaskJson('gone', state: 'cancelled', order: 2),
        leadDraftJson(id: 'draft'),
        leadTaskJson('open', order: 4),
      ],
    );
    expect([for (final t in leadMessageTargets(s)) t.id], ['open', 'ready']);
  });

  testWidgets('messageTask says it on a finished task, adds it to an open one', (
    tester,
  ) async {
    final s = leadStateFixture(
      tasks: [leadTaskJson('a'), leadTaskJson('b', state: 'done', order: 2)],
    );
    final sent = <Map<String, Object?>>[];
    await _pump(tester, leadTestOverrides(sentLog: sent), (a) async {
      await a.messageTask(s.taskById('a')!, 'more');
      await a.messageTask(s.taskById('b')!, 'merge it');
    });
    expect([for (final m in sent) m['kind']], ['add_to_task', 'say']);
    expect(sent.last['targetTaskId'], 'b');
    expect(sent.last['text'], 'merge it');
  });

  group('closing a finished task', () {
    final open = leadStateFixture(
      tasks: [leadTaskJson('t1', state: 'done', title: 'Fix login')],
      approvals: [
        leadApprovalJson(command: 'git push\n  origin'),
        leadApprovalJson(id: 'a2', state: 'answered'),
        leadApprovalJson(id: 'a3', taskId: 't2'),
      ],
      needsYou: [
        leadNeedsYouJson(
          id: 'q',
          kind: 'lead_question',
          ask: leadMultiQuestionAskJson(),
        ),
        leadNeedsYouJson(id: 'h', kind: 'cleanup_held'),
      ],
    );

    Future<List<LeadCloseAsk>> asks(
      LeadOutcome Function(Map<String, Object?>) reply,
    ) async {
      final c = ProviderContainer(overrides: leadTestOverrides(reply: reply));
      addTearDown(c.dispose);
      return (await leadCloseAsks(c, open, 't1')).asks;
    }

    test('the bridge says what is open, and an empty list means nothing is', () async {
      expect(
        await asks(
          (_) => const LeadOk({
            'removable': 1,
            'asks': [
              {'kind': 'message', 'text': 'also do x'},
              {'kind': 'approval', 'text': 'git push'},
              {'kind': 'question'},
            ],
          }),
        ),
        [
          (kind: LeadCloseAskKind.message, text: 'also do x'),
          (kind: LeadCloseAskKind.approval, text: 'git push'),
        ],
      );
      expect(await asks((_) => const LeadOk({'removable': 1, 'asks': []})), isEmpty);
    });

    test('an older bridge falls back to what the frame shows open', () async {
      final got = await asks((_) => const LeadOk({'removable': 1}));
      expect(got, hasLength(4));
      expect(
        {for (final a in got) a.kind},
        {LeadCloseAskKind.question, LeadCloseAskKind.approval},
      );
      expect(got.last.text, 'git push origin');
    });

    test('a failed preview is asked once more before the close decides', () async {
      var calls = 0;
      final got = await asks((_) {
        calls++;
        return calls == 1
            ? const LeadUnreachable()
            : const LeadOk({'removable': 1, 'asks': []});
      });
      expect(calls, 2);
      expect(got, isEmpty);
    });

    test('a question arriving changes the preview key', () {
      final before = leadStateFixture(
        tasks: [leadTaskJson('t1', state: 'done')],
        approvals: const [],
        needsYou: const [],
      );
      expect(
        leadClosePreviewKey(before, 't1'),
        isNot(leadClosePreviewKey(open, 't1')),
      );
      expect(
        leadClosePreviewKey(open, 't1'),
        leadClosePreviewKey(open, 't1'),
      );
    });

    test('the dialog lists each kind with its quotes', () {
      final groups = leadCloseAskGroups('Fix login', [
        (kind: LeadCloseAskKind.message, text: 'm'),
        (kind: LeadCloseAskKind.question, text: 'q1'),
        (kind: LeadCloseAskKind.approval, text: 'a'),
        (kind: LeadCloseAskKind.question, text: 'q2'),
      ]);
      expect([for (final g in groups) g.intro], [
        'Fix login still has 2 open questions:',
        'Fix login is waiting for your approval:',
        'Fix login has a message the orchestrator has not handled:',
      ]);
      expect(groups.first.quotes, ['“q1”', '“q2”']);
    });

    for (final (kind, detail, text) in [
      ('worker_exited', const <String, Object?>{}, 'Fix login stopped unexpectedly'),
      ('no_proof', const <String, Object?>{}, 'No proof for this goal'),
      ('cancel_confirm', const <String, Object?>{}, 'Cancel Fix login?'),
      (
        'worker_failed',
        const <String, Object?>{'agent': 'Codex', 'reason': 'sign_in'},
        "Codex can't sign in",
      ),
      ('from_a_newer_bridge', const <String, Object?>{}, 'An agent is asking to go ahead.'),
      ('worker_question', const <String, Object?>{}, 'Question from the agent'),
      ('lead_question', const <String, Object?>{}, 'Question from the orchestrator'),
      ('cleanup_held', const <String, Object?>{}, ''),
      ('approval', const <String, Object?>{}, ''),
    ]) {
      test('an older bridge: an open $kind row '
          '${text == '' ? 'is not asked about' : 'asks first'}', () {
        final got = leadCloseAsksFromState(
          leadStateFixture(
            tasks: [leadTaskJson('t1', state: 'done', title: 'Fix login')],
            approvals: const [],
            needsYou: [leadNeedsYouJson(kind: kind, detail: detail)],
          ),
          't1',
        );
        if (text == '') {
          expect(got, isEmpty);
          return;
        }
        expect(got.single.kind, LeadCloseAskKind.question);
        expect(got.single.text, text);
      });
    }

    test('the branch line needs a branch, and says not merged only when '
        'nothing else could have kept it', () {
      String? line(
        LeadClosePreviewView? p, {
        Map<String, Object?> patch = const {},
        List<Map<String, Object?>> others = const [],
      }) {
        final s = leadStateFixture(
          tasks: [
            {...leadTaskJson('t', state: 'done'), ...patch},
            ...others,
          ],
        );
        return leadCloseAskBranchLine(s, s.taskById('t')!, p);
      }

      const gone = LeadClosePreviewView(removable: 1, branchesKept: ['fix/a']);
      expect(line(null), isNull);
      expect(line(const LeadClosePreviewView(removable: 1)), isNull);
      expect(line(gone), 'The branch fix/a stays as it is, not merged.');
      const plain = 'The branch fix/a stays as it is.';
      expect(line(gone, patch: {'newBranch': 'fix/a'}), plain);
      expect(
        line(
          gone,
          patch: {
            'pr': {'url': 'https://example.com/pull/1', 'at': 1},
          },
        ),
        plain,
      );
      // The bridge keeps a branch another task builds on without checking
      // whether it is merged, and the frame does not name a task's base.
      expect(line(gone, others: [leadTaskJson('b', order: 2)]), plain);
      expect(
        line(
          const LeadClosePreviewView(
            removable: 0,
            kept: [(branch: 'fix/a', reason: LeadCopyKeptReason.uncommitted)],
          ),
        ),
        plain,
      );
    });

    test('the button and its lines fit a done and a cancelled task', () {
      final now = DateTime(2026, 12, 24, 11);
      final closes = DateTime(2026, 12, 29, 9).millisecondsSinceEpoch;
      final s = leadStateFixture(
        tasks: [
          {...leadTaskJson('d', state: 'done'), 'closesAt': closes},
          {
            ...leadTaskJson('c', state: 'cancelled', order: 2),
            'closesAt': closes,
          },
          leadTaskJson('n', state: 'done', order: 3),
        ],
      );
      final d = s.taskById('d')!;
      final c = s.taskById('c')!;
      const copy = LeadClosePreviewView(removable: 1, branchesKept: ['b']);
      const none = LeadClosePreviewView(removable: 0);
      expect(leadCloseLabel(d, none), 'Mark done');
      expect(leadCloseLabel(c, copy), 'Remove copy');
      expect(leadCloseLabel(c, none), 'Remove from list');
      expect(leadClosePreviewText(d, copy), startsWith('Mark done deletes'));
      expect(leadClosePreviewText(c, copy), startsWith('Remove copy deletes'));
      expect(leadClosePreviewText(d, none), isNull);
      expect(
        leadClosesLine(d, null, now),
        'Marked done automatically after Dec 29.',
      );
      expect(leadClosesLine(s.taskById('n')!, null, now), isNull);
      expect(
        leadClosesLine(c, copy, now),
        'Its copy is removed automatically after Dec 29.',
      );
      expect(leadClosesLine(c, none, now), isNull);
    });
  });

  testWidgets('answerQuestion encodes the answer choice and leaves empties off',
      (tester) async {
    final sent = <Map<String, Object?>>[];
    await _pump(tester, leadTestOverrides(sentLog: sent), (a) async {
      await a.answerQuestion('ny1', optionIds: ['o1'], text: 'because');
      await a.answerQuestion('ny2', optionIds: [], text: '');
    });
    expect(sent[0], {
      'kind': LeadActionKind.answerNeedsYou,
      'needsYouId': 'ny1',
      'choice': 'answer',
      'optionIds': ['o1'],
      'text': 'because',
    });
    expect(sent[1], {
      'kind': LeadActionKind.answerNeedsYou,
      'needsYouId': 'ny2',
      'choice': 'answer',
    });
  });

  testWidgets('listBranches sends the bare action', (tester) async {
    final sent = <Map<String, Object?>>[];
    await _pump(tester, leadTestOverrides(sentLog: sent), (a) async {
      await a.listBranches();
    });
    expect(sent, [
      {'kind': LeadActionKind.listBranches},
    ]);
  });

  testWidgets('returnToLead encodes the session id', (tester) async {
    final sent = <Map<String, Object?>>[];
    await _pump(tester, leadTestOverrides(sentLog: sent), (a) async {
      await a.returnToLead('w1');
    });
    expect(sent, [
      {'kind': LeadActionKind.returnToLead, 'sessionId': 'w1'},
    ]);
  });

  testWidgets('editDraft carries the base only when given', (tester) async {
    final sent = <Map<String, Object?>>[];
    await _pump(tester, leadTestOverrides(sentLog: sent), (a) async {
      await a.editDraft('t1', base: 'release');
      await a.editDraft('t1', title: 'New');
    });
    expect(sent[0], {
      'kind': LeadActionKind.editDraft,
      'taskId': 't1',
      'base': 'release',
    });
    expect(sent[1].containsKey('base'), isFalse);
  });

  testWidgets('answerQuestion sends a plain option index alone', (tester) async {
    final sent = <Map<String, Object?>>[];
    await _pump(tester, leadTestOverrides(sentLog: sent), (a) async {
      await a.answerQuestion(
        'ny1',
        optionIds: ['o1'],
        text: 'because',
        plainOptionIndex: 2,
      );
    });
    expect(sent.single, {
      'kind': LeadActionKind.answerNeedsYou,
      'needsYouId': 'ny1',
      'choice': 'answer',
      'plainOptionIndex': 2,
    });
  });

  testWidgets('take and wake send their wire choices', (tester) async {
    final sent = <Map<String, Object?>>[];
    await _pump(tester, leadTestOverrides(sentLog: sent), (a) async {
      await a.takeQuestion('ny1');
      await a.wakeLead('ny2');
    });
    expect(sent, [
      {'kind': 'answer_needs_you', 'needsYouId': 'ny1', 'choice': 'take'},
      {'kind': 'answer_needs_you', 'needsYouId': 'ny2', 'choice': 'wake_lead'},
    ]);
  });

  testWidgets('answerLeadQuestion sends one of option or text per answer', (
    tester,
  ) async {
    final sent = <Map<String, Object?>>[];
    await _pump(tester, leadTestOverrides(sentLog: sent), (a) async {
      await a.answerLeadQuestion('ny1', [
        (questionId: 'q1', optionId: 'a', text: null),
        (questionId: 'q2', optionId: null, text: 'my words'),
      ]);
    });
    expect(sent.single, {
      'kind': 'answer_needs_you',
      'needsYouId': 'ny1',
      'choice': 'answer',
      'answers': [
        {'questionId': 'q1', 'optionId': 'a'},
        {'questionId': 'q2', 'text': 'my words'},
      ],
    });
  });

  testWidgets('decision, message and to-do actions send exact maps', (
    tester,
  ) async {
    final sent = <Map<String, Object?>>[];
    await _pump(tester, leadTestOverrides(sentLog: sent), (a) async {
      await a.undoDecision('d1');
      await a.setDecisionScope('d1', 'project');
      await a.setDecisionScope('d1', 'task', taskId: 't1');
      await a.notThis('m1');
      await a.makeTaskFrom('m1');
      await a.confirmPlan('p1', null);
      await a.confirmPlan('p1', [
        (questionId: 'q1', optionId: 'a', text: null, needsYouId: 'ny1'),
      ]);
      await a.getPlan('p1');
      await a.todoMove('t1', 2);
      await a.todoDrop('t1');
      await a.todoOk('t1');
      await a.todoKeep('t1');
      await a.suggestionAdd('t1');
      await a.suggestionDismiss('t1');
      await a.setKeepGoing(true);
      await a.nextUpNotNow('c1');
    });
    expect(sent, [
      {'kind': 'undo_decision', 'decisionId': 'd1'},
      {'kind': 'set_decision_scope', 'decisionId': 'd1', 'scope': 'project'},
      {
        'kind': 'set_decision_scope',
        'decisionId': 'd1',
        'scope': 'task',
        'taskId': 't1',
      },
      {'kind': 'not_this', 'userMessageId': 'm1'},
      {'kind': 'make_task_from', 'userMessageId': 'm1'},
      {'kind': 'confirm_plan', 'planId': 'p1'},
      {
        'kind': 'confirm_plan',
        'planId': 'p1',
        'answers': [
          {'questionId': 'q1', 'needsYouId': 'ny1', 'optionId': 'a'},
        ],
      },
      {'kind': 'get_plan', 'planId': 'p1'},
      {'kind': 'todo_move', 'taskId': 't1', 'toPosition': 2},
      {'kind': 'todo_drop', 'taskId': 't1'},
      {'kind': 'todo_ok', 'taskId': 't1'},
      {'kind': 'todo_keep', 'taskId': 't1'},
      {'kind': 'suggestion_add', 'taskId': 't1'},
      {'kind': 'suggestion_dismiss', 'taskId': 't1'},
      {'kind': 'set_keep_going', 'on': true},
      {'kind': 'next_up_not_now', 'changeSetId': 'c1'},
    ]);
  });

  group('opening the Tasks tab', () {
    Future<(ProviderContainer, WidgetRef, BuildContext)> pumpRef(
      WidgetTester tester,
    ) async {
      late WidgetRef ref;
      late BuildContext context;
      await tester.pumpWidget(
        ProviderScope(
          child: MaterialApp(
            home: Consumer(
              builder: (c, r, _) {
                context = c;
                ref = r;
                return const SizedBox.shrink();
              },
            ),
          ),
        ),
      );
      return (ProviderScope.containerOf(context), ref, context);
    }

    // With no shell mounted a reveal is handed over as a pending view.
    WorkspaceView? revealed(ProviderContainer c) =>
        c.read(pendingWorkspaceViewProvider)?.value;

    testWidgets('a task opens over the list, a list request closes it', (
      tester,
    ) async {
      final (c, ref, context) = await pumpRef(tester);
      final tab = leadTasksTabProvider('s1');
      c.read(pendingAgentPageProvider.notifier).set((
        target: c.read(selectedTargetProvider),
        value: true,
      ));

      openLeadTask(context, ref, sessionId: 's1', taskId: 't1');
      expect(c.read(tab), const LeadTasksTabState(taskId: 't1', takeFocus: true));
      expect(revealed(c), WorkspaceView.tasks);
      // Left pending, it would swipe a phone back off the tab.
      expect(c.read(pendingAgentPageProvider), isNull);

      openLeadTasks(context, ref, 's1', group: LeadTaskGroup.upNext);
      expect(c.read(tab).taskId, isNull);
      expect(c.read(tab).side, LeadTasksSide.tasks);
      expect(c.read(tab).jumpTo, LeadTaskGroup.upNext);
    });

    testWidgets('decisions open the tab on its Decisions side, and a task '
        'opened there goes back to it', (tester) async {
      final (c, ref, context) = await pumpRef(tester);
      final tab = leadTasksTabProvider('s1');

      openLeadDecisions(context, ref, 's1');
      expect(c.read(tab).side, LeadTasksSide.decisions);
      expect(revealed(c), WorkspaceView.tasks);

      openLeadTask(context, ref, sessionId: 's1', taskId: 't1');
      c.read(tab.notifier).closeTask();
      expect(c.read(tab), const LeadTasksTabState(side: LeadTasksSide.decisions));
    });

    testWidgets("a worker's session is opened on its transcript", (
      tester,
    ) async {
      final (c, ref, _) = await pumpRef(tester);
      openLeadWorkerSession(ref, 'w1');
      expect(c.read(activeSessionIdProvider), 'w1');
      expect(c.read(pendingAgentPageProvider)?.value, isTrue);
    });

    testWidgets("the diff hands Git over for the worker's session", (
      tester,
    ) async {
      final (c, ref, _) = await pumpRef(tester);
      openLeadTaskDiff(
        ref,
        leadStateFixture(
          workers: [leadWorkerJson(sessionId: 'w1', taskId: 't1')],
        ),
        't1',
      );
      expect(c.read(activeSessionIdProvider), 'w1');
      expect(revealed(c), WorkspaceView.git);
      // The transcript must not be asked for, or a phone lands off Git.
      expect(c.read(pendingAgentPageProvider), isNull);
    });
  });

  testWidgets('confirmPlan leaves an empty answer list off', (tester) async {
    final sent = <Map<String, Object?>>[];
    await _pump(tester, leadTestOverrides(sentLog: sent), (a) async {
      await a.confirmPlan('p1', const []);
    });
    expect(sent.single, {'kind': 'confirm_plan', 'planId': 'p1'});
  });

  testWidgets('getPlan does not toast a failure', (tester) async {
    await _pump(
      tester,
      leadTestOverrides(reply: (_) => const LeadUnreachable()),
      (a) async => a.getPlan('p1'),
    );
    expect(find.text(kLeadCouldNotReach), findsNothing);
  });

  test('a plan that failed to load is asked for again', () async {
    final sent = <Map<String, Object?>>[];
    final container = ProviderContainer(
      overrides: leadTestOverrides(
        sentLog: sent,
        reply: (_) => const LeadUnreachable(),
      ),
    );
    addTearDown(container.dispose);
    final first = container.listen(leadPlanProvider('p1'), (_, _) {});
    expect(await container.read(leadPlanProvider('p1').future), isNull);
    first.close();
    await container.pump();
    final second = container.listen(leadPlanProvider('p1'), (_, _) {});
    addTearDown(second.close);
    expect(await container.read(leadPlanProvider('p1').future), isNull);
    expect(sent, [
      {'kind': 'get_plan', 'planId': 'p1'},
      {'kind': 'get_plan', 'planId': 'p1'},
    ]);
  });

  test('a loaded plan is read from the result and kept', () async {
    final sent = <Map<String, Object?>>[];
    final container = ProviderContainer(
      overrides: leadTestOverrides(
        sentLog: sent,
        reply: (_) => const LeadOk({
          'plan': {
            'id': 'p1',
            'at': 1,
            'status': 'waiting',
            'source': {'kind': 'file', 'path': 'TODO.md'},
            'intro': 'From TODO.md',
            'items': [
              {'title': 'Fix the login', 'short': 'Login', 'after': []},
            ],
            'leftOut': [],
            'questionIds': [],
          },
        }),
      ),
    );
    addTearDown(container.dispose);
    final first = container.listen(leadPlanProvider('p1'), (_, _) {});
    final plan = await container.read(leadPlanProvider('p1').future);
    expect(plan?.id, 'p1');
    expect(plan?.items.single.title, 'Fix the login');
    first.close();
    await container.pump();
    expect(
      (await container.read(leadPlanProvider('p1').future))?.id,
      'p1',
    );
    expect(sent, hasLength(1));
  });
}
