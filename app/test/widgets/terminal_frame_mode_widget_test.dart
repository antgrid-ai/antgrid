// Widget-layer coverage for the live frame-replace terminal protocol.
// The service half (terminal_service.dart) owns the protocol state machine
// and its own opt-in suite (test/services/terminal_frame_mode_test.dart);
// this file owns what TerminalViewWrapper does with that state:
//
//   - TerminalAttachStage.ended's chrome (an exhaustive switch, so this
//     is the only place that stage's rendering is pinned) and the frame
//     protocol's own display:status message winning over the generic label.
//   - an applied frame clears a live selection mirror rather than
//     leaving it pointed at glyphs the frame just replaced.
//   - (g): the load a live frame stream (up to 20/s) adds to the widget
//     tree, measured directly rather than argued.
//   - the scrollback that frame mode moved out of the engine: the dead
//     scrollbar it removes, and the two ways (a clamped scroll, a pinned
//     control) the reader over the live pane is reached and dismissed.
//   - (d): mouse tracking and DEC 1004 focus reporting read the engine's
//     OWN mode state, which a frame's preamble sets exactly the way legacy
//     output does — proven at the controller the wrapper drives, since
//     neither is called from the wrapper itself.
//

import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:antgrid/design/theme_presets.dart';
import 'package:antgrid/design/widgets/ab_toast.dart';
import 'package:antgrid/models/ab_message.dart';
import 'package:antgrid/models/terminal_history_model.dart';
import 'package:antgrid/models/terminal_models.dart';
import 'package:antgrid/models/session_target.dart';
import 'package:antgrid/models/workspace_view.dart';
import 'package:antgrid/project/project_session.dart';
import 'package:antgrid/project/project_session_registry.dart';
import 'package:antgrid/providers/agent_transport.dart'
    show selectedTargetProvider;
import 'package:antgrid/providers/client_id.dart';
import 'package:antgrid/providers/providers.dart';
import 'package:antgrid/providers/visible_surface.dart';
import 'package:antgrid/services/app_settings_service.dart';
import 'package:antgrid/services/terminal_service.dart';
import 'package:antgrid/services/upload_service.dart';
import 'package:antgrid/storage/cached_sessions_store.dart';
import 'package:antgrid/util/terminal_links.dart';
import '../helpers/fake_agent_transport.dart';
import '../helpers/clipboard.dart';
import '../helpers/fake_drop_session.dart';
import 'package:antgrid/widgets/carbon_empty_state.dart';
import 'package:antgrid/widgets/clipboard_image.dart';
import 'package:antgrid/widgets/terminal_drop_target.dart';
import 'package:antgrid/widgets/terminal_history_view.dart';
import 'package:antgrid/widgets/terminal_history_scrollbar.dart';
import 'package:antgrid/widgets/terminal_modifier_keys.dart';
import 'package:antgrid/widgets/terminal_quick_actions_bar.dart';
import 'package:antgrid/widgets/terminal_upload_button.dart';
import 'package:antgrid/widgets/terminal_view_wrapper.dart';
import 'package:antgrid_relay_client/antgrid_relay_client.dart'
    show UploadStreamResult;
import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ghostty_vte_flutter/ghostty_vte_flutter.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:super_drag_and_drop/super_drag_and_drop.dart';

import '../helpers/prefs_test_mock.dart';
import '../helpers/toast_host.dart';

bool _hasNative() {
  try {
    GhosttyVt.newTerminal(cols: 8, rows: 2).close();
    return true;
  } catch (_) {
    return false;
  }
}

/// True when the native VT is missing, having marked the current test
/// skipped — same convention as terminal_frame_mode_test.dart and
/// terminal_frame_prototype_test.dart.
bool _skipWithoutNative() {
  if (_hasNative()) return false;
  markTestSkipped('native VT unavailable');
  return true;
}

late SharedPreferencesWithCache _settingsPrefs;
const _myClientId = 'this-install';

/// Oversized files exercise upload validation without a remote upload round trip.
const _pipelineRefusal = '"shot.png" is larger than the 20 MB upload limit';

/// The hover offer the drop target paints once it has accepted a drag.
const _dropOffer = 'Drop to attach';

/// What the touch key row says in place of keys that would reach the covered
/// pane.
const _keysWithdrawn = 'Keys are off while the scrollback is open';

/// Every key in the touch strip that writes to the PTY, and the bytes it
/// writes — mirroring `TerminalQuickActionsBar`'s own table.
const _touchKeys = <String, String>{
  'Tab': '\t',
  'Esc': '\x1b',
  'Up': '\x1b[A',
  'Down': '\x1b[B',
  'Right': '\x1b[C',
  'Left': '\x1b[D',
};

/// A quick-bar key by its accessible name. The arrows are glyphs with no text,
/// so the label is the only handle they offer.
Finder _touchKey(String label) => find.byWidgetPredicate(
  (w) => w is CarbonInteraction && w.label == label,
);

/// Mirrors terminal_hydration_overlay_test.dart's `_makeService` — a real
/// (local) ProjectSession + TerminalService over a FakeAgentTransport. Only
/// used where a genuine TerminalService is needed at all; most cases here
/// only exercise the widget's own reaction to hydration/tab state.
Future<({TerminalService service, FakeAgentTransport transport})> _makeService(
  void Function(Future<void> Function()) registerTearDown, {
  ProjectSessionMode mode = ProjectSessionMode.local,
  bool inputReady = false,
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
  if (inputReady) {
    service.setDisplayInterest('input-fixture', 't1');
    transport.emit('agent:status', {
      'projectId': 'p',
      'terminals': [
        {'terminalId': 't1', 'name': 't1', 'running': true},
      ],
    });
    for (var i = 0; i < 8; i++) {
      await Future<void>.value();
    }
    final request = transport.sent.lastWhere(
      (m) => m['type'] == 'terminal:subscribe',
    );
    transport.emit('terminal:subscribed', {
      'terminalId': 't1',
      'runId': 'run',
      'attachmentId': 'attachment',
      'requestId': request['requestId'],
      'version': 2,
    });
    for (var i = 0; i < 8; i++) {
      await Future<void>.value();
    }
    transport.emit('terminal:frame', {
      'terminalId': 't1',
      'runId': 'run',
      'attachmentId': 'attachment',
      'version': 2,
      'sequence': 1,
      'revision': 1,
      'cols': 80,
      'rows': 24,
      'ansi': '',
      'syncTimedOut': false,
      'history': {
        'epoch': 1,
        'firstRowId': 0,
        'nextRowId': 0,
        'status': 'recording',
      },
    });
    for (var i = 0; i < 8; i++) {
      await Future<void>.value();
    }
  }

  registerTearDown(() async {
    await session.close();
  });
  return (service: service, transport: transport);
}

class _RecordingHistoryModel extends TerminalHistoryModel {
  final seeks = <int>[];

  @override
  void seek(int beforeRowId, {bool newer = false}) {
    seeks.add(beforeRowId);
    super.seek(beforeRowId, newer: newer);
  }
}

/// A frame-mode tab, built directly (not through TerminalService) so its
/// TerminalDisplayMode.frame is explicit rather than reached by driving the
/// subscribe handshake — the state machine that gets there is the service
/// half's own suite; this file only needs the tab already committed to it.
TerminalTab _tab({
  required String id,
  String? type = 'service',
  TerminalDisplayMode mode = TerminalDisplayMode.frame,
  TerminalSessionState sessionState = TerminalSessionState.running,
  List<int>? pty,
  TerminalHistoryModel? history,
}) {
  final tab = TerminalTab(
    terminalId: id,
    name: id,
    sessionState: sessionState,
    type: type,
    cols: 80,
    rows: 24,
    mode: mode,
    history: history,
  );
  // [pty] stands in for the running program: everything the engine's transport
  // accepts is a byte the guest on the other end would have read.
  tab.ghostty.attachExternalTransport(
    writeBytes: (b) {
      pty?.addAll(b);
      return true;
    },
  );
  // Never enters TerminalService's own tab map, so nothing else disposes it.
  addTearDown(() async => tab.ghostty.dispose());
  return tab;
}

TerminalState _stateWith({
  Map<String, TerminalHydration> hydration = const {},
}) => TerminalState(hydration: hydration);

/// Tells [tab]'s history model the run has archived rows, the only way the
/// wrapper learns an archive exists — the boundary is restated on every
/// `terminal:frame` and every `terminal:history:page`.
void _archive(TerminalTab tab, {int nextRowId = 400}) =>
    tab.history.applyBoundary(
      TerminalHistoryBoundary(
        epoch: 1,
        firstRowId: 0,
        nextRowId: nextRowId,
        status: 'recording',
      ),
    );

/// The LIVE pane's terminal view. Ordered first in the wrapper's Stack, so
/// this keeps naming it once the reader — which renders through a second
/// engine of its own — is mounted over it.
GhosttyTerminalView _liveView(WidgetTester tester) =>
    tester.widget<GhosttyTerminalView>(find.byType(GhosttyTerminalView).first);

/// The external scrollbar stays outside native terminal mouse handling.
final Finder _historyScrollbar = find.byWidgetPredicate(
  (w) => w is TerminalHistoryScrollbar,
);

Finder _carbonButtonNamed(String name) => find.byWidgetPredicate(
  (w) => w is CarbonButton && (w.semanticLabel ?? w.label) == name,
);

final Finder _backToLiveButton = _carbonButtonNamed('Jump to live');

final Finder _sendToAgent = _carbonButtonNamed('Send to agent');

/// Opens the reader the way a touch user does: only the scrollbar's thumb takes
/// touches, so the gesture starts on it and drags to the control's centre. A
/// thumb already there takes a tap instead.
Future<void> _scrubScrollbar(WidgetTester tester) async {
  final thumb = find.byKey(TerminalHistoryScrollbar.thumbKey);
  final from = tester.getCenter(thumb);
  final to = tester.getCenter(_historyScrollbar);
  if ((to.dy - from.dy).abs() < 1) {
    await tester.tap(thumb);
    return;
  }
  final gesture = await tester.startGesture(from);
  await gesture.moveTo(Offset(from.dx, (from.dy + to.dy) / 2));
  await gesture.moveTo(Offset(from.dx, to.dy));
  await gesture.up();
}

/// Runs out everything a press or a mount books before the wire is read: the
/// grid-freeze settle, the post-frame that carries the settled size back, and
/// `TerminalService.sendResize`'s own debounce, each of which needs a pump of
/// its own to be observed.
Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 5; i++) {
    await tester.pump(const Duration(milliseconds: 120));
  }
}

/// Everything this pane has typed into the PTY through the service — the
/// route the touch keys and the attach pipeline write on, which owes nothing
/// to focus and so is invisible to the reader's key guards.
Iterable<Map<String, dynamic>> _inputs(
  ({TerminalService service, FakeAgentTransport transport}) h,
) => h.transport.sent.where((m) => m['type'] == 'terminal:input');

/// Ctrl+V — the paste chord on every platform `flutter_test` defaults to.
Future<void> _pressPasteChord(WidgetTester tester) async {
  await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
  await tester.sendKeyEvent(LogicalKeyboardKey.keyV);
  await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
  await tester.pump();
}

/// [_settle], then pumps on until the wire stops growing.
///
/// The mount books a resize of its own through two timers and a post-frame,
/// and a fixed pump budget only usually outlasts them: one that does not
/// leaves that resize to land AFTER the gesture under test, which is then
/// blamed for it.
Future<void> _settleWire(
  WidgetTester tester,
  ({TerminalService service, FakeAgentTransport transport}) h,
) async {
  await _settle(tester);
  for (var i = 0; i < 20; i++) {
    final before = h.transport.sent.length;
    await tester.pump(const Duration(milliseconds: 120));
    if (h.transport.sent.length == before) return;
  }
}

/// Every `terminal:resize` this pane has put on the wire.
Iterable<Map<String, dynamic>> _resizes(
  ({TerminalService service, FakeAgentTransport transport}) h,
) => h.transport.sent.where((m) => m['type'] == 'terminal:resize');

/// The wrapper in a fixed box — the shape every scrollback case mounts.
/// [width] is only ever widened, for the cases that press a control far along
/// the quick-actions strip.
Widget _pane(TerminalTab tab, TerminalService service, {double width = 300}) =>
    SizedBox(
      width: width,
      height: 400,
      child: TerminalViewWrapper(tab: tab, terminalService: service),
    );

