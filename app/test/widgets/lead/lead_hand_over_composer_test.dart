import 'package:antgrid/lead/lead_strings.dart';
import 'package:antgrid/lead/lead_ui_api.dart';
import 'package:antgrid/models/session_entry.dart';
import 'package:antgrid/providers/lead_hand_over.dart';
import 'package:antgrid/services/lead_service.dart' show LeadActionKind;
import 'package:antgrid/widgets/agent_transcript_view.dart';
import 'package:antgrid/widgets/composer/carbon_prompt_parts.dart';
import 'package:antgrid/widgets/lead/lead_transcript_rows.dart';
import 'package:antgrid/widgets/transcript/composer/rich_composer.dart';
import 'package:antgrid/widgets/transcript/composer_override.dart';
import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../helpers/prefs_test_mock.dart';
import '../../lead/lead_fixtures.dart';
import 'lead_chat_harness.dart';

const _longName =
    'Rework the whole settings screen so that every section scrolls on its own';

SessionEntry _session({String name = 'Login fix', String? leadTaskId}) =>
    SessionEntry(
      id: 's1',
      name: name,
      createdAt: 0,
      lastUsedAt: 0,
      archived: false,
      running: true,
      leadTaskId: leadTaskId,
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
  tester
      .widget<CarbonComposerSendKey>(
        find.byWidgetPredicate(
          (w) =>
              w is CarbonComposerSendKey && w.semanticLabel == 'Send message',
        ),
      )
      .onPressed!();
  await tester.pump();
  await tester.pump();
}

Future<void> _attach(WidgetTester tester, LeadChatRig rig, String name) async {
  rig.container
      .read(leadAttachedSessionProvider('p').notifier)
      .attach('s1', name);
  await tester.pump();
  await tester.pump();
}

