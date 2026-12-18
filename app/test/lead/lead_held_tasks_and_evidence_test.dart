import 'dart:convert';
import 'dart:typed_data';

import 'package:antgrid/lead/lead_evidence.dart';
import 'package:antgrid/lead/lead_strings.dart';
import 'package:antgrid/lead/lead_ui_api.dart';
import 'package:antgrid/models/lead_open_cards.dart';
import 'package:antgrid/models/lead_state.dart';
import 'package:antgrid/services/lead_service.dart' show LeadActionKind;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/toast_host.dart';
import 'lead_fixtures.dart';

Map<String, dynamic> _frame({
  List<Map<String, dynamic>> tasks = const [],
  List<Map<String, dynamic>> approvals = const [],
  List<Map<String, dynamic>> needsYou = const [],
  Map<String, dynamic>? lead,
}) => {
  ...leadStateFrame(tasks),
  'approvals': approvals,
  'needsYou': needsYou,
  'lead': ?lead,
};

Map<String, dynamic> _task(String id, {Map<String, dynamic> extra = const {}}) =>
    {...leadTaskSummary(id), ...extra};

Map<String, dynamic> _approval(
  String id, {
  String? taskId,
  String? goalId,
  String state = 'open',
  int createdAt = 100,
}) => {
  'id': id,
  'taskId': taskId,
  'goalId': goalId,
  'kind': 'command',
  'command': 'rm -rf build',
  'createdAt': createdAt,
  'state': state,
};

Map<String, dynamic> _needsYou(
  String id, {
  String kind = 'no_proof',
  String? taskId,
  String? goalId,
  int since = 100,
  String waitsOn = 'user',
  int? resolvedAt,
  String? approvalId,
  Map<String, dynamic>? question,
}) => {
  'id': id,
  'kind': kind,
  'taskId': taskId,
  'goalId': goalId,
  'since': since,
  'waitsOn': waitsOn,
  'resolvedAt': resolvedAt,
  'approvalId': approvalId,
  'question': question,
};

