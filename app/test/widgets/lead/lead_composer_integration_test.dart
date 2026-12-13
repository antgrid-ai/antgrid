import 'package:antgrid/lead/lead_strings.dart';
import 'package:antgrid/lead/lead_ui_api.dart';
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
}
