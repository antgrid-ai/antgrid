// The shell frame is a Carbon surface: every ground, drawer, pane edge and
// resize line takes its colour from CarbonTheme, never from the app palette.
// A dark non-zinc palette is what makes that visible: Midnight's own deepest
// background is navy, so any frame piece still reading AbColors shows up.
import 'package:antgrid/design/ab_theme.dart';
import 'package:antgrid/design/theme_presets.dart';
import 'package:antgrid/models/command_models.dart';
import 'package:antgrid/models/file_tree_models.dart';
import 'package:antgrid/models/preferences_models.dart';
import 'package:antgrid/models/preview_models.dart';
import 'package:antgrid/models/session_entry.dart';
import 'package:antgrid/models/session_target.dart';
import 'package:antgrid/models/terminal_models.dart';
import 'package:antgrid/providers/account_agents.dart';
import 'package:antgrid/providers/agent_transport.dart';
import 'package:antgrid/providers/device_provisioning.dart';
import 'package:antgrid/providers/providers.dart';
import 'package:antgrid/providers/sessions.dart';
import 'package:antgrid/providers/value_controller.dart';
import 'package:antgrid/screens/app_shell.dart';
import 'package:antgrid/screens/workspace_shell.dart';
import 'package:antgrid/widgets/agent_panel.dart';
import 'package:antgrid/widgets/agent_transcript_view.dart';
import 'package:antgrid/widgets/projects_drawer.dart';
import 'package:antgrid/widgets/resizable_pane.dart';
import 'package:antgrid/widgets/workspace_menu_button.dart';
import 'package:antgrid/widgets/workspace_panel.dart';
import 'package:antgrid/window/window_chrome.dart';
import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';

import '../helpers/carbon_guard.dart';
import '../helpers/fake_agent_transport.dart';
import '../helpers/prefs_test_mock.dart';
import '../helpers/test_store_overrides.dart';
import '../helpers/toast_host.dart';
import '../helpers/workspace_shell_harness.dart' show testAgentDeviceId;

/// A device the shell is pumped on: its window and platform.
class ShellEnv {
  const ShellEnv(this.name, this.size, this.platform);

  final String name;
  final Size size;
  final TargetPlatform platform;
}

const phoneEnv = ShellEnv('phone', Size(400, 800), TargetPlatform.android);
const tabletEnv = ShellEnv('tablet', Size(1600, 1200), TargetPlatform.android);
const desktopEnv = ShellEnv('desktop', Size(1400, 900), TargetPlatform.windows);

final _midnight = kPresets[AbThemePreset.midnight]!;

/// The Carbon colours a dark palette resolves to.
CarbonColors get _dark => CarbonThemeData.forBrightness(Brightness.dark).colors;

SessionEntry _chatSession() => SessionEntry(
  id: 'session-1',
  name: 'Session 1',
  createdAt: 0,
  lastUsedAt: 0,
  archived: false,
  running: true,
  mode: 'chat',
);

/// [testWidgets] that clears the platform override inside the body: the
/// binding checks foundation debug variables before any tearDown runs.
void testShell(String description, WidgetTesterCallback body) {
  testWidgets(description, (tester) async {
    try {
      await body(tester);
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });
}

/// Pumps the real [AppShell] under the Midnight palette on [env], with the
/// same fakes `pumpWorkspaceShell` uses. That harness builds a theme-less
/// MaterialApp, which resolves to a light palette and cannot tell a Carbon
/// ground from an app one. With [withProject] false the route is
/// `NewSessionScreen`.
Future<ProviderContainer> pumpMidnightApp(
  WidgetTester tester,
  ShellEnv env, {
  bool withProject = true,
  List<Override> extraOverrides = const [],
}) async {
  useInMemoryPrefs();
  debugDefaultTargetPlatformOverride = env.platform;
  tester.view.physicalSize = env.size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  final stores = await buildTestStoreOverrides();
  addTearDown(stores.close);

  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        ...stores.overrides,
        accountAgentsProvider.overrideWith((_) async => const []),
        localDeviceUuidProvider.overrideWith((_) async => 'test-local-device'),
        selectedRegistrationIdProvider.overrideWith(
          (ref) => withProject ? testAgentDeviceId : null,
        ),
        selectedTargetProvider.overrideWith(
          () => ValueController<SessionTarget?>(
            withProject ? const LocalProject(testAgentDeviceId) : null,
          ),
        ),
        terminalStateProvider.overrideWith(
          (ref) => Stream.value(
            const TerminalState(attach: CheckoutAttachStatus.ready),
          ),
        ),
        fileTreeStateProvider.overrideWith(
          (ref) => Stream.value(const FileTreeState()),
        ),
        previewStateProvider.overrideWith(
          (ref) => Stream.value(const PreviewState()),
        ),
        commandStateProvider.overrideWith(
          (ref) => Stream.value(const CommandState()),
        ),
        projectPreferencesProvider.overrideWith(
          (ref) => Stream.value(const ProjectPreferences()),
        ),
        agentTransportForProvider.overrideWith(
          (ref, projectId) async => FakeAgentTransport(),
        ),
        windowChromeProvider.overrideWithValue(FakeWindowChrome()),
        if (withProject) ...[
          activeSessionProvider.overrideWithValue(_chatSession()),
          activeSessionIdProvider.overrideWith(
            () => ValueController<String?>('session-1'),
          ),
        ],
        ...extraOverrides,
      ],
      child: MaterialApp(
        theme: buildAbTheme(_midnight),
        builder: appToastHostBuilder,
        home: const AppShell(),
      ),
    ),
  );
  await tester.pump();
  await tester.pump();
  return ProviderScope.containerOf(tester.element(find.byType(AppShell)));
}

