import 'package:antgrid/models/ab_message.dart';
import 'package:antgrid/models/lead_messages.dart';
import 'package:antgrid/models/lead_state.dart';
import 'package:flutter_test/flutter_test.dart';

import '../lead/lead_fixtures.dart' show leadDraftDetail;

Map<String, dynamic> _goal(
  String id, {
  String proofKind = 'commands',
  String state = 'open',
}) => {
  'id': id,
  'title': 'Goal $id',
  'ref': 'g$id',
  'state': state,
  'proofKind': proofKind,
  'fresh': false,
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
  'proof': {
    'kind': 'commands',
    'commands': ['bun test'],
  },
  'state': 'open',
  'evidence': <Map<String, dynamic>>[],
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
  'allowedCommands': [
    {'command': 'bun test', 'sourceMessageId': 'm9', 'at': 901},
  ],
  'approvedCommands': <Map<String, dynamic>>[],
  'plan': {
    'steps': [
      {'goalId': '1', 'text': 'Do it', 'state': 'next'},
    ],
  },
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

  test('a draft base and a started task integration base give baseBranch', () {
    final withBase = LeadTaskModel.fromJson({
      ...leadDraftDetail('d'),
      'short': 'D',
      'base': {'branch': 'main', 'by': 'user', 'at': 5, 'quote': 'into main'},
    })!;
    expect(withBase.draft!.base!.by, 'user');
    expect(withBase.draft!.base!.quote, 'into main');
    expect(withBase.baseBranch, 'main');
    expect(withBase.draft!.baseBranch, 'main');

    final started = LeadTaskModel.fromJson(
      _task('1', extra: {
        'integration': {'state': 'merged', 'base': 'release'},
      }),
    )!;
    expect(started.baseBranch, 'release');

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
            'commandExact': true,
            'hard': false,
            'createdAt': 10,
            'state': 'open',
          },
        ],
        'workers': [
          {
            'sessionId': 'w1',
            'taskId': '1',
            'goalIds': ['1'],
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
    expect(state.approvals.single.offersApproveForTask, isTrue);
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
    expect(t.draft!.goals.first.proofCommands, ['bun test']);
    expect(t.draft!.allowedCommands.single.command, 'bun test');
    expect(t.draft!.plan.steps.single.state, 'next');
    expect(t.m, 2);
    expect(t.n, 0);
    expect(t.asked, 900);
    expect(t.firstWords, 'draft words');
    expect(t.goals.length, 3);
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

  test('the get_task detail parses evidence and safeguards', () {
    final sha = 'a' * 40;
    final detail = LeadTaskDetailModel.fromJson({
      ..._draft(),
      'state': 'working',
      'finalCheck': [
        {'evidenceId': 'e1'},
      ],
      'evidence': [
        {
          'id': 'e1',
          'taskId': 'd1',
          'kind': 'final_check',
          'sha': sha,
          'cleanTree': true,
          'command': 'bun test',
          'exitCode': 0,
          'shell': 'bash',
          'startedAt': 1,
          'finishedAt': 2,
        },
      ],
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
    expect(detail.finalCheckEvidence.single.exitCode, 0);
    expect(detail.finalCheckEvidence.single.outputTail, isNull);
    expect(detail.finalCheckEvidence.single.sha7, 'aaaaaaa');
    expect(detail.safeguards.length, 2);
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

  test('lead null means no lead', () {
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
    final integrated = LeadNotice.fromJson({
      'kind': 'integrated',
      'taskId': 't',
      'sha': 'abc',
    });
    expect(integrated, isA<LeadIntegratedNotice>());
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
            item('final_check_blocked'),
            item('some_future_kind'),
          ],
        },
      ),
    )!;
    expect(s.needsYou[0].kind, LeadNeedsYouKind.cleanupHeld);
    expect(s.needsYou[1].kind, LeadNeedsYouKind.finalCheckBlocked);
    expect(s.needsYou[2].kind, LeadNeedsYouKind.unknown);
    expect(s.needsYou[0].taskId, isNull);
    expect(s.needsYou[0].detail, {'a': 'x', 'b': 2, 'c': true});
  });
}

Map<String, dynamic> _now(String text) => {'text': text, 'at': 1, 'by': 'lead'};
