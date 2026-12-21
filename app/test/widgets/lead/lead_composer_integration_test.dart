import 'package:antgrid/lead/lead_strings.dart';
import 'package:antgrid/lead/lead_ui_api.dart';
import 'package:antgrid/models/lead_state.dart';
import 'package:antgrid/services/lead_service.dart' show LeadActionKind;
import 'package:antgrid/widgets/composer/carbon_prompt_parts.dart';
import 'package:antgrid/widgets/lead/lead_composer_target.dart';
import 'package:antgrid/widgets/lead/lead_confirm_card.dart';
import 'package:antgrid/widgets/lead/lead_transcript_rows.dart';
import 'package:antgrid/widgets/agent_transcript_view.dart';
import 'package:antgrid/widgets/transcript/composer/rich_composer.dart';
import 'package:antgrid/widgets/transcript/composer_override.dart';
import 'package:antgrid/widgets/transcript/slash_suggestions.dart';
import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../helpers/prefs_test_mock.dart';
import '../../lead/lead_fixtures.dart';
import 'lead_chat_harness.dart';

final _send = find.byWidgetPredicate(
  (w) => w is CarbonComposerSendKey && w.semanticLabel == 'Send message',
);
final _attach = find.byWidgetPredicate(
  (w) => w is CarbonButton && w.semanticLabel == 'Attach file',
);

RichComposer _editor(WidgetTester tester) =>
    tester.widget<RichComposer>(find.byType(RichComposer));

Future<void> _type(WidgetTester tester, String text) async {
  _editor(tester).controller.fleather.replaceText(
    0,
    0,
    text,
    selection: TextSelection.collapsed(offset: text.length),
  );
  await tester.pump();
}

Future<void> _press(WidgetTester tester) async {
  tester.widget<CarbonComposerSendKey>(_send).onPressed!();
  await tester.pump();
  await tester.pump();
}