/// Bounded pumps: the shell always has something animating.
Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 4; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

/// The colour of the nearest [ColoredBox] above [finder].
Color _groundBehind(WidgetTester tester, Finder finder) {
  Color? found;
  tester.element(finder.first).visitAncestorElements((e) {
    final w = e.widget;
    if (w is ColoredBox) {
      found = w.color;
      return false;
    }
    return true;
  });
  return found!;
}

Finder get _frameScaffoldFinder => find
    .descendant(
      of: find.byType(WorkspaceShell),
      matching: find.byType(Scaffold),
    )
    .first;

Future<void> _pickView(WidgetTester tester, String label) async {
  await _settle(tester);
  await tester.tap(
    find.descendant(
      of: find.byType(WorkspaceMenuPanel),
      matching: find.text(label),
    ),
  );
  await _settle(tester);
}

Finder get _resizeHitArea => find.byWidgetPredicate(
  (w) => w is MouseRegion && w.cursor == SystemMouseCursors.resizeColumn,
);

/// The resize handle's painted line.
Color _lineColor(WidgetTester tester) {
  final box = tester.widget<DecoratedBox>(
    find.descendant(
      of: find.descendant(
        of: _resizeHitArea,
        matching: find.byType(AnimatedContainer),
      ),
      matching: find.byType(DecoratedBox),
    ),
  );
  return (box.decoration as BoxDecoration).color!;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  for (final env in [phoneEnv, tabletEnv, desktopEnv]) {
    group(env.name, () {
      testShell('the frame is one Carbon surface with no Ab widget in it', (
        tester,
      ) async {
        await pumpMidnightApp(tester, env);

        expect(
          abWidgetsInScope(
            tester,
            scope: find.byType(WorkspaceShell),
            // The tab content below the workspace tab bar is not part of the
            // frame.
            allow: {'AbAgentMark', 'AbCarbonScope', 'WorkspacePanel'},
          ),
          isEmpty,
        );
      });

      testShell('the chat ground is Carbon, not the app palette', (
        tester,
      ) async {
        await pumpMidnightApp(tester, env);

        expect(find.byType(AgentTranscriptView), findsOneWidget);
        final ground = _groundBehind(tester, find.byType(AgentTranscriptView));
        expect(ground, _dark.background);
        expect(ground, isNot(_midnight.bgDeepest));
      });

      // A mouse desktop mounts no Scaffold of its own; the root ground above
      // covers it.
      if (env != desktopEnv) {
        testShell('the Scaffold paints the Carbon background', (tester) async {
          await pumpMidnightApp(tester, env);

          expect(
            tester.widget<Scaffold>(_frameScaffoldFinder).backgroundColor,
            _dark.background,
          );
        });
      }
    });
  }

  group('phone drawer', () {
    testShell('is square, Carbon-grounded and scrimmed by overlay', (
      tester,
    ) async {
      await pumpMidnightApp(tester, phoneEnv);

      expect(
        tester.widget<Scaffold>(_frameScaffoldFinder).drawerScrimColor,
        _dark.overlay,
      );

      tester.state<ScaffoldState>(_frameScaffoldFinder).openDrawer();
      await _settle(tester);

      final drawer = tester.widget<Drawer>(find.byType(Drawer));
      expect(drawer.backgroundColor, _dark.background);
      expect(drawer.shape, const RoundedRectangleBorder());
      expect(tester.getSize(find.byType(Drawer)).width, 304);
    });
  });

  group('tablet panes', () {
    testShell('the sidebar backing is the Carbon background', (tester) async {
      await pumpMidnightApp(tester, tabletEnv);

      expect(
        _groundBehind(tester, find.byType(ProjectsDrawer)),
        _dark.background,
      );
      expect(tester.getSize(find.byType(ProjectsDrawer)).width, 304);
    });

    DecoratedBox paneEdge(WidgetTester tester) => tester.widget<DecoratedBox>(
      find
          .ancestor(
            of: find.byType(WorkspacePanel),
            matching: find.byType(DecoratedBox),
          )
          .first,
    );

    BoxDecoration paneDecoration(WidgetTester tester) =>
        paneEdge(tester).decoration as BoxDecoration;

    testShell('the context pane has a subtle start hairline', (tester) async {
      await pumpMidnightApp(tester, tabletEnv);
      await _pickView(tester, 'Git');

      expect(
        paneDecoration(tester).border,
        Border(left: BorderSide(color: _dark.borderSubtle00)),
      );
      // The panel fills its whole rect with an opaque surface, so a border
      // painted behind it would never show.
      expect(paneEdge(tester).position, DecorationPosition.foreground);
    });

    testShell('the hairline is dropped when expanded beside the sidebar', (
      tester,
    ) async {
      await pumpMidnightApp(tester, tabletEnv);
      await _pickView(tester, 'Git');

      tester.widget<WorkspacePanel>(find.byType(WorkspacePanel)).onToggleExpand!();
      await _settle(tester);

      expect(paneDecoration(tester).border, isNull);
    });

    testShell('an expanded pane covers the agent without squeezing its bar', (
      tester,
    ) async {
      await pumpMidnightApp(tester, tabletEnv);
      await _pickView(tester, 'Git');
      final besidePane = tester.getSize(find.byType(AgentBar)).width;
      final agent = tester.element(find.byType(AgentPanel));

      tester.widget<WorkspacePanel>(find.byType(WorkspacePanel)).onToggleExpand!();
      await _settle(tester);

      // Any overflow in the squeezed bar would already have failed the test.
      expect(tester.getSize(find.byType(AgentBar)).width, besidePane);
      expect(tester.element(find.byType(AgentPanel)), same(agent));
    });

    testShell('a closing sidebar never pushes the agent bar off a narrow '
        'tablet', (tester) async {
      const narrow = ShellEnv('narrow tablet', Size(820, 1180), TargetPlatform.android);
      await pumpMidnightApp(tester, narrow);
      await _settle(tester);
      expect(tester.getTopLeft(find.byType(ProjectsDrawer)).dx, 0);

      // A leftward fling on the sidebar's half closes it.
      await tester.flingFrom(const Offset(150, 600), const Offset(-250, 0), 1200);
      for (var frame = 0; frame < 20; frame++) {
        await tester.pump(const Duration(milliseconds: 16));
        expect(
          tester.getRect(find.byType(AgentBar)).right,
          lessThanOrEqualTo(narrow.size.width),
          reason: 'frame $frame',
        );
      }
      expect(tester.getTopLeft(find.byType(AgentBar)).dx, 0);
    });
  });

  group('desktop resize line', () {
    testShell('is subtle at rest, strong on hover, interactive while dragging', (
      tester,
    ) async {
      await pumpMidnightApp(tester, desktopEnv);
      expect(find.byType(ResizablePane), findsOneWidget);

      expect(_lineColor(tester), _dark.borderSubtle00);

      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      addTearDown(mouse.removePointer);
      await mouse.addPointer(location: Offset.zero);
      final handle = tester.getCenter(_resizeHitArea);
      await mouse.moveTo(handle);
      await _settle(tester);
      expect(_lineColor(tester), _dark.borderStrong01);

      await mouse.down(handle);
      await mouse.moveBy(const Offset(-40, 0));
      await tester.pump();
      await mouse.moveBy(const Offset(-20, 0));
      await _settle(tester);
      expect(_lineColor(tester), _dark.borderInteractive);

      await mouse.up();
      await _settle(tester);
    });
  });
}
