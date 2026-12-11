import 'dart:async';
import 'dart:convert';
import 'dart:io' show Platform;
import 'dart:math' as math;

import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:ghostty_vte_flutter/ghostty_vte_flutter.dart';

import '../design/ab_carbon.dart';
import '../design/ab_tokens.dart';
import '../design/ab_colors.dart';
import '../design/ansi_palette.dart';
import '../design/app_toast.dart';
import '../design/theme_presets.dart';
import '../models/terminal_models.dart';
import '../models/ab_message.dart';
import '../project/project_session.dart';
import '../providers/agent_transport.dart' show selectedTargetProvider;
import '../providers/client_id.dart';
import '../providers/providers.dart';
import '../providers/terminal_compose_drafts.dart';
import '../providers/upload_target.dart';
import '../providers/visible_surface.dart';
import '../services/app_settings_service.dart';
import '../services/terminal_service.dart';
import '../services/upload_service.dart';
import '../services/terminal_clipboard_coordinator.dart';
import '../util/detached.dart';
import '../util/image_probe.dart';
import '../utils/platform_utils.dart';
import '../util/wrapped_url.dart';
import '../util/external_url.dart';
import '../util/terminal_links.dart';
import 'attach_progress.dart';
import 'carbon_empty_state.dart';
import 'carbon_pane_surface.dart';
import 'clipboard_image.dart';
import 'clipboard_files.dart';
import 'markup/image_markup_editor.dart';
import 'send_capture_to_agent.dart';
import 'send_to_agent_comment.dart';
import 'terminal_attachment_uploader.dart';
import 'terminal_cell_metrics.dart';
import 'terminal_drop_target.dart';
import 'terminal_compose_box.dart';
import 'terminal_modifier_keys.dart';
import 'terminal_pending_image_card.dart';
import 'terminal_history_view.dart';
import 'terminal_history_capture.dart';
import 'terminal_history_scrollbar.dart';
import 'display_visibility.dart';
import '../providers/ui_attention_providers.dart';
import 'terminal_hydration_strip.dart';
import 'terminal_hyperlink_preview.dart';
import 'terminal_quick_actions_bar.dart';
import 'terminal_presentation_controller.dart';
import 'terminal_scroll_physics.dart';
import 'terminal_upload_button.dart';
import 'terminal_upload_strip.dart';

/// How far a frame that is not yet trustworthy fades. A plain number: the
/// glyph grid is outside the design system's tokens.
const double _staleFrameOpacity = 0.4;

/// True on desktop platforms (not web) where a physical keyboard is guaranteed.
///
/// A getter over an override rather than a plain `final`, because every
/// touch-only branch it gates is otherwise unreachable from `flutter test`:
/// the suite runs on a desktop host, so the constant is true in every test
/// process there is — including the one that has to prove a quick-action key
/// cannot reach the PTY from under the scrollback reader.
bool get _hasPhysicalKeyboard =>
    debugHasPhysicalKeyboardOverride ??
    (!kIsWeb && (Platform.isWindows || Platform.isMacOS || Platform.isLinux));

/// Forces [_hasPhysicalKeyboard] for the duration of a test, the way
/// `debugDefaultTargetPlatformOverride` forces the platform: set it in
/// `setUp`, clear it in `tearDown`.
@visibleForTesting
bool? debugHasPhysicalKeyboardOverride;

/// The modifier keys `_TerminalViewWrapperState._realModifierState` mirrors. Both
/// the sided and the generic spelling, because which one arrives depends on the
/// platform AND on whether the press was injected.
final Set<LogicalKeyboardKey> _modifierKeys = <LogicalKeyboardKey>{
  LogicalKeyboardKey.control,
  LogicalKeyboardKey.controlLeft,
  LogicalKeyboardKey.controlRight,
  LogicalKeyboardKey.shift,
  LogicalKeyboardKey.shiftLeft,
  LogicalKeyboardKey.shiftRight,
};

/// What a numpad key MEANS with NumLock off, as the key a terminal sends for it.
///
/// `ghosttyTerminalLogicalKeyMap` holds special keys only, and a numpad key
/// resolves to none, so Ghostty's shim falls through to printable text. With
/// NumLock ON the platform supplies the digit and that works; with NumLock OFF
/// there is no character, `keyLabel` is a multi-rune name ("Numpad 4"), and the
/// key reaches the PTY as nothing at all — the whole numpad is inert.
///
/// Mapped to the NAVIGATION keys rather than Ghostty's own `NUMPAD_*` enum,
/// which is not a shortcut: libghostty has no idea whether NumLock is on, so it
/// encodes a keypad key only in application keypad mode (DECPAM) and emits
/// nothing at all otherwise — which is the state this map exists to rescue.
/// Navigation keys are also what the numpad genuinely IS in this mode.
/// Encoding through `sendKey` rather than writing bytes here is what keeps
/// application cursor mode (DECCKM) and the kitty protocol correct.
///
/// Two absences are deliberate. Numpad Enter: Flutter already resolves it to
/// `LogicalKeyboardKey.enter`, which the shim encodes. Numpad 5: it is "Begin",
/// which a terminal has nothing to say about.
final Map<LogicalKeyboardKey, GhosttyKey> _numpadKeys =
    <LogicalKeyboardKey, GhosttyKey>{
      LogicalKeyboardKey.numpad0: GhosttyKey.GHOSTTY_KEY_INSERT,
      LogicalKeyboardKey.numpad1: GhosttyKey.GHOSTTY_KEY_END,
      LogicalKeyboardKey.numpad2: GhosttyKey.GHOSTTY_KEY_ARROW_DOWN,
      LogicalKeyboardKey.numpad3: GhosttyKey.GHOSTTY_KEY_PAGE_DOWN,
      LogicalKeyboardKey.numpad4: GhosttyKey.GHOSTTY_KEY_ARROW_LEFT,
      LogicalKeyboardKey.numpad6: GhosttyKey.GHOSTTY_KEY_ARROW_RIGHT,
      LogicalKeyboardKey.numpad7: GhosttyKey.GHOSTTY_KEY_HOME,
      LogicalKeyboardKey.numpad8: GhosttyKey.GHOSTTY_KEY_ARROW_UP,
      LogicalKeyboardKey.numpad9: GhosttyKey.GHOSTTY_KEY_PAGE_UP,
      LogicalKeyboardKey.numpadDecimal: GhosttyKey.GHOSTTY_KEY_DELETE,
    };

// ANSI color resolution uses `app/lib/design/ansi_palette.dart` — Windows
// Terminal's Campbell, re-solved per-lightness against Antgrid's backgrounds so
// the renderer's contrast floor does not have to collapse normal/bright pairs
// to make it readable. The vendored Ghostty package's own default (misleadingly
// named `xterm`, actually Tokyo Night) has pastel red/yellow/blue that read as
// washed-out, and `campbellPalette` there is untuned — hence this override.

/// The chrome palette of the preset that colours the terminal itself, or null
/// when the terminal takes the Carbon theme (the zinc and light presets).
///
/// Read where a provider is already watched and passed down as a plain value,
/// so the widgets that resolve [TerminalColors] below the Carbon scope need no
/// `ref` of their own. [context] must sit under the app theme.
AbColors? watchTerminalOptInColors(WidgetRef ref, BuildContext context) {
  final preset = ref.watch(
    appSettingsServiceProvider.select(
      (s) => renderedPreset(
        s,
        MediaQuery.maybePlatformBrightnessOf(context) ?? Brightness.dark,
      ),
    ),
  );
  return switch (preset) {
    AbThemePreset.zinc || AbThemePreset.light => null,
    _ => context.antgrid,
  };
}

class TerminalViewWrapper extends ConsumerStatefulWidget {
  final TerminalTab tab;
  final TerminalService terminalService;

  /// The clipboard's image side, injected so the paste chord is testable
  /// without a platform clipboard — under `flutter_test` a real read throws
  /// `NoSuchChannelException` rather than answering "no image".
  final Future<ClipboardImage?> Function() readImage;
  final Future<List<Uri>> Function() readFiles;

  /// True only for the copy the agent panel mounts (`TerminalScreen`), which
  /// publishes [focusAgentInputProvider] so a message composed elsewhere can
  /// leave the keyboard here. Off everywhere else on purpose: the workspace
  /// panel's terminal list mounts several of these, and none of them is where
  /// a "send to agent" lands.
  final bool isAgentSurface;

  const TerminalViewWrapper({
    super.key,
    required this.tab,
    required this.terminalService,
    this.readImage = readClipboardImage,
    this.readFiles = readClipboardFiles,
    this.isAgentSurface = false,
  });

  @override
  ConsumerState<TerminalViewWrapper> createState() =>
      _TerminalViewWrapperState();
}

