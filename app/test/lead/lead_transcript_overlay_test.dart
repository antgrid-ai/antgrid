import 'package:antgrid/lead/lead_reply_actions.dart';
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

MessageRowData _reply(int n, {int? minute, bool isReply = true}) =>
    MessageRowData(
  AgentItem(
    itemId: 'a$n',
    kind: 'message',
    role: 'assistant',
    text: 'reply $n',
    timestamp: minute == null ? null : DateTime(2026, 12, 12, 10, minute),
  ),
  turnId: 't$n',
  isUser: false,
  isReply: isReply,
  timestamp: minute == null ? null : DateTime(2026, 12, 12, 10, minute),
);

/// The line each reply carries, by the reply's item id.
Map<String, LeadTriageContent> _lines(List<TranscriptRow> rows) => {
  for (final r in rows.whereType<MessageRowData>())
    if (r.footer case (kind: kLeadReplyFooter, :final payload))
      r.item.itemId: payload as LeadTriageContent,
};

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
  },
})!;

Map<String, Object?> _changeSet(
  int minute,
  List<Map<String, Object?>> changes, {
  String? offered,
}) => leadChangeSetJson(
  'c1',
  at: leadAt(10, minute),
  nextUp: offered == null ? 'none' : 'offered',
  nextUpTaskId: offered,
  changes: changes,
);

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

