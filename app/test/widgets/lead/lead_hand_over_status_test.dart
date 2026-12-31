import 'dart:async';

import 'package:antgrid/design/ab_carbon.dart';
import 'package:antgrid/design/ab_theme.dart';
import 'package:antgrid/lead/lead_strings.dart';
import 'package:antgrid/lead/lead_tasks_strings.dart';
import 'package:antgrid/lead/lead_ui_api.dart';
import 'package:antgrid/models/agent_work_status.dart';
import 'package:antgrid/models/lead_state.dart';
import 'package:antgrid/models/lead_tasks_view.dart';
import 'package:antgrid/models/session_entry.dart';
import 'package:antgrid/providers/agent_transport.dart';
import 'package:antgrid/providers/lead.dart';
import 'package:antgrid/providers/lead_sidebar.dart';
import 'package:antgrid/providers/sessions.dart';
import 'package:antgrid/services/lead_service.dart' show LeadActionKind;
import 'package:antgrid/services/sessions_service.dart';
import 'package:antgrid/widgets/lead/lead_glyph.dart';
import 'package:antgrid/widgets/lead/lead_hand_over_status.dart';
import 'package:antgrid/widgets/lead/lead_task_card_row.dart';
import 'package:antgrid/widgets/lead/lead_task_panel.dart';
import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../helpers/carbon_fonts.dart';
import '../../helpers/toast_host.dart';
import '../../lead/lead_fixtures.dart';

Map<String, Object?> _handOver(
  String step, {
  bool now = false,
  String? failedCode,
  bool takenBack = false,
}) => {
  'sessionId': 's1',
  'name': 'Login fix',
  'tool': 'claude',
  'step': step,
  'since': 1,
  if (now) 'now': true,
  if (failedCode != null)
    'failed': {'code': failedCode, 'message': 'raw bridge text'},
  if (takenBack) 'takenBack': true,
};

LeadStateModel _state(
  Map<String, Object?> handOver, {
  String state = 'working',
  bool paused = false,
}) => leadStateFixture(
  lead: paused ? {...leadRunJson(), 'status': 'paused'} : null,
  tasks: [
    {
      ...leadTaskJson(
        't1',
        state: state,
        finishedAt: state == 'done' ? leadAt(10, 0) : null,
      ),
      'handOver': handOver,
      if (state == 'done') 'changes': {'files': 2, 'additions': 3, 'deletions': 1},
    },
  ],
);

SessionEntry _session({AgentWorkStatus? work, bool running = true}) =>
    SessionEntry(
      id: 's1',
      name: 'Login fix',
      createdAt: 0,
      lastUsedAt: 0,
      archived: false,
      running: running,
      workStatus: work,
    );

/// [child] under the providers the hand over reads, on a phone or a desktop.
Future<List<Map<String, Object?>>> _pump(
  WidgetTester tester,
  LeadStateModel state,
  Widget child, {
  bool phone = false,
  AgentWorkStatus? work,
  List<SessionEntry>? sessions,
  Stream<LeadStateModel>? states,
}) async {
  tester.view.devicePixelRatio = 1;
  tester.view.physicalSize = phone
      ? const Size(390, 900)
      : const Size(1000, 900);
  addTearDown(tester.view.reset);
  final sent = <Map<String, Object?>>[];
  final container = ProviderContainer(
    overrides: [
      ...leadTestOverrides(state: state, sentLog: sent),
      leadStateProvider.overrideWith(
        (ref, id) => states ?? Stream.value(state),
      ),
      leadSupportedForEntryProvider.overrideWith((ref, id) => true),
      selectedRegistrationIdProvider.overrideWithValue('p'),
      freshSessionsStateProvider.overrideWithValue(
        SessionsState(
          projectId: 'p',
          sessions: sessions ?? [_session(work: work)],
        ),
      ),
    ],
  );
  addTearDown(container.dispose);
  container.read(activeSessionIdProvider.notifier).set('s1');
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        theme: buildAbTheme(),
        builder: appToastHostBuilder,
        home: Scaffold(
          body: AbCarbonScope(
            density: phone ? CarbonDensity.touch : CarbonDensity.compact,
            child: Align(alignment: Alignment.topLeft, child: child),
          ),
        ),
      ),
    ),
  );
  await tester.pump();
  await tester.pump();
  return sent;
}

