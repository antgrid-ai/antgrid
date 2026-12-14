// An explicit open is the only focus the bridge counts toward a session's user
// recency, and a session still copying attachments must never be started bare
// by an auto-start path. Both are properties of the call sites, so they are
// pinned here per site: the row tap, the kebab, and the workspace bootstrap.
import 'package:antgrid/design/ab_carbon.dart';
import 'package:antgrid/models/session_entry.dart';
import 'package:antgrid/project/project_session.dart';
import 'package:antgrid/project/project_session_registry.dart';
import 'package:antgrid/providers/agent_transport.dart';
import 'package:antgrid/providers/session_start_hold.dart';
import 'package:antgrid/providers/sessions.dart';
import 'package:antgrid/providers/value_controller.dart';
import 'package:antgrid/providers/visible_surface.dart';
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
import '../helpers/workspace_shell_harness.dart';

const _projectId = 'p';
const _sessionId = 'sess-1';

SessionEntry _stopped({String id = _sessionId}) => SessionEntry(
  id: id,
  name: 'Fix auth bug',
  createdAt: 0,
  lastUsedAt: 0,
  archived: false,
  running: false,
);

class _Held extends SessionStartHold {
  _Held(this.ids);
  final Set<String> ids;
  @override
  Set<String> build() => ids;
}

Map<String, dynamic> _stoppedJson(String id) => {
  'id': id,
  'name': id,
  'createdAt': 0,
  'lastUsedAt': 0,
  'archived': false,
  'running': false,
  'mode': 'terminal',
};

void _answerList(FakeAgentTransport transport, List<String> ids) {
  for (final list in transport.sent.where((m) => m['type'] == 'session:list')) {
    transport.emit('session:list:result', {
      'requestId': list['requestId'],
      'sessions': [for (final id in ids) _stoppedJson(id)],
    });
  }
}

void _answerStarts(FakeAgentTransport transport) {
  for (final start in transport.sent.where((m) => m['type'] == 'session:start')) {
    transport.emit('session:result', {
      'requestId': start['requestId'],
      'ok': true,
      'session': {
        ..._stoppedJson(start['sessionId'] as String),
        'running': true,
      },
    });
  }
}

