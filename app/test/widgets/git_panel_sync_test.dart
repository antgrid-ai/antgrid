// Push and Pull are the two header actions that reach the network, and the
// only ones whose refusal is handed to the agent rather than to a toast — so
// these pin what each button sends, when each is dead, and that a failure
// leaves an affordance behind instead of vanishing with the snackbar.
import 'package:antgrid/project/project_session.dart';
import 'package:antgrid/project/project_session_registry.dart';
import 'package:antgrid/providers/agent_transport.dart';
import 'package:antgrid/providers/visible_surface.dart';
import 'package:antgrid/storage/cached_sessions_store.dart';
import '../helpers/fake_agent_transport.dart';
import 'package:antgrid/widgets/git_panel.dart';
import 'package:antgrid/widgets/workspace_tab_bar.dart';
import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/prefs_test_mock.dart';

void main() {
  late FakeAgentTransport transport;
  late ProjectSession session;

  /// The `git:sync-state` shape the bridge sends. Defaults describe a branch
  /// level with its upstream, which is the state both buttons are dead in.
  Map<String, dynamic> syncState({
    int ahead = 0,
    int behind = 0,
    bool hasUpstream = true,
    bool hasRemote = true,
    String? branch = 'main',
    String? head,
  }) => {
    'projectId': 'p',
    'branch': branch,
    'remote': hasRemote ? 'origin' : null,
    'remoteBranch': hasRemote ? 'main' : null,
    'ahead': ahead,
    'behind': behind,
    'hasUpstream': hasUpstream,
    'hasRemote': hasRemote,
    'head': head,
  };

  Future<void> pump(
    WidgetTester tester, {
    Map<String, dynamic>? sync,
    double width = 900,
  }) async {
    useInMemoryPrefs();
    transport = FakeAgentTransport();
    final cache = await CachedSessionsStore.open();
    session = ProjectSession(
      projectId: 'p',
      transport: transport,
      mode: ProjectSessionMode.local,
      cachedSessionsStore: cache,
      onClose: () async => transport.dispose(),
    );
    final c = ProviderContainer(
      overrides: [
        selectedRegistrationIdProvider.overrideWithValue('p'),
        projectSessionProvider('p').overrideWith((ref) => session),
      ],
    );
    addTearDown(c.dispose);
    addTearDown(session.close);
    c.read(visibleWorkspaceViewProvider.notifier).set(WorkspaceView.git);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: c,
        child: MaterialApp(
          home: Scaffold(
            body: SizedBox(width: width, child: const GitPanel()),
          ),
        ),
      ),
    );
    // The panel eagerly claims (and, one post-frame callback later, sends)
    // its first `git:log` the moment its FileService is ready — see
    // GitPanel._maybeLoadHistory. Answering it is what keeps that send's
    // 15s reply-timeout timer from outliving the test; waiting for it to
    // actually appear in `sent` (rather than a fixed pump count) is what
    // keeps this robust against exactly how many frames that takes.
    for (
      var i = 0;
      i < 5 && transport.sent.every((m) => m['type'] != 'git:log');
      i++
    ) {
      await tester.pump();
    }
    transport.emit('git:log-result', {
      'projectId': 'p',
      'commits': const <Object?>[],
      'skip': 0,
      'hasMore': false,
    });
    transport.emit('git:status', {'projectId': 'p', 'files': const []});
    if (sync != null) transport.emit('git:sync-state', sync);
    await tester.pump();
    await tester.pump();
  }

  /// Land a `git:sync-result` for the op currently in flight.
  ///
  /// Every test that presses Push or Pull must end with one: the send arms a
  /// wall-clock action timer that only the reply cancels, and a test that
  /// disposes the tree with it still running fails on a pending Timer.
  Future<void> finishSync(
    WidgetTester tester, {
    String op = 'push',
    bool success = true,
    String? failureKind,
  }) async {
    transport.emit('git:sync-result', {
      'projectId': 'p',
      'op': op,
      'success': success,
      'branch': 'main',
      if (!success) 'error': 'rejected',
      'failureKind': ?failureKind,
    });
    await tester.pump();
  }

  /// The tooltip wrapping a Pull or Push button, which is what carries the
  /// count wording ("Push 2 commits") the button label abbreviates.
  Finder tip(String message) => find.byWidgetPredicate(
    (w) => w is CarbonTooltip && w.message == message,
    description: 'CarbonTooltip "$message"',
  );

  Finder action(String label) => find.byWidgetPredicate(
    (w) => w is CarbonButton && (w.semanticLabel ?? w.label) == label,
    description: 'CarbonButton "$label"',
  );

  Map<String, dynamic>? sentOfType(String type) {
    for (final m in transport.sent.reversed) {
      if (m['type'] == type) return m;
    }
    return null;
  }

  testWidgets('asks for the sync state on open, without probing the remote', (
    tester,
  ) async {
    await pump(tester);
    final asked = sentOfType('git:sync-status');
    expect(asked, isNotNull);
    // A probe is a network round trip; the hydrator must never make one, or
    // every reconnect costs an `ls-remote`.
    expect(asked!['probeRemote'], isNull);
  });

  testWidgets('hides the sync control entirely when there is no remote', (
    tester,
  ) async {
    await pump(tester, sync: syncState(hasRemote: false, hasUpstream: false));
    expect(tip('Push'), findsNothing);
    expect(tip('Pull'), findsNothing);
  });

  testWidgets('Push sends git:sync and names the op', (tester) async {
    await pump(tester, sync: syncState(ahead: 2));
    await tester.tap(tip('Push 2 commits'));
    await tester.pump();
    expect(sentOfType('git:sync')?['op'], 'push');
    await finishSync(tester);
  });

  testWidgets('Pull sends git:sync and names the op', (tester) async {
    await pump(tester, sync: syncState(behind: 1));
    await tester.tap(tip('Pull 1 commit'));
    await tester.pump();
    expect(sentOfType('git:sync')?['op'], 'pull');
    await finishSync(tester, op: 'pull');
  });

  testWidgets(
    'both stay mounted but dead on a branch level with its upstream',
    (tester) async {
      await pump(tester, sync: syncState());
      // Mounted: a control that vanishes at zero moves its neighbour under a
      // finger already travelling toward it.
      expect(tip('Push'), findsOneWidget);
      expect(tip('Pull'), findsOneWidget);
      await tester.tap(tip('Push'), warnIfMissed: false);
      await tester.tap(tip('Pull'), warnIfMissed: false);
      await tester.pump();
      expect(sentOfType('git:sync'), isNull);
    },
  );

  testWidgets('a branch with no upstream offers Publish instead of Push', (
    tester,
  ) async {
    await pump(tester, sync: syncState(hasUpstream: false));
    expect(find.text('Publish branch'), findsOneWidget);
    // Push and Pull measure against an upstream that does not exist.
    expect(tip('Push'), findsNothing);
    expect(tip('Pull'), findsNothing);

    await tester.tap(find.text('Publish branch'));
    await tester.pump();
    expect(sentOfType('git:sync')?['op'], 'push');
    await finishSync(tester);
  });

  testWidgets('a second press while a sync is in flight sends nothing', (
    tester,
  ) async {
    await pump(tester, sync: syncState(ahead: 1, behind: 1));
    await tester.tap(tip('Push 1 commit'));
    await tester.pump();
    expect(transport.sent.where((m) => m['type'] == 'git:sync').length, 1);

    // Both are disabled together: they mutate the same branch, and a pull
    // racing a push is a state neither result can describe.
    await tester.tap(tip('Pull 1 commit'), warnIfMissed: false);
    await tester.pump();
    expect(transport.sent.where((m) => m['type'] == 'git:sync').length, 1);
    await finishSync(tester);
  });

  testWidgets('a failure leaves a strip offering the agent', (tester) async {
    await pump(tester, sync: syncState(ahead: 2, behind: 3));
    await tester.tap(tip('Push 2 commits'));
    await tester.pump();

    transport.emit('git:sync-result', {
      'projectId': 'p',
      'op': 'push',
      'success': false,
      'branch': 'main',
      'remote': 'origin',
      'remoteBranch': 'main',
      'error': 'rejected',
      'failureKind': 'not-fast-forward',
      'command': 'git push',
      'stderr': '! [rejected] main -> main (non-fast-forward)',
    });
    await tester.idle();
    await tester.pump();

    expect(find.textContaining('Push failed'), findsOneWidget);
    expect(find.text('Ask agent to fix'), findsOneWidget);
    // The buttons come back — the failure ended the op.
    await tester.tap(tip('Push 2 commits'));
    await tester.pump();
    expect(transport.sent.where((m) => m['type'] == 'git:sync').length, 2);
    await finishSync(tester);
  });

  testWidgets('a failure the user fixes themselves offers no agent handoff', (
    tester,
  ) async {
    await pump(tester, sync: syncState(ahead: 1));
    await tester.tap(tip('Push 1 commit'));
    await tester.pump();

    transport.emit('git:sync-result', {
      'projectId': 'p',
      'op': 'push',
      'success': false,
      'branch': null,
      'error': 'HEAD is detached — check out a branch first',
      'failureKind': 'detached',
    });
    await tester.idle();
    await tester.pump();
    // Settled by the frame above — the result IS what ends the op.

    expect(find.textContaining('Push failed'), findsOneWidget);
    // Sending the agent to run `git switch` is worse than the one tap the
    // branch picker already is.
    expect(find.text('Ask agent to fix'), findsNothing);
  });

  testWidgets('the strip can be dismissed, with or without an agent offer', (
    tester,
  ) async {
    await pump(tester, sync: syncState(behind: 1));
    for (final kind in ['dirty-tree', 'detached']) {
      await tester.tap(tip('Pull 1 commit'));
      await tester.pump();
      transport.emit('git:sync-result', {
        'projectId': 'p',
        'op': 'pull',
        'success': false,
        'branch': 'main',
        'error': 'refused',
        'failureKind': kind,
      });
      await tester.idle();
      await tester.pump();
      expect(find.textContaining('Pull failed'), findsOneWidget, reason: kind);

      await tester.tap(action('Dismiss'));
      await tester.pump();
      expect(find.textContaining('Pull failed'), findsNothing, reason: kind);
    }
  });

  testWidgets('a success clears the strip and the counts follow the bridge', (
    tester,
  ) async {
    await pump(tester, sync: syncState(ahead: 2));
    await tester.tap(tip('Push 2 commits'));
    await tester.pump();
    transport.emit('git:sync-result', {
      'projectId': 'p',
      'op': 'push',
      'success': false,
      'branch': 'main',
      'error': 'rejected',
      'failureKind': 'rejected',
    });
    await tester.idle();
    await tester.pump();
    expect(find.text('Ask agent to fix'), findsOneWidget);

    // A later success must not leave the previous failure's offer standing.
    await tester.tap(tip('Push 2 commits'));
    await tester.pump();
    transport.emit('git:sync-result', {
      'projectId': 'p',
      'op': 'push',
      'success': true,
      'branch': 'main',
      'summary': 'Pushed main to origin/main',
    });
    transport.emit('git:sync-state', syncState());
    await tester.idle();
    await tester.pump();

    expect(find.text('Ask agent to fix'), findsNothing);
    expect(tip('Push'), findsOneWidget);
  });

  testWidgets('a commit that moves HEAD refetches the history', (tester) async {
    await pump(tester, sync: syncState(head: 'a' * 40));
    int logs() => transport.sent.where((m) => m['type'] == 'git:log').length;
    expect(logs(), 1);

    transport.emit('git:commit-result', {
      'projectId': 'p',
      'success': true,
      'sha': 'bbbbbbb',
    });
    transport.emit('git:sync-state', syncState(head: 'b' * 40));
    await tester.idle();
    await tester.pump();

    expect(logs(), 2);
    expect(transport.sent.last['type'], 'git:log');
    expect(transport.sent.last['skip'], 0);
    transport.emit('git:log-result', {
      'projectId': 'p',
      'commits': const <Object?>[],
      'skip': 0,
      'hasMore': false,
    });
    await tester.pump();
  });

  testWidgets('a clean tree keeps the remote action without Commit', (
    tester,
  ) async {
    // Nothing to commit, but the push a clean tree is usually waiting for has
    // to stay reachable.
    await pump(tester, sync: syncState(ahead: 2, behind: 1));
    expect(find.text('Commit'), findsNothing);
    expect(tip('Push 2 commits'), findsOneWidget);
    expect(tip('Pull 1 commit'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('an unpublished branch is marked local only', (tester) async {
    await pump(tester, sync: syncState(hasUpstream: false));
    expect(find.text('main'), findsOneWidget);
    expect(find.text('Local only'), findsOneWidget);
  });

  testWidgets('a tracking branch names its remote', (tester) async {
    await pump(tester, sync: syncState());
    expect(find.text('→ origin'), findsOneWidget);
    expect(find.text('Local only'), findsNothing);
  });
}
