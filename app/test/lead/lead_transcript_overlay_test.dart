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

  test('wrong task link follows the first Lead reply to a lead-bound '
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
        'lead.wrong_task:${_id(2)}',
        'working',
      ],
    );
  });

  test("wrong task link hidden for a started task's message", () {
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
    expect(_labels(out).any((l) => l.startsWith('lead.wrong_task')), isFalse);
  });

  test('wrong task link shows for a later lead-bound message to a started '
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
    expect(_labels(out), contains('lead.wrong_task:${_id(2)}'));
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
}
