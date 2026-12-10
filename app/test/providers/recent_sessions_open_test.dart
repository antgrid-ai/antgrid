import 'package:antgrid/models/recent_session_row.dart';
import 'package:antgrid/models/session_entry.dart';
import 'package:antgrid/models/session_target.dart';
import 'package:antgrid/providers/agent_transport.dart';
import 'package:antgrid/providers/recent_sessions.dart';
import 'package:antgrid/providers/sessions.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets(
    'opening a session of the already-focused project selects it without '
    'leaving a queued pick behind',
    (tester) async {
      final container = ProviderContainer();
      addTearDown(container.dispose);
      container.read(selectedTargetProvider.notifier).set(LocalProject('p'));
      container.read(activeSessionIdProvider.notifier).set('a');

      late BuildContext context;
      await tester.pumpWidget(
        Builder(
          builder: (c) {
            context = c;
            return const SizedBox();
          },
        ),
      );

      const row = RecentSessionRow(
        session: SessionEntry(
          id: 'b',
          name: 'B',
          createdAt: 0,
          lastUsedAt: 1,
          archived: false,
          running: false,
        ),
        origin: RecentOrigin(
          isLocal: true,
          registrationId: 'p',
          projectId: 'p',
          machineUuid: null,
          projectName: 'P',
          deviceName: 'This device',
        ),
      );
      await openRecentSession(context, container, row);

      expect(container.read(activeSessionIdProvider), 'b');
      expect(container.read(pendingActiveSessionIdProvider), isNull);
    },
  );
}
