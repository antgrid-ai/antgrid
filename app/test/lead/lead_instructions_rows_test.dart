import 'package:antgrid/lead/custom_instructions.dart';
import 'package:antgrid/lead/lead_transcript_overlay.dart';
import 'package:antgrid/models/agent_event.dart';
import 'package:antgrid/models/lead_state.dart';
import 'package:antgrid/widgets/transcript/transcript_rows.dart';
import 'package:flutter_test/flutter_test.dart';

import 'lead_fixtures.dart';

String _id(int n) => '00000000-0000-0000-0000-${n.toString().padLeft(12, '0')}';

String _block(String text) =>
    '${kCustomInstructionsBlockStart}how they like to work.\n- Use them.\n'
    '$kCustomInstructionsFenceOpen\n$text\n$kCustomInstructionsFenceClose';

String _line(int n, {String clause = ''}) =>
    '[Antgrid · message ${_id(n)}$clause]\nask $n';

MessageRowData _user(int n, String text, {int? minute}) {
  final at = minute == null ? null : DateTime(2026, 12, 12, 10, minute);
  return MessageRowData(
    AgentItem(
      itemId: 'u$n',
      kind: 'message',
      role: 'user',
      text: text,
      timestamp: at,
    ),
    turnId: 't$n',
    isUser: true,
    timestamp: at,
  );
}

MessageRowData _reply(int n) => MessageRowData(
  AgentItem(
    itemId: 'a$n',
    kind: 'message',
    role: 'assistant',
    text: 'reply $n',
  ),
  turnId: 't$n',
  isUser: false,
  isReply: true,
);

/// The chat as a list: a user's text, a reply's id, or what a line says.
List<String> _shown(List<TranscriptRow> rows) => [
  for (final r in rows)
    switch (r) {
      ExtensionRowData(kind: kLeadRowInstructions, :final payload) =>
        'given:${(payload as LeadInstructionsGiven).name}',
      ExtensionRowData(:final kind) => kind,
      MessageRowData(isUser: true, :final item) => item.text!,
      MessageRowData(:final item) => item.itemId,
      _ => r.runtimeType.toString(),
    },
];

LeadStateModel _state({
  List<Map<String, Object?>> tasks = const [],
  List<Map<String, Object?>> plans = const [],
}) => leadStateFixture(
  tasks: tasks,
  userMessages: const [],
  needsYou: const [],
  approvals: const [],
  todos: plans.isEmpty ? null : leadTodosJson(plans: plans),
);

List<String> _chat(List<TranscriptRow> rows, {LeadStateModel? state}) =>
    _shown(LeadRowMerger().merge(rows, state ?? _state(), raw: false));

