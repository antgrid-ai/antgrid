// Tests for the window title bar's trailing actions and the focused project's
// host.
//
// These exercise the real `titleBarProjectActions` seam (the production
// `WindowTitleBarContents` delegates to it) and the real `focusedRemoteHost`
// derivation the agent bar's breadcrumb names the host from: the machine-wide
// remote-access control (RemoteAccessControl), which hangs off
// `localDeviceUuidProvider` alone, and the focus-derived RemoteHostLabel, which
// comes from the selectedRegistrationIdProvider → projectsProvider lookup.
import 'package:antgrid/launcher/host_control_client.dart';
import 'package:antgrid/models/ab_project.dart';
import 'package:antgrid/models/handler_state.dart';
import 'package:antgrid/providers/account_agents.dart';
import 'package:antgrid/providers/agent_transport.dart';
import 'package:antgrid/providers/auth.dart';
import 'package:antgrid/providers/device_provisioning.dart';
import 'package:antgrid/providers/providers.dart';
import 'package:antgrid/providers/remote_access.dart';
import 'package:antgrid/providers/sessions.dart';
import 'package:antgrid/providers/value_controller.dart';
import 'package:antgrid/screens/terminal_screen.dart';
import 'package:antgrid/services/account_agents_api.dart';
import 'package:antgrid/services/auth_service.dart';
import 'package:antgrid/storage/recent_agents_store.dart';
import 'package:antgrid/widgets/agent_panel.dart';
import 'package:antgrid/widgets/command_output_overlay.dart';
import 'package:antgrid/widgets/handler/handler_escalation_overlay.dart';
import 'package:antgrid/widgets/handler/handler_layout.dart';
import 'package:antgrid/widgets/remote_host_label.dart';
import 'package:antgrid/widgets/session_breadcrumb.dart';
import 'package:antgrid/widgets/session_overflow_menu.dart';
import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/prefs_test_mock.dart';
import '../helpers/test_store_overrides.dart';

/// The leading drawer button. A Carbon tooltip is not a Material one, so
/// `byTooltip` cannot find it; it is named by its semantic label instead.
final _projectsButton = find.byWidgetPredicate(
  (w) => w is CarbonButton && w.semanticLabel == 'Projects',
);

class _FakePolicyNotifier extends RemoteAccessPolicyNotifier {
  _FakePolicyNotifier(this._policy);
  final RemoteAccessPolicy _policy;
  @override
  Future<RemoteAccessPolicy> build() async => _policy;
}

const _localUuid = 'local-device-uuid';
const _remoteUuid = 'remote-device-uuid';

AbProject _localProject() => AbProject(
  projectId: 'local-proj',
  folder: '/tmp/local-proj',
  displayName: 'Local',
  hostDeviceUuid: _localUuid,
  hostMachineName: '',
  lastOpenedAt: DateTime.now(),
);

AbProject _remoteProject() => AbProject(
  projectId: 'remote-proj',
  folder: '/tmp/remote-proj',
  displayName: 'Remote',
  hostDeviceUuid: _remoteUuid,
  hostMachineName: 'build-server',
  lastOpenedAt: DateTime.now(),
);

/// Renders the result of the real production [titleBarProjectActions] so the
/// header's lookup + branching is exercised directly (not re-implemented).
class _ActionsHarness extends ConsumerWidget {
  const _ActionsHarness();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final host = focusedRemoteHost(ref);
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          key: const Key('title-bar-actions'),
          mainAxisSize: MainAxisSize.min,
          children: titleBarProjectActions(ref),
        ),
        if (host != null) FocusedRemoteHostLabel(host: host),
      ],
    );
  }
}