void main() {
  group('wire parsing', () {
    test('a started task reads folder, link and waitingOn, and tolerates absence', () {
      final bare = LeadTaskModel.fromJson(_task('t1'))!;
      expect(bare.noBranch, isFalse);
      expect(bare.link, isNull);
      expect(bare.waitingOn, isNull);

      final t = LeadTaskModel.fromJson(
        _task(
          't1',
          extra: {
            'state': 'paused',
            'noBranch': true,
            'waitingOn': 'the design review',
            'link': {'url': 'https://tracker.example/i/9', 'label': 'ENG-9'},
          },
        ),
      )!;
      expect(t.noBranch, isTrue);
      expect(t.waitingOn, 'the design review');
      expect(t.link, const LeadTodoLink(url: 'https://tracker.example/i/9', label: 'ENG-9'));
    });

    test('a draft carries the folder flag and its to-do link', () {
      final t = LeadTaskModel.fromJson({
        ...leadDraftDetail('d1'),
        'noBranch': true,
        'todos': {
          'source': 'lead',
          'link': {'url': 'https://tracker.example/i/3'},
        },
      })!;
      expect(t.noBranch, isTrue);
      expect(t.link!.url, 'https://tracker.example/i/3');
      expect(t.draft!.link!.label, isNull);
    });

    test('goals read needsEvidence, evidenceCount and the evidence list', () {
      final summary = LeadGoalModel.fromJson({
        ...leadGoalSummary('1'),
        'needsEvidence': true,
        'evidenceCount': 2,
      })!;
      expect(summary.needsEvidence, isTrue);
      expect(summary.evidenceCount, 2);
      expect(summary.evidence, isEmpty);

      final full = LeadGoalModel.fromJson({
        ...leadFullGoal('1'),
        'fromIssue': true,
        'evidence': [
          {
            'id': 'ev-12345678',
            'name': 'run.log',
            'cited': 'out/run.log',
            'bytes': 2048,
            'mediaType': 'text/plain',
            'at': 5,
          },
          {'bad': true},
        ],
      })!;
      expect(full.fromIssue, isTrue);
      expect(full.evidence.single.name, 'run.log');
      expect(full.evidence.single.cited, 'out/run.log');
      expect(full.evidenceCount, 1);
      expect(LeadGoalModel.fromJson(leadFullGoal('2'))!.evidenceCount, 0);
    });

    test('items, plan items and plan headers read links and the source kind', () {
      final item = LeadTodoItemModel.fromJson({
        'id': 'i1',
        'title': 'Fix',
        'short': 'Fix',
        'position': 1,
        'source': 'lead',
        'link': {'url': 'https://tracker.example/i/1'},
      })!;
      expect(item.link!.url, 'https://tracker.example/i/1');
      expect(
        LeadTodoItemModel.fromJson({
          'id': 'i1',
          'title': 'Fix',
          'short': 'Fix',
          'position': 1,
          'source': 'lead',
          'link': {'url': ''},
        })!.link,
        isNull,
      );

      final header = LeadPlanHeaderModel.fromJson({
        'id': 'p1',
        'at': 1,
        'status': 'waiting',
        'sourceLabel': 'Linear',
        'sourceKind': 'tracker',
      })!;
      expect(header.sourceKind, LeadPlanSourceKind.tracker);
      expect(leadPlanSourceName(header), 'Linear');
      final chat = LeadPlanHeaderModel.fromJson({
        'id': 'p2',
        'at': 1,
        'status': 'waiting',
        'sourceLabel': 'Chat',
        'sourceKind': 'chat',
      })!;
      expect(leadPlanSourceName(chat), isNull);

      final plan = LeadPlanModel.fromJson({
        'id': 'p1',
        'at': 1,
        'status': 'waiting',
        'source': {'kind': 'tracker', 'name': 'Linear'},
        'items': [
          {
            'title': 'A',
            'short': 'A',
            'after': <int>[],
            'goals': <Object>[],
            'link': {'url': 'https://tracker.example/i/7', 'label': 'ENG-7'},
          },
        ],
      })!;
      expect(plan.source!.isTracker, isTrue);
      expect(plan.source!.trackerName, 'Linear');
      expect(plan.items.single.link!.label, 'ENG-7');
    });

    test('the orchestrator run reads quiet pushes and tolerates their absence', () {
      Map<String, dynamic> lead(Object? quiet) => {
        'sessionId': 's',
        'tool': 'claude',
        'status': 'running',
        'concurrency': 2,
        'quietPushes': ?quiet,
      };
      final none = LeadRunModel.fromJson(lead(null))!;
      expect(none.quietPushes, isEmpty);
      expect(none.notifies(LeadQuietPushKind.done), isTrue);

      final muted = LeadRunModel.fromJson(lead(['done', 'needs_you', 7]))!;
      expect(muted.quietPushes, {LeadQuietPushKind.done});
      expect(muted.notifies(LeadQuietPushKind.done), isFalse);
      expect(muted.notifies(LeadQuietPushKind.workerExited), isTrue);
    });

    test('an orchestrator-scope decision is its own list', () {
      final s = LeadStateModel.fromJson({
        ...leadStateFrame([_task('t1')]),
        'decisions': [
          {
            'id': 'd1',
            'text': 'No pings for finished tasks',
            'scope': 'lead',
            'taskId': null,
            'state': 'live',
            'at': 5,
          },
          {
            'id': 'd2',
            'text': 'Use tabs',
            'scope': 'project',
            'state': 'live',
            'at': 6,
          },
        ],
      })!;
      expect(s.leadLive.map((d) => d.id), ['d1']);
      expect(s.projectLive.map((d) => d.id), ['d2']);
      expect(s.leadEnded, isEmpty);
    });
  });

  group('open cards', () {
    test('groups by task, newest first, with one line on what each holds up', () {
      final state = LeadStateModel.fromJson(
        _frame(
          tasks: [
            _task(
              't1',
              extra: {
                'goals': [leadGoalSummary('g1')],
              },
            ),
            _task('t2'),
          ],
          approvals: [
            _approval('a1', taskId: 't1', goalId: 'g1', createdAt: 300),
            _approval('a2', taskId: 't2', createdAt: 200),
            _approval('gone', taskId: 't2', state: 'denied'),
          ],
          needsYou: [
            _needsYou('n1', taskId: 't1', since: 100),
            _needsYou('held', taskId: 't1', kind: 'worker_question', waitsOn: 'lead'),
            _needsYou('done', taskId: 't1', resolvedAt: 9),
            _needsYou('stop', kind: 'lead_stopped', since: 400),
          ],
        ),
      )!;
      final groups = leadOpenCards(state);
      expect(groups.map((g) => g.taskId), [null, 't1', 't2']);
      expect(leadOpenCardCount(groups), 4);

      final t1 = groups[1];
      expect(t1.cards.map((c) => c.key), ['approval:a1', 'needs_you:n1']);
      expect(leadOpenCardHolds(t1.cards[0]), 'Holds up the goal “Goal g1”');
      expect(leadOpenCardHolds(t1.cards[1]), 'Holds up this task');
      expect(leadOpenCardHolds(groups[2].cards.single), 'Holds up this task');
      expect(leadOpenCardHolds(groups[0].cards.single), 'Holds up the orchestrator');
      expect(leadOpenGroupTitle(groups[0]), 'The orchestrator');
      expect(leadOpenGroupTitle(t1), 'Task t1');
    });

    test('a question about no task says only dependent work waits', () {
      const question = LeadOpenCard(
        kind: LeadOpenCardKind.leadQuestion,
        needsYouKind: LeadNeedsYouKind.leadQuestion,
        since: 1,
        holds: LeadHolds.lead,
      );
      expect(leadOpenCardHolds(question), 'Only the work that depends on it waits');
    });

    test('an approval its needs-you row mirrors is one card with the approval key', () {
      final state = LeadStateModel.fromJson(
        _frame(
          tasks: [_task('t1')],
          approvals: [_approval('a1', taskId: 't1')],
          needsYou: [
            _needsYou('n1', kind: 'approval', taskId: 't1', approvalId: 'a1'),
          ],
        ),
      )!;
      final cards = leadOpenCards(state).single.cards;
      expect(cards, hasLength(1));
      expect(cards.single.kind, LeadOpenCardKind.approval);
      expect(cards.single.key, 'approval:a1');
    });

    test('nothing open gives no groups', () {
      expect(leadOpenCards(LeadStateModel.fromJson(_frame())!), isEmpty);
    });

    test('a question uses its own words and a kind without any gets fallback wording', () {
      final state = LeadStateModel.fromJson(
        _frame(
          tasks: [_task('t1')],
          needsYou: [
            _needsYou(
              'q1',
              kind: 'worker_question',
              taskId: 't1',
              question: {
                'questionId': 'x',
                'kind': 'choice',
                'prompt': 'Which   database?',
              },
            ),
            _needsYou('n2', taskId: 't1', since: 50),
          ],
        ),
      )!;
      final cards = leadOpenCards(state).single.cards;
      expect(leadOpenCardPrompt(cards[0]), 'Which database?');
      expect(leadOpenCardPrompt(cards[1]), 'A goal was marked done without proof.');
    });
  });

  group('evidence', () {
    Map<String, Object?> reply(
      List<int> bytes, {
      required bool eof,
      String name = 'run.log',
      String mediaType = 'text/plain',
    }) => {
      'name': name,
      'mediaType': mediaType,
      'size': 0,
      'offset': 0,
      'data': base64Encode(bytes),
      'eof': eof,
    };

    test('chunks are joined by following eof and the offset', () async {
      final sent = <Map<String, Object?>>[];
      final replies = [
        reply(utf8.encode('hello '), eof: false),
        reply(utf8.encode('world'), eof: true),
      ];
      final fetched = await fetchLeadEvidence(
        (a) async {
          sent.add(a);
          return LeadOk(replies.removeAt(0));
        },
        taskId: 't1',
        goalId: 'g1',
        evidenceId: 'ev-12345678',
      );
      expect(sent[0], {
        'kind': LeadActionKind.getEvidence,
        'taskId': 't1',
        'goalId': 'g1',
        'evidenceId': 'ev-12345678',
      });
      expect(sent[1]['offset'], 6);
      final c = fetched.content!;
      expect(c.content, 'hello world');
      expect(c.path, 'run.log');
      expect(c.encoding, 'utf8');
      expect(c.size, 11);
      expect(c.utf8Valid, isTrue);
    });

    test('a fetch whose viewer is gone stops asking for more chunks', () async {
      var sent = 0;
      var cancelled = false;
      final fetched = await fetchLeadEvidence(
        (_) async {
          sent++;
          cancelled = true;
          return LeadOk(reply(utf8.encode('part'), eof: false));
        },
        taskId: 't',
        goalId: 'g',
        evidenceId: 'ev-12345678',
        isCancelled: () => cancelled,
      );
      expect(sent, 1);
      expect(fetched.ok, isFalse);
    });

    test('an image or pdf is base64 with its media type for the viewer router', () async {
      final bytes = [137, 80, 78, 71, 0, 1, 2];
      final fetched = await fetchLeadEvidence(
        (_) async => LeadOk(
          reply(bytes, eof: true, name: 'shot.png', mediaType: 'image/png'),
        ),
        taskId: 't',
        goalId: 'g',
        evidenceId: 'ev-12345678',
      );
      final c = fetched.content!;
      expect(c.encoding, 'base64');
      expect(c.mimeType, 'image/png');
      expect(base64Decode(c.content!), bytes);
      expect(c.size, bytes.length);
    });

    test('text that is not valid utf-8 falls back to bytes', () {
      final c = leadEvidenceFileContent(
        name: 'out.log',
        mediaType: 'text/plain',
        bytes: Uint8List.fromList([0xff, 0xfe, 0x41]),
      );
      expect(c.encoding, 'base64');
      expect(c.utf8Valid, isNull);
    });

    test('a refusal comes back with its words, and a stalled chunk fails', () async {
      final refused = await fetchLeadEvidence(
        (_) async => const LeadRefused('EVIDENCE_NOT_FOUND'),
        taskId: 't',
        goalId: 'g',
        evidenceId: 'ev-12345678',
      );
      expect(refused.ok, isFalse);
      expect(leadEvidenceErrorText(refused), kLeadEvidenceNotFound);

      final stalled = await fetchLeadEvidence(
        (_) async => LeadOk(reply(const [], eof: false)),
        taskId: 't',
        goalId: 'g',
        evidenceId: 'ev-12345678',
      );
      expect(stalled.ok, isFalse);

      final down = await fetchLeadEvidence(
        (_) async => const LeadUnreachable(),
        taskId: 't',
        goalId: 'g',
        evidenceId: 'ev-12345678',
      );
      expect(leadEvidenceErrorText(down), kLeadCouldNotReach);
    });

    test('an empty file still resolves', () async {
      final fetched = await fetchLeadEvidence(
        (_) async => LeadOk(reply(const [], eof: true, name: 'empty.txt')),
        taskId: 't',
        goalId: 'g',
        evidenceId: 'ev-12345678',
      );
      expect(fetched.content!.content, '');
      expect(fetched.content!.size, 0);
    });

    test('rows read name and size', () {
      expect(
        leadEvidenceRow(
          const LeadEvidenceModel(id: 'e', name: 'run.log', bytes: 2048),
        ),
        'run.log · 2.0 KB',
      );
    });
  });

  group('strings', () {
    test('every evidence and folder code has its own words', () {
      for (final code in const [
        'EVIDENCE_REQUIRED',
        'EVIDENCE_NOT_IN_REPORT',
        'EVIDENCE_NOT_ALLOWED',
        'EVIDENCE_NOT_FOUND',
        'EVIDENCE_TOO_LARGE',
        'NO_BRANCH_TASK',
      ]) {
        expect(leadErrorText(code), isNot(kLeadRequestRefused), reason: code);
      }
    });

    test('a link reads its label, else its host', () {
      expect(
        leadTodoLinkText(const LeadTodoLink(url: 'https://t.example/i/1', label: 'ENG-1')),
        'ENG-1',
      );
      expect(
        leadTodoLinkText(const LeadTodoLink(url: 'https://t.example/i/1')),
        't.example',
      );
    });

    test('waitingOn text is collapsed, cut and dropped when blank', () {
      expect(leadWaitingOnText('  the   review '), 'the review');
      expect(leadWaitingOnText('   '), isNull);
      expect(leadWaitingOnText(null), isNull);
      expect(leadWaitingOnText('x' * 300)!.length, kLeadWaitingOnMax);
    });
  });

  group('actions', () {
    Future<void> pump(
      WidgetTester tester,
      List<Map<String, Object?>> sent,
      Future<void> Function(LeadActions a) run,
    ) async {
      late LeadActions actions;
      await tester.pumpWidget(
        ProviderScope(
          overrides: leadTestOverrides(sentLog: sent),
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
    }

    testWidgets('pauseTask sends the reason only when there is one', (tester) async {
      final sent = <Map<String, Object?>>[];
      await pump(tester, sent, (a) async {
        await a.pauseTask('t1', waitingOn: '  the  review ');
        await a.pauseTask('t2', waitingOn: '  ');
        await a.pauseTask('t3');
      });
      expect(sent[0], {
        'kind': LeadActionKind.pauseTask,
        'taskId': 't1',
        'waitingOn': 'the review',
      });
      expect(sent[1], {'kind': LeadActionKind.pauseTask, 'taskId': 't2'});
      expect(sent[2], {'kind': LeadActionKind.pauseTask, 'taskId': 't3'});
    });

    testWidgets('cancelWake and setQuietPushes send their wire shapes', (tester) async {
      final sent = <Map<String, Object?>>[];
      await pump(tester, sent, (a) async {
        await a.cancelWake('t1');
        await a.setQuietPushes({
          LeadQuietPushKind.workerExited,
          LeadQuietPushKind.done,
        });
        await a.setQuietPushes({});
      });
      expect(sent[0], {'kind': LeadActionKind.cancelWake, 'taskId': 't1'});
      expect(sent[1], {
        'kind': LeadActionKind.setQuietPushes,
        'kinds': ['done', 'worker_exited'],
      });
      expect(sent[2], {'kind': LeadActionKind.setQuietPushes, 'kinds': <String>[]});
    });
  });
}
