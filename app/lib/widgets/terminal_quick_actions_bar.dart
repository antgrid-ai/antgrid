import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

import 'pane_swipe_exclusion.dart';
import 'terminal_modifier_keys.dart';
import 'terminal_upload_button.dart';

/// The touch-input helper bar shown under the terminal on devices without a
/// physical keyboard (mobile/remote). A horizontally-scrolling strip of upload
/// + control-key shortcuts, with a large Keyboard toggle pinned to the right
/// corner (thumb-reachable, key-sized) that opens and closes the prompt box,
/// and on a long press raises the raw soft keyboard onto the terminal instead.
///
/// All dependencies are plain callbacks so the bar renders without a session,
/// a picker, or the Ghostty engine.
///
/// The control keys are [CarbonInteraction]s rather than `CarbonButton`s (the attach key
/// has no long press, so it can be one): the zoom and
/// keyboard keys need a long press, and an icon-only button's tooltip owns the
/// long-press timer and would cancel it. No key takes focus on a tap, so the
/// terminal keeps focus and the soft keyboard stays up.
class TerminalQuickActionsBar extends StatelessWidget {
  const TerminalQuickActionsBar({
    super.key,
    required this.onPick,
    required this.onPicked,
    this.onAttach,
    required this.uploadBusy,
    required this.onUploadError,
    required this.onSendInput,
    required this.onZoomOut,
    required this.onZoomIn,
    required this.onZoomReset,
    required this.modifiers,
    required this.onToggleModifier,
    required this.composeOpen,
    required this.onToggleCompose,
    required this.onDirectInput,
  });

  /// Sticky Ctrl/Alt/Shift, armed here and spent by the next keystroke from
  /// this bar or the soft keyboard (see [TerminalModifierLatch]).
  final ValueListenable<TerminalModifiers> modifiers;
  final void Function(TerminalModifierKey key) onToggleModifier;

  /// Whether the prompt box is up. The keyboard key opens it — typing goes to
  /// the box and reaches the terminal on Send, never key by key — and closes it.
  final bool composeOpen;
  final VoidCallback onToggleCompose;

  /// Long press on the keyboard key: the raw soft keyboard on the terminal,
  /// key by key. The prompt box always submits, and terminal taps never raise
  /// the IME, so without this a phone has no way to send one keystroke — no
  /// letter for an armed Ctrl or Alt to land on, no tab completion, no
  /// single-key TUI.
  final VoidCallback onDirectInput;
  final Future<PickedUpload?> Function(AttachSource source) onPick;
  final Future<void> Function(PickedUpload picked) onPicked;
  final Future<void> Function(AttachSource source)? onAttach;

  /// True while the shared attachment pipeline is busy with ANY gesture, so a
  /// paste or drop already in flight disables the bar's attach key too.
  final bool uploadBusy;
  final void Function(String message) onUploadError;
  final void Function(String data) onSendInput;

  /// Terminal text-size steps. [onZoomReset] is bound to long-press on either
  /// zoom key — pinch-zoom has no discoverable way back to 1.0.
  final VoidCallback onZoomOut;
  final VoidCallback onZoomIn;
  final VoidCallback onZoomReset;

  @override
  Widget build(BuildContext context) {
    // The key strip scrolls sideways; a swipe along it must not also open the
    // sidebar the way a swipe over the terminal above it does.
    return PaneSwipeExclusion(child: _buildBar(context));
  }