/// Pumps the harness with [project] seeded into the store and optionally
/// focused. Pass `selectedId: null` to leave no project focused. Pass
/// `localUuid: null` to model mobile/web, where there is no local host.
/// [platform] drives `isMobilePlatform`; it is reset before returning so the
/// foundation debug-var invariant holds (the tree is already built by then).
Future<void> _pump(
  WidgetTester tester, {
  required TestStoreOverrides stores,
  AbProject? project,
  required String? selectedId,
  TargetPlatform platform = TargetPlatform.macOS,
  String? localUuid = _localUuid,
  bool mobileAccessEnabled = false,
  List<InventoryAgent> inventory = const [],
}) async {
  debugDefaultTargetPlatformOverride = platform;
  if (project != null) await stores.projectStore.upsert(project);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        ...stores.overrides,
        localDeviceUuidProvider.overrideWith((ref) async => localUuid),
        selectedRegistrationIdProvider.overrideWith((_) => selectedId),
        // Never the real one: it reads the session cookie out of the keychain
        // and fetches /account/agents.
        accountAgentsProvider.overrideWith((_) async => inventory),
        // Signed in: signed out, the remote chip reports the account rather
        // than the machine switch these tests read.
        currentUserProvider.overrideWith(
          (_) => CurrentUser(userId: 'u-1', email: 'a@b.test'),
        ),
        remoteAccessPolicyProvider.overrideWith(
          () => _FakePolicyNotifier(
            RemoteAccessPolicy(enabled: mobileAccessEnabled),
          ),
        ),
      ],
      child: const MaterialApp(home: Scaffold(body: _ActionsHarness())),
    ),
  );
  // Let the localDeviceUuidProvider future resolve. Not pumpAndSettle: a
  // pending policy flip pulses forever and would time out.
  await tester.pump();
  await tester.pump();
  debugDefaultTargetPlatformOverride = null;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(useInMemoryPrefs);

  testWidgets('remote access off reads "Remote off"', (tester) async {
    final stores = await buildTestStoreOverrides();
    addTearDown(stores.close);

    final project = _localProject();
    await _pump(
      tester,
      stores: stores,
      project: project,
      selectedId: project.projectId,
      mobileAccessEnabled: false,
    );

    expect(find.byKey(const Key('remote-access-chip')), findsOneWidget);
    expect(find.text('Remote off'), findsOneWidget);
    expect(find.byType(RemoteHostLabel), findsNothing);
  });

  testWidgets('remote access on reads "Remote on"', (tester) async {
    final stores = await buildTestStoreOverrides();
    addTearDown(stores.close);

    final project = _localProject();
    await _pump(
      tester,
      stores: stores,
      project: project,
      selectedId: project.projectId,
      mobileAccessEnabled: true,
    );

    expect(find.byKey(const Key('remote-access-chip')), findsOneWidget);
    expect(find.text('Remote on'), findsOneWidget);
    expect(find.byType(RemoteHostLabel), findsNothing);
  });

  testWidgets(
    'a focused remote project renders the chip AND keeps the machine switch',
    (tester) async {
      // The switch governs YOUR machine, not the focused project's host, so
      // focusing a remote project must not take it away.
      final stores = await buildTestStoreOverrides();
      addTearDown(stores.close);

      final project = _remoteProject();
      await _pump(
        tester,
        stores: stores,
        project: project,
        selectedId: project.projectId,
      );

      expect(find.byType(RemoteHostLabel), findsOneWidget);
      expect(find.byKey(const Key('remote-access-chip')), findsOneWidget);
      // Named in the agent bar, never beside the switch: that control is
      // about THIS computer, and the host's name next to "Remote off" read as
      // the host being off.
      expect(
        find.descendant(
          of: find.byKey(const Key('title-bar-actions')),
          matching: find.byType(RemoteHostLabel),
        ),
        findsNothing,
      );
    },
  );

  testWidgets('a focused remote PROJECT names its machine from the inventory', (
    tester,
  ) async {
    // The shipped regression: a remote project's focus id is
    // `<machineUuid>.<projectId>` and it is never upserted into the local
    // project store, so a store-only lookup found nothing and the chip
    // vanished for the one route that carries remote projects — driving
    // another machine looked identical to driving your own.
    final stores = await buildTestStoreOverrides();
    addTearDown(stores.close);

    await _pump(
      tester,
      stores: stores,
      selectedId: '$_remoteUuid.remote-proj',
      inventory: [
        InventoryAgent(
          deviceUuid: _remoteUuid,
          displayName: 'someone@example.com',
          platform: 'linux',
          ed25519Pub: 'pub',
          machineName: 'build-server',
        ),
      ],
    );

    expect(find.byType(RemoteHostLabel), findsOneWidget);
    expect(find.text('build-server'), findsOneWidget);
    expect(
      tester.widget<RemoteHostLabel>(find.byType(RemoteHostLabel)).platform,
      'linux',
    );
  });

  testWidgets('a remote project falls back to the reconnect list offline', (
    tester,
  ) async {
    // `/account/agents` unreachable: the cached machine row still names it, and
    // carries no platform — which the chip must render as desktop, not unknown.
    final stores = await buildTestStoreOverrides();
    addTearDown(stores.close);
    await stores.recentAgentsStore.upsert(
      RecentAgent(
        agentDeviceId: _remoteUuid,
        agentLabel: 'work laptop',
        agentEd25519Pubkey: 'pub',
        relayUrl: 'wss://relay.example',
        pairedAt: DateTime.now(),
        lastConnectedAt: DateTime.now(),
        hostMachineName: 'build-server',
      ),
    );

    await _pump(tester, stores: stores, selectedId: '$_remoteUuid.remote-proj');

    expect(find.text('build-server'), findsOneWidget);
    expect(
      tester.widget<RemoteHostLabel>(find.byType(RemoteHostLabel)).platform,
      isNull,
    );
  });

  testWidgets('a focused LOCAL project renders no chip for its own machine', (
    tester,
  ) async {
    // The local machine is in the account inventory too; matching the focus
    // against it must not turn this device into a remote host.
    final stores = await buildTestStoreOverrides();
    addTearDown(stores.close);

    final project = _localProject();
    await _pump(
      tester,
      stores: stores,
      project: project,
      selectedId: project.projectId,
      inventory: [
        InventoryAgent(
          deviceUuid: _localUuid,
          displayName: 'me@example.com',
          platform: 'macos',
          ed25519Pub: 'pub',
          machineName: 'this-mac',
        ),
      ],
    );

    expect(find.byType(RemoteHostLabel), findsNothing);
  });

  testWidgets(
    'no focused project still renders the machine switch, without the chip',
    (tester) async {
      final stores = await buildTestStoreOverrides();
      addTearDown(stores.close);

      // A remote project exists in the store but none is focused.
      await _pump(
        tester,
        stores: stores,
        project: _remoteProject(),
        selectedId: null,
      );

      expect(find.byType(RemoteHostLabel), findsNothing);
      expect(find.byKey(const Key('remote-access-chip')), findsOneWidget);
    },
  );

  testWidgets('no local host uuid renders no switch', (tester) async {
    // localDeviceUuidProvider is null where there is no local bridge to
    // govern; withholding the switch there is what keeps it machine-scoped.
    final stores = await buildTestStoreOverrides();
    addTearDown(stores.close);

    await _pump(
      tester,
      stores: stores,
      project: _remoteProject(),
      selectedId: null,
      localUuid: null,
    );

    expect(find.byKey(const Key('remote-access-chip')), findsNothing);
  });

  testWidgets(
    'mobile form factor renders no actions even for a focused remote project',
    (tester) async {
      // The switch is desktop-only: a phone must have no surface to grant
      // itself the machine.
      final stores = await buildTestStoreOverrides();
      addTearDown(stores.close);

      final project = _remoteProject();
      await _pump(
        tester,
        stores: stores,
        project: project,
        selectedId: project.projectId,
        platform: TargetPlatform.android,
      );

      expect(find.byType(RemoteHostLabel), findsNothing);
      expect(find.byKey(const Key('remote-access-chip')), findsNothing);
    },
  );

  // The window title bar never mounts below kMediumBreakpoint, so the mobile
  // agent page needs its own drawer button and breadcrumb — see
  // AgentPanel.build's mobile-only header (still split at kCompactBreakpoint,
  // unaffected by the title bar's own, higher, mount threshold).
  testWidgets(
    'at a narrow width AgentPanel shows the drawer button and breadcrumb',
    (tester) async {
      try {
        debugDefaultTargetPlatformOverride = TargetPlatform.android;
        tester.view.physicalSize = const Size(400, 800);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        final stores = await buildTestStoreOverrides();
        addTearDown(stores.close);

        await tester.pumpWidget(
          ProviderScope(
            overrides: [...stores.overrides],
            child: const MaterialApp(home: Scaffold(body: AgentPanel())),
          ),
        );
        await tester.pump();

        expect(_projectsButton, findsOneWidget);
        expect(find.byType(TitleBarBreadcrumb), findsOneWidget);
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    },
  );

  /// Pumps the desktop AgentPanel at 1000px, where [AgentBar] replaces the
  /// mobile header.
  ///
  /// [escalations] null leaves the handler providers untouched — the two header
  /// cases below have no armed session in them at all. A list arms t1 with
  /// exactly those rows, which is what puts the escalation overlay in the
  /// terminal's Stack and takes the collapsed strip out of the terminal's
  /// height.
  Future<void> pumpWide(
    WidgetTester tester, {
    List<HandlerEscalation>? escalations,
  }) async {
    tester.view.physicalSize = const Size(1000, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final stores = await buildTestStoreOverrides();
    addTearDown(stores.close);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          ...stores.overrides,
          if (escalations != null) ...[
            activeSessionIdProvider.overrideWith(() => ValueController('t1')),
            handlerStateProvider.overrideWith(
              (ref) => Stream.value(
                HandlerState.initial().copyWith(
                  sessions: {
                    't1': HandlerSessionState(
                      terminalId: 't1',
                      runState: escalations.isEmpty
                          ? HandlerRunState.watching
                          : HandlerRunState.needsYou,
                      pendingEscalations: escalations.length,
                      armedAt: 1,
                      goal: 'ship it',
                      backlog: const [],
                      escalations: escalations,
                    ),
                  },
                  escalations: escalations,
                ),
              ),
            ),
          ],
        ],
        child: const MaterialApp(home: Scaffold(body: AgentPanel())),
      ),
    );
    await tester.pump();
  }

  HandlerEscalation escalation({bool nonBlocking = false}) => HandlerEscalation(
    escalationId: 'e1',
    terminalId: 't1',
    question: 'bun or vitest?',
    reasoning: 'Affects CI wiring.',
    draftReply: 'use bun',
    urgency: nonBlocking ? 'normal' : 'high',
    at: 1,
    nonBlocking: nonBlocking,
  );

  /// The Stack the panel builds for a terminal session — the one whose child
  /// ORDER is the stacking contract between the two bottom-pinned overlays.
  Stack terminalStack(WidgetTester tester) => tester.widget<Stack>(
    find
        .ancestor(
          of: find.byType(HandlerEscalationOverlay),
          matching: find.byType(Stack),
        )
        .first,
  );

  /// The Padding the panel wraps `TerminalScreen` in fills the Stack, so its
  /// bottom edge is the Stack's — and the gap between the two is the reserve.
  Rect terminalBand(WidgetTester tester) => tester.getRect(
    find
        .ancestor(
          of: find.byType(TerminalScreen),
          matching: find.byType(Padding),
        )
        .first,
  );

  // The breadcrumb moved OUT of the window title bar and into AgentBar, so the
  // desktop path carries it too now — only the mobile drawer button is still
  // exclusive to the narrow header.
  testWidgets('at a wide width AgentBar carries the breadcrumb', (
    tester,
  ) async {
    try {
      debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
      await pumpWide(tester);

      expect(find.byType(AgentBar), findsOneWidget);
      expect(find.byType(TitleBarBreadcrumb), findsOneWidget);
      expect(_projectsButton, findsNothing);
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });

  // Every pane control belongs to a surface that stays mounted in every panel
  // mode; a copy here would be stranded in the one mode that unmounts this bar.
  testWidgets('AgentBar carries no layout controls of its own', (tester) async {
    try {
      debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
      await pumpWide(tester);

      // The strip's pane controls are Carbon tooltips, which byTooltip cannot
      // see; look for their names inside the bar instead.
      for (final label in [
        'Expand',
        'Restore',
        'Collapse panel',
        'Hide panel',
        'Hide projects',
        'Show projects',
      ]) {
        expect(find.byTooltip(label), findsNothing);
        expect(
          find.descendant(
            of: find.byType(AgentBar),
            matching: find.bySemanticsLabel(label),
          ),
          findsNothing,
        );
      }
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });

  // Both of the next two are silent: no analyzer error, no failing test, and no
  // visual change at all until a card is actually standing.
  testWidgets('the escalation card sits under the command panel', (
    tester,
  ) async {
    // "Newest overlay last" is the natural instinct and it is wrong here. Only
    // one of the two can be dismissed: a failed command's output stands until
    // the user closes it, so an opaque escalation painted over it puts the
    // close and rerun buttons out of reach for as long as the question stands —
    // and reading that failure is routinely what answering the question needs.
    try {
      debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
      await pumpWide(tester, escalations: [escalation()]);

      final children = terminalStack(tester).children;
      expect(
        children.indexWhere((w) => w is HandlerEscalationOverlay),
        lessThan(children.indexWhere((w) => w is CommandOutputOverlay)),
      );
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });

  testWidgets('the terminal gives up exactly the collapsed strip', (
    tester,
  ) async {
    // The card FLOATS and the terminal reserves the strip alone, so the one
    // line the user collapsed the card in order to read is not the line the
    // strip covers. Dropping the padding is invisible until then.
    try {
      debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
      await pumpWide(tester, escalations: [escalation()]);

      final context = tester.element(find.byType(AgentPanel));
      final band = terminalBand(tester);
      expect(
        band.bottom - tester.getRect(find.byType(TerminalScreen)).bottom,
        handlerEscalationCollapsedHeight(context),
      );
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });

  testWidgets('an ask takes no rows from a terminal that is still drawing', (
    tester,
  ) async {
    // `raiseAsk` runs on a pass that has already replied to the agent, so the
    // agent is streaming output past the question right now. Reserving here
    // sends a `terminal:resize` into a live TUI and takes a second one back
    // when the ask is answered — two full-screen reflows, over the relay, at
    // the one moment the user is reading.
    try {
      debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
      await pumpWide(tester, escalations: [escalation(nonBlocking: true)]);

      expect(
        tester.getRect(find.byType(TerminalScreen)).bottom,
        terminalBand(tester).bottom,
      );
      // The card is still floated over it — the reserve is what an ask does
      // without, not the surface.
      expect(find.text('bun or vitest?'), findsOneWidget);
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });

  testWidgets('with nothing standing the terminal keeps its full height', (
    tester,
  ) async {
    // The other half of the reserve, and the reason it is keyed on presence
    // rather than left permanently in place: an unarmed terminal gives up no
    // rows at all.
    try {
      debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
      await pumpWide(tester, escalations: const []);

      expect(
        tester.getRect(find.byType(TerminalScreen)).bottom,
        terminalBand(tester).bottom,
      );
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });

  // The mode switch and the Handler control moved off the bar and into its
  // kebab, which now mounts on both breakpoints: both rows are always present,
  // so every session gets one.
  testWidgets(
    'AgentBar folds the mode switch and Handler into an always-present kebab',
    (tester) async {
      try {
        debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
        await pumpWide(tester);

        expect(
          find.descendant(
            of: find.byType(SessionOverflowButton),
            matching: find.byType(CarbonOverflowMenu),
          ),
          findsOneWidget,
        );
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    },
  );
}
