// The session overflow menu's mode row: what an unanswered capability does to
// it, and the one thing that outranks the answer.
import 'package:antgrid/models/session_entry.dart';
import 'package:antgrid/providers/focused_tools.dart';
import 'package:antgrid/providers/sessions.dart';
import 'package:antgrid/widgets/session_mode_control.dart';
import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/prefs_test_mock.dart';

SessionEntry _session({required String mode, String? tool}) => SessionEntry(
  id: 'session-1',
  name: 'Session 1',
  createdAt: 0,
  lastUsedAt: 0,
  archived: false,
  running: true,
  mode: mode,
  tool: tool,
);

Future<CarbonMenuItem> _pumpEntry(
  WidgetTester tester, {
  required SessionEntry session,
  required bool? chatCapable,
}) async {
  CarbonMenuEntry? entry;
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        activeSessionProvider.overrideWithValue(session),
        focusedMachineToolsProvider.overrideWith(
          (ref) async => const FocusedTools(),
        ),
        focusedToolChatCapableProvider(
          session.tool,
        ).overrideWith((ref) => chatCapable),
      ],
      child: MaterialApp(
        home: Consumer(
          builder: (context, ref, _) {
            entry = sessionModeMenuEntry(context, ref);
            return const SizedBox.shrink();
          },
        ),
      ),
    ),
  );
  await tester.pump();
  return entry! as CarbonMenuItem;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(useInMemoryPrefs);

  testWidgets('a session running in chat mode can always switch back', (
    tester,
  ) async {
    // Proof by existence outranks the advert: a chat session's agent can chat,
    // and leaving it for the terminal is never gated.
    final item = await _pumpEntry(
      tester,
      session: _session(mode: 'chat', tool: 'kilo'),
      chatCapable: null,
    );
    expect(item.label, 'Switch to terminal');
    expect(item.onPressed, isNotNull);
  });

  testWidgets('an unanswered capability blames neither the agent nor the '
      'bridge alone', (tester) async {
    // The same null covers a machine that hasn't reported yet and a bridge too
    // old to carry the field; only the second is the user's to fix.
    final item = await _pumpEntry(
      tester,
      session: _session(mode: 'terminal', tool: 'kilo'),
      chatCapable: null,
    );
    expect(item.label, 'Switch to chat');
    expect(item.onPressed, isNull);
    expect(item.disabledReason, contains("hasn't said"));
    expect(item.disabledReason, contains('still be connecting'));
  });

  testWidgets('a described incapable agent names the agent', (tester) async {
    final item = await _pumpEntry(
      tester,
      session: _session(mode: 'terminal', tool: 'kilo'),
      chatCapable: false,
    );
    expect(item.onPressed, isNull);
    expect(item.disabledReason, "kilo doesn't support chat sessions.");
  });

  testWidgets('a capable agent can switch to chat', (tester) async {
    final item = await _pumpEntry(
      tester,
      session: _session(mode: 'terminal', tool: 'kilo'),
      chatCapable: true,
    );
    expect(item.onPressed, isNotNull);
  });
}
