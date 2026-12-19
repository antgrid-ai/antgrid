import 'package:antgrid/lead/lead_strings.dart';
import 'package:antgrid/lead/lead_ui_api.dart';
import 'package:antgrid/services/agent_session_service.dart' show AgentSessionState;
import 'package:antgrid/models/lead_state.dart';
import 'package:antgrid/providers/pending_lead_task.dart';
import 'package:antgrid/widgets/agent_transcript_view.dart';
import 'package:antgrid/widgets/lead/lead_needs_you_card.dart';
import 'package:antgrid/widgets/lead/lead_task_card_row.dart';
import 'package:antgrid/widgets/lead/lead_task_strip.dart';
import 'package:antgrid/widgets/lead/lead_transcript_rows.dart';
import 'package:antgrid/widgets/transcript/composer_override.dart';
import 'package:antgrid/widgets/transcript/transcript_composer.dart';
import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../helpers/prefs_test_mock.dart';
import '../../lead/lead_fixtures.dart';
import 'lead_chat_harness.dart';

final _revert = find.byWidgetPredicate(
  (w) => w is CarbonButton && w.semanticLabel == 'Revert conversation',
);

/// Tasks whose cards hang from turns 1 and 2.
List<Map<String, Object?>> _tasks() => [
  leadTaskJson(
    't1',
    title: 'Rate limit on relay hello',
    firstMessageId: harnessMessageId(1),
    needsYouIds: const ['ny1'],
    state: 'needs_you',
  ),
  leadTaskJson(
    't2',
    title: 'Dark mode tokens',
    order: 2,
    firstMessageId: harnessMessageId(2),
  ),
];

/// Two tasks and one open approval, with the cards hung from the transcript.
LeadStateModel _story() => leadStateFixture(
  tasks: _tasks(),
  approvals: [leadApprovalJson(goalId: null)],
  needsYou: [leadNeedsYouJson(approvalId: 'a1')],
);

