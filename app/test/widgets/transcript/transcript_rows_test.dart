import 'package:flutter_test/flutter_test.dart';
import 'package:antgrid/models/agent_event.dart';
import 'package:antgrid/services/agent_session_service.dart';
import 'package:antgrid/widgets/transcript/transcript_rows.dart';

AgentItem _item(
  String id,
  String kind, {
  String? role,
  String? text,
  DateTime? timestamp,
}) => AgentItem(
  itemId: id,
  kind: kind,
  role: role,
  text: text,
  timestamp: timestamp,
);

AgentItem _explore(
  String id, {
  String action = 'read',
  String? status,
  String? parent,
}) => AgentItem(
  itemId: id,
  kind: 'tool_call',
  status: status,
  parentItemId: parent,
  display: ToolDisplay(action: action, target: '$id.ts'),
);

AgentSessionState _turn(List<AgentItem> items, {bool settled = true}) =>
    AgentSessionState(
      turns: [
        AgentTurn(
          turnId: 't1',
          items: items,
          stopReason: settled ? 'end_turn' : null,
        ),
      ],
    );

List<String> _keys(List<TranscriptRow> rows) => [
  for (final r in rows)
    if (r is! WorkingRowData) r.rowKey,
];

void main() {
  group('explore groups', () {
    const open = {'t1'};
    List<TranscriptRow> derive(
      AgentSessionState s, {
      Set<String> groups = const {},
    }) => deriveRows(s, expandedTurnIds: open, expandedGroupIds: groups);

    test('two reads group, one does not', () {
      expect(_keys(derive(_turn([_explore('a'), _explore('b')]))), [
        'explore:a',
      ]);
      expect(_keys(derive(_turn([_explore('a')]))), ['tool:a']);
    });

    test('read, reasoning, search is one group; edge reasoning stays out', () {
      final rows = derive(
        _turn([
          _item('r0', 'reasoning'),
          _explore('a'),
          _item('r1', 'reasoning'),
          _explore('b', action: 'search'),
          _item('r2', 'reasoning'),
        ]),
      );
      expect(_keys(rows), ['reason:r0', 'explore:a', 'reason:r2']);
      expect((rows[1] as ExploreGroupRowData).items.length, 3);
    });

    final breakers = <String, AgentItem>{
      'message': _item('x', 'message', role: 'assistant', text: 'hi'),
      'run tool': AgentItem(
        itemId: 'x',
        kind: 'tool_call',
        display: const ToolDisplay(action: 'run', target: 'bun test'),
      ),
      'edit': AgentItem(
        itemId: 'x',
        kind: 'tool_call',
        display: const ToolDisplay(action: 'edit', target: 'a.ts'),
      ),
      'errored read': _explore('x', status: 'error'),
      'cancelled read': _explore('x', status: 'cancelled'),
      'compaction': _item('x', 'compaction'),
      'different parent': _explore('x', parent: 'other'),
    };
    for (final e in breakers.entries) {
      test('${e.key} breaks the run', () {
        final rows = derive(
          _turn([_explore('a'), e.value, _explore('b')]),
        );
        expect(rows.whereType<ExploreGroupRowData>(), isEmpty);
      });
    }

    test('a breaker splits two runs into two groups', () {
      final rows = derive(
        _turn([
          _explore('a'),
          _explore('b'),
          _item('x', 'message', role: 'assistant', text: 'hi'),
          _explore('c'),
          _explore('d'),
        ]),
      );
      expect(_keys(rows).where((k) => k.startsWith('explore:')), [
        'explore:a',
        'explore:c',
      ]);
    });

    test('expanded group emits nested children', () {
      final rows = derive(
        _turn([_explore('a'), _item('r', 'reasoning'), _explore('b')]),
        groups: {'a'},
      );
      expect(_keys(rows), ['explore:a', 'tool:a', 'reason:r', 'tool:b']);
      expect((rows[0] as ExploreGroupRowData).expanded, isTrue);
      expect(rows.skip(1).every((r) => r is ToolCallRowData
          ? r.nested
          : (r as ReasoningRowData).nested), isTrue);
    });

    test('live: open-turn tail and running child, not stale in settled', () {
      bool live(AgentSessionState s) =>
          derive(s).whereType<ExploreGroupRowData>().single.live;
      expect(live(_turn([_explore('a'), _explore('b')], settled: false)), true);
      expect(
        live(
          _turn([
            _explore('a', status: 'running'),
            _explore('b'),
            _item('m', 'message', role: 'assistant', text: 'x'),
          ], settled: false),
        ),
        true,
      );
      expect(
        live(
          _turn([
            _explore('a'),
            _explore('b'),
            _item('m', 'message', role: 'assistant', text: 'x'),
          ], settled: false),
        ),
        false,
      );
      expect(
        live(_turn([_explore('a', status: 'running'), _explore('b')])),
        false,
      );
    });

    test('key is stable as the group grows', () {
      final a = _explore('a');
      final b = _explore('b');
      final k1 = _keys(derive(_turn([a, b], settled: false)));
      final k2 = _keys(derive(_turn([a, b, _explore('c')], settled: false)));
      expect(k1, ['explore:a']);
      expect(k2, ['explore:a']);
    });

    for (final settled in [false, true]) {
      test('toggling a group re-derives in a ${settled ? 'settled' : 'open'} '
          'turn', () {
        final state = _turn([_explore('a'), _explore('b')], settled: settled);
        final cache = TranscriptRowCache();
        final closed = cache.derive(
          state,
          expandedTurnIds: open,
          expandedGroupIds: const {},
        );
        final opened = cache.derive(
          state,
          expandedTurnIds: open,
          expandedGroupIds: const {'a'},
        );
        expect(
          closed.where((r) => r is! WorkingRowData).length,
          1,
        );
        expect(opened.where((r) => r is! WorkingRowData).length, 3);
        final closedAgain = cache.derive(
          state,
          expandedTurnIds: open,
          expandedGroupIds: const {},
        );
        expect(
          closedAgain.where((r) => r is! WorkingRowData).length,
          1,
        );
      });
    }

    test('an unchanged derive returns identical rows', () {
      final state = _turn([_explore('a'), _explore('b')], settled: false);
      final cache = TranscriptRowCache();
      final first = cache
          .derive(state, expandedTurnIds: open)
          .whereType<ExploreGroupRowData>()
          .single;
      final second = cache
          .derive(state, expandedTurnIds: open)
          .whereType<ExploreGroupRowData>()
          .single;
      expect(identical(first, second), isTrue);
    });

    test('folded turn keeps an item-based hiddenCount and no group', () {
      final rows = deriveRows(
        _turn([
          _item('u', 'message', role: 'user', text: 'go'),
          _explore('a'),
          _explore('b'),
          _item('m', 'message', role: 'assistant', text: 'done'),
        ]),
        expandedTurnIds: const {},
      );
      expect(rows.whereType<ExploreGroupRowData>(), isEmpty);
      expect(rows.whereType<TurnFoldRowData>().single.hiddenCount, 2);
    });
  });

  test('active turn: all items + WorkingRow at end', () {
    final state = AgentSessionState(
      turns: [
        AgentTurn(
          turnId: 't1',
          items: [
            _item('u1', 'message', role: 'user', text: 'do it'),
            _item('r1', 'reasoning', text: 'hmm'),
            _item('c1', 'tool_call'),
          ],
          startedAt: DateTime(2026),
        ),
      ],
    );
    final rows = deriveRows(state, expandedTurnIds: const {});
    expect(rows.map((r) => r.runtimeType).toList(), [
      MessageRowData,
      ReasoningRowData,
      ToolCallRowData,
      WorkingRowData,
    ]);
    expect((rows.last as WorkingRowData).turnId, 't1');
  });

  test('settled turn folds work; keeps user prompt + trailing answer', () {
    final state = AgentSessionState(
      turns: [
        AgentTurn(
          turnId: 't1',
          items: [
            _item('u1', 'message', role: 'user', text: 'do it'),
            _item('r1', 'reasoning'),
            _item('c1', 'tool_call'),
            _item('m1', 'message', role: 'assistant', text: 'done'),
          ],
          stopReason: 'end_turn',
          startedAt: DateTime(2026, 1, 1, 0, 0, 0),
          endedAt: DateTime(2026, 1, 1, 0, 2, 35),
        ),
      ],
    );
    final rows = deriveRows(state, expandedTurnIds: const {});
    expect(rows.map((r) => r.runtimeType).toList(), [
      MessageRowData,
      TurnFoldRowData,
      MessageRowData,
    ]);
    final fold = rows[1] as TurnFoldRowData;
    expect(fold.hiddenCount, 2);
    expect(fold.duration, const Duration(minutes: 2, seconds: 35));
    expect(fold.cancelled, isFalse);
  });

  test('expandedTurnIds unfolds a settled turn', () {
    final state = AgentSessionState(
      turns: [
        AgentTurn(
          turnId: 't1',
          items: [
            _item('c1', 'tool_call'),
            _item('m1', 'message', role: 'assistant'),
          ],
          stopReason: 'end_turn',
        ),
      ],
    );
    final rows = deriveRows(state, expandedTurnIds: {'t1'});
    expect(rows.map((r) => r.runtimeType).toList(), [
      ToolCallRowData,
      MessageRowData,
    ]);
  });

  test('error turn emits ErrorRow; fold flags item errors', () {
    final err = AgentError(category: 'api', message: 'boom', retryable: false);
    final state = AgentSessionState(
      turns: [
        AgentTurn(
          turnId: 't1',
          items: [
            AgentItem(itemId: 'c1', kind: 'tool_call', error: err),
            _item('m1', 'message', role: 'assistant'),
          ],
          stopReason: 'error',
          error: err,
        ),
      ],
    );
    final rows = deriveRows(state, expandedTurnIds: const {});
    expect(rows.whereType<ErrorRowData>().single.error.message, 'boom');
    expect(rows.whereType<TurnFoldRowData>().single.hasError, isTrue);
  });

  test('cancelled turn folds with cancelled flag', () {
    final state = AgentSessionState(
      turns: [
        AgentTurn(
          turnId: 't1',
          items: [_item('c1', 'tool_call')],
          stopReason: 'cancelled',
        ),
      ],
    );
    final fold = deriveRows(
      state,
      expandedTurnIds: const {},
    ).whereType<TurnFoldRowData>().single;
    expect(fold.cancelled, isTrue);
  });

  test('compaction surfaces even when folded', () {
    final state = AgentSessionState(
      turns: [
        AgentTurn(
          turnId: 't1',
          items: [
            _item('c1', 'tool_call'),
            const AgentItem(itemId: 'k1', kind: 'compaction'),
            _item('m1', 'message', role: 'assistant'),
          ],
          stopReason: 'end_turn',
        ),
      ],
    );
    final rows = deriveRows(state, expandedTurnIds: const {});
    expect(rows.whereType<CompactionRowData>(), hasLength(1));
  });

  test(
    'live compaction waits for turn end before showing completed divider',
    () {
      final live = AgentSessionState(
        turns: [
          AgentTurn(
            turnId: 't1',
            items: [const AgentItem(itemId: 'k1', kind: 'compaction')],
          ),
        ],
      );

      final liveRows = deriveRows(live, expandedTurnIds: const {});

      expect(liveRows.whereType<CompactionRowData>(), isEmpty);
      expect(liveRows.whereType<WorkingRowData>(), hasLength(1));

      final settled = AgentSessionState(
        turns: [
          AgentTurn(
            turnId: 't1',
            items: const [AgentItem(itemId: 'k1', kind: 'compaction')],
            stopReason: 'end_turn',
          ),
        ],
      );

      final settledRows = deriveRows(settled, expandedTurnIds: const {});

      expect(settledRows.whereType<CompactionRowData>(), hasLength(1));
      expect(settledRows.whereType<WorkingRowData>(), isEmpty);
    },
  );

  test('pending prompts become markers before the working row', () {
    final state = AgentSessionState(
      turns: [
        AgentTurn(turnId: 't1', items: [_item('c1', 'tool_call')]),
      ],
      pendingPermissions: const [
        AgentPermissionRequest(
          sessionId: 's',
          permissionId: 'p1',
          title: 'Run?',
          options: [],
        ),
      ],
    );
    final rows = deriveRows(state, expandedTurnIds: const {});
    final marker = rows.whereType<PromptMarkerRowData>().single;
    expect(marker.isPermission, isTrue);
    expect(rows.indexOf(marker), lessThan(rows.length - 1));
    expect(rows.last, isA<WorkingRowData>());
    expect((rows.last as WorkingRowData).waitingOnUser, isTrue);
  });

  test('unknown kinds fall back, plan/subtask map to their rows', () {
    final state = AgentSessionState(
      turns: [
        AgentTurn(
          turnId: 't1',
          items: [
            _item('p1', 'plan'),
            _item('s1', 'subtask'),
            _item('x1', 'someNewKind'),
          ],
          stopReason: 'end_turn',
        ),
      ],
    );
    final rows = deriveRows(state, expandedTurnIds: {'t1'});
    expect(rows.map((r) => r.runtimeType).toList(), [
      PlanRowData,
      SubtaskRowData,
      UnknownRowData,
    ]);
  });

  test('message rows carry each item own timestamp', () {
    final userAt = DateTime(2026, 1, 1, 9, 0, 0);
    final asstAt = DateTime(2026, 1, 1, 9, 5, 0);
    final state = AgentSessionState(
      turns: [
        AgentTurn(
          turnId: 't1',
          items: [
            _item('u1', 'message', role: 'user', text: 'hi', timestamp: userAt),
            _item(
              'm1',
              'message',
              role: 'assistant',
              text: 'yo',
              timestamp: asstAt,
            ),
          ],
          stopReason: 'end_turn',
        ),
      ],
    );
    final msgs = deriveRows(
      state,
      expandedTurnIds: {'t1'},
    ).whereType<MessageRowData>().toList();
    expect(msgs[0].isUser, isTrue);
    expect(msgs[0].timestamp, userAt);
    expect(msgs[1].isUser, isFalse);
    expect(msgs[1].timestamp, asstAt);
  });

  test('message timestamp is null when the item has none', () {
    final state = AgentSessionState(
      turns: [
        AgentTurn(
          turnId: 't1',
          items: [_item('m1', 'message', role: 'assistant', text: 'partial')],
          startedAt: DateTime(2026),
        ),
      ],
    );
    final msg = deriveRows(
      state,
      expandedTurnIds: const {},
    ).whereType<MessageRowData>().single;
    expect(msg.timestamp, isNull);
  });

  test('rowKeys are unique and stable', () {
    final state = AgentSessionState(
      turns: [
        AgentTurn(
          turnId: 't1',
          items: [
            _item('a', 'message', role: 'user'),
            _item('b', 'tool_call'),
          ],
        ),
      ],
    );
    final keys = deriveRows(
      state,
      expandedTurnIds: const {},
    ).map((r) => r.rowKey).toList();
    expect(keys.toSet().length, keys.length);
  });

  group('closing reply', () {
    List<MessageRowData> messages(AgentSessionState state) => deriveRows(
      state,
      expandedTurnIds: const {'t1'},
    ).whereType<MessageRowData>().toList();

    test("only a settled turn's closing assistant message is the reply", () {
      final items = [
        _item('u1', 'message', role: 'user', text: 'go'),
        _item('a1', 'message', role: 'assistant', text: 'looking'),
        _item('c1', 'tool_call'),
        _item('a2', 'message', role: 'assistant', text: 'done'),
      ];
      final settled = messages(_turn(items));
      expect(settled.map((m) => m.isReply), [false, false, true]);

      expect(
        messages(_turn(items, settled: false)).any((m) => m.isReply),
        isFalse,
      );

      final endsOnUser = messages(
        _turn([
          _item('a1', 'message', role: 'assistant', text: 'hm'),
          _item('u1', 'message', role: 'user', text: 'wait'),
        ]),
      );
      expect(endsOnUser.any((m) => m.isReply), isFalse);
    });

    test('the reply keeps usage and timestamp', () {
      final when = DateTime(2026, 7, 3, 12);
      final state = AgentSessionState(
        turns: [
          AgentTurn(
            turnId: 't1',
            stopReason: 'end_turn',
            items: [
              _item('u1', 'message', role: 'user', text: 'go'),
              _item(
                'a1',
                'message',
                role: 'assistant',
                text: 'done',
                timestamp: when,
              ),
            ],
          ),
        ],
        usageByTurn: {'t1': const AgentTokenUsage(totalTokens: 1200)},
      );
      final reply = messages(state).last;
      expect(reply.isReply, isTrue);
      expect(reply.usage?.totalTokens, 1200);
      expect(reply.timestamp, when);
    });
  });

  group('usage footers', () {
    AgentSessionState settledTurn({
      Map<String, AgentTokenUsage> usageByItem = const {},
      Map<String, AgentTokenUsage> usageByTurn = const {},
    }) => AgentSessionState(
      turns: [
        AgentTurn(
          turnId: 't1',
          stopReason: 'end_turn',
          items: [
            _item('u1', 'message', role: 'user', text: 'go'),
            _item('c1', 'tool_call'),
            _item('a1', 'message', role: 'assistant', text: 'done'),
          ],
        ),
      ],
      usageByItem: usageByItem,
      usageByTurn: usageByTurn,
    );

    test('turn-level usage attaches to the last assistant message', () {
      final rows = deriveRows(
        settledTurn(
          usageByTurn: {'t1': const AgentTokenUsage(totalTokens: 1200)},
        ),
        expandedTurnIds: const {'t1'},
      );
      final assistant = rows.whereType<MessageRowData>().last;
      expect(assistant.rowKey, 'msg:a1');
      expect(assistant.usage?.totalTokens, 1200);
    });

    test('item-anchored usage attaches to its assistant message', () {
      final rows = deriveRows(
        settledTurn(
          usageByItem: {'a1': const AgentTokenUsage(totalTokens: 900)},
        ),
        expandedTurnIds: const {'t1'},
      );
      final message = rows.whereType<MessageRowData>().singleWhere(
        (row) => row.rowKey == 'msg:a1',
      );
      expect(message.usage?.totalTokens, 900);
    });

    test('item-anchored footer suppresses the turn-level one', () {
      final rows = deriveRows(
        settledTurn(
          usageByItem: {'a1': const AgentTokenUsage(totalTokens: 900)},
          usageByTurn: {'t1': const AgentTokenUsage(totalTokens: 1200)},
        ),
        expandedTurnIds: const {'t1'},
      );
      final usages = rows.whereType<MessageRowData>().where(
        (row) => row.usage != null,
      );
      expect(usages.length, 1);
      expect(usages.single.usage?.totalTokens, 900);
    });

    test('folded turn keeps its turn-level footer', () {
      final rows = deriveRows(
        settledTurn(
          usageByTurn: {'t1': const AgentTokenUsage(totalTokens: 1200)},
        ),
        expandedTurnIds: const {},
      );
      final assistant = rows.whereType<MessageRowData>().last;
      expect(assistant.usage?.totalTokens, 1200);
    });

    test('folded tool-only turn keeps a standalone usage fallback', () {
      final rows = deriveRows(
        AgentSessionState(
          turns: [
            AgentTurn(
              turnId: 't1',
              stopReason: 'end_turn',
              items: [_item('c1', 'tool_call')],
            ),
          ],
          usageByTurn: {'t1': const AgentTokenUsage(totalTokens: 1200)},
        ),
        expandedTurnIds: const {},
      );

      expect(rows.first, isA<TurnFoldRowData>());
      expect(rows.last, isA<UsageRowData>());
      expect((rows.last as UsageRowData).usage.totalTokens, 1200);
    });

    test('folded item usage stays with visible anchors and never orphans', () {
      final visibleRows = deriveRows(
        settledTurn(
          usageByItem: {'a1': const AgentTokenUsage(totalTokens: 900)},
        ),
        expandedTurnIds: const {},
      );
      final visibleMessage = visibleRows.indexWhere(
        (row) => row.rowKey == 'msg:a1',
      );
      expect(
        (visibleRows[visibleMessage] as MessageRowData).usage?.totalTokens,
        900,
      );

      final hiddenRows = deriveRows(
        AgentSessionState(
          turns: [
            AgentTurn(
              turnId: 't1',
              stopReason: 'end_turn',
              items: [
                _item('u1', 'message', role: 'user', text: 'go'),
                _item(
                  'a-hidden',
                  'message',
                  role: 'assistant',
                  text: 'intermediate',
                ),
                _item('c1', 'tool_call'),
                _item('a-visible', 'message', role: 'assistant', text: 'done'),
              ],
            ),
          ],
          usageByItem: {'a-hidden': const AgentTokenUsage(totalTokens: 600)},
          usageByTurn: {'t1': const AgentTokenUsage(totalTokens: 1200)},
        ),
        expandedTurnIds: const {},
      );
      expect(hiddenRows.any((row) => row.rowKey == 'msg:a-hidden'), isFalse);
      final visibleAssistant = hiddenRows
          .whereType<MessageRowData>()
          .singleWhere((row) => row.rowKey == 'msg:a-visible');
      expect(visibleAssistant.usage?.totalTokens, 1200);
    });

    test('streaming (unsettled) turn shows no footer', () {
      final state = AgentSessionState(
        turns: [
          AgentTurn(
            turnId: 't1',
            items: [_item('a1', 'message', role: 'assistant', text: 'hi')],
          ),
        ],
        usageByTurn: {'t1': const AgentTokenUsage(totalTokens: 1200)},
      );
      final rows = deriveRows(state, expandedTurnIds: const {});
      expect(
        rows.whereType<MessageRowData>().where((row) => row.usage != null),
        isEmpty,
      );
    });
  });

  group('TranscriptRowCache', () {
    test('a row cache reuses the rows of a turn that did not change', () {
      final a = AgentTurn(
        turnId: 'A',
        items: [
          _item('u1', 'message', role: 'user', text: 'go'),
          _item('c1', 'tool_call'),
          _item('m1', 'message', role: 'assistant', text: 'done'),
        ],
        stopReason: 'end_turn',
      );
      final b = AgentTurn(
        turnId: 'B',
        items: [_item('u2', 'message', role: 'user', text: 'more')],
      );
      final b2 = AgentTurn(
        turnId: 'B',
        items: [
          ...b.items,
          _item('m2', 'message', role: 'assistant', text: 'working'),
        ],
      );
      final cache = TranscriptRowCache();

      final rows1 = cache.derive(
        AgentSessionState(turns: [a, b]),
        expandedTurnIds: const {},
      );
      final rows2 = cache.derive(
        AgentSessionState(turns: [a, b2]),
        expandedTurnIds: const {},
      );
      // Usage that lands on another turn must not invalidate this one.
      final rows3 = cache.derive(
        AgentSessionState(
          turns: [a, b2],
          usageByTurn: {'B': const AgentTokenUsage(totalTokens: 1)},
          usageByItem: {'m2': const AgentTokenUsage(totalTokens: 2)},
        ),
        expandedTurnIds: const {},
      );

      for (var i = 0; i < 3; i++) {
        expect(identical(rows1[i], rows2[i]), isTrue);
        expect(identical(rows1[i], rows3[i]), isTrue);
      }
    });

    test(
      'a row cache matches a fresh derive as a session streams, settles and unfolds',
      () {
        final cache = TranscriptRowCache();
        final expanded = <String>{};
        void check(AgentSessionState s) {
          expect(
            cache.derive(s, expandedTurnIds: expanded).map(_describe).toList(),
            deriveRows(s, expandedTurnIds: expanded).map(_describe).toList(),
          );
        }

        final user = _item('u1', 'message', role: 'user', text: 'go');
        final reasoning = _item('r1', 'reasoning', text: 'hmm');
        final tool = _item('c1', 'tool_call');
        final answer = _item('m1', 'message', role: 'assistant', text: 'done');

        check(
          AgentSessionState(
            turns: [
              AgentTurn(turnId: 't1', items: [user]),
            ],
          ),
        );
        final openAll = AgentTurn(
          turnId: 't1',
          items: [user, reasoning, tool, answer],
        );
        check(AgentSessionState(turns: [openAll]));
        final settled = AgentTurn(
          turnId: 't1',
          items: openAll.items,
          stopReason: 'end_turn',
          startedAt: DateTime(2026, 1, 1, 0, 0, 0),
          endedAt: DateTime(2026, 1, 1, 0, 1, 0),
        );
        final settledState = AgentSessionState(turns: [settled]);
        check(settledState);
        expanded.add('t1');
        check(settledState);
        final withItemUsage = AgentSessionState(
          turns: [settled],
          usageByItem: {'m1': const AgentTokenUsage(totalTokens: 5)},
        );
        check(withItemUsage);
        final withTurnUsage = AgentSessionState(
          turns: [settled],
          usageByItem: {'m1': const AgentTokenUsage(totalTokens: 5)},
          usageByTurn: {'t1': const AgentTokenUsage(totalTokens: 9)},
        );
        check(withTurnUsage);
        expanded.remove('t1');
        check(withTurnUsage);
        final next = AgentTurn(
          turnId: 't2',
          items: [_item('u2', 'message', role: 'user', text: 'again')],
        );
        check(AgentSessionState(turns: [settled, next]));
        final failed = AgentTurn(
          turnId: 't2',
          items: next.items,
          stopReason: 'error',
          error: const AgentError(
            category: 'unknown',
            message: 'boom',
            retryable: false,
          ),
        );
        final failedState = AgentSessionState(turns: [settled, failed]);
        check(failedState);
        check(
          AgentSessionState(
            turns: [settled, failed],
            pendingPermissions: const [
              AgentPermissionRequest(
                sessionId: 's',
                permissionId: 'p1',
                title: 'Run?',
                options: [],
              ),
            ],
          ),
        );
        check(
          AgentSessionState(
            turns: [
              AgentTurn(
                turnId: 't9',
                items: settled.items,
                stopReason: 'end_turn',
              ),
              failed,
            ],
          ),
        );
      },
    );
  });
}