List<Map<String, Object?>> _says(LeadChatRig rig) => [
  for (final a in rig.sent)
    if (a['kind'] == LeadActionKind.say) a,
];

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

  testWidgets('Enter sends say not agent:prompt', (tester) async {
    final rig = await pumpLeadChat(tester, transcript: harnessTranscript(1));
    expect(find.text(kLeadComposerPlaceholderTasks), findsOneWidget);
    await _type(tester, 'hello orchestrator');
    await _press(tester);
    expect(_says(rig).single['text'], 'hello orchestrator');
    expect(_says(rig).single.containsKey('targetTaskId'), isFalse);
    expect(
      [for (final m in rig.transport.sent) m['type']],
      isNot(contains('agent:prompt')),
    );
    expect(_editor(tester).controller.isEmpty, isTrue);
    await unmountLeadChat(tester);
  });

  testWidgets('hash picker appears above the editor and accepting sets the '
      'chip', (tester) async {
    await pumpLeadChat(tester, transcript: harnessTranscript(1));
    await _type(tester, '#dar');
    final panel = find.byType(LeadTaskPickerPanel);
    expect(panel, findsOneWidget);
    expect(
      tester.getBottomLeft(panel).dy,
      lessThanOrEqualTo(tester.getTopLeft(find.byType(RichComposer)).dy),
    );

    await tester.tap(
      find.text(leadPickerRow('Dark mode tokens', kLeadStateWorking)),
    );
    await tester.pump();
    await tester.pump();
    expect(
      find.widgetWithText(CarbonTag, 'Dark mode tokens'),
      findsOneWidget,
    );
    expect(
      _editor(tester).controller.fleather.document.toPlainText(),
      isNot(contains('#dar')),
    );
    expect(find.byType(LeadTaskPickerPanel), findsNothing);
    await unmountLeadChat(tester);
  });

  testWidgets("say carries the chip's task as targetTaskId", (tester) async {
    final rig = await pumpLeadChat(tester, transcript: harnessTranscript(1));
    await _type(tester, '#dar');
    await tester.tap(
      find.text(leadPickerRow('Dark mode tokens', kLeadStateWorking)),
    );
    await tester.pump();
    await tester.pump();
    await _type(tester, 'use the dark palette');
    await _press(tester);
    expect(_says(rig).single['targetTaskId'], 't2');
    expect(find.byType(CarbonTag), findsNothing);
    await unmountLeadChat(tester);
  });

  testWidgets('no slash suggestions, attach button or mode picker for the '
      'lead', (tester) async {
    await pumpLeadChat(tester, transcript: harnessTranscript(1));
    await _type(tester, '/rev');
    expect(find.byType(SlashSuggestions), findsNothing);
    expect(_attach, findsNothing);
    expect(find.byType(CarbonComposerStopKey), findsNothing);
    expect(_send, findsOneWidget);
    await unmountLeadChat(tester);
  });

  testWidgets('failed say keeps the text', (tester) async {
    final rig = await pumpLeadChat(
      tester,
      transcript: harnessTranscript(1),
      reply: (_) => const LeadRefused('TASK_BUSY'),
    );
    await _type(tester, 'hello orchestrator');
    await _press(tester);
    expect(_says(rig), hasLength(1));
    expect(_editor(tester).controller.isEmpty, isFalse);
    expect(find.text(leadErrorText('TASK_BUSY')), findsOneWidget);
    await unmountLeadChat(tester);
  });

  testWidgets('with no task to point at, the placeholder offers no #', (
    tester,
  ) async {
    await pumpLeadChat(
      tester,
      transcript: harnessTranscript(1),
      state: leadStateFixture(tasks: [leadDraftJson()]),
    );
    expect(find.text(kLeadComposerPlaceholder), findsOneWidget);
    expect(find.text(kLeadComposerPlaceholderTasks), findsNothing);
    await unmountLeadChat(tester);
  });

  testWidgets('#42 names an issue: no picker, and Enter sends it', (
    tester,
  ) async {
    final rig = await pumpLeadChat(
      tester,
      transcript: harnessTranscript(1),
      state: leadStateFixture(
        tasks: [leadTaskJson('t42', title: 'Fix crash 42')],
      ),
    );
    await _type(tester, 'look at #42');
    expect(find.byType(LeadTaskPickerPanel), findsNothing);
    await _press(tester);
    expect(_says(rig).single['text'], 'look at #42');
    expect(_says(rig).single.containsKey('targetTaskId'), isFalse);
    await unmountLeadChat(tester);
  });

  group('worker settings', () {
    final mode = find.byKey(const ValueKey('lead-worker-mode'));
    final count = find.byKey(const ValueKey('lead-concurrency'));

    // The settings live in the Tasks tab, which the status bar opens as a sheet on the phone.
    Future<LeadChatRig> pumpWithTasksOpen(WidgetTester tester, LeadStateModel state) async {
      final rig = await pumpLeadChat(
        tester,
        transcript: harnessTranscript(1),
        state: state,
        phone: true,
      );
      await tester.tap(find.textContaining("working"));
      await tester.pumpAndSettle();
      return rig;
    }

    LeadStateModel withMode(
      String? workerMode, {
      String status = 'running',
      List<Map<String, Object?>>? tasks,
    }) => leadStateFixture(
      tasks: tasks,
      lead: {
        'sessionId': 's-lead',
        'tool': 'claude',
        'status': status,
        'concurrency': 3,
        'workerMode': ?workerMode,
      },
    );

    testWidgets('are in the Tasks tab once a task has started', (
      tester,
    ) async {
      final rig = await pumpWithTasksOpen(tester, withMode("auto"));
      expect(find.text(leadWorkerModeTrigger(kLeadWorkerModeAuto)), findsOneWidget);
      expect(find.text(leadAtOnce(3)), findsOneWidget);
      await tester.tap(mode);
      await tester.pumpAndSettle();
      await tester.tap(find.text(kLeadWorkerModeDefault));
      await tester.pumpAndSettle();
      expect(
        [
          for (final a in rig.sent)
            if (a['kind'] == LeadActionKind.setWorkerMode) a,
        ],
        [
          {'kind': 'set_worker_mode', 'mode': 'default'},
        ],
      );
      // The label follows the bridge's echo, not the tap.
      expect(find.text(leadWorkerModeTrigger(kLeadWorkerModeAuto)), findsOneWidget);
      await unmountLeadChat(tester);
    });

    testWidgets('agents at once sends set_concurrency for a pick', (
      tester,
    ) async {
      final rig = await pumpWithTasksOpen(tester, withMode("auto"));
      await tester.tap(count);
      await tester.pumpAndSettle();
      await tester.tap(find.text(leadAtOnce(5)).last);
      await tester.pumpAndSettle();
      expect(
        [
          for (final a in rig.sent)
            if (a['kind'] == LeadActionKind.setConcurrency) a,
        ],
        [
          {'kind': 'set_concurrency', 'concurrency': 5},
        ],
      );
      await unmountLeadChat(tester);
    });

    testWidgets('before any task starts they are on the draft, not the chat', (
      tester,
    ) async {
      await pumpLeadChat(
        tester,
        transcript: harnessTranscript(1),
        state: withMode('auto', tasks: [leadDraftJson()]),
      );
      expect(mode, findsOneWidget);
      expect(
        find.descendant(of: find.byType(LeadConfirmCard), matching: mode),
        findsOneWidget,
      );
      await unmountLeadChat(tester);
    });

    testWidgets('are hidden without a mode or once the orchestrator is closed', (
      tester,
    ) async {
      await pumpLeadChat(
        tester,
        transcript: harnessTranscript(1),
        state: withMode(null),
      );
      expect(mode, findsNothing);
      await unmountLeadChat(tester);
      await pumpLeadChat(
        tester,
        transcript: harnessTranscript(1),
        state: withMode('auto', status: 'closed'),
      );
      expect(mode, findsNothing);
      await unmountLeadChat(tester);
    });

    testWidgets("the composer keeps only the orchestrator's model and effort", (
      tester,
    ) async {
      await pumpWithTasksOpen(tester, withMode("auto"));
      // With no model list from the agent there is nothing left to set here.
      expect(find.byKey(const Key('composer-settings-summary')), findsNothing);
      expect(find.byKey(const ValueKey('composer-setting-Mode')), findsNothing);
      expect(mode, findsOneWidget);
      await unmountLeadChat(tester);
    });
  });
}
