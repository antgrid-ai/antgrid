import 'package:antgrid/design/ab_carbon.dart';
import 'package:antgrid/design/ab_theme.dart';
import 'package:antgrid/models/session_entry.dart';
import 'package:antgrid/providers/memory.dart';
import 'package:antgrid/providers/open_checkout.dart';
import 'package:antgrid/providers/providers.dart';
import 'package:antgrid/widgets/carbon_session_badges.dart';
import 'package:antgrid/widgets/session_badge_rules.dart';
import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/carbon_guard.dart';

SessionEntry _s({
  String checkoutKind = 'main',
  String checkoutState = 'ready',
  bool shared = false,
  int members = 1,
  String approvalPolicy = 'default',
}) => SessionEntry(
  id: 's',
  name: 'n',
  createdAt: 0,
  lastUsedAt: 0,
  archived: false,
  running: false,
  checkoutKind: checkoutKind,
  checkoutState: checkoutState,
  sharedWorkspace: shared,
  workspaceMemberCount: members,
  approvalPolicy: approvalPolicy,
);

Future<void> _pump(WidgetTester tester, Widget child) => tester.pumpWidget(
  MaterialApp(
    theme: buildAbTheme(),
    home: AbCarbonScope(
      child: Scaffold(body: Row(children: [child])),
    ),
  ),
);

void main() {
  testWidgets('every badge renders nothing when it does not apply', (
    tester,
  ) async {
    await _pump(
      tester,
      Row(
        children: [
          CarbonSessionIsolationBadge(session: _s()),
          CarbonSessionApprovalBadge(session: _s()),
          CarbonSessionSharedWorkspaceBadge(session: _s()),
          const CarbonSessionDeletingBadge(deleting: false),
        ],
      ),
    );
    expect(find.byType(CarbonIcon), findsNothing);
    expect(find.byType(CarbonTag), findsNothing);
    expect(find.byType(CarbonTooltip), findsNothing);
  });

  testWidgets('isolation: fork when ready, warning when unavailable', (
    tester,
  ) async {
    await _pump(
      tester,
      CarbonSessionIsolationBadge(
        session: _s(checkoutKind: 'managed-worktree'),
      ),
    );
    expect(
      tester.widget<CarbonIcon>(find.byType(CarbonIcon)).icon,
      CarbonIcons.fork,
    );
    expect(
      tester.widget<CarbonTooltip>(find.byType(CarbonTooltip)).message,
      sessionIsolationTip(SessionCheckoutHealth.ready, false),
    );

    await _pump(
      tester,
      CarbonSessionIsolationBadge(
        session: _s(checkoutKind: 'managed-worktree', checkoutState: 'missing'),
      ),
    );
    expect(find.byType(CarbonStatusIcon), findsOneWidget);
    expect(
      tester.widget<CarbonTooltip>(find.byType(CarbonTooltip)).message,
      sessionIsolationTip(SessionCheckoutHealth.unavailable, false),
    );
  });

  testWidgets('approval keeps the YOLO key and label', (tester) async {
    await _pump(
      tester,
      CarbonSessionApprovalBadge(session: _s(approvalPolicy: 'bypass')),
    );
    expect(find.byKey(const Key('session-yolo-badge')), findsOneWidget);
    expect(find.text('YOLO'), findsOneWidget);
  });

  testWidgets('shared workspace and deleting carry the shared copy', (
    tester,
  ) async {
    await _pump(
      tester,
      Row(
        children: [
          CarbonSessionSharedWorkspaceBadge(
            session: _s(shared: true, members: 3),
          ),
          const CarbonSessionDeletingBadge(deleting: true),
        ],
      ),
    );
    // A tag carries its own tooltip for a truncated label, so look for the
    // badge copy among them rather than at an exact list.
    final messages = tester
        .widgetList<CarbonTooltip>(find.byType(CarbonTooltip))
        .map((w) => w.message)
        .toList();
    expect(messages, containsAllInOrder([sharedWorkspaceTip(2), kSessionDeletingTip]));
    expect(find.text('Deleting'), findsOneWidget);
    expect(abWidgetsInScope(tester), isEmpty);
    expect(
      kSessionDeletingTip,
      'Deleting this session. Removing a session\'s own worktree can take a '
      'while.',
    );
  });

  _isolationRules();
  _sharedWorkspaceRules();
  _memoryBadges();
}

