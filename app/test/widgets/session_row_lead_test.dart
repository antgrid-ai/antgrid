import 'package:antgrid/design/ab_carbon.dart';
import 'package:antgrid/models/session_entry.dart';
import 'package:antgrid/project/project_session.dart';
import 'package:antgrid/project/project_session_registry.dart';
import 'package:antgrid/providers/agent_transport.dart';
import 'package:antgrid/providers/lead_sidebar.dart';
import 'package:antgrid/storage/cached_sessions_store.dart';
import 'package:antgrid/widgets/session_row.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/fake_agent_transport.dart';
import '../helpers/prefs_test_mock.dart';

const _projectId = 'proj-lead-row';

const _entry = SessionEntry(
  id: 'w1',
  name: 'Add the limiter',
  createdAt: 0,
  lastUsedAt: 0,
  archived: false,
  running: true,
  leadTaskId: 't1',
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(useInMemoryPrefs);

  testWidgets('a listed worker shows · for its task on the second line', (
    tester,
  ) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    try {
      final transport = FakeAgentTransport();
      final cache = await CachedSessionsStore.open();
      addTearDown(cache.close);
      final projectSession = ProjectSession(
        projectId: _projectId,
        transport: transport,
        mode: ProjectSessionMode.local,
        cachedSessionsStore: cache,
        onClose: () async => await transport.dispose(),
      );
      addTearDown(projectSession.close);
      final container = ProviderContainer(
        overrides: [
          selectedRegistrationIdProvider.overrideWithValue(_projectId),
          projectSessionProvider.overrideWith(
            (ref, id) async => projectSession,
          ),
          sessionLeadTagProvider.overrideWith((ref, k) => '· for Rate limit'),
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
          child: const MaterialApp(
            home: AbCarbonScope(
              child: Scaffold(
                body: SizedBox(
                  width: 300,
                  child: SessionRow(
                    entryId: _projectId,
                    session: _entry,
                    projectName: 'antgrid',
                  ),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pump();
      await tester.pump();

      final name = tester.getTopLeft(find.text('Add the limiter'));
      final tag = tester.getTopLeft(find.text('· for Rate limit'));
      expect(tag.dy, greaterThan(name.dy));
      await tester.pumpWidget(const SizedBox());
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });
}