void main() {
  setUp(() {
    useInMemoryPrefs();
    debugResetTranscriptExtensions();
    debugResetComposerOverride();
    debugResetLeadTranscript();
    registerLeadTranscript();
  });
  tearDown(() {
    debugResetTranscriptExtensions();
    debugResetComposerOverride();
    debugResetLeadTranscript();
  });

  testWidgets('card renders below its user row and above the next', (
    tester,
  ) async {
    await pumpLeadChat(
      tester,
      transcript: harnessTranscript(2),
      state: leadStateFixture(
        tasks: _tasks(),
        approvals: const [],
        needsYou: const [],
      ),
    );
    final user1 = tester.getTopLeft(find.text('ask 1')).dy;
    final reply1 = tester.getTopLeft(find.text('reply 1')).dy;
    final card = tester.getTopLeft(find.text('Rate limit on relay hello').first).dy;
    final user2 = tester.getTopLeft(find.text('ask 2')).dy;
    expect(user1, lessThan(reply1));
    expect(reply1, lessThan(card));
    expect(card, lessThan(user2));
    expect(find.textContaining('[Antgrid'), findsNothing);
    await unmountLeadChat(tester);
  });

  group('a new orchestrator', () {
    LeadStateModel fresh() => leadStateFixture(tasks: const [], approvals: const [], needsYou: const [], userMessages: const []);

    testWidgets('opens on the ready card, and a suggestion says it', (
      tester,
    ) async {
      final rig = await pumpLeadChat(
        tester,
        transcript: const AgentSessionState(),
        state: fresh(),
      );
      expect(find.text(kLeadReadyHeading), findsOneWidget);
      expect(find.text(kLeadReadyBody), findsOneWidget);
      await tester.tap(find.text(kLeadSuggestionLeft));
      await tester.pumpAndSettle();
      expect(
        rig.sent.where((a) => a['kind'] == 'say').map((a) => a['text']),
        [kLeadSuggestionLeft],
      );
      await unmountLeadChat(tester);
    });

    testWidgets('the ready card goes once the chat has a message', (
      tester,
    ) async {
      await pumpLeadChat(
        tester,
        transcript: harnessTranscript(1),
        state: fresh(),
      );
      expect(find.text(kLeadReadyHeading), findsNothing);
      await unmountLeadChat(tester);
    });

    testWidgets('the ready card goes once there is a task', (tester) async {
      await pumpLeadChat(
        tester,
        transcript: const AgentSessionState(),
        state: leadStateFixture(userMessages: const []),
      );
      expect(find.text(kLeadReadyHeading), findsNothing);
      await unmountLeadChat(tester);
    });
  });

  testWidgets('pinned stack sits between list and composer and strip under '
      'it on desktop', (tester) async {
    await pumpLeadChat(tester, transcript: harnessTranscript(2), state: _story());
    final list = tester.getTopLeft(find.text('reply 2')).dy;
    final stack = tester.getTopLeft(find.byType(LeadPinnedStack)).dy;
    final strip = tester.getTopLeft(find.byType(LeadTaskStrip)).dy;
    final composer = tester.getTopLeft(find.byType(TranscriptComposer)).dy;
    expect(list, lessThan(stack));
    expect(stack, lessThan(strip));
    expect(strip, lessThan(composer));
    await unmountLeadChat(tester);
  });

  testWidgets('phone strip sits above the list', (tester) async {
    await pumpLeadChat(
      tester,
      transcript: harnessTranscript(1),
      state: _story(),
      phone: true,
    );
    final strip = tester.getTopLeft(find.byType(LeadTaskStrip)).dy;
    final list = tester.getTopLeft(find.text('ask 1')).dy;
    expect(strip, lessThan(list));
    await unmountLeadChat(tester);
  });

  testWidgets('revert is not offered on Orchestrator user rows', (tester) async {
    await pumpLeadChat(tester, transcript: harnessTranscript(1), state: _story());
    expect(find.text('ask 1'), findsOneWidget);
    expect(_revert, findsNothing);
    await unmountLeadChat(tester);
  });

  testWidgets('closed orchestrator shows the readable line instead of the composer', (
    tester,
  ) async {
    await pumpLeadChat(
      tester,
      transcript: harnessTranscript(1),
      state: leadStateFixture(
        lead: const {
          'sessionId': kHarnessLeadSession,
          'tool': 'claude',
          'status': 'closed',
          'concurrency': 3,
        },
      ),
    );
    expect(find.text(kLeadClosedChat), findsOneWidget);
    expect(find.byType(TranscriptComposer), findsNothing);
    expect(find.byType(LeadTaskStrip), findsNothing);
    expect(find.text('ask 1'), findsOneWidget);
    await unmountLeadChat(tester);
  });

  testWidgets('unreadable store replaces the chat with the reset card', (
    tester,
  ) async {
    await pumpLeadChat(
      tester,
      transcript: harnessTranscript(1),
      state: leadStateFixture(tasks: const [], storeUnreadable: true),
    );
    expect(find.byType(LeadStoreUnreadableCard), findsOneWidget);
    expect(find.text('reply 1'), findsNothing);
    expect(find.byType(TranscriptComposer), findsNothing);
    await unmountLeadChat(tester);
  });

  testWidgets('non-orchestrator session renders unchanged', (tester) async {
    await pumpLeadChat(
      tester,
      transcript: harnessTranscript(1),
      state: _story(),
      sessionId: 'plain',
      role: null,
    );
    expect(find.byType(LeadTaskStrip), findsNothing);
    expect(find.byType(LeadPinnedStack), findsNothing);
    expect(find.byType(TranscriptComposer), findsOneWidget);
    expect(find.textContaining('[Antgrid'), findsOneWidget);
    expect(_revert, findsOneWidget);
    await unmountLeadChat(tester);
  });

  testWidgets('no Orchestrator surface without Orchestrator support', (tester) async {
    await pumpLeadChat(
      tester,
      transcript: harnessTranscript(1),
      state: _story(),
      supported: false,
    );
    expect(find.byType(LeadTaskStrip), findsNothing);
    expect(find.byType(LeadPinnedStack), findsNothing);
    expect(find.byType(LeadTaskCardRow), findsNothing);
    expect(find.textContaining('[Antgrid'), findsOneWidget);
    await unmountLeadChat(tester);
  });

  testWidgets('Answer it scrolls the pinned approval into view', (tester) async {
    final rig = await pumpLeadChat(
      tester,
      transcript: harnessTranscript(2),
      state: _story(),
    );
    rig.container.read(leadRevealApprovalProvider.notifier).set('a1');
    await tester.pump();
    await tester.pump();
    expect(rig.container.read(leadRevealApprovalProvider), isNull);
    expect(find.text(kLeadApprovalDefaultQuestion), findsWidgets);
    await unmountLeadChat(tester);
  });

  testWidgets('a pending push task opens its panel once', (tester) async {
    final rig = await pumpLeadChat(
      tester,
      transcript: harnessTranscript(1),
      state: _story(),
    );
    final pending = PendingLeadTask(
      entryId: 'p',
      sessionId: kHarnessLeadSession,
      taskId: 't2',
    );
    rig.container.read(pendingLeadTaskProvider.notifier).set(pending);
    await tester.pump();
    await tester.pump();
    expect(rig.container.read(pendingLeadTaskProvider), isNull);
    expect(
      rig.container.read(leadPanelTaskProvider),
      (sessionId: kHarnessLeadSession, taskId: 't2'),
    );

    rig.container.read(leadPanelTaskProvider.notifier).set(null);
    await tester.pump();
    await tester.pump();
    expect(rig.container.read(leadPanelTaskProvider), isNull);
    await unmountLeadChat(tester);
  });
}
