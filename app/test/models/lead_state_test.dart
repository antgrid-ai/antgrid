import 'package:antgrid/models/ab_message.dart';
import 'package:antgrid/models/lead_messages.dart';
import 'package:antgrid/models/lead_state.dart';
import 'package:flutter_test/flutter_test.dart';

import '../lead/lead_fixtures.dart';

Map<String, dynamic> _goal(
  String id, {
  String proofKind = 'report',
  String state = 'open',
}) => {
  'id': id,
  'title': 'Goal $id',
  'ref': 'g$id',
  'state': state,
  'proofKind': proofKind,
};

Map<String, dynamic> _task(
  String id, {
  String state = 'working',
  List<Map<String, dynamic>>? goals,
  Map<String, dynamic>? now,
  Map<String, dynamic> extra = const {},
}) => {
  'id': id,
  'title': 'Task $id',
  'short': 'T$id',
  'state': state,
  'order': 1,
  'areas': <String>['app'],
  'asked': 1000,
  'firstMessageId': 'm-$id',
  'firstWords': 'do the thing',
  'n': 0,
  'm': 1,
  'goals': goals ?? [_goal('1')],
  'now': ?now,
  'busy': false,
  'needsYouIds': <String>[],
  'safeguardCount': 0,
  'routineCount': 0,
  'reportOnly': false,
  ...extra,
};

Map<String, dynamic> _frame({
  List<Map<String, dynamic>>? tasks,
  Map<String, dynamic> extra = const {},
}) => {
  'type': 'lead:state',
  'projectId': 'antgrid',
  'at': 5000,
  'lead': {
    'sessionId': 's-lead',
    'tool': 'claude',
    'status': 'running',
    'concurrency': 3,
  },
  'tasks': tasks ?? [_task('1')],
  'approvals': <Map<String, dynamic>>[],
  'needsYou': <Map<String, dynamic>>[],
  'workers': <Map<String, dynamic>>[],
  'userMessages': <Map<String, dynamic>>[],
  'quiet': false,
  ...extra,
};

Map<String, dynamic> _fullGoal(String id) => {
  'id': id,
  'title': 'Goal $id',
  'ref': 'g$id',
  'quote': 'make it so',
  'sourceMessageId': 'm1',
  'addedAt': 10,
  'addedAfterStart': false,
  'dependsOn': <String>[],
  'expects': 'the tests pass',
  'proof': {'kind': 'report'},
  'state': 'open',
};

Map<String, dynamic> _draft() => {
  'id': 'd1',
  'title': 'Draft',
  'short': 'Draft',
  'slug': 'draft',
  'areas': <String>[],
  'state': 'draft',
  'order': 2,
  'createdAt': 900,
  'firstMessageId': 'm9',
  'goals': [
    _fullGoal('1'),
    _fullGoal('2'),
    {..._fullGoal('3'), 'state': 'dropped'},
  ],
  'safeguards': <Map<String, dynamic>>[],
  'firstWords': 'draft words',
  'needsYouIds': <String>[],
};