  Widget _buildBar(BuildContext context) {
    final t = CarbonTheme.of(context);
    final colors = t.colors;
    // Container, not DecoratedBox: it insets the keys by the rule's width so
    // the 1px top border is not painted over by the key plates.
    return Container(
      decoration: BoxDecoration(
        color: colors.background,
        border: Border(top: BorderSide(color: colors.borderSubtle00)),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(
          horizontal: CarbonSpacing.spacing01,
        ),
        child: Row(
          children: [
            Expanded(
              child: SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: ValueListenableBuilder<TerminalModifiers>(
                  valueListenable: modifiers,
                  builder: (context, m, _) => Row(
                    children: _spaced([
                      TerminalUploadButton(
                        onAttach: onAttach,
                        pick: onPick,
                        onPicked: onPicked,
                        busy: uploadBusy,
                        onError: onUploadError,
                      ),
                      _textKey('Esc', '\x1b'),
                      _textKey('Tab', '\t'),
                      _modifierKey('Ctrl', TerminalModifierKey.ctrl, m.ctrl),
                      _modifierKey('Alt', TerminalModifierKey.alt, m.alt),
                      _modifierKey('Shift', TerminalModifierKey.shift, m.shift),
                      _iconKey(
                        CarbonIcons.returnKey,
                        'Enter',
                        () => onSendInput('\r'),
                      ),
                      _iconKey(
                        CarbonIcons.arrowUp,
                        'Up',
                        () => onSendInput('\x1b[A'),
                      ),
                      _iconKey(
                        CarbonIcons.arrowDown,
                        'Down',
                        () => onSendInput('\x1b[B'),
                      ),
                      _iconKey(
                        CarbonIcons.arrowLeft,
                        'Left',
                        () => onSendInput('\x1b[D'),
                      ),
                      _iconKey(
                        CarbonIcons.arrowRight,
                        'Right',
                        () => onSendInput('\x1b[C'),
                      ),
                      _iconKey(
                        CarbonIcons.zoomOut,
                        'Decrease terminal text size',
                        onZoomOut,
                        onLongPress: onZoomReset,
                      ),
                      _iconKey(
                        CarbonIcons.zoomIn,
                        'Increase terminal text size',
                        onZoomIn,
                        onLongPress: onZoomReset,
                      ),
                    ]),
                  ),
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(
                horizontal: CarbonSpacing.spacing01,
              ),
              child: SizedBox(
                width: CarbonBorders.hairline,
                height: t.minTarget,
                child: ColoredBox(color: colors.borderSubtle01),
              ),
            ),
            // Pinned trailing control in the right corner (thumb-reachable),
            // kept OUT of the horizontal scroll so it never slides off-screen.
            // Terminal taps never summon the IME (showKeyboardOnInteraction
            // false), so this key is the one way in: a tap for the prompt box,
            // a long press for the raw keyboard.
            _BarKey(
              semanticLabel: composeOpen ? 'Hide keyboard' : 'Show keyboard',
              onPressed: onToggleCompose,
              onLongPress: onDirectInput,
              builder: (context, ink) =>
                  _KeyboardGlyph(open: composeOpen, color: ink),
            ),
          ],
        ),
      ),
    );
  }

  static List<Widget> _spaced(List<Widget> keys) => [
    for (var i = 0; i < keys.length; i++) ...[
      if (i > 0) const SizedBox(width: CarbonSpacing.spacing01),
      keys[i],
    ],
  ];

  Widget _textKey(String label, String data) => _BarKey(
    semanticLabel: label,
    onPressed: () => onSendInput(data),
    builder: (context, ink) => _KeyLabel(label, color: ink),
  );

  Widget _modifierKey(String label, TerminalModifierKey key, bool armed) =>
      _BarKey(
        semanticLabel: label,
        armed: armed,
        toggled: armed,
        onPressed: () => onToggleModifier(key),
        builder: (context, ink) => _KeyLabel(label, color: ink),
      );

  /// For a key whose symbol the mono font lacks: the fallback glyph draws at a
  /// different size, and a screen reader reads out the raw character.
  Widget _iconKey(
    CarbonIcons icon,
    String semanticLabel,
    VoidCallback onPressed, {
    VoidCallback? onLongPress,
  }) => _BarKey(
    semanticLabel: semanticLabel,
    onPressed: onPressed,
    onLongPress: onLongPress,
    builder: (context, ink) => CarbonIcon(icon, color: ink),
  );
}

class _KeyLabel extends StatelessWidget {
  const _KeyLabel(this.text, {required this.color});

  final String text;
  final Color color;

  @override
  Widget build(BuildContext context) => Text(
    text,
    maxLines: 1,
    style: CarbonTheme.of(context).typography.code.copyWith(color: color),
  );
}

/// One key cap: a square layer-01 plate, at least a touch target square and
/// as wide as its content. An armed key is a latched modifier, so it wears the
/// interactive fill and must read as unmistakable before the next keystroke
/// spends it.
class _BarKey extends StatelessWidget {
  const _BarKey({
    required this.semanticLabel,
    required this.onPressed,
    required this.builder,
    this.onLongPress,
    this.armed = false,
    this.toggled,
  });

  final String semanticLabel;
  final VoidCallback onPressed;
  final VoidCallback? onLongPress;
  final bool armed;
  final bool? toggled;

  /// Builds the key's content in the ink colour for its current fill.
  final Widget Function(BuildContext context, Color ink) builder;

  @override
  Widget build(BuildContext context) {
    final t = CarbonTheme.of(context);
    final colors = t.colors;
    return CarbonInteraction(
      onPressed: onPressed,
      onLongPress: onLongPress,
      label: semanticLabel,
      toggled: toggled,
      excludeChildSemantics: true,
      builder: (context, state, _) {
        final fill = armed
            ? colors.interactive
            : state.pressed
            ? t.layerActive(1)
            : state.hovered
            ? t.layerHover(1)
            : t.layer(1);
        final ink = armed ? colors.textOnColor : colors.iconPrimary;
        return CarbonFocusRing(
          visible: state.focusVisible,
          onColor: armed,
          child: Container(
            height: t.minTarget,
            constraints: BoxConstraints(minWidth: t.minTarget),
            padding: const EdgeInsets.symmetric(
              horizontal: CarbonSpacing.spacing04,
            ),
            alignment: Alignment.center,
            color: fill,
            child: builder(context, ink),
          ),
        );
      },
    );
  }
}

/// The keyboard glyph plus a SINGLE state-driven arrowhead: an up-chevron
/// ABOVE it while the prompt box is closed (tap to raise), a down-chevron
/// BELOW it while it is open (tap to dismiss), so the glyph always points the
/// way the tap moves the box.
class _KeyboardGlyph extends StatelessWidget {
  const _KeyboardGlyph({required this.open, required this.color});

  final bool open;
  final Color color;

  @override
  Widget build(BuildContext context) {
    final keyboard = CarbonIcon(CarbonIcons.keyboard, color: color);
    final chevron = CarbonIcon(
      open ? CarbonIcons.chevronDown : CarbonIcons.chevronUp,
      size: CarbonSpacing.spacing05,
      color: color,
    );
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: open ? [keyboard, chevron] : [chevron, keyboard],
    );
  }
}
