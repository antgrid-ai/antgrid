import 'package:antgrid/lead/lead_strings.dart';
import 'package:antgrid/lead/lead_ui_api.dart';
import 'package:antgrid/models/session_entry.dart';
import 'package:antgrid/providers/sessions.dart';
import 'package:antgrid/services/lead_service.dart' show LeadActionKind;
import 'package:antgrid/services/sessions_service.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';

import '../helpers/toast_host.dart';
import 'lead_fixtures.dart';

SessionEntry _entry(String id, {String? role}) => SessionEntry(
  id: id,
  name: id,
  createdAt: 0,
  lastUsedAt: 0,
  archived: false,
  running: false,
  role: role,
);

/// Pumps a button that runs [run] with a [LeadActions] built from the scope.
Future<void> _pump(
  WidgetTester tester,
  List<Override> overrides,
  Future<void> Function(LeadActions a) run,
) async {
  late LeadActions actions;
  await tester.pumpWidget(
    ProviderScope(
      overrides: overrides,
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
  await tester.pump();
}

void main() {
  testWidgets('say encodes text and targetTaskId only', (tester) async {
    final sent = <Map<String, Object?>>[];
    await _pump(tester, leadTestOverrides(sentLog: sent), (a) async {
      await a.say('hello', targetTaskId: 't1');
    });
    expect(sent.single.keys.toSet(), {'kind', 'text', 'targetTaskId'});
    expect(sent.single['kind'], 'say');
    expect(sent.single['text'], 'hello');
  });

  testWidgets('say without a target omits the key', (tester) async {
    final sent = <Map<String, Object?>>[];
    await _pump(tester, leadTestOverrides(sentLog: sent), (a) async {
      await a.say('hello');
    });
    expect(sent.single.keys.toSet(), {'kind', 'text'});
  });

  testWidgets('refusal toasts mapped text', (tester) async {
    await _pump(
      tester,
      leadTestOverrides(reply: (_) => const LeadRefused('UNKNOWN_TASK')),
      (a) async => a.startTask('t1'),
    );
    expect(find.text("That's no longer there."), findsOneWidget);
  });

  testWidgets('already answered shows no toast', (tester) async {
    await _pump(
      tester,
      leadTestOverrides(reply: (_) => const LeadRefused('ALREADY_ANSWERED')),
      (a) async => a.answerApproval('a1', LeadApprovalDecision.deny),
    );
    expect(find.text(leadErrorText('ALREADY_ANSWERED')), findsNothing);
    expect(find.text(kLeadRequestRefused), findsNothing);
  });

  testWidgets('unreachable toasts Couldn\'t reach your computer.', (
    tester,
  ) async {
    await _pump(
      tester,
      leadTestOverrides(reply: (_) => const LeadUnreachable()),
      (a) async => a.startTask('t1'),
    );
    expect(find.text("Couldn't reach your computer."), findsOneWidget);
  });

  testWidgets('a failure is not sent again', (tester) async {
    final sent = <Map<String, Object?>>[];
    await _pump(
      tester,
      leadTestOverrides(
        sentLog: sent,
        reply: (_) => const LeadUnreachable(),
      ),
      (a) async => a.startTask('t1'),
    );
    expect(sent, hasLength(1));
  });

  testWidgets('toastOnFailure false stays silent', (tester) async {
    await _pump(
      tester,
      leadTestOverrides(reply: (_) => const LeadUnreachable()),
      (a) async => a.send({'kind': 'get_task', 'taskId': 't1'}, toastOnFailure: false),
    );
    expect(find.text(kLeadCouldNotReach), findsNothing);
  });

  testWidgets('cancel_confirm answers encode cancel_task and keep_working', (
    tester,
  ) async {
    final sent = <Map<String, Object?>>[];
    await _pump(tester, leadTestOverrides(sentLog: sent), (a) async {
      await a.answerNeedsYou('ny1', 'cancel_task');
      await a.answerNeedsYou('ny1', 'keep_working');
      await a.answerNeedsYou('ny2', 'send_hint', hintText: 'try x');
    });
    expect(sent[0], {
      'kind': 'answer_needs_you',
      'needsYouId': 'ny1',
      'choice': 'cancel_task',
    });
    expect(sent[1]['choice'], 'keep_working');
    expect(sent[2]['text'], 'try x');
  });

  testWidgets('edit_draft encodes only what changed', (tester) async {
    final sent = <Map<String, Object?>>[];
    await _pump(tester, leadTestOverrides(sentLog: sent), (a) async {
      await a.editDraft('d1', title: 'New');
      await a.editDraft('d1', removeAllowedCommands: ['bun test']);
      await a.answerApproval('a1', LeadApprovalDecision.approveTask);
    });
    expect(sent[0], {'kind': 'edit_draft', 'taskId': 'd1', 'title': 'New'});
    expect(sent[1].keys.toSet(), {'kind', 'taskId', 'removeAllowedCommands'});
    expect(sent[2]['decision'], 'approve_task');
  });

  group('leadChatModeProvider', () {
    ProviderContainer container({
      required SessionEntry entry,
      bool supported = true,
      Map<String, Object?>? lead,
    }) {
      final c = ProviderContainer(
        overrides: [
          ...leadTestOverrides(
            supported: supported,
            state: leadStateFixture(lead: lead),
          ),
          freshSessionsStateProvider.overrideWithValue(
            SessionsState(projectId: 'p', sessions: [entry]),
          ),
        ],
      );
      addTearDown(c.dispose);
      return c;
    }

    test('current, past, none', () {
      expect(
        container(
          entry: _entry('s-lead', role: 'lead'),
        ).read(leadChatModeProvider('s-lead')),
        LeadChatMode.current,
      );
      expect(
        container(
          entry: _entry('s-old', role: 'lead'),
        ).read(leadChatModeProvider('s-old')),
        LeadChatMode.past,
      );
      expect(
        container(
          entry: _entry('s-lead', role: 'lead'),
          lead: {
            'sessionId': 's-lead',
            'tool': 'claude',
            'status': 'closed',
            'concurrency': 3,
          },
        ).read(leadChatModeProvider('s-lead')),
        LeadChatMode.past,
      );
      expect(
        container(entry: _entry('plain')).read(leadChatModeProvider('plain')),
        LeadChatMode.none,
      );
    });

    test('none when the machine has no Lead support', () {
      expect(
        container(
          entry: _entry('s-lead', role: 'lead'),
          supported: false,
        ).read(leadChatModeProvider('s-lead')),
        LeadChatMode.none,
      );
    });
  });

  test('task predicates and current goal', () {
    final s = leadStateFixture();
    expect(leadTaskFinished(s.taskById('t5')!), isTrue);
    expect(leadTaskActive(s.taskById('t5')!), isFalse);
    expect(leadTaskActive(s.taskById('t1')!), isTrue);
    expect(leadCurrentGoal(s.taskById('t1')!)!.id, 't1-g2');
    expect(leadCurrentGoal(s.taskById('t4')!)!.id, 't4-g1');
    expect(leadWorkerSig(s, 't1'), '');
  });

  testWidgets('answerQuestion encodes the answer choice and leaves empties off',
      (tester) async {
    final sent = <Map<String, Object?>>[];
    await _pump(tester, leadTestOverrides(sentLog: sent), (a) async {
      await a.answerQuestion('ny1', optionIds: ['o1'], text: 'because');
      await a.answerQuestion('ny2', optionIds: [], text: '');
    });
    expect(sent[0], {
      'kind': LeadActionKind.answerNeedsYou,
      'needsYouId': 'ny1',
      'choice': 'answer',
      'optionIds': ['o1'],
      'text': 'because',
    });
    expect(sent[1], {
      'kind': LeadActionKind.answerNeedsYou,
      'needsYouId': 'ny2',
      'choice': 'answer',
    });
  });

  testWidgets('listBranches sends the bare action', (tester) async {
    final sent = <Map<String, Object?>>[];
    await _pump(tester, leadTestOverrides(sentLog: sent), (a) async {
      await a.listBranches();
    });
    expect(sent, [
      {'kind': LeadActionKind.listBranches},
    ]);
  });

  testWidgets('returnToLead encodes the session id', (tester) async {
    final sent = <Map<String, Object?>>[];
    await _pump(tester, leadTestOverrides(sentLog: sent), (a) async {
      await a.returnToLead('w1');
    });
    expect(sent, [
      {'kind': LeadActionKind.returnToLead, 'sessionId': 'w1'},
    ]);
  });

  testWidgets('editDraft carries the base only when given', (tester) async {
    final sent = <Map<String, Object?>>[];
    await _pump(tester, leadTestOverrides(sentLog: sent), (a) async {
      await a.editDraft('t1', base: 'release');
      await a.editDraft('t1', title: 'New');
    });
    expect(sent[0], {
      'kind': LeadActionKind.editDraft,
      'taskId': 't1',
      'base': 'release',
    });
    expect(sent[1].containsKey('base'), isFalse);
  });
}