class _TerminalViewWrapperState extends ConsumerState<TerminalViewWrapper>
    with WidgetsBindingObserver {
  late TerminalPresentationController _presentation;
  int _selectionGeneration = 0;
  bool _appForeground = true;
  bool _surfaceVisible = true;
  bool _touchSelection = false;

  void _onGuestPointer() {
    if (!_appForeground ||
        !_surfaceVisible ||
        _historyOpen ||
        _presentation.selecting) {
      return;
    }
    widget.terminalService.setClipboardForeground(
      this,
      widget.tab.terminalId,
      onCopied: () {
        if (mounted) showAppToast(context, 'Copied', kind: ToastKind.success);
      },
    );
  }

  void _beforeSurfaceInput() {
    if (_presentation.selecting) _returnToLive();
    _syncClipboardForeground();
  }

  bool get _canCopyHostClipboard =>
      widget.terminalService.session.mode == ProjectSessionMode.relay &&
      widget.terminalService.supportsHostClipboard(widget.tab.terminalId);

  void _copyHostClipboard() {
    if (!_appForeground || !_surfaceVisible) return;
    final service = widget.terminalService;
    final terminalId = widget.tab.terminalId;
    final presentation = _presentation;
    _liveFocusNode.requestFocus();
    service.setClipboardForeground(
      this,
      terminalId,
      programCopies: !_historyOpen && !_presentation.selecting,
      onCopied: () {
        if (mounted) showAppToast(context, 'Copied', kind: ToastKind.success);
      },
    );
    detached('TerminalView', 'host clipboard copy failed', () async {
      final copied = await service.copyHostClipboard(terminalId);
      if (mounted &&
          identical(presentation, _presentation) &&
          identical(service, widget.terminalService) &&
          terminalId == widget.tab.terminalId &&
          _appForeground &&
          _focusScope.hasFocus) {
        showAppToast(
          context,
          copied ? 'Copied' : 'Host clipboard could not be copied',
          kind: copied ? ToastKind.success : ToastKind.error,
        );
      }
    });
  }

  void _selectText({bool touch = true}) {
    if (touch && !_touchSelection) {
      // Ghostty captures supported pointer devices when creating recognizers.
      // Explicit entry happens before a gesture; mouse-down must retain them.
      _touchSelection = true;
      _viewKey = GlobalKey();
    }
    _presentation.freeze();
    _selectionGeneration++;
    _syncClipboardForeground();
    setState(() {});
  }

  void _returnToLive() {
    _dropSelection();
    _resetTouchSelection();
    _presentation.returnToLive();
    _syncClipboardForeground();
    if (mounted) setState(() {});
  }

  void _resetTouchSelection() {
    if (!_touchSelection) return;
    _touchSelection = false;
    _viewKey = GlobalKey();
  }

  void _syncClipboardForeground() {
    widget.terminalService.setClipboardForeground(
      this,
      _appForeground && _surfaceVisible && _focusScope.hasFocus
          ? widget.tab.terminalId
          : null,
      programCopies: !_historyOpen && !_presentation.selecting,
      onCopied: () {
        if (mounted) showAppToast(context, 'Copied', kind: ToastKind.success);
      },
    );
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _appForeground = state == AppLifecycleState.resumed;
    if (state != AppLifecycleState.resumed) {
      _returnToLive();
      widget.terminalService.setClipboardForeground(this, null);
    } else {
      _syncClipboardForeground();
    }
  }

  void _onSelectionPointerDown(PointerDownEvent event) {
    if (_historyOpen || event.buttons != kPrimaryMouseButton) return;
    if (event.kind != PointerDeviceKind.mouse) return;
    final terminal = _presentation.engine.terminal;
    final guestMouse =
        terminal.getMode(VtModes.x10Mouse) ||
        terminal.getMode(VtModes.normalMouse) ||
        terminal.getMode(VtModes.buttonMouse) ||
        terminal.getMode(VtModes.anyMouse);
    if (_presentation.selecting ||
        HardwareKeyboard.instance.isShiftPressed ||
        !guestMouse) {
      _selectText(touch: false);
    }
  }

  /// A mouse press freezes the screen so a drag can select over it; a click
  /// that selected nothing returns to live rather than leaving output frozen
  /// behind a click. Post-frame, so the view's selection report for this
  /// gesture has landed first.
  void _onSelectionPointerUp(PointerUpEvent event) {
    if (event.kind != PointerDeviceKind.mouse) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _historyOpen || _touchSelection) return;
      if (_presentation.selecting && !_hasSelection) _returnToLive();
    });
  }

  TerminalService? _displayService;
  int _displayUpdate = 0;

  void _syncDisplay(bool visible) {
    _surfaceVisible = visible;
    _syncClipboardForeground();
    final service = widget.terminalService;
    final id = widget.tab.terminalId;
    final update = ++_displayUpdate;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || update != _displayUpdate) return;
      final changed =
          !identical(_displayService, service) ||
          service.hasDisplayInterest(this, id) != visible;
      if (!identical(_displayService, service)) {
        _displayService?.setDisplayInterest(this, null);
        _displayService = service;
      }
      service.setDisplayInterest(this, visible ? id : null);
      if (changed) setState(() {});
    });
  }

  /// Most-recent text selected in the terminal view. Tracked via Ghostty's
  /// `onSelectionContentChanged` callback so we can show the send-to-agent
  /// overlay button only when the user has a non-empty selection.
  String? _selectedText;

  /// The row/col anchors [_selectedText] was resolved from, kept so a frame
  /// that replaces the screen can name exactly what it invalidated.
  GhosttyTerminalSelection? _selectedAnchors;

  /// The anchors a frame replaced the glyphs under, refused until the user
  /// makes a genuinely different selection.
  ///
  /// `GhosttyTerminalView` re-resolves its selection's text and re-fires
  /// `onSelectionContentChanged` on EVERY controller notify while it holds a
  /// selection, and nothing in it drops anchors a frame invalidated — a
  /// resize, a `setSessionRunning`, or a focus assertion is enough to
  /// repopulate [_selectedText] with whatever the frame put at those cells.
  /// Clearing the mirror alone is therefore undone by the very next notify --
  /// exactly the harm this field exists to prevent.
  ///
  /// [_selectionController] now drops the view's selection outright, which
  /// stops the re-offer at its source -- the view re-resolves only while it
  /// HOLDS a selection. This stays as the mirror's own defence, armed only
  /// until the view confirms it has nothing selected, because that
  /// confirmation is the one thing a detached or replaced view would not
  /// send.
  GhosttyTerminalSelection? _invalidatedAnchors;

  /// The OSC 8 link under the pointer and where to park its readout, or null
  /// when the pointer is over no link.
  ///
  /// Held here rather than read from the view because the view paints only an
  /// underline: the destination itself is disclosed by
  /// [TerminalHyperlinkPreview] or by nothing at all. A notifier rather than
  /// `setState` because this is the terminal's primary surface and a hover
  /// crossing a wall of links would otherwise relayout the whole panel — three
  /// nested `LayoutBuilder`s and a fresh `GhosttyTerminalView` — per link, to
  /// toggle one floating card. Same shape the sibling upload strip already uses.
  final ValueNotifier<({String uri, Offset at})?> _hoveredLink = ValueNotifier(
    null,
  );

  /// Anchors the follow-up comment popover under the toolbar's Send to agent
  /// button instead of the window's centre — see [showSendToAgentComment]'s `anchorLink`.
  final LayerLink _sendToAgentLink = LayerLink();

  /// A hovered URI still waiting for the pointer position that produced it.
  ///
  /// The view reports the URI from a `MouseRegion` BELOW this widget's own
  /// hover handler, and Flutter walks a hit-test path child-first — so at the
  /// instant the URI arrives, the position for that same event has not reached
  /// us yet, and on the first hover into the panel there is no earlier position
  /// to fall back on. Parking the URI here until the enclosing handler supplies
  /// the matching position is what keeps the card on the link it describes
  /// rather than one hover behind it.
  String? _pendingHoverUri;

  /// True while [TerminalHistoryView] covers the live pane.
  ///
  /// Per-SURFACE state, deliberately not on [TerminalTab]: one terminal is
  /// mounted in several places at once (the agent panel, the pinned pane, the
  /// terminal list), and a reader opened in one of them is not a reader
  /// opened in the others.
  bool _historyOpen = false;
  bool _shiftScroll = false;
  final _historyKey = GlobalKey<TerminalHistoryViewState>();

  /// Whether the open reader holds a selection, for the Copy control the
  /// wrapper owns. Reset on every open: a reader's selection never outlives it.
  final ValueNotifier<bool> _readerHasSelection = ValueNotifier<bool>(false);
  int? _historyEndRow;
  List<TerminalHistoryRow> _historyScreen = const [];

  /// A notifier so position reports and drag updates rebuild only the
  /// scrollbar. Written from event and callback paths only, never from build.
  final ValueNotifier<int?> _historyRow = ValueNotifier<int?>(null);
  int? _queuedSeekRow;
  int? _seekFrameCallbackId;

  void _dropQueuedSeek() {
    final id = _seekFrameCallbackId;
    if (id != null) WidgetsBinding.instance.cancelFrameCallbackWithId(id);
    _seekFrameCallbackId = null;
    _queuedSeekRow = null;
  }

  void _seekHistory(int row) {
    final boundary = widget.tab.history.boundary;
    if (boundary == null) return;
    if (row >=
        (_historyOpen
            ? (_historyEndRow ?? boundary.nextRowId)
            : boundary.nextRowId)) {
      _closeHistory();
      return;
    }
    if (!_historyOpen) {
      _openHistory();
      _historyRow.value = row;
      return;
    }
    // A drag delivers several updates per frame and an in-window seek can
    // re-ingest the reader, so only a frame's last target is applied.
    _queuedSeekRow = row;
    _historyRow.value = row;
    _seekFrameCallbackId ??= WidgetsBinding.instance.scheduleFrameCallback((_) {
      _seekFrameCallbackId = null;
      final target = _queuedSeekRow;
      _queuedSeekRow = null;
      if (!mounted || !_historyOpen || target == null) return;
      _historyKey.currentState?.seekRow(target);
    });
  }

  /// Mirror of `widget.tab.history.boundary`'s epoch.
  ///
  /// A turnover is the run's archive being emptied and started over (the guest
  /// sent `CSI 3 J` or `RIS`), which `TerminalHistoryModel.applyBoundary`
  /// answers by discarding every loaded row. `hasHistory` can stay true
  /// straight through it — the new epoch starts archiving at once — so the
  /// boolean below cannot see the discontinuity and this is the only thing
  /// that can.
  int? _archiveEpoch;

  /// Mirror of `widget.tab.history.hasHistory`.
  ///
  /// Mirrored rather than read live for the reason [_onFrameReplaced] guards
  /// itself: `TerminalHistoryModel` notifies on every page and every request,
  /// and this pane cares about exactly one bit of that — whether the archive
  /// has anything in it at all — so subscribing the whole terminal subtree to
  /// the raw notifier would rebuild it for paging it does not render.
  bool _hasArchivedRows = false;

  /// Wraps the terminal subtree so we can detect when the user's primary
  /// focus is inside this view. Required for the paste interceptor, which
  /// must scope its effect to the focused terminal — `HardwareKeyboard`
  /// handlers fire app-wide otherwise.
  final FocusScopeNode _focusScope = FocusScopeNode();

  final FocusNode _liveFocusNode = FocusNode(debugLabel: 'TerminalLiveView');

  /// Scopes [TerminalHistoryView]'s own focus subtree.
  ///
  /// Its one job is to make "the keyboard is inside the reader" a question
  /// this widget can answer: while that is true the focus tree delivers keys
  /// to the reader and the live view's node is not on the path, so nothing
  /// can reach the PTY. While it is false — the instant after the reader is
  /// raised, or if something focuses the pane behind it — [_handleEarlyKey]
  /// is the only thing standing between a keystroke and a program the user
  /// cannot see.
  final FocusScopeNode _readerScope = FocusScopeNode(
    debugLabel: 'TerminalScrollbackReader',
  );

  /// Explicit soft-keyboard handle for mobile. Terminal taps scroll/select
  /// only (`showKeyboardOnInteraction: false`); the IME lands on the terminal
  /// solely through a long press on the Keyboard quick-action
  /// ([_toggleDirectInput]), so reading output never pops the keyboard. A tap
  /// on that key opens the prompt box instead, whose field takes the IME for
  /// itself. The reader has a controller of its own: text typed into it
  /// closes the reader and lands on the live pane, and closing the reader
  /// hands a keyboard it held back to the live view.
  final GhosttyTerminalSoftKeyboardController _softKeyboardController =
      GhosttyTerminalSoftKeyboardController();
  final GhosttyTerminalSoftKeyboardController _historySoftKeyboardController =
      GhosttyTerminalSoftKeyboardController();

  GhosttyTerminalSoftKeyboardController get _activeSoftKeyboard =>
      _historyOpen ? _historySoftKeyboardController : _softKeyboardController;

  /// The key bar's sticky Ctrl/Alt/Shift. Installed on the service as an
  /// input transform so it also reaches IME keystrokes, which go straight from
  /// the engine to the wire without passing through this widget.
  final TerminalModifierLatch _modifiers = TerminalModifierLatch();

  /// The touch key bar's sticky modifiers, applied to every keystroke the pane
  /// sends — plus the one chord they can mean instead of a keystroke: an armed
  /// Ctrl and a `c` over a selection copies it, exactly as the hardware chord
  /// does in [_handleEarlyKey], rather than interrupting whatever is running.
  String _transformInput(String data) {
    final m = _modifiers.value;
    if (m.ctrl && !m.alt && (data == 'c' || data == 'C') && _hasSelection) {
      _modifiers.clear();
      _copySelectionAndClear();
      return '';
    }
    return _modifiers.apply(data);
  }

  /// Copies the selection and drops it, so the highlight going away is the
  /// confirmation that the copy happened. Clears the engine's selection too:
  /// the mirror alone would be repopulated by the view's next notify.
  void _copySelectionAndClear() {
    final selection = _selectedText;
    if (selection == null || selection.isEmpty) return;
    detached(
      'TerminalView',
      'clipboard copy failed',
      () => _onEngineCopy(selection),
    );
  }

  /// The engine's own copy paths — Cmd+C on macOS (Ctrl chords never reach the
  /// view: [_handleEarlyKey] takes them first) and the selection context menu.
  /// Routed here so they drop the selection the same way.
  ///
  /// Never throws: the view starts this unawaited, so a clipboard the platform
  /// refuses would otherwise surface as an unattributed fatal. The selection
  /// stays put then, so the user can try again.
  Future<void> _onEngineCopy(String text) async {
    final generation = _selectionGeneration;
    final presentationGeneration = _presentation.generation;
    final copied = await TerminalClipboardCoordinator.instance.copyExplicit(
      text,
    );
    if (!mounted ||
        generation != _selectionGeneration ||
        presentationGeneration != _presentation.generation) {
      return;
    }
    if (copied) {
      _returnToLive();
      showAppToast(context, 'Copied', kind: ToastKind.success);
    } else {
      showAppToast(context, 'Copy failed. Try again.', kind: ToastKind.error);
    }
  }

  void _dropSelection() {
    if (!mounted) return;
    _selectionGeneration++;
    setState(() {
      _selectedText = null;
      _selectedAnchors = null;
    });
    _selectionController.clear();
  }

  /// The view owns its anchors independently of the text mirror. Clear both
  /// when leaving the frozen surface so later frames cannot retarget a copy.
  final GhosttyTerminalSelectionController _selectionController =
      GhosttyTerminalSelectionController();

  /// Exact float cell metrics reported post-frame by Ghostty
  /// (`onCellMetricsChanged`), tagged with the inputs they were measured for.
  ///
  /// The tag is what makes the reported values safe to PREFER over
  /// [measureTerminalCell]: the report arrives a frame after the font inputs
  /// change, so an untagged pair is stale for one frame after every zoom step
  /// and every UI-Size change — the same one-frame wrong grid the synchronous
  /// measurement exists to eliminate.
  ({
    double fontSize,
    FontWeight fontWeight,
    double devicePixelRatio,
    double charWidth,
    double linePixels,
  })?
  _reportedCell;

  /// The reported cell, but only when it was measured for exactly these
  /// inputs; null otherwise, so the caller falls back to measuring itself.
  ({double charWidth, double linePixels})? _reportedCellMatching(
    double fontSize,
    FontWeight fontWeight,
    double devicePixelRatio,
  ) {
    final reported = _reportedCell;
    if (reported == null) return null;
    if (reported.fontSize != fontSize) return null;
    if (reported.fontWeight != fontWeight) return null;
    if (reported.devicePixelRatio != devicePixelRatio) return null;
    return (charWidth: reported.charWidth, linePixels: reported.linePixels);
  }

  /// Our own last measurement, tagged the same way.
  ({
    double fontSize,
    FontWeight fontWeight,
    double devicePixelRatio,
    double charWidth,
    double linePixels,
  })?
  _measuredCell;

  /// [measureTerminalCell], memoized on its inputs.
  ///
  /// The view's report cannot be the only cache: it is dispatched only when the
  /// SNAPPED metrics move, and both are step functions of `fontSize`, so a small
  /// zoom step that lands in the same physical-pixel bucket changes the inputs
  /// and produces no report. `_reportedCell` then keeps a tag that can never
  /// match again and the measurement runs on every build for the life of the
  /// widget — and builds are frequent here (a selection drag rebuilds per
  /// pointer move). Correctness never depended on the report: the fallback is a
  /// hand-mirror of the same measurement, pinned by
  /// `terminal_cell_metrics_contract_test.dart`.
  ({double charWidth, double linePixels}) _measureCellCached(
    double fontSize,
    FontWeight fontWeight,
    double devicePixelRatio,
  ) {
    final memo = _measuredCell;
    if (memo != null &&
        memo.fontSize == fontSize &&
        memo.fontWeight == fontWeight &&
        memo.devicePixelRatio == devicePixelRatio) {
      return (charWidth: memo.charWidth, linePixels: memo.linePixels);
    }
    final cell = measureTerminalCell(
      fontFamily: AbTokens.fontMono,
      fontFamilyFallback: AbTokens.fontMonoFallbacks,
      fontSize: fontSize,
      fontWeight: fontWeight,
      devicePixelRatio: devicePixelRatio,
    );
    _measuredCell = (
      fontSize: fontSize,
      fontWeight: fontWeight,
      devicePixelRatio: devicePixelRatio,
      charWidth: cell.charWidth,
      linePixels: cell.linePixels,
    );
    return cell;
  }

  /// Keeps `GhosttyTerminalView`'s element alive across the branch swaps below.
  ///
  /// The branches build structurally different subtrees (driver grid-freeze vs
  /// non-driver letterbox), so without a key Flutter reconciles by
  /// runtimeType at the same position, fails to match, and UNMOUNTS the view —
  /// taking its selection, focus node, scroll offset, soft-keyboard hooks and
  /// grid bookkeeping with it, for what is a pure layout event that does not
  /// even change the engine geometry. Same failure and same remedy as
  /// `workspace_shell.dart`'s `_agentPanelKey`/`_contextPanelKey`.
  ///
  /// Must stay a `final` field on the State — each mount owns its own. A static
  /// or widget-level key throws "Multiple widgets used the same GlobalKey" the
  /// moment two wrappers are mounted at once, e.g. during the mobile
  /// list-and-detail route transition.
  GlobalKey _viewKey = GlobalKey();

  Timer? _takeoverTimer;
  StreamSubscription<Object?>? _connectionSub;
  ({int cols, int rows})? _takeoverGrid;

  void _watchConnection() {
    _connectionSub?.cancel();
    _connectionSub = widget.terminalService.session.transport.stateChanges
        .listen((_) {
          if (!mounted) return;
          if (!widget.terminalService.session.transport.isEstablished) {
            _cancelTakeover();
            _presentation.engine.cancelPendingMouseMotion();
          }
          setState(() {});
        });
  }

  void _cancelTakeover() {
    _takeoverTimer?.cancel();
    _takeoverTimer = null;
  }

  void _takeControl() {
    final grid = _takeoverGrid;
    if (grid == null || _takeoverTimer != null) return;
    final sent = widget.terminalService.takeControl(
      widget.tab.terminalId,
      grid.cols,
      grid.rows,
    );
    if (!sent) {
      showAppToast(
        context,
        'Unable to take control. Try again when connected.',
        kind: ToastKind.error,
      );
      return;
    }
    setState(() {
      _takeoverTimer = Timer(const Duration(seconds: 5), () {
        if (!mounted) return;
        setState(_cancelTakeover);
        showAppToast(
          context,
          'Taking control timed out. Please try again.',
          kind: ToastKind.error,
        );
      });
    });
  }

  /// Ctrl/Shift as the USER is holding them, which is not always what
  /// `HardwareKeyboard` believes.
  ///
  /// Flutter's Windows embedder re-synchronizes the SIDED modifier keys against
  /// `GetKeyState` on every key event. An INJECTED chord — Windows clipboard
  /// history's Win+V paste, a KVM or remote-desktop client, an automation tool
  /// — sends `VK_CONTROL` with no scancode, which sets the generic VK but not
  /// `VK_LCONTROL`, so the sync concludes the Ctrl it just delivered was never
  /// down and synthesizes a key-up for it BEFORE the `V` arrives.
  /// `isControlPressed` then reads false for exactly the event that needed it
  /// and the paste chord below never matches, so Win+V typed a bare `v` into
  /// the agent instead of pasting (measured on Flutter 3.44 / Windows 11).
  ///
  /// Only NON-synthesized events are recorded here, and only for Ctrl/Shift —
  /// the two that decide the chords below.
  ///
  /// Three-valued, and that is the safety property: a key ABSENT from the map
  /// means "no real event seen", which defers to `HardwareKeyboard` rather than
  /// contradicting it. Ctrl-clicking into the terminal while already holding
  /// Ctrl is exactly that case, and a two-valued mirror would have called the
  /// chord released and eaten it. Cleared on every focus change, so a key-up
  /// missed while the window was away leaves "unknown", never a stale answer —
  /// and cleared by `_handleEarlyKey` itself the moment a Ctrl/Shift-gated
  /// chord consumes the reading, since an injected chord's Ctrl-down has no
  /// physical key behind it and so no real key-up ever arrives to clear a
  /// stuck "held" entry on its own.
  final Map<LogicalKeyboardKey, bool> _realModifierState =
      <LogicalKeyboardKey, bool>{};

  /// Last native (cols, rows) sent, so an `amDriver` view only re-sends when
  /// the local viewport actually changes the native grid.
  int? _lastSentCols;
  int? _lastSentRows;

  /// The `TerminalTab.sizeEpoch` [_lastSentCols]/[_lastSentRows] were booked
  /// against, so a bump can retire them.
  int? _observedSizeEpoch;

  /// Size the driver's grid is actually rendered at, reported by
  /// `_TerminalGridFreeze`. The PTY's authoritative `cols`/`rows` are derived
  /// from this (not the live viewport) so the size sent to the PTY lands in
  /// lockstep with the locally-rendered grid — see
  /// `_TerminalGridFreeze.onSettled`.
  Size? _renderSize;
  bool _gridMoving = false;

  void _onRenderSizeMoving() {
    if (!mounted) return;
    final canceled = widget.terminalService.cancelPendingResize(
      widget.tab.terminalId,
    );
    if (_gridMoving && !canceled) return;
    setState(() {
      _gridMoving = true;
      if (canceled) {
        _lastSentCols = null;
        _lastSentRows = null;
        _observedSizeEpoch = null;
      }
    });
  }

  void _onRenderSizeSettled(Size size) {
    if (!mounted || (!_gridMoving && _renderSize == size)) return;
    setState(() {
      _gridMoving = false;
      _renderSize = size;
    });
  }

  bool get _hasSelection => (_selectedText ?? '').isNotEmpty;

  /// In-flight pinch scale relative to gesture start, applied multiplicatively
  /// over the persisted zoom so text tracks the fingers live. 1.0 between
  /// gestures; committed into the setting only on gesture end (no debounce —
  /// a mid-gesture persist would re-derive font metrics every frame).
  double _liveZoomFactor = 1.0;

  void _onZoomUpdate(double factor) {
    // The package guards its division, but keep the wrapper self-defending:
    // a non-finite or non-positive factor must never reach layout.
    if (!factor.isFinite || factor <= 0) return;
    if (factor == _liveZoomFactor) return;
    setState(() => _liveZoomFactor = factor);
  }

  void _onZoomEnd() {
    final settings = ref.read(appSettingsServiceProvider);
    final target = settings.terminalZoom * _liveZoomFactor;
    if (target.isFinite && target > 0 && _liveZoomFactor != 1.0) {
      // setTerminalZoom clamps to the allowed range and updates provider state
      // synchronously, so resetting the live factor in the same frame cannot
      // flash back to the pre-gesture size.
      ref.read(appSettingsServiceProvider.notifier).setTerminalZoom(target);
    }
    setState(() => _liveZoomFactor = 1.0);
  }

  void _stepZoom(double delta) {
    final current = ref.read(appSettingsServiceProvider).terminalZoom;
    ref
        .read(appSettingsServiceProvider.notifier)
        .setTerminalZoom(current + delta);
  }

  /// Types [text] into this pane's terminal, saying so when it will not land.
  ///
  /// The keyboard's own writes go through the engine's transport (which has
  /// the strip beside it to explain a pause), but these are one-shot lines the
  /// user composed elsewhere — a quick-action key, a sent capture — and a
  /// dropped one leaves no trace on screen at all.
  bool _typeIntoTerminal(String text) {
    final data = _prepareTypedInput(text);
    if (data.isEmpty) return true;
    if (widget.terminalService.sendInput(widget.tab.terminalId, data)) {
      return true;
    }
    if (mounted) showSendRefusedToast(context);
    return false;
  }

  /// Returns the pane to live output and applies held modifiers.
  String _prepareTypedInput(String text) {
    if (_historyOpen) _closeHistory();
    final data = _transformInput(text);
    if (data.isNotEmpty && _presentation.selecting) _returnToLive();
    return data;
  }

  Future<void> _dropAttach({
    required Uint8List bytes,
    required String fileName,
    String? mimeType,
  }) async {
    if (_historyOpen) _closeHistory();
    await _uploader.attach(
      bytes: bytes,
      fileName: fileName,
      mimeType: mimeType,
    );
  }

  /// The one pipeline every attach gesture goes through. Its upload service is
  /// resolved from THIS terminal's own session and checkout rather than from a
  /// focused-* provider: the file has to be staged into the tree the terminal
  /// writes to, and focus can move during a multi-second upload.
  late final TerminalAttachmentUploader _uploader;
  AppToaster? _attachmentToaster;
  UploadTarget? _pickerTarget;
  String? _pickerTerminalId;

  /// This view's terminal on the [TerminalAttachBoard], held while mounted.
  late final _attachBoard = ref.read(terminalAttachBoardProvider);
  late String _boardKey;
  late ValueNotifier<AttachProgress?> _board;
  late ValueListenable<PendingTerminalImage?> _pending;
  bool _editingPending = false;

  Future<void> _pickAndUpload([
    AttachSource source = AttachSource.files,
  ]) async {
    _attachmentToaster = AppToaster.maybeOf(context);
    final target = UploadTarget(
      _container,
      widget.terminalService.session.projectId,
      widget.terminalService.checkoutId,
    );
    final terminalId = widget.tab.terminalId;
    final toaster = _attachmentToaster;
    final key = TerminalComposeDrafts.keyFor(
      projectId: target.projectId,
      checkoutId: target.checkoutId,
      terminalId: terminalId,
    );
    // Before the picker rather than after it: the menu entry for attaching
    // outside the quick-actions bar has no busy state of its own to disable.
    if (_attachBoard.pendingOf(key) != null) {
      showAppToast(
        context,
        uploadErrorText(const UploadException('PENDING_REVIEW', ''), ''),
        kind: ToastKind.error,
      );
      return;
    }
    _pickerTarget = target;
    _pickerTerminalId = terminalId;
    final uploader = _uploader;
    try {
      await uploader.keepAliveDuring(
        () => runFilePick(
          pick: () => pickUploadFile(source),
          onPicked: (picked) => isMobilePlatform
              ? _stageOrAttach(uploader, picked, target, terminalId, key)
              : uploader.attach(bytes: picked.bytes, fileName: picked.name),
          onError: (message) =>
              toaster?.show(AppToast(kind: ToastKind.error, title: message)),
        ),
      );
    } finally {
      _pickerTarget = null;
      _pickerTerminalId = null;
    }
  }

  /// A still image waits for the user's say on a phone, because the typed path
  /// cannot be taken back and a screenshot often shows more than was meant to
  /// be shared. Anything the engine cannot show as one frame attaches at once.
  Future<void> _stageOrAttach(
    TerminalAttachmentUploader uploader,
    PickedUpload picked,
    UploadTarget target,
    String terminalId,
    String key,
  ) async {
    final size = await probeEditableImage(picked.bytes);
    if (size == null) {
      await uploader.attach(bytes: picked.bytes, fileName: picked.name);
      return;
    }
    _attachBoard.stage(
      key,
      PendingTerminalImage(
        original: picked.bytes,
        originalName: picked.name,
        bytes: picked.bytes,
        fileName: picked.name,
        sourceSize: size,
        target: target,
        terminalId: terminalId,
      ),
    );
  }

  Future<void> _editPending() async {
    final key = _boardKey;
    final image = _attachBoard.pendingOf(key);
    if (image == null || _editingPending) return;
    _editingPending = true;
    try {
      final result = await showImageMarkupEditor(
        context,
        original: image.original,
        fileName: image.originalName,
        mimeType: image.originalMimeType,
        sourceSize: image.sourceSize,
        initial: image.state,
      );
      if (result != null) {
        _attachBoard.updatePending(key, (current) => current.withEdit(result));
      }
    } finally {
      _editingPending = false;
    }
  }

  Future<void> _insertPending() async {
    final image = _attachBoard.pendingOf(_boardKey);
    if (image == null) return;
    final uploader = _createUploader(
      fixedTarget: image.target,
      fixedTerminalId: image.terminalId,
      toaster: AppToaster.maybeOf(context),
    );
    try {
      await uploader.insertPending();
    } finally {
      uploader.dispose();
    }
  }

  TerminalAttachmentUploader _createUploader({
    UploadTarget? fixedTarget,
    String? fixedTerminalId,
    AppToaster? toaster,
  }) {
    UploadService? activeUploadService;
    String? uploadTerminalId;
    return TerminalAttachmentUploader(
      resolveUpload: () {
        final uploadTarget =
            fixedTarget ??
            _pickerTarget ??
            UploadTarget(
              _container,
              widget.terminalService.session.projectId,
              widget.terminalService.checkoutId,
            );
        uploadTerminalId =
            fixedTerminalId ?? _pickerTerminalId ?? widget.tab.terminalId;
        // Adapted rather than torn off: the terminal types the absolute path
        // and nothing else, while the rest of [UploadResult] exists for the
        // preview surface, which has no consumer on this path.
        return ({
          required fileName,
          required bytes,
          mimeType,
          onProgress,
        }) async {
          final service = await uploadTarget.ready();
          activeUploadService = service;
          return (await service.upload(
            fileName: fileName,
            bytes: bytes,
            mimeType: mimeType,
            onProgress: onProgress,
          )).path;
        };
      },
      // A path that never lands still throws: the bytes are on the machine
      // but silence would read as a finished attach.
      insert: (text) async {
        final service = activeUploadService!;
        final terminal = service.session
            .servicesForCheckout(service.checkoutId)
            .terminalService;
        final terminalId = uploadTerminalId!;
        var data = text;
        if (mounted &&
            identical(terminal, widget.terminalService) &&
            terminalId == widget.tab.terminalId) {
          data = _prepareTypedInput(text);
          if (data.isEmpty) return;
        }
        if (!await terminal.insertGeneratedText(terminalId, data)) {
          throw UploadException('NOT_TYPED', text.trim());
        }
      },
      onError: (message) {
        if (mounted) {
          showAppToast(context, message, kind: ToastKind.error);
        } else {
          (toaster ?? _attachmentToaster)?.show(
            AppToast(kind: ToastKind.error, title: message),
          );
        }
      },
      board: _attachBoard,
      boardKey: () {
        final target = fixedTarget ?? _pickerTarget;
        if (target == null) return _boardKey;
        return TerminalComposeDrafts.keyFor(
          projectId: target.projectId,
          checkoutId: target.checkoutId,
          terminalId: fixedTerminalId ?? _pickerTerminalId!,
        );
      },
    );
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _presentation = TerminalPresentationController(
      widget.tab,
      onInput: _beforeSurfaceInput,
      transformInput: _transformInput,
      onGuestPointer: _onGuestPointer,
    );
    _uploader = _createUploader();
    _boardKey = _terminalKey;
    _board = _attachBoard.acquire(_boardKey);
    _pending = _attachBoard.pendingListenable(_boardKey);
    _clearPendingIfExited();
    FocusManager.instance.addEarlyKeyEventHandler(_handleEarlyKey);
    _focusScope.addListener(_onFocusChange);
    _watchConnection();
    // Above the listeners, not below them: restoring the screen bumps
    // `replaceEpoch`, and `_onFrameReplaced` calls `setState`, which throws
    // this early in the lifecycle. See `TerminalService.primeDisplay` for why
    // the restore cannot wait for `_syncDisplay`'s post-frame pass.
    widget.terminalService.primeDisplay(widget.tab.terminalId);
    widget.tab.replaceEpoch.addListener(_onFrameReplaced);
    widget.tab.history.addListener(_onHistoryChanged);
    _hasArchivedRows = widget.tab.history.hasHistory;
    _archiveEpoch = widget.tab.history.boundary?.epoch;
    // Pinned: dispose can run after the ProviderScope is gone, and reading
    // through `ref` then throws.
    _container = ref.container;
    _loadComposeDraft();
    if (!widget.isAgentSurface) return;
    // Post-frame because publishing writes a provider. Retracted in dispose,
    // not deactivate: this sits inside the GlobalKey-reparented AgentPanel, so
    // deactivate fires on every desktop panel-mode toggle and would leave the
    // agent unfocusable after one.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      ref.read(focusAgentInputProvider.notifier).set(_publishedFocusInput);
      // The agent pane carries no buttons of its own for these; the session
      // menu does, on every device. See [_buildQuickActions].
      ref
          .read(terminalClipboardActionsProvider.notifier)
          .set(_publishedClipboardActions);
    });
  }

  @override
  void didUpdateWidget(TerminalViewWrapper oldWidget) {
    super.didUpdateWidget(oldWidget);
    final boardKey = _terminalKey;
    if (boardKey != _boardKey) {
      _attachBoard.release(_boardKey);
      _boardKey = boardKey;
      _board = _attachBoard.acquire(boardKey);
      _pending = _attachBoard.pendingListenable(boardKey);
    }
    _clearPendingIfExited();
    if (!identical(oldWidget.tab.latestFrame, widget.tab.latestFrame) ||
        !identical(oldWidget.tab.ghostty, widget.tab.ghostty)) {
      oldWidget.terminalService.setClipboardForeground(this, null);
      _presentation.dispose();
      _presentation = TerminalPresentationController(
        widget.tab,
        onInput: _beforeSurfaceInput,
        transformInput: _transformInput,
        onGuestPointer: _onGuestPointer,
      );
      _resetTouchSelection();
      _dropSelection();
    }
    final myClientId = ref.read(clientIdProvider).value;
    final wasDriver =
        oldWidget.tab.driverClientId == null ||
        oldWidget.tab.driverClientId == myClientId;
    final isDriver =
        widget.tab.driverClientId == null ||
        widget.tab.driverClientId == myClientId;
    if (wasDriver != isDriver) {
      // A former owner's settled size may predate passive viewport changes.
      _renderSize = null;
      _gridMoving = false;
    }
    if (oldWidget.terminalService != widget.terminalService) {
      _cancelTakeover();
      _watchConnection();
    }
    if (oldWidget.terminalService != widget.terminalService ||
        oldWidget.tab.terminalId != widget.tab.terminalId) {
      // The old terminal's draft is already saved — every edit and every
      // open/close writes through — so this only swaps the new one in.
      if (!_composeDrafts.isOpen(_terminalKey)) _composeFocus.unfocus();
      _loadComposeDraft();
      _modifiers.clear();
    }
    if (oldWidget.tab.terminalId != widget.tab.terminalId ||
        oldWidget.tab.sizeEpoch != widget.tab.sizeEpoch ||
        !identical(oldWidget.tab.ghostty, widget.tab.ghostty) ||
        widget.tab.sessionState != TerminalSessionState.running ||
        !widget.terminalService.session.transport.isEstablished ||
        widget.tab.driverClientId == ref.read(clientIdProvider).value) {
      _cancelTakeover();
    }
    // Keyed on the notifier's own identity, not on terminalId: an ad-hoc
    // terminal id is reused for a brand-new TerminalTab (a fresh engine, a
    // fresh replaceEpoch) while this unkeyed State can stay mounted at the
    // same slot, so the terminalId comparison below is not sufficient here.
    if (!identical(oldWidget.tab.replaceEpoch, widget.tab.replaceEpoch)) {
      oldWidget.tab.replaceEpoch.removeListener(_onFrameReplaced);
      widget.tab.replaceEpoch.addListener(_onFrameReplaced);
    }
    // Same identity test, same reason: `TerminalTab.copyWith` carries the SAME
    // model instance, so this fires only for a genuinely different tab.
    if (!identical(oldWidget.tab.history, widget.tab.history)) {
      oldWidget.tab.history.removeListener(_onHistoryChanged);
      widget.tab.history.addListener(_onHistoryChanged);
    }
    _hasArchivedRows = widget.tab.history.hasHistory;
    _archiveEpoch = widget.tab.history.boundary?.epoch;
    // A pane the frame protocol no longer owns has its resident scrollback
    // back, so the reader is both unreachable and wrong: it renders rows the
    // agent archived for a run this engine is no longer reading. Assigned
    // rather than `setState`, because the build that observes it is the one
    // this callback is already inside.
    if (_historyOpen && (!_frameOwnsPane || !_hasArchivedRows)) {
      _historyOpen = false;
      _dropQueuedSeek();
    }
    // The booking below is per-PTY, but this State is not: `terminal_screen`
    // and `terminal_list_view` key the wrapper by terminalId, but
    // the setup banner mounts it unkeyed, so swapping which terminal it shows
    // reuses this State.
    // Carried over, `_lastSent*` gate the new PTY against the old one's grid,
    // and two tabs sitting at the same epoch (the common case — both 0, or both
    // bumped in lockstep by a reattach) make the bump no edge at all. That is
    // the exact stranding `sizeEpoch` exists to prevent, reached through the
    // widget tree instead of the wire.
    if (oldWidget.tab.terminalId == widget.tab.terminalId) return;
    // The reader was opened over ONE terminal's archive. The slot now holds
    // another, and its own archive is not what the user asked to read.
    _historyOpen = false;
    _dropQueuedSeek();
    _lastSentCols = null;
    _lastSentRows = null;
    _observedSizeEpoch = null;
    _takeoverGrid = null;
    // `_renderSize` is deliberately kept: it describes the PANEL's settled
    // grid, which this swap does not move, and `_TerminalGridFreeze` survives
    // the slot too — so it would never be re-reported if it were cleared.
  }

  late final ProviderContainer _container;

  /// A waiting image is typed into a terminal that no longer runs: Insert could
  /// only fail, so the card goes with the run. A closed tab is cleared by
  /// `TerminalListView`, which is where the user closes one.
  void _clearPendingIfExited() {
    if (widget.tab.sessionState != TerminalSessionState.exited) return;
    if (_attachBoard.pendingOf(_boardKey) == null) return;
    // Clearing notifies every view of the key, and this runs inside a build.
    final key = _boardKey;
    WidgetsBinding.instance.addPostFrameCallback(
      (_) => _attachBoard.clearPending(key),
    );
  }

  /// The exact callback published to [focusAgentInputProvider], held so dispose
  /// retracts ITS OWN and never the next view's — a session flipping to chat
  /// mode mounts the transcript before this one is disposed.
  late final VoidCallback _publishedFocusInput = _focusScope.requestFocus;

  /// The exact object published to [terminalClipboardActionsProvider], held so
  /// dispose retracts only its own.
  late final TerminalClipboardActions _publishedClipboardActions =
      TerminalClipboardActions(
        selectText: _selectText,
        paste: () => detached('TerminalView', 'clipboard paste failed', _paste),
        copyHostClipboard: () =>
            _canCopyHostClipboard ? _copyHostClipboard : null,
        attach: () => _canAttachFromMenu
            ? () => detached('TerminalView', 'attach failed', _pickAndUpload)
            : null,
      );

  // Desktop's only attach route. Mobile already has one in the quick-actions
  // bar, and a LOCAL session needs none: the agent reads the user's own disk,
  // so a path typed by hand or dropped by the OS already works.
  bool get _canAttachFromMenu =>
      widget.terminalService.session.mode == ProjectSessionMode.relay;

  @override
  void dispose() {
    _attachBoard.release(_boardKey);
    WidgetsBinding.instance.removeObserver(this);
    widget.terminalService.setClipboardForeground(this, null);
    _presentation.dispose();
    _cancelTakeover();
    _modifiers.dispose();
    _composeDraft.removeListener(_saveComposeDraft);
    _composeDraft.dispose();
    _composeFocus.dispose();
    _connectionSub?.cancel();
    _displayService?.setDisplayInterest(this, null);
    FocusManager.instance.removeEarlyKeyEventHandler(_handleEarlyKey);
    _focusScope.removeListener(_onFocusChange);
    widget.tab.replaceEpoch.removeListener(_onFrameReplaced);
    widget.tab.history.removeListener(_onHistoryChanged);
    // Identity alone, no isAgentSurface check: a copy that never published
    // simply never matches. try/catch for the app-teardown case the pinned
    // container exists for.
    try {
      if (identical(
        _container.read(focusAgentInputProvider),
        _publishedFocusInput,
      )) {
        _container.read(focusAgentInputProvider.notifier).set(null);
      }
      if (identical(
        _container.read(terminalClipboardActionsProvider),
        _publishedClipboardActions,
      )) {
        _container.read(terminalClipboardActionsProvider.notifier).set(null);
      }
    } on Object {
      // Nothing to retract from — the container is gone.
    }
    _focusScope.dispose();
    _readerScope.dispose();
    _liveFocusNode.dispose();
    _uploader.dispose();
    _hoveredLink.dispose();
    _dropQueuedSeek();
    _historyRow.dispose();
    _readerHasSelection.dispose();
    super.dispose();
  }

  void _onFocusChange() {
    _realModifierState.clear();
    if (!_focusScope.hasFocus && _presentation.selecting) _returnToLive();
    _syncClipboardForeground();
  }

  /// Frozen anchors still name their original cells. Once a new run releases
  /// that freeze, neither those anchors nor touch selection mode may survive.
  /// Unselected live frames need no wrapper rebuild.
  void _onFrameReplaced() {
    if (!mounted) return;
    if (_presentation.selecting) return;
    if (_touchSelection) {
      _returnToLive();
      return;
    }
    final anchors = _selectedAnchors;
    if (anchors == null && _selectedText == null) return;
    _selectionGeneration++;
    setState(() {
      _selectedText = null;
      _selectedAnchors = null;
      _invalidatedAnchors = anchors;
    });
    _selectionController.clear();
  }

  bool get _frameOwnsPane => widget.tab.mode == TerminalDisplayMode.frame;

  /// Tracks the one bit of `TerminalHistoryModel` this pane renders: whether
  /// the run has archived anything at all.
  ///
  /// Also the only place an open reader learns its archive was emptied under
  /// it. `TerminalService._resetFrameTracking` calls `reset()` on a respawn or
  /// a re-establishment, and the reader's engine holds whatever it last
  /// ingested — nothing refills it, so a reader left standing over a reset
  /// model shows rows the agent will never serve again.
  ///
  /// An archive epoch turnover empties it the same way while leaving
  /// [_hasArchivedRows] true (see [_archiveEpoch]), and is closed rather than
  /// re-paged for the same reason: a reader's FIRST page is loaded by its own
  /// mount and by nothing else, so re-entering through the affordance — still
  /// on screen, because the new epoch really does have rows — goes through
  /// the one load path there is, instead of a second one here that has to be
  /// kept in step with it.
  void _onHistoryChanged() {
    if (!mounted) return;
    final has = widget.tab.history.hasHistory;
    final epoch = widget.tab.history.boundary?.epoch;
    final close = _historyOpen && (!has || epoch != _archiveEpoch);
    if (has == _hasArchivedRows && epoch == _archiveEpoch && !close) return;
    if (close) _dropQueuedSeek();
    setState(() {
      _hasArchivedRows = has;
      _archiveEpoch = epoch;
      if (close) _historyOpen = false;
    });
  }

  /// Raises the scrollback reader over the live pane.
  ///
  /// Idempotent by contract: `GhosttyTerminalView.onScrollPastTop` fires once
  /// per clamped scroll step, so a user still pushing at the top calls this on
  /// every one of them.
  void _openHistory() {
    if (_historyOpen || !_frameOwnsPane || !_hasArchivedRows) return;
    if (_presentation.selecting) _returnToLive();
    widget.terminalService.setClipboardForeground(
      this,
      widget.tab.terminalId,
      programCopies: false,
    );
    _presentation.engine.cancelPendingMouseMotion();
    // The card names a link in the live pane and is laid out against a
    // position in it. The reader is about to cover both.
    _pendingHoverUri = null;
    _hoveredLink.value = null;
    // The keyboard is not moved from here: [TerminalHistoryView] takes it on
    // mount — it has to, because the pane behind already holds this scope's
    // focused child and autofocus would never fire — and [_handleEarlyKey]
    // pulls it back if anything steals it while the archive is up. A second
    // request here would only race the reader's own for the same frame.
    final boundary = widget.tab.history.boundary!;
    _historyEndRow = boundary.nextRowId;
    _historyScreen = captureTerminalHistoryScreen(
      _presentation.engine,
      boundary.nextRowId,
    );
    _historyRow.value = math.max(boundary.firstRowId, boundary.nextRowId - 3);
    _readerHasSelection.value = false;
    setState(() => _historyOpen = true);
  }

  /// Dismisses the reader.
  ///
  /// Nothing hands the keyboard back explicitly, here or on the three closes
  /// nobody asked for (an emptied archive, a pane leaving frame mode, a tab
  /// swap): the reader holds the keyboard through a [FocusScope] of its own,
  /// and detaching a scope that has the focus returns it to the child of the
  /// enclosing scope that held it last — the live view. An explicit hand-back
  /// would have to be conditional on the reader actually holding it anyway,
  /// since those three can land while the user is typing in another pane.
  void _closeHistory() {
    if (!_historyOpen) return;
    final restoreKeyboard = _historySoftKeyboardController.isVisible;
    _pendingHoverUri = null;
    _hoveredLink.value = null;
    _dropQueuedSeek();
    _historyRow.value = null;
    setState(() {
      _historyOpen = false;
      _historyScreen = const [];
    });
    _syncClipboardForeground();
    if (restoreKeyboard) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && !_historyOpen) _softKeyboardController.show();
      });
    }
  }

  /// The reader's last-resort dismissal.
  ///
  /// [TerminalHistoryView] answers Escape itself while one of its own nodes
  /// holds the keyboard; this serves the two cases where none does — the
  /// scope focused itself because nothing inside it could, and the pane
  /// behind still holds focus, where [_handleEarlyKey] has already decided to
  /// swallow the key rather than type it into a hidden program. Without this
  /// that swallow would leave Escape doing nothing at all.
  KeyEventResult _handleReaderKey(KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    if (event.logicalKey != LogicalKeyboardKey.escape) {
      return KeyEventResult.ignored;
    }
    _closeHistory();
    return KeyEventResult.handled;
  }

  /// Intercepts the paste chord and Ctrl+C (copy / agent-SIGINT shield)
  /// before Ghostty consumes them as control characters, and encodes the two
  /// things Ghostty's Dart shim drops on the floor: `Alt+<printable>` chords,
  /// and the numpad with NumLock off (see [_numpadKeys]).
  ///
  /// Why an EARLY focus-manager handler and not `Shortcuts` or
  /// `HardwareKeyboard.addHandler`: the focus tree dispatches to the focused
  /// descendant first and Ghostty returns `handled` for these chords, so an
  /// ancestor `Focus` / `Shortcuts` never sees them — and a `HardwareKeyboard`
  /// handler cannot preempt either, because Flutter invokes every one of those
  /// "in order regardless of their return value" and then dispatches to the
  /// focus tree anyway (its `true` only suppresses add-to-app native
  /// propagation). Under that mechanism an intercepted Ctrl+V pasted the
  /// clipboard AND sent `^V`. An early handler returning
  /// [KeyEventResult.handled] is the only one that stops the focus tree.
  ///
  /// Why `writeBytes` not `controller.write`: Ghostty's built-in paste
  /// path passes `sanitizePaste: true`, which silently drops multi-line
  /// or control-char-bearing payloads. Pasting raw bytes preserves them.
  KeyEventResult _handleEarlyKey(KeyEvent event) {
    if (event.logicalKey == LogicalKeyboardKey.shiftLeft ||
        event.logicalKey == LogicalKeyboardKey.shiftRight) {
      final shift = HardwareKeyboard.instance.isShiftPressed;
      if (_shiftScroll != shift) setState(() => _shiftScroll = shift);
    }
    // Ahead of the down/repeat guard: the mirror needs the key-UPs too, or a
    // released modifier stays held here forever.
    if (!_focusScope.hasFocus) return KeyEventResult.ignored;
    _trackHeldModifier(event);
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    if (_presentation.selecting &&
        event.logicalKey == LogicalKeyboardKey.escape) {
      _returnToLive();
      return KeyEventResult.handled;
    }
    if (!_historyOpen &&
        event.logicalKey == LogicalKeyboardKey.pageUp &&
        HardwareKeyboard.instance.isShiftPressed) {
      _openHistory();
      return KeyEventResult.handled;
    }
    final wasBrowsing = _historyOpen;
    if (wasBrowsing) {
      final key = event.logicalKey;
      final modifiers = GhosttyTerminalModifierState.fromHardwareKeyboard();
      if (key == LogicalKeyboardKey.keyC &&
          !modifiers.altPressed &&
          (modifiers.controlPressed || modifiers.metaPressed) &&
          (_historyKey.currentState?.copySelection() ?? false)) {
        return KeyEventResult.handled;
      }
      if (_modifierKeys.contains(key)) return KeyEventResult.ignored;
      if (key == LogicalKeyboardKey.escape && !_readerScope.hasFocus) {
        _closeHistory();
        return KeyEventResult.handled;
      }
      if (key == LogicalKeyboardKey.end ||
          key == LogicalKeyboardKey.home ||
          key == LogicalKeyboardKey.pageUp ||
          key == LogicalKeyboardKey.pageDown ||
          key == LogicalKeyboardKey.arrowUp ||
          key == LogicalKeyboardKey.arrowDown) {
        return _historyKey.currentState?.navigate(event) ??
            KeyEventResult.handled;
      }
      final forwardCopyChord =
          key == LogicalKeyboardKey.keyC &&
          modifiers.controlPressed &&
          modifiers.shiftPressed &&
          !modifiers.altPressed;
      if (!forwardCopyChord &&
          (key == LogicalKeyboardKey.escape ||
              ghosttyTerminalMatchesCopyShortcut(
                key,
                modifiers: modifiers,
                platform: defaultTargetPlatform,
              ) ||
              ghosttyTerminalMatchesSelectAllShortcut(
                key,
                modifiers: modifiers,
                platform: defaultTargetPlatform,
              ))) {
        return KeyEventResult.ignored;
      }
      if (!_hasPhysicalKeyboard &&
          !modifiers.controlPressed &&
          !modifiers.altPressed &&
          !modifiers.metaPressed &&
          ((event.character ?? '').isNotEmpty ||
              key == LogicalKeyboardKey.enter)) {
        return KeyEventResult.ignored;
      }
      _closeHistory();
    }

    final keyboard = HardwareKeyboard.instance;
    final ctrl = _realControl ?? keyboard.isControlPressed;
    final meta = keyboard.isMetaPressed;
    final shift = _realShift ?? keyboard.isShiftPressed;
    // AltGr surfaces as Ctrl+Alt on Windows — the `!ctrl` guards below are what
    // keep AltGr+C (→ ć on some intl layouts) reaching the PTY untouched.
    final alt = keyboard.isAltPressed;
    if (event.logicalKey == LogicalKeyboardKey.keyC &&
        meta &&
        !alt &&
        _hasSelection) {
      _copySelectionAndClear();
      return KeyEventResult.handled;
    }

    // The paste chord per platform, matching what each one's terminals use:
    // Cmd+V on macOS/iOS, Ctrl+V on Windows, Ctrl+Shift+V on Linux (GNOME
    // Terminal / Konsole / Ghostty). Linux must leave BARE Ctrl+V to the PTY —
    // agent CLIs bind it themselves, and Claude Code's paste-image shortcut is
    // ctrl+v on every platform except Windows/WSL, where it is alt+v (which
    // the meta-chord branch below now delivers). Shift+Insert is intercepted
    // alongside so every paste chord takes the non-lossy `writeBytes` path
    // rather than Ghostty's `sanitizePaste`.
    final pasteModifier = switch (defaultTargetPlatform) {
      // iPadOS keyboards paste with Cmd+V exactly as macOS does, and Ghostty's
      // own matcher only recognizes Cmd+V on macOS — so without iOS here, an
      // iPad's paste chord reaches nothing at all.
      TargetPlatform.macOS || TargetPlatform.iOS => meta,
      TargetPlatform.linux => ctrl && shift,
      _ => ctrl,
    };
    final isPasteChord =
        (event.logicalKey == LogicalKeyboardKey.keyV && pasteModifier) ||
        (event.logicalKey == LogicalKeyboardKey.insert &&
            shift &&
            defaultTargetPlatform != TargetPlatform.macOS);

    if (isPasteChord && !alt) {
      // The mirror's "real" reading is spent the moment it disambiguates one
      // chord. An injected paste (Win+V clipboard history) has no physical
      // key behind its Ctrl-down, so no real key-up ever follows to clear
      // `_realModifierState` — left set, it would misread every later bare
      // C/V in this focus session as still Ctrl-held (swallowing C as
      // agent-SIGINT, re-pasting on V) until the terminal lost and regained
      // focus. Clearing here hands later events back to `HardwareKeyboard`,
      // which has by then resynced correctly.
      _realModifierState.clear();
      // Auto-repeat is swallowed, not acted on. A held chord repeats ~30x/s;
      // each repeat would re-read the clipboard (on Windows, re-synthesizing a
      // multi-megabyte PNG from CF_DIB per repeat) and then lose the uploader's
      // single-flight race. Still `handled`: returning `ignored` would hand
      // Ghostty a `^V`.
      if (event is KeyRepeatEvent) return KeyEventResult.handled;
      // Detached, not a bare `.then`: a clipboard read can reject (no clipboard
      // owner on a headless/Wayland session), and from this callback the
      // discarded future would land on `PlatformDispatcher.onError` as a fatal.
      detached('TerminalView', 'clipboard paste failed', _paste);
      // Consume unconditionally, before knowing WHAT is on the clipboard: the
      // decision needs an async read and this must answer now, so the whole
      // image-or-text choice moves inside `_paste`. Letting the chord through
      // to decide later would hand Ghostty a `^V` alongside whatever we then
      // pasted ourselves.
      return KeyEventResult.handled;
    }

    // Ctrl+C (Ctrl-gated on every platform; Cmd+C stays with Ghostty's
    // native copy on macOS):
    //   selection → copy, clear it + swallow (Windows Terminal-style)
    //   no selection, agent running → swallow (don't SIGINT the agent)
    //   otherwise → fall through so the PTY gets ^C
    if (event.logicalKey == LogicalKeyboardKey.keyC && ctrl && !alt) {
      // Same one-shot spend as the paste chord above — see its comment.
      _realModifierState.clear();
      if (_hasSelection) {
        _copySelectionAndClear();
        return KeyEventResult.handled;
      }
      final agentRunning =
          widget.tab.isAgent &&
          widget.tab.sessionState != TerminalSessionState.exited;
      if (agentRunning && !shift) return KeyEventResult.handled;
      if (shift) {
        if (_presentation.selecting) _returnToLive();
        _presentation.engine.sendKey(
          key: GhosttyKey.GHOSTTY_KEY_C,
          action: GhosttyKeyAction.GHOSTTY_KEY_ACTION_PRESS,
          mods: GhosttyModsMask.ctrl | GhosttyModsMask.shift,
          utf8Text: 'C',
          unshiftedCodepoint: 0x63,
        );
        return KeyEventResult.handled;
      }
    }

    if (_presentation.selecting && !_modifierKeys.contains(event.logicalKey)) {
      _returnToLive();
    }

    // A numpad key the platform gave no character for — NumLock is off, so the
    // key means Home/End/arrows/PageUp/PageDown/Insert/Delete. Ghostty's shim
    // resolves it to no key enum and no printable text, so without this the
    // whole numpad is dead in that mode. Excluded under Ctrl/Alt/Meta: those
    // chords are Ghostty's (or the branches above) to encode.
    if (!ctrl && !alt && !meta && (event.character ?? '').isEmpty) {
      final numpad = _numpadKeys[event.logicalKey];
      if (numpad != null) {
        final sent = _presentation.engine.sendKey(
          key: numpad,
          action: event is KeyRepeatEvent
              ? GhosttyKeyAction.GHOSTTY_KEY_ACTION_REPEAT
              : GhosttyKeyAction.GHOSTTY_KEY_ACTION_PRESS,
          mods: shift ? GhosttyModsMask.shift : 0,
        );
        if (sent) return KeyEventResult.handled;
      }
    }

    // Alt+<printable> as an ESC-prefixed chord ("meta sends escape", DEC 1036).
    // Ghostty's engine encodes these correctly, but its Dart shim never hands
    // them over: `ghosttyTerminalLogicalKeyMap` holds only special keys, so a
    // letter resolves to no key enum, and both fallbacks (printable text,
    // control char) bail out the moment Alt is down — the chord reaches the PTY
    // as nothing at all. That silently costs every alt binding an agent CLI
    // has, including Claude Code's alt+v paste-image on Windows.
    //
    // Special keys are excluded via the same map, because Alt+Enter and friends
    // DO reach the engine and are already encoded there; re-encoding them here
    // would double up. Only Windows and Linux opt in: Option+<letter> composes
    // real characters on macOS AND iPadOS (√, ç) — which is why Ghostty's own
    // `macos-option-as-alt` defaults to off — and on Android the Alt layer and
    // the IME already own those keys, so encoding here would double-type them.
    final altChordPlatform =
        defaultTargetPlatform == TargetPlatform.windows ||
        defaultTargetPlatform == TargetPlatform.linux;
    if (alt && !ctrl && !meta && altChordPlatform) {
      final chord = _altChordText(event, shift: shift);
      if (chord != null) {
        _presentation.engine.writeBytes([0x1B, ...utf8.encode(chord)]);
        return KeyEventResult.handled;
      }
    }

    if (wasBrowsing) {
      final modifiers = GhosttyTerminalModifierState.fromHardwareKeyboard();
      final key = ghosttyTerminalLogicalKey(event.logicalKey);
      if (key != null) {
        _presentation.engine.sendKey(
          key: key,
          mods: modifiers.ghosttyMask,
          action: event is KeyRepeatEvent
              ? GhosttyKeyAction.GHOSTTY_KEY_ACTION_REPEAT
              : GhosttyKeyAction.GHOSTTY_KEY_ACTION_PRESS,
        );
      } else {
        final text = ghosttyTerminalPrintableText(event, modifiers: modifiers);
        final control = ghosttyTerminalControlText(event, modifiers: modifiers);
        final value = text.isNotEmpty ? text : control;
        if (value != null && value.isNotEmpty) {
          _presentation.engine.write(value);
        }
      }
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  /// Folds one key event into [_realModifierState]. See that field for why a
  /// synthesized event is not evidence of anything.
  void _trackHeldModifier(KeyEvent event) {
    if (event.synthesized) return;
    if (!_modifierKeys.contains(event.logicalKey)) return;
    _realModifierState[event.logicalKey] = event is! KeyUpEvent;
  }

  /// Whether any of [keys] is really held, or null when no real event has been
  /// seen for any of them — see [_realModifierState].
  bool? _realState(List<LogicalKeyboardKey> keys) {
    var seen = false;
    for (final key in keys) {
      final down = _realModifierState[key];
      if (down == true) return true;
      if (down != null) seen = true;
    }
    return seen ? false : null;
  }

  bool? get _realControl => _realState(const [
    LogicalKeyboardKey.control,
    LogicalKeyboardKey.controlLeft,
    LogicalKeyboardKey.controlRight,
  ]);

  bool? get _realShift => _realState(const [
    LogicalKeyboardKey.shift,
    LogicalKeyboardKey.shiftLeft,
    LogicalKeyboardKey.shiftRight,
  ]);

  /// Local agents can read their own clipboard; remote ones need the bytes
  /// staged in their checkout before a path in the prompt is useful.
  Future<void> _paste() async {
    if (_presentation.selecting) _returnToLive();
    final terminalService = widget.terminalService;
    final terminalId = widget.tab.terminalId;
    bool isCurrentTerminal() =>
        mounted &&
        identical(widget.terminalService, terminalService) &&
        widget.tab.terminalId == terminalId;

    if (terminalService.session.mode == ProjectSessionMode.relay) {
      final readFiles = widget.readFiles;
      final readImage = widget.readImage;
      final uploader = _createUploader(
        fixedTarget: UploadTarget(
          _container,
          terminalService.session.projectId,
          terminalService.checkoutId,
        ),
        fixedTerminalId: terminalId,
        toaster: AppToaster.maybeOf(context),
      );
      try {
        final files = await readFiles();
        final image = files.isEmpty ? await readImage() : null;
        // Text paste must remain available while an attachment is uploading.
        if (files.isNotEmpty || image != null) {
          await uploader.exclusive(() async {
            if (isCurrentTerminal()) {
              if (_historyOpen) _closeHistory();
              if (_presentation.selecting) _returnToLive();
            }
            if (files.isNotEmpty) {
              await attachClipboardFiles(
                files: files,
                attach: uploader.attach,
                onError: uploader.onError,
              );
            } else if (image != null) {
              await uploader.attach(
                bytes: image.bytes,
                fileName: image.fileName,
                mimeType: image.mimeType,
              );
            }
          });
          return;
        }
      } catch (_) {
        uploader.onError('Could not read files from the clipboard');
        return;
      } finally {
        uploader.dispose();
      }
    }
    if (!isCurrentTerminal()) return;
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    if (!isCurrentTerminal()) return;
    // Same gap as the image branch, one await later: this one would write the
    // clipboard straight into a prompt the archive is covering.
    if (_historyOpen) _closeHistory();
    final text = data?.text;
    if (text == null || text.isEmpty) return;
    final engine = _presentation.engine;
    var paste = _sanitizePaste(text);
    if (engine.terminal.getMode(VtModes.bracketedPaste)) {
      // Raw multiline reads can overwrite earlier chunks in Claude Code's
      // input handler. Frame the entire paste only when the guest opted in.
      // An embedded ESC could otherwise terminate that framing early.
      paste = paste.replaceAll('\x1b', '');
      paste = '\x1b[200~$paste\x1b[201~';
    }
    engine.writeBytes(utf8.encode(paste));
  }

  /// Text an Alt-modified key should carry after the ESC prefix, or null when
  /// the key has no single-character form (modifiers, F-keys) or is a special
  /// key the Ghostty engine already encodes itself.
  ///
  /// Prefers the platform-reported character so shifted symbols land as typed
  /// (Alt+Shift+1 → `!`), and falls back to the key label for layouts that omit
  /// character metadata under Alt.
  ///
  /// Deliberately ASCII-only. Every binding this exists for (agent CLI alt
  /// chords, `meta sends escape` readline words) is ASCII, while a non-ASCII
  /// character under Alt is the signature of a composed AltGr glyph on a layout
  /// where the platform reports AltGr as a bare right-Alt rather than Ctrl+Alt
  /// — emitting `ESC €` for a plain `€` would corrupt the input. Control
  /// characters are rejected for the same reason: a character-bearing Enter or
  /// Tab would otherwise be encoded twice.
  String? _altChordText(KeyEvent event, {required bool shift}) {
    if (ghosttyTerminalLogicalKey(event.logicalKey) != null) return null;

    final character = event.character ?? '';
    if (character.isNotEmpty) {
      // The platform already resolved this chord to text, so the label fallback
      // must not second-guess it: a composed glyph rejected here has to stay
      // un-intercepted, not be re-derived as the bare key it was typed on.
      if (character.runes.length != 1) return null;
      final code = character.runes.first;
      return (code >= 0x20 && code < 0x7F) ? character : null;
    }

    final label = event.logicalKey.keyLabel;
    if (label.runes.length != 1) return null;
    final code = label.runes.first;
    if (code < 0x20 || code >= 0x7F) return null;
    if (!shift) return label.toLowerCase();
    // Under Shift the label is the UNSHIFTED key, so only letters (whose label
    // is already the shifted form) can be answered from it. Guessing `1` for
    // Alt+Shift+1 would send the wrong byte; sending nothing at least leaves
    // the chord inert rather than corrupting the agent's input.
    final isLetter = code >= 0x41 && code <= 0x5A;
    return isLetter ? label : null;
  }

  /// Normalizes clipboard text for terminal injection.
  ///
  /// 1. Convert all line endings to CR (`\r`). Terminals receive CR as
  ///    "Enter" — pasting `\n` to most shells does nothing, while CR
  ///    submits each line correctly.
  /// 2. Strip the trailing CR. Without this, copying "git status" from a
  ///    web page (which often appends `\r\n`) auto-executes on paste.
  ///    The user can press Enter explicitly if they want it submitted.
  String _sanitizePaste(String text) {
    final normalized = text.replaceAll('\r\n', '\r').replaceAll('\n', '\r');
    return normalized.endsWith('\r')
        ? normalized.substring(0, normalized.length - 1)
        : normalized;
  }

  /// Routed through [sendCaptureToAgent] rather than resolving a terminal
  /// service and sending by hand: that helper is the one place in the app
  /// that already gets this right — it resolves the FOCUSED checkout fresh
  /// (never a service captured before the dialog's indefinite wait, which a
  /// reconnect or LRU evict in that window can make stale), tells the user
  /// honestly when nothing was connected to send to instead of claiming
  /// success regardless, and routes a chat-mode session to the composer
  /// instead of a terminal that doesn't exist for it. Hand-rolling that logic
  /// here a second time is exactly how the two copies drift.
  Future<void> _onSendToAgent() async {
    final text = _selectedText;
    if (text == null || text.isEmpty) return;

    final sourceLabel = '[from terminal: ${widget.tab.name}]';
    final message = await showSendToAgentComment(
      context: context,
      selectedText: text,
      sourceLabel: sourceLabel,
      anchorLink: _sendToAgentLink,
    );

    if (message == null || !mounted) return;
    final sent = await sendCaptureToAgent(
      context: context,
      container: ref.container,
      text: message,
    );
    if (!sent || !mounted) return;
    setState(() {
      _selectedText = null;
      _selectedAnchors = null;
    });
  }

  @override
  Widget build(BuildContext context) {
    // Outermost and unconditional: every branch of the pane sits at the same
    // depth below the scope, so the terminal view is never re-parented when
    // the pane hides or shows. The pane is built with this State's own
    // context so its ref.watch calls run in the consumer element's build (a
    // Builder would make Riverpod drop and re-open every subscription on each
    // rebuild). That context is ABOVE the scope: Carbon chrome must be its
    // own widget class or sit under a Builder, never read CarbonTheme here.
    return AbCarbonScope(child: _buildPane(context));
  }

  Widget _buildPane(BuildContext context) {
    final lifecycle = ref.watch(appLifecycleStateProvider);
    // An inactive desktop window is still visible beside the focused app.
    final visible =
        DisplayVisibilityScope.of(context) &&
        (lifecycle == AppLifecycleState.resumed ||
            lifecycle == AppLifecycleState.inactive);
    _syncDisplay(visible);
    if (!visible) return const SizedBox.shrink();
    final isExited = widget.tab.sessionState == TerminalSessionState.exited;
    final showStoppedView =
        !widget.tab.isAgent && isExited && widget.tab.replaceEpoch.value == 0;

    // Read by terminalId, never held in State: one of this widget's mount
    // sites (the setup banner) is unkeyed and reuses this State across
    // terminal swaps, so a value cached here would show the previous
    // terminal's chrome for one frame after every swap.
    final hydration = ref.watch(
      terminalStateProvider.select(
        (s) => s.value?.hydration[widget.tab.terminalId],
      ),
    );
    final inputPaused = ref.watch(
      terminalStateProvider.select((s) => s.value?.inputPaused ?? false),
    );
    final chrome = hydration == null ? null : _chromeFor(hydration);

    return Column(
      children: [
        // Fixed height and in flow like the take-control strip: a height that
        // changes while driving would send a resize for what is only chrome.
        if (!showStoppedView && !widget.tab.isAgent && isExited)
          _ProcessExitedRow(
            onStart: () =>
                widget.terminalService.requestStart(widget.tab.terminalId),
          ),
        // Stopped state: centered start button; running: terminal view
        Expanded(
          child: showStoppedView
              ? _buildStoppedView()
              : Stack(
                  fit: StackFit.expand,
                  children: [
                    _buildTerminal(context, dim: chrome?.dim ?? false),
                    // Attachment transitions must not resize the guest's grid.
                    // The attach chrome hangs below the strip rather than
                    // under it: a phone's upload runs through exactly the
                    // reconnect the strip announces.
                    Positioned(
                      top: 0,
                      left: 0,
                      right: 0,
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          _buildHydrationStrip(hydration, inputPaused),
                          Align(
                            alignment: Alignment.topLeft,
                            child: _buildAttachChrome(),
                          ),
                        ],
                      ),
                    ),
                    if (_composeOpen && !_hasPhysicalKeyboard)
                      _buildComposeBox(),
                  ],
                ),
        ),

        // Keeping this row mounted preserves terminal geometry while browsing.
        if (!_hasPhysicalKeyboard && !showStoppedView)
          ValueListenableBuilder<AttachProgress?>(
            valueListenable: _board,
            builder: (context, attach, _) =>
                ValueListenableBuilder<PendingTerminalImage?>(
                  valueListenable: _pending,
                  builder: (context, pending, _) =>
                      _buildQuickActions(attach != null || pending != null),
                ),
          ),
      ],
    );
  }

  /// Top-LEFT, deliberately: the selection toolbar owns top-right and both can
  /// be live at once, while the bottom edge is where the prompt — and the path
  /// this types into it — lands.
  Widget _buildAttachChrome() {
    final showAttachButton =
        !widget.isAgentSurface && _hasPhysicalKeyboard && _canAttachFromMenu;
    return ListenableBuilder(
      listenable: Listenable.merge([_board, _pending]),
      builder: (context, _) {
        final attach = _board.value;
        final pending = _pending.value;
        if (!showAttachButton && attach == null && pending == null) {
          return const SizedBox.shrink();
        }
        return Padding(
          padding: const EdgeInsets.all(CarbonSpacing.spacing03),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // In this overlay, not the column holding the terminal: a card
              // that took layout space would resize the PTY under the agent.
              if (pending != null) ...[
                TerminalPendingImageCard(
                  image: pending,
                  onInsert: () => detached(
                    'TerminalView',
                    'insert pending image failed',
                    _insertPending,
                  ),
                  onEdit: () => detached(
                    'TerminalView',
                    'edit pending image failed',
                    _editPending,
                  ),
                  onDiscard: () => _attachBoard.clearPending(_boardKey),
                ),
                if (showAttachButton || attach != null)
                  const SizedBox(height: CarbonSpacing.spacing03),
              ],
              if (showAttachButton)
                TerminalAttachOverlayButton(
                  onAttach: _pickAndUpload,
                  pick: pickUploadFile,
                  onPicked: (picked) =>
                      _dropAttach(bytes: picked.bytes, fileName: picked.name),
                  busy: attach != null || pending != null,
                  onError: (m) {
                    if (mounted) {
                      showAppToast(context, m, kind: ToastKind.error);
                    }
                  },
                ),
              if (attach != null) ...[
                if (showAttachButton) const SizedBox(height: CarbonSpacing.spacing03),
                TerminalUploadStrip(progress: attach),
              ],
            ],
          ),
        );
      },
    );
  }

  /// One authoritative mapping from a terminal's hydration record to its pane
  /// chrome, expressed as an exhaustive switch over [TerminalAttachStage] so a
  /// stage added later fails to compile here rather than silently falling
  /// through to whatever the last arm happened to render.
  ///
  /// `refreshing` and `painted` both render nothing: the screen is real and
  /// current, and a strip there would fire on every re-establishment and every
  /// mobile focus resume — training the user to ignore it.
  ({
    String? label,
    bool inFlight,
    int? startedAtMs,
    bool retry,
    bool dim,
  })
  _chromeFor(TerminalHydration hydration) => switch (hydration.stage) {
    TerminalAttachStage.unavailable => (
      label: 'Terminal no longer available',
      inFlight: false,
      startedAtMs: null,
      retry: false,
      dim: false,
    ),
    // The frame protocol's own text, when it sent one, beats the generic
    // label -- legacy's `hydration.message` is always null (see its own doc
    // comment), so this is inert there and the pre-existing generic copy is
    // unchanged for every legacy failure.
    TerminalAttachStage.failed => (
      label: hydration.message ?? "couldn't load this terminal",
      inFlight: false,
      startedAtMs: null,
      retry: true,
      dim: true,
    ),
    TerminalAttachStage.cold || TerminalAttachStage.awaitingScreen => (
      label: 'attaching to terminal',
      inFlight: true,
      startedAtMs: hydration.requestedAtMs,
      retry: false,
      dim: true,
    ),
    TerminalAttachStage.refreshing || TerminalAttachStage.painted => (
      label: null,
      inFlight: false,
      startedAtMs: null,
      retry: false,
      dim: false,
    ),
    // Lifecycle, not failure -- the pane's last painted frame IS its true
    // final state, so this never dims the screen and offers no Retry (there
    // is nothing left to retry: the run is over, not stuck).
    TerminalAttachStage.ended => (
      label: hydration.message ?? 'this session has ended',
      inFlight: false,
      startedAtMs: null,
      retry: false,
      dim: false,
    ),
  };

  /// `inputPaused` wins over the stage's own copy — a transport that cannot
  /// carry a keystroke is worth saying regardless of what the screen pull is
  /// doing. A missing hydration entry (the state before this terminal's first
  /// `_setState`, or an unkeyed mount reusing this State mid-swap) is routine,
  /// not exceptional, and renders nothing.
  Widget _buildHydrationStrip(TerminalHydration? hydration, bool inputPaused) {
    if (inputPaused) {
      return const TerminalHydrationStrip(
        label: 'reconnecting — input paused',
        inFlight: true,
      );
    }
    if (hydration == null) return const SizedBox.shrink();
    final chrome = _chromeFor(hydration);
    final label = chrome.label;
    if (label == null) return const SizedBox.shrink();
    return TerminalHydrationStrip(
      label: label,
      inFlight: chrome.inFlight,
      startedAtMs: chrome.startedAtMs,
      onRetry: chrome.retry
          ? () => widget.terminalService.retryAttach(widget.tab.terminalId)
          : null,
    );
  }

  /// WCAG AA floor for terminal text. Render-time only — the painted
  /// foreground is nudged per-cell against that cell's background; the palette
  /// itself (and what the PTY/agent sees) is untouched.
  ///
  /// `ansi_palette.dart` already clears this against every shipped preset
  /// background, so on the default background the floor is nearly inert. It
  /// stays because a static palette cannot cover what remains: cells whose
  /// background the TUI painted itself, 256-color and truecolor output that
  /// bypasses the 16 entries entirely, ANSI 0 used as a foreground, and custom
  /// presets with a mid-tone background.
  static const double _minContrastRatio = 4.5;

  /// Must equal GhosttyTerminalView's own default padding total per axis
  /// (`EdgeInsets.all(8)` → 16px). Subtracted from the viewport before deriving
  /// native cols/rows, and added back when sizing the non-driver authoritative
  /// grid — both rely on this matching what the engine's `_syncGrid` subtracts.
  /// If the package's default padding changes, this drifts silently and the
  /// non-driver grid mismatches the driver again. Keep in lockstep with
  /// `GhosttyTerminalView`'s default `padding`.
  static const double _hPad = CarbonSpacing.spacing03 * 2;

  Widget _buildTerminal(BuildContext context, {required bool dim}) {
    final agentTab = ref.watch(agentTerminalProvider);
    // The reader is a full-bleed opaque layer, so an affordance built under it
    // is painted underneath and untappable — an offer the user cannot take.
    // Each one's own state survives (the engine keeps the selection, the
    // uploader keeps its progress), so closing the reader brings them all
    // straight back.
    final showPaneChrome = !_historyOpen;
    final showSendButton = _hasSelection && agentTab != null && showPaneChrome;
    final myClientId = ref.watch(clientIdProvider).value;

    final tab = widget.tab;
    // Bootstrap an unowned terminal; once owned, only the explicit control
    // transfers sizing authority. Focus and input remain independent.
    final amDriver = tab.driverClientId == null
        ? true
        : tab.driverClientId == myClientId;

    // Persisted zoom × live pinch factor, clamped so an in-flight gesture
    // can't momentarily exceed the range the commit will clamp to anyway.
    final persistedZoom = ref.watch(
      appSettingsServiceProvider.select((s) => s.terminalZoom),
    );
    final effectiveZoom = (persistedZoom * _liveZoomFactor).clamp(
      AppSettingsService.minTerminalZoom,
      AppSettingsService.maxTerminalZoom,
    );

    // Scale with the app's UI Size setting (injected as a MediaQuery
    // textScaler): the view lays out its own TextPainters, so the ambient
    // scaler never reaches them — pre-scale the size instead. `_hPad` is
    // deliberately font-independent and must not scale with this.
    final terminalFontSize =
        MediaQuery.textScalerOf(context).scale(AbTokens.terminalBaseFont) *
        effectiveZoom;

    // One local feeds both the measurement and the view, so the two are
    // structurally incapable of disagreeing on the weight the cell was sized at.
    final terminalFontWeight = AbTokens.bumpedWeight(
      FontWeight.w400,
      terminalFontSize,
    );
    // Hoisted for the same reason: the scrollback reader renders through its
    // own engine, and type that is derived twice is type that can disagree —
    // scrolling up would then change how the terminal looks.
    final terminalBoldFontWeight = AbTokens.bumpedWeight(
      FontWeight.w700,
      terminalFontSize,
    );
    final dpr = MediaQuery.devicePixelRatioOf(context);
    // Prefer what the view actually reported, but only while it still describes
    // these inputs; otherwise measure the cell ourselves so this frame's grid is
    // already right rather than corrected one frame later.
    final cell =
        _reportedCellMatching(terminalFontSize, terminalFontWeight, dpr) ??
        _measureCellCached(terminalFontSize, terminalFontWeight, dpr);

    final optInColors = watchTerminalOptInColors(ref, context);
    // Resolved below the scope, where CarbonTheme is the real one; this
    // method's own context sits above it. Nothing inside may ref.watch.
    return TerminalColorsBuilder(
      optIn: optInColors,
      builder: (_, colors) {
        final terminalView = GhosttyTerminalView(
          interactionPolicy: _shiftScroll || _presentation.selecting
              ? GhosttyTerminalInteractionPolicy.selectionFirst
              : GhosttyTerminalInteractionPolicy.auto,
          key: _viewKey,
          controller: _presentation.engine,
          touchDragBehavior: _touchSelection
              ? GhosttyTerminalTouchDragBehavior.selection
              : GhosttyTerminalTouchDragBehavior.scroll,
          showSelectionContextMenu: false,
          autofocus: true,
          focusNode: _liveFocusNode,
          // Mobile: taps scroll/read; the IME comes only from the Keyboard
          // quick-action. Desktop has no IME bridge, so `true` is a no-op there.
          showKeyboardOnInteraction: _hasPhysicalKeyboard,
          softKeyboardController: _softKeyboardController,
          selectionController: _selectionController,
          onCopySelection: _onEngineCopy,
          fontSize: terminalFontSize,
          // The bundled mono face, so the cell grid measures identically on every
          // platform. Never hardcode a family here: an earlier 'Cascadia Mono'
          // literal silently fell back on macOS — where it isn't installed — to a
          // non-mono face, and the grid measured against the wrong advance.
          fontFamily: AbTokens.fontMono,
          fontFamilyFallback: AbTokens.fontMonoFallbacks,
          // The low-DPI weight bump reaches chrome through monoStyle/sansStyle,
          // but the view paints via its own TextPainters — so it has to be handed
          // in explicitly or the terminal, the surface that matters most here,
          // stays thin on exactly the displays the bump exists for.
          fontWeight: terminalFontWeight,
          boldFontWeight: terminalBoldFontWeight,
          // Center the sub-cell remainder on all four sides so the
          // leftover-padding strip doesn't accumulate asymmetrically
          // (otherwise a TUI whose bg differs from the terminal ground — e.g.
          // opencode's #0a0a0a — shows a visible strip on the right/bottom only).
          cellAlignment: Alignment.center,
          cursorColor: colors.cursor,
          unfocusedCursorColor: colors.unfocusedCursor,
          // Cached frames carry a guest cursor, but cannot yet accept typing.
          showCursor: widget.terminalService.canSendInput(tab.terminalId),
          backgroundColor: colors.background,
          // Palette + foreground picked for the resolved background (see
          // ansi_palette.dart for the tuning). The view pushes them into the
          // Ghostty engine so the native `renderState` path resolves ANSI/256
          // colors against them, AND the formatter path (scrollback fallback)
          // reads the same palette — keeping both paths in sync.
          renderer: GhosttyTerminalRendererMode.renderState,
          foregroundColor: colors.foreground,
          palette: colors.palette,
          // Override Ghostty's hardcoded blues so selection and hyperlinks match
          // the rest of the system.
          selectionColor: colors.selection,
          hyperlinkColor: colors.hyperlink,
          onOpenHyperlink: _openHyperlink,
          onHyperlinkHover: _onHyperlinkHover,
          isQuietHyperlink: isDetectedTerminalLink,
          showHeader: false,
          showFocusRing: false,
          // In frame mode the agent's VT is authoritative and the engine holds
          // exactly ONE screen, so the track can never move and the wheel can
          // never scroll it — a control that promises something the pane cannot
          // do. The rows that left the screen are reached through
          // [TerminalHistoryView] instead, which is what the gesture below opens.
          showVerticalScrollbar: !_frameOwnsPane,
          // Thin terminal-native scrollbar; track stays transparent to avoid a
          // chunky gutter.
          scrollbarThickness: CarbonSpacing.spacing02 + CarbonSpacing.spacing01,
          scrollbarThumbColor: colors.scrollbarThumb,
          scrollbarTrackColor: const Color(0x00000000),
          minimumContrastRatio: _minContrastRatio,
          onCellMetricsChanged: (charWidth, linePixels) {
            // Compare-then-setState: the grid width and `_maybeSendResize`'s
            // cols/rows are derived from these during build, so a bare assignment
            // would leave both computing on stale metrics with no corrective
            // rebuild. Stamped with the inputs this report was measured for — the
            // callback is captured per build, so they are the view's own.
            if (!mounted) return;
            final next = (
              fontSize: terminalFontSize,
              fontWeight: terminalFontWeight,
              devicePixelRatio: dpr,
              charWidth: charWidth,
              linePixels: linePixels,
            );
            if (_reportedCell == next) return;
            setState(() => _reportedCell = next);
          },
          onSelectionContentChanged: (content) {
            final anchors = content?.selection;
            if (anchors == null) {
              // The view holds nothing, so nothing it offers next can be a
              // re-offer: disarm. Otherwise the frame's own clear would leave the
              // refusal armed for good, and a user deliberately re-selecting the
              // same region -- to copy what the frame actually wrote there --
              // would be refused a selection they genuinely made.
              if (_selectedText == null &&
                  _selectedAnchors == null &&
                  _invalidatedAnchors == null) {
                return;
              }
              setState(() {
                _selectedText = null;
                _selectedAnchors = null;
                _invalidatedAnchors = null;
              });
              return;
            }
            // A re-offer of the anchors a frame invalidated, resolved against
            // glyphs the user never selected -- see [_invalidatedAnchors].
            if (anchors == _invalidatedAnchors) return;
            final text = content?.text;
            if (text == _selectedText && anchors == _selectedAnchors) return;
            _selectionGeneration++;
            setState(() {
              _selectedText = text;
              _selectedAnchors = anchors;
              _invalidatedAnchors = null;
            });
          },
          // A scroll clamped at the top means the user wanted more transcript than
          // this engine holds. In frame mode that is never the end of the
          // transcript, only the end of the one screen frame mode leaves resident
          // — so the gesture keeps going into the archive. [_openHistory] is what
          // holds the frame-mode and has-an-archive conditions, and is idempotent
          // because this fires once per clamped step while the user keeps pushing.
          onScrollPastTop: _openHistory,
          scrollPhysics: terminalScrollPhysics,
          onZoomUpdate: _onZoomUpdate,
          onZoomEnd: _onZoomEnd,
        );

        // ColoredBox underlay paints the terminal background across the full widget bounds.
        // Ghostty v0.1.3 has a first-paint quirk where its own backgroundColor
        // only covers the computed content rect, leaving the surrounding widget
        // area unpainted until a resize forces a full repaint. The underlay
        // hides this.
        return Listener(
          behavior: HitTestBehavior.translucent,
          onPointerDown: _onSelectionPointerDown,
          onPointerUp: _onSelectionPointerUp,
          onPointerSignal: (event) {
            if (!_historyOpen &&
                event is PointerScrollEvent &&
                event.scrollDelta.dy < 0 &&
                HardwareKeyboard.instance.isShiftPressed) {
              GestureBinding.instance.pointerSignalResolver.register(
                event,
                (_) => _openHistory(),
              );
            }
          },
          child: TerminalDropTarget(
            accepting: true,
            attach: _dropAttach,
            onError: (m) {
              if (mounted) showAppToast(context, m, kind: ToastKind.error);
            },
            child: ColoredBox(
              color: colors.background,
              child: FocusScope(
                node: _focusScope,
                child: Stack(
                  children: [
                    // Wraps the terminal, not the whole subtree: this is the
                    // Stack's only non-positioned child, so it shares the Stack's
                    // origin — which is the space the preview's anchor is read in.
                    // Non-opaque so it joins the hit path above the view's own
                    // MouseRegion without taking anything from it.
                    MouseRegion(
                      opaque: false,
                      onHover: _onHoverPosition,
                      // The view's own exit report cannot be relied on alone: a
                      // MouseRegion unmounted while hovered never fires onExit, and
                      // the branches below swap widget types under the pointer
                      // (grid-freeze vs letterbox), so a card can
                      // outlive the terminal that reported it. This is the one
                      // handler that survives those swaps.
                      onExit: (_) {
                        _pendingHoverUri = null;
                        _hoveredLink.value = null;
                      },
                      child: LayoutBuilder(
                        builder: (context, constraints) {
                          _maybeSendResize(
                            tab.terminalId,
                            constraints,
                            amDriver,
                            tab.driverClientId,
                            sizeEpoch: tab.sizeEpoch,
                            charWidth: cell.charWidth,
                            lineHeightPx: cell.linePixels,
                          );

                          // Both viewers paint the frame's grid. Driver arbitration
                          // still derives PTY resize requests from the local viewport.
                          final authWidth = gridExtentFor(
                            cells: _presentation.cols,
                            metric: cell.charWidth,
                            padding: _hPad,
                          );
                          final authHeight = gridExtentFor(
                            cells: _presentation.rows,
                            metric: cell.linePixels,
                            padding: _hPad,
                          );
                          // `scaleDown` rather than a scroll view on the overflowing
                          // axis: `GhosttyTerminalView` owns a ScrollController and
                          // vertical drag handlers for its own scrollback, so a
                          // vertical scroll view wrapped around it loses every drag to
                          // the inner scrollable and the rows it exists to reveal
                          // become unreachable. Scaling keeps the whole driver screen
                          // visible with no gesture to arbitrate, and never enlarges —
                          // so the fits case is a plain centred letterbox on both axes.
                          final authoritativeView = FittedBox(
                            fit: BoxFit.scaleDown,
                            alignment: Alignment.center,
                            child: SizedBox(
                              width: authWidth,
                              height: authHeight,
                              // A phone viewing a desktop-driven terminal is the
                              // non-driver arm by default — exactly the surface
                              // this de-emphasis targets, so it cannot be skipped
                              // here even though the driver arm above covers it too.
                              child: dim
                                  ? Opacity(
                                      opacity: _staleFrameOpacity,
                                      child: terminalView,
                                    )
                                  : terminalView,
                            ),
                          );
                          if (amDriver) {
                            return _TerminalGridFreeze(
                              onMoving: _onRenderSizeMoving,
                              onSettled: _onRenderSizeSettled,
                              child: authoritativeView,
                            );
                          }
                          if (_historyOpen ||
                              tab.sessionState != TerminalSessionState.running) {
                            return authoritativeView;
                          }
                          // Its own strip under the grid rather than an overlay:
                          // floated over the pane it covered the output it exists
                          // to let the user read. Laid out inside this builder, so
                          // the takeover grid above is still measured against the
                          // full pane — the size this device claims is the size it
                          // will have once the strip is gone.
                          return Column(
                            children: [
                              Expanded(child: authoritativeView),
                              _TakeControlStrip(
                                busy: _takeoverTimer != null,
                                onTap:
                                    _takeoverTimer == null &&
                                        widget
                                            .terminalService
                                            .session
                                            .transport
                                            .isEstablished &&
                                        myClientId != null
                                    ? _takeControl
                                    : null,
                              ),
                            ],
                          );
                        },
                      ),
                    ),
                    // One toolbar for every live-pane selection, mouse or touch:
                    // a touch user has no Ctrl+C or any-key exit, and a mouse user
                    // gets the same named actions. The explicit touch Select text
                    // is a frozen mode that shows it before anything is selected
                    // ([_onSelectionPointerUp]).
                    if (!_historyOpen &&
                        (_hasSelection ||
                            (_presentation.selecting && _touchSelection)))
                      _SelectionToolbar(
                        link: _sendToAgentLink,
                        clearsRail:
                            _hasArchivedRows && widget.tab.history.boundary != null,
                        canCopy: _hasSelection,
                        canSend: showSendButton,
                        onCopy: _copySelectionAndClear,
                        onSend: () => detached(
                          'TerminalView',
                          'send to agent failed',
                          _onSendToAgent,
                        ),
                        onReturn: _returnToLive,
                      ),
                    if (_historyOpen)
                      Positioned.fill(
                        // OVER the live pane, never instead of it: the engine, its
                        // focus, its selection and its grid bookkeeping all stay
                        // mounted, so closing returns the pane exactly as it was
                        // left — the same unmount hazard [_viewKey] exists for,
                        // reached through a different route.
                        child: MouseRegion(
                          // Stated rather than left to the default, because the
                          // reader depends on it: the pane's own hover region and
                          // the live view's link-hover region both sit directly
                          // below this one, and a transparent region here would
                          // report a pointer moving over the READER to both —
                          // repointing the destination card at a link in a pane
                          // the user cannot see. Presses are not this flag's
                          // business at all; the reader's own opaque root is what
                          // keeps those off the terminal's gesture recognizers.
                          opaque: true,
                          // The reader's links report through the SAME
                          // [_onHyperlinkHover], and the card they anchor is laid
                          // out in the Stack's own space — which a
                          // `Positioned.fill` shares, so a position sampled here
                          // means what one sampled over the live pane means.
                          // Without it a link hovered in the reader would repoint
                          // a card still anchored where the live pane last saw
                          // one.
                          onHover: _onHoverPosition,
                          onExit: (_) {
                            _pendingHoverUri = null;
                            _hoveredLink.value = null;
                          },
                          child: FocusScope(
                            node: _readerScope,
                            onKeyEvent: (_, event) => _handleReaderKey(event),
                            child: _readerLetterbox(
                              ground: colors.background,
                              amDriver: amDriver,
                              cell: cell,
                              child: TerminalHistoryView(
                                key: _historyKey,
                                initialRowId: _historyRow.value,
                                screenRows: _historyScreen,
                                historyEndRow: _historyEndRow,
                                onInput: _typeIntoTerminal,
                                softKeyboardController: !_hasPhysicalKeyboard
                                    ? _historySoftKeyboardController
                                    : null,
                                // Position reports arrive on every scroll step and
                                // only the scrollbar reads them.
                                onPosition: (row) {
                                  if (mounted && _historyOpen) {
                                    _historyRow.value = row;
                                  }
                                },
                                model: tab.history,
                                onLoadMore: () => widget.terminalService
                                    .requestTerminalHistoryPage(tab.terminalId),
                                onClose: _closeHistory,
                                onSelectionChanged: (has) =>
                                    _readerHasSelection.value = has,
                                // The live pane's own measured type, not a
                                // re-derived copy, so zoom and the UI Size setting
                                // land on both surfaces identically.
                                fontSize: terminalFontSize,
                                fontWeight: terminalFontWeight,
                                boldFontWeight: terminalBoldFontWeight,
                                minimumContrastRatio: _minContrastRatio,
                                colors: colors,
                                onOpenHyperlink: _openHyperlink,
                                onHyperlinkHover: _onHyperlinkHover,
                                isQuietHyperlink: isDetectedTerminalLink,
                              ),
                            ),
                          ),
                        ),
                      ),
                    if (_hasArchivedRows && widget.tab.history.boundary != null)
                      _HistoryRail(
                        // Keyed so it survives the reader appearing before it in
                        // this list: a thumb drag that opens the reader must keep
                        // delivering its remaining updates to the same gesture.
                        key: const ValueKey<String>('history-rail'),
                        child: ValueListenableBuilder<int>(
                          valueListenable: widget.tab.replaceEpoch,
                          builder: (context, _, child) {
                            final boundary = widget.tab.history.boundary!;
                            final end = _historyOpen
                                ? (_historyEndRow ?? boundary.nextRowId)
                                : boundary.nextRowId;
                            return ValueListenableBuilder<int?>(
                              valueListenable: _historyRow,
                              builder: (context, historyRow, _) =>
                                  TerminalHistoryScrollbar(
                                    firstRow: boundary.firstRowId,
                                    liveRow: end,
                                    position: _historyOpen
                                        ? (historyRow ?? end)
                                        : end,
                                    viewportRows: widget.tab.rows,
                                    onSeek: _seekHistory,
                                  ),
                            );
                          },
                        ),
                      ),
                    if (_historyOpen)
                      _ReaderCluster(
                        hasSelection: _readerHasSelection,
                        onCopy: () => _historyKey.currentState?.copySelection(),
                        onJump: _closeHistory,
                      ),
                    Positioned.fill(
                      child: ValueListenableBuilder<({String uri, Offset at})?>(
                        valueListenable: _hoveredLink,
                        builder: (context, link, _) => link == null
                            ? const SizedBox.shrink()
                            : TerminalHyperlinkPreview(
                                uri: link.uri,
                                anchor: link.at,
                              ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  /// Sizes the scrollback reader like the live pane it covers. The reader
  /// re-wraps rows to its own width, and while another device drives the
  /// terminal the live pane is that device's grid scaled into this one — so a
  /// full-bleed reader re-flowed the driver's TUI to a width it was never drawn
  /// at (box rules broken across lines) and did not line up with the pane
  /// under it. Held at the driver's grid, the reader's rows are the rows the
  /// driver saw.
  Widget _readerLetterbox({
    required Color ground,
    required bool amDriver,
    required ({double charWidth, double linePixels}) cell,
    required Widget child,
  }) {
    if (amDriver) {
      // Only a column change re-ingests the reader, so only width waits for a
      // drag to settle; height stays live. No onMoving/onSettled: the reader
      // must never size the PTY. The ColoredBox paints and absorbs presses on
      // the strip a widening drag leaves uncovered.
      return ColoredBox(
        color: ground,
        child: _TerminalGridFreeze(pinHeight: false, child: child),
      );
    }
    return ColoredBox(
      color: ground,
      child: FittedBox(
        fit: BoxFit.scaleDown,
        alignment: Alignment.center,
        child: SizedBox(
          width: gridExtentFor(
            cells: widget.tab.cols,
            metric: cell.charWidth,
            padding: _hPad,
          ),
          height: gridExtentFor(
            cells: widget.tab.rows,
            metric: cell.linePixels,
            padding: _hPad,
          ),
          child: child,
        ),
      ),
    );
  }

  /// Opens a terminal-authored link, for the live pane and the scrollback
  /// reader alike — a link reached by scrolling up has to behave exactly as
  /// one still on screen does.
  ///
  /// Without this the package falls back to a bare `launchUrlString`, which
  /// uses the platform-default launch mode and reports nothing when it fails.
  /// Routing through the app's helper is what makes a link open externally,
  /// makes a failure visible, and scheme-checks terminal-authored URIs.
  ///
  /// `disclosed` is this widget answering for its own readout, not a guess
  /// from the platform: the card is up for THIS uri, so the destination was on
  /// screen when the activation landed. A desktop touchscreen, a Shift chord
  /// and a link that scrolled out from under a resting pointer all reach here
  /// with nothing shown, and all of them get the sheet — which a
  /// `defaultTargetPlatform` test silently exempted the first of.
  Future<void> _openHyperlink(String detected) {
    // The bridge already joined a detected link's wrapped text, and its
    // wrapper URI never matches a screen row, so extending it could only
    // corrupt it.
    final uri = isDetectedTerminalLink(detected)
        ? detected
        : extendWrappedUrl(
            detected,
            _presentation.engine.lines,
            _presentation.engine.cols,
          );
    return _openContentLink(uri);
  }

  Future<void> _openContentLink(String uri) => openContentLink(
    // This State's own context sits above the Carbon scope; the modal's scrim
    // takes its theme from the context it is shown from.
    _viewKey.currentContext ?? context,
    uri,
    terminalId: widget.tab.terminalId,
    fileService: () => widget.terminalService.session
        .existingServicesForCheckout(widget.terminalService.checkoutId)
        ?.fileService,
    previewService: () => widget.terminalService.session
        .existingServicesForCheckout(widget.terminalService.checkoutId)
        ?.previewService,
    revealView: (view) => revealWorkspaceView(ref, view),
    disclosed: _hoveredLink.value?.uri == uri,
    focusedTarget: () => ref.read(selectedTargetProvider),
  );

  /// Shows or hides the destination readout as the pointer enters and leaves
  /// links.
  ///
  /// The view fires this only on a real change, so there is no same-value
  /// rebuild to guard against here. A new link is only PENDING until
  /// [_onHoverPosition] supplies the position it was hovered at — see
  /// [_pendingHoverUri] for why the position cannot be read here.
  void _onHyperlinkHover(String? uri) {
    if (!mounted) return;
    if (uri == null) {
      _pendingHoverUri = null;
      _hoveredLink.value = null;
      return;
    }
    _pendingHoverUri = uri;
    // Output can scroll a DIFFERENT link under a STATIONARY pointer, and no
    // hover event follows to carry it — so repoint the card at once against
    // the anchor it already has, rather than let it go on naming a
    // destination the click would not open. The pending URI still re-anchors
    // it on the next real move.
    final shown = _hoveredLink.value;
    if (shown != null && shown.uri != uri) {
      _hoveredLink.value = (uri: uri, at: shown.at);
    }
  }

  /// Anchors a pending link to the pointer position of the event that produced
  /// it.
  ///
  /// Sampled once, at the change, rather than tracked live: a card sliding
  /// under the cursor it belongs to is unreadable, and re-laying it out every
  /// hover frame would be work for nothing.
  void _onHoverPosition(PointerHoverEvent event) {
    final pending = _pendingHoverUri;
    if (pending == null) return;
    _pendingHoverUri = null;
    _hoveredLink.value = (uri: pending, at: event.localPosition);
  }

  /// Sends a `terminal:resize` derived from the local viewport + cell metrics
  /// when this view is the driver and its
  /// native grid changed. The send is the SOLE resize source (the engine's
  /// auto-`onResize` was removed). Guarded behind a post-frame callback so it
  /// never mutates state or fires network sends during layout/build.
  void _maybeSendResize(
    String terminalId,
    BoxConstraints constraints,
    bool amDriver,
    String? observedDriverClientId, {
    required int sizeEpoch,
    required double charWidth,
    required double lineHeightPx,
  }) {
    if (_historyOpen) return;
    _takeoverGrid =
        constraints.maxWidth > _hPad && constraints.maxHeight > _hPad
        ? (
            cols: math.max(
              1,
              ((constraints.maxWidth - _hPad) / charWidth).floor(),
            ),
            rows: math.max(
              1,
              ((constraints.maxHeight - _hPad) / lineHeightPx).floor(),
            ),
          )
        : null;
    // A bump means the PTY no longer holds what we booked — it respawned, or a
    // send the service accepted never reached the wire (`TerminalTab.sizeEpoch`
    // names every case). Reopening the `changed` gate is the only thing that
    // recovers it: the panel is not moving, so every later build computes the
    // same grid and would return below forever.
    //
    // Read here, retired only where the booking it belongs to is written — a
    // build that computes a grid is not a build that sends one, and consuming
    // the edge during layout spends it on the early returns too.
    final epochStale = _observedSizeEpoch != sizeEpoch;
    // Subtract the view's symmetric padding from BOTH axes so the native grid
    // matches what GhosttyTerminalView._syncGrid actually renders
    // (floor((dim - padding) / cellMetric)). `_hPad` (= padding.horizontal,
    // which equals padding.vertical since the padding is EdgeInsets.all(8))
    // covers the vertical case too — omitting it would send one extra row vs
    // the driver's own render, reintroducing the sent-vs-rendered mismatch this
    // feature exists to eliminate.
    // BOTH axes come from the driver's *rendered* (settled) size so the PTY
    // tracks the grid the engine is actually showing — not the live viewport,
    // which would race ahead of the pinned grid (`_renderSize` via
    // `_TerminalGridFreeze.onSettled`). A claiming view that isn't yet the
    // driver (focus takeover) has no settled size, so it falls back to the
    // live viewport to resize the PTY to its own window.
    //
    // Rows matter as much as cols. A line-oriented TUI only scrolls when the
    // row count moves, which is why rows used to track the live height — but a
    // fullscreen one addresses rows absolutely, so every row the PTY and the
    // local grid disagree on is a line drawn in the wrong place for as long as
    // the disagreement lasts.
    final renderSize = amDriver ? _renderSize : null;
    // The first layout of a newly mounted session may be an intermediate pane
    // width while its per-session panel mode is still being restored. The
    // freeze renders at that width, but does not declare it settled until the
    // constraints have held still; resizing a TUI at the intermediate width
    // leaves hard-wrapped rows that its final resize cannot rejoin.
    if (amDriver && (renderSize == null || _gridMoving)) return;
    final widthForCols = renderSize?.width ?? constraints.maxWidth;
    final heightForRows = renderSize?.height ?? constraints.maxHeight;

    // A panel can be squeezed to zero readable width by a sibling pane while
    // staying mounted on purpose (the touch tablet's context-panel expand
    // pads the agent pane to nothing rather than unmounting it — see
    // `workspace_shell.dart`'s `_buildTabletTouch`). With no content area the
    // `max(1, …)` floors below would still produce a "valid" 1x1 grid, and
    // sending it makes this device the shared driver for every OTHER viewer
    // of the terminal — which is how a fullscreen panel on one client
    // letterboxes every other client down to a handful of glyphs. Bail out
    // before claiming or booking anything; the panel becoming visible again
    // is a real layout pass that resumes this normally.
    if (widthForCols <= _hPad || heightForRows <= _hPad) return;

    final nativeCols = math.max(
      1,
      ((widthForCols - _hPad) / charWidth).floor(),
    );
    final nativeRows = math.max(
      1,
      ((heightForRows - _hPad) / lineHeightPx).floor(),
    );

    final changed =
        epochStale ||
        nativeCols != _lastSentCols ||
        nativeRows != _lastSentRows;
    if (!(amDriver && changed)) return;

    final service = widget.terminalService;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted ||
          widget.tab.terminalId != terminalId ||
          widget.tab.sizeEpoch != sizeEpoch ||
          !identical(widget.terminalService, service) ||
          _renderSize != renderSize) {
        return;
      }
      // Book the size and consume the claim only if the service actually took
      // the request. A terminal can mount before the per-install client id
      // resolves, and `sendResize` drops those; recording them anyway leaves
      // `changed` false against a size the PTY never received, so the agent
      // keeps wrapping at the old width until the panel happens to move again.
      // A rejected attempt leaves `changed` true, and this view watches
      // `clientIdProvider` itself (`_buildTerminal`), so the id landing rebuilds
      // it — which is what retries the send.
      //
      // Queued is not delivered: `sendResize` can still discard the frame it
      // armed, and those paths answer with a `sizeEpoch` bump rather than a
      // return value, because they resolve long after this callback is gone.
      final sent = service.sendResize(
        terminalId,
        nativeCols,
        nativeRows,
        baseDriverClientId: observedDriverClientId,
      );
      if (!sent) return;
      _observedSizeEpoch = sizeEpoch;
      _lastSentCols = nativeCols;
      _lastSentRows = nativeRows;
    });
  }

  Widget _buildStoppedView() {
    return CarbonPaneSurface(
      child: CarbonEmptyState(
        icon: CarbonIcons.terminal,
        heading: 'Terminal stopped',
        action: CarbonButton(
          label: 'Start',
          kind: CarbonButtonKind.tertiary,
          icon: const CarbonIcon(CarbonIcons.play),
          onPressed: () =>
              widget.terminalService.requestStart(widget.tab.terminalId),
        ),
      ),
    );
  }

  /// Keep the key strip mounted so entering history cannot resize the PTY.
  Widget _buildQuickActions(bool uploadBusy) {
    final bar = TerminalQuickActionsBar(
      onAttach: _pickAndUpload,
      onPick: pickUploadFile,
      onPicked: (picked) =>
          _dropAttach(bytes: picked.bytes, fileName: picked.name),
      uploadBusy: uploadBusy,
      onUploadError: (m) {
        if (mounted) showAppToast(context, m, kind: ToastKind.error);
      },
      onSendInput: _typeIntoTerminal,
      onZoomOut: () => _stepZoom(-0.1),
      onZoomIn: () => _stepZoom(0.1),
      onZoomReset: () =>
          ref.read(appSettingsServiceProvider.notifier).setTerminalZoom(1.0),
      modifiers: _modifiers,
      onToggleModifier: _modifiers.toggle,
      composeOpen: _composeOpen,
      onToggleCompose: _toggleCompose,
      onDirectInput: _toggleDirectInput,
    );
    return bar;
  }

  /// Raises the raw soft keyboard onto the pane in view, or lowers it. Every
  /// keystroke then reaches the PTY on its own, through the engine and the
  /// modifier transform — the only way a phone can spend an armed Ctrl or Alt
  /// on a letter, complete a path with Tab, or drive a single-key TUI. Over
  /// the reader it is the reader's keyboard that comes up, and the first
  /// character typed closes the reader on its way to the PTY. The prompt box
  /// is closed first: its field holds the IME on a node of its own, and the
  /// view's show requests focus for itself, which lands only once that node
  /// has let go — a frame away.
  void _toggleDirectInput() {
    if (_activeSoftKeyboard.isVisible) {
      _activeSoftKeyboard.hide();
      return;
    }
    if (_composeOpen) _closeCompose();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && !_composeOpen) _activeSoftKeyboard.show();
    });
  }

  /// Held across openings so a closed box keeps what was typed, and mirrored
  /// into [terminalComposeDraftsProvider] so a remount keeps it too.
  final TextEditingController _composeDraft = TextEditingController();
  final FocusNode _composeFocus = FocusNode(debugLabel: 'TerminalCompose');
  bool _composeOpen = false;
  late final _composeDrafts = ref.read(terminalComposeDraftsProvider);

  /// Derived from [widget] on every read, never cached: [didUpdateWidget]
  /// accepts a new terminal or service, and a stale key would file one
  /// terminal's draft or attach under another's.
  String get _terminalKey => TerminalComposeDrafts.keyFor(
    projectId: widget.terminalService.projectId,
    checkoutId: widget.terminalService.checkoutId,
    terminalId: widget.tab.terminalId,
  );

  /// Reopens the box as it was left, but unfocused: raising the keyboard is
  /// the user's call, and a remount is not one.
  void _loadComposeDraft() {
    _composeDraft.removeListener(_saveComposeDraft);
    _composeDraft.text = _composeDrafts.textFor(_terminalKey);
    _composeOpen = _composeDrafts.isOpen(_terminalKey);
    _composeDraft.addListener(_saveComposeDraft);
  }

  void _saveComposeDraft() => _composeDrafts.save(
    _terminalKey,
    text: _composeDraft.text,
    open: _composeOpen,
  );

  void _toggleCompose() => _composeOpen ? _closeCompose() : _openCompose();

  void _openCompose() {
    // The box's field takes the IME; the terminal's own connection would
    // otherwise sit under it and come back up when the box closes.
    _softKeyboardController.hide();
    if (_historyOpen) _closeHistory();
    setState(() => _composeOpen = true);
    _saveComposeDraft();
    // Explicit, not the field's `autofocus`: that only claims focus when its
    // scope holds none, and the terminal already does — the box opened with no
    // keyboard and needed a second tap.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted && _composeOpen) _composeFocus.requestFocus();
    });
  }

  void _closeCompose() {
    _composeFocus.unfocus();
    setState(() => _composeOpen = false);
    _saveComposeDraft();
  }

  void _composeSend(String text) {
    // A trailing CR makes the bridge treat the frame as one submit, and its
    // submit carries the block whole (bracketed paste, or one line when the
    // guest never announced it) — see `submitPlan` in bridge/src/pty-submit.ts.
    final sent = _typeIntoTerminal(
      '${text.replaceAll('\r\n', '\n').replaceAll('\r', '\n')}\r',
    );
    if (!sent) return;
    _composeDraft.clear();
    _closeCompose();
  }

  Widget _buildComposeBox() {
    return Positioned.fill(
      child: LayoutBuilder(
        builder: (context, constraints) {
          // The box is never shorter than its minimum height, so the margin
          // gives way before the box does; the line budget is what is left.
          final inset =
              ((constraints.maxHeight - TerminalComposeBox.minHeight) / 2)
                  .clamp(0.0, CarbonSpacing.spacing03)
                  .toDouble();
          final maxLines =
              ((constraints.maxHeight -
                          2 * inset -
                          TerminalComposeBox.chromeHeight) /
                      TerminalComposeBox.lineHeight)
                  .floor()
                  .clamp(1, 10);
          return Padding(
            padding: EdgeInsets.all(inset),
            child: Align(
              alignment: Alignment.bottomCenter,
              child: TerminalComposeBox(
                draft: _composeDraft,
                focusNode: _composeFocus,
                onSend: _composeSend,
                onDirectInput: _toggleDirectInput,
                maxLines: maxLines,
              ),
            ),
          );
        },
      ),
    );
  }
}

/// The fixed row under a terminal another device is sizing: says so, and holds
/// the one action that changes it.
///
/// Its height must not vary with width, text or the busy label: the row is
/// subtracted from the grid, so any change would resize the PTY for what is
/// only chrome. Both lines are therefore always laid out, one line each, and
/// ellipsize on a narrow pane rather than drop out.
class _TakeControlStrip extends StatelessWidget {
  const _TakeControlStrip({required this.busy, required this.onTap});

  final bool busy;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final t = CarbonTheme.of(context);
    return LayoutBuilder(
      builder: (context, constraints) {
        return DecoratedBox(
          decoration: BoxDecoration(
            color: t.colors.layer01,
            border: Border(top: BorderSide(color: t.colors.borderSubtle01)),
          ),
          child: Padding(
            padding: const EdgeInsets.symmetric(
              horizontal: CarbonSpacing.spacing04,
              vertical: CarbonSpacing.spacing02,
            ),
            child: Row(
              children: [
                CarbonIcon(CarbonIcons.mobile, color: t.colors.iconSecondary),
                const SizedBox(width: CarbonSpacing.spacing03),
                Expanded(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Sized by another device',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: t.typography.heading.copyWith(
                          color: t.colors.textPrimary,
                        ),
                      ),
                      Text(
                        'Take control to fit this screen',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: t.typography.helper.copyWith(
                          color: t.colors.textSecondary,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: CarbonSpacing.spacing03),
                // Capped so a long busy label ellipsizes instead of pushing the
                // row wider than the pane.
                ConstrainedBox(
                  constraints: BoxConstraints(
                    maxWidth: math.max(
                      0.0,
                      (constraints.maxWidth - 2 * CarbonSpacing.spacing04) *
                          0.6,
                    ),
                  ),
                  child: CarbonTooltip(
                    message:
                        'Fit the shared terminal to this device. Other viewers will follow this size.',
                    alignment: CarbonTooltipAlignment.end,
                    child: CarbonButton(
                      label: busy ? 'Taking control…' : 'Take control',
                      kind: CarbonButtonKind.tertiary,
                      size: CarbonButtonSize.small,
                      icon: const CarbonIcon(CarbonIcons.maximize),
                      content: CarbonButtonContent.centered,
                      maxLines: 1,
                      busy: busy,
                      onPressed: onTap,
                    ),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

/// The quiet row above the grid of a non-agent terminal whose process has
/// exited but whose last screen is still worth reading.
class _ProcessExitedRow extends StatelessWidget {
  const _ProcessExitedRow({required this.onStart});

  final VoidCallback onStart;

  @override
  Widget build(BuildContext context) {
    final t = CarbonTheme.of(context);
    return DecoratedBox(
      decoration: BoxDecoration(
        color: t.colors.layer01,
        border: Border(bottom: BorderSide(color: t.colors.borderSubtle01)),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(
          horizontal: CarbonSpacing.spacing04,
          vertical: CarbonSpacing.spacing02,
        ),
        child: Row(
          children: [
            Expanded(
              child: Text(
                'Process exited',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: t.typography.helper.copyWith(
                  color: t.colors.textSecondary,
                ),
              ),
            ),
            const SizedBox(width: CarbonSpacing.spacing03),
            CarbonButton(
              label: 'Start',
              kind: CarbonButtonKind.tertiary,
              size: CarbonButtonSize.small,
              icon: const CarbonIcon(CarbonIcons.play),
              maxLines: 1,
              onPressed: onStart,
            ),
          ],
        ),
      ),
    );
  }
}

/// The floating actions for a live-pane selection, top right, on one plate:
/// Copy, Send to agent (when an agent tab exists) and Return to live.
///
/// Controls never take primary focus on a tap (the interaction's
/// `requestFocusOnTap` is off), so typing keeps reaching the PTY after any of
/// them. Names are shown on desktop; touch density goes icon-only, named by a
/// tooltip and the semantics label, because three labels would cover a phone's
/// output.
class _SelectionToolbar extends StatelessWidget {
  const _SelectionToolbar({
    required this.link,
    required this.clearsRail,
    required this.canCopy,
    required this.canSend,
    required this.onCopy,
    required this.onSend,
    required this.onReturn,
  });

  /// Where the follow-up comment popover hangs from, so it opens beside the
  /// Send to agent button instead of in the window's centre.
  final LayerLink link;

  /// Whether the scrollback rail is drawn down the right edge. It sits above
  /// this toolbar in the stack and would swallow taps on its last button.
  final bool clearsRail;
  final bool canCopy;
  final bool canSend;
  final VoidCallback onCopy;
  final VoidCallback onSend;
  final VoidCallback onReturn;

  static Widget _action(
    bool labelled,
    String label,
    CarbonIcons icon,
    VoidCallback? onPressed,
  ) => labelled
      ? CarbonButton(
          label: label,
          kind: CarbonButtonKind.ghost,
          size: CarbonButtonSize.small,
          icon: CarbonIcon(icon),
          maxLines: 1,
          onPressed: onPressed,
        )
      : CarbonTooltip(
          message: label,
          alignment: CarbonTooltipAlignment.end,
          child: CarbonButton.iconOnly(
            icon: CarbonIcon(icon),
            semanticLabel: label,
            size: CarbonButtonSize.small,
            onPressed: onPressed,
          ),
        );

  @override
  Widget build(BuildContext context) {
    final theme = CarbonTheme.of(context);
    final colors = theme.colors;
    final labelled = !theme.isTouch;
    return Positioned(
      top: CarbonSpacing.spacing03,
      right:
          CarbonSpacing.spacing03 +
          (clearsRail ? terminalHistoryRailWidth(theme) : 0),
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: colors.layer01,
          border: Border.all(
            color: colors.borderSubtle01,
            width: CarbonBorders.hairline,
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            _action(
              labelled,
              'Copy',
              CarbonIcons.copy,
              canCopy ? onCopy : null,
            ),
            if (canSend)
              CompositedTransformTarget(
                link: link,
                child: _action(
                  labelled,
                  'Send to agent',
                  CarbonIcons.send,
                  onSend,
                ),
              ),
            _action(labelled, 'Return to live', CarbonIcons.close, onReturn),
          ],
        ),
      ),
    );
  }
}

/// The reader's controls, bottom centre, owned here so the two can never
/// overlap and the rail on the right edge stays clear: Copy while the reader
/// holds a selection, and the way back to the live screen.
class _ReaderCluster extends StatelessWidget {
  const _ReaderCluster({
    required this.hasSelection,
    required this.onCopy,
    required this.onJump,
  });

  final ValueListenable<bool> hasSelection;
  final VoidCallback onCopy;
  final VoidCallback onJump;

  @override
  Widget build(BuildContext context) {
    return Positioned(
      left: 0,
      right: terminalHistoryRailWidth(CarbonTheme.of(context)),
      bottom: CarbonSpacing.spacing03,
      child: Align(
        heightFactor: 1,
        alignment: Alignment.bottomCenter,
        child: ValueListenableBuilder<bool>(
          valueListenable: hasSelection,
          builder: (context, has, _) => Wrap(
            alignment: WrapAlignment.center,
            spacing: CarbonSpacing.spacing03,
            runSpacing: CarbonSpacing.spacing03,
            children: [
              if (has)
                CarbonButton(
                  label: 'Copy',
                  kind: CarbonButtonKind.secondary,
                  size: CarbonButtonSize.small,
                  icon: const CarbonIcon(CarbonIcons.copy),
                  maxLines: 1,
                  onPressed: onCopy,
                ),
              CarbonButton(
                label: 'Jump to live',
                kind: CarbonButtonKind.secondary,
                size: CarbonButtonSize.small,
                icon: const CarbonIcon(CarbonIcons.arrowDown),
                maxLines: 1,
                onPressed: onJump,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Hosts the scrollback scrollbar down the right edge at the width the reader
/// reserves for it. Laid out by the scrollbar alone: on touch everything but
/// its thumb passes touches through to the terminal.
class _HistoryRail extends StatelessWidget {
  const _HistoryRail({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) => Positioned(
    top: 0,
    bottom: 0,
    right: 0,
    width: terminalHistoryRailWidth(CarbonTheme.of(context)),
    child: child,
  );
}

/// Pins its child to the most recently *settled* size. While the incoming
/// constraints change every frame (e.g. an active divider drag), the child
/// stays laid out at the last size that held still long enough; once the size
/// is stable for [_settleDelay], the pinned size snaps to the new value and
/// the child relayouts once.
///
/// Both axes are pinned by default (`pinHeight: false` passes height through).
/// Width is what soft-wrap and Ink-style redraws depend
/// on, but a fullscreen TUI addresses rows absolutely, so a height that passes
/// through live moves the local grid under a frame the guest composed against
/// the old row count. The grid-centering concern (floor-rounded cell remainder
/// distributed on all four sides) is owned by
/// `GhosttyTerminalView.cellAlignment` and configured at the callsite above.
class _TerminalGridFreeze extends StatefulWidget {
  final Widget child;

  /// Fires when a new live size supersedes the pinned grid, before a queued
  /// resize can leave the app for a geometry the pane is moving away from.
  final VoidCallback? onMoving;

  /// Fires (post-frame) with the size the child is actually rendered at, both
  /// on the initial instant pin and after each settle. The driver sources the
  /// PTY's authoritative `cols`/`rows` from this — NOT from the live viewport —
  /// so the size sent to the PTY always matches the grid the engine is
  /// rendering. Sending from the live size instead lets the PTY (and the
  /// agent's SIGWINCH redraw) move to the new geometry while this pinned grid
  /// is still at the old one, corrupting the redraw until a focus round-trip
  /// re-triggers it.
  final ValueChanged<Size>? onSettled;

  /// Whether height is pinned along with width. False passes the live height
  /// through, for a child that only re-wraps on a column change.
  final bool pinHeight;

  const _TerminalGridFreeze({
    required this.child,
    this.onMoving,
    this.onSettled,
    this.pinHeight = true,
  });

  @override
  State<_TerminalGridFreeze> createState() => _TerminalGridFreezeState();
}

class _TerminalGridFreezeState extends State<_TerminalGridFreeze> {
  static const _settleDelay = Duration(milliseconds: 150);

  Size? _pinnedSize;
  bool _hasSettled = false;
  Timer? _settleTimer;

  /// The size [_settleTimer] is currently counting down towards, so a rebuild
  /// that observes the same size does not restart it.
  Size? _settlingTo;

  @override
  void dispose() {
    _cancelSettle();
    super.dispose();
  }

  /// Whether two observed sizes are the same to the only precision that
  /// matters here — the integer cell grid the pin protects.
  ///
  /// Not `Size ==`: that is exact double equality, and a width arriving as
  /// 599.9999999999999 on one layout pass and 600.0 on the next (a fractional
  /// flex split, a divider still animating toward its endpoint) would read as
  /// movement. The guards below would then re-arm on every rebuild and restore
  /// the never-settles behaviour they exist to remove, with nothing visible to
  /// say why.
  bool _sameSize(Size? a, Size b) =>
      a != null &&
      (a.width - b.width).abs() < 0.5 &&
      (!widget.pinHeight || (a.height - b.height).abs() < 0.5);

  /// Notify the parent of the rendered size without mutating state during
  /// layout (the immediate pin happens inside `build`): defer to post-frame.
  void _notifySettled(Size size) {
    final cb = widget.onSettled;
    if (cb == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) cb(size);
    });
  }

  void _notifyMoving() {
    final cb = widget.onMoving;
    if (cb == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) cb();
    });
  }

  /// Arms the settle countdown for [size], measuring quiet from the last time
  /// the size actually MOVED — never from the last rebuild.
  ///
  /// `LayoutBuilder` re-runs its builder whenever the parent rebuilds, not only
  /// when constraints change, so re-arming unconditionally makes any wrapper
  /// rebuild faster than [_settleDelay] (a streaming agent, a selection drag, a
  /// session-list tick) cancel the timer forever. The grid then stays pinned to
  /// whatever it held when the panel last changed size — the content clipped at
  /// the stale column with dead space beside it, for as long as the rebuilds
  /// keep coming.
  void _scheduleSettle(Size size) {
    if (_sameSize(_settlingTo, size)) return;
    _settlingTo = size;
    _notifyMoving();
    _settleTimer?.cancel();
    _settleTimer = Timer(_settleDelay, () {
      // Cleared before the mount check so `_settlingTo` never outlives the
      // timer it names — every other guard here reads it as "a countdown is
      // running".
      _settlingTo = null;
      _settleTimer = null;
      if (!mounted) return;
      _hasSettled = true;
      setState(() => _pinnedSize = size);
      _notifySettled(size);
    });
  }

  void _cancelSettle() {
    _settleTimer?.cancel();
    _settleTimer = null;
    _settlingTo = null;
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final live = Size(constraints.maxWidth, constraints.maxHeight);
        // Paint at the first observed size immediately, but wait for quiet
        // before telling the driver it may resize the PTY to that size.
        _pinnedSize ??= live;
        if (!_hasSettled || !_sameSize(_pinnedSize, live)) {
          _scheduleSettle(live);
        } else {
          // Back at the pinned size before the countdown expired (a drag that
          // returned, a transient constraint). Dropping the timer keeps it from
          // pinning a size the panel no longer has.
          final wasMoving = _settleTimer != null;
          _cancelSettle();
          if (wasMoving) _notifySettled(_pinnedSize!);
        }
        final inner = _pinnedSize!;
        return ClipRect(
          child: OverflowBox(
            minWidth: inner.width,
            maxWidth: inner.width,
            minHeight: widget.pinHeight ? inner.height : null,
            maxHeight: widget.pinHeight ? inner.height : null,
            alignment: Alignment.topLeft,
            child: widget.child,
          ),
        );
      },
    );
  }
}