List<Map<String, dynamic>> _ofType(FakeAgentTransport t, String type) =>
    t.sent.where((m) => m['type'] == type).toList();

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(useInMemoryPrefs);

  Future<ProviderContainer> pumpRow(
    WidgetTester tester,
    FakeAgentTransport transport, {
    Set<String> held = const {},
    SessionEntry? session,
    String entryId = _projectId,
    GlobalKey<ScaffoldState>? drawerScaffold,
  }) async {
    final cache = await CachedSessionsStore.open();
    final projectSession = ProjectSession(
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
        projectSessionProvider.overrideWith((ref, id) async => projectSession),
        if (held.isNotEmpty)
          sessionStartHoldProvider.overrideWith(() => _Held(held)),
      ],
    );
    addTearDown(container.dispose);
    await container.read(projectSessionProvider(_projectId).future);
    container
        .read(projectSessionRegistryProvider.notifier)
        .touch(_projectId, isLocal: true);

    final row = SessionRow(entryId: entryId, session: session ?? _stopped());
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          builder: appToastHostBuilder,
          home: AbCarbonScope(
            child: Scaffold(
              key: drawerScaffold,
              drawer: drawerScaffold == null ? null : Drawer(child: row),
              body: drawerScaffold == null ? row : const SizedBox.expand(),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    return container;
  }

  group('the row tap', () {
    testWidgets('focuses with opened: true', (tester) async {
      final transport = FakeAgentTransport();
      await pumpRow(
        tester,
        transport,
        session: _stopped().copyWith(running: true),
      );

      await tester.tap(find.byType(SessionRow));
      await tester.pump();
      await tester.pump();

      final focus = _ofType(transport, 'session:focus');
      expect(focus, isNotEmpty);
      expect(focus.last['opened'], isTrue);
      await tester.pumpAndSettle();
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('on a held session focuses without sending session:start', (
      tester,
    ) async {
      final transport = FakeAgentTransport();
      final container = await pumpRow(tester, transport, held: {_sessionId});

      await tester.tap(find.byType(SessionRow));
      await tester.pump();
      await tester.pump();

      expect(_ofType(transport, 'session:start'), isEmpty);
      expect(_ofType(transport, 'session:focus'), isNotEmpty);
      expect(container.read(activeSessionIdProvider), _sessionId);
      await tester.pumpAndSettle();
      await tester.pumpWidget(const SizedBox());
    });
  });

  group('a tap in the phone drawer', () {
    Future<(ProviderContainer, GlobalKey<ScaffoldState>)> pumpInOpenDrawer(
      WidgetTester tester,
      FakeAgentTransport transport, {
      String entryId = _projectId,
    }) async {
      final key = GlobalKey<ScaffoldState>();
      final container = await pumpRow(
        tester,
        transport,
        session: _stopped().copyWith(running: true),
        entryId: entryId,
        drawerScaffold: key,
      );
      key.currentState!.openDrawer();
      await tester.pumpAndSettle();
      expect(key.currentState!.isDrawerOpen, isTrue);
      return (container, key);
    }

    testWidgets('closes the drawer at once and asks for the agent page', (
      tester,
    ) async {
      final transport = FakeAgentTransport();
      final (container, key) = await pumpInOpenDrawer(tester, transport);

      await tester.tap(find.byType(SessionRow));
      await tester.pump();
      // Shut before the open has done anything visible.
      expect(key.currentState!.isDrawerOpen, isFalse);
      await tester.pump();

      expect(container.read(activeSessionIdProvider), _sessionId);
      final stamp = container.read(pendingAgentPageProvider);
      expect(stamp?.value, isTrue);
      expect(stamp?.target, container.read(selectedTargetProvider));
      await tester.pumpAndSettle();
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('still reports a failed open after the drawer has gone', (
      tester,
    ) async {
      final transport = FakeAgentTransport();
      final (container, _) = await pumpInOpenDrawer(
        tester,
        transport,
        entryId: 'gone-project',
      );

      await tester.tap(find.byType(SessionRow));
      await tester.pumpAndSettle();

      expect(find.byType(SessionRow), findsNothing);
      expect(
        find.text(
          'Could not open "Fix auth bug" — its project is no longer '
          'available.',
        ),
        findsOneWidget,
      );
      expect(container.read(pendingAgentPageProvider), isNull);

      await tester.pump(const Duration(seconds: 9));
      await tester.pumpAndSettle();
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('a row outside a drawer leaves the page alone', (tester) async {
      final transport = FakeAgentTransport();
      final container = await pumpRow(
        tester,
        transport,
        session: _stopped().copyWith(running: true),
      );

      await tester.tap(find.byType(SessionRow));
      await tester.pumpAndSettle();

      expect(container.read(activeSessionIdProvider), _sessionId);
      expect(container.read(pendingAgentPageProvider), isNull);
      await tester.pumpWidget(const SizedBox());
    });
  });

  testWidgets('a failed cross-project activation says the project is gone', (
    tester,
  ) async {
    final transport = FakeAgentTransport();
    final container = await pumpRow(tester, transport, entryId: 'gone-project');

    await tester.tap(find.byType(SessionRow));
    await tester.pump();
    await tester.pump();

    expect(
      find.text(
        'Could not open "Fix auth bug" — its project is no longer '
        'available.',
      ),
      findsOneWidget,
    );
    expect(container.read(pendingActiveSessionIdProvider), isNull);

    await tester.pump(const Duration(seconds: 9));
    await tester.pumpAndSettle();
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('the kebab Start on a held session sends nothing and says why', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    final transport = FakeAgentTransport();
    await pumpRow(tester, transport, held: {_sessionId});

    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: Offset.zero);
    addTearDown(mouse.removePointer);
    await mouse.moveTo(tester.getCenter(find.byType(CarbonSideNavLink)));
    await tester.pump();
    await tester.tap(find.byType(CarbonOverflowMenu));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Start'));
    await tester.pump();
    await tester.pump();

    expect(_ofType(transport, 'session:start'), isEmpty);
    expect(find.text('Still copying files for this session.'), findsOneWidget);

    await tester.pump(const Duration(seconds: 9));
    await tester.pumpAndSettle();
    await tester.pumpWidget(const SizedBox());
    debugDefaultTargetPlatformOverride = null;
  });

  group('the workspace bootstrap', () {
    testWidgets('a pending id focuses with opened: true', (tester) async {
      final transport = FakeAgentTransport();
      await pumpWorkspaceShell(
        tester,
        transport: (_) => transport,
        extraOverrides: [
          pendingActiveSessionIdProvider.overrideWith(
            () => ValueController('session-1'),
          ),
        ],
      );
      await tester.pump();
      await tester.pump();
      _answerList(transport, ['session-1']);
      await tester.pump();
      _answerStarts(transport);
      await tester.pump();

      final focus = _ofType(transport, 'session:focus')
          .where((m) => m['sessionId'] == 'session-1')
          .toList();
      expect(focus, isNotEmpty);
      expect(focus.last['opened'], isTrue);
      await tester.pump(const Duration(seconds: 20));
    });

    testWidgets('the default pick focuses without opened', (tester) async {
      final transport = FakeAgentTransport();
      await pumpWorkspaceShell(tester, transport: (_) => transport);
      await tester.pump();
      await tester.pump();
      _answerList(transport, ['session-1']);
      await tester.pump();
      _answerStarts(transport);
      await tester.pump();

      final focus = _ofType(transport, 'session:focus')
          .where((m) => m['sessionId'] == 'session-1')
          .toList();
      expect(focus, isNotEmpty);
      expect(focus.any((m) => m.containsKey('opened')), isFalse);
      await tester.pump(const Duration(seconds: 20));
    });

    testWidgets('does not start a held session named by a pending id', (
      tester,
    ) async {
      final transport = FakeAgentTransport();
      await pumpWorkspaceShell(
        tester,
        transport: (_) => transport,
        extraOverrides: [
          sessionStartHoldProvider.overrideWith(() => _Held({'session-1'})),
          pendingActiveSessionIdProvider.overrideWith(
            () => ValueController('session-1'),
          ),
        ],
      );
      await tester.pump();
      await tester.pump();
      _answerList(transport, ['session-1']);
      await tester.pump();

      expect(_ofType(transport, 'session:start'), isEmpty);
      expect(_ofType(transport, 'session:focus'), isNotEmpty);
      await tester.pump(const Duration(seconds: 1));
    });

    testWidgets('does not auto-start a held session on landing', (
      tester,
    ) async {
      final transport = FakeAgentTransport();
      await pumpWorkspaceShell(
        tester,
        transport: (_) => transport,
        extraOverrides: [
          sessionStartHoldProvider.overrideWith(() => _Held({'session-1'})),
        ],
      );
      await tester.pump();
      await tester.pump();
      _answerList(transport, ['session-1']);
      await tester.pump();

      expect(_ofType(transport, 'session:start'), isEmpty);
      await tester.pump(const Duration(seconds: 1));
    });
  });
}
