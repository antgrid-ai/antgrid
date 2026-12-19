// The boot gate's local/remote routing, the one-way hand-off latch, and the
// two readiness-driven phase rows that replaced the hardcoded 'workspace'
// phase — this screen had no widget test before. Drives CheckoutReadiness
// through the providers `composeReadiness` actually reads (selectedTarget,
// supervisorStatus, terminalState) rather than overriding
// checkoutReadinessProvider itself: a plain `Provider.autoDispose` cannot be
// pushed a new value mid-test, only its own dependencies can.
import 'dart:async';

import 'package:antgrid/connection/supervisor_state.dart';
import 'package:antgrid/models/agent_descriptor.dart';
import 'package:antgrid/models/session_entry.dart';
import 'package:antgrid/models/session_target.dart';
import 'package:antgrid/providers/agent_catalog.dart';
import 'package:antgrid/providers/sessions.dart';
import 'package:antgrid/models/preferences_models.dart';
import 'package:antgrid/models/terminal_models.dart';
import 'package:antgrid/providers/providers.dart';
import 'package:antgrid/providers/supervisor_status.dart';
import 'package:antgrid/widgets/agent_panel.dart';
import 'package:antgrid/widgets/workspace_panel.dart';
import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
// Riverpod 3 keeps `Override` out of the main barrel.
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';

import '../helpers/workspace_shell_harness.dart';

/// Bounded pumps rather than `pumpAndSettle`: the running phase's spinner
/// animates and the shell always has a connection indicator
/// animating too, so settling never terminates.
Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 4; i++) {
    await tester.pump(const Duration(milliseconds: 200));
  }
}

/// A remote target whose registrationId equals [testAgentDeviceId] —
/// `activeProjectId` inside the shell still comes from the harness's OTHER,
/// fixed override (`selectedRegistrationIdProvider`), so a remote target with
/// a different id would point `projectSessionProvider`/`supervisorStatusProvider`
/// reads at two different keys instead of one.
const _remoteTarget = RemoteProject(
  machineUuid: 'agent-123',
  projectId: 'test-project',
);

/// The row a phase label sits in; `_PhaseRow` is private to
/// workspace_shell.dart, so tests reach it through its label.
Finder _row(String label) =>
    find.ancestor(of: find.text(label), matching: find.byType(Row)).first;

/// Which Carbon inline-loading indicator leads a phase row: 'spinner'
/// (running), or the icon's name for done/failed/not-started.
String _indicator(WidgetTester tester, String label) {
  final row = _row(label);
  if (find
      .descendant(of: row, matching: find.byType(CarbonSpinner))
      .evaluate()
      .isNotEmpty) {
    return 'spinner';
  }
  return tester
      .widget<CarbonIcon>(
        find.descendant(of: row, matching: find.byType(CarbonIcon)).first,
      )
      .icon
      .name;
}

