import 'package:antgrid/models/lead_advert.dart';
import 'package:antgrid/models/lead_state.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('parses a full summary', () {
    final s = LeadAdvertSummary.fromJson({
      'open': true,
      'status': 'paused',
      'sessionId': 'lead-1',
      'tasks': 4,
      'unfinished': 3,
      'needsYou': 2,
      'needsYouItems': [
        {'taskId': 't1', 'title': 'Rate limit', 'question': 'Migrate?', 'since': 9},
        {'taskId': null, 'title': '', 'question': 'Restart?', 'since': 5},
      ],
      'storeUnreadable': true,
    })!;
    expect(s.open, isTrue);
    expect(s.status, LeadRunStatus.paused);
    expect(s.sessionId, 'lead-1');
    expect(s.tasks, 4);
    expect(s.needsYouItems.length, 2);
    expect(s.needsYouItems.last.taskId, isNull);
    expect(s.storeUnreadable, isTrue);
    expect(s.finished, isFalse);
    expect(
      s,
      LeadAdvertSummary.fromJson({
        'open': true,
        'status': 'paused',
        'sessionId': 'lead-1',
        'tasks': 4,
        'unfinished': 3,
        'needsYou': 2,
        'needsYouItems': [
          {'taskId': 't1', 'title': 'Rate limit', 'question': 'Migrate?', 'since': 9},
          {'taskId': null, 'title': '', 'question': 'Restart?', 'since': 5},
        ],
        'storeUnreadable': true,
      }),
    );
  });

  test('tolerates absence and wrong types', () {
    expect(LeadAdvertSummary.fromJson(null), isNull);
    expect(LeadAdvertSummary.fromJson('x'), isNull);
    expect(LeadAdvertSummary.fromJson({'open': true}), isNull);
    expect(LeadAdvertSummary.fromJson({'tasks': 1}), isNull);
    final s = LeadAdvertSummary.fromJson({
      'open': false,
      'tasks': 3,
      'unfinished': -2,
      'needsYou': 'many',
      'sessionId': 5,
      'storeUnreadable': 'yes',
    })!;
    expect(s.unfinished, 0);
    expect(s.needsYou, 0);
    expect(s.sessionId, isNull);
    expect(s.storeUnreadable, isFalse);
    expect(s.needsYouItems, isEmpty);
    expect(s.finished, isTrue);
  });

  test('a malformed item drops only that item', () {
    final s = LeadAdvertSummary.fromJson({
      'open': true,
      'status': 'running',
      'tasks': 1,
      'unfinished': 1,
      'needsYou': 1,
      'needsYouItems': [
        'nope',
        {'taskId': 't', 'question': 'No since'},
        {'taskId': 't', 'title': 'T', 'question': 'Ok?', 'since': 1},
      ],
    })!;
    expect(s.needsYouItems.map((i) => i.question), ['Ok?']);
  });

  test('an unknown status reads as unknown', () {
    final s = LeadAdvertSummary.fromJson({
      'open': true,
      'status': 'levitating',
      'tasks': 0,
    })!;
    expect(s.status, LeadRunStatus.unknown);
  });

  test('drafts parse, default to zero and keep an orchestrator from reading as done', () {
    final base = {'open': true, 'status': 'running', 'tasks': 2, 'unfinished': 0};
    final none = LeadAdvertSummary.fromJson(base)!;
    expect(none.drafts, 0);
    expect(none.finished, isTrue);
    final held = LeadAdvertSummary.fromJson({...base, 'drafts': 1})!;
    expect(held.drafts, 1);
    expect(held.finished, isFalse);
    expect(held, isNot(none));
    expect(held.hashCode, isNot(none.hashCode));
    expect(LeadAdvertSummary.fromJson({...base, 'drafts': -3})!.drafts, 0);
    final read = LeadAdvertSummary.fromJson({...base, 'answered': 2})!;
    expect(read.answered, 2);
    expect(read, isNot(none));
    expect(LeadAdvertSummary.fromJson({...base, 'drafts': 'x'})!.drafts, 0);
  });
}
