// The pinned stack and the bar's link share one count; these pin which rows it
// admits, since the bridge's count admits more and leaves some out.
import 'package:antgrid/models/lead_open_cards.dart';
import 'package:antgrid/models/lead_state.dart';
import 'package:flutter_test/flutter_test.dart';

import '../lead/lead_fixtures.dart';

LeadStateModel _state({
  List<Map<String, Object?>> approvals = const [],
  List<Map<String, Object?>> needsYou = const [],
}) => leadStateFixture(
  tasks: [leadTaskJson('t1', state: 'needs_you', order: 1)],
  approvals: approvals,
  needsYou: needsYou,
);

void main() {
  group('leadNeedsYouPinned', () {
    bool pinned(Map<String, Object?> json) =>
        leadNeedsYouPinned(_state(needsYou: [json]).needsYou.single);

    test('a plain needs-you row is pinned', () {
      expect(pinned(leadNeedsYouJson(kind: 'cleanup_held')), isTrue);
    });

    test('a row held for the Lead is pinned', () {
      expect(pinned(leadNeedsYouJson(kind: 'cleanup_held', waitsOn: 'lead')), isTrue);
    });

    test('a cancel confirmation and an unknown row are chat rows', () {
      expect(pinned(leadNeedsYouJson(kind: 'cancel_confirm')), isFalse);
      expect(pinned(leadNeedsYouJson(kind: 'unknown')), isFalse);
    });

    test('an approval row is shown through its approval', () {
      expect(pinned(leadNeedsYouJson(kind: 'approval', approvalId: 'a1')), isFalse);
    });

    test('a resolved row is not pinned', () {
      expect(
        pinned({...leadNeedsYouJson(kind: 'cleanup_held'), 'resolvedAt': 1}),
        isFalse,
      );
    });
  });

  group('leadApprovalPinned', () {
    bool pinned(Map<String, Object?> json) {
      final s = _state(approvals: [json]);
      return leadApprovalPinned(s, s.approvals.single);
    }

    test('an open approval of a known task is pinned', () {
      expect(pinned(leadApprovalJson(taskId: 't1')), isTrue);
    });

    test('an open approval with no owner task is not pinned', () {
      expect(pinned(leadApprovalJson(taskId: null, goalId: null)), isFalse);
      expect(pinned(leadApprovalJson(taskId: 'gone')), isFalse);
    });

    test('a Lead prompt is pinned without a task', () {
      expect(
        pinned(
          leadApprovalJson(taskId: null, goalId: null, kind: 'lead_prompt'),
        ),
        isTrue,
      );
    });

    test('a decided approval is not pinned', () {
      expect(pinned(leadApprovalJson(state: 'approved')), isFalse);
    });
  });

  group('leadPinnedCardCount', () {
    test('counts only what the stack shows', () {
      final s = _state(
        approvals: [
          leadApprovalJson(id: 'a1'),
          leadApprovalJson(id: 'orphan', taskId: null, goalId: null),
        ],
        needsYou: [
          leadNeedsYouJson(id: 'm', kind: 'approval', approvalId: 'a1'),
          leadNeedsYouJson(id: 'c', kind: 'cancel_confirm'),
          leadNeedsYouJson(id: 'u', kind: 'unknown'),
          leadNeedsYouJson(id: 'h', kind: 'cleanup_held', waitsOn: 'lead'),
          leadNeedsYouJson(id: 'w', kind: 'worker_failed'),
        ],
      );
      // a1, the held row and the failed worker; the bridge's own count differs.
      expect(leadPinnedCardCount(s), 3);
      expect(leadOpenCardCount(leadOpenCards(s)), isNot(3));
    });
  });
}