SessionSetup _setup(String state) =>
    SessionSetup(state: state, stepIndex: 1, stepCount: 4, startedAt: 1);

String _badgeTip(WidgetTester tester) =>
    tester.widget<CarbonTooltip>(find.byType(CarbonTooltip)).message;

const _readyTip =
    'Own worktree — this session works in its own copy of the project, separate from your main tree.';
const _unavailableTip = "This session's worktree is unavailable.";

void _isolationRules() {
  testWidgets('isolation: the copy says own worktree, not isolated', (tester) async {
    await _pump(
      tester,
      CarbonSessionIsolationBadge(
        session: _s(checkoutKind: 'managed-worktree'),
      ),
    );
    expect(_badgeTip(tester), _readyTip);
    expect(_badgeTip(tester).toLowerCase(), isNot(contains('isolated')));
  });

  // Isolation is derived by exclusion from `main`, so a kind this build has
  // never been taught still wears the marker.
  testWidgets('isolation: a checkout kind this build does not know is badged', (
    tester,
  ) async {
    for (final kind in ['external-worktree', 'dev-container']) {
      await _pump(
        tester,
        CarbonSessionIsolationBadge(session: _s(checkoutKind: kind)),
      );
      expect(find.byType(CarbonIcon), findsOneWidget, reason: kind);
    }
  });

  testWidgets('isolation: an unrecognised state claims the least it can', (
    tester,
  ) async {
    await _pump(
      tester,
      CarbonSessionIsolationBadge(
        session: _s(checkoutKind: 'managed-worktree', checkoutState: 'pulling'),
      ),
    );
    expect(_badgeTip(tester), 'Own worktree.');
  });

  testWidgets('isolation: a checkout the bridge cannot reach says so', (
    tester,
  ) async {
    for (final state in ['missing', 'failed']) {
      await _pump(
        tester,
        CarbonSessionIsolationBadge(
          session: _s(checkoutKind: 'managed-worktree', checkoutState: state),
        ),
      );
      expect(_badgeTip(tester), _unavailableTip, reason: state);
    }
  });

  testWidgets('isolation: a run in flight shows the in-progress glyph', (
    tester,
  ) async {
    await _pump(
      tester,
      CarbonSessionIsolationBadge(
        session: _s(checkoutKind: 'managed-worktree'),
        setup: _setup('running'),
      ),
    );
    expect(
      tester.widget<CarbonIcon>(find.byType(CarbonIcon)).icon,
      CarbonIcons.inProgress,
    );
    expect(
      _badgeTip(tester),
      "Preparing this session's workspace…",
    );
  });

  // Setup only ever runs against a checkout the bridge calls ready, so an
  // unreachable workspace is both the more urgent claim and the more certain
  // one.
  testWidgets('isolation: an unavailable workspace outranks a run in flight', (
    tester,
  ) async {
    await _pump(
      tester,
      CarbonSessionIsolationBadge(
        session: _s(checkoutKind: 'managed-worktree', checkoutState: 'missing'),
        setup: _setup('running'),
      ),
    );
    expect(find.byType(CarbonStatusIcon), findsOneWidget);
    expect(_badgeTip(tester), _unavailableTip);
  });

  // A run the bridge has finished, or one this build cannot name, must not be
  // read as still going; a caller with no account of the run passes none.
  testWidgets('isolation: only a running setup counts as preparing', (
    tester,
  ) async {
    final setups = <SessionSetup?>[
      for (final state in ['done', 'failed', 'skipped', 'interrupted', 'restoring'])
        _setup(state),
      null,
    ];
    for (final setup in setups) {
      await _pump(
        tester,
        CarbonSessionIsolationBadge(
          session: _s(checkoutKind: 'managed-worktree'),
          setup: setup,
        ),
      );
      expect(
        tester.widget<CarbonIcon>(find.byType(CarbonIcon)).icon,
        CarbonIcons.fork,
        reason: setup?.state ?? 'no setup',
      );
      expect(_badgeTip(tester), _readyTip);
    }
  });

  testWidgets('isolation: a shared session shows nothing, whatever it reports', (
    tester,
  ) async {
    await _pump(
      tester,
      CarbonSessionIsolationBadge(session: _s(), setup: _setup('running')),
    );
    expect(find.byType(CarbonIcon), findsNothing);
    expect(find.byType(CarbonTooltip), findsNothing);
  });

  test('isolation spoken name follows the same rules', () {
    expect(sessionIsolationSpoken(_s(), null), isNull);
    final isolated = _s(checkoutKind: 'managed-worktree');
    expect(sessionIsolationSpoken(isolated, null), 'own worktree');
    expect(
      sessionIsolationSpoken(isolated, _setup('running')),
      'own worktree, preparing its workspace',
    );
    expect(
      sessionIsolationSpoken(
        _s(checkoutKind: 'managed-worktree', checkoutState: 'failed'),
        _setup('running'),
      ),
      'own worktree, workspace unavailable',
    );
  });
}