void main() {
  final block = _block('Ask first.\n\nOne PR.');
  const state = '----- BEGIN STATE -----\nx\n----- END STATE -----';

  group('a row that carries the block shows a line, and its own text', () {
    for (final (name, clause) in [
      ('a plain message', ''),
      ('a message for a task', ' · for task "Login" · added to the task'),
    ]) {
      test(name, () {
        final rows = [_user(1, '$block\n\n${_line(1, clause: clause)}')];
        expect(_chat(rows), ['given:read', 'ask 1']);
      });
    }

    test('several answers in one row', () {
      String answer(int n) =>
          _line(n, clause: ' · answer to your question $n · asked "Q?"');
      final rows = [
        _user(1, '$block\n\n${answer(1)}\n\n${answer(2)}'),
        _reply(1),
      ];
      expect(_chat(rows), ['given:read', 'ask 1', 'ask 2', 'a1']);
    });

    for (final (name, text) in [
      ('a report', '${kLeadReportPrefix}Login", goal(s) none.'),
      ('a report with its state', '${kLeadReportPrefix}Login".\n\n$state'),
      ('a question', '${kLeadQuestionPrefix}Login": its agent asked.'),
      ('an event', '$kLeadEventPrefix (newest last).\n\n$state'),
    ]) {
      test('$name, which itself stays hidden', () {
        final rows = [
          _user(1, _line(1)),
          _reply(1),
          _user(2, '$text\n\n$block'),
          _reply(2),
        ];
        expect(_chat(rows), ['ask 1', 'a1', 'given:read', 'a2']);
      });
    }
  });

  test('a different text says it changed, the same one again does not', () {
    final rows = [
      _user(1, '$block\n\n${_line(1)}'),
      _user(2, '$block\n\n${_line(2)}'),
      _user(3, '$kLeadEventPrefix.\n\n${_block('Ship it.')}'),
      _user(4, _line(4)),
      _user(5, '$block\n\n${_line(5)}'),
    ];
    expect(_chat(rows), [
      'given:read',
      'ask 1',
      'given:read',
      'ask 2',
      'given:changed',
      'ask 4',
      'given:changed',
      'ask 5',
    ]);
  });

  test('the cleared notice reads as empty, and a text after it as new', () {
    final rows = [
      _user(1, '$block\n\n${_line(1)}'),
      _user(2, '$kCustomInstructionsClearedNotice\n\n${_line(2)}'),
      _user(3, '$block\n\n${_line(3)}'),
      _user(4, '$kLeadEventPrefix.\n\n$kCustomInstructionsClearedNotice'),
    ];
    expect(_chat(rows), [
      'given:read',
      'ask 1',
      'given:cleared',
      'ask 2',
      'given:read',
      'ask 3',
      'given:cleared',
    ]);
  });

  test('a message sent again after its turn failed adds no second line', () {
    final text = '$block\n\n${_line(1)}';
    expect(_chat([_user(1, text), _user(2, text), _reply(2)]), [
      'given:read',
      'ask 1',
      'a2',
    ]);
  });

  test('words the user wrote never count', () {
    final quoted = '${_line(1)}\n\n$block';
    final notice = '${_line(2)}\n\n$kCustomInstructionsClearedNotice';
    expect(_chat([_user(1, quoted), _user(2, notice)]), [
      'ask 1\n\n$block',
      'ask 2\n\n$kCustomInstructionsClearedNotice',
    ]);
  });

  test('a closed chat shows the same', () {
    final rows = [
      _user(1, '$block\n\n${_line(1)}'),
      _reply(1),
      _user(2, '${kLeadReportPrefix}Login".\n\n${_block('Ship it.')}'),
    ];
    expect(_shown(LeadRowMerger().filterOnly(rows, raw: false)), [
      'given:read',
      'ask 1',
      'a1',
      'given:changed',
    ]);
  });

  test('raw shows every row as it was sent, and still knows the message', () {
    final rows = [
      _user(1, '$block\n\n${_line(1)}'),
      _reply(1),
      _user(2, '${kLeadReportPrefix}Login".\n\n$block'),
      _user(3, _line(3)),
    ];
    final draft = {...leadDraftJson(id: 'd1'), 'firstMessageId': _id(1)};
    expect(_shown(LeadRowMerger().filterOnly(rows, raw: true)), [
      rows[0].item.text,
      'a1',
      rows[2].item.text,
      rows[3].item.text,
    ]);
    // Under its message and not at the end, so the id was found.
    final merged = _shown(
      LeadRowMerger().merge(rows, _state(tasks: [draft]), raw: true),
    );
    expect(merged.indexOf(kLeadRowConfirm), 2);
  });

  test('a reply still answers the message under the block', () {
    final rows = [_user(1, '$block\n\n${_line(1)}'), _reply(1)];
    for (final raw in [false, true]) {
      final out = LeadRowMerger().merge(rows, _state(), raw: raw);
      final reply = out.whereType<MessageRowData>().last;
      expect(reply.replyMenu, (kind: kLeadReplyMenu, target: _id(1)));
    }
  });

  test('a card of the turn before goes above the line, not under it', () {
    final rows = [
      _user(1, _line(1), minute: 1),
      _reply(1),
      _user(2, '$block\n\n${_line(2)}', minute: 10),
    ];
    final draft = {...leadDraftJson(id: 'd1'), 'firstMessageId': _id(1)};
    expect(_chat(rows, state: _state(tasks: [draft])), [
      'ask 1',
      'a1',
      kLeadRowConfirm,
      'given:read',
      'ask 2',
    ]);
  });

  test('a plan made after the next message still goes by its time', () {
    final rows = [
      _user(1, _line(1), minute: 1),
      _reply(1),
      _user(2, '$block\n\n${_line(2)}', minute: 10),
    ];
    final plan = {
      'id': 'p1',
      'at': leadAt(10, 12),
      'status': 'waiting',
      'sourceLabel': 'from a chat',
      'itemCount': 1,
      'itemTitles': const ['One'],
      'questionIds': const <String>[],
      'askedBy': _id(1),
      'answered': 0,
    };
    expect(_chat(rows, state: _state(plans: [plan])).last, kLeadRowPlan);
  });

  test('unchanged input keeps the same list, items and lines', () {
    final merger = LeadRowMerger();
    final rows = [_user(1, '$block\n\n${_line(1)}'), _reply(1)];
    final one = merger.filterOnly(rows, raw: false);
    expect(identical(merger.filterOnly(rows, raw: false), one), isTrue);
    // A streamed reply hands over a new list of the same items.
    final two = merger.filterOnly([...rows, _reply(2)], raw: false);
    MessageRowData message(List<TranscriptRow> l) =>
        l.whereType<MessageRowData>().first;
    expect(identical(message(one).item, message(two).item), isTrue);
    final (a, b) = (one.first as ExtensionRowData, two.first as ExtensionRowData);
    expect((a.rowKey, a.payload), (b.rowKey, b.payload));
  });
}