/// Wraps [child] with the providers TerminalViewWrapper reads, mirroring
/// terminal_hydration_overlay_test.dart's `_wrap`.
Widget _wrap(
  Widget child, {
  required Stream<TerminalState> terminalState,
  ProjectSession? session,
  TerminalTab? agentTab,
  Key? key,
}) => ProviderScope(
  key: key,
  overrides: [
    if (session != null)
      projectSessionProvider(session.projectId).overrideWith((ref) => session),
    clientIdProvider.overrideWith((ref) => Future.value(_myClientId)),
    agentTerminalProvider.overrideWith((ref) => agentTab),
    appSettingsServiceProvider.overrideWith(
      () => AppSettingsService(
        _settingsPrefs,
        AppSettings.fromPrefs(_settingsPrefs),
      ),
    ),
    terminalStateProvider.overrideWith((ref) => terminalState),
  ],
  child: MaterialApp(
    builder: abToastHostBuilder,
    theme: ThemeData.dark().copyWith(
      extensions: <ThemeExtension<dynamic>>[kDefaultPalette],
    ),
    home: Scaffold(body: child),
  ),
);

/// Enters selection the way the agent panel's session menu does — the only
/// Select text the terminal offers.
void selectText(WidgetTester tester) {
  final container = ProviderScope.containerOf(
    tester.element(find.byType(TerminalViewWrapper)),
  );
  container.read(terminalClipboardActionsProvider)!.selectText();
}

