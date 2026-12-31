import 'package:antgrid/lead/custom_instructions.dart';
import 'package:antgrid/lead/lead_strings.dart';
import 'package:antgrid/lead/lead_transcript_overlay.dart' show kLeadEventPrefix;
import 'package:antgrid/models/lead_state.dart';
import 'package:antgrid/models/session_target.dart';
import 'package:antgrid/providers/agent_transport.dart'
    show selectedTargetProvider;
import 'package:antgrid/services/agent_session_service.dart'
    show AgentSessionState, AgentTurn;
import 'package:antgrid/widgets/agent_transcript_view.dart';
import 'package:antgrid/widgets/lead/custom_instructions_editor.dart';
import 'package:antgrid/widgets/lead/lead_transcript_rows.dart';
import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../helpers/prefs_test_mock.dart';
import '../../lead/lead_fixtures.dart';
import 'custom_instructions_fake.dart';
import 'lead_chat_harness.dart';

const _kept = CustomInstructionsLoaded(
  CustomInstructions(text: 'Ask first.', revision: 'r1'),
);

const _block =
    '${kCustomInstructionsBlockStart}how they like to work.\n'
    '$kCustomInstructionsFenceOpen\nAsk first.\n$kCustomInstructionsFenceClose';

/// Each of [users] as a settled turn with a reply.
AgentSessionState _turns(List<String> users) => AgentSessionState(
  turns: [
    for (final (i, text) in users.indexed)
      AgentTurn(
        turnId: 't$i',
        items: [
          harnessItem('u$i', 'user', text),
          harnessItem('m$i', 'assistant', 'reply $i'),
        ],
        stopReason: 'end_turn',
        startedAt: DateTime(2026, 12, 12, 10, i),
        endedAt: DateTime(2026, 12, 12, 10, i, 30),
      ),
  ],
);

String _message(int n) => '[Antgrid · message ${harnessMessageId(n)}]\nask $n';

final _view = find.byWidgetPredicate(
  (w) => w is CarbonLink && w.label == kCustomInstructionsView,
);

Future<void> _pump(
  WidgetTester tester, {
  required AgentSessionState transcript,
  LeadStateModel? state,
  bool phone = false,
  SessionTarget focused = const LocalProject('p'),
  void Function()? onRead,
}) async {
  final rig = await pumpLeadChat(
    tester,
    transcript: transcript,
    state: state,
    phone: phone,
    overrides: instructionsOverrides(_kept, focused: null, onRead: onRead),
  );
  // Only once the chat is up: its loading frame asks after a focused machine's
  // link, which this harness has none of.
  rig.container.read(selectedTargetProvider.notifier).set(focused);
  await tester.pumpAndSettle();
}

void main() {
  setUp(() {
    useInMemoryPrefs();
    debugResetTranscriptExtensions();
    debugResetLeadTranscript();
    registerLeadTranscript();
  });
  tearDown(() {
    debugResetTranscriptExtensions();
    debugResetLeadTranscript();
  });

  for (final (name, focused, machineId) in <(String, SessionTarget, String?)>[
    ('this computer', const LocalProject('p'), null),
    (
      'another machine',
      const RemoteProject(machineUuid: 'm2', projectId: 'p'),
      'm2',
    ),
    ('a legacy target', const RemoteTarget.legacy('m2.p'), 'm2'),
  ]) {
    testWidgets('View opens the instructions of the project on $name', (
      tester,
    ) async {
      await _pump(
        tester,
        transcript: _turns(['$_block\n\n${_message(1)}']),
        focused: focused,
      );
      expect(find.text(kCustomInstructionsGiven), findsOneWidget);
      expect(find.text('ask 1'), findsOneWidget);
      expect(find.textContaining('BEGIN CUSTOM'), findsNothing);
      await tester.tap(_view);
      await tester.pumpAndSettle();
      final editor = tester.widget<CustomInstructionsEditor>(
        find.byType(CustomInstructionsEditor),
      );
      expect(editor.target.machineId, machineId);
      expect(editor.append, isNull);
      await unmountLeadChat(tester);
    });
  }

  testWidgets('the line shares the replies\' left edge, and View is easy to tap '
      'on a phone', (tester) async {
    await _pump(
      tester,
      transcript: _turns([
        _message(1),
        '$kLeadEventPrefix (newest last).\n\n$_block',
      ]),
      phone: true,
    );
    expect(
      tester.getTopLeft(find.text(kCustomInstructionsGiven)).dx,
      tester.getTopLeft(find.text('reply 1')).dx,
    );
    final view = tester.getSize(_view);
    expect(view.height, greaterThanOrEqualTo(44));
    expect(view.width, greaterThanOrEqualTo(44));
    await unmountLeadChat(tester);
  });

  testWidgets('a decision scrolled away and back does not ask the machine again', (
    tester,
  ) async {
    var reads = 0;
    await _pump(
      tester,
      transcript: _turns([for (var i = 0; i < 40; i++) _message(i)]),
      state: leadStateFixture(
        decisions: [
          leadDecisionJson(
            'd1',
            scope: 'project',
            taskId: null,
            at: DateTime(2026, 12, 12, 10, 1, 15).millisecondsSinceEpoch,
          ),
        ],
      ),
      onRead: () => reads++,
    );
    final everyProject = find.byWidgetPredicate(
      (w) => w is CarbonLink && w.label == kLeadDecisionEveryProject,
    );
    final chat = find.byType(AgentTranscriptView);
    for (var i = 0; i < 2; i++) {
      expect(everyProject, findsNothing);
      await tester.drag(chat, const Offset(0, 20000));
      await tester.pumpAndSettle();
      expect(everyProject, findsOneWidget);
      await tester.drag(chat, const Offset(0, -20000));
      await tester.pumpAndSettle();
    }
    expect(reads, 1);
    await unmountLeadChat(tester);
  });

  testWidgets('nothing to view once they are empty', (tester) async {
    await _pump(
      tester,
      transcript: _turns(['$kCustomInstructionsClearedNotice\n\n${_message(1)}']),
    );
    expect(find.text(kCustomInstructionsNowEmpty), findsOneWidget);
    expect(_view, findsNothing);
    await unmountLeadChat(tester);
  });

  testWidgets('a closed chat has the line and its link too', (tester) async {
    await _pump(
      tester,
      transcript: _turns(['$_block\n\n${_message(1)}']),
      state: leadStateFixture(
        lead: {
          'sessionId': kHarnessLeadSession,
          'tool': 'claude',
          'status': 'closed',
          'concurrency': 3,
        },
      ),
    );
    expect(find.text(kLeadClosedChat), findsOneWidget);
    expect(find.text('ask 1'), findsOneWidget);
    expect(_view, findsOneWidget);
    await unmountLeadChat(tester);
  });
}
