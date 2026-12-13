// The Lead's pause menu is mounted in the panel header on every form factor.
import 'package:antgrid/models/session_entry.dart';
import 'package:antgrid/providers/providers.dart';
import 'package:antgrid/providers/sessions.dart';
import 'package:antgrid/providers/value_controller.dart';
import 'package:antgrid/widgets/agent_panel.dart';
import 'package:antgrid/widgets/lead/lead_pause_menu.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/prefs_test_mock.dart';
import '../helpers/test_store_overrides.dart';

SessionEntry _row({String? leadTaskId}) => SessionEntry(
  id: 't1',
  name: 'row',
  createdAt: 0,
  lastUsedAt: 0,
  archived: false,
  running: true,
  leadTaskId: leadTaskId,
);

Future<void> _pump(
  WidgetTester tester,
  SessionEntry row, {
  Size size = const Size(1000, 800),
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);

  final stores = await buildTestStoreOverrides();
  addTearDown(stores.close);

  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        ...stores.overrides,
        activeSessionIdProvider.overrideWith(() => ValueController('t1')),
        activeSessionProvider.overrideWithValue(row),
      ],
      child: const MaterialApp(home: Scaffold(body: AgentPanel())),
    ),
  );
  await tester.pump();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(useInMemoryPrefs);

  testWidgets('the pause menu is in the header on a phone as on a desktop', (
    tester,
  ) async {
    await _pump(tester, _row());
    expect(find.byType(LeadPauseMenu), findsOneWidget);
    await _pump(tester, _row(), size: const Size(400, 800));
    await tester.pump();
    expect(find.byType(LeadPauseMenu), findsOneWidget);
  });
}
