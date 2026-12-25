import 'package:antgrid/lead/lead_primary.dart';
import 'package:antgrid/lead/lead_ui_api.dart';
import 'package:antgrid/models/lead_state.dart';
import 'package:carbon_flutter/carbon_flutter.dart' show CarbonButtonKind;
import 'package:flutter_test/flutter_test.dart';

import 'lead_fixtures.dart';

LeadPrimaryHolder _chat(LeadStateModel s) =>
    leadPrimaryHolder(s, pinnedShown: false);

LeadStateModel _todos(Map<String, Object?> todos) =>
    leadStateFixture(tasks: const [], todos: todos);

void main() {
  group('leadPrimaryHolder', () {
    test('Send holds it when nothing waits', () {
      expect(
        _chat(leadStateFixture(tasks: [leadTaskJson('t1')])),
        LeadPrimaryHolder.composer,
      );
    });

    test('a shown needs-you stack outranks a waiting chat card', () {
      final s = leadStateFixture(tasks: [leadDraftJson()]);
      expect(
        leadPrimaryHolder(s, pinnedShown: true),
        LeadPrimaryHolder.pinned,
      );
      expect(_chat(s), LeadPrimaryHolder.chatCard);
    });

    test('a plan holds it only while it can be started', () {
      for (final (status, holder) in [
        ('waiting', LeadPrimaryHolder.chatCard),
        ('something-newer', LeadPrimaryHolder.chatCard),
        ('confirmed', LeadPrimaryHolder.composer),
        ('replaced', LeadPrimaryHolder.composer),
      ]) {
        final s = _todos(
          leadTodosJson(plans: [leadPlanHeaderJson('p1', status: status)]),
        );
        expect(_chat(s), holder, reason: status);
      }
    });

    test('a to-do changes card holds it only while it offers an item that is '
        'still listed', () {
      LeadPrimaryHolder holder(String nextUp, String id) => _chat(
        _todos(
          leadTodosJson(
            items: [leadTodoItemJson('i1')],
            changeSets: [
              leadChangeSetJson('c1', nextUp: nextUp, nextUpTaskId: id),
            ],
          ),
        ),
      );
      expect(holder('offered', 'i1'), LeadPrimaryHolder.chatCard);
      expect(holder('offered', 'gone'), LeadPrimaryHolder.composer);
      expect(holder('declined', 'i1'), LeadPrimaryHolder.composer);
      expect(holder('started', 'i1'), LeadPrimaryHolder.composer);
    });

    test('a cancel confirmation holds it only while its task exists', () {
      LeadPrimaryHolder holder(String taskId) => _chat(
        leadStateFixture(
          tasks: [leadTaskJson('t1')],
          needsYou: [leadNeedsYouJson(kind: 'cancel_confirm', taskId: taskId)],
        ),
      );
      expect(holder('t1'), LeadPrimaryHolder.chatCard);
      expect(holder('gone'), LeadPrimaryHolder.composer);
    });

    test('other needs-you rows are not chat cards', () {
      expect(
        _chat(
          leadStateFixture(
            tasks: [leadTaskJson('t1')],
            needsYou: [leadNeedsYouJson(kind: 'no_proof')],
          ),
        ),
        LeadPrimaryHolder.composer,
      );
    });
  });

  test('the stack is shown on a desktop, unfolded, with cards', () {
    final s = leadStateFixture(
      tasks: [leadTaskJson('t1')],
      approvals: [leadApprovalJson(goalId: null)],
    );
    final folded = leadFoldIds(const {}, s);
    expect(leadPinnedShown(s, const {}, phone: false), isTrue);
    expect(leadPinnedShown(s, folded, phone: false), isFalse);
    expect(leadPinnedShown(s, const {}, phone: true), isFalse);
    expect(
      leadPinnedShown(leadStateFixture(tasks: const []), const {}, phone: false),
      isFalse,
    );
  });

  test('without the primary every filled kind steps down', () {
    CarbonButtonKind down(CarbonButtonKind k) =>
        leadButtonKind(k, holdsPrimary: false);
    expect(down(CarbonButtonKind.primary), CarbonButtonKind.tertiary);
    expect(down(CarbonButtonKind.secondary), CarbonButtonKind.ghost);
    expect(down(CarbonButtonKind.danger), CarbonButtonKind.dangerTertiary);
    expect(down(CarbonButtonKind.ghost), CarbonButtonKind.ghost);
    for (final k in CarbonButtonKind.values) {
      expect(leadButtonKind(k, holdsPrimary: true), k);
    }
  });
}
