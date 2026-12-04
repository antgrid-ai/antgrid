// What the terminal wrapper owes once its chrome is Carbon: no Ab widget, no
// Material or Tooltip, and every part painting the theme the wrapper's own
// AbCarbonScope builds -- Gray 100 under dark, never the White fallback
// CarbonTheme.of answers with when a State reads it from above its scope.
// "Has a scope ancestor" cannot see that, so each pump reads a painted fill
// back off the rendered tree, and the phone pump also checks touch density.
//
// Every part is asserted on screen BEFORE the walk, or an empty result would
// prove nothing. All pumps are native-free except the scrollback status tag,
// which needs rows and so a real engine; that one is skipped visibly.
//
// The terminal grid is Carbon's too: the zinc and light presets paint Carbon
// tokens (and the ANSI table of the same brightness), while the presets that
// colour the terminal themselves keep their own ground under Carbon chrome.
//
// Never pumpAndSettle: the attaching strip owns a 1s periodic timer.
import 'package:antgrid/design/ab_carbon.dart';
import 'package:antgrid/design/ab_theme.dart';
import 'package:antgrid/design/ansi_palette.dart';
import 'package:antgrid/design/theme_presets.dart';
import 'package:antgrid/models/ab_message.dart';
import 'package:antgrid/models/terminal_models.dart';
import 'package:antgrid/project/project_session.dart';
import 'package:antgrid/providers/client_id.dart';
import 'package:antgrid/providers/providers.dart';
import 'package:antgrid/providers/terminal_compose_drafts.dart';
import 'package:antgrid/services/app_settings_service.dart';
import 'package:antgrid/services/terminal_service.dart';
import 'package:antgrid/storage/cached_sessions_store.dart';
import 'package:antgrid/widgets/attach_progress.dart';
import 'package:antgrid/widgets/carbon_empty_state.dart';
import 'package:antgrid/widgets/carbon_pane_surface.dart';
import 'package:antgrid/widgets/composer/carbon_composer_frame.dart';
import 'package:antgrid/widgets/terminal_attachment_uploader.dart';
import 'package:antgrid/widgets/terminal_compose_box.dart';
import 'package:antgrid/widgets/terminal_drop_target.dart';
import 'package:antgrid/widgets/terminal_history_scrollbar.dart';
import 'package:antgrid/widgets/terminal_history_view.dart';
import 'package:antgrid/widgets/terminal_hydration_strip.dart';
import 'package:antgrid/widgets/terminal_quick_actions_bar.dart';
import 'package:antgrid/widgets/terminal_upload_button.dart';
import 'package:antgrid/widgets/terminal_upload_strip.dart';
import 'package:antgrid/widgets/terminal_view_wrapper.dart';
import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ghostty_vte_flutter/ghostty_vte_flutter.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:super_drag_and_drop/super_drag_and_drop.dart';

import '../helpers/carbon_guard.dart';
import '../helpers/fake_agent_transport.dart';
import '../helpers/fake_drop_session.dart';
import '../helpers/prefs_test_mock.dart';
import '../helpers/toast_host.dart';

late SharedPreferencesWithCache _prefs;

const _me = 'this-install';
const _other = 'some-other-device';

bool _hasNative() {
  try {
    GhosttyVt.newTerminal(cols: 8, rows: 2).close();
    return true;
  } catch (_) {
    return false;
  }
}

typedef _Rig = ({TerminalService service, FakeAgentTransport transport});

Future<_Rig> _makeService(
  void Function(Future<void> Function()) registerTearDown, {
  ProjectSessionMode mode = ProjectSessionMode.local,
}) async {
  final transport = FakeAgentTransport();
  final cache = await CachedSessionsStore.open();
  final session = ProjectSession(
    projectId: 'p',
    transport: transport,
    mode: mode,
    cachedSessionsStore: cache,
    onClose: () async => await transport.dispose(),
  );
  final service = session.servicesForCheckout('main').terminalService;
  registerTearDown(() async {
    await session.close();
  });
  return (service: service, transport: transport);
}