void main() {
  test('a worker question parses, and an unknown kind maps to unknown', () {
    LeadNeedsYouModel? parse(Map<String, dynamic> question) =>
        LeadNeedsYouModel.fromJson({
          'id': 'ny',
          'kind': 'worker_question',
          'since': 1,
          'question': question,
        });
    final n = parse({
      'questionId': 'q1',
      'kind': 'multi_select',
      'prompt': 'Which?',
      'isSecret': true,
      'options': [
        {'id': 'a', 'label': 'A', 'description': 'first'},
        {'id': 'b', 'label': 'B'},
        {'label': 'no id'},
      ],
      'more': 2,
    })!;
    expect(n.kind, LeadNeedsYouKind.workerQuestion);
    final q = n.question!;
    expect(q.kind, LeadQuestionKind.multiSelect);
    expect(q.isSecret, isTrue);
    expect(q.more, 2);
    expect([for (final o in q.options) o.id], ['a', 'b']);
    expect(q.options.first.description, 'first');
    expect(
      parse({'questionId': 'q', 'kind': 'future', 'prompt': 'p'})!.question!.kind,
      LeadQuestionKind.unknown,
    );
    expect(parse({'kind': 'text', 'prompt': 'p'})!.question, isNull);
    expect(
      LeadNeedsYouModel.fromJson({'id': 'x', 'kind': 'worker_failed', 'since': 1})!
          .kind,
      LeadNeedsYouKind.workerFailed,
    );
  });

  test('a draft base gives baseBranch and a started task has none', () {
    final withBase = LeadTaskModel.fromJson({
      ...leadDraftDetail('d'),
      'short': 'D',
      'base': {'branch': 'main', 'by': 'user', 'at': 5, 'quote': 'into main'},
    })!;
    expect(withBase.draft!.base!.by, 'user');
    expect(withBase.draft!.base!.quote, 'into main');
    expect(withBase.baseBranch, 'main');
    expect(withBase.draft!.baseBranch, 'main');

    expect(LeadTaskModel.fromJson(_task('2'))!.baseBranch, isNull);
    expect(
      LeadTaskModel.fromJson({...leadDraftDetail('d'), 'short': 'D'})!.baseBranch,
      isNull,
    );
    expect(LeadTaskBaseModel.fromJson({'by': 'user'}), isNull);
  });

  test('inControlVia typed marks control by typing', () {
    LeadWorkerModel worker(String? via) => LeadWorkerModel.fromJson({
      'sessionId': 'w',
      'taskId': 't',
      'tool': 'claude',
      'checkoutKind': 'worktree',
      'running': true,
      'wantRunning': true,
      'inControl': true,
      'inControlVia': ?via,
    })!;
    expect(worker('typed').inControlByTyping, isTrue);
    expect(worker('step_in').inControlByTyping, isFalse);
    expect(worker(null).inControlByTyping, isFalse);
  });

  test('parses the canvas story state', () {
    final tasks = [
      _task(
        '1',
        state: 'needs_you',
        goals: [
          _goal('1'),
          _goal('2'),
          _goal('3'),
          _goal('4', proofKind: 'merge'),
        ],
      ),
      for (var i = 2; i <= 5; i++) _task('$i', state: 'queued'),
    ];
    final json = _frame(
      tasks: tasks,
      extra: {
        'approvals': [
          {
            'id': 'a1',
            'taskId': '1',
            'kind': 'worker_prompt',
            'command': 'bun run --filter antgrid-relay migrate',
            'createdAt': 10,
            'state': 'open',
          },
        ],
        'workers': [
          {
            'sessionId': 'w1',
            'taskId': '1',
            'tool': 'claude',
            'branch': 'feat/x',
            'checkoutKind': 'managed-worktree',
            'running': true,
            'wantRunning': true,
            'inControl': false,
          },
        ],
      },
    );
    final state = LeadStateModel.fromJson(json)!;
    expect(state.tasks.length, 5);
    expect(state.tasks[0].state, LeadTaskState.needsYou);
    expect(state.tasks[0].goals.where((g) => g.isMerge).length, 1);
    expect(state.approvals.single.kind, LeadApprovalKind.workerPrompt);
    expect(state.lead!.status, LeadRunStatus.running);
    expect(state.quiet, isFalse);
    expect(state.workerBySession('w1')!.wantRunning, isTrue);
    expect(state.taskById('3')!.id, '3');
    expect(state.isOpen, isTrue);
    expect(parseAbMessage(json), isA<LeadStateMessage>());
  });

  test('a draft carries its full detail', () {
    final state = LeadStateModel.fromJson(_frame(tasks: [_draft()]))!;
    final t = state.tasks.single;
    expect(t.state, LeadTaskState.draft);
    expect(t.draft, isNotNull);
    expect(t.draft!.goals.first.quote, 'make it so');
    expect(t.draft!.goals.first.expects, 'the tests pass');
    expect(t.draft!.goals.first.proofKind, LeadProofKind.report);
    expect(t.m, 2);
    expect(t.n, 0);
    expect(t.asked, 900);
    expect(t.firstWords, 'draft words');
    expect(t.goals.length, 3);
  });

  test('a goal on the light task wire reads its merge target', () {
    final t = LeadTaskModel.fromJson(
      _task('1', goals: [
        {..._goal('1', proofKind: 'merge'), 'into': 'release'},
      ]),
    )!;
    expect(t.goals.first.into, 'release');
  });

  test('a started task has no detail', () {
    final t = LeadStateModel.fromJson(_frame())!.tasks.single;
    expect(t.draft, isNull);
    expect(t.goals.first.quote, isNull);
  });

  test('a started task reads firstMessageId and finishedAt', () {
    final done = LeadTaskModel.fromJson(
      _task('1', state: 'done', extra: {'finishedAt': 1700}),
    )!;
    expect(done.firstMessageId, 'm-1');
    expect(done.finishedAt, 1700);
    expect(LeadTaskModel.fromJson(_task('2'))!.finishedAt, isNull);
    final noAnchor = _task('3')..remove('firstMessageId');
    expect(LeadTaskModel.fromJson(noAnchor), isNull);
    final state = LeadStateModel.fromJson(
      _frame(tasks: [noAnchor, _task('4')]),
    )!;
    expect(state.tasks.single.id, '4');
  });

  test('a result error carries its detail', () {
    final msg = LeadResultMessage.fromJson({
      'requestId': 'r1',
      'ok': false,
      'error': {
        'code': 'ALREADY_ANSWERED',
        'message': 'x',
        'detail': {'state': 'approved'},
      },
    })!;
    expect(msg.errorCode, 'ALREADY_ANSWERED');
    expect(msg.errorDetail, {'state': 'approved'});
    final bad = LeadResultMessage.fromJson({
      'requestId': 'r1',
      'ok': false,
      'error': {'code': 'X', 'message': 'x', 'detail': 'nope'},
    })!;
    expect(bad.errorDetail, isNull);
    expect(LeadResultMessage.fromJson({'requestId': 1, 'ok': true}), isNull);
    expect(LeadResultMessage.fromJson({'requestId': 'r', 'ok': 'y'}), isNull);
  });

  test('the get_task detail parses safeguards', () {
    final detail = LeadTaskDetailModel.fromJson({
      ..._draft(),
      'state': 'working',
      'safeguards': [
        {
          'id': 's1',
          'at': 3,
          'kind': 'soft_warning',
          'routine': false,
          'command': 'rm x',
          'description': 'warned',
        },
        {
          'id': 's2',
          'at': 4,
          'kind': 'snapshot',
          'routine': true,
          'command': 'git x',
          'description': 'snap',
        },
      ],
    })!;
    expect(detail.safeguards.length, 2);
  });

  test('freshAt is read, and is null when the bridge sends none', () {
    LeadRunModel? run(Map<String, dynamic> extra) => LeadRunModel.fromJson({
      'sessionId': 's-lead',
      'tool': 'claude',
      'status': 'running',
      'concurrency': 3,
      ...extra,
    });
    expect(run({'freshAt': 1234})!.freshAt, 1234);
    expect(run({})!.freshAt, isNull);
  });

  test('slotsUsed and waitingOnTaskId are read, and default to absent', () {
    LeadRunModel? run(Map<String, dynamic> extra) => LeadStateModel.fromJson(
      _frame(
        extra: {
          'lead': {
            'sessionId': 's-lead',
            'tool': 'claude',
            'status': 'running',
            'concurrency': 3,
            ...extra,
          },
        },
      ),
    )!.lead;
    expect(run({'slotsUsed': 2})!.slotsUsed, 2);
    expect(run({})!.slotsUsed, 0);
    expect(run({'slotsUsed': 99})!.slotsUsed, 5);

    final t = LeadTaskModel.fromJson(
      _task('1')..addAll({'state': 'paused', 'waitingOnTaskId': 't0'}),
    )!;
    expect(t.waitingOnTaskId, 't0');
    expect(LeadTaskModel.fromJson(_task('2'))!.waitingOnTaskId, isNull);
    final detail = LeadTaskDetailModel.fromJson({
      ..._draft(),
      'state': 'paused',
      'waitingOnTaskId': 't0',
    })!;
    expect(detail.waitingOnTaskId, 't0');
  });

  test('summaryHash changes only with the task', () {
    final a = LeadTaskModel.fromJson(_task('1', now: _now('a')))!;
    final b = LeadTaskModel.fromJson(_task('1', now: _now('a')))!;
    final c = LeadTaskModel.fromJson(_task('1', now: _now('b')))!;
    expect(a.summaryHash, b.summaryHash);
    expect(a.summaryHash, isNot(c.summaryHash));
  });

  test('an unknown task state is kept as unknown', () {
    final t = LeadTaskModel.fromJson(_task('1', state: 'blocked'))!;
    expect(t.state, LeadTaskState.unknown);
  });

  test('a malformed task is skipped, not fatal', () {
    final noId = _task('1')..remove('id');
    final state = LeadStateModel.fromJson(_frame(tasks: [noId, _task('2')]))!;
    expect(state.tasks.length, 1);
  });

  test('missing quiet or tasks drops the frame', () {
    expect(LeadStateModel.fromJson(_frame()..remove('quiet')), isNull);
    expect(LeadStateModel.fromJson(_frame()..remove('tasks')), isNull);
    expect(LeadStateMessage.fromJson(_frame()..remove('quiet')), isNull);
  });

  test('orchestrator null means no orchestrator', () {
    final s = LeadStateModel.fromJson(_frame(extra: {'lead': null}))!;
    expect(s.lead, isNull);
    expect(s.isOpen, isFalse);
    final bad = LeadStateModel.fromJson(
      _frame(
        extra: {
          'lead': {'sessionId': 1},
        },
      ),
    )!;
    expect(bad.lead, isNull);
  });

  test('storeUnreadable defaults to false', () {
    final s = LeadStateModel.fromJson(_frame())!;
    expect(s.storeUnreadable, isFalse);
    expect(s.storeWriteFailing, isFalse);
    final t = LeadStateModel.fromJson(
      _frame(extra: {'storeUnreadable': true}),
    )!;
    expect(t.storeUnreadable, isTrue);
  });

  test('notice kinds parse and an unknown kind is null', () {
    final closed = LeadNoticeMessage.fromJson({
      'projectId': 'p',
      'notice': {
        'kind': 'closed',
        'kept': [
          {
            'taskId': 't',
            'title': 'T',
            'branches': ['a', 'b'],
          },
        ],
      },
    })!;
    expect((closed.notice as LeadClosedNotice).kept.single.branches, [
      'a',
      'b',
    ]);
    expect(LeadNotice.fromJson({'kind': 'undoable'}), isNull);
    expect(LeadNotice.fromJson({'kind': 'x'}), isNull);
    expect(
      parseAbMessage({
        'type': 'lead:notice',
        'projectId': 'p',
        'notice': {'kind': 'x'},
      }),
      isNull,
    );
  });

  test('a frame without the newer blocks reads them as empty', () {
    final s = LeadStateModel.fromJson(_frame())!;
    expect(s.decisions, isEmpty);
    expect(s.leadAnswers, isEmpty);
    expect(s.todos.items, isEmpty);
    expect(s.todos.keepGoing, isFalse);
  });

  test('a held worker question and the plain-terms rewrite parse', () {
    final held = LeadNeedsYouModel.fromJson(
      leadNeedsYouJson(
        kind: 'worker_question',
        waitsOn: 'lead',
        leadSeenAt: 77,
        plain: leadPlainQuestionJson(),
      ),
    )!;
    expect(held.waitsOn, LeadWaitsOn.lead);
    expect(held.leadSeenAt, 77);
    final plain = held.plain!;
    expect(plain.options.length, 2);
    expect(plain.options.first.answer.optionIds, ['on']);
    expect(plain.options.last.answer.text, 'off by default');
    expect(plain.options.first.detail, 'Most people want it');
    expect(plain.recommended, 0);

    expect(
      LeadNeedsYouModel.fromJson(leadNeedsYouJson())!.waitsOn,
      LeadWaitsOn.user,
    );
    expect(
      LeadNeedsYouModel.fromJson(leadNeedsYouJson(waitsOn: 'later'))!.waitsOn,
      LeadWaitsOn.user,
    );
    // A rewrite with fewer than two options is not a card.
    final thin = leadPlainQuestionJson()
      ..['options'] = [
        {
          'label': 'Only',
          'answer': {'text': 'x'},
        },
      ];
    expect(LeadPlainQuestionModel.fromJson(thin), isNull);
    // One unreadable option would move the recommendation onto another choice.
    final damaged = leadPlainQuestionJson()
      ..['options'] = [
        ...(leadPlainQuestionJson()['options']! as List),
        {'label': 'No answer'},
      ];
    expect(LeadPlainQuestionModel.fromJson(damaged), isNull);
    expect(
      LeadPlainQuestionModel.fromJson(
        leadPlainQuestionJson()..['recommended'] = 2,
      ),
      isNull,
    );
  });

  test('an answered row carries who answered, why and the hand-over reason', () {
    final n = LeadNeedsYouModel.fromJson(
      leadNeedsYouJson(
        kind: 'worker_question',
        answeredBy: 'lead',
        leadAnswer: {
          'summary': 'Chose off',
          'reason': 'You said opt-in',
          'basis': {'kind': 'goal', 'goalTitle': 'Toggle in settings'},
        },
        handedReason: 'lead_passed',
      ),
    )!;
    expect(n.answeredBy, LeadAnsweredBy.lead);
    expect(n.leadAnswer!.summary, 'Chose off');
    expect(n.leadAnswer!.basis.kind, LeadAnswerBasisKind.goal);
    expect(n.leadAnswer!.basis.goalTitle, 'Toggle in settings');
    expect(n.handedReason, LeadHandedReason.leadPassed);

    final unknown = LeadNeedsYouModel.fromJson(
      leadNeedsYouJson(answeredBy: 'robot', handedReason: 'because'),
    )!;
    expect(unknown.answeredBy, LeadAnsweredBy.unknown);
    expect(unknown.handedReason, LeadHandedReason.unknown);
    expect(LeadNeedsYouModel.fromJson(leadNeedsYouJson())!.answeredBy, isNull);
  });

  test('the Orchestrator asking the owner parses, with the plan item it is about', () {
    final n = LeadNeedsYouModel.fromJson(
      leadNeedsYouJson(
        kind: 'lead_question',
        taskId: null,
        ask: leadAskJson(itemIndex: 1, answerMessageIds: ['m5']),
      ),
    )!;
    expect(n.kind, LeadNeedsYouKind.leadQuestion);
    final ask = n.ask!;
    expect(ask.itemIndex, 1);
    expect(ask.answerMessageIds, ['m5']);
    expect(ask.questions.single.options.first.recommended, isTrue);
    expect(ask.questions.single.options.last.recommended, isFalse);
    expect(
      LeadNeedsYouModel.fromJson(
        leadNeedsYouJson(kind: 'lead_unavailable', taskId: null),
      )!.kind,
      LeadNeedsYouKind.leadUnavailable,
    );
    expect(LeadLeadQuestionModel.fromJson({'questions': <Object>[]}), isNull);
  });

  test('a user message carries its triage, extra tasks and answer target', () {
    final m = LeadUserMessageModel.fromJson(
      leadUserMessageJson(
        'm1',
        via: 'lead_answer',
        triage: leadTriageJson(
          outcome: 'follow_up',
          taskIds: ['t1'],
          assumed: 'a follow-up to the toggle',
          notThisAt: 9,
        ),
        alsoTaskIds: ['t2'],
        answerTo: {'needsYouId': 'ny1', 'question': 'On by default?'},
      ),
    )!;
    expect(m.viaKind, LeadMessageVia.leadAnswer);
    expect(m.triage!.outcome, LeadTriageOutcome.followUp);
    expect(m.triage!.assumed, 'a follow-up to the toggle');
    expect(m.triage!.notThisAt, 9);
    expect(m.triage!.forwardedAt, isNull);
    expect(m.alsoTaskIds, ['t2']);
    expect(m.answerTo!.question, 'On by default?');
    final plain = LeadUserMessageModel.fromJson(leadUserMessageJson('m3'))!;
    expect(plain.triage, isNull);
    expect(plain.alsoTaskIds, isEmpty);
    expect(plain.answerTo, isNull);
    final odd = LeadUserMessageModel.fromJson(
      leadUserMessageJson('m4', triage: leadTriageJson(outcome: 'shrug')),
    )!;
    expect(odd.triage!.outcome, LeadTriageOutcome.unknown);
  });

  test('decisions parse and group by scope, task and state', () {
    final s = leadStateFixture(
      tasks: [leadTaskJson('t1')],
      decisions: [
        leadDecisionJson('d1'),
        leadDecisionJson('d2', state: 'undone', endedAt: 5, endedBy: 'user'),
        leadDecisionJson('d3', taskId: 't2'),
        leadDecisionJson('d4', scope: 'project', taskId: null),
        leadDecisionJson('d5', scope: 'project', taskId: null, state: 'replaced'),
        leadDecisionJson('d6', taskId: null),
      ],
    );
    expect([for (final d in s.liveFor('t1')) d.id], ['d1']);
    expect([for (final d in s.endedFor('t1')) d.id], ['d2']);
    expect([for (final d in s.projectLive) d.id], ['d4']);
    expect([for (final d in s.projectEnded) d.id], ['d5']);
    expect([for (final d in s.unused) d.id], ['d6']);
    expect(s.decisionById('d2')!.endedBy, 'user');
    expect(s.decisionById('nope'), isNull);
    expect(s.liveFor('t9'), isEmpty);
  });

  test('a malformed decision is dropped and the rest are kept', () {
    final bad = leadDecisionJson('x')..remove('text');
    final noAt = leadDecisionJson('y')..remove('at');
    final odd = leadDecisionJson('z', state: 'archived', scope: 'galaxy');
    final s = LeadStateModel.fromJson(
      _frame(extra: {
        'decisions': [bad, noAt, leadDecisionJson('ok'), odd, 'junk', 3],
      }),
    )!;
    expect([for (final d in s.decisions) d.id], ['ok', 'z']);
    expect(s.decisions.last.state, LeadDecisionState.unknown);
    expect(s.decisions.last.scope, LeadDecisionScope.unknown);
    expect(s.liveFor('t1').map((d) => d.id), ['ok']);
  });

  test('the Orchestrator answers of a frame parse and a row without an id is dropped', () {
    final noId = leadAnswerJson()..remove('id');
    final s = LeadStateModel.fromJson(
      _frame(extra: {
        'leadAnswers': [leadAnswerJson(), noId],
      }),
    )!;
    expect(s.leadAnswers.single.id, 'la1');
    expect(s.leadAnswers.single.basis.kind, LeadAnswerBasisKind.userWords);
    expect(s.leadAnswers.single.agentQuestion, contains('toggle'));
  });

  test('a draft and a to-do carry the fingerprint the owner saw', () {
    expect(
      LeadTaskModel.fromJson(leadDraftJson(digest: 'dg'))!.digest,
      'dg',
    );
    expect(LeadTaskModel.fromJson(leadDraftJson())!.digest, isNull);
    final item = LeadTodoItemModel.fromJson(
      leadTodoItemJson('b1', digest: 'dg2'),
    )!;
    expect(item.digest, 'dg2');
    expect(
      LeadTodoItemModel.fromJson(leadTodoItemJson('b2'))!.digest,
      isNull,
    );
  });

  test('the to-do list block parses compact items, plan headers and change sets', () {
    final s = leadStateFixture(
      tasks: [leadTaskJson('t1')],
      todos: leadTodosJson(
        keepGoing: true,
        keepGoingWaits: true,
        nextReadyId: 'b2',
        items: [
          leadTodoItemJson('b2', position: 2, afterTaskIds: ['b1']),
          leadTodoItemJson('b1', position: 1, waitsOn: 'Dark mode'),
          leadTodoItemJson('s1', suggested: true, source: 'lead', why: 'found it'),
          leadTodoItemJson('b3', position: 3, needsOkReason: 'moves the scope'),
        ],
        plans: [
          leadPlanHeaderJson('p1', at: 5),
          leadPlanHeaderJson('p2', status: 'confirmed', at: 9),
          leadPlanHeaderJson('p3', at: 8),
        ],
        leftOut: [
          {'id': 'l1', 'text': 'Docs', 'why': 'not asked', 'at': 1},
        ],
        changeSets: [
          leadChangeSetJson(
            'c1',
            finishedTaskId: 't1',
            nextUpTaskId: 'b1',
            nextUp: 'offered',
            changes: [
              {'kind': 'moved', 'title': 'Item b1', 'actor': 'lead', 'taskId': 'b1'},
              {'kind': 'from_the_future', 'title': 'x', 'actor': 'lead', 'taskId': 'b9'},
            ],
          ),
        ],
        dropped: [
          {'id': 'x1', 'title': 'Old', 'at': 3, 'by': 'user', 'reason': 'no'},
        ],
      ),
    );
    final b = s.todos;
    expect(b.keepGoing, isTrue);
    expect(b.keepGoingWaits, isTrue);
    expect(b.nextReadyId, 'b2');
    expect([for (final i in b.upNext) i.id], ['b1', 'b2', 'b3']);
    expect([for (final i in b.suggestions) i.id], ['s1']);
    expect(b.suggestions.single.source, LeadTodosSource.lead);
    expect(b.upNext.first.waitsOn, 'Dark mode');
    expect(b.upNext[1].afterTaskIds, ['b1']);
    expect(b.upNext.last.needsOkReason, 'moves the scope');
    expect(b.plans.length, 3);
    expect(b.plans.first.itemTitles, ['First item', 'Second item']);
    expect(b.plans.first.itemCount, 2);
    expect(b.leftOut.single.text, 'Docs');
    expect(b.dropped.single.by, 'user');
    expect(b.droppedCount, 1);
    final set = b.changeSets.single;
    expect(set.nextUp, LeadNextUp.offered);
    expect(set.changes.single.kind, LeadChangeKind.moved);
  });

  test('an unknown to-do source or change kind is dropped without throwing', () {
    final s = LeadStateModel.fromJson(
      _frame(extra: {
        'todos': leadTodosJson(
          items: [
            leadTodoItemJson('a', source: 'robot'),
            leadTodoItemJson('b'),
          ],
        ),
      }),
    )!;
    expect([for (final i in s.todos.items) i.id], ['b']);

    final meta = LeadTodosMetaModel.fromJson({
      'source': 'agent',
      'handPlaced': false,
      'changes': [
        {'id': 'c1', 'at': 1, 'actor': 'lead', 'kind': 'moved', 'detail': 'up'},
        {'id': 'c2', 'at': 2, 'actor': 'lead', 'kind': 'teleported', 'detail': 'x'},
        {'id': 'c3', 'at': 3, 'kind': 'moved', 'detail': 'no actor'},
      ],
    })!;
    expect([for (final c in meta.changes) c.id], ['c1']);
    expect(LeadTodosMetaModel.fromJson({'source': 'robot', 'changes': []}), isNull);
  });

  test('a pull_request goal reads its proof kind', () {
    final t = LeadTaskModel.fromJson(
      leadTaskJson(
        't1',
        goals: [leadGoalJson('g1', proofKind: 'pull_request')],
      ),
    )!;
    expect(t.goals.single.proofKind, LeadProofKind.pullRequest);
  });

  test('the to-do list meta of a draft reads where it came from and what it waits on', () {
    final t = LeadTaskModel.fromJson({
      ...leadDraftJson(),
      'afterTaskIds': ['t2', 't3'],
      'wake': leadWakeJson(dueAt: 99, note: 'look again'),
      'todos': {
        'source': 'agent',
        'foundInTaskId': 't2',
        'why': 'spotted while working',
        'whyQuoted': true,
        'whyMessageId': 'm4',
        'confirmed': {'at': 3, 'by': 'card', 'okMessageId': 'm7'},
        'suggested': {'at': 2},
        'needsOk': {'at': 4, 'reason': 'bigger now', 'changeId': 'c1'},
        'handPlaced': true,
        'orderNote': 'after dark mode',
        'dropped': {'at': 5, 'by': 'user', 'reason': 'later'},
        'startedBy': {'kind': 'keep_going', 'at': 6},
      },
      'base': {'branch': 'development', 'by': 'lead', 'at': 1},
      'newBranch': {'name': 'feat/a', 'at': 1},
      'pr': {'url': 'https://example.com/pr/1', 'at': 7, 'goalId': 'g1'},
    })!;
    expect(t.afterTaskIds, ['t2', 't3']);
    expect(t.wake!.dueAt, 99);
    expect(t.wake!.note, 'look again');
    expect(t.newBranch, 'feat/a');
    expect(t.pr!.url, 'https://example.com/pr/1');
    expect(t.pr!.at, 7);
    final meta = t.draft!.todos!;
    expect(meta.source, LeadTodosSource.agent);
    expect(meta.foundInTaskId, 't2');
    expect(meta.whyQuoted, isTrue);
    expect(meta.confirmed!.by, 'card');
    expect(meta.suggestedAt, 2);
    expect(meta.needsOk!.reason, 'bigger now');
    expect(meta.handPlaced, isTrue);
    expect(meta.dropped!.reason, 'later');
    expect(meta.startedBy!.kind, 'keep_going');
    expect(meta.changes, isEmpty);
    expect(t.draft!.base!.branch, 'development');
  });

  test('a started task reads its dependencies, held question, branch and pull request', () {
    final t = LeadTaskModel.fromJson(
      leadTaskJson(
        't4',
        state: 'queued',
        afterTaskIds: ['t2', 't3'],
        questionWithLead: {'id': 'ny1', 'since': 12},
        newBranch: 'feat/n',
        pr: {'url': 'https://example.com/pr/2', 'at': 9},
        wake: leadWakeJson(dueAt: 5, note: 'n'),
      ),
    )!;
    expect(t.afterTaskIds, ['t2', 't3']);
    expect(t.questionWithLead!.id, 'ny1');
    expect(t.questionWithLead!.since, 12);
    expect(t.questionWithLead!.workerId, isNull);
    final held = LeadTaskModel.fromJson(
      leadTaskJson(
        't7',
        questionWithLead: {
          'id': 'ny1',
          'since': 12,
          'workerId': 'w2',
          'goalId': 'g4',
        },
      ),
    )!;
    expect(held.questionWithLead!.workerId, 'w2');
    expect(held.questionWithLead!.goalId, 'g4');
    expect(t.newBranch, 'feat/n');
    expect(t.pr!.url, 'https://example.com/pr/2');
    expect(t.pr!.at, 9);
    expect(t.wake!.dueAt, 5);
    final bare = LeadTaskModel.fromJson(leadTaskJson('t5'))!;
    expect(bare.afterTaskIds, isEmpty);
    expect(bare.questionWithLead, isNull);
    expect(bare.newBranch, isNull);
    expect(bare.pr, isNull);
    expect(bare.wake, isNull);
    expect(
      LeadTaskModel.fromJson(
        leadTaskJson('t6')..['questionWithLead'] = {'id': 'x'},
      )!.questionWithLead,
      isNull,
    );
  });

  test('goals carry what replaced them and how the ask was read', () {
    final g = LeadGoalModel.fromJson({
      ...leadGoalJson('g1', state: 'dropped'),
      'replacedBy': 'g2',
      'replaces': 'g0',
      'assumed': 'meant the toggle',
    })!;
    expect(g.replacedBy, 'g2');
    expect(g.replaces, 'g0');
    expect(g.assumed, 'meant the toggle');
  });

  test('a goal carries why the lead changed it, when it did', () {
    final g = LeadGoalModel.fromJson({
      ...leadGoalJson('g1'),
      'changedBecause': 'the log shows a second cause',
    })!;
    expect(g.changedBecause, 'the log shows a second cause');
    expect(
      LeadGoalModel.fromJson(leadGoalJson('g1'))!.changedBecause,
      isNull,
    );
    expect(
      LeadGoalModel.fromJson({
        ...leadGoalJson('g1'),
        'changedBecause': 7,
      })!.changedBecause,
      isNull,
    );
  });

  test('a stop reads the same on a task, plan and proposed goal', () {
    final cases = <Object?, LeadStopKind?>{
      null: null,
      'check': null,
      const {'kind': 'check'}: LeadStopKind.check,
      const {'kind': 'user'}: LeadStopKind.user,
      const {'kind': 'user', 'setAt': 1}: LeadStopKind.user,
      const {'kind': 'user', 'passed': true}: null,
      const {'kind': 'check', 'setAt': 1, 'passedAt': 2}: null,
      const {'kind': 'later'}: null,
      const {'kind': 7}: null,
    };
    for (final MapEntry(key: stop, value: want) in cases.entries) {
      Map<String, dynamic> goal(Map<String, Object?> json) => {
        ...json,
        'stop': ?stop,
      };
      const proof = {'kind': 'report'};
      expect(
        LeadGoalModel.fromJson(goal(leadGoalJson('g1')))!.stop,
        want,
        reason: '$stop',
      );
      expect(
        LeadPlanGoal.fromJson(
          goal({'title': 'a', 'quote': 'b', 'proof': proof}),
        )!.stop,
        want,
        reason: '$stop',
      );
      expect(
        LeadTodosPendingGoal.fromJson(
          goal({'title': 'a', 'text': 'b', 'proof': proof}),
        )!.stop,
        want,
        reason: '$stop',
      );
    }
  });

  test('a plan parses its items, goals, branches and left-out notes', () {
    final p = LeadPlanModel.fromJson(leadPlanJson())!;
    expect(p.status, LeadPlanStatus.waiting);
    expect(p.source!.isFile, isFalse);
    expect(p.source!.userMessageIds, ['m-t1']);
    expect(p.intro, 'Two steps, in this order.');
    expect(p.items.length, 2);
    final first = p.items.first;
    expect(first.goals.single.proofKind, LeadProofKind.report);
    expect(first.goals.single.expects, 'the tests pass');
    expect(first.landsOn!.branch, 'development');
    expect(first.landsOn!.isNewBranch, isFalse);
    expect(first.decisionIds, ['d1']);
    final second = p.items.last;
    expect(second.after, [1]);
    expect(second.orderNote, 'after the first');
    expect(second.landsOn!.isNewBranch, isTrue);
    expect(second.landsOn!.from, 'development');
    expect(second.decisionIds, isEmpty);
    expect(p.leftOut.single.why, 'not asked for');
    expect(LeadPlanModel.fromJson({...leadPlanJson(), 'items': <Object>[]}), isNull);
    final file = LeadPlanModel.fromJson({
      ...leadPlanJson(),
      'source': {'kind': 'file', 'path': 'docs/plan.md'},
    })!;
    expect(file.source!.isFile, isTrue);
    expect(file.source!.path, 'docs/plan.md');
  });

  test('the story fixture parses with the new blocks in place', () {
    final s = leadStateFixture();
    expect(s.tasks.length, 5);
    expect(s.tasks.firstWhere((t) => t.id == 't4').afterTaskIds, ['t2']);
    expect(s.tasks.firstWhere((t) => t.id == 't2').now!.by, 'worker');
  });

  test('the new needs-you kinds parse', () {
    Map<String, dynamic> item(String kind) => {
      'id': 'n-$kind',
      'taskId': null,
      'kind': kind,
      'since': 1,
      'detail': {'a': 'x', 'b': 2, 'c': true, 'd': <String>[]},
    };
    final s = LeadStateModel.fromJson(
      _frame(
        extra: {
          'needsYou': [
            item('cleanup_held'),
            item('lead_stopped'),
            item('final_check_blocked'),
            item('some_future_kind'),
          ],
        },
      ),
    )!;
    expect(s.needsYou[0].kind, LeadNeedsYouKind.cleanupHeld);
    expect(s.needsYou[1].kind, LeadNeedsYouKind.leadStopped);
    expect(s.needsYou[2].kind, LeadNeedsYouKind.unknown);
    expect(s.needsYou[3].kind, LeadNeedsYouKind.unknown);
    expect(s.needsYou[0].taskId, isNull);
    expect(s.needsYou[0].detail, {'a': 'x', 'b': 2, 'c': true});
  });

  test('a to-do list proposal tells unchanged from cleared', () {
    final unchanged = LeadTodosPending.fromJson({'title': 'New title'})!;
    expect(unchanged.goals, isNull);
    final cleared = LeadTodosPending.fromJson({'goals': <Object>[]})!;
    expect(cleared.goals, isEmpty);
    expect(cleared.title, isNull);
  });

  test('workerMode parses ask, auto and full; absent or unknown is null', () {
    LeadRunModel? run(Object? mode) => LeadStateModel.fromJson(
      _frame(
        extra: {
          'lead': {
            'sessionId': 's-lead',
            'tool': 'claude',
            'status': 'running',
            'concurrency': 3,
            'workerMode': ?mode,
          },
        },
      ),
    )!.lead;
    expect(run('default')!.workerMode, LeadWorkerMode.standard);
    expect(run('ask')!.workerMode, isNull);
    expect(run('auto')!.workerMode, LeadWorkerMode.auto);
    expect(run('full')!.workerMode, LeadWorkerMode.full);
    expect(run(null)!.workerMode, isNull);
    expect(run('yolo')!.workerMode, isNull);
    expect(run('yolo')!.sessionId, 's-lead');
  });

  test('cleanupAfterDays: 1, 3 and 7 parse; null is never; absent is unknown; '
      'unknown is null', () {
    LeadRunModel? run(Map<String, Object?> extra) => LeadStateModel.fromJson(
      _frame(
        extra: {
          'lead': {
            'sessionId': 's-lead',
            'tool': 'claude',
            'status': 'running',
            'concurrency': 3,
            ...extra,
          },
        },
      ),
    )!.lead;
    expect(run({'cleanupAfterDays': 1})!.cleanupAfter, LeadCleanupAfter.oneDay);
    expect(run({'cleanupAfterDays': 3})!.cleanupAfter, LeadCleanupAfter.threeDays);
    expect(run({'cleanupAfterDays': 7})!.cleanupAfter, LeadCleanupAfter.sevenDays);
    expect(run({'cleanupAfterDays': null})!.cleanupAfter, LeadCleanupAfter.never);
    expect(run({})!.cleanupAfter, isNull);
    expect(run({'cleanupAfterDays': 14})!.cleanupAfter, isNull);
    expect(run({'cleanupAfterDays': '7'})!.cleanupAfter, isNull);
    expect(run({'cleanupAfterDays': 14})!.sessionId, 's-lead');
  });

  test('markDoneAfterDays wins over the older key and offers 5, not 7', () {
    LeadRunModel run(Map<String, Object?> extra) =>
        leadStateFixture(lead: {...leadRunJson(), ...extra}).lead!;
    final now = run({'markDoneAfterDays': 5, 'cleanupAfterDays': 7});
    expect(now.cleanupAfter, LeadCleanupAfter.fiveDays);
    expect([for (final o in now.cleanupOptions) o.days], [1, 3, 5, null]);
    expect(
      run({'markDoneAfterDays': null, 'cleanupAfterDays': 7}).cleanupAfter,
      LeadCleanupAfter.never,
    );
    final old = run({'cleanupAfterDays': 7});
    expect(old.cleanupAfter, LeadCleanupAfter.sevenDays);
    expect([for (final o in old.cleanupOptions) o.days], [1, 3, 7, null]);
  });

  test('doneCount is null for a bridge that keeps no record', () {
    expect(leadStateFixture().doneCount, isNull);
    expect(leadStateFixture(doneCount: 0).doneCount, 0);
  });

  test('a done record reads every field; a broken one drops alone', () {
    final page = LeadDonePage.fromJson({
      'total': 9,
      'rows': [
        leadDoneRecordJson(
          'a',
          summary: 'Fixed it',
          closedBy: 'timer',
          mergedInto: ['main'],
          pr: 'https://x/1',
        ),
        {'id': 'broken'},
        {...leadDoneRecordJson('odd'), 'state': 'working'},
        leadDoneRecordJson(
          'c',
          state: 'cancelled',
          closedBy: null,
          noBranch: true,
        ),
      ],
    })!;
    expect(page.total, 9);
    expect([for (final r in page.rows) r.id], ['a', 'c']);
    final a = page.rows.first;
    expect(a.closedBy, LeadClosedBy.timer);
    expect((a.n, a.m, a.summary, a.pr), (3, 3, 'Fixed it', 'https://x/1'));
    expect(a.branches, ['fix/login-timeout']);
    expect(a.mergedInto, ['main']);
    expect((a.cancelled, a.noBranch), (false, false));
    final c = page.rows.last;
    expect((c.cancelled, c.noBranch, c.closedBy), (true, true, null));
    expect(LeadDonePage.fromJson({'rows': 1, 'total': 1}), isNull);
  });

  test('a folder task that finished with an answer is answered', () {
    LeadTaskModel task({
      String state = 'done',
      Object? answeredAt = 5,
    }) => LeadTaskModel.fromJson({
      ...leadTaskJson('a', state: state, noBranch: true),
      'answeredAt': ?answeredAt,
    })!;
    expect(task().answeredAt, 5);
    expect(task().isAnswered, isTrue);
    // A follow-up reopened it; the earlier answer is still there to read.
    expect(task(state: 'working').isAnswered, isFalse);
    expect(task(state: 'working').hasAnswer, isTrue);
    expect(task(answeredAt: null).isAnswered, isFalse);
    expect(task(answeredAt: 'soon').isAnswered, isFalse);

    // A task with a branch keeps a report and is still reviewed.
    final branch = LeadTaskModel.fromJson(
      leadTaskJson('b', state: 'done', answeredAt: 5),
    )!;
    expect((branch.hasReport, branch.hasAnswer), (true, false));
    expect(branch.isAnswered, isFalse);
    // For a task with a branch the bridge sends only the newer field.
    final sent = LeadTaskModel.fromJson({
      ...leadTaskJson('b', state: 'done'),
      'reportAt': 6,
    })!;
    expect((sent.answeredAt, sent.isAnswered), (6, false));
  });

  test('a finished task says where its work is', () {
    LeadWorkPlace place({
      bool pr = false,
      bool merged = false,
      bool nothing = false,
      bool folder = false,
      bool answered = false,
    }) => LeadTaskModel.fromJson({
      ...leadTaskJson(
        'a',
        state: 'done',
        noBranch: folder,
        answeredAt: answered ? 5 : null,
        pr: pr ? {'url': 'https://example.com/pull/1'} : null,
        goals: [
          leadGoalJson('a-g1', state: 'done', proofKind: merged ? 'merge' : 'report'),
        ],
      ),
      if (nothing)
        'changes': {'files': 0, 'additions': 0, 'deletions': 0, 'at': 1},
    })!.workPlace;
    expect(place(pr: true, merged: true), LeadWorkPlace.pullRequest);
    expect(place(merged: true, nothing: true), LeadWorkPlace.merged);
    expect(place(nothing: true), LeadWorkPlace.nothingChanged);
    expect(place(answered: true, folder: true), LeadWorkPlace.answer);
    // Nothing was kept to read, so it waits for review like any other.
    expect(place(folder: true), LeadWorkPlace.projectFolder);
    expect(place(answered: true), LeadWorkPlace.branch);
  });

  test('the newest report is the one sent last, not the one cited last', () {
    String newest(List<int?> times) => LeadAnswers.fromJson({
      'answers': [
        for (final (i, at) in times.indexed)
          {'goals': <Object?>[], 'text': '$i', 'at': ?at},
      ],
    })!.newest.text;
    expect(newest([5, 3]), '0');
    expect(newest([3, 5]), '1');
    expect(newest([null, null]), '1');
    expect(newest([5, null]), '1');
  });

  test('the task detail reads answeredAt and reopenedAt', () {
    LeadTaskDetailModel detail(Map<String, Object?> patch) =>
        LeadTaskDetailModel.fromJson({...leadDetailJson(), ...patch})!;
    expect(detail({'answeredAt': 7}).answeredAt, 7);
    expect(detail(const {}).answeredAt, isNull);
    expect(detail({'reopenedAt': 8}).reopenedAt, 8);
    expect(detail(const {}).reopenedAt, isNull);
  });

  test('a done record says whether its answer is kept', () {
    LeadDoneRecord record(Object? answer) => LeadDoneRecord.fromJson({
      ...leadDoneRecordJson('a'),
      'answer': ?answer,
    })!;
    expect(record(true).answer, isTrue);
    expect(record(true).withCopiesKept(2).answer, isTrue);
    expect(record(null).answer, isFalse);
    expect(record('yes').answer, isFalse);
  });

  test('a finished task reads closesAt; absent is null', () {
    final done = LeadTaskModel.fromJson(
      _task(
        '1',
        state: 'done',
        extra: {'finishedAt': 1700, 'closesAt': 1700 + 86400000},
      ),
    )!;
    expect(done.closesAt, 1700 + 86400000);
    expect(LeadTaskModel.fromJson(_task('2'))!.closesAt, isNull);
  });

  test('a goal reads what the report must say and where a merge goes', () {
    final report = LeadGoalModel.fromJson(
      leadGoalJson('g1', expects: 'the tests pass'),
    )!;
    expect(report.expects, 'the tests pass');
    expect(report.into, isNull);
    final merge = LeadGoalModel.fromJson({
      ...leadFullGoal('g2'),
      'proof': {'kind': 'merge', 'into': 'development'},
    })!;
    expect(merge.isMerge, isTrue);
    expect(merge.into, 'development');
  });

  test('the new branch of a draft reads from its name', () {
    final t = LeadTaskModel.fromJson({
      ...leadDraftDetail('d'),
      'short': 'D',
      'newBranch': {'name': 'feat/d', 'at': 3},
    })!;
    expect(t.newBranch, 'feat/d');
    expect(t.draft!.newBranch, 'feat/d');
    expect(t.pr, isNull);
  });
}

Map<String, dynamic> _now(String text) => {'text': text, 'at': 1, 'by': 'worker'};
