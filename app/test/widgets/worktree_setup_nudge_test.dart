import 'dart:async';

import 'package:antgrid/design/ab_carbon.dart';
import 'package:antgrid/project/project_session.dart';
import 'package:antgrid/project/project_session_registry.dart';
import 'package:antgrid/providers/agent_transport.dart';
import 'package:antgrid/providers/new_session_picker.dart';
import 'package:antgrid/providers/providers.dart';
import 'package:antgrid/providers/value_controller.dart';
import 'package:antgrid/widgets/new_session/picker_sources.dart';
import 'package:antgrid/widgets/new_session/worktree_setup_nudge.dart';
import 'package:antgrid_relay_client/antgrid_relay_client.dart' show SendOutcome;
import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/fake_agent_transport.dart';
import '../helpers/fake_project_session.dart';
import '../helpers/toast_host.dart';

const _message =
    'Sessions with their own worktree start from a clean checkout — ignored files '
    "like .env and node_modules aren't there.";

const _target = PickerProject(
  id: 'proj',
  name: 'proj',
  detail: '/work/proj',
  isLocal: true,
);

/// Starts from a fixed answer and records writes in memory, so nothing touches
/// shared preferences.
class _FakeSeen extends WorktreeSetupNudgeSeen {
  _FakeSeen(this._initial);

  final Set<String> _initial;

  @override
  Future<Set<String>> build() async => _initial;

  @override
  Future<void> markSeen(String entryId) async {
    state = AsyncData({...?state.value, entryId});
  }
}

/// Answers `config:read` with an empty config and can refuse the write, as a
/// link that dropped between the read and the write would.
class _ConfigBridge extends FakeAgentTransport {
  bool refuseWrites = false;
  List<String>? writeErrors;

  @override
  Future<SendOutcome> trySend(
    Map<String, dynamic> message, {
    String channel = 'control',
  }) async {
    if (refuseWrites && message['type'] == 'config:write') {
      return SendOutcome.notConnected;
    }
    final outcome = await super.trySend(message, channel: channel);
    if (outcome == SendOutcome.accepted && message['type'] == 'config:read') {
      Timer(
        Duration.zero,
        () => emit('config:read-result', {
          'ok': true,
          'config': {'terminals': const [], 'commands': const []},
        }),
      );
    }
    final errors = writeErrors;
    if (errors != null && message['type'] == 'config:write') {
      Timer(
        Duration.zero,
        () => emit('config:write-result', {'ok': false, 'errors': errors}),
      );
    }
    return outcome;
  }
}

Widget _wrap({
  bool isolated = true,
  bool ready = true,
  PickerProject? target = _target,
  Set<String> seen = const {},
  ProjectSession? session,
}) => ProviderScope(
  overrides: [
    newSessionIsolatedProvider.overrideWith(() => ValueController(isolated)),
    newSessionIsolationReadyProvider.overrideWithValue(ready),
    selectedTargetProjectProvider.overrideWith(
      () => ValueController<PickerProject?>(target),
    ),
    worktreeSetupNudgeSeenProvider.overrideWith(() => _FakeSeen(seen)),
    if (session != null) ...[
      selectedRegistrationIdProvider.overrideWith((ref) => _target.id),
      focusedMachineNameProvider.overrideWithValue('studio'),
      projectSessionProvider(_target.id).overrideWith((ref) async => session),
    ],
  ],
  child: const MaterialApp(
    builder: appToastHostBuilder,
    home: Scaffold(body: AbCarbonScope(child: WorktreeSetupNudge())),
  ),
);