TerminalTab _tab({
  String id = 't1',
  String type = 'service',
  TerminalSessionState state = TerminalSessionState.running,
  String? driver,
}) {
  final tab = TerminalTab(
    terminalId: id,
    name: id,
    sessionState: state,
    type: type,
    cols: 80,
    rows: 24,
    driverClientId: driver,
  );
  tab.ghostty.attachExternalTransport(writeBytes: (_) => true);
  // Never enters TerminalService's own tab map, so nothing else disposes it.
  addTearDown(() async => tab.ghostty.dispose());
  return tab;
}

/// The hydration record for [stage], keyed the way the wrapper reads it.
TerminalState _hydrated(
  TerminalAttachStage stage, {
  String id = 't1',
  int? requestedAtMs,
}) => TerminalState(
  hydration: {id: TerminalHydration(stage: stage, requestedAtMs: requestedAtMs)},
);

void _archive(TerminalTab tab) => tab.history.applyBoundary(
  const TerminalHistoryBoundary(
    epoch: 1,
    firstRowId: 0,
    nextRowId: 400,
    status: 'recording',
  ),
);

Future<void> _pumpPane(
  WidgetTester tester,
  Brightness brightness,
  TerminalTab tab,
  TerminalService service, {
  TerminalState state = const TerminalState(),
  TerminalTab? agentTab,
  TerminalAttachBoard? board,
  Key? key,
  AbThemePreset? preset,
}) async {
  // The palette must match the brightness, or a light run renders the dark
  // zinc chrome and ground under ThemeData.light().
  final palette = preset != null
      ? kPresets[preset]!
      : brightness == Brightness.dark
      ? kDefaultPalette
      : kPresets[AbThemePreset.light]!;
  await tester.pumpWidget(
    ProviderScope(
      key: key,
      overrides: [
        clientIdProvider.overrideWith((ref) => Future.value(_me)),
        agentTerminalProvider.overrideWith((ref) => agentTab),
        appSettingsServiceProvider.overrideWith(
          () => AppSettingsService(
            _prefs,
            preset == null
                ? AppSettings.fromPrefs(_prefs)
                : AppSettings.fromPrefs(
                    _prefs,
                  ).copyWith(preset: preset, followSystemBrightness: false),
          ),
        ),
        terminalStateProvider.overrideWith((ref) => Stream.value(state)),
        if (board != null) terminalAttachBoardProvider.overrideWithValue(board),
      ],
      child: MaterialApp(
        builder: appToastHostBuilder,
        theme: preset != null
            ? buildAbTheme(palette)
            : (brightness == Brightness.dark
                      ? ThemeData.dark()
                      : ThemeData.light())
                  .copyWith(extensions: <ThemeExtension<dynamic>>[palette]),
        home: Scaffold(
          body: Center(
            child: SizedBox(
              width: 360,
              height: 520,
              child: TerminalViewWrapper(tab: tab, terminalService: service),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pump();
  await tester.pump();
}

Future<void> _unmount(WidgetTester tester) =>
    tester.pumpWidget(const SizedBox.shrink());

Finder _carbonButtonNamed(String name) => find.byWidgetPredicate(
  (w) => w is CarbonButton && (w.semanticLabel ?? w.label) == name,
  description: 'CarbonButton "$name"',
);

Finder _keyCap(String label) => find.byWidgetPredicate(
  (w) => w is CarbonInteraction && w.label == label,
  description: 'key "$label"',
);

/// The LIVE pane's view: first in the wrapper's Stack, so it keeps naming it
/// once the reader mounts a second engine over it.
GhosttyTerminalView _liveView(WidgetTester tester) =>
    tester.widget<GhosttyTerminalView>(find.byType(GhosttyTerminalView).first);

bool _paints(Widget w, Color color) =>
    (w is ColoredBox && w.color == color) ||
    (w is DecoratedBox &&
        w.decoration is BoxDecoration &&
        (w.decoration as BoxDecoration).color == color);

/// A fill painted somewhere INSIDE [part].
void _expectFillWithin(Finder part, Color color, String what) => expect(
  find.descendant(
    of: part,
    matching: find.byWidgetPredicate((w) => _paints(w, color)),
  ),
  findsWidgets,
  reason: '$what paints the theme token',
);

/// The wrapper's own ground, painted under the whole pane. Carbon's background
/// is also the terminal ground on the default path, so a part's backdrop
/// check must not be satisfied by it.
bool _isHostFill(Widget w) => w is ColoredBox && w.child is FocusScope;

/// A fill painted BEHIND [part], by one of its ancestors below the terminal
/// ground: walking stops at the host fill, which would otherwise match any
/// token Carbon's background shares with it.
void _expectFillBehind(Finder part, Color color, String what) {
  var found = false;
  part.evaluate().first.visitAncestorElements((e) {
    final w = e.widget;
    if (_isHostFill(w) || w is TerminalDropTarget) return false;
    if (_paints(w, color)) {
      found = true;
      return false;
    }
    return true;
  });
  expect(found, isTrue, reason: '$what paints the theme token');
}

/// The shared contract: [parts] are on screen, and nothing under the wrapper is
/// an Ab widget, a Material or a Tooltip.
///
/// Theme reads are NOT proved here: every part sits below the wrapper's root
/// scope, so `CarbonTheme.of` could never fall back for it. Only a painted
/// fill read back off the tree (`_expectFillWithin` / `_expectFillBehind`)
/// catches a State reading the theme from above the scope.
void _expectCarbon(
  WidgetTester tester,
  Map<String, Finder> parts, {
  int? scopes,
}) {
  final wrapper = find.byType(TerminalViewWrapper);
  expect(wrapper, findsOneWidget);
  parts.forEach((name, part) {
    expect(part, findsWidgets, reason: '$name must render before the walk');
  });

  // Nothing may sit between the wrapper and its root scope, where the walk
  // below would not look.
  final children = <Widget>[];
  tester.element(wrapper).visitChildren((e) => children.add(e.widget));
  expect(children.map((w) => w.runtimeType), [AbCarbonScope]);

  // abWidgetsInScope stops at an allowed name, so each scope is walked from
  // its own element; nested scopes get their own turn.
  final scopeFinder = find.descendant(
    of: wrapper,
    matching: find.byType(AbCarbonScope),
  );
  final count = scopeFinder.evaluate().length;
  expect(scopeFinder, findsWidgets);
  if (scopes != null) expect(count, scopes);
  for (var i = 0; i < count; i++) {
    expect(
      abWidgetsInScope(
        tester,
        scope: scopeFinder.at(i),
        allow: const {'AbCarbonScope', 'AbAgentMark'},
      ),
      isEmpty,
      reason: 'Ab widget inside scope $i',
    );
  }

  // Carbon's own text input wraps a Material of its own, which is the
  // package's business; the terminal view is skipped for the same reason.
  const skip = {'GhosttyTerminalView', 'CarbonTextInput'};
  final offenders = <String>[];
  var visited = 0;
  void visit(Element element) {
    final name = element.widget.runtimeType.toString();
    if (skip.contains(name)) return;
    visited++;
    if (name == 'Tooltip' || name == 'Material') offenders.add(name);
    element.visitChildren(visit);
  }

  tester.element(wrapper).visitChildren(visit);
  expect(visited, greaterThan(parts.length), reason: 'the scan reached nothing');
  expect(offenders, isEmpty);
}

bool get _phone => defaultTargetPlatform == TargetPlatform.android;

void _carbonTest(
  String name,
  Future<void> Function(WidgetTester tester, Brightness brightness) body, {
  bool skip = false,
}) {
  for (final brightness in Brightness.values) {
    testWidgets(
      '$name (${brightness.name})',
      (tester) async {
        debugHasPhysicalKeyboardOverride = !_phone;
        addTearDown(() => debugHasPhysicalKeyboardOverride = null);
        await body(tester, brightness);
      },
      variant: const TargetPlatformVariant({
        TargetPlatform.windows,
        TargetPlatform.android,
      }),
      skip: skip,
    );
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    useInMemoryPrefs();
    _prefs = await openAppSettingsPrefs();
  });

  _carbonTest('live pane with quick bar, prompt box, upload key, hydration '
      'strip and upload strip', (tester, brightness) async {
    debugHasPhysicalKeyboardOverride = false;
    final h = await _makeService(addTearDown);
    final tab = _tab();
    final board = TerminalAttachBoard();
    await _pumpPane(
      tester,
      brightness,
      tab,
      h.service,
      state: _hydrated(TerminalAttachStage.cold, requestedAtMs: 1000),
      board: board,
    );
    await tester.tap(_keyCap('Show keyboard'));
    await tester.pump();
    final key = TerminalComposeDrafts.keyFor(
      projectId: h.service.projectId,
      checkoutId: h.service.checkoutId,
      terminalId: tab.terminalId,
    );
    board.acquire(key).value = const AttachProgress.staging('shot.png');
    await tester.pump();

    _expectCarbon(tester, {
      'quick bar': find.byType(TerminalQuickActionsBar),
      'prompt box': find.byType(TerminalComposeBox),
      'upload key': find.byType(TerminalUploadButton),
      'hydration strip': find.byType(TerminalHydrationStrip),
      'upload strip': find.byType(TerminalUploadStrip),
    }, scopes: 1);
    final expected = CarbonThemeData.forBrightness(brightness);
    _expectFillWithin(
      find.byType(TerminalHydrationStrip),
      expected.colors.layer01,
      'hydration strip',
    );
    _expectFillWithin(
      find.byType(TerminalUploadButton),
      expected.colors.layer01,
      'upload key',
    );
    _expectFillWithin(_keyCap('Esc'), expected.layer(1), 'key cap');
    // The White fallback is compact density, so a key cap built from a theme
    // read above the scope is shorter than the touch target, in either
    // brightness.
    if (_phone) {
      expect(
        tester.getSize(_keyCap('Esc')).height,
        AbCarbonScope.touchTarget,
        reason: "key cap is built at the scope's touch density",
      );
    }
    _expectFillWithin(
      find.byType(CarbonComposerFrame),
      expected.layer(1),
      'prompt box',
    );
    _expectFillWithin(
      find.byType(TerminalUploadStrip),
      expected.colors.background,
      'upload strip',
    );

    await _unmount(tester);
    board.release(key);
  });

  _carbonTest('live selection toolbar', (tester, brightness) async {
    final h = await _makeService(addTearDown);
    final tab = _tab(type: 'agent');
    await _pumpPane(tester, brightness, tab, h.service, agentTab: tab);

    // What the engine reports for a real drag-select, fired directly so no
    // native VT is needed.
    _liveView(tester).onSelectionContentChanged!(
      const GhosttyTerminalSelectionContent(
        selection: GhosttyTerminalSelection(
          base: GhosttyTerminalCellPosition(row: 0, col: 0),
          extent: GhosttyTerminalCellPosition(row: 0, col: 4),
        ),
        text: 'hello',
      ),
    );
    await tester.pump();

    _expectCarbon(tester, {
      'Copy': _carbonButtonNamed('Copy'),
      'Send to agent': _carbonButtonNamed('Send to agent'),
      'Return to live': _carbonButtonNamed('Return to live'),
    }, scopes: 1);
    _expectFillBehind(
      _carbonButtonNamed('Copy'),
      CarbonThemeData.forBrightness(brightness).colors.layer01,
      'selection toolbar plate',
    );
    await _unmount(tester);
  });

  _carbonTest('non-driver letterbox with the take-control strip', (
    tester,
    brightness,
  ) async {
    final h = await _makeService(addTearDown);
    final tab = _tab(driver: _other);
    await _pumpPane(tester, brightness, tab, h.service);

    _expectCarbon(tester, {
      'take control': _carbonButtonNamed('Take control'),
      'strip copy': find.text('Sized by another device'),
      'strip helper': find.text('Take control to fit this screen'),
    }, scopes: 1);
    _expectFillBehind(
      find.text('Sized by another device'),
      CarbonThemeData.forBrightness(brightness).colors.layer01,
      'take-control strip',
    );
    await _unmount(tester);
  });

  // The reader opens from the live view's own scroll-past-top callback, which
  // is exactly what a user pushing at the top fires.
  _carbonTest('scrollback reader with failure notification, empty state, Copy '
      'and Jump to live', (tester, brightness) async {
    final h = await _makeService(addTearDown);
    final tab = _tab();
    _archive(tab);
    await _pumpPane(tester, brightness, tab, h.service);

    _liveView(tester).onScrollPastTop!();
    await tester.pump();
    await tester.pump();
    tab.history.noteRequestFailed('The agent did not answer.');
    await tester.pump();
    tester
        .widget<TerminalHistoryView>(find.byType(TerminalHistoryView))
        .onSelectionChanged!(true);
    await tester.pump();

    _expectCarbon(tester, {
      'reader': find.byType(TerminalHistoryView),
      'scrollbar': find.byType(TerminalHistoryScrollbar),
      'empty state': find.byType(CarbonEmptyState),
      'failure notification': find.byType(CarbonNotification),
      'Copy': _carbonButtonNamed('Copy'),
      'Jump to live': _carbonButtonNamed('Jump to live'),
    });
    final colors = CarbonThemeData.forBrightness(brightness).colors;
    _expectFillWithin(
      find.byType(CarbonNotification),
      colors.notificationBackgroundWarning,
      'failure notification',
    );
    // The notification sits in the reader's own scope; the Jump to live button
    // belongs to the wrapper's.
    _expectFillWithin(
      _carbonButtonNamed('Jump to live'),
      colors.buttonSecondary,
      'Jump to live',
    );
    await _unmount(tester);
  });

  // Rows reach the reader's own engine, so the status tag needs the real VT.
  final native = _hasNative();
  _carbonTest(
    'scrollback reader status tag [needs the native VT]',
    (tester, brightness) async {
      final h = await _makeService(addTearDown);
      final tab = _tab();
      const boundary = TerminalHistoryBoundary(
        epoch: 1,
        firstRowId: 0,
        nextRowId: 400,
        status: 'recording',
        gapped: true,
      );
      tab.history
        ..applyBoundary(boundary)
        ..markRequested('seed');
      tab.history.applyPage(
        TerminalHistoryPageMessage(
          id: 'history',
          timestamp: 0,
          terminalId: 't1',
          runId: 'run-1',
          attachmentId: 'att-1',
          requestId: 'seed',
          expired: false,
          beforeRowId: 0,
          history: boundary,
          rows: List.generate(
            400,
            (i) => TerminalHistoryRow(
              rowId: i,
              cols: 80,
              wrapped: false,
              spans: [
                TerminalHistorySpan(text: 'row $i', cells: 7, sgr: '\x1b[0m'),
              ],
            ),
          ),
        ),
      );
      await _pumpPane(tester, brightness, tab, h.service);
      _liveView(tester).onScrollPastTop!();
      await tester.pump();
      await tester.pump();

      _expectCarbon(tester, {
        'reader': find.byType(TerminalHistoryView),
        'status tag': find.byType(CarbonTag),
        'Jump to live': _carbonButtonNamed('Jump to live'),
      });
      _expectFillWithin(
        find.byType(CarbonTag),
        CarbonThemeData.forBrightness(brightness).colors.tagGray.background,
        'status tag',
      );
      _expectFillWithin(
        _carbonButtonNamed('Jump to live'),
        CarbonThemeData.forBrightness(brightness).colors.buttonSecondary,
        'Jump to live',
      );
      await _unmount(tester);
    },
    // The reader's own engine is opened by _openScratchEngine ->
    // GhosttyVt.newTerminal, which has no native-free route.
    skip: !native,
  );

  _carbonTest('the live view, its underlay and its cursor paint Carbon tokens', (
    tester,
    brightness,
  ) async {
    final h = await _makeService(addTearDown);
    final tab = _tab();
    await _pumpPane(tester, brightness, tab, h.service);

    final carbon = CarbonThemeData.forBrightness(brightness).colors;
    final view = _liveView(tester);
    expect(view.backgroundColor, carbon.background);
    expect(view.cursorColor, carbon.textPrimary);
    expect(view.unfocusedCursorColor, carbon.textSecondary);
    expect(carbon.highlight.a, 1.0, reason: 'the selection fill is opaque');
    expect(view.selectionColor, carbon.highlight);
    expect(view.hyperlinkColor, carbon.linkPrimary);
    expect(view.scrollbarThumbColor, carbon.borderStrong01);
    expect(view.palette, same(ansiPaletteFor(carbon.background)));
    expect(view.foregroundColor, ansiForegroundFor(carbon.background));
    expect(
      view.palette,
      same(
        brightness == Brightness.light ? kAnsiPaletteLight : kAnsiPaletteDark,
      ),
    );

    final underlay = find.byWidgetPredicate(_isHostFill);
    expect(underlay, findsOneWidget);
    expect(tester.widget<ColoredBox>(underlay).color, carbon.background);
    // Painted, not merely configured: the fill covers the whole pane.
    expect(tester.getSize(underlay), tester.getSize(find.byType(TerminalDropTarget)));
    await _unmount(tester);
  });

  _carbonTest("the scrollback reader paints the live pane's own colours", (
    tester,
    brightness,
  ) async {
    final h = await _makeService(addTearDown);
    final tab = _tab();
    _archive(tab);
    await _pumpPane(tester, brightness, tab, h.service);

    _liveView(tester).onScrollPastTop!();
    await tester.pump();
    await tester.pump();

    final carbon = CarbonThemeData.forBrightness(brightness).colors;
    final live = _liveView(tester);
    final reader = tester.widget<TerminalHistoryView>(
      find.byType(TerminalHistoryView),
    );
    expect(reader.colors.background, live.backgroundColor);
    expect(reader.colors.foreground, live.foregroundColor);
    expect(reader.colors.palette, same(live.palette));
    expect(reader.colors.selection, live.selectionColor);
    expect(reader.colors.hyperlink, live.hyperlinkColor);
    expect(reader.colors.scrollbarThumb, live.scrollbarThumbColor);
    expect(reader.colors.background, carbon.background);
    // Every fill between the reader and the host fill, which is the one that
    // paints behind the letterbox: a strip beside the reader's own ground would
    // show as a differing colour here.
    final behind = <Color>[];
    tester.element(find.byType(TerminalHistoryView)).visitAncestorElements((e) {
      final w = e.widget;
      if (w is ColoredBox) behind.add(w.color);
      return !_isHostFill(w);
    });
    expect(behind.length, greaterThanOrEqualTo(2));
    expect(behind.toSet(), {carbon.background});
    await _unmount(tester);
  });

  testWidgets(
    'a preset that colours the terminal keeps its ground under Carbon chrome',
    (tester) async {
      debugHasPhysicalKeyboardOverride = true;
      addTearDown(() => debugHasPhysicalKeyboardOverride = null);
      final h = await _makeService(addTearDown);
      final tab = _tab();
      final midnight = kPresets[AbThemePreset.midnight]!;
      await _pumpPane(
        tester,
        Brightness.dark,
        tab,
        h.service,
        preset: AbThemePreset.midnight,
      );

      expect(midnight.bgDeepest, const Color(0xFF0A0E27));
      final view = _liveView(tester);
      expect(view.backgroundColor, const Color(0xFF0A0E27));
      expect(view.cursorColor, midnight.accent);
      expect(view.unfocusedCursorColor, midnight.textMuted);
      expect(view.selectionColor, midnight.accent.withValues(alpha: 0.3));
      expect(view.hyperlinkColor, midnight.accent);
      expect(view.scrollbarThumbColor, midnight.borderStrong);
      expect(view.palette, same(ansiPaletteFor(midnight.bgDeepest)));
      expect(
        tester.widget<ColoredBox>(find.byWidgetPredicate(_isHostFill)).color,
        const Color(0xFF0A0E27),
      );

      // The chrome is still Gray 100: only the grid took the preset's ground.
      final carbon = CarbonTheme.of(
        tester.element(find.byType(TerminalColorsBuilder)),
      );
      expect(carbon.brightness, Brightness.dark);
      expect(
        carbon.colors.background,
        CarbonThemeData.forBrightness(Brightness.dark).colors.background,
      );
      expect(carbon.colors.background, isNot(view.backgroundColor));
      await _unmount(tester);
    },
  );

  _carbonTest('stopped before painting: Terminal stopped', (
    tester,
    brightness,
  ) async {
    final h = await _makeService(addTearDown);
    final tab = _tab(state: TerminalSessionState.exited);
    await _pumpPane(tester, brightness, tab, h.service);

    // The stopped view sits entirely inside CarbonPaneSurface's own nested
    // scope, so the wrapper-scope colour coverage comes from the other pumps.
    _expectCarbon(tester, {
      'empty state': find.byType(CarbonEmptyState),
      'heading': find.text('Terminal stopped'),
      'Start': _carbonButtonNamed('Start'),
    }, scopes: 2);
    _expectFillWithin(
      find.byType(CarbonPaneSurface),
      CarbonThemeData.forBrightness(brightness).colors.background,
      'stopped pane',
    );
    await _unmount(tester);
  });

  _carbonTest('stopped after painting: the Start row', (
    tester,
    brightness,
  ) async {
    final h = await _makeService(addTearDown);
    final tab = _tab(state: TerminalSessionState.exited);
    tab.replaceEpoch.value = 1;
    await _pumpPane(tester, brightness, tab, h.service);

    expect(find.byType(GhosttyTerminalView), findsOneWidget);
    _expectCarbon(tester, {
      'exit row': find.text('Process exited'),
      'Start': _carbonButtonNamed('Start'),
    }, scopes: 1);
    _expectFillBehind(
      find.text('Process exited'),
      CarbonThemeData.forBrightness(brightness).colors.layer01,
      'exit row',
    );
    await _unmount(tester);
  });

  _carbonTest('drag-over drop overlay', (tester, brightness) async {
    final h = await _makeService(addTearDown);
    final tab = _tab();
    await _pumpPane(tester, brightness, tab, h.service);

    final session = FakeDropSession();
    final region = tester.widget<DropRegion>(find.byType(DropRegion));
    expect(
      await region.onDropOver(
        DropOverEvent(
          session: session,
          position: DropPosition(local: Offset.zero, global: Offset.zero),
        ),
      ),
      DropOperation.copy,
    );
    // What the platform does once a region has answered with an operation.
    region.onDropEnter?.call(DropEvent(session: session));
    await tester.pump();

    _expectCarbon(tester, {
      'drop offer': find.text('Drop to attach'),
    }, scopes: 1);
    final colors = CarbonThemeData.forBrightness(brightness).colors;
    _expectFillBehind(
      find.text('Drop to attach'),
      colors.background,
      'drop plate',
    );
    _expectFillBehind(
      find.text('Drop to attach'),
      colors.interactive.withValues(alpha: 0.08),
      'drop wash',
    );
    await _unmount(tester);
  });

  _carbonTest('relay attach overlay button', (tester, brightness) async {
    debugHasPhysicalKeyboardOverride = true;
    final h = await _makeService(addTearDown, mode: ProjectSessionMode.relay);
    final tab = _tab();
    await _pumpPane(tester, brightness, tab, h.service);

    _expectCarbon(tester, {
      'attach button': find.byType(TerminalAttachOverlayButton),
    }, scopes: 1);
    _expectFillWithin(
      find.byType(TerminalAttachOverlayButton),
      CarbonThemeData.forBrightness(brightness).colors.background,
      'attach button',
    );
    await _unmount(tester);
  });

  _carbonTest('failed, ended, unavailable and paused hydration', (
    tester,
    brightness,
  ) async {
    final h = await _makeService(addTearDown);
    final tab = _tab();
    final colors = CarbonThemeData.forBrightness(brightness).colors;
    final cases = <(String, TerminalState, String)>[
      (
        'failed',
        _hydrated(TerminalAttachStage.failed),
        "couldn't load this terminal",
      ),
      (
        'ended',
        _hydrated(TerminalAttachStage.ended),
        'this session has ended',
      ),
      (
        'unavailable',
        _hydrated(TerminalAttachStage.unavailable),
        'Terminal no longer available',
      ),
      (
        'paused',
        const TerminalState(inputPaused: true),
        'reconnecting — input paused',
      ),
    ];
    for (final (name, state, label) in cases) {
      await _pumpPane(
        tester,
        brightness,
        tab,
        h.service,
        state: state,
        key: ValueKey(name),
      );
      _expectCarbon(tester, {
        'hydration strip': find.byType(TerminalHydrationStrip),
        '$name label': find.text(label),
      }, scopes: 1);
      if (name == 'failed') {
        expect(find.widgetWithText(CarbonButton, 'Retry'), findsOneWidget);
        _expectFillWithin(
          find.byType(CarbonNotification),
          colors.notificationBackgroundError,
          'failure notification',
        );
      } else {
        _expectFillWithin(
          find.byType(TerminalHydrationStrip),
          colors.layer01,
          '$name strip',
        );
      }
    }
    await _unmount(tester);
  });
}