void _sharedWorkspaceRules() {
  testWidgets('shared workspace: the count is in the tooltip, not the row', (
    tester,
  ) async {
    await _pump(
      tester,
      CarbonSessionSharedWorkspaceBadge(session: _s(shared: true, members: 3)),
    );
    // A number that moves as sessions come and go is motion beside a name the
    // user is scanning.
    expect(find.textContaining('3'), findsNothing);
    expect(
      _badgeTip(tester),
      'Shared workspace — 2 other sessions work in this directory. Every one '
      'of them edits the same files and commits to the same branch, at the '
      'same time.',
    );
  });

  testWidgets('shared workspace: one other session is singular', (tester) async {
    await _pump(
      tester,
      CarbonSessionSharedWorkspaceBadge(session: _s(shared: true, members: 2)),
    );
    expect(
      _badgeTip(tester),
      startsWith('Shared workspace — 1 other session works in this directory.'),
    );
  });

  // An older bridge sets the flag and omits the count, which the model defaults
  // to 1: say the weaker true thing rather than "0 other sessions".
  testWidgets('shared workspace: no count still explains itself', (
    tester,
  ) async {
    await _pump(
      tester,
      CarbonSessionSharedWorkspaceBadge(session: _s(shared: true)),
    );
    expect(
      _badgeTip(tester),
      'Shared workspace — other sessions work in this directory, editing the '
      'same files and committing to the same branch.',
    );
  });
}

List<String> _tooltipMessages(WidgetTester tester) => tester
    .widgetList<CarbonTooltip>(find.byType(CarbonTooltip))
    .map((w) => w.message)
    .toList();

SessionEntry _memorySession({bool flagged = true, bool running = true}) =>
    SessionEntry(
      id: 's1',
      name: 'Session',
      createdAt: 0,
      lastUsedAt: 0,
      archived: false,
      running: running,
      startedWithoutMemory: flagged,
    );

Future<void> _pumpMemory(
  WidgetTester tester, {
  required SessionEntry session,
  bool local = true,
  bool memoryOn = true,
}) async {
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        entryIsLocalCheckoutProvider.overrideWith((ref, id) async => local),
        memoryDrawerEnabledProvider.overrideWith((ref) async => memoryOn),
      ],
      child: MaterialApp(
        theme: buildAbTheme(),
        home: AbCarbonScope(
          child: Scaffold(
            body: CarbonSessionMemoryRestartBadge(
              entryId: 'proj',
              session: session,
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void _memoryBadges() {
  testWidgets('memory: renders for a flagged local session with Memory on', (
    tester,
  ) async {
    await _pumpMemory(tester, session: _memorySession());
    expect(find.text('No Memory'), findsOneWidget);
    expect(_tooltipMessages(tester), contains(kSessionMemoryRestartTip));
    expect(abWidgetsInScope(tester), isEmpty);
  });

  testWidgets('memory: absent for an entry that is not a local checkout', (
    tester,
  ) async {
    await _pumpMemory(tester, session: _memorySession(), local: false);
    expect(find.byType(CarbonTag), findsNothing);
  });

  testWidgets('memory: absent when the session is not flagged', (
    tester,
  ) async {
    await _pumpMemory(tester, session: _memorySession(flagged: false));
    expect(find.byType(CarbonTag), findsNothing);
  });

  testWidgets('memory: absent for a stopped session that is still flagged', (
    tester,
  ) async {
    await _pumpMemory(tester, session: _memorySession(running: false));
    expect(find.byType(CarbonTag), findsNothing);
  });

  testWidgets('memory: absent while Memory is off', (tester) async {
    await _pumpMemory(tester, session: _memorySession(), memoryOn: false);
    expect(find.byType(CarbonTag), findsNothing);
  });
}