Finder _button(String label) =>
    find.byWidgetPredicate((w) => w is CarbonButton && w.label == label);

Finder _link(String label) =>
    find.byWidgetPredicate((w) => w is CarbonLink && w.label == label);

Widget _panel() => SizedBox(
  height: 880,
  child: LeadTaskPanel(
    sessionId: 's-lead',
    taskId: 't1',
    onBack: () {},
    onAnswer: (_) {},
  ),
);

Future<void> _confirm(WidgetTester tester, String body) async {
  await tester.tap(_button(kLeadHandOverTakeNow));
  await tester.pumpAndSettle();
  expect(find.text(body), findsOneWidget);
  await tester.tap(_button(kLeadHandOverTakeNow).last);
  await tester.pumpAndSettle();
}

void main() {
  for (final phone in [false, true]) {
    final on = phone ? 'phone' : 'desktop';

    testWidgets('waiting for the reply on $on: take it now or cancel', (
      tester,
    ) async {
      final sent = await _pump(
        tester,
        _state(_handOver('waiting')),
        const LeadHandOverBanner(),
        phone: phone,
        work: AgentWorkStatus.working,
      );
      expect(find.text(kLeadHandOverWaitingReply), findsOneWidget);
      if (phone) {
        for (final label in [kLeadHandOverTakeNow, kLeadHandOverCancel]) {
          expect(
            tester.getSize(_button(label)).height,
            greaterThanOrEqualTo(44),
          );
        }
      }
      await _confirm(tester, kLeadHandOverTakeNowReplyBody);
      expect(sent.single['kind'], LeadActionKind.handOverNow);
      await tester.tap(_button(kLeadHandOverCancel));
      await tester.pumpAndSettle();
      expect(sent.last, {
        'kind': LeadActionKind.cancelHandOver,
        'taskId': 't1',
      });
      expect(find.text(kLeadHandOverCancelled), findsOneWidget);
    });

    testWidgets('waiting for an answer on $on: the task page opens it', (
      tester,
    ) async {
      final sent = await _pump(
        tester,
        _state(_handOver('waiting')),
        _panel(),
        phone: phone,
        work: AgentWorkStatus.attention,
      );
      expect(
        find.text(leadHandOverWaitingAnswerIn('Login fix')),
        findsOneWidget,
      );
      expect(_link(kLeadHandOverAnswer), findsOneWidget);
      await tester.ensureVisible(_button(kLeadHandOverTakeNow));
      await _confirm(tester, kLeadHandOverTakeNowQuestionBody);
      expect(sent.map((a) => a['kind']), contains(LeadActionKind.handOverNow));
    });
  }

  testWidgets('in the session itself there is no link to it', (tester) async {
    await _pump(
      tester,
      _state(_handOver('waiting')),
      const LeadHandOverBanner(),
      work: AgentWorkStatus.attention,
    );
    expect(find.text(kLeadHandOverWaitingAnswer), findsOneWidget);
    expect(_link(kLeadHandOverAnswer), findsNothing);
  });

  testWidgets('a chosen take is not offered again', (tester) async {
    await _pump(
      tester,
      _state(_handOver('waiting', now: true)),
      const LeadHandOverBanner(),
    );
    expect(find.text(kLeadHandOverRestarting), findsOneWidget);
    expect(_button(kLeadHandOverTakeNow), findsNothing);
    expect(_button(kLeadHandOverCancel), findsOneWidget);
  });

  testWidgets('restarting offers nothing', (tester) async {
    await _pump(
      tester,
      _state(_handOver('restarting')),
      const LeadHandOverBanner(),
    );
    expect(find.text(kLeadHandOverRestarting), findsOneWidget);
    expect(find.byType(CarbonButton), findsNothing);
  });

  testWidgets('a failure speaks in the app\'s words and can be retried', (
    tester,
  ) async {
    const code = 'HAND_OVER_NO_CONVERSATION';
    final sent = await _pump(
      tester,
      _state(_handOver('planned', failedCode: code)),
      const LeadHandOverBanner(),
      sessions: [_session(running: false)],
    );
    expect(
      find.text('${leadErrorText(code)} $kLeadHandOverSessionStopped'),
      findsOneWidget,
    );
    expect(find.textContaining('raw bridge text'), findsNothing);
    await tester.tap(_button(kLeadTryAgain));
    await tester.pump();
    expect(sent.single, {'kind': LeadActionKind.handOverNow, 'taskId': 't1'});
    await tester.tap(find.bySemanticsLabel(kLeadHandOverHide));
    await tester.pump();
    expect(find.byType(LeadHandOverStatus), findsNothing);
  });

  testWidgets('a paused task shows nothing in the session', (tester) async {
    await _pump(
      tester,
      _state(_handOver('waiting'), state: 'paused'),
      const LeadHandOverBanner(),
    );
    expect(find.byType(LeadHandOverStatus), findsNothing);
  });

  testWidgets('the task card says what it waits for', (tester) async {
    final state = _state(_handOver('waiting'));
    await _pump(
      tester,
      state,
      LeadTaskCardRow(
        task: state.tasks.single,
        kind: LeadTaskRowKind.card,
        state: state,
        onOpenTask: (_) {},
        onReply: (_) {},
      ),
      work: AgentWorkStatus.working,
    );
    expect(
      find.text(leadHandOverWaitingReplyIn('Login fix')),
      findsOneWidget,
    );
  });

  for (final (name, handOver, work, mark) in [
    (
      'failed',
      _handOver('planned', failedCode: 'HAND_OVER_FAILED'),
      null,
      kLeadStateFailed,
    ),
    (
      'waiting for an answer',
      _handOver('waiting'),
      AgentWorkStatus.attention,
      kLeadStateNeedsYou,
    ),
    (
      'waiting for a reply',
      _handOver('waiting'),
      AgentWorkStatus.working,
      kLeadStateWorking,
    ),
  ]) {
    testWidgets('the card of a hand over $name is marked $mark', (
      tester,
    ) async {
      final state = _state(handOver);
      await _pump(
        tester,
        state,
        LeadTaskCardRow(
          task: state.tasks.single,
          kind: LeadTaskRowKind.card,
          state: state,
          onOpenTask: (_) {},
          onReply: (_) {},
        ),
        work: work,
      );
      final marks = [
        for (final w in tester.widgetList<LeadGlyph>(find.byType(LeadGlyph)))
          w.semanticLabel ?? leadStateWord(w.state),
        for (final _ in tester.widgetList(find.byType(LeadFailedGlyph)))
          kLeadStateFailed,
      ];
      expect(marks, [mark]);
    });
  }

  testWidgets('an idle session is taken without asking', (tester) async {
    final sent = await _pump(
      tester,
      _state(_handOver('waiting')),
      const LeadHandOverBanner(),
    );
    expect(find.text(kLeadHandOverWaiting), findsOneWidget);
    await tester.tap(_button(kLeadHandOverTakeNow));
    await tester.pumpAndSettle();
    expect(find.byType(CarbonModal), findsNothing);
    expect(sent.single['kind'], LeadActionKind.handOverNow);
  });

  testWidgets('while the orchestrator is paused it can only be cancelled', (
    tester,
  ) async {
    final paused = leadWaitLine(const LeadWaitOrchestratorPaused());
    await _pump(
      tester,
      _state(_handOver('waiting'), paused: true),
      const LeadHandOverBanner(),
      work: AgentWorkStatus.working,
    );
    expect(find.text(paused), findsOneWidget);
    expect(_button(kLeadHandOverTakeNow), findsNothing);
    expect(_button(kLeadHandOverCancel), findsOneWidget);
  });

  testWidgets('a failure is not retried while the orchestrator is paused', (
    tester,
  ) async {
    final paused = leadWaitLine(const LeadWaitOrchestratorPaused());
    await _pump(
      tester,
      _state(
        _handOver('planned', failedCode: 'HAND_OVER_FAILED'),
        paused: true,
      ),
      const LeadHandOverBanner(),
    );
    expect(find.textContaining(paused), findsOneWidget);
    expect(_button(kLeadTryAgain), findsNothing);
  });

  testWidgets('a session that is gone offers only to cancel the task', (
    tester,
  ) async {
    const code = 'HAND_OVER_NO_SESSION';
    final sent = await _pump(
      tester,
      _state(_handOver('planned', failedCode: code)),
      _panel(),
      sessions: const [],
    );
    expect(find.text(leadErrorText(code)), findsOneWidget);
    expect(_button(kLeadTryAgain), findsNothing);
    expect(_link(kLeadOpenSession), findsNothing);
    await tester.tap(_button(kLeadCancelTask));
    await tester.pump();
    expect(sent.last['kind'], LeadActionKind.cancelTask);
  });

  testWidgets('the task page links to the session while it waits', (
    tester,
  ) async {
    await _pump(
      tester,
      _state(_handOver('waiting')),
      _panel(),
      work: AgentWorkStatus.working,
    );
    expect(_link(kLeadOpenSession), findsOneWidget);
  });

  testWidgets('a wait can be hidden, and its failure shows again', (
    tester,
  ) async {
    final states = StreamController<LeadStateModel>();
    addTearDown(states.close);
    states.add(_state(_handOver('waiting')));
    await _pump(
      tester,
      _state(_handOver('waiting')),
      const LeadHandOverBanner(),
      states: states.stream,
    );
    await tester.tap(find.bySemanticsLabel(kLeadHandOverHide));
    await tester.pump();
    expect(find.byType(LeadHandOverStatus), findsNothing);
    states.add(_state(_handOver('planned', failedCode: 'HAND_OVER_FAILED')));
    await tester.pumpAndSettle();
    expect(_button(kLeadTryAgain), findsOneWidget);
  });

  testWidgets('a paused task whose session was given back cannot resume', (
    tester,
  ) async {
    await _pump(
      tester,
      _state(_handOver('released'), state: 'paused'),
      _panel(),
    );
    expect(_button(kLeadResume), findsNothing);
    expect(_button(kLeadPause), findsNothing);
  });

  testWidgets('a handed-over task ready for review has no file list and takes '
      'no more changes once given back', (tester) async {
    final state = _state(_handOver('released'), state: 'done');
    await _pump(tester, state, _panel());
    expect(find.text(kLeadChangedFilesHeading), findsNothing);
    expect(find.byType(CarbonTextInput), findsNothing);
    expect(leadTaskTakesMessages(state.tasks.single), isFalse);
    expect(leadMessageTargets(state), isEmpty);
  });

  test('a record of a task taken back says so', () {
    final record = LeadDoneRecord.fromJson({
      ...leadDoneRecordJson('t1', state: 'cancelled'),
      'takenBack': true,
    })!;
    expect(leadDoneRowLabel(record, 'today'), leadTakenBackOn('today'));
    expect(leadDoneRecordWhen(record, 'today'), leadTakenBackOn('today'));
    expect(leadDoneRecordStatus(record), startsWith(kLeadHandOverTakenBack));
  });

  // Last in the file: a loaded font stays loaded for every test after it.
  group('with the real font', () {
    setUpAll(loadCarbonFonts);

    testWidgets('on a phone the buttons take one row over the terminal', (
      tester,
    ) async {
      await _pump(
        tester,
        _state(_handOver('waiting')),
        const LeadHandOverBanner(),
        phone: true,
        work: AgentWorkStatus.working,
      );
      expect(
        tester.getTopLeft(_button(kLeadHandOverCancel)).dy,
        tester.getTopLeft(_button(kLeadHandOverTakeNow)).dy,
      );
    });
  });
}