String _describe(TranscriptRow r) {
  final id = identityHashCode;
  return switch (r) {
    MessageRowData() =>
      'Message ${r.rowKey} item=${id(r.item)} turn=${r.turnId} user=${r.isUser} '
          'ts=${r.timestamp} usage=${r.usage == null ? null : id(r.usage)}',
    ReasoningRowData() =>
      'Reasoning ${r.rowKey} item=${id(r.item)} streaming=${r.isStreaming} '
          'nested=${r.nested}',
    ToolCallRowData() =>
      'Tool ${r.rowKey} item=${id(r.item)} nested=${r.nested}',
    ExploreGroupRowData() =>
      'Explore ${r.rowKey} live=${r.live} '
          'expanded=${r.expanded} items=${r.items.map(id).join(',')}',
    PlanRowData() => 'Plan ${r.rowKey} item=${id(r.item)}',
    SubtaskRowData() => 'Subtask ${r.rowKey} item=${id(r.item)}',
    CompactionRowData() => 'Compaction ${r.rowKey} item=${id(r.item)}',
    UnknownRowData() => 'Unknown ${r.rowKey} item=${id(r.item)}',
    TurnFoldRowData() =>
      'Fold ${r.rowKey} hidden=${r.hiddenCount} err=${r.hasError} '
          'cancelled=${r.cancelled} duration=${r.duration}',
    WorkingRowData() =>
      'Working ${r.rowKey} turn=${r.turnId} started=${r.startedAt} '
          'waiting=${r.waitingOnUser}',
    ErrorRowData() =>
      'Error ${r.rowKey} turn=${r.turnId} error=${id(r.error)}',
    PromptMarkerRowData() =>
      'Prompt ${r.rowKey} id=${r.id} permission=${r.isPermission}',
    UsageRowData() =>
      'Usage ${r.rowKey} anchor=${r.anchorKey} usage=${id(r.usage)}',
    ExtensionRowData() => 'Extension ${r.rowKey} payload=${id(r.payload)}',
  };
}
