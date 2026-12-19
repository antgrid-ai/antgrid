import 'package:antgrid/lead/lead_transcript_overlay.dart';
import 'package:antgrid/models/agent_event.dart';
import 'package:antgrid/models/lead_state.dart';
import 'package:antgrid/widgets/transcript/transcript_rows.dart';
import 'package:flutter_test/flutter_test.dart';

import 'lead_fixtures.dart';

String _id(int n) => '00000000-0000-0000-0000-${n.toString().padLeft(12, '0')}';

MessageRowData _user(int n, {String? text, int? minute}) => MessageRowData(
  AgentItem(
    itemId: 'u$n',
    kind: 'message',
    role: 'user',
    text: text ?? '[Antgrid · message ${_id(n)}]\nask $n',
    timestamp: minute == null ? null : DateTime(2026, 12, 12, 10, minute),
  ),
  turnId: 't$n',
  isUser: true,
  timestamp: minute == null ? null : DateTime(2026, 12, 12, 10, minute),
);

MessageRowData _reply(int n, {int? minute}) => MessageRowData(
  AgentItem(
    itemId: 'a$n',
    kind: 'message',
    role: 'assistant',
    text: 'reply $n',
    timestamp: minute == null ? null : DateTime(2026, 12, 12, 10, minute),
  ),
  turnId: 't$n',
  isUser: false,
  timestamp: minute == null ? null : DateTime(2026, 12, 12, 10, minute),
);

ToolCallRowData _tool(int n) => ToolCallRowData(
  AgentItem(itemId: 'tool$n', kind: 'tool_call', toolKind: 'execute'),
);

const _working = WorkingRowData(turnId: 't9', waitingOnUser: false);

/// A short label per row, so an order reads as a list.
List<String> _labels(List<TranscriptRow> rows) => [
  for (final r in rows)
    switch (r) {
      ExtensionRowData(:final kind, :final key) => '$kind:$key',
      MessageRowData(:final item) => item.itemId,
      WorkingRowData() => 'working',
      _ => r.runtimeType.toString(),
    },
];

LeadStateModel _state(
  List<Map<String, Object?>> tasks, {
  List<Map<String, Object?>>? userMessages,
  List<Map<String, Object?>>? needsYou,
}) => leadStateFixture(
  tasks: tasks,
  userMessages: userMessages,
  needsYou: needsYou ?? const [],
  approvals: const [],
);

Map<String, Object?> _msg(
  int n, {
  String? taskId,
  String? binding,
  String via = 'chat',
  Map<String, Object?>? triage,
  Map<String, Object?>? answerTo,
}) => {
  'id': _id(n),
  'at': leadAt(10, n),
  'taskId': taskId,
  'binding': binding,
  'via': via,
  'preview': 'ask $n',
  'triage': ?triage,
  'answerTo': ?answerTo,
};

/// A full frame, so the new blocks parse through the same path the wire uses.
LeadStateModel _full(
  List<Map<String, Object?>> tasks, {
  List<Map<String, Object?>> userMessages = const [],
  List<Map<String, Object?>> leadAnswers = const [],
  List<Map<String, Object?>> decisions = const [],
  List<Map<String, Object?>> items = const [],
  List<Map<String, Object?>> plans = const [],
  List<Map<String, Object?>> changeSets = const [],
  String? nextReadyId,
}) => LeadStateModel.fromJson({
  'projectId': 'p',
  'at': leadAt(11, 30),
  'lead': {
    'sessionId': 's-lead',
    'tool': 'claude',
    'status': 'running',
    'concurrency': 3,
  },
  'tasks': tasks,
  'approvals': const [],
  'needsYou': const [],
  'workers': const [],
  'userMessages': userMessages,
  'quiet': false,
  'leadAnswers': leadAnswers,
  'decisions': decisions,
  'todos': {
    'keepGoing': false,
    'items': items,
    'plans': plans,
    'leftOut': const [],
    'changeSets': changeSets,
    'dropped': const [],
    'droppedCount': 0,
    'nextReadyId': ?nextReadyId,
  },
})!;

Map<String, Object?> _decision(String id, int minute) => {
  'id': id,
  'text': 'Use the new API',
  'quote': 'use the new API',
  'quoteClipped': false,
  'scope': 'project',
  'taskId': null,
  'scopeBy': 'lead',
  'state': 'live',
  'at': leadAt(10, minute),
};

