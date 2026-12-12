import 'dart:async';

import 'package:antgrid/constants/breakpoints.dart';
import 'package:antgrid/launcher/host_control_client.dart';
import 'package:antgrid/models/handler_state.dart';
import 'package:antgrid/models/terminal_models.dart';
import 'package:antgrid/providers/account_agents.dart';
import 'package:antgrid/providers/agent_transport.dart';
import 'package:antgrid/providers/auth.dart';
import 'package:antgrid/providers/device_provisioning.dart';
import 'package:antgrid/providers/providers.dart';
import 'package:antgrid/providers/remote_access.dart';
import 'package:antgrid/providers/value_controller.dart';
import '../helpers/fake_agent_transport.dart';
import 'package:antgrid/widgets/brand_mark.dart';
import 'package:antgrid/widgets/session_overflow_menu.dart';
import 'package:antgrid/widgets/session_breadcrumb.dart';
import 'package:antgrid/widgets/window_title_bar.dart';
import 'package:antgrid/window/window_chrome.dart';
import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';

import '../helpers/carbon_guard.dart';
import '../helpers/prefs_test_mock.dart';
import '../helpers/test_store_overrides.dart';

/// Compound `<machine>.<project>` registration id, const so it can be
/// `pumpAt`'s default.
const _focusedProjectId = 'agent-123.test-project';

/// A policy that answers when the test says so, so one mounted bar can be
/// watched across the chip's label change.
class _PendingPolicyNotifier extends RemoteAccessPolicyNotifier {
  _PendingPolicyNotifier(this._answer);
  final Future<RemoteAccessPolicy> _answer;
  @override
  Future<RemoteAccessPolicy> build() => _answer;
}

// A Carbon tooltip is not a Material one, so `byTooltip` cannot find it; the
// button carries the same text as its semantic label.
Finder _barButton(String label) => find.byWidgetPredicate(
  (w) => w is CarbonButton && w.semanticLabel == label,
);

CarbonIcons _glyphOf(WidgetTester tester, String label) =>
    (tester.widget<CarbonButton>(_barButton(label)).icon! as CarbonIcon).icon;

// Default-size icon-only button at compact density, which is what a desktop
// mount gets.
const _slotExtent = 32.0;

