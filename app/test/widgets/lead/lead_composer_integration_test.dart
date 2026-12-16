import 'package:antgrid/lead/lead_strings.dart';
import 'package:antgrid/lead/lead_ui_api.dart';
import 'package:antgrid/models/lead_state.dart';
import 'package:antgrid/services/lead_service.dart' show LeadActionKind;
import 'package:antgrid/widgets/composer/carbon_prompt_parts.dart';
import 'package:antgrid/widgets/lead/lead_composer_target.dart';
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
    expect(find.text(kLeadComposerPlaceholderDesktop), findsOneWidget);
    await _type(tester, 'hello lead');
    await _press(tester);
    expect(_says(rig).single['text'], 'hello lead');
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
    expect(find.text('→ Dark mode tokens'), findsOneWidget);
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
    expect(find.text('→ Dark mode tokens'), findsNothing);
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
    await _type(tester, 'hello lead');
    await _press(tester);
    expect(_says(rig), hasLength(1));
    expect(_editor(tester).controller.isEmpty, isFalse);
    expect(find.text(leadErrorText('TASK_BUSY')), findsOneWidget);
    await unmountLeadChat(tester);
  });

  group('worker mode picker', () {
    final picker = find.byKey(const ValueKey('composer-setting-workerMode'));
    final summary = find.byKey(const Key('composer-settings-summary'));

    // The phone form: the sheet holds the picker.
    Future<void> openSheet(WidgetTester tester) async {
      await tester.tap(summary);
      await tester.pumpAndSettle();
    }

    LeadStateModel withMode(String? mode, {String status = 'running'}) =>
        leadStateFixture(
          lead: {
            'sessionId': 's-lead',
            'tool': 'claude',
            'status': status,
            'concurrency': 3,
            'workerMode': ?mode,
          },
        );

    List<Map<String, Object?>> modeRequests(LeadChatRig rig) => [
      for (final a in rig.sent)
        if (a['kind'] == LeadActionKind.setWorkerMode) a,
    ];

    testWidgets('shows Auto and sends set_worker_mode once for a pick', (
      tester,
    ) async {
      final rig = await pumpLeadChat(
        tester,
        transcript: harnessTranscript(1),
        state: withMode('auto'),
      );
      expect(find.text('$kLeadWorkerModeField: $kLeadWorkerModeAuto'), findsOneWidget);
      await openSheet(tester);
      expect(picker, findsOneWidget);
      expect(find.text(kLeadWorkerModeAuto), findsOneWidget);
      await tester.tap(picker);
      await tester.pumpAndSettle();
      await tester.tap(find.text(kLeadWorkerModeDefault));
      await tester.pumpAndSettle();
      expect(modeRequests(rig), [
        {'kind': 'set_worker_mode', 'mode': 'default'},
      ]);
      // The label follows the bridge's echo, not the tap.
      expect(find.text(kLeadWorkerModeAuto), findsOneWidget);
      await tester.tapAt(const Offset(5, 5));
      await tester.pumpAndSettle();
      await unmountLeadChat(tester);
    });

    testWidgets('Agents at once sends set_concurrency for a pick', (
      tester,
    ) async {
      final rig = await pumpLeadChat(
        tester,
        transcript: harnessTranscript(1),
        state: withMode('auto'),
      );
      await openSheet(tester);
      final setting = find.byKey(const ValueKey('composer-setting-concurrency'));
      expect(setting, findsOneWidget);
      await tester.tap(setting);
      await tester.pumpAndSettle();
      await tester.tap(find.text('5').last);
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
      await tester.tapAt(const Offset(5, 5));
      await tester.pumpAndSettle();
      await unmountLeadChat(tester);
    });

    testWidgets('is hidden without a mode or once the lead is closed', (
      tester,
    ) async {
      await pumpLeadChat(
        tester,
        transcript: harnessTranscript(1),
        state: withMode(null),
      );
      expect(find.textContaining(kLeadWorkerModeField), findsNothing);
      await unmountLeadChat(tester);
      await pumpLeadChat(
        tester,
        transcript: harnessTranscript(1),
        state: withMode('auto', status: 'closed'),
      );
      expect(find.textContaining(kLeadWorkerModeField), findsNothing);
      await unmountLeadChat(tester);
    });

    testWidgets('never offers the lead its own mode', (tester) async {
      await pumpLeadChat(
        tester,
        transcript: harnessTranscript(1),
        state: withMode('auto'),
      );
      expect(find.byKey(const ValueKey('composer-setting-Mode')), findsNothing);
      await unmountLeadChat(tester);
    });
  });
  group('notification settings', () {
    final summary = find.byKey(const Key('composer-settings-summary'));
    final exitPicker = find.byKey(
      const ValueKey('composer-setting-notify-worker_exited'),
    );

    LeadStateModel muting(List<String> kinds) => leadStateFixture(
      lead: {
        'sessionId': 's-lead',
        'tool': 'claude',
        'status': 'running',
        'concurrency': 3,
        'workerMode': 'auto',
        'quietPushes': kinds,
      },
    );

    List<Map<String, Object?>> quietRequests(LeadChatRig rig) => [
      for (final a in rig.sent)
        if (a['kind'] == LeadActionKind.setQuietPushes) a,
    ];

    testWidgets('turning one notice off keeps the other as it was', (
      tester,
    ) async {
      final rig = await pumpLeadChat(
        tester,
        transcript: harnessTranscript(1),
        state: muting(['done']),
      );
      await tester.tap(summary);
      await tester.pumpAndSettle();
      expect(exitPicker, findsOneWidget);
      await tester.tap(exitPicker);
      await tester.pumpAndSettle();
      await tester.tap(find.text(kLeadSettingOff).last);
      await tester.pumpAndSettle();
      expect(quietRequests(rig), [
        {
          'kind': 'set_quiet_pushes',
          'kinds': ['done', 'worker_exited'],
        },
      ]);
      await tester.tapAt(const Offset(5, 5));
      await tester.pumpAndSettle();
      await unmountLeadChat(tester);
    });
  });
}