Map<String, Object?> _draft(String id, int n, {int order = 1}) => {
  ...leadDraftJson(id: id, order: order),
  'firstMessageId': _id(n),
  'createdAt': leadAt(10, n),
};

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

  test("a new state refreshes a message's line", () {
    final merger = LeadRowMerger();
    LeadTriageContent line(int? notThisAt) => _lines(
        merger
                .merge(
                  base,
                  _state(
                    [_task('t1', 1)],
                    userMessages: [
                      _msg(
                        1,
                        triage: leadTriageJson(
                          outcome: 'follow_up',
                          taskIds: ['t1'],
                          notThisAt: notThisAt,
                        ),
                      ),
                    ],
                  ),
                  raw: false,
                ),
      )['a1']!;
    expect(line(null).retried, isFalse);
    expect(line(9).retried, isTrue);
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
      'places drafts', () {
    final rows = <TranscriptRow>[
      _user(1),
      _tool(1),
      _reply(1),
      _user(3, text: '$kLeadEventPrefix (newest last).'),
    ];
    final out = LeadRowMerger().merge(
      rows,
      _state([_draft('t1', 1)]),
      raw: true,
    );
    expect(_labels(out), ['u1', 'ToolCallRowData', 'a1', 'lead.confirm:t1', 'u3']);
    expect(
      (out.first as MessageRowData).item.text,
      startsWith('[Antgrid · message'),
    );
  });

  test('draft lands at its anchor turn end before the next user row', () {
    final out = LeadRowMerger().merge(
      base,
      _state([_draft('t1', 1)]),
      raw: false,
    );
    expect(_labels(out), ['u1', 'a1', 'lead.confirm:t1', 'u2', 'a2', 'working']);
  });

  test('a draft anchors on its firstMessageId', () {
    final out = LeadRowMerger().merge(
      base,
      _state([_draft('t1', 2)]),
      raw: false,
    );
    expect(_labels(out), ['u1', 'a1', 'u2', 'a2', 'lead.confirm:t1', 'working']);
  });

  test('without firstMessageId a draft anchors on its earliest bound user '
      'message', () {
    const task = LeadTaskModel(
      id: 'tx',
      title: 'No anchor',
      short: 'No',
      state: LeadTaskState.draft,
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
    expect(_labels(out), [
      'u1',
      'a1',
      'lead.confirm:tx',
      'u2',
      'a2',
      'working',
    ]);
  });

  test('two drafts on one anchor order by order', () {
    final out = LeadRowMerger().merge(
      base,
      _state([_draft('ta', 1, order: 2), _draft('tb', 1, order: 1)]),
      raw: false,
    );
    expect(
      _labels(out).sublist(2, 4),
      ['lead.confirm:tb', 'lead.confirm:ta'],
    );
  });

  test('unanchored draft goes before the tail', () {
    final out = LeadRowMerger().merge(
      base,
      _state([_draft('t1', 7)]),
      raw: false,
    );
    expect(_labels(out), ['u1', 'a1', 'u2', 'a2', 'lead.confirm:t1', 'working']);
  });

  test('a started, waiting or finished task makes no chat row', () {
    final out = LeadRowMerger().merge(
      base,
      _state([
        _task('t1', 1),
        _task('t2', 1, order: 2, state: 'queued'),
        _task('t3', 2, order: 3, state: 'done', finishedAt: leadAt(10, 5)),
        _task('t4', 2, order: 4, state: 'cancelled'),
      ]),
      raw: false,
    );
    expect(_labels(out), ['u1', 'a1', 'u2', 'a2', 'working']);
  });

  Map<String, Object?> read() =>
      leadTriageJson(outcome: 'follow_up', taskIds: ['t1']);

  group('the line under a reply', () {
    LeadStateModel state(List<int> messages) => _state(
      [_task('t1', 1)],
      userMessages: [for (final n in messages) _msg(n, triage: read())],
    );

    for (final raw in [false, true]) {
      test('is on the closing reply whose menu acts on its message, '
          'raw=$raw', () {
        final out = LeadRowMerger().merge(
          [_user(1), _reply(1, isReply: false), _reply(2), _user(3), _reply(3)],
          state([1]),
          raw: raw,
        );
        expect(_labels(out), ['u1', 'a1', 'a2', 'u3', 'a3']);
        expect(_lines(out), {
          'a2': (
            retried: false,
            assumed: null,
            task: (prefix: 'More for', name: 'Tt1', openId: 't1'),
            newTasks: null,
          ),
        });
        final a2 = out.whereType<MessageRowData>().firstWhere(
          (r) => r.item.itemId == 'a2',
        );
        expect(a2.replyMenu?.target, _id(1));
      });
    }

    test('waits while the reply is still being written', () {
      final running = LeadRowMerger().merge(
        [_user(1), _reply(1, isReply: false), _working],
        state([1]),
        raw: false,
      );
      expect(_labels(running), ['u1', 'a1', 'working']);
      expect(_lines(running), isEmpty);
    });

    test('of a message steered over in one turn is on the last text before '
        'the next message', () {
      final rows = <TranscriptRow>[
        _user(1),
        _reply(1, isReply: false),
        _reply(2, isReply: false),
        _user(2),
        _reply(3),
      ];
      final out = LeadRowMerger().merge(rows, state([1, 2]), raw: false);
      expect(_labels(out), ['u1', 'a1', 'a2', 'u2', 'a3']);
      expect(_lines(out).keys, ['a2', 'a3']);
      final a2 = out.whereType<MessageRowData>().firstWhere(
        (r) => r.item.itemId == 'a2',
      );
      // Without this the row would not draw the menu.
      expect(a2.isReply, isTrue);
      expect(a2.replyMenu?.target, _id(1));
    });

    test('of a message sent twice shows once, on the first closing reply', () {
      final again = MessageRowData(
        _user(1).item.copyWith(itemId: 'u1again'),
        turnId: 't1again',
        isUser: true,
      );
      final out = LeadRowMerger().merge(
        [_user(1), _reply(1), again, _reply(3)],
        state([1]),
        raw: false,
      );
      expect(_lines(out).keys, ['a1']);
    });

    test('is not in a closed chat', () {
      final out = LeadRowMerger().filterOnly([
        _user(1),
        _reply(1),
      ], raw: false);
      expect(_lines(out), isEmpty);
    });
  });

  test('a reading with nothing to say adds no line', () {
    final out = LeadRowMerger().merge(
      base,
      _state(
        [_task('t1', 1)],
        userMessages: [
          leadUserMessageJson(_id(1), taskId: 't1', binding: 'lead'),
          leadUserMessageJson(_id(2), triage: leadTriageJson()),
        ],
      ),
      raw: false,
    );
    expect(_lines(out), isEmpty);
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
    expect((confirm.payload as LeadConfirmPayload).full, isTrue);

    final two = LeadRowMerger().merge(
      base,
      _state([draft, _task('t1', 1)]),
      raw: false,
    );
    final c2 = two.whereType<ExtensionRowData>().firstWhere(
      (e) => e.kind == kLeadRowConfirm,
    );
    expect((c2.payload as LeadConfirmPayload).full, isFalse);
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
        ['u1', 'a1', 'lead.answered:la1', 'u2', 'a2'],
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

    test('what the reading assumed is a line of its own', () {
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
                'assumed': 'the staging server',
              },
            ),
          ],
        ),
        raw: false,
      );
      expect(_lines(out)['a2']?.assumed, 'the staging server');
    });

    test('an unanswered message gets no line', () {
      final out = LeadRowMerger().merge(
        [_user(1), _working],
        _full(const [], userMessages: [_msg(1)]),
        raw: false,
      );
      expect(_labels(out), ['u1', 'working']);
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

    test('answers that arrive together each show as their own message', () {
      String answer(int n, String text) =>
          '[Antgrid · message ${_id(n)} · for task "Login" · answer to your '
          'question $n · asked "Q$n?"]\n$text';
      final merger = LeadRowMerger();
      final base = [
        _user(1, text: '${answer(1, 'one\n\nmore')}\n\n${answer(2, 'two')}'),
        _reply(1),
      ];
      final state = _full(
        const [],
        userMessages: [
          for (final n in [1, 2])
            _msg(
              n,
              via: 'lead_answer',
              answerTo: {'needsYouId': 'n1', 'question': 'Q$n?'},
            ),
        ],
      );
      final out = merger.merge(base, state, raw: false);
      expect(_labels(out), [
        'lead.answer_to:${_id(1)}',
        'u1',
        'lead.answer_to:${_id(2)}',
        'u1:1',
        'a1',
      ]);
      expect(
        [for (final r in out.whereType<MessageRowData>()) r.item.text],
        ['one\n\nmore', 'two', 'reply 1'],
      );
      expect(_labels(merger.merge(base, state, raw: true)), contains('u1'));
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
          userMessages: [
            _msg(1, triage: leadTriageJson(assumed: 'the staging server')),
          ],
          plans: [_plan('p1', askedBy: _id(1), minute: 59)],
        ),
        raw: false,
      );
      expect(
        _labels(out),
        [
          'u1',
          'a1',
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
          userMessages: [
            _msg(1, triage: leadTriageJson(assumed: 'the staging server')),
          ],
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
            _changeSet(5, [leadChangeLineJson('ready', 'x')]),
          ],
        ),
        raw: false,
      );
      expect(_labels(out), ['u1', 'a1', 'lead.todo_changes:c1', 'u2', 'a2']);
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
      expect(_labels(out), ['u1', 'a1', 'a3', 'u2', 'a2']);
      final raw = LeadRowMerger().merge(
        rows,
        _full([_task('t1', 1)]),
        raw: true,
      );
      expect(_labels(raw), [
        'u1',
        'a1',
        'u1again',
        'a3',
        'u2',
        'a2',
      ]);
    });
  });

  group('the reply menu', () {
    MessageRowData reply(String id, {bool isReply = true}) => MessageRowData(
      AgentItem(itemId: id, kind: 'message', role: 'assistant', text: id),
      isUser: false,
      isReply: isReply,
    );
    Map<String, String?> menus(List<TranscriptRow> rows) => {
      for (final r in rows.whereType<MessageRowData>())
        if (!r.isUser) r.item.itemId: r.replyMenu?.target,
    };
    final rows = <TranscriptRow>[
      _user(1),
      reply('step', isReply: false),
      reply('a1'),
      _user(3, text: '$kLeadReportPrefix${'Rate limit'}", goal(s) none.'),
      reply('report'),
      _user(2),
      reply('a2'),
    ];

    for (final raw in [false, true]) {
      test('names the message each reply answers, raw=$raw', () {
        final out = LeadRowMerger().merge(
          rows,
          _state(const []),
          raw: raw,
        );
        expect(menus(out), {
          'step': null,
          'a1': _id(1),
          'report': '',
          'a2': _id(2),
        });
      });
    }

    test("a hidden report ends the message's turn", () {
      final out = LeadRowMerger().merge(
        [rows[0], rows[3], rows[4]],
        _state(const []),
        raw: false,
      );
      expect(menus(out), {'report': ''});
    });

    test("a reply carrying a message's line acts on that message", () {
      final out = LeadRowMerger().merge(
        [_user(1), _tool(1), _user(2, text: '$kLeadReportPrefix done'), reply('a3')],
        _state(
          [_task('t1', 1)],
          userMessages: [
            _msg(
              1,
              taskId: 't1',
              binding: 'lead',
              triage: leadTriageJson(outcome: 'follow_up', taskIds: ['t1']),
            ),
          ],
        ),
        raw: false,
      );
      expect(_lines(out).keys, ['a3']);
      expect(menus(out), {'a3': _id(1)});
    });

    // Neither has a line, and both can still be corrected.
    for (final (name, triage) in [
      ('unread message', null),
      ('discussion', leadTriageJson(outcome: 'discussion', taskIds: [])),
    ]) {
      test('a hidden report does not cost a $name its menu', () {
        final out = LeadRowMerger().merge(
          [rows[0], rows[3], rows[4], rows[5], rows[6]],
          _state(const [], userMessages: [_msg(1, triage: triage)]),
          raw: false,
        );
        expect(_lines(out), isEmpty);
        expect(menus(out), {'report': _id(1), 'a2': _id(2)});
      });

      test('a $name steered over keeps its menu', () {
        final out = LeadRowMerger().merge(
          [rows[0], rows[1], rows[5], rows[6]],
          _state(const [], userMessages: [_msg(1, triage: triage)]),
          raw: false,
        );
        expect(_lines(out), isEmpty);
        expect(menus(out), {'step': _id(1), 'a2': _id(2)});
      });
    }

    test('a report after the reply leaves the message its own reply', () {
      final out = LeadRowMerger().merge(
        rows.sublist(0, 5),
        _state(const [], userMessages: [_msg(1)]),
        raw: false,
      );
      expect(menus(out), {'step': null, 'a1': _id(1), 'report': ''});
    });

    test('a past chat keeps the copy button', () {
      final out = LeadRowMerger().filterOnly(rows, raw: false);
      expect(menus(out).values, everyElement(isNull));
    });
  });

  group('after a fresh start', () {
    final freshAt = leadAt(10, 30);
    final rows = <TranscriptRow>[_user(1, minute: 40), _reply(1, minute: 41)];

    LeadStateModel state({
      int? since,
      int minute = 10,
      String planStatus = 'confirmed',
      String? askedBy,
      int? confirmedMinute,
      Map<String, Object?>? changeSet,
      List<Map<String, Object?>> items = const [],
    }) => leadStateFixture(
      lead: {
        'sessionId': 's-lead',
        'tool': 'claude',
        'status': 'running',
        'concurrency': 3,
        'freshAt': ?since,
      },
      tasks: [_task('t1', 1), _draft('td', 1)],
      approvals: const [],
      needsYou: [
        leadNeedsYouJson(
          id: 'ny9',
          kind: 'cancel_confirm',
          since: leadAt(10, minute),
        ),
      ],
      userMessages: const [],
      decisions: [_decision('d', minute)],
      leadAnswers: [leadAnswerJson(at: leadAt(10, minute))],
      todos: leadTodosJson(
        items: items,
        plans: [
          {
            ..._plan('p', askedBy: askedBy, minute: minute),
            'status': planStatus,
            'confirmedAt': ?confirmedMinute == null
                ? null
                : leadAt(10, confirmedMinute),
          },
        ],
        changeSets: [
          changeSet ?? _changeSet(minute, [leadChangeLineJson('ready', 'x')]),
        ],
      ),
    );

    Iterable<String> cards(LeadStateModel s) => _labels(
      LeadRowMerger().merge(rows, s, raw: false),
    ).where((l) => l.startsWith('lead.'));

    const kept = ['lead.confirm:td', 'lead.cancel_confirm:ny9'];
    const history = [
      'lead.plan:p',
      'lead.answered:la1',
      'lead.decision:d',
      'lead.todo_changes:c1',
    ];

    test('cards from before it go, those that wait on the user stay', () {
      expect(cards(state(since: freshAt)), unorderedEquals(kept));
    });

    test('with no fresh time everything shows', () {
      expect(cards(state()), unorderedEquals([...kept, ...history]));
    });

    test('cards made since it show', () {
      expect(
        cards(state(since: freshAt, minute: 30)),
        unorderedEquals([...kept, ...history]),
      );
    });

    test('a plan confirmed since it, or still waiting, stays', () {
      for (final s in [
        state(since: freshAt, confirmedMinute: 35),
        state(since: freshAt, planStatus: 'waiting'),
      ]) {
        expect(cards(s), contains('lead.plan:p'));
      }
    });

    test('a waiting plan anchored to a message stays, a confirmed one goes', () {
      for (final (status, shown) in [('waiting', true), ('confirmed', false)]) {
        final s = state(since: freshAt, planStatus: status, askedBy: _id(1));
        expect(cards(s).contains('lead.plan:p'), shown, reason: status);
      }
    });

    test('a change set that still needs the user stays', () {
      for (final (set, item) in [
        (_changeSet(10, const [], offered: 'x'), leadTodoItemJson('x')),
        (
          _changeSet(10, [leadChangeLineJson('suggested', 'x')]),
          leadTodoItemJson('x', suggested: true),
        ),
        (
          _changeSet(10, [leadChangeLineJson('drop_proposed', 'x')]),
          leadTodoItemJson('x', needsOkReason: 'drop'),
        ),
      ]) {
        expect(
          cards(state(since: freshAt, changeSet: set, items: [item])),
          contains('lead.todo_changes:c1'),
        );
      }
      // The same lines once the user has answered them.
      for (final kind in ['suggested', 'drop_proposed']) {
        expect(
          cards(
            state(
              since: freshAt,
              changeSet: _changeSet(10, [leadChangeLineJson(kind, 'x')]),
              items: [leadTodoItemJson('x')],
            ),
          ),
          isNot(contains('lead.todo_changes:c1')),
          reason: kind,
        );
      }
    });
  });

  test('a change set that would draw nothing makes no row', () {
    for (final set in [
      _changeSet(5, const []),
      _changeSet(5, [leadChangeLineJson('reworded', 'x')]),
      _changeSet(5, const [], offered: 'gone'),
    ]) {
      final out = LeadRowMerger().merge(
        base,
        _full(const [], changeSets: [set]),
        raw: false,
      );
      expect(_labels(out), ['u1', 'a1', 'u2', 'a2', 'working']);
    }
  });
}