final _tag = find.byType(CarbonTag);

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

  testWidgets('the attached session can be removed without sending', (
    tester,
  ) async {
    final rig = await pumpLeadChat(
      tester,
      transcript: harnessTranscript(1),
      otherSessions: [_session()],
    );
    await _attach(tester, rig, 'Login fix');
    expect(find.widgetWithText(CarbonTag, 'Login fix'), findsOneWidget);
    await tester.tap(find.bySemanticsLabel(kLeadHandOverRemoveAria));
    await tester.pump();
    expect(_tag, findsNothing);
    expect(rig.sent, isEmpty);
    await unmountLeadChat(tester);
  });

  testWidgets('a failed send keeps the session and the text', (tester) async {
    final rig = await pumpLeadChat(
      tester,
      transcript: harnessTranscript(1),
      otherSessions: [_session()],
      reply: (_) => const LeadRefused('HAND_OVER_NO_CONVERSATION'),
    );
    await _attach(tester, rig, 'Login fix');
    await _type(tester, 'finish it');
    await _press(tester);
    expect(rig.sent.single['handOverSessionId'], 's1');
    expect(find.widgetWithText(CarbonTag, 'Login fix'), findsOneWidget);
    expect(_editor(tester).controller.isEmpty, isFalse);
    expect(
      find.text(leadErrorText('HAND_OVER_NO_CONVERSATION')),
      findsOneWidget,
    );
    await unmountLeadChat(tester);
  });

  testWidgets('a sent message carries the session and drops it', (
    tester,
  ) async {
    final rig = await pumpLeadChat(
      tester,
      transcript: harnessTranscript(1),
      otherSessions: [_session()],
    );
    await _attach(tester, rig, 'Login fix');
    await _type(tester, 'finish it');
    await _press(tester);
    expect(rig.sent.single['kind'], LeadActionKind.say);
    expect(rig.sent.single['handOverSessionId'], 's1');
    expect(rig.sent.single.containsKey('targetTaskId'), isFalse);
    expect(_tag, findsNothing);
    await unmountLeadChat(tester);
  });

  testWidgets('a task target and an attached session replace each other', (
    tester,
  ) async {
    final rig = await pumpLeadChat(
      tester,
      transcript: harnessTranscript(1),
      otherSessions: [_session()],
    );
    final target = leadComposerTargetProvider(kHarnessLeadSession);
    rig.container.read(target.notifier).set('t2');
    await tester.pump();
    await _attach(tester, rig, 'Login fix');
    expect(rig.container.read(target), isNull);
    expect(find.widgetWithText(CarbonTag, 'Login fix'), findsOneWidget);

    leadPointComposerAtTask(
      rig.container,
      entryId: 'p',
      leadSessionId: kHarnessLeadSession,
      taskId: 't2',
    );
    await tester.pump();
    expect(rig.container.read(leadAttachedSessionProvider('p')), isNull);
    expect(find.widgetWithText(CarbonTag, 'Login fix'), findsNothing);
    expect(find.widgetWithText(CarbonTag, 'Dark mode tokens'), findsOneWidget);
    await unmountLeadChat(tester);
  });

  testWidgets('while a session is attached the hint asks for its work', (
    tester,
  ) async {
    final rig = await pumpLeadChat(
      tester,
      transcript: harnessTranscript(1),
      otherSessions: [_session()],
    );
    expect(find.text(kLeadHandOverPlaceholder), findsNothing);
    await _attach(tester, rig, 'Login fix');
    expect(find.text(kLeadHandOverPlaceholder), findsOneWidget);
    await unmountLeadChat(tester);
  });

  testWidgets('the task that takes the session does not drop it mid-send', (
    tester,
  ) async {
    late final LeadChatRig rig;
    bool? sending;
    rig = await pumpLeadChat(
      tester,
      transcript: harnessTranscript(1),
      otherSessions: [_session(leadTaskId: 't9')],
      reply: (_) {
        sending = rig.container
            .read(leadAttachedSessionProvider('p').notifier)
            .sending;
        return const LeadOk({});
      },
    );
    final attached = rig.container.read(
      leadAttachedSessionProvider('p').notifier,
    );
    attached.sending = true;
    await _attach(tester, rig, 'Login fix');
    expect(find.widgetWithText(CarbonTag, 'Login fix'), findsOneWidget);
    expect(find.text(leadErrorText('HAND_OVER_TAKEN')), findsNothing);
    await _type(tester, 'finish it');
    await _press(tester);
    expect(sending, isTrue);
    expect(attached.sending, isFalse);
    expect(_tag, findsNothing);
    expect(find.text(leadErrorText('HAND_OVER_TAKEN')), findsNothing);
    await unmountLeadChat(tester);
  });

  for (final (name, sessions, code) in [
    ('gone', <SessionEntry>[], 'HAND_OVER_NO_SESSION'),
    ('taken', [_session(leadTaskId: 't9')], 'HAND_OVER_TAKEN'),
  ]) {
    testWidgets('an attached session that is $name is dropped and says so', (
      tester,
    ) async {
      final rig = await pumpLeadChat(
        tester,
        transcript: harnessTranscript(1),
        otherSessions: sessions,
      );
      await _attach(tester, rig, 'Login fix');
      expect(rig.container.read(leadAttachedSessionProvider('p')), isNull);
      expect(_tag, findsNothing);
      expect(find.text(leadErrorText(code)), findsOneWidget);
      await unmountLeadChat(tester);
    });
  }

  testWidgets('a sent message says which session it handed over', (
    tester,
  ) async {
    await pumpLeadChat(
      tester,
      transcript: harnessTranscript(1),
      state: leadStateFixture(
        userMessages: [
          {
            ...leadUserMessageJson(harnessMessageId(1)),
            'handOver': {'sessionId': 's1', 'name': 'Login fix'},
          },
        ],
      ),
    );
    final note = find.text(leadHandOverNote('Login fix'));
    expect(note, findsOneWidget);
    expect(
      tester.getTopLeft(note).dy,
      lessThan(tester.getTopLeft(find.textContaining('ask 1')).dy),
    );
    await unmountLeadChat(tester);
  });

  for (final platform in [TargetPlatform.windows, TargetPlatform.android]) {
    testWidgets('a long name fits at 2x text on ${platform.name}', (
      tester,
    ) async {
      debugDefaultTargetPlatformOverride = platform;
      tester.platformDispatcher.textScaleFactorTestValue = 2;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      final phone = platform == TargetPlatform.android;
      final rig = await pumpLeadChat(
        tester,
        transcript: harnessTranscript(1),
        otherSessions: [_session(name: _longName)],
        phone: phone,
      );
      // The chat's own chrome is not what is under test here.
      tester.takeException();
      final focus = _editor(tester).focusNode!;
      focus.unfocus();
      await tester.pump();
      await _attach(tester, rig, _longName);
      await tester.pump();
      expect(_tag, findsOneWidget);
      expect(tester.takeException(), isNull);
      // Focus would raise a phone's keyboard over the chat.
      expect(focus.hasFocus, !phone);
      await unmountLeadChat(tester);
      debugDefaultTargetPlatformOverride = null;
    });
  }
}
