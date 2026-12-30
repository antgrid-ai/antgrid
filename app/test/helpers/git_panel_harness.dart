import 'package:antgrid/project/project_session.dart';
import 'package:antgrid/project/project_session_registry.dart';
import 'package:antgrid/providers/agent_transport.dart';
import 'package:antgrid/providers/git_swipe_peek_seen.dart';
import 'package:antgrid/providers/visible_surface.dart';
import 'package:antgrid/storage/cached_sessions_store.dart';
import 'package:antgrid/widgets/git_panel.dart';
import 'package:antgrid/widgets/workspace_tab_bar.dart';
import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';

import 'fake_agent_transport.dart';
import 'prefs_test_mock.dart';

/// A `git:log` commit entry as the bridge sends it, dated [age] before now.
Map<String, Object?> logEntry({
  required String sha,
  required String subject,
  String author = 'Ada',
  String email = 'ada@example.com',
  required Duration age,
}) => {
  'sha': sha,
  'shortSha': sha.length > 7 ? sha.substring(0, 7) : sha,
  'subject': subject,
  'authorName': author,
  'authorEmail': email,
  'authorDate': DateTime.now().subtract(age).toUtc().toIso8601String(),
};

/// A `git:sync-state` payload; [ahead]/[behind] default to an even branch.
Map<String, Object?> gitSync({
  int ahead = 0,
  int behind = 0,
  bool hasUpstream = true,
}) => {
  'branch': 'main',
  'remote': 'origin',
  'remoteBranch': 'main',
  'ahead': ahead,
  'behind': behind,
  'hasUpstream': hasUpstream,
  'hasRemote': true,
};

/// A `git:status` file entry.
Map<String, Object?> gitStatusFile(
  String path, {
  String status = 'M',
  bool staged = false,
}) => {'path': path, 'status': status, 'staged': staged};

/// The split button's menu trigger, the only icon-only button inside it.
Finder gitSplitTrigger() => find
    .descendant(
      of: find.byType(CarbonSplitButton),
      matching: find.byType(CarbonButton),
    )
    .last;

/// The panel's lone [CarbonSplitButton].
CarbonSplitButton gitSplit(WidgetTester tester) =>
    tester.widget<CarbonSplitButton>(find.byType(CarbonSplitButton));

/// Runs [body] as a desktop platform, restoring the override afterwards.
Future<void> onDesktop(Future<void> Function() body) async {
  debugDefaultTargetPlatformOverride = TargetPlatform.windows;
  try {
    await body();
  } finally {
    debugDefaultTargetPlatformOverride = null;
  }
}

/// A mounted [GitPanel] over a fake transport, plus the helpers the panel's
/// tests share. Every send that arms a wall-clock reply timer has a matching
/// `finish*` / `answer*` here: a test that leaves one unanswered fails on a
/// pending Timer when the tree is disposed.
class GitPanelHarness {
  GitPanelHarness._(this.tester, this.transport, this.container);

  final WidgetTester tester;
  final FakeAgentTransport transport;
  final ProviderContainer container;

  Future<void> emit(String type, Map<String, Object?> payload) async {
    transport.emit(type, {'projectId': 'p', ...payload});
  }

  /// The most recent message of [type] the panel sent, or null.
  Map<String, dynamic>? sent(String type) {
    for (final m in transport.sent.reversed) {
      if (m['type'] == type) return m;
    }
    return null;
  }

  /// Every sent message type, in order.
  List<String> get sentTypes => [
    for (final m in transport.sent) m['type'] as String,
  ];

  Finder action(String label) => find.byWidgetPredicate(
    (w) => w is CarbonButton && (w.semanticLabel ?? w.label) == label,
    description: 'CarbonButton "$label"',
  );

  /// Answers the in-flight push or pull; see the class note on timers.
  Future<void> finishSync(String op, {bool success = true}) async {
    await emit('git:sync-result', {
      'op': op,
      'success': success,
      'branch': 'main',
      if (!success) 'error': 'rejected',
    });
    await tester.pump();
  }

  Future<void> finishStage({
    required List<String> files,
    bool success = true,
  }) async {
    await emit('git:stage-result', {
      'success': success,
      'files': files,
      if (!success) 'error': 'failed',
    });
    await tester.pump();
  }

  Future<void> finishCommit({bool success = true}) async {
    await emit('git:commit-result', {
      'success': success,
      if (success) 'sha': 'bbbbbbb' else 'error': 'failed',
    });
    await tester.pump();
  }

  Future<void> answerCommitFiles(
    String sha,
    List<Map<String, Object?>> files,
  ) async {
    await emit('git:commit-files-result', {'sha': sha, 'files': files});
    // One pump delivers the reply, the next draws it.
    await tester.pump();
    await tester.pump();
  }
}

Future<GitPanelHarness> pumpGitPanel(
  WidgetTester tester, {
  double width = 300,
  List<Map<String, Object?>> files = const [],
  Map<String, Object?>? sync,
  List<Map<String, Object?>> commits = const [],
  bool hasMore = false,
  Map<String, Object> prefs = const {},
  // Seen by default so the one-time swipe hint never opens a tray under a test
  // that taps rows; only the hint's own tests opt out.
  bool peekSeen = true,
  WorkspaceView view = WorkspaceView.git,
  List<Override> overrides = const [],
}) async {
  useInMemoryPrefs({if (peekSeen) gitSwipePeekSeenKey: true, ...prefs});
  final transport = FakeAgentTransport();
  final cache = await CachedSessionsStore.open();
  final session = ProjectSession(
    projectId: 'p',
    transport: transport,
    mode: ProjectSessionMode.local,
    cachedSessionsStore: cache,
    onClose: () async => transport.dispose(),
  );
  final container = ProviderContainer(
    overrides: [
      selectedRegistrationIdProvider.overrideWithValue('p'),
      projectSessionProvider('p').overrideWith((ref) => session),
      ...overrides,
    ],
  );
  addTearDown(container.dispose);
  addTearDown(session.close);
  container.read(visibleWorkspaceViewProvider.notifier).set(view);

  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        home: Scaffold(
          body: SizedBox(width: width, child: const GitPanel()),
        ),
      ),
    ),
  );
  // The panel claims its first `git:log` a post-frame callback after its
  // FileService is ready; waiting for it to appear, rather than a fixed pump
  // count, keeps this independent of how many frames that takes.
  for (
    var i = 0;
    i < 5 && transport.sent.every((m) => m['type'] != 'git:log');
    i++
  ) {
    await tester.pump();
  }
  final h = GitPanelHarness._(tester, transport, container);
  await h.emit('git:log-result', {
    'commits': commits,
    'skip': 0,
    'hasMore': hasMore,
  });
  await h.emit('git:status', {'files': files});
  if (sync != null) await h.emit('git:sync-state', {...sync});
  await tester.pump();
  await tester.pump();
  return h;
}
