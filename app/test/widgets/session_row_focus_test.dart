// The inline rename editor is bare, so the row has to draw its own focus
// indicator; and a confirmed delete must not strand keyboard focus on the kebab
// that the delete mark unmounts.
import 'package:antgrid/design/ab_carbon.dart';
import 'package:antgrid/models/session_entry.dart';
import 'package:antgrid/project/project_session.dart';
import 'package:antgrid/project/project_session_registry.dart';
import 'package:antgrid/providers/agent_transport.dart';
import 'package:antgrid/storage/cached_sessions_store.dart';
import 'package:antgrid/widgets/session_row.dart';
import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/fake_agent_transport.dart';
import '../helpers/prefs_test_mock.dart';
import '../helpers/test_store_overrides.dart';
import '../helpers/toast_host.dart';

const _projectId = 'proj-row-focus';

SessionEntry _session(String id) => SessionEntry(
  id: id,
  name: 'Session $id',
  createdAt: 0,
  lastUsedAt: 0,
  archived: false,
  running: true,
  checkoutId: 'co-$id',
  checkoutKind: 'managed-worktree',
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(useInMemoryPrefs);

  Future<FakeAgentTransport> pumpRows(WidgetTester tester) async {
    final transport = FakeAgentTransport();
    final cache = await CachedSessionsStore.open();
    final session = ProjectSession(
      projectId: _projectId,
      transport: transport,
      mode: ProjectSessionMode.local,
      cachedSessionsStore: cache,
      onClose: () async => await transport.dispose(),
    );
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
    container
        .read(projectSessionRegistryProvider.notifier)
        .touch(_projectId, isLocal: true);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          builder: appToastHostBuilder,
          home: AbCarbonScope(
            child: Scaffold(
              body: Column(
                children: [
                  SessionRow(
                    key: const ValueKey('first'),
                    entryId: _projectId,
                    session: _session('a'),
                  ),
                  SessionRow(
                    key: const ValueKey('second'),
                    entryId: _projectId,
                    session: _session('b'),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    return transport;
  }

  testWidgets('the rename editor draws a focus ring', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    try {
      await pumpRows(tester);

      final first = find.byKey(const ValueKey('first'));
      await tester.tap(first);
      await tester.pump(kDoubleTapMinTime);
      await tester.tap(first);
      await tester.pumpAndSettle();
      expect(find.byType(TextField), findsOneWidget);

      final ring = tester.widget<CarbonFocusRing>(
        find.descendant(of: first, matching: find.byType(CarbonFocusRing)),
      );
      expect(ring.visible, isTrue);
      await tester.pumpWidget(const SizedBox());
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });

  testWidgets('confirming a delete from the kebab leaves focus on another row', (
    tester,
  ) async {
    final transport = await pumpRows(tester);

    final first = find.byKey(const ValueKey('first'));
    await tester.tap(
      find.descendant(of: first, matching: find.byType(CarbonOverflowMenu)),
    );
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Delete'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Delete'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));

    expect(
      find.descendant(of: first, matching: find.byType(CarbonOverflowMenu)),
      findsNothing,
    );
    final focusContext = FocusManager.instance.primaryFocus?.context;
    expect(focusContext, isNotNull);
    final inFirst = find
        .descendant(of: first, matching: find.byType(Focus))
        .evaluate()
        .any((e) => e == focusContext);
    expect(inFirst, isFalse);
    var inSecond = false;
    focusContext!.visitAncestorElements((e) {
      inSecond = e.widget.key == const ValueKey('second');
      return !inSecond;
    });
    expect(inSecond, isTrue);

    // Settles the request so its timeout timer does not outlive the test.
    transport.emit('session:result', {
      'requestId': transport.sent.lastWhere(
        (m) => m['type'] == 'session:delete',
      )['requestId'],
      'ok': false,
      'error': 'refused',
      'errorCode': 'UNKNOWN',
      'checkoutId': 'co-a',
    });
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
  });
}