/// Pumps the real shell with a controllable [TerminalState] stream, and
/// optionally a specific [SessionTarget] independent of the harness's own
/// fixed `selectedRegistrationIdProvider` — which is what lets a test reach
/// the "route is mounted but no target is selected yet" window, not just "no
/// route is mounted" (`withProject: false` skips WorkspaceShell entirely;
/// AppShell routes to NewSessionScreen instead — see
/// workspace_shell_title_bar_test.dart).
Future<void> _withBootShell(
  WidgetTester tester,
  Future<void> Function(
    ProviderContainer container,
    StreamController<TerminalState> terminal,
  )
  body, {
  SessionTarget? target,
  bool overrideTarget = false,
  Stream<ProjectPreferences>? preferences,
  List<Override> extraOverrides = const [],
}) async {
  final terminal = StreamController<TerminalState>.broadcast();
  try {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    tester.view.physicalSize = const Size(1400, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    // pumpWorkspaceShell's `target` param defaults to a private "unset"
    // sentinel distinct from `null`, so it is only passed at all when this
    // helper's own caller actually wants a target other than the harness's
    // local-project default.
    final container = overrideTarget || target != null
        ? await pumpWorkspaceShell(
            tester,
            terminalStates: terminal.stream,
            preferences: preferences,
            target: target,
            extraOverrides: extraOverrides,
          )
        : await pumpWorkspaceShell(
            tester,
            terminalStates: terminal.stream,
            preferences: preferences,
            extraOverrides: extraOverrides,
          );
    await _settle(tester);
    await body(container, terminal);
  } finally {
    debugDefaultTargetPlatformOverride = null;
    await terminal.close();
  }
}

class _FixedCatalog extends AgentCatalogNotifier {
  @override
  Map<String, AgentDescriptor> build() => const {
    'claude-code': AgentDescriptor(
      tool: 'claude-code',
      label: 'Claude Code',
      chatCapable: true,
      leadCapable: true,
    ),
  };
}

void main() {
  testWidgets(
    'a local target renders one connecting step under the Starting heading',
    (tester) async {
      // No terminal state ever emitted, so readiness is pinned at
      // openingSession (a holding state) for the life of the test — no race
      // against the fake transport's own session-resolve time.
      await _withBootShell(
        tester,
        (container, terminal) async {
          expect(find.text('Starting Claude Code'), findsOneWidget);
          expect(find.text('Connecting to this computer'), findsOneWidget);
          expect(find.text('Cancel, back to projects'), findsOneWidget);
          expect(find.byType(AgentPanel), findsNothing);
          expect(find.text('Opening session'), findsNothing);
        },
        extraOverrides: [
          agentCatalogProvider.overrideWith(_FixedCatalog.new),
          activeSessionOrCachedProvider.overrideWithValue(
            const SessionEntry(
              id: 's1',
              name: 's1',
              createdAt: 0,
              lastUsedAt: 0,
              archived: false,
              running: true,
              tool: 'claude-code',
            ),
          ),
        ],
      );
    },
  );

  testWidgets(
    'a remote target with a resolved registration id renders the phased boot status',
    (tester) async {
      await _withBootShell(
        tester,
        (container, terminal) async {
          expect(find.text('Opening session'), findsOneWidget);
          expect(find.text('Loading terminal'), findsOneWidget);
          expect(find.text('Connecting to this computer'), findsNothing);
          expect(find.byType(AgentPanel), findsNothing);
        },
        target: _remoteTarget,
        extraOverrides: [
          supervisorStatusProvider(
            testAgentDeviceId,
          ).overrideWith((ref) => Stream.value(const Connected())),
        ],
      );
    },
  );

  testWidgets(
    'a route mounted with no target selected also renders the phased boot status',
    (tester) async {
      // isLocalTarget reads `selectedTargetProvider?.isLocal`, so a null
      // target routes the same as a remote one — never the phase-less local
      // screen, which is a claim about the target, not an absence of one.
      await _withBootShell(tester, (container, terminal) async {
        expect(find.text('Opening session'), findsOneWidget);
        expect(find.text('Loading terminal'), findsOneWidget);
        expect(find.byType(AgentPanel), findsNothing);
      }, overrideTarget: true);
    },
  );

  testWidgets(
    'the two phase rows complete in order, and the shell stays put at loadingScreen',
    (tester) async {
      await _withBootShell(
        tester,
        (container, terminal) async {
          // Nothing emitted yet: terminal == null forces openingSession
          // regardless of session resolution.
          expect(_indicator(tester, 'Opening session'), 'spinner');
          expect(_indicator(tester, 'Loading terminal'), 'circleDash');

          terminal.add(const TerminalState());
          await _settle(tester);

          // loadingScreen: opening-session has completed, loading-terminal is
          // now the running one — and loadingScreen is itself a holding
          // state, so the boot screen must still be up, not the workspace.
          expect(_indicator(tester, 'Opening session'), 'checkmarkFilled');
          expect(_indicator(tester, 'Loading terminal'), 'spinner');
          expect(find.byType(AgentPanel), findsNothing);
        },
        target: _remoteTarget,
        extraOverrides: [
          supervisorStatusProvider(
            testAgentDeviceId,
          ).overrideWith((ref) => Stream.value(const Connected())),
        ],
      );
    },
  );

  testWidgets(
    'the phased screen is sentence-case sans with Regular labels and a '
    'Starting heading, no shell prompt',
    (tester) async {
      await _withBootShell(
        tester,
        (container, terminal) async {
          expect(find.text('Starting Claude Code'), findsOneWidget);
          expect(find.text(r'$'), findsNothing);
          for (final label in [
            'Relay',
            'Authenticate',
            'Agent link',
            'Opening session',
            'Loading terminal',
          ]) {
            expect(find.text(label), findsOneWidget, reason: label);
          }

          // No semibold on any step label, including the active one.
          for (final label in ['Opening session', 'Loading terminal']) {
            final style = tester.widget<Text>(find.text(label)).style!;
            expect(style.fontWeight, FontWeight.w400, reason: label);
          }

          // Geometry: the active step's label sits right of its 16px
          // indicator, and every label shares one left edge.
          final left = tester.getTopLeft(find.text('Opening session')).dx;
          expect(tester.getTopLeft(find.text('Loading terminal')).dx, left);
          expect(tester.getTopLeft(find.text('Relay')).dx, left);
          final spinner = tester.getTopLeft(
            find.descendant(
              of: _row('Opening session'),
              matching: find.byType(CarbonSpinner),
            ),
          );
          expect(left - spinner.dx, greaterThanOrEqualTo(16));
        },
        target: _remoteTarget,
        extraOverrides: [
          supervisorStatusProvider(
            testAgentDeviceId,
          ).overrideWith((ref) => Stream.value(const Connected())),
          focusedMachineNameProvider.overrideWithValue('build-server'),
          agentCatalogProvider.overrideWith(_FixedCatalog.new),
          activeSessionOrCachedProvider.overrideWithValue(
            const SessionEntry(
              id: 's1',
              name: 's1',
              createdAt: 0,
              lastUsedAt: 0,
              archived: false,
              running: true,
              tool: 'claude-code',
            ),
          ),
        ],
      );
    },
  );

  testWidgets('a running step keeps its data detail in the mono face', (
    tester,
  ) async {
    await _withBootShell(
      tester,
      (container, terminal) async {
        final detail = tester.widget<RichText>(
          find.textContaining('ws://', findRichText: true),
        );
        TextStyle? detailStyle;
        detail.text.visitChildren((s) {
          if (s is TextSpan && s.text == 'ws://…') detailStyle = s.style;
          return true;
        });
        final t = CarbonTheme.of(tester.element(find.text('Relay')));
        expect(detailStyle!.fontFamily, t.typography.code.fontFamily);
        expect(
          tester.widget<Text>(find.text('Relay')).style!.fontFamily,
          isNot(t.typography.code.fontFamily),
        );
      },
      target: _remoteTarget,
      extraOverrides: [
        supervisorStatusProvider(
          testAgentDeviceId,
        ).overrideWith((ref) => Stream.value(const Connected())),
      ],
    );
  });

  testWidgets('hands off to the workspace at ready', (tester) async {
    await _withBootShell(
      tester,
      (container, terminal) async {
        terminal.add(const TerminalState(attach: CheckoutAttachStatus.ready));
        await _settle(tester);

        expect(find.byType(AgentPanel), findsOneWidget);
        expect(find.byType(WorkspacePanel), findsOneWidget);
        expect(find.text('Opening session'), findsNothing);
      },
      target: _remoteTarget,
      extraOverrides: [
        supervisorStatusProvider(
          testAgentDeviceId,
        ).overrideWith((ref) => Stream.value(const Connected())),
      ],
    );
  });

  testWidgets(
    'a stalled checkout hands off to the workspace, not a blocking-error takeover',
    (tester) async {
      await _withBootShell(
        tester,
        (container, terminal) async {
          terminal.add(
            const TerminalState(attach: CheckoutAttachStatus.failed),
          );
          await _settle(tester);

          // The workspace itself is mounted — neither the boot screen nor
          // workspaceBlockingError's full-screen takeover, which only a
          // transport/session error or a Blocked supervisor status reaches.
          expect(find.byType(AgentPanel), findsOneWidget);
          expect(find.text('Opening session'), findsNothing);
        },
        target: _remoteTarget,
        extraOverrides: [
          supervisorStatusProvider(
            testAgentDeviceId,
          ).overrideWith((ref) => Stream.value(const Connected())),
        ],
      );
    },
  );

  testWidgets(
    'a readiness regression after hand-off does not re-mount the boot overlay',
    (tester) async {
      await _withBootShell(
        tester,
        (container, terminal) async {
          terminal.add(
            const TerminalState(attach: CheckoutAttachStatus.ready),
          );
          await _settle(tester);
          expect(find.byType(AgentPanel), findsOneWidget);

          // The one-way latch: a level-triggered readiness regressing back to
          // a holding state (a fresh handshake, a mobile foreground
          // re-attach) must not re-cover the workspace — that would unmount
          // the GlobalKey-identified panels underneath.
          terminal.add(const TerminalState());
          await _settle(tester);

          expect(find.byType(AgentPanel), findsOneWidget);
          expect(find.text('Opening session'), findsNothing);
          expect(find.text('Connecting to this computer'), findsNothing);
        },
        target: _remoteTarget,
        extraOverrides: [
          supervisorStatusProvider(
            testAgentDeviceId,
          ).overrideWith((ref) => Stream.value(const Connected())),
        ],
      );
    },
  );

  testWidgets(
    'a stalled checkout before prefs apply shows the retry card, and Retry '
    'runs once and disables itself while pending',
    (tester) async {
      // Prefs that never arrive keep the boot screen up past `stalled`, which
      // is otherwise the readiness that hands off to the workspace.
      final prefs = StreamController<ProjectPreferences>();
      addTearDown(prefs.close);
      final gate = Completer<void>();
      final fake = _FakeMachineConnection(gate);
      await _withBootShell(
        tester,
        (container, terminal) async {
          terminal.add(
            const TerminalState(attach: CheckoutAttachStatus.failed),
          );
          await _settle(tester);

          // Title and subtitle render as one rich text.
          expect(
            find.textContaining(
              'The session stalled while loading Check that Antgrid is running '
              'on build-server, then retry.',
            ),
            findsOneWidget,
          );
          expect(_indicator(tester, 'Loading terminal'), 'errorFilled');
          expect(find.byType(AgentPanel), findsNothing);

          await tester.tap(find.text('Retry'));
          await tester.pump();
          expect(fake.retries, 1);
          expect(find.text('Retrying…'), findsOneWidget);
          expect(find.text('Retry'), findsNothing);

          // Disabled at the widget, not only by _retry's re-entry guard.
          expect(
            tester
                .widget<CarbonNotification>(find.byType(CarbonNotification))
                .action
                ?.onPressed,
            isNull,
          );

          gate.complete();
          await _settle(tester);
          expect(find.text('Retry'), findsOneWidget);
        },
        target: _remoteTarget,
        preferences: prefs.stream,
        extraOverrides: [
          supervisorStatusProvider(
            testAgentDeviceId,
          ).overrideWith((ref) => Stream.value(const Connected())),
          machineConnectionProvider.overrideWith(() => fake),
          focusedMachineNameProvider.overrideWithValue('build-server'),
        ],
      );
    },
  );
}

class _FakeMachineConnection extends MachineConnectionNotifier {
  _FakeMachineConnection(this._gate);

  final Completer<void> _gate;
  int retries = 0;

  @override
  Future<void> retryAgentConnection() {
    retries++;
    return _gate.future;
  }
}
