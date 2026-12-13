// A session action whose outcome is unknown offers a Retry that reuses its
// request id, and one that never left says so instead.
import 'package:antgrid_relay_client/antgrid_relay_client.dart' show SendOutcome;
import 'package:antgrid/design/ab_carbon.dart';
import 'package:antgrid/models/session_entry.dart';
import 'package:antgrid/project/project_session.dart';
import 'package:antgrid/project/project_session_registry.dart';
import 'package:antgrid/providers/agent_transport.dart';
import 'package:antgrid/storage/cached_sessions_store.dart';
import '../helpers/fake_agent_transport.dart';
import 'package:antgrid/widgets/session_row.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/prefs_test_mock.dart';
import '../helpers/toast_host.dart';
import '../helpers/test_store_overrides.dart';

const _projectId = 'p';
const _sessionId = 'sess-1';

/// A stopped managed-worktree session the bridge has already flagged as having
/// lost its checkout. The flag is NOT what gates the affordance — the tap is
/// always attempted (see the row) — it is just the shape a user meets this in.
const _entry = SessionEntry(
  id: _sessionId,
  name: 'Fix auth bug',
  createdAt: 0,
  lastUsedAt: 0,
  archived: false,
  running: false,
  checkoutId: 'wt-1',
  checkoutKind: 'managed-worktree',
  checkoutState: 'missing',
);

Future<ProjectSession> _session(
  FakeAgentTransport transport,
  CachedSessionsStore cache,
) async => ProjectSession(
  projectId: _projectId,
  transport: transport,
  mode: ProjectSessionMode.local,
  cachedSessionsStore: cache,
  onClose: () async => await transport.dispose(),
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(useInMemoryPrefs);

  Future<void> pumpRow(
    WidgetTester tester,
    FakeAgentTransport transport,
  ) async {
    final cache = await CachedSessionsStore.open();
    final session = await _session(transport, cache);
    final stores = await buildTestStoreOverrides();
    addTearDown(stores.close);
    final container = ProviderContainer(
      overrides: [
        ...stores.overrides,
        selectedRegistrationIdProvider.overrideWithValue(_projectId),
        projectSessionProvider.overrideWith((ref, id) async => session),
      ],
    );
    addTearDown(container.dispose);
    await container.read(projectSessionProvider(_projectId).future);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          builder: appToastHostBuilder,
          home: AbCarbonScope(
            child: const Scaffold(
              body: SessionRow(entryId: _projectId, session: _entry),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('an unanswered start offers Retry, which resends the same id', (
    tester,
  ) async {
    final transport = FakeAgentTransport();
    await pumpRow(tester, transport);

    await tester.tap(find.byType(SessionRow));
    await tester.pump();
    await tester.pump();
    final first = transport.sent.singleWhere(
      (m) => m['type'] == 'session:start',
    );

    await tester.pump(const Duration(seconds: 16));
    await tester.pump();
    expect(find.textContaining("The agent didn't answer"), findsOneWidget);
    expect(find.text('Retry'), findsOneWidget);

    await tester.tap(find.text('Retry'));
    await tester.pump();
    await tester.pump();
    final starts = transport.sent.where((m) => m['type'] == 'session:start');
    expect(starts, hasLength(2));
    expect(starts.last['requestId'], first['requestId']);

    await tester.pump(const Duration(seconds: 16));
    await tester.pumpAndSettle(const Duration(seconds: 10));
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a start that never left says so and offers no Retry', (
    tester,
  ) async {
    final transport = FakeAgentTransport();
    await pumpRow(tester, transport);
    transport.forcedSendOutcome = SendOutcome.notConnected;

    await tester.tap(find.byType(SessionRow));
    await tester.pump();
    await tester.pump();

    expect(find.textContaining("Not sent"), findsOneWidget);
    expect(find.textContaining("isn't connected"), findsOneWidget);
    expect(find.text('Retry'), findsNothing);
    expect(
      transport.sent.where((m) => m['type'] == 'session:start'),
      isEmpty,
    );

    await tester.pumpAndSettle(const Duration(seconds: 10));
    await tester.pumpWidget(const SizedBox());
  });
}
