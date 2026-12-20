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
      expect(leadTaskGroupOf(task(s, 't-done')), LeadTaskGroup.closed);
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
      expect(v.count(LeadTaskGroup.closed), 1);
      expect(v.hasOpenWork, isTrue);
    });

    test('closed tasks list the newest finished first', () {
      final s = leadStateFixture(
        tasks: [
          leadTaskJson('old', state: 'done', order: 1, finishedAt: 100),
          leadTaskJson('new', state: 'cancelled', order: 2, finishedAt: 200),
        ],
      );
      expect(
        [for (final t in leadTasksView(s).groups[LeadTaskGroup.closed]!) t.id],
        ['new', 'old'],
      );
    });

    test('needs-you counts cards, not tasks, and waiting is never added', () {
      final s = leadTasksViewFixture();
      final v = leadTasksView(s);
      expect(v.needsYouCards, leadOpenCardCount(leadOpenCards(s)));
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