void main() {
  testWidgets('shows the warning with its action while isolation is on', (
    tester,
  ) async {
    await tester.pumpWidget(_wrap());
    await tester.pump();
    await tester.pump();

    expect(find.text(_message), findsOneWidget);
    expect(
      find.byWidgetPredicate(
        (w) => w is CarbonNotification && w.kind == CarbonNotificationKind.info,
      ),
      findsOneWidget,
    );
    expect(
      find.ancestor(
        of: find.text('Add setup steps'),
        matching: find.byType(CarbonLink),
      ),
      findsOneWidget,
    );
  });

  testWidgets('stays hidden when isolation is off', (tester) async {
    await tester.pumpWidget(_wrap(isolated: false));
    await tester.pump();
    await tester.pump();
    expect(find.text(_message), findsNothing);
  });

  testWidgets('stays hidden when the target cannot make worktrees', (
    tester,
  ) async {
    await tester.pumpWidget(_wrap(ready: false));
    await tester.pump();
    await tester.pump();
    expect(find.text(_message), findsNothing);
  });

  testWidgets('stays hidden with no target', (tester) async {
    await tester.pumpWidget(_wrap(target: null));
    await tester.pump();
    await tester.pump();
    expect(find.text(_message), findsNothing);
  });

  testWidgets('stays hidden for a project already dismissed', (tester) async {
    await tester.pumpWidget(_wrap(seen: {'proj'}));
    await tester.pump();
    await tester.pump();
    expect(find.text(_message), findsNothing);
  });

  testWidgets('the close button dismisses it for this project only', (
    tester,
  ) async {
    await tester.pumpWidget(_wrap());
    await tester.pump();
    await tester.pump();

    await tester.tap(
      find.byWidgetPredicate(
        (w) =>
            w is CarbonButton &&
            w.semanticLabel == "Dismiss — won't ask again for this project",
      ),
    );
    await tester.pump();

    expect(find.text(_message), findsNothing);
    final container = ProviderScope.containerOf(
      tester.element(find.byType(Scaffold)),
    );
    expect(container.read(worktreeSetupNudgeSeenProvider).value, {'proj'});
  });

  group('a press that never reaches the machine', () {
    Future<_ConfigBridge> pumpWired(WidgetTester tester) async {
      final transport = _ConfigBridge();
      final session = await newFakeProjectSession(
        transport,
        projectId: _target.id,
      );
      addTearDown(session.close);
      await tester.pumpWidget(_wrap(session: session));
      await tester.pump();
      await tester.pump();
      return transport;
    }

    testWidgets('says the read was not sent, not that the machine was silent', (
      tester,
    ) async {
      final transport = await pumpWired(tester);
      transport.setEstablished(false);

      await tester.tap(find.text('Add setup steps'));
      await tester.pump();
      await tester.pump();
      await tester.pump();

      expect(find.text("Not sent — studio isn't connected."), findsOneWidget);
      expect(transport.sent.where((m) => m['type'] == 'config:read'), isEmpty);
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('a refused write says what failed and keeps the detail', (
      tester,
    ) async {
      (await pumpWired(tester)).writeErrors = ['bad step', 'bad name'];

      await tester.tap(find.text('Add setup steps'));
      await tester.pump();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 10));
      await tester.pump(const Duration(seconds: 10));
      await tester.runAsync(() async {});
      await tester.pump();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 10));
      await tester.pump();

      expect(find.text("Couldn't update antgrid.yaml"), findsOneWidget);
      expect(
        find.text('Fix the file, then try again. bad step bad name'),
        findsOneWidget,
      );
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets('says the write was not sent and nothing changed', (
      tester,
    ) async {
      final transport = await pumpWired(tester)
        ..refuseWrites = true;

      await tester.tap(find.text('Add setup steps'));
      await tester.pump();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 10));
      // The starter block waits up to 10s for the project's file tree, then
      // cancels its listener, whose future completes in the root zone: only a
      // real turn of the event loop resumes the press after it.
      await tester.pump(const Duration(seconds: 10));
      await tester.runAsync(() async {});
      await tester.pump();
      await tester.pump();

      expect(
        find.text(
          "Not sent — studio isn't connected. antgrid.yaml wasn't changed.",
        ),
        findsOneWidget,
      );
      expect(find.textContaining('may be unchanged'), findsNothing);
      expect(transport.sent.where((m) => m['type'] == 'config:read'), isNotEmpty);
      expect(transport.sent.where((m) => m['type'] == 'config:write'), isEmpty);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  });
}