void main() {
  // A click is how a desktop user focuses the terminal: it must not leave the
  // output frozen behind selection chrome.
  testWidgets('a mouse click selects nothing and stays live', (tester) async {
    if (_skipWithoutNative()) return;
    final h = await _makeService(addTearDown);
    final tab = _tab(id: 'click-live');
    TerminalFrameMessage frame(String text, int sequence) =>
        TerminalFrameMessage(
          id: '$sequence',
          timestamp: 0,
          terminalId: tab.terminalId,
          runId: 'run',
          attachmentId: 'attachment',
          sequence: sequence,
          version: 2,
          revision: sequence,
          cols: 80,
          rows: 24,
          ansi: '\x1b[2J\x1b[H$text',
          syncTimedOut: false,
          history: const TerminalHistoryBoundary(
            epoch: 1,
            firstRowId: 0,
            nextRowId: 0,
            status: 'recording',
          ),
        );
    tab.latestFrame.value = frame('before click', 1);
    await tester.pumpWidget(
      _wrap(
        TerminalViewWrapper(tab: tab, terminalService: h.service),
        terminalState: Stream.value(_stateWith()),
      ),
    );
    await tester.pumpAndSettle();

    final gesture = await tester.startGesture(
      tester.getCenter(find.byType(GhosttyTerminalView)),
      kind: PointerDeviceKind.mouse,
    );
    await tester.pump();
    await gesture.up();
    await tester.pumpAndSettle();

    expect(_carbonButtonNamed('Copy'), findsNothing);
    expect(_carbonButtonNamed('Return to live'), findsNothing);
    // Output written after the click reaches the screen: nothing froze it.
    tab.latestFrame.value = frame('after click', 2);
    await tester.pump();
    expect(
      tester
          .widget<GhosttyTerminalView>(find.byType(GhosttyTerminalView))
          .controller
          .plainText,
      contains('after click'),
    );
  });

  for (final kind in [PointerDeviceKind.mouse, PointerDeviceKind.touch]) {
    testWidgets(
      '${kind.name} selection retains its cells while complete frames arrive',
      (tester) async {
        if (_skipWithoutNative()) return;
        final h = await _makeService(addTearDown);
        final tab = _tab(id: 'stable-selection');
        TerminalFrameMessage frame(
          String text,
          int sequence, {
          int cols = 80,
          String run = 'run',
        }) => TerminalFrameMessage(
          id: '$sequence',
          timestamp: 0,
          terminalId: tab.terminalId,
          runId: run,
          attachmentId: 'attachment',
          sequence: sequence,
          version: 2,
          revision: sequence,
          cols: cols,
          rows: 24,
          ansi: '\x1b[2J\x1b[H$text',
          syncTimedOut: false,
          history: const TerminalHistoryBoundary(
            epoch: 1,
            firstRowId: 0,
            nextRowId: 0,
            status: 'recording',
          ),
        );
        tab.latestFrame.value = frame('hello original', 1);
        final copied = captureClipboard(tester);
        await tester.pumpWidget(
          _wrap(
            TerminalViewWrapper(
              tab: tab,
              terminalService: h.service,
              isAgentSurface: true,
            ),
            terminalState: Stream.value(_stateWith()),
          ),
        );
        await tester.pumpAndSettle();
        if (kind == PointerDeviceKind.touch) {
          selectText(tester);
          await tester.pump();
        }
        final finder = find.byType(GhosttyTerminalView);
        final originalElement = tester.element(finder);
        final view = tester.widget<GhosttyTerminalView>(finder);
        final box = tester.renderObject<RenderBox>(finder);
        final cellWidth = (box.size.width - 16) / 80;
        final cellHeight = (box.size.height - 16) / 24;
        Offset point(double col) =>
            box.localToGlobal(Offset(8 + cellWidth * col, 8 + cellHeight / 2));
        if (kind == PointerDeviceKind.touch) {
          await tester.tapAt(point(2));
          await tester.pump(const Duration(milliseconds: 50));
          await tester.tapAt(point(2));
          await tester.pump(kDoubleTapTimeout * 2);
        }
        final start = kind == PointerDeviceKind.touch
            ? tester.getCenter(
                find.byKey(
                  const ValueKey<String>(
                    'ghostty-terminal-selection-end-handle',
                  ),
                ),
              )
            : point(0.2);
        final pointer = await tester.startGesture(start, kind: kind);
        tab.latestFrame.value = frame('other replacement', 2, cols: 100);
        tab.replaceEpoch.value++;
        await tester.pump();
        await pointer.moveTo(point(2.8));
        await pointer.moveTo(point(4.8));
        await pointer.up();
        await tester.pump();
        expect(tester.element(finder), same(originalElement));
        expect(view.controller.cols, 80);
        expect(view.controller.plainText, contains('hello original'));
        expect(view.selectionController!.hasSelection, isTrue);
        if (kind == PointerDeviceKind.touch) {
          expect(
            find.byKey(
              const ValueKey<String>('ghostty-terminal-selection-start-handle'),
            ),
            findsOneWidget,
          );
          expect(
            find.byKey(
              const ValueKey<String>('ghostty-terminal-selection-end-handle'),
            ),
            findsOneWidget,
          );
          await tester.tap(_carbonButtonNamed('Copy'));
        } else {
          await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
          await tester.sendKeyEvent(LogicalKeyboardKey.keyC);
          await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
        }
        await tester.pumpAndSettle();
        expect(copied, [
          kind == PointerDeviceKind.mouse ? 'hello' : 'o original\n',
        ]);
        expect(view.controller.plainText, contains('other replacement'));
        expect(view.controller.cols, 100);
        selectText(tester);
        await tester.pump();
        tab.latestFrame.value = frame('new run', 1, run: 'replacement-run');
        tab.replaceEpoch.value++;
        await tester.pump();
        final replaced = tester.widget<GhosttyTerminalView>(finder);
        expect(
          replaced.touchDragBehavior,
          GhosttyTerminalTouchDragBehavior.scroll,
        );
        expect(replaced.controller.plainText, contains('new run'));
        expect(_carbonButtonNamed('Return to live'), findsNothing);
        selectText(tester);
        await tester.pump();
        final replacementEngine = GhosttyTerminalController();
        addTearDown(replacementEngine.dispose);
        await tester.pumpWidget(
          _wrap(
            TerminalViewWrapper(
              tab: tab.copyWith(ghostty: replacementEngine),
              terminalService: h.service,
              isAgentSurface: true,
            ),
            terminalState: Stream.value(_stateWith()),
          ),
        );
        await tester.pump();
        final remounted = tester.widget<GhosttyTerminalView>(finder);
        expect(remounted.controller, isNot(same(replaced.controller)));
        expect(
          remounted.touchDragBehavior,
          GhosttyTerminalTouchDragBehavior.scroll,
        );
        expect(_carbonButtonNamed('Return to live'), findsNothing);
      },
    );
  }
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    useInMemoryPrefs();
    _settingsPrefs = await openAppSettingsPrefs();
  });

  testWidgets('missing terminal keeps readable content with no Retry', (
    tester,
  ) async {
    final h = await _makeService(addTearDown);
    final tab = _tab(id: 't1');
    await tester.pumpWidget(
      _wrap(
        SizedBox(
          width: 300,
          height: 400,
          child: TerminalViewWrapper(tab: tab, terminalService: h.service),
        ),
        terminalState: Stream.value(
          _stateWith(
            hydration: {
              't1': const TerminalHydration(
                stage: TerminalAttachStage.unavailable,
              ),
            },
          ),
        ),
      ),
    );
    await tester.pump();
    expect(find.text('Terminal no longer available'), findsOneWidget);
    expect(find.text('Retry'), findsNothing);
    expect(
      find.ancestor(
        of: find.byType(GhosttyTerminalView),
        matching: find.byWidgetPredicate((w) => w is Opacity),
      ),
      findsNothing,
    );
  });

  group('TerminalAttachStage.ended chrome', () {
    testWidgets(
      'renders the protocol\'s own message, undimmed, with no Retry',
      (tester) async {
        final h = await _makeService(addTearDown);
        final tab = _tab(id: 't1');

        await tester.pumpWidget(
          _wrap(
            SizedBox(
              width: 300,
              height: 400,
              child: TerminalViewWrapper(tab: tab, terminalService: h.service),
            ),
            terminalState: Stream.value(
              _stateWith(
                hydration: {
                  't1': const TerminalHydration(
                    stage: TerminalAttachStage.ended,
                    message: 'the run completed',
                  ),
                },
              ),
            ),
          ),
        );
        await tester.pump();

        expect(find.text('the run completed'), findsOneWidget);
        expect(find.text('Retry'), findsNothing);
        expect(
          find.ancestor(
            of: find.byType(GhosttyTerminalView),
            matching: find.byWidgetPredicate((w) => w is Opacity),
          ),
          findsNothing,
          reason:
              'ended must never dim the screen — it is a real final '
              'state, not a wait or a failure',
        );
      },
    );

    testWidgets('falls back to a generic label when the protocol sent none', (
      tester,
    ) async {
      final h = await _makeService(addTearDown);
      final tab = _tab(id: 't1');

      await tester.pumpWidget(
        _wrap(
          SizedBox(
            width: 300,
            height: 400,
            child: TerminalViewWrapper(tab: tab, terminalService: h.service),
          ),
          terminalState: Stream.value(
            _stateWith(
              hydration: {
                't1': const TerminalHydration(stage: TerminalAttachStage.ended),
              },
            ),
          ),
        ),
      );
      await tester.pump();

      expect(find.text('this session has ended'), findsOneWidget);
    });
  });

  group('the failed chrome prefers the protocol\'s own message', () {
    testWidgets('a display:status message replaces the generic label', (
      tester,
    ) async {
      final h = await _makeService(addTearDown);
      final tab = _tab(id: 't1');

      await tester.pumpWidget(
        _wrap(
          SizedBox(
            width: 300,
            height: 400,
            child: TerminalViewWrapper(tab: tab, terminalService: h.service),
          ),
          terminalState: Stream.value(
            _stateWith(
              hydration: {
                't1': const TerminalHydration(
                  stage: TerminalAttachStage.failed,
                  message: 'could not render',
                ),
              },
            ),
          ),
        ),
      );
      await tester.pump();

      expect(find.text('could not render'), findsOneWidget);
      // The pre-existing generic copy, still reachable, must not show
      // alongside the protocol's own reason.
      expect(find.text("couldn't load this terminal"), findsNothing);
    });
  });

  // Ctrl+C over a selection copies it and drops it — the highlight going away
  // is the only sign the copy happened — and nothing reaches the PTY. The
  // touch key bar's sticky Ctrl is the same chord on a phone.
  group('Ctrl+C over a selection', () {
    const selected = GhosttyTerminalSelectionContent(
      selection: GhosttyTerminalSelection(
        base: GhosttyTerminalCellPosition(row: 0, col: 0),
        extent: GhosttyTerminalCellPosition(row: 0, col: 4),
      ),
      text: 'hello',
    );

    Future<GhosttyTerminalView> pumpSelected(
      WidgetTester tester,
      TerminalTab tab,
    ) async {
      final h = await _makeService(addTearDown);
      await tester.pumpWidget(
        _wrap(
          SizedBox(
            width: 300,
            height: 400,
            child: TerminalViewWrapper(tab: tab, terminalService: h.service),
          ),
          terminalState: Stream.value(_stateWith()),
          agentTab: tab,
        ),
      );
      await tester.pump();
      await tester.tap(find.byType(GhosttyTerminalView));
      // Past the double-tap window, so the focusing tap leaves no timer.
      await tester.pump(kDoubleTapTimeout * 2);
      final view = tester.widget<GhosttyTerminalView>(
        find.byType(GhosttyTerminalView),
      );
      view.onSelectionContentChanged!(selected);
      await tester.pump();
      expect(_sendToAgent, findsOneWidget);
      return view;
    }

    testWidgets('failed clipboard write keeps selection available for retry', (
      tester,
    ) async {
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async {
          if (call.method == 'Clipboard.setData') {
            throw PlatformException(code: 'denied');
          }
          return null;
        },
      );
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          null,
        ),
      );
      final view = await pumpSelected(tester, _tab(id: 'copy-failure'));
      await view.onCopySelection!('hello');
      await tester.pump();
      expect(_sendToAgent, findsOneWidget);
    });

    testWidgets(
      'old clipboard completion does not clear a newer selected range',
      (tester) async {
        final write = Completer<Object?>();
        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          (call) {
            return call.method == 'Clipboard.setData'
                ? write.future
                : Future<Object?>.value();
          },
        );
        addTearDown(
          () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
            SystemChannels.platform,
            null,
          ),
        );
        final view = await pumpSelected(tester, _tab(id: 'copy-generation'));
        final copied = view.onCopySelection!('hello');
        view.onSelectionContentChanged!(
          const GhosttyTerminalSelectionContent(
            selection: GhosttyTerminalSelection(
              base: GhosttyTerminalCellPosition(row: 1, col: 0),
              extent: GhosttyTerminalCellPosition(row: 1, col: 4),
            ),
            text: 'newer',
          ),
        );
        write.complete(null);
        await copied;
        await tester.pump();
        expect(_sendToAgent, findsOneWidget);
      },
    );

    testWidgets('desktop: copies the selection, clears it, sends no ^C', (
      tester,
    ) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      try {
        final copied = captureClipboard(tester);
        final pty = <int>[];
        final tab = _tab(id: 't1', type: 'service', pty: pty);
        await pumpSelected(tester, tab);
        pty.clear();

        await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.keyC);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
        await tester.pump();

        expect(copied, ['hello']);
        expect(_sendToAgent, findsNothing);
        expect(pty, isNot(contains(0x03)));
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    });

    // Cmd+C and the context menu's Copy are handled inside the view and reach
    // the wrapper only through this callback.
    testWidgets('the engine copy paths clear the selection too', (
      tester,
    ) async {
      final copied = captureClipboard(tester);
      final tab = _tab(id: 't1', type: 'service');
      final view = await pumpSelected(tester, tab);

      await view.onCopySelection!('hello');
      await tester.pump();

      expect(copied, ['hello']);
      expect(_sendToAgent, findsNothing);
    });

    testWidgets('touch: sticky Ctrl then c copies instead of interrupting', (
      tester,
    ) async {
      debugHasPhysicalKeyboardOverride = false;
      addTearDown(() => debugHasPhysicalKeyboardOverride = null);
      final copied = captureClipboard(tester);
      final pty = <int>[];
      final tab = _tab(id: 't1', type: 'service', pty: pty);
      await pumpSelected(tester, tab);

      final bar = tester.widget<TerminalQuickActionsBar>(
        find.byType(TerminalQuickActionsBar),
      );
      bar.onToggleModifier(TerminalModifierKey.ctrl);
      await tester.pump();
      bar.onSendInput('c');
      await tester.pump();

      expect(copied, ['hello']);
      expect(_sendToAgent, findsNothing);
      // The latch is spent on the copy, so the next key types plainly.
      expect(bar.modifiers.value.ctrl, isFalse);
    });
  });

  group('an applied frame clears a live selection mirror', () {
    testWidgets(
      'the Send to agent button disappears once TerminalTab.replaceEpoch bumps',
      (tester) async {
        final h = await _makeService(addTearDown);
        final tab = _tab(id: 't1', type: 'agent');

        await tester.pumpWidget(
          _wrap(
            SizedBox(
              width: 300,
              height: 400,
              child: TerminalViewWrapper(tab: tab, terminalService: h.service),
            ),
            terminalState: Stream.value(_stateWith()),
            agentTab: tab,
          ),
        );
        await tester.pump();
        expect(_sendToAgent, findsNothing);

        // Simulates the engine reporting a live selection — the same
        // callback GhosttyTerminalView invokes for a real drag-select, fired
        // directly so this needs no native VT.
        final view = tester.widget<GhosttyTerminalView>(
          find.byType(GhosttyTerminalView),
        );
        view.onSelectionContentChanged!(
          const GhosttyTerminalSelectionContent(
            selection: GhosttyTerminalSelection(
              base: GhosttyTerminalCellPosition(row: 0, col: 0),
              extent: GhosttyTerminalCellPosition(row: 0, col: 4),
            ),
            text: 'hello',
          ),
        );
        await tester.pump();
        expect(
          _sendToAgent,
          findsOneWidget,
          reason:
              'a live selection must show the button before any frame '
              'invalidates it — otherwise the frame-replace assertion below '
              'proves nothing',
        );

        // The signal TerminalService._handleTerminalFrame sends on every
        // applied frame — the screen under the selection's row/col
        // anchors was just replaced wholesale.
        tab.replaceEpoch.value++;
        await tester.pump();

        expect(_sendToAgent, findsNothing);
      },
    );

    testWidgets(
      'the engine re-reporting the SAME anchors cannot repopulate the mirror '
      'after a frame replaced the glyphs under them',
      (tester) async {
        final h = await _makeService(addTearDown);
        final tab = _tab(id: 't1', type: 'agent');

        await tester.pumpWidget(
          _wrap(
            SizedBox(
              width: 300,
              height: 400,
              child: TerminalViewWrapper(tab: tab, terminalService: h.service),
            ),
            terminalState: Stream.value(_stateWith()),
            agentTab: tab,
          ),
        );
        await tester.pump();

        final view = tester.widget<GhosttyTerminalView>(
          find.byType(GhosttyTerminalView),
        );
        const anchors = GhosttyTerminalSelection(
          base: GhosttyTerminalCellPosition(row: 0, col: 0),
          extent: GhosttyTerminalCellPosition(row: 0, col: 4),
        );
        view.onSelectionContentChanged!(
          const GhosttyTerminalSelectionContent(
            selection: anchors,
            text: 'hello',
          ),
        );
        await tester.pump();
        expect(_sendToAgent, findsOneWidget);

        tab.replaceEpoch.value++;
        await tester.pump();
        expect(_sendToAgent, findsNothing);

        // GhosttyTerminalView re-resolves its selection's text and fires this
        // callback on EVERY controller notify while it holds a selection, and
        // nothing in the view clears anchors a frame invalidated. A resize, a
        // setSessionRunning, or a focus assertion is enough -- and the text it
        // re-reports is whatever the frame put at those cells.
        view.onSelectionContentChanged!(
          const GhosttyTerminalSelectionContent(
            selection: anchors,
            text: 'rm -rf / --no-preserve-root',
          ),
        );
        await tester.pump();

        expect(
          _sendToAgent,
          findsNothing,
          reason:
              'Ctrl+C and the Send to agent button both read the mirror, and '
              'handing the user glyphs they never selected is the harm this '
              'mirror exists to prevent',
        );
      },
    );

    testWidgets('a genuinely new selection after a frame re-arms the mirror', (
      tester,
    ) async {
      final h = await _makeService(addTearDown);
      final tab = _tab(id: 't1', type: 'agent');

      await tester.pumpWidget(
        _wrap(
          SizedBox(
            width: 300,
            height: 400,
            child: TerminalViewWrapper(tab: tab, terminalService: h.service),
          ),
          terminalState: Stream.value(_stateWith()),
          agentTab: tab,
        ),
      );
      await tester.pump();

      final view = tester.widget<GhosttyTerminalView>(
        find.byType(GhosttyTerminalView),
      );
      view.onSelectionContentChanged!(
        const GhosttyTerminalSelectionContent(
          selection: GhosttyTerminalSelection(
            base: GhosttyTerminalCellPosition(row: 0, col: 0),
            extent: GhosttyTerminalCellPosition(row: 0, col: 4),
          ),
          text: 'hello',
        ),
      );
      await tester.pump();
      tab.replaceEpoch.value++;
      await tester.pump();
      expect(_sendToAgent, findsNothing);

      // Refusing the invalidated anchors must not deafen the wrapper: the
      // user's next drag produces different anchors and has to arm again.
      view.onSelectionContentChanged!(
        const GhosttyTerminalSelectionContent(
          selection: GhosttyTerminalSelection(
            base: GhosttyTerminalCellPosition(row: 2, col: 1),
            extent: GhosttyTerminalCellPosition(row: 2, col: 9),
          ),
          text: 'chosen by hand',
        ),
      );
      await tester.pump();

      expect(_sendToAgent, findsOneWidget);
    });

    testWidgets(
      'the wrapper hands the view a selection controller, so a frame can drop '
      'the engine selection and not just the mirror',
      (tester) async {
        final h = await _makeService(addTearDown);
        final tab = _tab(id: 't1', type: 'agent');

        await tester.pumpWidget(
          _wrap(
            SizedBox(
              width: 300,
              height: 400,
              child: TerminalViewWrapper(tab: tab, terminalService: h.service),
            ),
            terminalState: Stream.value(_stateWith()),
            agentTab: tab,
          ),
        );
        await tester.pump();

        final view = tester.widget<GhosttyTerminalView>(
          find.byType(GhosttyTerminalView),
        );
        expect(
          view.selectionController,
          isNotNull,
          reason:
              'the mirror covers Ctrl+C and the Send to agent button; the '
              'engine highlight and the view own copy paths resolve from the '
              'anchors themselves, and only this handle reaches those',
        );
      },
    );

    testWidgets(
      'the same anchors are accepted again once the view confirms it cleared',
      (tester) async {
        final h = await _makeService(addTearDown);
        final tab = _tab(id: 't1', type: 'agent');

        await tester.pumpWidget(
          _wrap(
            SizedBox(
              width: 300,
              height: 400,
              child: TerminalViewWrapper(tab: tab, terminalService: h.service),
            ),
            terminalState: Stream.value(_stateWith()),
            agentTab: tab,
          ),
        );
        await tester.pump();

        final view = tester.widget<GhosttyTerminalView>(
          find.byType(GhosttyTerminalView),
        );
        const anchors = GhosttyTerminalSelection(
          base: GhosttyTerminalCellPosition(row: 0, col: 0),
          extent: GhosttyTerminalCellPosition(row: 0, col: 4),
        );
        view.onSelectionContentChanged!(
          const GhosttyTerminalSelectionContent(
            selection: anchors,
            text: 'hello',
          ),
        );
        await tester.pump();
        expect(_sendToAgent, findsOneWidget);

        tab.replaceEpoch.value++;
        await tester.pump();
        expect(_sendToAgent, findsNothing);

        // What _selectionController.clear() reports back once it has dropped
        // the engine's selection. A view holding nothing can no longer
        // re-offer, so the refusal has done its job and must stand down.
        view.onSelectionContentChanged!(null);
        await tester.pump();

        // The user drags the same region again, deliberately, to copy what
        // the frame actually wrote there. Refusing that would hide the
        // selection they just made.
        view.onSelectionContentChanged!(
          const GhosttyTerminalSelectionContent(
            selection: anchors,
            text: 'what the frame wrote',
          ),
        );
        await tester.pump();

        expect(_sendToAgent, findsOneWidget);
      },
    );

    testWidgets('a bump with no live selection is a no-op', (tester) async {
      final h = await _makeService(addTearDown);
      final tab = _tab(id: 't1', type: 'agent');

      await tester.pumpWidget(
        _wrap(
          SizedBox(
            width: 300,
            height: 400,
            child: TerminalViewWrapper(tab: tab, terminalService: h.service),
          ),
          terminalState: Stream.value(_stateWith()),
          agentTab: tab,
        ),
      );
      await tester.pump();

      tab.replaceEpoch.value++;
      await tester.pump();

      expect(_sendToAgent, findsNothing);
    });
  });

  group('(g): a live frame stream does not force a widget rebuild', () {
    testWidgets(
      'a burst of replaceEpoch bumps with nothing selected never rebuilds '
      'or remounts the engine element',
      (tester) async {
        final h = await _makeService(addTearDown);
        final tab = _tab(id: 't1');

        await tester.pumpWidget(
          _wrap(
            SizedBox(
              width: 300,
              height: 400,
              child: TerminalViewWrapper(tab: tab, terminalService: h.service),
            ),
            terminalState: Stream.value(_stateWith()),
          ),
        );
        await tester.pump();
        final before = tester.element(find.byType(GhosttyTerminalView));

        // Stands in for ~2s of a 20fps frame stream (TERMINAL_FRAME_INTERVAL_MS)
        // with nothing selected — the steady-state case, and the one a
        // careless listener would turn into a LayoutBuilder re-run per frame
        // (see _TerminalGridFreeze's own doc comment on why that regresses
        // the exact failure it was built to fix).
        for (var i = 0; i < 40; i++) {
          tab.replaceEpoch.value++;
        }
        await tester.pump();

        final after = tester.element(find.byType(GhosttyTerminalView));
        expect(
          identical(before, after),
          isTrue,
          reason:
              'TerminalService never calls _setState for an applied '
              'frame, and the widget\'s own replaceEpoch listener is a '
              'no-op with no live selection — nothing here should have '
              'walked this subtree at all',
        );
      },
    );
  });

  // (d): TerminalViewWrapper calls neither sendMouse nor setFocused itself —
  // GhosttyTerminalView's own gesture layer and TerminalService's focus
  // coordinator do, both against widget.tab.ghostty directly — so this
  // exercises the controller the wrapper drives rather than the wrapper's
  // own build method. What it proves is the mechanism the wrapper's
  // correctness actually rests on: a frame is one appendOutputBytes call
  // through the SAME VT parser legacy output uses, and mouse/focus
  // mode state is read fresh off that parser on every call — so a frame
  // that turns a mode on or off is exactly as effective as the guest
  // sending it directly ever was.
  group('(d): mouse tracking and DEC 1004 focus reporting read the frame\'s '
      'own mode state', () {
    for (final boundary in ['suspend', 'refusal', 'rehydrate']) {
      testWidgets('pending mouse motion is discarded on $boundary', (
        tester,
      ) async {
        if (_skipWithoutNative()) return;
        final h = await _makeService(addTearDown, inputReady: true);
        h.service.activate();
        await tester.pump();
        final controller = h.service.currentState.tabs['t1']!.ghostty;
        final sent = <int>[];
        controller.attachExternalTransport(
          writeBytes: (bytes) {
            sent.addAll(bytes);
            return true;
          },
        );
        controller.appendOutputBytes('\x1b[?1003h\x1b[?1006h'.codeUnits);
        const size = VtMouseEncoderSize(
          screenWidth: 800,
          screenHeight: 600,
          cellWidth: 10,
          cellHeight: 20,
        );
        void move(double x) => controller.sendMouse(
          action: GhosttyMouseAction.GHOSTTY_MOUSE_ACTION_MOTION,
          position: VtMousePosition(x: x, y: 10),
          size: size,
        );
        move(10);
        expect(sent, isNotEmpty);
        sent.clear();
        move(30);
        expect(sent, isEmpty);
        switch (boundary) {
          case 'suspend':
            h.service.suspendDisplay();
          case 'refusal':
            h.transport.setEstablished(false);
            expect(h.service.sendInput('t1', 'x'), isFalse);
          case 'rehydrate':
            h.transport.redriveHydrators();
        }
        await tester.pump(const Duration(milliseconds: 50));
        expect(sent, isEmpty);
        await tester.runAsync(h.service.dispose);
      });
    }

    testWidgets('direct terminal input flushes pending motion first', (
      tester,
    ) async {
      if (_skipWithoutNative()) return;
      final h = await _makeService(addTearDown, inputReady: true);
      final controller = h.service.currentState.tabs['t1']!.ghostty;
      controller.appendOutputBytes('\x1b[?1003h\x1b[?1006h'.codeUnits);
      const size = VtMouseEncoderSize(
        screenWidth: 800,
        screenHeight: 600,
        cellWidth: 10,
        cellHeight: 20,
      );
      void move(double x) => controller.sendMouse(
        action: GhosttyMouseAction.GHOSTTY_MOUSE_ACTION_MOTION,
        position: VtMousePosition(x: x, y: 10),
        size: size,
      );
      List<Map<String, dynamic>> inputs() => h.transport.sent
          .where((message) => message['type'] == 'terminal:input')
          .toList();
      h.transport.clearSent();
      move(10);
      expect(inputs(), hasLength(1));
      h.transport.clearSent();
      move(30);
      expect(inputs(), isEmpty);

      expect(h.service.sendInput('t1', 'x'), isTrue);
      expect(inputs(), hasLength(2));
      expect(inputs().first['data'], startsWith('\x1b[<'));
      expect(inputs().last['data'], 'x');
      await tester.pump(const Duration(milliseconds: 50));
      expect(inputs(), hasLength(2));
      await tester.runAsync(h.service.dispose);
    });

    test('sendMouse reports nothing before a frame enables tracking, and a '
        'report after', () {
      if (_skipWithoutNative()) return;
      final controller = GhosttyTerminalController();
      addTearDown(controller.dispose);
      final sent = <int>[];
      controller.attachExternalTransport(
        writeBytes: (b) {
          sent.addAll(b);
          return true;
        },
      );

      // Establishes the engine with no mouse mode set yet — plain guest
      // output, exactly as a frame's own serialized rows would if the
      // guest had never asked for mouse tracking.
      controller.appendOutputBytes('hello'.codeUnits);

      const size = VtMouseEncoderSize(
        screenWidth: 800,
        screenHeight: 600,
        cellWidth: 10,
        cellHeight: 20,
      );
      controller.sendMouse(
        action: GhosttyMouseAction.GHOSTTY_MOUSE_ACTION_PRESS,
        button: GhosttyMouseButton.GHOSTTY_MOUSE_BUTTON_LEFT,
        position: const VtMousePosition(x: 10, y: 10),
        size: size,
      );
      expect(sent, isEmpty);

      // The exact shape TerminalModeTracker.supplementalPrelude() appends
      // after every frame body (bridge/src/terminal-modes.ts): one
      // `\x1b[?<mode>h` per latched mode, concatenated with no separator.
      controller.appendOutputBytes('\x1b[?1000h\x1b[?1006h'.codeUnits);

      controller.sendMouse(
        action: GhosttyMouseAction.GHOSTTY_MOUSE_ACTION_PRESS,
        button: GhosttyMouseButton.GHOSTTY_MOUSE_BUTTON_LEFT,
        position: const VtMousePosition(x: 10, y: 10),
        size: size,
      );
      expect(sent, isNotEmpty);
    });

    test('DEC 1004 focus reporting re-asserts against a mode a frame just '
        'turned on', () {
      if (_skipWithoutNative()) return;
      final controller = GhosttyTerminalController();
      addTearDown(controller.dispose);
      final sent = <int>[];
      controller.attachExternalTransport(
        writeBytes: (b) {
          sent.addAll(b);
          return true;
        },
      );

      // Host focus intent latched BEFORE the guest has asked for reports —
      // exactly TerminalService._createTab's own ordering (setFocused is
      // called once at tab creation, before any output has arrived).
      controller.setFocused(true);
      expect(sent, isEmpty);

      // A frame whose own preamble enables 1004 (the guest asked for focus
      // reports at startup, same as legacy) re-asserts the latched intent
      // on ingest — TerminalController._ingestBytes calls
      // _flushFocusReport() after every appendOutputBytes, frame or not.
      controller.appendOutputBytes('\x1b[?1004h'.codeUnits);
      expect(String.fromCharCodes(sent), '\x1b[I');
    });
  });

  group('the scrollback the live engine no longer holds', () {
    testWidgets('a live frame pane has no native scrollback scrollbar', (
      tester,
    ) async {
      final h = await _makeService(addTearDown);
      final frameTab = _tab(id: 'frame');

      await tester.pumpWidget(
        _wrap(
          _pane(frameTab, h.service),
          terminalState: Stream.value(_stateWith()),
        ),
      );
      await tester.pump();
      expect(
        _liveView(tester).showVerticalScrollbar,
        isFalse,
        reason:
            'the engine holds exactly one screen in frame mode, so the '
            'track can never move and the wheel can never scroll it',
      );
    });

    testWidgets('a scroll clamped at the top opens the reader', (tester) async {
      final h = await _makeService(addTearDown);
      final tab = _tab(id: 't1');
      _archive(tab);

      await tester.pumpWidget(
        _wrap(_pane(tab, h.service), terminalState: Stream.value(_stateWith())),
      );
      await tester.pump();
      expect(find.byType(TerminalHistoryView), findsNothing);

      _liveView(tester).onScrollPastTop!();
      await tester.pump();

      expect(find.byType(TerminalHistoryView), findsOneWidget);
    });

    // The reader opens on the live screen's rows with a target older than
    // them, so its own automatic re-seek toward that target used to fire on
    // every model change, failures included, and a seek clears the failure:
    // the banner lasted one frame. Retry is the user's to press.
    for (final refused in [false, true]) {
      testWidgets(
        'a ${refused ? 'refused run' : 'failed first page'} keeps its banner '
        'up in the open reader',
        (tester) async {
          final h = await _makeService(addTearDown);
          final tab = _tab(id: 't1');
          _archive(tab);

          await tester.pumpWidget(
            _wrap(
              _pane(tab, h.service),
              terminalState: Stream.value(_stateWith()),
            ),
          );
          await tester.pump();
          _liveView(tester).onScrollPastTop!();
          await tester.pump();
          await tester.pump();
          expect(find.byType(TerminalHistoryView), findsOneWidget);

          const message = 'The agent did not answer.';
          if (refused) {
            tab.history.noteHistoryUnavailable(message);
          } else {
            tab.history.noteRequestFailed(message);
          }
          for (var i = 0; i < 4; i++) {
            await tester.pump();
          }

          expect(tab.history.failure, message);
          expect(
            find.descendant(
              of: find.byType(CarbonNotification),
              matching: find.textContaining(message, findRichText: true),
            ),
            findsOneWidget,
          );
          if (refused) {
            expect(
              find.textContaining(
                'Scrollback is unavailable for this run',
                findRichText: true,
              ),
              findsOneWidget,
            );
          }
        },
      );
    }

    testWidgets('nothing archived means nothing to open', (tester) async {
      final h = await _makeService(addTearDown);
      final tab = _tab(id: 't1');
      // `firstRowId == nextRowId` is the boundary's own way of saying the run
      // is recording but has not yet lost a row off the top.
      tab.history.applyBoundary(
        const TerminalHistoryBoundary(
          epoch: 1,
          firstRowId: 12,
          nextRowId: 12,
          status: 'recording',
        ),
      );

      await tester.pumpWidget(
        _wrap(_pane(tab, h.service), terminalState: Stream.value(_stateWith())),
      );
      await tester.pump();

      _liveView(tester).onScrollPastTop!();
      await tester.pump();

      expect(find.byType(TerminalHistoryView), findsNothing);
      expect(_historyScrollbar, findsNothing);
    });

    testWidgets('a user still pushing at the top opens exactly one reader', (
      tester,
    ) async {
      final h = await _makeService(addTearDown);
      final tab = _tab(id: 't1');
      _archive(tab);

      await tester.pumpWidget(
        _wrap(_pane(tab, h.service), terminalState: Stream.value(_stateWith())),
      );
      await tester.pump();

      // The callback fires once per clamped scroll step, and a wheel held at
      // the top produces a run of them.
      final open = _liveView(tester).onScrollPastTop!;
      for (var i = 0; i < 6; i++) {
        open();
      }
      await tester.pump();

      expect(find.byType(TerminalHistoryView), findsOneWidget);
    });

    testWidgets('the affordance appears with the run\'s first archived row', (
      tester,
    ) async {
      final h = await _makeService(addTearDown);
      final tab = _tab(id: 't1');

      await tester.pumpWidget(
        _wrap(_pane(tab, h.service), terminalState: Stream.value(_stateWith())),
      );
      await tester.pump();
      expect(
        _historyScrollbar,
        findsNothing,
        reason:
            'a control that opens an empty reader is worse than no '
            'control at all',
      );

      // The boundary a later frame carries — the wrapper learns this from the
      // model, which never routes through TerminalService._setState.
      _archive(tab);
      await tester.pump();

      expect(_historyScrollbar, findsOneWidget);
    });

    testWidgets('the scrollbar opens history and remains available', (
      tester,
    ) async {
      final h = await _makeService(addTearDown);
      final tab = _tab(id: 't1');
      _archive(tab);

      await tester.pumpWidget(
        _wrap(_pane(tab, h.service), terminalState: Stream.value(_stateWith())),
      );
      await tester.pump();

      await _scrubScrollbar(tester);
      await tester.pump();

      expect(find.byType(TerminalHistoryView), findsOneWidget);
      expect(_historyScrollbar, findsOneWidget);
    });

    testWidgets('the scrollbar survives the reader opening mid-drag', (
      tester,
    ) async {
      final h = await _makeService(addTearDown);
      final tab = _tab(id: 't1');
      _archive(tab);

      await tester.pumpWidget(
        _wrap(_pane(tab, h.service), terminalState: Stream.value(_stateWith())),
      );
      await tester.pump();
      final before = tester.element(_historyScrollbar);

      final from = tester.getCenter(find.byKey(TerminalHistoryScrollbar.thumbKey));
      final to = tester.getCenter(_historyScrollbar);
      final gesture = await tester.startGesture(from);
      await gesture.moveTo(Offset(from.dx, (from.dy + to.dy) / 2));
      await tester.pump();
      expect(find.byType(TerminalHistoryView), findsOneWidget);
      expect(
        identical(tester.element(_historyScrollbar), before),
        isTrue,
        reason:
            'the drag that opens the reader must keep reaching the same '
            'gesture recognizer for the rest of the drag',
      );
      await gesture.up();
      await tester.pump();
    });

    testWidgets('the reader cluster offers Copy only while it has a selection', (
      tester,
    ) async {
      final h = await _makeService(addTearDown);
      final tab = _tab(id: 't1');
      _archive(tab);

      await tester.pumpWidget(
        _wrap(_pane(tab, h.service), terminalState: Stream.value(_stateWith())),
      );
      await tester.pump();
      await _scrubScrollbar(tester);
      await tester.pump();

      expect(_backToLiveButton, findsOneWidget);
      expect(_carbonButtonNamed('Copy'), findsNothing);

      final reader = tester.widget<TerminalHistoryView>(
        find.byType(TerminalHistoryView),
      );
      reader.onSelectionChanged!(true);
      await tester.pump();
      expect(_carbonButtonNamed('Copy'), findsOneWidget);
      // Copy leads in reading order: left of Jump to live on one row, or
      // above it once a narrow pane wraps the cluster.
      final copyAt = tester.getCenter(_carbonButtonNamed('Copy'));
      final jumpAt = tester.getCenter(_backToLiveButton);
      expect(copyAt.dx < jumpAt.dx || copyAt.dy < jumpAt.dy, isTrue);
      await tester.tap(_carbonButtonNamed('Copy'));
      await tester.pump();
      expect(find.byType(TerminalHistoryView), findsOneWidget);

      reader.onSelectionChanged!(false);
      await tester.pump();
      expect(_carbonButtonNamed('Copy'), findsNothing);
    });

    testWidgets('closing returns the live pane without remounting it', (
      tester,
    ) async {
      final h = await _makeService(addTearDown);
      final tab = _tab(id: 't1');
      _archive(tab);

      await tester.pumpWidget(
        _wrap(_pane(tab, h.service), terminalState: Stream.value(_stateWith())),
      );
      await tester.pump();
      final before = tester.element(find.byType(GhosttyTerminalView).first);

      await _scrubScrollbar(tester);
      await tester.pump();
      expect(find.byType(TerminalHistoryView), findsOneWidget);

      await tester.tap(_backToLiveButton);
      await tester.pump();

      expect(find.byType(TerminalHistoryView), findsNothing);
      expect(_historyScrollbar, findsOneWidget);
      expect(
        identical(
          tester.element(find.byType(GhosttyTerminalView).first),
          before,
        ),
        isTrue,
        reason:
            'the reader is mounted OVER the live pane, so the engine, its '
            'focus and its grid bookkeeping survive the round trip',
      );
    });

    testWidgets('a respawn closes the reader rather than leaving it stale', (
      tester,
    ) async {
      final h = await _makeService(addTearDown);
      final tab = _tab(id: 't1');
      _archive(tab);

      await tester.pumpWidget(
        _wrap(_pane(tab, h.service), terminalState: Stream.value(_stateWith())),
      );
      await tester.pump();
      await _scrubScrollbar(tester);
      await tester.pump();
      expect(find.byType(TerminalHistoryView), findsOneWidget);

      // What TerminalService._resetFrameTracking does when the PTY respawns
      // or the connection is re-established: a fresh run archives into a
      // boundary this model has never seen, so everything loaded names rows
      // the agent will not serve again.
      tab.history.reset();
      await tester.pump();

      expect(
        find.byType(TerminalHistoryView),
        findsNothing,
        reason:
            'the reader\'s engine holds the last page it ingested and '
            'nothing refills it — left up, it would go on showing a run that '
            'is over',
      );
      expect(_historyScrollbar, findsNothing);
    });
  });

  group('history focus and input routing', () {
    testWidgets('Escape returns live even when its pane retained focus', (
      tester,
    ) async {
      if (_skipWithoutNative()) return;
      final pty = <int>[];
      final h = await _makeService(addTearDown);
      final tab = _tab(id: 't1', pty: pty);
      _archive(tab);

      await tester.pumpWidget(
        _wrap(_pane(tab, h.service), terminalState: Stream.value(_stateWith())),
      );
      await tester.pump();

      // The control: this key does reach the guest from a pane the user can
      // see, so the assertion below cannot pass merely because nothing in
      // this harness types at all.
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pump();
      expect(pty, isNotEmpty);

      await _scrubScrollbar(tester);
      await tester.pump();
      await tester.pump();

      // The window the backstop exists for: the reader is up, but the live
      // pane holds the keyboard. A rebuild that re-asserted autofocus, a
      // reader that could not take focus, or simply the frame before the
      // hand-off lands all look exactly like this.
      final live = _liveView(tester).focusNode!;
      live.requestFocus();
      await tester.pump();
      expect(live.hasFocus, isTrue);

      pty.clear();
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pump();

      expect(
        pty,
        isEmpty,
        reason:
            'the reader covers the pane edge to edge, so a forwarded '
            'key is typed into a program the user cannot see',
      );
      expect(
        find.byType(TerminalHistoryView),
        findsNothing,
        reason:
            'swallowing the key must not also swallow the only way out '
            'of the reader',
      );
    });

    testWidgets(
      'Escape dismisses the reader instead of interrupting the agent',
      (tester) async {
        if (_skipWithoutNative()) return;
        final pty = <int>[];
        final h = await _makeService(addTearDown);
        final tab = _tab(id: 't1', type: 'agent', pty: pty);
        _archive(tab);

        await tester.pumpWidget(
          _wrap(
            _pane(tab, h.service),
            terminalState: Stream.value(_stateWith()),
            agentTab: tab,
          ),
        );
        await tester.pump();
        await _scrubScrollbar(tester);
        await tester.pump();
        await tester.pump();

        pty.clear();
        await tester.sendKeyEvent(LogicalKeyboardKey.escape);
        await tester.pump();

        expect(
          pty,
          isEmpty,
          reason:
              'Escape in an agent pane is cancel-the-current-turn, and the '
              'pane that would show it interrupted is covered',
        );
        expect(find.byType(TerminalHistoryView), findsNothing);
      },
    );

    testWidgets(
      'raising the reader takes the keyboard off the live pane and closing '
      'gives it straight back',
      (tester) async {
        final h = await _makeService(addTearDown);
        final tab = _tab(id: 't1');
        _archive(tab);

        await tester.pumpWidget(
          _wrap(
            _pane(tab, h.service),
            terminalState: Stream.value(_stateWith()),
          ),
        );
        await tester.pump();
        final live = _liveView(tester).focusNode!;
        expect(live.hasFocus, isTrue);

        await _scrubScrollbar(tester);
        await tester.pump();
        await tester.pump();

        final readerScope = FocusScope.of(
          tester.element(find.byType(TerminalHistoryView)),
        );
        expect(
          identical(
            readerScope,
            FocusScope.of(
              tester.element(find.byType(GhosttyTerminalView).first),
            ),
          ),
          isFalse,
          reason:
              'without a scope of its own, "is the keyboard inside the '
              'reader" is not a question this pane can answer — and that '
              'question is what decides whether a key may be forwarded',
        );
        expect(
          readerScope.hasFocus,
          isTrue,
          reason: 'while the archive is on screen the keyboard belongs to it',
        );
        expect(live.hasFocus, isFalse);

        await tester.tap(_backToLiveButton);
        await tester.pump();
        await tester.pump();
        expect(
          live.hasFocus,
          isTrue,
          reason:
              'a user who dismissed the reader is back at the prompt and '
              'must not have to click before typing',
        );
      },
    );

    testWidgets(
      'modifiers retain history; Ctrl+Shift+C without selection reaches the guest',
      (tester) async {
        final pty = <int>[];
        final h = await _makeService(addTearDown);
        final tab = _tab(id: 't1', pty: pty);
        _archive(tab);
        await tester.pumpWidget(
          _wrap(
            _pane(tab, h.service),
            terminalState: Stream.value(_stateWith()),
          ),
        );
        await tester.pump();
        await _scrubScrollbar(tester);
        await tester.pump();
        await tester.pump();
        pty.clear();
        await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
        await tester.pump();
        expect(find.byType(TerminalHistoryView), findsOneWidget);
        await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
        await tester.sendKeyEvent(LogicalKeyboardKey.keyC);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
        await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
        await tester.pump();
        expect(find.byType(TerminalHistoryView), findsNothing);
        expect(utf8.decode(pty), '\x1b[99;6u');
      },
    );

    testWidgets(
      'touch IME commits once and the live keyboard remains usable after history',
      (tester) async {
        if (_skipWithoutNative()) return;
        debugHasPhysicalKeyboardOverride = false;
        addTearDown(() {
          debugHasPhysicalKeyboardOverride = null;
        });
        final pty = <int>[];
        final h = await _makeService(addTearDown, inputReady: true);
        final tab = _tab(id: 't1', pty: pty);
        _archive(tab);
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
            history: const TerminalHistoryBoundary(
              epoch: 1,
              firstRowId: 0,
              nextRowId: 400,
              status: 'recording',
            ),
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
        await tester.pumpWidget(
          _wrap(
            _pane(tab, h.service),
            terminalState: Stream.value(_stateWith()),
          ),
        );
        await tester.pump();
        final keyboard = _liveView(tester).softKeyboardController!;
        await _scrubScrollbar(tester);
        await tester.pump();
        await tester.pump();
        expect(find.byType(GhosttyTerminalView), findsNWidgets(2));
        final historyKeyboard = tester
            .widget<GhosttyTerminalView>(find.byType(GhosttyTerminalView).last)
            .softKeyboardController!;
        historyKeyboard.show();
        await tester.pump();
        expect(tester.testTextInput.hasAnyClients, isTrue);
        pty.clear();
        h.transport.sent.clear();
        final seed = tester.testTextInput.editingState!['text'] as String;
        tester.testTextInput.updateEditingValue(
          TextEditingValue(
            text: '${seed}hello',
            selection: TextSelection.collapsed(offset: seed.length + 5),
          ),
        );
        await tester.pump();
        await tester.pump();
        expect(find.byType(TerminalHistoryView), findsNothing);
        expect(_inputs(h).map((m) => m['data']), ['hello']);
        expect(pty, isEmpty);
        keyboard.show();
        await tester.pump();
        expect(tester.testTextInput.hasAnyClients, isTrue);
        final liveSeed = tester.testTextInput.editingState!['text'] as String;
        tester.testTextInput.updateEditingValue(
          TextEditingValue(
            text: '$liveSeed\n',
            selection: TextSelection.collapsed(offset: liveSeed.length + 1),
          ),
        );
        await tester.pump();
        expect(utf8.decode(pty), '\r');
        expect(_inputs(h).map((m) => m['data']), ['hello']);
      },
      variant: TargetPlatformVariant.only(TargetPlatform.android),
    );

    testWidgets('Enter returns live and reaches the terminal exactly once', (
      tester,
    ) async {
      if (_skipWithoutNative()) return;
      final pty = <int>[];
      final h = await _makeService(addTearDown);
      final tab = _tab(id: 't1', pty: pty);
      _archive(tab);
      await tester.pumpWidget(
        _wrap(_pane(tab, h.service), terminalState: Stream.value(_stateWith())),
      );
      await tester.pump();
      await _scrubScrollbar(tester);
      await tester.pump();
      await tester.pump();
      pty.clear();
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      await tester.pump();
      expect(find.byType(TerminalHistoryView), findsNothing);
      expect(utf8.decode(pty), '\r');
      expect(_liveView(tester).focusNode!.hasFocus, isTrue);
    });

    testWidgets(
      'a reader closed while another pane holds the keyboard does not take '
      'it back',
      (tester) async {
        final h = await _makeService(addTearDown);
        final tab = _tab(id: 't1');
        _archive(tab);
        final elsewhere = FocusNode(debugLabel: 'anotherPane');
        addTearDown(elsewhere.dispose);

        await tester.pumpWidget(
          _wrap(
            Column(
              children: [
                _pane(tab, h.service),
                Focus(
                  focusNode: elsewhere,
                  child: const SizedBox(width: 20, height: 20),
                ),
              ],
            ),
            terminalState: Stream.value(_stateWith()),
          ),
        );
        await tester.pump();
        await _scrubScrollbar(tester);
        await tester.pump();
        await tester.pump();

        elsewhere.requestFocus();
        await tester.pump();
        expect(elsewhere.hasFocus, isTrue);

        // A close the user did not ask for: the run respawned under them while
        // they were typing somewhere else entirely.
        tab.history.reset();
        await tester.pump();
        await tester.pump();

        expect(find.byType(TerminalHistoryView), findsNothing);
        expect(
          elsewhere.hasFocus,
          isTrue,
          reason:
              'handing the keyboard to the live pane on a close nobody '
              'asked for would eat the keystrokes of whatever the user is '
              'actually typing in',
        );
        expect(_liveView(tester).focusNode!.hasFocus, isFalse);
      },
    );
  });

  group('input actions return to live', () {
    testWidgets('each touch action returns live and sends exactly once', (
      tester,
    ) async {
      debugHasPhysicalKeyboardOverride = false;
      addTearDown(() => debugHasPhysicalKeyboardOverride = null);
      final h = await _makeService(addTearDown, inputReady: true);
      final tab = _tab(id: 't1');
      _archive(tab);
      await tester.pumpWidget(
        _wrap(
          _pane(tab, h.service, width: 1000),
          terminalState: Stream.value(_stateWith()),
        ),
      );
      await tester.pump();
      for (final entry in _touchKeys.entries) {
        await _scrubScrollbar(tester);
        await tester.pump();
        expect(find.byType(TerminalHistoryView), findsOneWidget);
        expect(find.byType(TerminalQuickActionsBar), findsOneWidget);
        expect(find.text(_keysWithdrawn), findsNothing);
        h.transport.sent.clear();
        await tester.ensureVisible(_touchKey(entry.key));
        await tester.pump();
        await tester.tap(_touchKey(entry.key));
        await tester.pump();
        expect(find.byType(TerminalHistoryView), findsNothing);
        expect(_inputs(h).map((m) => m['data']), [entry.value]);
      }
    });

    testWidgets('a drag over history remains accepted and offered', (
      tester,
    ) async {
      final h = await _makeService(addTearDown);
      final tab = _tab(id: 't1');
      _archive(tab);

      await tester.pumpWidget(
        _wrap(_pane(tab, h.service), terminalState: Stream.value(_stateWith())),
      );
      await tester.pump();

      final session = FakeDropSession();
      DropRegion region() => tester.widget<DropRegion>(find.byType(DropRegion));
      Future<DropOperation> dragOver() async => await region().onDropOver(
        DropOverEvent(
          session: session,
          position: DropPosition(local: Offset.zero, global: Offset.zero),
        ),
      );
      // What the platform does once a region has answered with an operation,
      // so the painted offer is observable at all.
      Future<void> enter() async {
        region().onDropEnter?.call(DropEvent(session: session));
        await tester.pump();
      }

      // The control: over the live pane the drag is both accepted and offered,
      // so the assertions below cannot pass because this harness never drove
      // the region at all.
      expect(await dragOver(), DropOperation.copy);
      await enter();
      expect(find.text(_dropOffer), findsOneWidget);

      await _scrubScrollbar(tester);
      await tester.pump();

      expect(find.text(_dropOffer), findsOneWidget);
      expect(await dragOver(), DropOperation.copy);
    });

    testWidgets(
      'a delayed image paste returns live and reaches upload validation',
      (tester) async {
        final h = await _makeService(
          addTearDown,
          mode: ProjectSessionMode.relay,
        );
        final tab = _tab(id: 't1');
        _archive(tab);
        // Held open across the gesture: the paste chord reads the clipboard
        // asynchronously, and `_historyOpen` is only checked when the key
        // arrives.
        final clipboard = Completer<ClipboardImage?>();

        await tester.pumpWidget(
          _wrap(
            SizedBox(
              width: 300,
              height: 400,
              child: TerminalViewWrapper(
                tab: tab,
                terminalService: h.service,
                readImage: () => clipboard.future,
                readFiles: () async => [],
              ),
            ),
            terminalState: Stream.value(_stateWith()),
          ),
        );
        await tester.pump();
        _liveView(tester).focusNode!.requestFocus();
        await tester.pump();

        await _pressPasteChord(tester);

        await _scrubScrollbar(tester);
        await tester.pump();

        clipboard.complete(
          ClipboardImage(
            fileName: 'shot.png',
            mimeType: 'image/png',
            // Over the cap for the same reason the drop case is: the pipeline
            // answers a file this size from memory without a remote upload.
            bytes: Uint8List(UploadService.kMaxUploadBytes + 1),
          ),
        );
        await tester.pump();
        await tester.pump();

        expect(find.byType(TerminalHistoryView), findsNothing);
        expect(find.text(_pipelineRefusal), findsOneWidget);
      },
    );

    testWidgets(
      'a file dropped on history returns live and reaches upload validation',
      (tester) async {
        final h = await _makeService(addTearDown);
        final tab = _tab(id: 't1');
        _archive(tab);

        await tester.pumpWidget(
          _wrap(
            _pane(tab, h.service),
            terminalState: Stream.value(_stateWith()),
          ),
        );
        await tester.pump();

        // Over the upload cap on purpose: the shared pipeline answers a drop
        // that size from memory, so the control below can reach it without an
        // upload this harness has no agent to finish.
        final oversized = Uint8List(UploadService.kMaxUploadBytes + 1);
        Future<void> drop() => tester
            .widget<TerminalDropTarget>(find.byType(TerminalDropTarget))
            .attach(bytes: oversized, fileName: 'shot.png');

        // The control: dropped on the live pane the file reaches the shared
        // attach pipeline, which refuses it in its own words — so the seam this
        // case drives is the real one, and the assertion below cannot pass
        // because nothing was ever wired to it.
        await drop();
        await tester.pump();
        expect(find.text(_pipelineRefusal), findsOneWidget);
        clearAbToasts(tester.element(find.byType(Scaffold)));
        await tester.pump();

        await _scrubScrollbar(tester);
        await tester.pump();
        await drop();
        await tester.pump();

        expect(find.byType(TerminalHistoryView), findsNothing);
        expect(find.text(_pipelineRefusal), findsOneWidget);
      },
    );

    testWidgets(
      'a delayed desktop file picker returns live and validates the file',
      (tester) async {
        debugHasPhysicalKeyboardOverride = true;
        addTearDown(() => debugHasPhysicalKeyboardOverride = null);
        final h = await _makeService(
          addTearDown,
          mode: ProjectSessionMode.relay,
        );
        final tab = _tab(id: 't1');
        _archive(tab);

        await tester.pumpWidget(
          _wrap(
            _pane(tab, h.service),
            terminalState: Stream.value(_stateWith()),
          ),
        );
        await tester.pump();

        // Held across the gesture the way the platform picker holds it: the
        // picker remains open while history opens, and its continuation
        // runs into whatever the pane has become.
        final onPicked = tester
            .widget<TerminalAttachOverlayButton>(
              find.byType(TerminalAttachOverlayButton),
            )
            .onPicked;
        final picked = PickedUpload(
          name: 'shot.png',
          bytes: Uint8List(UploadService.kMaxUploadBytes + 1),
        );

        // The control: from the live pane that same continuation reaches the
        // shared pipeline, so the assertions below cannot pass because nothing
        // was ever wired to it.
        await onPicked(picked);
        await tester.pump();
        expect(find.text(_pipelineRefusal), findsOneWidget);
        clearAbToasts(tester.element(find.byType(Scaffold)));
        await tester.pump();

        await _scrubScrollbar(tester);
        await tester.pump();
        await onPicked(picked);
        await tester.pump();

        expect(find.byType(TerminalHistoryView), findsNothing);
        expect(find.text(_pipelineRefusal), findsOneWidget);
      },
    );

    testWidgets(
      'a delayed touch file picker returns live and validates the file',
      (tester) async {
        // The strip is built only where there is no physical keyboard, and the
        // desktop attach button only where there is one — so neither case can
        // stand in for the other, and the picker each owns needs its own.
        debugHasPhysicalKeyboardOverride = false;
        addTearDown(() => debugHasPhysicalKeyboardOverride = null);
        final h = await _makeService(
          addTearDown,
          mode: ProjectSessionMode.relay,
        );
        final tab = _tab(id: 't1');
        _archive(tab);

        await tester.pumpWidget(
          _wrap(
            _pane(tab, h.service),
            terminalState: Stream.value(_stateWith()),
          ),
        );
        await tester.pump();

        // Held across the gesture the way the platform picker holds it: the
        // picker remains open while history opens, and its continuation
        // runs into whatever the pane has become.
        final onPicked = tester
            .widget<TerminalQuickActionsBar>(
              find.byType(TerminalQuickActionsBar),
            )
            .onPicked;
        final picked = PickedUpload(
          name: 'shot.png',
          bytes: Uint8List(UploadService.kMaxUploadBytes + 1),
        );

        // The control: from the live pane that same continuation reaches the
        // shared pipeline, so the assertions below cannot pass because nothing
        // was ever wired to it.
        await onPicked(picked);
        await tester.pump();
        expect(find.text(_pipelineRefusal), findsOneWidget);
        clearAbToasts(tester.element(find.byType(Scaffold)));
        await tester.pump();

        await _scrubScrollbar(tester);
        await tester.pump();
        await onPicked(picked);
        await tester.pump();

        expect(find.byType(TerminalHistoryView), findsNothing);
        expect(find.text(_pipelineRefusal), findsOneWidget);
      },
    );

    testWidgets(
      'an upload finishing during history returns live and types its path once',
      (tester) async {
        // A physical keyboard and a LOCAL session, so neither the touch strip
        // nor the desktop attach button is built and the overlay column holds
        // only the progress strip and the scrollback control this drives.
        debugHasPhysicalKeyboardOverride = true;
        addTearDown(() => debugHasPhysicalKeyboardOverride = null);
        final h = await _makeService(addTearDown, inputReady: true);
        final tab = _tab(id: 't1');
        _archive(tab);

        await tester.pumpWidget(
          _wrap(
            _pane(tab, h.service),
            terminalState: Stream.value(_stateWith()),
            session: h.service.session,
          ),
        );
        await tester.pump();

        // The REAL UploadService, driven through the transport's upload API and
        // under the cap, so the path genuinely comes back — the multi-second
        // wait every attach gesture's reader check is made before.
        Future<void> upload({required bool openReaderMidUpload}) async {
          unawaited(
            tester
                .widget<TerminalDropTarget>(find.byType(TerminalDropTarget))
                .attach(
                  bytes: Uint8List.fromList(const [1, 2, 3]),
                  fileName: 'shot.png',
                ),
          );
          await tester.pump();
          // Readiness awaits stream cancellation, which completes outside the
          // widget binding's fake async zone.
          await tester.runAsync(() => Future<void>.delayed(Duration.zero));
          expect(h.transport.uploadCalls, isNotEmpty);
          final exchange = h.transport.uploadCalls.last;
          if (openReaderMidUpload) {
            await _scrubScrollbar(tester);
            await tester.pump();
          }
          exchange.progress(3, 3);
          await tester.pump();
          exchange.complete(
            const UploadStreamResult(
              ok: true,
              uploadId: 'u1',
              path: '/staged/shot.png',
            ),
          );
          await tester.pump();
          await tester.pump();
        }

        // The control: finished over the live pane, the path IS typed — so the
        // assertion below cannot pass because this harness never carried an
        // upload to completion.
        await upload(openReaderMidUpload: false);
        expect(_inputs(h).map((m) => m['data']), ['"/staged/shot.png" ']);
        h.transport.sent.clear();

        await upload(openReaderMidUpload: true);
        expect(find.byType(TerminalHistoryView), findsNothing);
        expect(_inputs(h).map((m) => m['data']), ['"/staged/shot.png" ']);
        await tester.pump(const Duration(milliseconds: 1300));
        expect(_inputs(h).map((m) => m['data']), ['"/staged/shot.png" ']);
      },
    );

    testWidgets('a delayed text paste returns live and delivers exactly once', (
      tester,
    ) async {
      final h = await _makeService(addTearDown);
      final pty = <int>[];
      final tab = _tab(id: 't1', pty: pty);
      _archive(tab);

      // The platform's clipboard reply, held until the archive is up: the
      // chord checks the pane once, when the key arrives.
      final clipboard = Completer<Map<String, Object?>>();
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        (call) async =>
            call.method == 'Clipboard.getData' ? await clipboard.future : null,
      );
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          null,
        ),
      );

      await tester.pumpWidget(
        _wrap(_pane(tab, h.service), terminalState: Stream.value(_stateWith())),
      );
      await tester.pump();
      _liveView(tester).focusNode!.requestFocus();
      await tester.pump();
      await _pressPasteChord(tester);

      await _scrubScrollbar(tester);
      await tester.pump();
      clipboard.complete(<String, Object?>{'text': 'echo hello'});
      await tester.pump();
      await tester.pump();
      expect(find.byType(TerminalHistoryView), findsNothing);
      expect(utf8.decode(pty), 'echo hello');
      await tester.pump(const Duration(milliseconds: 1300));
      expect(utf8.decode(pty), 'echo hello');
    });

    testWidgets('the attach control remains available while browsing', (
      tester,
    ) async {
      // Desktop's only attach route, and only on a relay session: a local
      // agent reads the user's own disk.
      debugHasPhysicalKeyboardOverride = true;
      addTearDown(() => debugHasPhysicalKeyboardOverride = null);
      final h = await _makeService(addTearDown, mode: ProjectSessionMode.relay);
      final tab = _tab(id: 't1');
      _archive(tab);

      await tester.pumpWidget(
        _wrap(_pane(tab, h.service), terminalState: Stream.value(_stateWith())),
      );
      await tester.pump();
      expect(find.byType(TerminalAttachOverlayButton), findsOneWidget);

      await _scrubScrollbar(tester);
      await tester.pump();

      expect(find.byType(TerminalAttachOverlayButton), findsOneWidget);

      await tester.tap(_backToLiveButton);
      await tester.pump();
      expect(find.byType(TerminalAttachOverlayButton), findsOneWidget);
    });
  });

  group('an archive epoch turnover empties the reader under the user', () {
    testWidgets('a new epoch closes the reader rather than blanking it', (
      tester,
    ) async {
      final h = await _makeService(addTearDown);
      final tab = _tab(id: 't1');
      _archive(tab);

      await tester.pumpWidget(
        _wrap(_pane(tab, h.service), terminalState: Stream.value(_stateWith())),
      );
      await tester.pump();
      await _scrubScrollbar(tester);
      await tester.pump();
      expect(find.byType(TerminalHistoryView), findsOneWidget);

      // The guest cleared its scrollback (CSI 3 J / RIS) and the next frame
      // carries the new epoch. `TerminalHistoryModel.applyBoundary` discards
      // every loaded row, but the fresh epoch is already archiving — so
      // `hasHistory` never goes false and nothing else can see the break.
      tab.history.applyBoundary(
        const TerminalHistoryBoundary(
          epoch: 2,
          firstRowId: 0,
          nextRowId: 40,
          status: 'recording',
        ),
      );
      await tester.pump();

      expect(
        find.byType(TerminalHistoryView),
        findsNothing,
        reason:
            'the reader loads a first page on mount and nowhere else, so '
            'one left standing over a discarded epoch says "Nothing has '
            'scrolled off yet" about a run whose boundary says otherwise',
      );
      expect(
        _historyScrollbar,
        findsOneWidget,
        reason:
            'the new epoch has archived rows of its own, so the way back '
            'in stays — and re-entering is what loads them',
      );
    });
  });

  group('the affordance is the archive route an agent pane has', () {
    testWidgets('opening history cancels pending live mouse motion', (
      tester,
    ) async {
      if (_skipWithoutNative()) return;
      final pty = <int>[];
      final h = await _makeService(addTearDown);
      final tab = _tab(id: 't1', pty: pty);
      _archive(tab);
      await tester.pumpWidget(
        _wrap(_pane(tab, h.service), terminalState: Stream.value(_stateWith())),
      );
      await tester.pump();
      final surface = tester
          .widget<GhosttyTerminalView>(find.byType(GhosttyTerminalView))
          .controller;
      surface.appendOutputBytes('\x1b[?1003h\x1b[?1006h'.codeUnits);
      const size = VtMouseEncoderSize(
        screenWidth: 800,
        screenHeight: 600,
        cellWidth: 10,
        cellHeight: 20,
      );
      void move(double x) => surface.sendMouse(
        action: GhosttyMouseAction.GHOSTTY_MOUSE_ACTION_MOTION,
        position: VtMousePosition(x: x, y: 10),
        size: size,
      );
      move(10);
      expect(pty, isNotEmpty);
      pty.clear();
      move(30);
      expect(pty, isEmpty);

      await _scrubScrollbar(tester);
      await tester.pump();
      expect(find.byType(TerminalHistoryView), findsOneWidget);
      await tester.pump(const Duration(milliseconds: 50));
      expect(pty, isEmpty);
    });

    testWidgets(
      'a mouse-reporting guest swallows the wheel, and the control still '
      'reaches the archive',
      (tester) async {
        if (_skipWithoutNative()) return;
        final pty = <int>[];
        final h = await _makeService(addTearDown);
        final tab = _tab(id: 't1', pty: pty);
        _archive(tab);

        await tester.pumpWidget(
          _wrap(
            _pane(tab, h.service),
            terminalState: Stream.value(_stateWith()),
          ),
        );
        await tester.pump();

        // What every agent TUI does on its first frame. From here the view's
        // own wheel handling forwards each notch to the guest as button 4/5
        // and returns before anything can clamp at the top.
        tester
            .widget<GhosttyTerminalView>(find.byType(GhosttyTerminalView))
            .controller
            .appendOutputBytes('\x1b[?1000h'.codeUnits);
        await tester.pump();

        final pointer = TestPointer(1, PointerDeviceKind.mouse);
        final at = tester.getCenter(find.byType(GhosttyTerminalView).first);
        await tester.sendEventToBinding(pointer.hover(at));
        pty.clear();
        for (var i = 0; i < 6; i++) {
          await tester.sendEventToBinding(pointer.scroll(const Offset(0, -60)));
        }
        await tester.pump();

        expect(
          pty,
          isNotEmpty,
          reason:
              'the notches reached the view and it gave them to the guest '
              '— without that this proves nothing about the clamp',
        );
        expect(
          find.byType(TerminalHistoryView),
          findsNothing,
          reason:
              'onScrollPastTop cannot fire while the guest owns the '
              'wheel, which is every pane this feature exists for',
        );

        await _scrubScrollbar(tester);
        await tester.pump();
        expect(find.byType(TerminalHistoryView), findsOneWidget);
      },
    );

    testWidgets('Shift wheel opens history without sending mouse reports', (
      tester,
    ) async {
      if (_skipWithoutNative()) return;
      final pty = <int>[];
      final h = await _makeService(addTearDown);
      final tab = _tab(id: 't1', pty: pty);
      _archive(tab);
      await tester.pumpWidget(
        _wrap(_pane(tab, h.service), terminalState: Stream.value(_stateWith())),
      );
      await tester.pump();
      tab.ghostty.appendOutputBytes('\x1b[?1000h'.codeUnits);
      await tester.pump();
      final pointer = TestPointer(1, PointerDeviceKind.mouse);
      await tester.sendEventToBinding(
        pointer.hover(tester.getCenter(find.byType(GhosttyTerminalView).first)),
      );
      await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await tester.pump();
      pty.clear();
      await tester.sendEventToBinding(pointer.scroll(const Offset(0, -60)));
      await tester.pump();
      await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      await tester.pump();
      expect(find.byType(TerminalHistoryView), findsOneWidget);
      expect(pty, isEmpty);
    });

    testWidgets('a live selection does not withdraw the control', (
      tester,
    ) async {
      final h = await _makeService(addTearDown);
      final tab = _tab(id: 't1', type: 'agent');
      _archive(tab);

      await tester.pumpWidget(
        _wrap(
          _pane(tab, h.service),
          terminalState: Stream.value(_stateWith()),
          agentTab: tab,
        ),
      );
      await tester.pump();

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
      expect(_sendToAgent, findsOneWidget);

      expect(
        _historyScrollbar,
        findsOneWidget,
        reason:
            'suppressing it here leaves a Claude Code pane with a live '
            'selection no route to the archive at all',
      );
      await _scrubScrollbar(tester);
      await tester.pump();
      expect(find.byType(TerminalHistoryView), findsOneWidget);
    });

    testWidgets('the send-to-agent offer is withdrawn under the reader', (
      tester,
    ) async {
      final h = await _makeService(addTearDown);
      final tab = _tab(id: 't1', type: 'agent');
      _archive(tab);

      await tester.pumpWidget(
        _wrap(
          _pane(tab, h.service),
          terminalState: Stream.value(_stateWith()),
          agentTab: tab,
        ),
      );
      await tester.pump();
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

      await _scrubScrollbar(tester);
      await tester.pump();
      expect(
        _sendToAgent,
        findsNothing,
        reason:
            'it positions itself into the same Stack, so under a '
            'full-bleed reader it is painted underneath and untappable',
      );

      await tester.tap(_backToLiveButton);
      await tester.pump();
      expect(
        _sendToAgent,
        findsOneWidget,
        reason: 'the engine kept the selection, so the offer is real again',
      );
    });
  });

  group('the reader is not the terminal', () {
    testWidgets('a press inside the archive books no width claim', (
      tester,
    ) async {
      final h = await _makeService(addTearDown);
      h.service.setClientId(_myClientId);
      final tab = _tab(id: 't1');
      _archive(tab);

      await tester.pumpWidget(
        _wrap(_pane(tab, h.service), terminalState: Stream.value(_stateWith())),
      );
      await tester.pump();
      await _settleWire(tester, h);
      h.transport.sent.clear();

      await tester.tapAt(tester.getCenter(find.byType(GhosttyTerminalView)));
      await _settleWire(tester, h);
      expect(_resizes(h), isEmpty);

      await _scrubScrollbar(tester);
      await _settleWire(tester, h);
      h.transport.sent.clear();

      await tester.tapAt(tester.getCenter(find.byType(TerminalHistoryView)));
      await _settle(tester);

      expect(
        _resizes(h),
        isEmpty,
        reason:
            'the claim Listener is translucent, so a scroll or a '
            'selection drag in the archive would otherwise take terminal '
            'width ownership from whichever device is driving',
      );
    });

    testWidgets(
      'opening and closing the reader on a touch pane resizes no PTY',
      (tester) async {
        // The pane that HAS a quick-actions row — the row the reader would
        // otherwise take out of the Column.
        debugHasPhysicalKeyboardOverride = false;
        addTearDown(() => debugHasPhysicalKeyboardOverride = null);

        final h = await _makeService(addTearDown);
        h.service.setClientId(_myClientId);
        final tab = _tab(id: 't1');
        _archive(tab);

        await tester.pumpWidget(
          _wrap(
            _pane(tab, h.service, width: 700),
            terminalState: Stream.value(_stateWith()),
          ),
        );
        await tester.pump();
        await _settleWire(tester, h);

        // The control: this pane is the driver and does put its measured grid
        // on the wire, so the assertions below cannot pass because nothing in
        // this harness ever sends a resize.
        expect(_resizes(h), isNotEmpty);
        h.transport.sent.clear();

        await _scrubScrollbar(tester);
        await _settleWire(tester, h);
        expect(
          _resizes(h),
          isEmpty,
          reason:
              'the quick-actions bar is a ROW of the pane Column: '
              'withdrawing it by unmounting grows the live terminal, and the '
              'driver answers a changed grid by re-laying-out the agent own '
              'screen — for the act of reading its scrollback',
        );

        await tester.tap(_backToLiveButton);
        await _settleWire(tester, h);
        expect(
          _resizes(h),
          isEmpty,
          reason: 'and the close puts the row back, which is the second one',
        );
      },
    );
  });

  group('a stopped terminal', () {
    testWidgets('retains the final grid and offers Start after consumption', (
      tester,
    ) async {
      final h = await _makeService(addTearDown);
      final tab = _tab(id: 't1', sessionState: TerminalSessionState.exited);
      tab.replaceEpoch.value = 1;
      await tester.pumpWidget(
        _wrap(_pane(tab, h.service), terminalState: Stream.value(_stateWith())),
      );
      await tester.pump();
      expect(find.byType(GhosttyTerminalView), findsOneWidget);
      expect(find.byType(CarbonEmptyState), findsNothing);
      expect(find.text('Start'), findsOneWidget);
    });
    testWidgets('offers Start in place of the grid, and asks for it', (
      tester,
    ) async {
      final h = await _makeService(addTearDown);
      final tab = _tab(id: 't1', sessionState: TerminalSessionState.exited);

      await tester.pumpWidget(
        _wrap(_pane(tab, h.service), terminalState: Stream.value(_stateWith())),
      );
      await tester.pump();

      expect(find.byType(CarbonEmptyState), findsOneWidget);
      expect(find.text('Terminal stopped'), findsOneWidget);
      expect(
        find.byType(GhosttyTerminalView),
        findsNothing,
        reason: 'there is no screen to paint and no grid to size',
      );

      await tester.tap(find.widgetWithText(CarbonButton, 'Start'));
      await tester.pump();

      expect(
        h.transport.sent.where((m) => m['type'] == 'terminal:start'),
        hasLength(1),
      );
    });
  });

  group('the open reader under scrollbar drags and pane resizes', () {
    testWidgets('a scrollbar drag hands the reader one target per frame', (
      tester,
    ) async {
      if (_skipWithoutNative()) return;
      final h = await _makeService(addTearDown);
      final history = _RecordingHistoryModel();
      final tab = _tab(id: 't1', history: history);
      _archive(tab, nextRowId: 100000);

      await tester.pumpWidget(
        _wrap(_pane(tab, h.service), terminalState: Stream.value(_stateWith())),
      );
      await tester.pump();
      await _scrubScrollbar(tester);
      await _settle(tester);
      history.seeks.clear();

      final gesture = await tester.startGesture(
        tester.getCenter(find.byKey(TerminalHistoryScrollbar.thumbKey)),
      );
      for (var i = 0; i < 4; i++) {
        await gesture.moveBy(const Offset(0, -30));
      }
      await tester.pump();

      expect(history.seeks, isNotEmpty);
      final position = tester
          .widget<TerminalHistoryScrollbar>(_historyScrollbar)
          .position;
      expect(history.seeks.toSet(), {math.min(position + 100, 100000)});

      await gesture.up();
      await tester.pump();
    });

    testWidgets('the reader reporting its position rebuilds only the '
        'scrollbar', (tester) async {
      if (_skipWithoutNative()) return;
      final h = await _makeService(addTearDown);
      final tab = _tab(id: 't1');
      _archive(tab);

      await tester.pumpWidget(
        _wrap(_pane(tab, h.service), terminalState: Stream.value(_stateWith())),
      );
      await tester.pump();
      await _scrubScrollbar(tester);
      await _settle(tester);

      TerminalHistoryView reader() =>
          tester.widget<TerminalHistoryView>(find.byType(TerminalHistoryView));
      final before = reader();
      final live = _liveView(tester);

      await tester.pump();
      expect(identical(reader(), before), isTrue);

      before.onPosition!(123);
      await tester.pump();

      expect(identical(reader(), before), isTrue);
      expect(identical(_liveView(tester), live), isTrue);
      expect(
        tester.widget<TerminalHistoryScrollbar>(_historyScrollbar).position,
        123,
      );
    });

    testWidgets('narrowing a driver pane re-wraps the open reader once, after '
        'the drag settles', (tester) async {
      if (_skipWithoutNative()) return;
      final h = await _makeService(addTearDown);
      h.service.setClientId(_myClientId);
      final tab = _tab(id: 't1');
      _archive(tab);
      final width = ValueNotifier<double>(300);
      addTearDown(width.dispose);

      await tester.pumpWidget(
        _wrap(
          ValueListenableBuilder<double>(
            valueListenable: width,
            builder: (context, w, child) => _pane(tab, h.service, width: w),
          ),
          terminalState: Stream.value(_stateWith()),
        ),
      );
      await tester.pump();
      await _scrubScrollbar(tester);
      await _settleWire(tester, h);
      h.transport.sent.clear();

      int readerCols() => tester
          .widget<GhosttyTerminalView>(
            find.descendant(
              of: find.byType(TerminalHistoryView),
              matching: find.byType(GhosttyTerminalView),
            ),
          )
          .controller
          .cols;
      final cols = readerCols();
      addTearDown(() => debugTerminalHistoryScratchEngines = 0);
      debugTerminalHistoryScratchEngines = 0;

      for (final w in [260.0, 220.0, 180.0]) {
        width.value = w;
        await tester.pump(const Duration(milliseconds: 16));
        expect(readerCols(), cols);
        expect(debugTerminalHistoryScratchEngines, 0);
        expect(_resizes(h), isEmpty);
      }

      await _settle(tester);
      expect(readerCols(), lessThan(cols));
      expect(debugTerminalHistoryScratchEngines, 1);
    });
  });

  group('detected terminal links', () {
    Map<String, dynamic> resolveRequest(FakeAgentTransport transport) =>
        transport.sent.lastWhere((m) => m['type'] == 'file:resolve-path');

    /// Answers the pending `file:resolve-path` on the real event loop, where
    /// the transport's listeners live, then lets the fake clock carry the
    /// result onward.
    Future<void> reply(
      WidgetTester tester,
      FakeAgentTransport transport,
      Map<String, dynamic> result,
    ) async {
      await tester.runAsync(() async {
        transport.emit('file:resolve-path-result', {
          'projectId': 'p',
          'requestId': resolveRequest(transport)['requestId'],
          'isDirectory': false,
          'externalImagePath': null,
          ...result,
        });
        await Future<void>.delayed(const Duration(milliseconds: 20));
      });
      for (var i = 0; i < 4; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
    }

    testWidgets('are styled quietly on the live pane and in the reader', (
      tester,
    ) async {
      final h = await _makeService(addTearDown);
      final tab = _tab(id: 't1');
      _archive(tab);

      await tester.pumpWidget(
        _wrap(_pane(tab, h.service), terminalState: Stream.value(_stateWith())),
      );
      await tester.pump();
      expect(_liveView(tester).isQuietHyperlink, same(isDetectedTerminalLink));

      _liveView(tester).onScrollPastTop!();
      await tester.pump();

      final reader = tester.widget<TerminalHistoryView>(
        find.byType(TerminalHistoryView),
      );
      expect(reader.isQuietHyperlink, same(isDetectedTerminalLink));
      // Without both engines mounted `.last` is the live pane again, and the
      // reader's own engine would go unchecked.
      expect(find.byType(GhosttyTerminalView), findsNWidgets(2));
      final readerEngine = tester.widget<GhosttyTerminalView>(
        find.byType(GhosttyTerminalView).last,
      );
      expect(readerEngine.isQuietHyperlink, same(isDetectedTerminalLink));
    });

    testWidgets('a path link resolves against the terminal it was printed in', (
      tester,
    ) async {
      final h = await _makeService(addTearDown);
      final tab = _tab(id: 't1');

      await tester.pumpWidget(
        _wrap(_pane(tab, h.service), terminalState: Stream.value(_stateWith())),
      );
      await tester.pump();

      unawaited(
        _liveView(tester).onOpenHyperlink!(
          'antgrid-path:?p=src%2Fa.ts&b=s&k=f&n=12',
        ),
      );
      await tester.pump();

      final request = resolveRequest(h.transport);
      expect(request['path'], 'src/a.ts');
      expect(request['terminalId'], 't1');
      expect(request['base'], 's');

      await reply(tester, h.transport, {'relPath': 'src/a.ts', 'exists': true});
      final files = h.service.session.fileService.currentState.files;
      expect(files.selectedFilePath, 'src/a.ts');
      expect(files.searchLine, 12);
    });

    testWidgets('a path link with no shell mounted hands its tab over', (
      tester,
    ) async {
      final h = await _makeService(addTearDown);
      final tab = _tab(id: 't1');

      await tester.pumpWidget(
        _wrap(_pane(tab, h.service), terminalState: Stream.value(_stateWith())),
      );
      await tester.pump();
      final container = ProviderScope.containerOf(
        tester.element(find.byType(TerminalViewWrapper)),
      );
      expect(container.read(revealWorkspaceViewControlProvider), isNull);
      const focused = LocalProject('p');
      container.read(selectedTargetProvider.notifier).set(focused);

      unawaited(
        _liveView(tester).onOpenHyperlink!(
          'antgrid-path:?p=src%2Fa.ts&b=s&k=f',
        ),
      );
      await tester.pump();
      await reply(tester, h.transport, {'relPath': 'src/a.ts', 'exists': true});

      final pending = container.read(pendingWorkspaceViewProvider);
      expect(pending?.value, WorkspaceView.files);
      expect(
        pending?.target,
        focused,
        reason: 'the shell drops a handover stamped for a different session',
      );
    });

    testWidgets('a path link answered after the focus moved is dropped', (
      tester,
    ) async {
      final h = await _makeService(addTearDown);
      final tab = _tab(id: 't1');

      await tester.pumpWidget(
        _wrap(_pane(tab, h.service), terminalState: Stream.value(_stateWith())),
      );
      await tester.pump();
      final container = ProviderScope.containerOf(
        tester.element(find.byType(TerminalViewWrapper)),
      );
      container
          .read(selectedTargetProvider.notifier)
          .set(const LocalProject('p'));

      unawaited(
        _liveView(tester).onOpenHyperlink!(
          'antgrid-path:?p=src%2Fa.ts&b=s&k=f',
        ),
      );
      await tester.pump();
      container
          .read(selectedTargetProvider.notifier)
          .set(const LocalProject('other'));
      await reply(tester, h.transport, {'relPath': 'src/a.ts', 'exists': true});

      expect(container.read(pendingWorkspaceViewProvider), isNull);
      expect(
        h.service.session.fileService.currentState.files.selectedFilePath,
        isNull,
      );
    });

    testWidgets('a path link reveals through the shell when one is mounted', (
      tester,
    ) async {
      final h = await _makeService(addTearDown);
      final tab = _tab(id: 't1');

      await tester.pumpWidget(
        _wrap(_pane(tab, h.service), terminalState: Stream.value(_stateWith())),
      );
      await tester.pump();
      final container = ProviderScope.containerOf(
        tester.element(find.byType(TerminalViewWrapper)),
      );
      final revealed = <WorkspaceView>[];
      container
          .read(revealWorkspaceViewControlProvider.notifier)
          .set(revealed.add);

      unawaited(
        _liveView(tester).onOpenHyperlink!(
          'antgrid-path:?p=src%2Fa.ts&b=s&k=f',
        ),
      );
      await tester.pump();
      await reply(tester, h.transport, {'relPath': 'src/a.ts', 'exists': true});

      expect(revealed, [WorkspaceView.files]);
      expect(container.read(pendingWorkspaceViewProvider), isNull);
    });

    testWidgets('a detected local URL opens in the preview tab', (
      tester,
    ) async {
      final h = await _makeService(addTearDown);
      final tab = _tab(id: 't1');

      await tester.pumpWidget(
        _wrap(_pane(tab, h.service), terminalState: Stream.value(_stateWith())),
      );
      await tester.pump();
      final preview = h.service.session.previewService;
      await preview.openTab(5173);

      unawaited(
        _liveView(tester).onOpenHyperlink!(
          'antgrid-url:http://localhost:5173/x?y=1#z',
        ),
      );
      await tester.pump();

      // The tab is forwarded to another loopback port when 5173 is already
      // taken on this machine, so the link lands on the tab's own origin.
      final localPort = preview.currentState.tabs
          .singleWhere((t) => t.port == 5173)
          .localPort;
      expect(
        preview.takeNavRequest(5173),
        Uri.parse('http://localhost:$localPort/x?y=1#z'),
      );
    });
  });
}