void main() {
  late TestStoreOverrides stores;

  setUp(() async {
    useInMemoryPrefs();
    stores = await buildTestStoreOverrides();
  });

  tearDown(() {
    stores.close();
  });

  /// Pumps with a project focused by default, which is what puts the session
  /// controls in scope at all: with nothing focused the bar is the New Session
  /// screen's, and that route deliberately carries none of them (see
  /// `WindowTitleBarContents.build`). A test about the tiers would otherwise
  /// pass on the wrong reason — or fail while the tier logic is fine. Pass
  /// `projectId: null` to exercise that unfocused row itself.
  Future<void> pumpAt(
    WidgetTester tester,
    double width, {
    List<Override> extraOverrides = const [],
    String? projectId = _focusedProjectId,
  }) async {
    tester.view.physicalSize = Size(width, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          ...stores.overrides,
          ...extraOverrides,
          // The title bar's remote-access control reads these two, and both
          // are account/keychain-backed: the real inventory fetch reads the
          // session cookie out of the keychain and the real uuid MINTS a host
          // identity on desktop. Riverpod 3 asserts on a provider overridden twice in
          // one container, so a test wanting different values must not also
          // pass them in [extraOverrides].
          accountAgentsProvider.overrideWith((_) async => const []),
          localDeviceUuidProvider.overrideWith(
            (_) async => 'test-local-device',
          ),
          selectedRegistrationIdProvider.overrideWith((ref) => projectId),
          // A focused id makes projectSessionProvider reachable — the handler
          // control resolves its service through serviceWhenReady — so hand
          // that session a transport instead of letting the real family look
          // for a folder and a socket.
          agentTransportForProvider.overrideWith(
            (ref, projectId) async => FakeAgentTransport(),
          ),
          terminalStateProvider.overrideWith(
            (ref) => Stream.value(const TerminalState()),
          ),
          handlerStateProvider.overrideWith(
            (ref) => Stream.value(const HandlerState.initial()),
          ),
          windowChromeProvider.overrideWithValue(FakeWindowChrome()),
        ],
        child: const MaterialApp(
          home: Scaffold(body: WindowTitleBar(child: WindowTitleBarContents())),
        ),
      ),
    );
    await tester.pump();
  }

  /// Pumps with a sidebar control published, at the bar's narrowest realistic
  /// mount width (`kMediumBreakpoint` — the wrapping `app_shell.dart` never
  /// mounts this widget below it): that control is the only way back to a
  /// hidden drawer, so it must survive there.
  Future<void> pumpSidebar(
    WidgetTester tester, {
    required bool hidden,
    required VoidCallback toggle,
  }) => pumpAt(
    tester,
    kMediumBreakpoint,
    extraOverrides: [
      sidebarControlProvider.overrideWith(
        () => ValueController((hidden: hidden, toggle: toggle)),
      ),
    ],
  );

  testWidgets('shows the square brand mark, never the wordmark', (
    tester,
  ) async {
    try {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      await pumpAt(tester, 1400);
      expect(find.byType(BrandMark), findsOneWidget);
      expect(
        abWidgetsInScope(
          tester,
          scope: find.byType(WindowTitleBar),
          allow: {'AbAgentMark', 'AbCarbonScope'},
        ),
        isEmpty,
      );
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });

  testWidgets('back and forward are disabled with empty history', (
    tester,
  ) async {
    try {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      await pumpAt(tester, 1400);
      // onPressed == null is the design system's disabled contract — asserting
      // only that the buttons exist would pass even if they were live.
      CarbonButton buttonFor(String label) =>
          tester.widget<CarbonButton>(_barButton(label));
      expect(buttonFor('Back').onPressed, isNull);
      expect(buttonFor('Forward').onPressed, isNull);
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });

  // macOS draws no caption block, the one child tall enough to stretch the row
  // on Windows; a row sized by its children rides the top of the bar there.
  for (final platform in [TargetPlatform.windows, TargetPlatform.macOS]) {
    testWidgets('the pane toggle sits level with Back on ${platform.name}', (
      tester,
    ) async {
      try {
        debugDefaultTargetPlatformOverride = platform;
        await pumpAt(tester, 1400);
        expect(
          tester.getCenter(_barButton('Context panel')).dy,
          tester.getCenter(_barButton('Back')).dy,
        );
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    });
  }

  // There used to be a separate, narrower icon-only tier (kTitleBarTierIconOnly
  // = 700px) that hid the chip below it. That tier is gone now that
  // app_shell.dart never mounts this bar below kMediumBreakpoint (840px) in
  // the first place — comfortably above the old 700px floor — so the
  // trailing cluster is unconditional. This guards against a regression at
  // the bar's own narrowest realistic width.
  testWidgets('at the bar\'s minimum mount width the chip is present', (
    tester,
  ) async {
    try {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      await pumpAt(tester, kMediumBreakpoint);
      expect(find.byKey(WindowTitleBarContents.chipSlotKey), findsOneWidget);
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });

  // The session's name lives in the agent bar and NOWHERE else — rendering it
  // here too made a project id flash in this row before the name settled one
  // row down. Asserted with no agent bar mounted, the state that used to show
  // it, so no provider timing can bring it back.
  testWidgets('the title bar never names the session', (tester) async {
    try {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      await pumpAt(tester, 1400);
      expect(find.byType(TitleBarBreadcrumb), findsNothing);
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });

  // The title bar carries no fallback for the session mode control — unlike
  // the old handover behavior, an unmounted agent bar (e.g. an expanded
  // context panel) leaves the mode control unreachable rather than relocating
  // it up here, same as it carries none for the agent mark or the handler
  // shield. The chip is machine-scoped and unaffected either way.
  testWidgets(
    'the title bar never carries the session menu, mounted agent bar or not',
    (tester) async {
      try {
        debugDefaultTargetPlatformOverride = TargetPlatform.windows;
        await pumpAt(
          tester,
          1400,
          extraOverrides: [
            agentBarMountedProvider.overrideWith(() => ValueController(true)),
          ],
        );
        expect(find.byType(SessionOverflowButton), findsNothing);
        expect(find.byKey(WindowTitleBarContents.chipSlotKey), findsOneWidget);
        // Still no name, in either state.
        expect(find.byType(TitleBarBreadcrumb), findsNothing);

        await pumpAt(
          tester,
          1400,
          extraOverrides: [
            agentBarMountedProvider.overrideWith(() => ValueController(false)),
          ],
        );
        expect(find.byType(SessionOverflowButton), findsNothing);
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    },
  );

  // The other side of the gate every session-control test leans on: with
  // nothing focused there is no session for a mode control to speak for, and
  // offering one would be offering a control over nothing. The
  // route-independent parts of the bar stay.
  testWidgets('the New Session row carries no session controls', (
    tester,
  ) async {
    try {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      await pumpAt(tester, 1400, projectId: null);
      expect(find.byType(SessionOverflowButton), findsNothing);
      expect(find.byKey(WindowTitleBarContents.searchSlotKey), findsOneWidget);
      expect(find.byType(BrandMark), findsOneWidget);
      expect(
        abWidgetsInScope(
          tester,
          scope: find.byType(WindowTitleBar),
          allow: {'AbAgentMark', 'AbCarbonScope'},
        ),
        isEmpty,
      );
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });

  // The bar's elastic middle carries the search on EVERY route — it answers
  // into its own popup, so unlike the panel controls it needs nothing on screen
  // to work against.
  testWidgets('the session search sits in the bar', (tester) async {
    try {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      await pumpAt(tester, 1400);
      expect(find.byKey(WindowTitleBarContents.searchSlotKey), findsOneWidget);
      expect(find.text('Search sessions…'), findsOneWidget);
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });

  // The gutter, measured rather than recomputed: the search box is centred on
  // the whole bar, so at a narrow width it reaches back over the nav cluster
  // unless the reserve holds it off. Paint order alone wouldn't save the taps —
  // the field would still cover the buttons, just underneath them.
  // kMediumBreakpoint is the narrowest width the bar ever mounts at (see
  // app_shell.dart), which is where the reserve is closest to yielding to the
  // popup's own floor.
  testWidgets('the search box clears the nav cluster at the narrowest width', (
    tester,
  ) async {
    try {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      await pumpAt(tester, kMediumBreakpoint);
      final forward = tester.getRect(
        _barButton('Forward'),
      );
      final field = tester.getRect(
        find.byKey(WindowTitleBarContents.searchSlotKey),
      );
      expect(field.left, greaterThanOrEqualTo(forward.right));
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });

  // Regression test: the trailing cluster (project-action chips like
  // RemoteAccessControl, the context-panel toggle, the window controls) used
  // to be reserved for ONLY by its fixed, analytically-known members — the
  // window controls — never by the chips, whose width is text-dependent
  // ("Remote on"/"Remote off"/a host name) and so wasn't predictable the way
  // the leading cluster's icon slots are. On a narrow window the centred
  // search box could reach far enough right to paint under the "Remote"
  // chip. `_measuredTrailingWidth` reserves the trailing cluster's REAL
  // rendered width instead — this pins that the search box's right edge
  // clears it. A second `pump()` lets the post-frame measurement's rebuild
  // settle before asserting the reserve it drives.
  testWidgets(
    'the search box clears the trailing chip cluster at the narrowest width',
    (tester) async {
      try {
        debugDefaultTargetPlatformOverride = TargetPlatform.windows;
        await pumpAt(tester, kMediumBreakpoint);
        await tester.pump();
        final chip = tester.getRect(
          find.byKey(const Key('remote-access-chip')),
        );
        final field = tester.getRect(
          find.byKey(WindowTitleBarContents.searchSlotKey),
        );
        expect(field.right, lessThanOrEqualTo(chip.left));
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    },
  );

  // The chip's label differs between routes ("Remote" while the policy loads,
  // "Remote off" once it answers), and the nav cluster and search box used to
  // slide by half that difference on every navigation.
  testWidgets('the search cluster holds still while the chip beside it resizes', (
    tester,
  ) async {
    try {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      final answer = Completer<RemoteAccessPolicy>();
      await pumpAt(
        tester,
        1400,
        extraOverrides: [
          signedInProvider.overrideWith((ref) => true),
          remoteAccessPolicyProvider.overrideWith(
            () => _PendingPolicyNotifier(answer.future),
          ),
        ],
      );
      await tester.pump();

      Rect chip() =>
          tester.getRect(find.byKey(const Key('remote-access-chip')));
      Rect back() => tester.getRect(
        _barButton('Back'),
      );
      Rect field() =>
          tester.getRect(find.byKey(WindowTitleBarContents.searchSlotKey));
      final chipBefore = chip();
      final backBefore = back();
      final fieldBefore = field();

      answer.complete(const RemoteAccessPolicy(enabled: false));
      await tester.pump();
      await tester.pump();

      // The premise: without a width change this test proves nothing.
      expect(chip().width, isNot(chipBefore.width));
      expect(back(), backBefore);
      expect(field(), fieldBefore);
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });

  // Carbon controls assert under an IntrinsicWidth/IntrinsicHeight, and the
  // bar measures its trailing cluster after layout instead, so the chip slot
  // must lay out as a Carbon island at every width the bar mounts at.
  for (final width in [kMediumBreakpoint, 1400.0]) {
    testWidgets('the chip slot lays out Carbon controls at width $width', (
      tester,
    ) async {
      try {
        debugDefaultTargetPlatformOverride = TargetPlatform.windows;
        await pumpAt(tester, width);
        await tester.pump();

        expect(tester.takeException(), isNull);
        final slot = find.byKey(WindowTitleBarContents.chipSlotKey);
        final chip = find.descendant(
          of: slot,
          matching: find.byKey(const Key('remote-access-chip')),
        );
        expect(chip, findsOneWidget);
        expect(tester.widget(chip), isA<CarbonButton>());
        expect(
          find.ancestor(
            of: chip,
            matching: find.byWidgetPredicate(
              (w) => w is IntrinsicWidth || w is IntrinsicHeight,
            ),
          ),
          findsNothing,
        );
        expect(
          tester.getRect(chip).right,
          lessThanOrEqualTo(tester.getRect(slot).right),
        );
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    });
  }

  // Separate test, not a second pump — Riverpod forbids changing a live
  // scope's override COUNT.
  testWidgets('the session search survives a hidden drawer', (tester) async {
    try {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      await pumpSidebar(tester, hidden: true, toggle: () {});
      expect(find.byKey(WindowTitleBarContents.searchSlotKey), findsOneWidget);
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });

  // The slot itself always occupies its width — a control that comes and goes
  // there moves the centred search box between routes — so what must be absent
  // on a route publishing no control is the BUTTON, not the space. The width is
  // asserted too: an empty slot that doesn't measure the button's own footprint
  // reintroduces the drift with the button merely invisible.
  testWidgets('no sidebar control while no workspace is mounted', (
    tester,
  ) async {
    try {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      await pumpAt(tester, 1400);
      expect(
        find.descendant(
          of: find.byKey(WindowTitleBarContents.sidebarSlotKey),
          matching: find.byType(CarbonButton),
        ),
        findsNothing,
      );
      expect(
        tester.getSize(find.byKey(WindowTitleBarContents.sidebarSlotKey)).width,
        _slotExtent,
      );
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });

  testWidgets('the sidebar control reads its CURRENT state and toggles', (
    tester,
  ) async {
    try {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      var toggled = 0;
      await pumpSidebar(tester, hidden: false, toggle: () => toggled++);

      expect(_barButton('Hide projects'), findsOneWidget);
      expect(_glyphOf(tester, 'Hide projects'), CarbonIcons.openPanelFilledLeft);
      // The other half of the reserved-slot pin: a published control occupies
      // exactly what the placeholder holds open, so the row's geometry — and
      // the search box centred on it — is the same on both kinds of route.
      expect(
        tester.getSize(find.byKey(WindowTitleBarContents.sidebarSlotKey)).width,
        _slotExtent,
      );
      await tester.tap(find.byKey(WindowTitleBarContents.sidebarSlotKey));
      await tester.pump();
      expect(toggled, 1);
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });

  // Separate test, not a second pump: Riverpod forbids changing a live
  // ProviderScope's override COUNT, so re-pumping with a different sidebar
  // state has to start a fresh tree.
  testWidgets('a hidden drawer offers to show it', (tester) async {
    try {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      await pumpSidebar(tester, hidden: true, toggle: () {});
      expect(_barButton('Show projects'), findsOneWidget);
      expect(_glyphOf(tester, 'Show projects'), CarbonIcons.openPanelLeft);
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });

  testWidgets('the brand mark is present at the bar\'s minimum width', (
    tester,
  ) async {
    try {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      await pumpAt(tester, kMediumBreakpoint);
      expect(find.byType(BrandMark), findsOneWidget);
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });

  // Unlike the sidebar slot on the other edge (which is null only for one
  // transient frame), the panel slot is null for a whole route's lifetime
  // (New Session, settings) — so it renders a disabled button, not nothing,
  // to read as "unavailable here" rather than missing.
  testWidgets(
    'context panel control is disabled, not absent, while no workspace is mounted',
    (tester) async {
      try {
        debugDefaultTargetPlatformOverride = TargetPlatform.windows;
        await pumpAt(tester, 1400);
        final button = tester.widget<CarbonButton>(
          find.descendant(
            of: find.byKey(WindowTitleBarContents.contextPanelSlotKey),
            matching: find.byType(CarbonButton),
          ),
        );
        expect(button.onPressed, isNull);
        expect(
          tester
              .getSize(find.byKey(WindowTitleBarContents.contextPanelSlotKey))
              .width,
          _slotExtent,
        );
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    },
  );

  testWidgets(
    'the context panel control survives the bar\'s minimum width and toggles',
    (tester) async {
      try {
        debugDefaultTargetPlatformOverride = TargetPlatform.windows;
        var toggled = 0;
        // kMediumBreakpoint is the bar's narrowest realistic mount width — and
        // hidden is the DEFAULT panel mode on tablets and phone landscape, so
        // dropping the control here would leave no way to bring the context
        // panel back.
        await pumpAt(
          tester,
          kMediumBreakpoint,
          extraOverrides: [
            contextPanelControlProvider.overrideWith(
              () => ValueController((hidden: true, toggle: () => toggled++)),
            ),
          ],
        );
        expect(
          find.byKey(WindowTitleBarContents.contextPanelSlotKey),
          findsOneWidget,
        );
        expect(_barButton('Show context panel'), findsOneWidget);
        expect(_glyphOf(tester, 'Show context panel'), CarbonIcons.openPanelRight);
        await tester.tap(
          find.byKey(WindowTitleBarContents.contextPanelSlotKey),
        );
        await tester.pump();
        expect(toggled, 1);
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    },
  );

  testWidgets('a visible context panel keeps an icon toggle that hides it', (
    tester,
  ) async {
    try {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      var toggled = 0;
      await pumpAt(
        tester,
        1400,
        extraOverrides: [
          contextPanelControlProvider.overrideWith(
            () => ValueController((hidden: false, toggle: () => toggled++)),
          ),
        ],
      );
      expect(
        find.descendant(
          of: find.byKey(WindowTitleBarContents.contextPanelSlotKey),
          matching: find.byType(CarbonButton),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: find.byKey(WindowTitleBarContents.contextPanelSlotKey),
          matching: _barButton('Hide context panel'),
        ),
        findsOneWidget,
      );
      expect(_glyphOf(tester, 'Hide context panel'), CarbonIcons.openPanelFilledRight);
      await tester.tap(_barButton('Hide context panel'));
      await tester.pump();
      expect(toggled, 1);
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });
}
