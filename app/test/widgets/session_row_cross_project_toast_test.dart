// Tapping a session row whose project is not the focused one goes through the
// drawer's activation. That returns false both when the project cannot be
// found and when the tap is a re-tap on a machine already being dialled (which
// speaks for itself), so the row's "no longer available" toast must only
// follow the first.
import 'package:antgrid/design/ab_carbon.dart';
import 'package:antgrid/models/drawer_entry.dart';
import 'package:antgrid/models/session_entry.dart';
import 'package:antgrid/providers/agent_transport.dart';
import 'package:antgrid/providers/drawer_entries.dart';
import 'package:antgrid/providers/providers.dart';
import 'package:antgrid/providers/ui_attention_providers.dart';
import 'package:antgrid/storage/recent_agents_store.dart';
import 'package:antgrid/widgets/session_row.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';

import '../helpers/prefs_test_mock.dart';
import '../helpers/test_store_overrides.dart';
import '../helpers/toast_host.dart';

const _machine = 'machine-uuid';
const _entry = SessionEntry(
  id: 'sess-1',
  name: 'Fix auth bug',
  createdAt: 0,
  lastUsedAt: 0,
  archived: false,
  running: false,
);

final _agent = RecentAgent(
  agentDeviceId: _machine,
  agentLabel: 'Desk',
  agentEd25519Pubkey: 'pk',
  relayUrl: 'wss://relay.invalid',
  pairedAt: DateTime(2026),
  lastConnectedAt: DateTime(2026),
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(useInMemoryPrefs);

  Future<void> pumpRow(
    WidgetTester tester, {
    required String entryId,
    required List<DrawerEntry> entries,
    List<Override> extra = const [],
  }) async {
    final stores = await buildTestStoreOverrides();
    addTearDown(stores.close);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          ...stores.overrides,
          drawerEntriesProvider.overrideWithValue(entries),
          selectedRegistrationIdProvider.overrideWithValue('$_machine.other'),
          ...extra,
        ],
        child: MaterialApp(
          builder: appToastHostBuilder,
          home: AbCarbonScope(
            child: Scaffold(
              body: SessionRow(entryId: entryId, session: _entry),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('a re-tap on a machine already being dialled shows no '
      '"no longer available" toast', (tester) async {
    await pumpRow(
      tester,
      entryId: _machine,
      entries: [RemoteAgentEntry(_agent)],
      extra: [
        focusedIsRelayProvider.overrideWithValue(true),
        focusedAgentBlockedProvider.overrideWithValue(false),
        agentReachabilityProvider.overrideWithValue(
          AgentReachability.connecting,
        ),
      ],
    );

    await tester.tap(find.byType(SessionRow));
    await tester.pump();
    await tester.pump();

    expect(find.textContaining('no longer available'), findsNothing);

    await tester.pump(const Duration(seconds: 10));
    await tester.pumpAndSettle();
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a project that is gone reports it', (tester) async {
    await pumpRow(tester, entryId: 'vanished-project', entries: const []);

    await tester.tap(find.byType(SessionRow));
    await tester.pump();
    await tester.pump();

    expect(find.textContaining('no longer available'), findsOneWidget);

    await tester.pump(const Duration(seconds: 10));
    await tester.pumpAndSettle();
    await tester.pumpWidget(const SizedBox());
  });
}