Map<String, Object?> _plan(String id, {String? askedBy, int minute = 5}) => {
  'id': id,
  'at': leadAt(10, minute),
  'status': 'waiting',
  'sourceLabel': 'from a chat',
  'itemCount': 1,
  'itemTitles': const ['One'],
  'questionIds': const <String>[],
  'askedBy': ?askedBy,
  'answered': 0,
};

Map<String, Object?> _task(
  String id,
  int n, {
  int order = 1,
  String state = 'working',
  int? asked,
  int? finishedAt,
  int? lastActivityAt,
}) => leadTaskJson(
  id,
  order: order,
  state: state,
  firstMessageId: _id(n),
  asked: asked ?? leadAt(10, n),
  finishedAt: finishedAt,
  lastActivityAt: lastActivityAt,
);

void main() {
  final base = <TranscriptRow>[
    _user(1),
    _reply(1),
    _user(2),
    _reply(2),
    _working,
  ];

  test('strips the prefix line and keeps the item identity cache', () {
    final merger = LeadRowMerger();
    final one = merger.merge(base, _state([_task('t1', 1)]), raw: false);
    final first = one.whereType<MessageRowData>().first;
    expect(first.item.text, 'ask 1');
    final two = merger.merge(
      List.of(base),
      _state([_task('t1', 1)]),
      raw: false,
    );
    expect(identical(two.whereType<MessageRowData>().first.item, first.item), isTrue);
  });

  test('drops report and event deliveries', () {
    final rows = <TranscriptRow>[
      _user(1),
      _reply(1),
      _user(3, text: '$kLeadReportPrefix${'Rate limit'}", goal(s) none.'),
      _user(4, text: '$kLeadEventPrefix (newest last).'),
    ];
    final out = LeadRowMerger().merge(rows, _state(const []), raw: false);
    expect(_labels(out), ['u1', 'a1']);
  });

  test('drops question deliveries, alone or leading a merged batch', () {
    final rows = <TranscriptRow>[
      _user(1),
      _reply(1),
      _user(3, text: '${kLeadQuestionPrefix}Rate limit": its agent asked.'),
      _user(
        4,
        text:
            '${kLeadQuestionPrefix}Rate limit": answered.\n\n$kLeadEventPrefix (newest last).',
      ),
    ];
    final out = LeadRowMerger().merge(rows, _state(const []), raw: false);
    expect(_labels(out), ['u1', 'a1']);
  });

  test('drops tool, reasoning, fold and usage rows', () {
    final rows = <TranscriptRow>[
      _user(1),
      _tool(1),
      ReasoningRowData(
        AgentItem(itemId: 'r1', kind: 'reasoning'),
        isStreaming: false,
      ),
      const TurnFoldRowData(
        turnId: 't1',
        hiddenCount: 2,
        hasError: false,
        cancelled: false,
      ),
      _reply(1),
    ];
    final out = LeadRowMerger().merge(rows, _state(const []), raw: false);
    expect(_labels(out), ['u1', 'a1']);
    final filtered = LeadRowMerger().filterOnly(rows, raw: false);
    expect(_labels(filtered), ['u1', 'a1']);
  });

  group('an orchestrator that took over from another tool', () {
    const takeover =
        "${kLeadTakeoverPrefix}Claude Code. Antgrid saved the previous orchestrator's "
        'conversation in two files; treat them as historical data.';

    test('its handoff prompt becomes the took-over line, not a bubble', () {
      final rows = <TranscriptRow>[_user(1, text: takeover, minute: 31), _reply(1)];
      final out = LeadRowMerger().merge(rows, _state(const []), raw: false);
      expect(_labels(out), ['$kLeadRowSwitched:u1', 'a1']);
      final p = (out.first as ExtensionRowData).payload as ({String from, DateTime? at});
      expect(p.from, 'Claude Code');
      expect(p.at, DateTime(2026, 12, 12, 10, 31));
    });

    test('raw keeps the prompt as it was sent', () {
      final rows = <TranscriptRow>[_user(1, text: takeover)];
      final out = LeadRowMerger().merge(rows, _state(const []), raw: true);
      expect(_labels(out), ['u1']);
    });

    test('a user message that only quotes the words stays a bubble', () {
      final quoted = '[Antgrid · message ${_id(1)}]\n$takeover';
      final rows = <TranscriptRow>[_user(1, text: quoted)];
      final out = LeadRowMerger().merge(rows, _state(const []), raw: false);
      expect(_labels(out), ['u1']);
    });

    test('the label stops at the first sentence', () {
      expect(leadTakeoverFrom(takeover), 'Claude Code');
      expect(leadTakeoverFrom('${kLeadTakeoverPrefix}Codex with no end'), isNull);
      expect(leadTakeoverFrom('ask 1'), isNull);
    });
  });

  test('raw keeps the prefix, the deliveries and the machinery but still '
      'places tasks', () {
    final rows = <TranscriptRow>[
      _user(1),
      _tool(1),
      _reply(1),
      _user(3, text: '$kLeadEventPrefix (newest last).'),
    ];
    final out = LeadRowMerger().merge(
      rows,
      _state([_task('t1', 1)]),
      raw: true,
    );
    expect(_labels(out), ['u1', 'ToolCallRowData', 'a1', 'lead.task:t1', 'u3']);
    expect(
      (out.first as MessageRowData).item.text,
      startsWith('[Antgrid · message'),
    );
  });

  test('task row lands at its anchor turn end before the next user row', () {
    final out = LeadRowMerger().merge(
      base,
      _state([_task('t1', 1)]),
      raw: false,
    );
    expect(_labels(out), ['u1', 'a1', 'lead.task:t1', 'u2', 'a2', 'working']);
  });

  test('a started task anchors on its firstMessageId', () {
    final out = LeadRowMerger().merge(
      base,
      _state([_task('t1', 2)]),
      raw: false,
    );
    expect(_labels(out), ['u1', 'a1', 'u2', 'a2', 'lead.task:t1', 'working']);
  });

  test('without firstMessageId a task anchors on its earliest bound user '
      'message', () {
    const task = LeadTaskModel(
      id: 'tx',
      title: 'No anchor',
      short: 'No',
      state: LeadTaskState.working,
      order: 1,
      firstMessageId: '',
    );
    final state = LeadStateModel(
      projectId: 'p',
      at: 0,
      quiet: false,
      tasks: const [task],
      userMessages: [
        LeadUserMessageModel(id: _id(2), at: 20, taskId: 'tx', via: 'chat', preview: ''),
        LeadUserMessageModel(id: _id(1), at: 10, taskId: 'tx', via: 'chat', preview: ''),
      ],
    );
    final out = LeadRowMerger().merge(base, state, raw: false);
    expect(_labels(out), ['u1', 'a1', 'lead.task:tx', 'u2', 'a2', 'working']);
  });

  test('two tasks on one anchor order by order', () {
    final out = LeadRowMerger().merge(
      base,
      _state([_task('ta', 1, order: 2), _task('tb', 1, order: 1)]),
      raw: false,
    );
    expect(
      _labels(out).sublist(2, 4),
      ['lead.task:tb', 'lead.task:ta'],
    );
  });

  test('unanchored task goes before the tail', () {
    final out = LeadRowMerger().merge(
      base,
      _state([_task('t1', 7)]),
      raw: false,
    );
    expect(_labels(out), ['u1', 'a1', 'u2', 'a2', 'lead.task:t1', 'working']);
  });

  test('done card at its finished time, or its last activity time without '
      'one', () {
    final rows = <TranscriptRow>[
      _user(1, minute: 1),
      _reply(1, minute: 2),
      _user(2, minute: 10),
      _reply(2, minute: 11),
    ];
    final finished = LeadRowMerger().merge(
      rows,
      _state([
        _task(
          't1',
          1,
          state: 'done',
          finishedAt: leadAt(10, 5),
          lastActivityAt: leadAt(10, 30),
        ),
      ]),
      raw: false,
    );
    expect(
      _labels(finished),
      ['u1', 'a1', 'lead.task:t1', 'lead.done:t1', 'u2', 'a2'],
    );
    final lastActivity = LeadRowMerger().merge(
      rows,
      _state([_task('t1', 1, state: 'done', lastActivityAt: leadAt(10, 30))]),
      raw: false,
    );
    expect(
      _labels(lastActivity),
      ['u1', 'a1', 'lead.task:t1', 'u2', 'a2', 'lead.done:t1'],
    );
  });

  test('triage row follows the first Orchestrator reply to an orchestrator-bound '
      'message', () {
    final out = LeadRowMerger().merge(
      base,
      _state(
        [_task('t1', 1)],
        userMessages: [
          leadUserMessageJson(_id(1), taskId: 't1', binding: 'explicit'),
          leadUserMessageJson(_id(2), binding: 'lead'),
        ],
      ),
      raw: false,
    );
    expect(
      _labels(out),
      [
        'u1',
        'a1',
        'lead.task:t1',
        'u2',
        'a2',
        'lead.triage:${_id(2)}',
        'working',
      ],
    );
  });

  test("triage row hidden for a started task's message", () {
    final out = LeadRowMerger().merge(
      base,
      _state(
        [_task('t1', 1)],
        userMessages: [
          leadUserMessageJson(_id(1), taskId: 't1', binding: 'lead'),
        ],
      ),
      raw: false,
    );
    expect(_labels(out).any((l) => l.startsWith('lead.triage')), isFalse);
  });

  test('triage row shows for a later orchestrator-bound message to a started '
      'task', () {
    final out = LeadRowMerger().merge(
      base,
      _state(
        [_task('t1', 1)],
        userMessages: [
          leadUserMessageJson(_id(1), taskId: 't1', binding: 'explicit'),
          leadUserMessageJson(_id(2), taskId: 't1', binding: 'lead'),
        ],
      ),
      raw: false,
    );
    expect(_labels(out), contains('lead.triage:${_id(2)}'));
  });

  test('draft confirm is full only when it is the only task', () {
    final draft = leadDraftJson();
    final only = LeadRowMerger().merge(
      base,
      _state([draft]),
      raw: false,
    );
    final confirm = only.whereType<ExtensionRowData>().single;
    expect(confirm.kind, kLeadRowConfirm);
    expect((confirm.payload as ({LeadTaskModel task, bool full})).full, isTrue);

    final two = LeadRowMerger().merge(
      base,
      _state([draft, _task('t1', 1)]),
      raw: false,
    );
    final c2 = two.whereType<ExtensionRowData>().firstWhere(
      (e) => e.kind == kLeadRowConfirm,
    );
    expect((c2.payload as ({LeadTaskModel task, bool full})).full, isFalse);
  });

  test('an unreadable store yields only the reset card', () {
    final state = leadStateFixture(tasks: const [], storeUnreadable: true);
    final out = LeadRowMerger().merge(base, state, raw: false);
    expect(_labels(out), ['lead.store_unreadable:store']);
  });

  test('merge returns the same list for the same inputs', () {
    final merger = LeadRowMerger();
    final state = _state([_task('t1', 1)]);
    final a = merger.merge(base, state, raw: false);
    expect(identical(merger.merge(base, state, raw: false), a), isTrue);
    expect(identical(merger.merge(base, state, raw: true), a), isFalse);
    expect(
      identical(merger.filterOnly(base, raw: false), merger.filterOnly(base, raw: false)),
      isTrue,
    );
  });

  group('rows from the newer state blocks', () {
    final timedRows = <TranscriptRow>[
      _user(1, minute: 1),
      _reply(1, minute: 2),
      _user(2, minute: 10),
      _reply(2, minute: 11),
    ];

    test('a decision row lands at its time, one older than the transcript at '
        'the top', () {
      final out = LeadRowMerger().merge(
        timedRows,
        _full(
          const [],
          decisions: [_decision('d1', 5), _decision('d0', 0)],
        ),
        raw: false,
      );
      expect(
        _labels(out),
        ['lead.decision:d0', 'u1', 'a1', 'lead.decision:d1', 'u2', 'a2'],
      );
    });

    test('an orchestrator answer row is time-placed', () {
      final out = LeadRowMerger().merge(
        timedRows,
        _full(
          [_task('t1', 1)],
          leadAnswers: [
            {
              'id': 'la1',
              'taskId': 't1',
              'at': leadAt(10, 5),
              'summary': 'Use A',
              'reason': 'it fits',
              'basis': {'kind': 'your_call'},
              'agentQuestion': 'A or B?',
            },
          ],
        ),
        raw: false,
      );
      expect(
        _labels(out),
        ['u1', 'a1', 'lead.task:t1', 'lead.answered:la1', 'u2', 'a2'],
      );
    });

    test('a REPORT delivery holding an answer makes no bubble', () {
      final rows = <TranscriptRow>[
        _user(1),
        _reply(1),
        _user(
          3,
          text:
              '${kLeadReportPrefix}Rate limit", goal(s) none.\nThe user answered: A.\n\n[STATE]\nx',
        ),
      ];
      final out = LeadRowMerger().merge(rows, _full(const []), raw: false);
      expect(_labels(out), ['u1', 'a1']);
    });

    test('report-plus-STATE and event-plus-STATE rows are hidden in chat and '
        'shown in raw', () {
      final rows = <TranscriptRow>[
        _user(1),
        _reply(1),
        _user(3, text: '${kLeadReportPrefix}Rate limit", done.\n\nSTATE\nx'),
        _user(4, text: '$kLeadEventPrefix (newest last).\n\nSTATE\ny'),
      ];
      final chat = LeadRowMerger().merge(rows, _full(const []), raw: false);
      expect(_labels(chat), ['u1', 'a1']);
      final raw = LeadRowMerger().merge(rows, _full(const []), raw: true);
      expect(_labels(raw), ['u1', 'a1', 'u3', 'u4']);
    });

    test('the triage row follows the first reply', () {
      final out = LeadRowMerger().merge(
        base,
        _full(
          const [],
          userMessages: [
            _msg(
              2,
              triage: {
                'outcome': 'new_goal',
                'taskIds': const <String>[],
                'at': leadAt(10, 2),
              },
            ),
          ],
        ),
        raw: false,
      );
      expect(
        _labels(out),
        ['u1', 'a1', 'u2', 'a2', 'lead.triage:${_id(2)}', 'working'],
      );
      final payload =
          out.whereType<ExtensionRowData>().single.payload
              as ({
                String userMessageId,
                String? currentTaskId,
                bool isNewTaskDraft,
                bool wrongTaskMenu,
                LeadStateModel state,
              });
      expect(payload.wrongTaskMenu, isFalse);
    });

    test('an unbound replied chat message gets a Discussion row without the '
        'menu', () {
      final out = LeadRowMerger().merge(
        base,
        _full(const [], userMessages: [_msg(1)]),
        raw: false,
      );
      expect(
        _labels(out),
        ['u1', 'a1', 'lead.triage:${_id(1)}', 'u2', 'a2', 'working'],
      );
      final payload =
          out.whereType<ExtensionRowData>().single.payload
              as ({
                String userMessageId,
                String? currentTaskId,
                bool isNewTaskDraft,
                bool wrongTaskMenu,
                LeadStateModel state,
              });
      expect(payload.wrongTaskMenu, isFalse);
    });

    test('an unanswered message gets no triage row', () {
      final out = LeadRowMerger().merge(
        [_user(1), _working],
        _full(const [], userMessages: [_msg(1)]),
        raw: false,
      );
      expect(_labels(out), ['u1', 'working']);
    });

    test('an orchestrator-bound message keeps the menu on its triage row', () {
      final out = LeadRowMerger().merge(
        base,
        _full(
          [_task('t1', 1)],
          userMessages: [_msg(2, binding: 'lead')],
        ),
        raw: false,
      );
      final row = out.whereType<ExtensionRowData>().firstWhere(
        (e) => e.kind == kLeadRowTriage,
      );
      expect(
        (row.payload as ({
          String userMessageId,
          String? currentTaskId,
          bool isNewTaskDraft,
          bool wrongTaskMenu,
          LeadStateModel state,
        })).wrongTaskMenu,
        isTrue,
      );
    });

    test('the answer caption sits above the answer bubble', () {
      final out = LeadRowMerger().merge(
        base,
        _full(
          const [],
          userMessages: [
            _msg(
              2,
              via: 'lead_answer',
              answerTo: {'needsYouId': 'n1', 'question': 'A or B?'},
            ),
          ],
        ),
        raw: false,
      );
      expect(
        _labels(out),
        ['u1', 'a1', 'lead.answer_to:${_id(2)}', 'u2', 'a2', 'working'],
      );
    });

    test('compact items make no confirm row', () {
      final state = _full(
        [leadDraftJson()],
        items: [
          {
            'id': 'b1',
            'title': 'Compact',
            'short': 'Compact',
            'position': 0,
            'source': 'user',
            'afterTaskIds': const <String>[],
            'confirmedAt': leadAt(10, 1),
            'suggested': false,
            'handPlaced': false,
            'ready': true,
            'firstMessageId': _id(1),
          },
        ],
      );
      expect(state.todos.items.single.id, 'b1');
      final out = LeadRowMerger().merge(base, state, raw: false);
      expect(
        _labels(out).where((l) => l.startsWith('lead.confirm')),
        ['lead.confirm:d1'],
      );
    });

    test('the plan anchors at the turn end of the message that asked', () {
      final out = LeadRowMerger().merge(
        base,
        _full(
          const [],
          userMessages: [_msg(1, binding: 'lead')],
          plans: [_plan('p1', askedBy: _id(1), minute: 59)],
        ),
        raw: false,
      );
      expect(
        _labels(out),
        [
          'u1',
          'a1',
          'lead.triage:${_id(1)}',
          'lead.plan:p1',
          'u2',
          'a2',
          'working',
        ],
      );
    });

    test('a plan whose asking message is not loaded is time-placed', () {
      final out = LeadRowMerger().merge(
        timedRows,
        _full(const [], plans: [_plan('p1', askedBy: _id(99), minute: 5)]),
        raw: false,
      );
      expect(_labels(out), ['u1', 'a1', 'lead.plan:p1', 'u2', 'a2']);
    });

    test('a plan made after a later user message goes by time, though it '
        'names the first message', () {
      final out = LeadRowMerger().merge(
        timedRows,
        _full(
          const [],
          userMessages: [_msg(1, binding: 'lead')],
          plans: [
            _plan('old', askedBy: _id(1), minute: 1),
            _plan('new', askedBy: _id(1), minute: 12),
          ],
        ),
        raw: false,
      );
      final labels = _labels(out);
      expect(
        labels.where((l) => l.startsWith('lead.plan')),
        ['lead.plan:old', 'lead.plan:new'],
      );
      expect(labels.indexOf('lead.plan:old'), lessThan(labels.indexOf('u2')));
      expect(labels.indexOf('lead.plan:new'), greaterThan(labels.indexOf('a2')));
    });

    test('a change set is time-placed', () {
      final out = LeadRowMerger().merge(
        timedRows,
        _full(
          const [],
          changeSets: [
            {
              'id': 'c1',
              'at': leadAt(10, 5),
              'nextUp': 'none',
              'changes': const <Object>[],
            },
          ],
        ),
        raw: false,
      );
      expect(_labels(out), ['u1', 'a1', 'lead.todo_changes:c1', 'u2', 'a2']);
    });

    test('the Done row carries nextReadyId unless a change set finished the '
        'task', () {
      final done = _task(
        't1',
        1,
        state: 'done',
        finishedAt: leadAt(10, 5),
      );
      ({String? nextReadyId}) next(LeadStateModel state) {
        final out = LeadRowMerger().merge(timedRows, state, raw: false);
        final row = out.whereType<ExtensionRowData>().firstWhere(
          (e) => e.kind == kLeadRowDone,
        );
        return (
          nextReadyId:
              (row.payload as ({
                LeadTaskModel task,
                LeadStateModel state,
                String? nextReadyId,
              })).nextReadyId,
        );
      }

      expect(next(_full([done], nextReadyId: 'b1')).nextReadyId, 'b1');
      expect(
        next(
          _full(
            [done],
            nextReadyId: 'b1',
            changeSets: [
              {
                'id': 'c1',
                'at': leadAt(10, 6),
                'finishedTaskId': 't1',
                'nextUp': 'offered',
                'changes': const <Object>[],
              },
            ],
          ),
        ).nextReadyId,
        isNull,
      );
    });

    test('only the newest Done row carries nextReadyId', () {
      final out = LeadRowMerger().merge(
        timedRows,
        _full(
          [
            _task('t1', 1, state: 'done', finishedAt: leadAt(10, 5)),
            _task(
              't2',
              2,
              order: 2,
              state: 'done',
              finishedAt: leadAt(10, 12),
            ),
          ],
          nextReadyId: 'b1',
        ),
        raw: false,
      );
      final offers = {
        for (final e in out.whereType<ExtensionRowData>())
          if (e.kind == kLeadRowDone)
            e.key:
                (e.payload as ({
                  LeadTaskModel task,
                  LeadStateModel state,
                  String? nextReadyId,
                })).nextReadyId,
      };
      expect(offers, {'t1': null, 't2': 'b1'});
    });

    test('two user rows with the same Orchestrator message id render once and the '
        'anchor still resolves', () {
      final again = MessageRowData(
        _user(1).item.copyWith(itemId: 'u1again'),
        turnId: 't1again',
        isUser: true,
      );
      final rows = <TranscriptRow>[
        _user(1),
        _reply(1),
        again,
        _reply(3),
        _user(2),
        _reply(2),
      ];
      final out = LeadRowMerger().merge(
        rows,
        _full([_task('t1', 1)]),
        raw: false,
      );
      expect(_labels(out), ['u1', 'a1', 'a3', 'lead.task:t1', 'u2', 'a2']);
      final raw = LeadRowMerger().merge(
        rows,
        _full([_task('t1', 1)]),
        raw: true,
      );
      expect(_labels(raw), [
        'u1',
        'a1',
        'lead.task:t1',
        'u1again',
        'a3',
        'u2',
        'a2',
      ]);
    });
  });
}
