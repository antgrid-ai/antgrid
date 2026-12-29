import 'package:antgrid/models/lead_open_cards.dart';
import 'package:antgrid/models/lead_state.dart';
import 'package:antgrid/models/lead_tasks_view.dart';
import 'package:flutter_test/flutter_test.dart';

import '../lead/lead_fixtures.dart';

LeadTaskModel task(LeadStateModel s, String id) => s.taskById(id)!;

void main() {
  group('leadTaskGroupOf', () {
    test('maps each state to its group', () {
      final s = leadTasksViewFixture();
      expect(leadTaskGroupOf(task(s, 't-need1')), LeadTaskGroup.needsYou);
      expect(leadTaskGroupOf(task(s, 't-work')), LeadTaskGroup.working);
      expect(leadTaskGroupOf(task(s, 't-slot')), LeadTaskGroup.waiting);
      expect(leadTaskGroupOf(task(s, 't-pdecl')), LeadTaskGroup.waiting);
      expect(leadTaskGroupOf(task(s, 't-done')), LeadTaskGroup.ready);
    });

    test('in_control is working, cancelled is closed', () {
      final s = leadStateFixture(
        tasks: [
          leadTaskJson('a', state: 'in_control'),
          leadTaskJson('b', state: 'cancelled', order: 2),
        ],
      );
      expect(leadTaskGroupOf(task(s, 'a')), LeadTaskGroup.working);
      expect(leadTaskGroupOf(task(s, 'b')), LeadTaskGroup.closed);
    });

    test('a finished task the user must answer on stays under Needs you', () {
      final s = leadStateFixture(
        tasks: [
          leadTaskJson('a', state: 'done', needsYouIds: ['ny1']),
        ],
      );
      expect(leadTaskGroupOf(task(s, 'a')), LeadTaskGroup.needsYou);
      expect(leadTasksView(s).toReview, 0);
    });

    test('a draft and an unknown state have no group', () {
      final s = leadStateFixture(
        tasks: [
          leadDraftJson(id: 'd'),
          leadTaskJson('u', state: 'mystery', order: 2),
        ],
      );
      expect(leadTaskGroupOf(task(s, 'd')), isNull);
      expect(leadTaskGroupOf(task(s, 'u')), isNull);
      expect(leadTasksView(s).hasOpenWork, isFalse);
    });
  });

  group('leadWaitReason', () {
    test('queued with every slot taken names the usage', () {
      final s = leadTasksViewFixture();
      final r = leadWaitReason(s, task(s, 't-slot'));
      expect(r, isA<LeadWaitSlot>());
      expect((r as LeadWaitSlot).used, 3);
      expect(r.limit, 3);
    });

    test('queued behind an unfinished dependency names it', () {
      final s = leadTasksViewFixture();
      final r = leadWaitReason(s, task(s, 't-dep'));
      expect(r, isA<LeadWaitTask>());
      expect((r as LeadWaitTask).taskId, 't-work');
      expect(r.title, 'Task t-work');
    });

    test('a finished dependency no longer holds the task', () {
      final s = leadStateFixture(
        lead: leadRunJson(slotsUsed: 1),
        tasks: [
          leadTaskJson('a', state: 'done', order: 1),
          leadTaskJson('b', state: 'queued', order: 2, afterTaskIds: ['a']),
        ],
      );
      expect(leadWaitReason(s, task(s, 'b')), isA<LeadWaitSlot>());
    });

    test('queued with the orchestrator paused says so', () {
      final s = leadStateFixture(
        lead: leadRunJson(status: 'paused'),
        tasks: [leadTaskJson('q', state: 'queued')],
      );
      expect(
        leadWaitReason(s, task(s, 'q')),
        isA<LeadWaitOrchestratorPaused>(),
      );
    });

    test('paused on a named task, on declared text, or on nothing', () {
      final s = leadTasksViewFixture();
      final named = leadWaitReason(s, task(s, 't-pwait'));
      expect((named as LeadWaitTask).taskId, 't-work');
      final declared = leadWaitReason(s, task(s, 't-pdecl'));
      expect((declared as LeadWaitDeclared).text, 'a design call');

      final bare = leadStateFixture(
        tasks: [leadTaskJson('p', state: 'paused')],
      );
      expect(leadWaitReason(bare, task(bare, 'p')), isA<LeadWaitPaused>());
    });

    test('a waited-for task that is not in the frame falls back to the text', () {
      final s = leadStateFixture(
        tasks: [
          leadTaskJson(
            'p',
            state: 'paused',
            waitingOn: 'the vendor',
            waitingOnTaskId: 'gone',
          ),
        ],
      );
      expect(leadWaitReason(s, task(s, 'p')), isA<LeadWaitDeclared>());
    });

    test('a wait on a cancelled task says so, queued or paused', () {
      final s = leadStateFixture(
        lead: leadRunJson(slotsUsed: 1),
        tasks: [
          leadTaskJson('live'),
          leadTaskJson('dead', title: 'Dead one', state: 'cancelled'),
          leadTaskJson('q', state: 'queued', afterTaskIds: ['live', 'dead']),
          leadTaskJson('p', state: 'paused', waitingOnTaskId: 'dead'),
        ],
      );
      for (final id in ['q', 'p']) {
        final r = leadWaitReason(s, task(s, id));
        expect((r as LeadWaitTaskGone).title, 'Dead one', reason: id);
      }
    });

    test('a dependency missing from the frame holds the task only while a '
        'slot is free', () {
      LeadWaitReason? reason(int used) {
        final s = leadStateFixture(
          lead: leadRunJson(slotsUsed: used),
          tasks: [
            leadTaskJson('q', state: 'queued', afterTaskIds: ['closed']),
          ],
        );
        return leadWaitReason(s, task(s, 'q'));
      }

      expect((reason(1) as LeadWaitTaskGone).title, isNull);
      expect(reason(3), isA<LeadWaitSlot>());
    });

    test('the bridge naming a dead wait beats what the frame can show', () {
      final s = leadStateFixture(
        lead: leadRunJson(slotsUsed: 3),
        tasks: [
          {
            ...leadTaskJson(
              'p',
              state: 'paused',
              waitingOn: 'the API task',
              waitingOnTaskId: 'gone',
            ),
            'waitGone': {'title': 'API task'},
          },
          {
            ...leadTaskJson('q', state: 'queued', afterTaskIds: ['gone']),
            'waitGone': <String, dynamic>{},
          },
          // Left over from before it started; a running task waits on nothing.
          {...leadTaskJson('w'), 'waitGone': <String, dynamic>{}},
        ],
      );
      expect(
        (leadWaitReason(s, task(s, 'p')) as LeadWaitTaskGone).title,
        'API task',
      );
      expect(
        (leadWaitReason(s, task(s, 'q')) as LeadWaitTaskGone).title,
        isNull,
      );
      expect(leadWaitReason(s, task(s, 'w')), isNull);
    });

    test('a task that is not waiting has no reason', () {
      final s = leadTasksViewFixture();
      for (final id in ['t-need1', 't-work', 't-done']) {
        expect(leadWaitReason(s, task(s, id)), isNull, reason: id);
      }
    });
  });

  group('leadTasksView', () {
    test('groups in task order and counts them', () {
      final v = leadTasksView(leadTasksViewFixture());
      expect([for (final t in v.groups[LeadTaskGroup.needsYou]!) t.id], [
        't-need1',
        't-need2',
      ]);
      expect(v.working, 1);
      expect(v.waiting, 4);
      expect(v.toReview, 1);
      expect(v.count(LeadTaskGroup.closed), 0);
      expect(v.hasOpenWork, isTrue);
    });

    test('finished tasks list the newest first, cancelled ones apart', () {
      final s = leadStateFixture(
        tasks: [
          leadTaskJson('d1', state: 'done', order: 1, finishedAt: 100),
          leadTaskJson('c1', state: 'cancelled', order: 2, finishedAt: 150),
          leadTaskJson('d2', state: 'done', order: 3, finishedAt: 200),
          leadTaskJson('c2', state: 'cancelled', order: 4, finishedAt: 250),
        ],
      );
      final groups = leadTasksView(s).groups;
      expect([for (final t in groups[LeadTaskGroup.ready]!) t.id], ['d2', 'd1']);
      expect([for (final t in groups[LeadTaskGroup.closed]!) t.id], ['c2', 'c1']);
    });

    test('answered tasks are research, newest first, never to review', () {
      final v = leadTasksView(
        leadStateFixture(
          approvals: const [],
          needsYou: const [],
          tasks: [
            for (final (id, at) in [('a1', 100), ('a2', 200)])
              leadTaskJson(
                id,
                state: 'done',
                noBranch: true,
                finishedAt: at,
                answeredAt: at,
              ),
            // Accepted without a kept answer.
            leadTaskJson('r', state: 'done', noBranch: true, finishedAt: 300),
            leadTaskJson(
              'q',
              state: 'done',
              noBranch: true,
              answeredAt: 5,
              needsYouIds: ['ny'],
            ),
            leadTaskJson('again', noBranch: true, answeredAt: 5),
            // A kept report does not take a branch task out of review.
            leadTaskJson('b', state: 'done', finishedAt: 50, answeredAt: 50),
          ],
        ),
      );
      List<String> ids(LeadTaskGroup g) => [for (final t in v.groups[g]!) t.id];
      expect(ids(LeadTaskGroup.research), ['a2', 'a1']);
      expect(ids(LeadTaskGroup.ready), ['r', 'b']);
      expect(ids(LeadTaskGroup.needsYou), ['q']);
      expect(ids(LeadTaskGroup.working), ['again']);
      expect((v.toReview, v.answered), (2, 2));
      expect(
        LeadTaskGroup.research.index,
        LeadTaskGroup.ready.index + 1,
      );
    });

    test('the closed count adds the record, and a row the frame still has '
        'shows once', () {
      LeadStateModel s(int? count) => leadStateFixture(
        doneCount: count,
        tasks: [leadTaskJson('c', state: 'cancelled')],
      );
      expect(leadTasksView(s(null)).count(LeadTaskGroup.closed), 1);
      expect(leadTasksView(s(12)).count(LeadTaskGroup.closed), 13);
      final rows = [
        for (final id in ['c', 'old'])
          LeadDoneRecord.fromJson(leadDoneRecordJson(id))!,
      ];
      expect([for (final r in leadDoneRowsToShow(s(2), rows)) r.id], ['old']);
    });

    test('the to-do groups count from the to-do list', () {
      final v = leadTasksView(
        leadStateFixture(
          tasks: const [],
          todos: leadTodosJson(
            items: [
              leadTodoItemJson('a', position: 1),
              leadTodoItemJson('b', position: 2),
              leadTodoItemJson('s', suggested: true),
            ],
            dropped: [
              {'id': 'x', 'title': 'Old', 'at': 1, 'by': 'user'},
            ],
            droppedCount: 7,
            leftOut: [
              {'id': 'l', 'text': 'logo', 'why': 'vague', 'at': 1},
            ],
          ),
        ),
      );
      expect(v.count(LeadTaskGroup.upNext), 2);
      expect(v.count(LeadTaskGroup.suggested), 1);
      expect(v.count(LeadTaskGroup.dropped), 8);
      expect(v.groups[LeadTaskGroup.upNext], isEmpty);
      expect(v.hasOpenWork, isFalse, reason: 'a to-do is not open work');
    });

    test('needs-you counts cards, not tasks, and waiting is never added', () {
      final s = leadTasksViewFixture();
      final v = leadTasksView(s);
      expect(v.needsYouCards, leadOpenCardCount(s));
      expect(v.needsYouCards, 2);

      final waitingOnly = leadStateFixture(
        approvals: const [],
        needsYou: const [],
        tasks: [leadTaskJson('q', state: 'queued')],
      );
      final w = leadTasksView(waitingOnly);
      expect(w.needsYouCards, 0);
      expect(w.waiting, 1);
      expect(w.hasOpenWork, isTrue);
    });

    test('only closed work is not open work', () {
      final s = leadStateFixture(
        approvals: const [],
        needsYou: const [],
        tasks: [leadTaskJson('d', state: 'done', finishedAt: 5)],
      );
      expect(leadTasksView(s).hasOpenWork, isFalse);
    });
  });

  group('leadWorkerForTask', () {
    test('prefers a running worker, else any, else null', () {
      final s = leadStateFixture(
        tasks: [leadTaskJson('t1'), leadTaskJson('t2', order: 2)],
        workers: [
          leadWorkerJson(sessionId: 'stopped', taskId: 't1', running: false),
          leadWorkerJson(sessionId: 'live', taskId: 't1'),
          leadWorkerJson(sessionId: 'only', taskId: 't2', running: false),
        ],
      );
      expect(leadWorkerForTask(s, 't1')!.sessionId, 'live');
      expect(leadWorkerForTask(s, 't2')!.sessionId, 'only');
      expect(leadWorkerForTask(s, 'nope'), isNull);
    });
  });
}
