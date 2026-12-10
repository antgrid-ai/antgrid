// Push and Pull are the two git actions that reach the network, and the
// only ones whose refusal is handed to the agent rather than to a toast — so
// these pin what each button sends, when each is dead, and that a failure
// leaves an affordance behind instead of vanishing with the snackbar.
import 'package:antgrid/project/project_session.dart';
import 'package:antgrid/project/project_session_registry.dart';
import 'package:antgrid/providers/agent_transport.dart';
import 'package:antgrid/providers/git_swipe_peek_seen.dart';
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
    useInMemoryPrefs({gitSwipePeekSeenKey: true});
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

  /// The split button's menu trigger, the only icon-only button inside it.
  Finder menuTrigger() => find.descendant(
    of: find.byType(CarbonSplitButton),
    matching: find.byType(CarbonButton),
  ).last;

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

  testWidgets('with no remote the button holds its place, dead', (
    tester,
  ) async {
    await pump(tester, sync: syncState(hasRemote: false, hasUpstream: false));
    final split = tester.widget<CarbonSplitButton>(
      find.byType(CarbonSplitButton),
    );
    expect(split.label, 'Commit');
    expect(split.onPressed, isNull);
    expect(split.trailingLabel, isNull);
    for (final e in split.entries.whereType<CarbonMenuItem>()) {
      if (e.label == 'Stage all') continue;
      expect(e.onPressed, isNull, reason: e.label);
    }
  });

  testWidgets('Push sends git:sync and names the op', (tester) async {
    await pump(tester, sync: syncState(ahead: 2));
    await tester.tap(find.text('Push'));
    await tester.pump();
    expect(sentOfType('git:sync')?['op'], 'push');
    await finishSync(tester);
  });

  testWidgets('Pull sends git:sync and names the op', (tester) async {
    await pump(tester, sync: syncState(behind: 1));
    await tester.tap(find.text('Pull'));
    await tester.pump();
    expect(sentOfType('git:sync')?['op'], 'pull');
    await finishSync(tester, op: 'pull');
  });

  testWidgets('a branch level with its upstream leads with a dead Commit', (
    tester,
  ) async {
    await pump(tester, sync: syncState());
    final split = tester.widget<CarbonSplitButton>(
      find.byType(CarbonSplitButton),
    );
    expect(split.label, 'Commit');
    expect(split.onPressed, isNull);
    // Pull stays reachable through the menu even with nothing to fetch.
    final items = {
      for (final e in split.entries.whereType<CarbonMenuItem>())
        e.label: e.onPressed,
    };
    expect(items['Pull'], isNotNull);
    expect(items['Push'], isNull);
    expect(items['Commit and push'], isNull);
    await tester.tap(menuTrigger());
    await tester.pumpAndSettle();
    await tester.tap(find.text('Pull'));
    await tester.pump();
    expect(sentOfType('git:sync')?['op'], 'pull');
    await finishSync(tester, op: 'pull');
  });

  testWidgets('a branch with no upstream offers Publish instead of Push', (
    tester,
  ) async {
    await pump(tester, sync: syncState(hasUpstream: false));
    expect(find.text('Publish branch'), findsOneWidget);

    await tester.tap(find.text('Publish branch'));
    await tester.pump();
    expect(sentOfType('git:sync')?['op'], 'push');
    await finishSync(tester);
  });

  testWidgets('a second press while a sync is in flight sends nothing', (
    tester,
  ) async {
    await pump(tester, sync: syncState(ahead: 1, behind: 1));
    await tester.tap(find.text('Pull'));
    await tester.pump();
    expect(transport.sent.where((m) => m['type'] == 'git:sync').length, 1);

    // Everything is disabled together: a push racing a pull is a state
    // neither result can describe.
    expect(find.text('Pulling…'), findsOneWidget);
    await tester.tap(find.text('Pulling…'), warnIfMissed: false);
    final split = tester.widget<CarbonSplitButton>(
      find.byType(CarbonSplitButton),
    );
    // Pressing while busy is swallowed by the button, not by a null handler.
    expect(split.busy, isTrue);
    expect(
      split.entries
          .whereType<CarbonMenuItem>()
          .singleWhere((e) => e.label == 'Push')
          .onPressed,
      isNull,
    );
    // The trigger is dead too while the op runs.
    expect(
      tester.widget<CarbonButton>(menuTrigger()).onPressed,
      isNull,
    );
    await finishSync(tester, op: 'pull');
  });

  testWidgets('a failure leaves a strip offering the agent', (tester) async {
    await pump(tester, sync: syncState(ahead: 2));
    await tester.tap(find.text('Push'));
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
    // The button comes back — the failure ended the op.
    await tester.tap(find.text('Push'));
    await tester.pump();
    expect(transport.sent.where((m) => m['type'] == 'git:sync').length, 2);
    await finishSync(tester);
  });

  testWidgets('a failure the user fixes themselves offers no agent handoff', (
    tester,
  ) async {
    await pump(tester, sync: syncState(ahead: 1));
    await tester.tap(find.text('Push'));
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
      await tester.tap(find.text('Pull'));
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
    await tester.tap(find.text('Push'));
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
    await tester.tap(find.text('Push'));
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
    expect(
      tester.widget<CarbonSplitButton>(find.byType(CarbonSplitButton)).onPressed,
      isNull,
    );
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

  testWidgets('a clean diverged tree leads with Pull and holds Push back', (
    tester,
  ) async {
    await pump(tester, sync: syncState(ahead: 2, behind: 1));
    expect(find.text('Commit'), findsNothing);
    expect(find.text('Pull'), findsOneWidget);
    // git rejects a push from a branch that is behind.
    expect(
      find.byWidgetPredicate(
        (w) => w is Semantics && w.properties.label == '2 commits not pushed',
      ),
      findsOneWidget,
    );
    expect(action('2 commits not pushed'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('the header names the branch and nothing about its remote', (
    tester,
  ) async {
    await pump(tester, sync: syncState(hasUpstream: false));
    expect(find.text('main'), findsOneWidget);
    expect(find.text('Local only'), findsNothing);
    expect(find.text('→ origin'), findsNothing);

    await pump(tester, sync: syncState());
    expect(find.text('→ origin'), findsNothing);
  });
}
