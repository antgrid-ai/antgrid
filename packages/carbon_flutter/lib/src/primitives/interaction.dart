import 'package:flutter/gestures.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

/// Whether the user's last input was a key press rather than a pointer: the
/// rule browsers apply for `:focus-visible`. Flutter's traditional highlight
/// mode alone is not enough, because a mouse click on a desktop is also
/// traditional; without this, a control focused programmatically after a
/// click (a menu returning focus to its trigger) keeps a ring nobody asked
/// for.
class _InputModality extends ChangeNotifier {
  _InputModality._() {
    GestureBinding.instance.pointerRouter.addGlobalRoute(_onPointer);
  }

  static final instance = _InputModality._();

  /// Re-registers the key handler, which is idempotent. A keyboard reset
  /// (the test binding does one between tests) drops every handler, so a
  /// one-time registration would go deaf after it.
  void attach() {
    HardwareKeyboard.instance
      ..removeHandler(_onKey)
      ..addHandler(_onKey);
  }

  static final _modifiers = <LogicalKeyboardKey>{
    LogicalKeyboardKey.shiftLeft,
    LogicalKeyboardKey.shiftRight,
    LogicalKeyboardKey.controlLeft,
    LogicalKeyboardKey.controlRight,
    LogicalKeyboardKey.altLeft,
    LogicalKeyboardKey.altRight,
    LogicalKeyboardKey.metaLeft,
    LogicalKeyboardKey.metaRight,
  };

  // Programmatic focus before any input shows a ring, as in browsers.
  bool _keyboard = true;
  bool get keyboard => _keyboard;

  bool _onKey(KeyEvent event) {
    if (event is KeyDownEvent && !_modifiers.contains(event.logicalKey)) {
      _set(true);
    }
    return false;
  }

  void _onPointer(PointerEvent event) {
    if (event is PointerDownEvent) _set(false);
  }

  void _set(bool keyboard) {
    if (_keyboard == keyboard) return;
    _keyboard = keyboard;
    notifyListeners();
  }
}

/// Forgets the last input, so the next programmatic focus shows its ring as
/// if nothing had been pressed yet. For test isolation: the modality is
/// process-wide and would otherwise carry a pointer press into the next test.
@visibleForTesting
void debugResetCarbonInputModality() => _InputModality.instance._set(true);

/// The transient interaction state [CarbonInteraction] hands its builder.
///
/// Every flag is already resolved against [enabled]: a disabled control never
/// reports [hovered] or [pressed], so builders can pick colors without
/// re-checking.
@immutable
class CarbonInteractionState {
  const CarbonInteractionState({
    this.hovered = false,
    this.pressed = false,
    this.focused = false,
    this.focusVisible = false,
    this.enabled = true,
  });

  /// A pointer is over the control.
  final bool hovered;

  /// A pointer is down on the control and has not been cancelled.
  final bool pressed;

  /// The control holds keyboard focus, whatever input moved it there.
  final bool focused;

  /// [focused], and the platform is in keyboard highlight mode. Paint the
  /// focus ring from this, not from [focused], so a mouse click does not show
  /// a keyboard ring.
  final bool focusVisible;

  final bool enabled;

  @override
  bool operator ==(Object other) =>
      other is CarbonInteractionState &&
      other.hovered == hovered &&
      other.pressed == pressed &&
      other.focused == focused &&
      other.focusVisible == focusVisible &&
      other.enabled == enabled;

  @override
  int get hashCode =>
      Object.hash(hovered, pressed, focused, focusVisible, enabled);

  @override
  String toString() =>
      'CarbonInteractionState(hovered: $hovered, pressed: $pressed, '
      'focused: $focused, focusVisible: $focusVisible, enabled: $enabled)';
}

/// Builds a control's visuals from its [CarbonInteractionState]. [child] is
/// the invariant subtree passed to [CarbonInteraction.child].
typedef CarbonInteractionBuilder =
    Widget Function(
      BuildContext context,
      CarbonInteractionState state,
      Widget? child,
    );

/// The single focus, hover, press and activation core for Carbon controls.
///
/// Buttons, icon buttons, checkbox and toggle rows, tabs, content-switcher
/// items, menu items, list rows and tag remove buttons all build on this
/// rather than composing their own gesture and focus handling, so activation,
/// disabled behavior and semantics stay consistent across the library.
///
/// * Activation: a primary tap, or Enter / NumpadEnter / Space while focused,
///   calls [onPressed] once. Holding a key does not repeat. A pointer that is
///   cancelled (dragged away, or the gesture arena gives it to a scrollable)
///   never activates.
/// * Disabled: [onPressed] null. The control never activates, drops any held
///   hover and pressed state, shows the basic cursor and cannot take focus
///   unless [focusableWhenDisabled] is set.
/// * Focus: uses [focusNode] when supplied and never disposes it; otherwise
///   owns one for the life of the state.
/// * Semantics: one container node carrying the role flags given here. Use
///   [excludeChildSemantics] when [label] already names the control and the
///   visual child would announce it twice.
///
/// Presentation (padding, fills, minimum size, focus ring) belongs to the
/// [builder]; this widget paints nothing itself.
class CarbonInteraction extends StatefulWidget {
  const CarbonInteraction({
    super.key,
    required this.builder,
    this.child,
    this.onPressed,
    this.onLongPress,
    this.cancelOnLongPress = false,
    this.onDoublePressed,
    this.onSecondaryTap,
    this.focusNode,
    this.autofocus = false,
    this.focusableWhenDisabled = false,
    this.requestFocusOnTap = false,
    this.requestFocusOnPress = false,
    this.mouseCursor,
    this.onFocusChange,
    this.onHoverChange,
    this.onPressedChange,
    this.hitTestBehavior = HitTestBehavior.opaque,
    this.button = true,
    this.link = false,
    this.role,
    this.label,
    this.hint,
    this.value,
    this.tooltip,
    this.selected,
    this.checked,
    this.mixed = false,
    this.toggled,
    this.expanded,
    this.inMutuallyExclusiveGroup,
    this.excludeChildSemantics = false,
    this.customSemanticsActions,
  });

  final CarbonInteractionBuilder builder;

  /// Passed through to [builder] unchanged; put subtrees that do not depend
  /// on interaction state here so they are not rebuilt on hover or press.
  final Widget? child;

  /// Primary activation. Null disables the control.
  final VoidCallback? onPressed;

  /// Long press, e.g. a touch path to a context menu. Ignored when disabled.
  final VoidCallback? onLongPress;

  /// Lets a long press end the press without activating, and without offering
  /// assistive technology a long-press action that would do nothing. For a
  /// control whose content shows tooltips on a touch hold, so reading one
  /// does not also activate the control on release.
  final bool cancelOnLongPress;

  /// A second primary press within the double-tap window of the first. The
  /// first press still runs [onPressed] at once, as a browser's click does
  /// before its dblclick, so single presses are never delayed; the second runs
  /// only this. Keyboard activation never doubles. Carbon defines no
  /// double-press (deviation C-double).
  final VoidCallback? onDoublePressed;

  /// Secondary (right) click, for context menus. Ignored when disabled.
  final VoidCallback? onSecondaryTap;

  final FocusNode? focusNode;
  final bool autofocus;

  /// Keeps a disabled control in the focus order, for controls that go
  /// briefly unavailable (a busy button) and must not drop the user's focus.
  final bool focusableWhenDisabled;

  /// Moves focus to the control on a primary tap. Popup triggers set this so
  /// focus can return to them when the popup closes.
  final bool requestFocusOnTap;

  /// Moves focus to the control as soon as a primary pointer goes down, as a
  /// browser does on mousedown, so a control that outlines itself while
  /// pressed does not share the outline with the one that held focus before.
  final bool requestFocusOnPress;

  /// Defaults to [SystemMouseCursors.click] when enabled and
  /// [SystemMouseCursors.basic] when disabled.
  final MouseCursor? mouseCursor;

  final ValueChanged<bool>? onFocusChange;
  final ValueChanged<bool>? onHoverChange;

  /// For a host that paints the press beyond this control's own box, such as
  /// a row whose actions sit beside the pressable part.
  final ValueChanged<bool>? onPressedChange;

  final HitTestBehavior hitTestBehavior;

  /// Announces the control as a button. Clear it for rows and items whose
  /// role comes from [role] or from flags such as [checked].
  final bool button;

  /// Announces the control as a link, for controls that navigate.
  final bool link;

  final SemanticsRole? role;
  final String? label;
  final String? hint;
  final String? value;
  final String? tooltip;
  final bool? selected;

  /// Checked state for checkable controls; null for controls that are not.
  final bool? checked;

  /// Indeterminate checked state. Takes precedence over [checked], which is
  /// then announced as false as Flutter's semantics model requires.
  final bool mixed;

  final bool? toggled;
  final bool? expanded;
  final bool? inMutuallyExclusiveGroup;

  /// Drops the visual child's own semantics so only this node's [label]
  /// announces.
  final bool excludeChildSemantics;

  /// Extra named actions on this node, offered by screen readers in their
  /// actions menu.
  final Map<CustomSemanticsAction, VoidCallback>? customSemanticsActions;

  bool get enabled => onPressed != null;

  @override
  State<CarbonInteraction> createState() => _CarbonInteractionState();
}

class _CarbonInteractionState extends State<CarbonInteraction> {
  FocusNode? _ownedNode;
  // Whether a pointer is over the region, kept apart from the effective hover
  // so a control enabled under a resting pointer is hovered at once, as CSS
  // :hover is, rather than only after the pointer leaves and re-enters.
  bool _pointerInside = false;
  bool _pressed = false;
  bool _focused = false;

  // Whether this focus arrived by keyboard (or with no input yet), latched
  // when focus lands as browsers do for :focus-visible: a click on a control
  // already ringed from the keyboard keeps its ring, and a key press while it
  // holds focus from a click brings the ring up.
  bool _keyboardFocus = false;

  // What the host was last told through onHoverChange / onFocusChange. Kept
  // apart from the live flags because changes found during build are
  // reported after the frame, and a later live change may already have
  // delivered the same value.
  bool _reportedHover = false;
  bool _reportedFocus = false;

  bool get _hovered => widget.enabled && _pointerInside;

  FocusNode get _node => widget.focusNode ?? _ownedNode!;

  static const Map<ShortcutActivator, Intent> _shortcuts =
      <ShortcutActivator, Intent>{
        SingleActivator(LogicalKeyboardKey.enter, includeRepeats: false):
            ActivateIntent(),
        SingleActivator(LogicalKeyboardKey.numpadEnter, includeRepeats: false):
            ActivateIntent(),
        SingleActivator(LogicalKeyboardKey.space, includeRepeats: false):
            ButtonActivateIntent(),
        // Listed after the activators above so only repeats reach them. Held
        // keys must not fall through to an ancestor's repeating ActivateIntent
        // binding (WidgetsApp has one), which would re-activate this control.
        SingleActivator(LogicalKeyboardKey.enter): _SwallowRepeatIntent(),
        SingleActivator(LogicalKeyboardKey.numpadEnter): _SwallowRepeatIntent(),
        SingleActivator(LogicalKeyboardKey.space): _SwallowRepeatIntent(),
      };

  late final Map<Type, Action<Intent>> _actions = <Type, Action<Intent>>{
    ActivateIntent: _ActivateAction<ActivateIntent>(this),
    ButtonActivateIntent: _ActivateAction<ButtonActivateIntent>(this),
    _SwallowRepeatIntent: DoNothingAction(),
  };

  @override
  void initState() {
    super.initState();
    if (widget.focusNode == null) {
      _ownedNode = FocusNode(debugLabel: 'CarbonInteraction');
    }
    // Focus is read from the node itself rather than from the detector's
    // onFocusChange, which caches the last value and so misses a swap to a
    // node that takes focus while the old one held it.
    _node.addListener(_handleNodeChange);
    _focused = _node.hasFocus;
    _keyboardFocus = _InputModality.instance.keyboard;
    _reportedFocus = _focused;
    FocusManager.instance.addHighlightModeListener(_handleHighlightMode);
    _InputModality.instance
      ..attach()
      ..addListener(_handleModality);
  }

  @override
  void didUpdateWidget(CarbonInteraction oldWidget) {
    super.didUpdateWidget(oldWidget);
    final oldNode = oldWidget.focusNode ?? _ownedNode!;
    // The owned node lives as long as the state, so switching to a supplied
    // node and back never disposes a node the Focus widget still holds.
    if (widget.focusNode == null && _ownedNode == null) {
      _ownedNode = FocusNode(debugLabel: 'CarbonInteraction');
    }
    if (!identical(oldNode, _node)) {
      oldNode.removeListener(_handleNodeChange);
      _node.addListener(_handleNodeChange);
      if (_focused != _node.hasFocus) {
        _focused = _node.hasFocus;
        if (_focused) _keyboardFocus = _InputModality.instance.keyboard;
        _reportAfterFrame();
      }
    }
    if (!widget.enabled && _pressed) {
      _pressed = false;
      SchedulerBinding.instance.addPostFrameCallback((_) {
        if (mounted && !_pressed) widget.onPressedChange?.call(false);
      });
    }
    if (_reportedHover != _hovered) _reportAfterFrame();
    if (widget.enabled != oldWidget.enabled) {
      for (final action
          in _actions.values.whereType<_ActivateAction<Intent>>()) {
        action.notifyEnabledChanged();
      }
    }
  }

  @override
  void dispose() {
    FocusManager.instance.removeHighlightModeListener(_handleHighlightMode);
    _InputModality.instance.removeListener(_handleModality);
    _node.removeListener(_handleNodeChange);
    _ownedNode?.dispose();
    super.dispose();
  }

  static bool _isTraditional(FocusHighlightMode mode) =>
      mode == FocusHighlightMode.traditional;

  // Host callbacks may call setState on ancestors, which the framework
  // forbids while this subtree is building.
  void _reportAfterFrame() {
    SchedulerBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _reportHover();
      _reportFocus();
    });
  }

  void _reportHover() {
    if (_reportedHover == _hovered) return;
    _reportedHover = _hovered;
    widget.onHoverChange?.call(_hovered);
  }

  void _reportFocus() {
    if (_reportedFocus == _focused) return;
    _reportedFocus = _focused;
    widget.onFocusChange?.call(_focused);
  }

  void _handleNodeChange() {
    final focused = _node.hasFocus;
    if (_focused == focused) return;
    setState(() {
      _focused = focused;
      if (focused) _keyboardFocus = _InputModality.instance.keyboard;
    });
    _reportFocus();
  }

  void _handleHighlightMode(FocusHighlightMode mode) {
    // Only a focused control shows the ring; the mode itself is read live in
    // build, because the platform default flips with mouse connection without
    // notifying listeners.
    if (!mounted || !_focused) return;
    setState(() {});
  }

  void _handleModality() {
    if (!mounted || !_focused || _keyboardFocus) return;
    if (!_InputModality.instance.keyboard) return;
    setState(() => _keyboardFocus = true);
  }

  void _activate() {
    if (!widget.enabled) return;
    widget.onPressed!();
  }

  void _setPressed(bool value) {
    if (_pressed == value || !mounted) return;
    setState(() => _pressed = value);
    widget.onPressedChange?.call(value);
  }

  void _handleHover(bool value) {
    if (_pointerInside == value) return;
    setState(() => _pointerInside = value);
    _reportHover();
  }

  void _handlePressDown() {
    _setPressed(true);
    if (widget.requestFocusOnPress && _node.canRequestFocus) {
      _node.requestFocus();
    }
  }

  // Pointer taps and screen-reader taps both come here, so a popup trigger
  // takes focus either way and focus can return to it when the popup closes.
  /// Whether the last pointer release landed on this control. A tap is
  /// recognised anywhere within the touch slop of the press, so a press
  /// dragged onto the next menu row would otherwise activate the first one.
  /// Carbon's controls are buttons, which only click when released over
  /// themselves.
  bool _releasedInside = true;

  void _handleTapUp(TapUpDetails details) {
    final box = context.findRenderObject();
    _releasedInside =
        box is! RenderBox ||
        !box.hasSize ||
        (Offset.zero & box.size).contains(
          box.globalToLocal(details.globalPosition),
        );
  }

  void _handlePointerTap() {
    final inside = _releasedInside;
    _releasedInside = true;
    if (inside) {
      _handleTap();
    } else {
      _setPressed(false);
    }
  }

  void _handleTap() {
    _setPressed(false);
    if (!widget.enabled) return;
    if (widget.requestFocusOnTap && _node.canRequestFocus) {
      _node.requestFocus();
    }
    _activate();
  }

  @override
  Widget build(BuildContext context) {
    final enabled = widget.enabled;
    final state = CarbonInteractionState(
      hovered: _hovered,
      pressed: enabled && _pressed,
      focused: _focused,
      focusVisible:
          _focused &&
          _isTraditional(FocusManager.instance.highlightMode) &&
          _keyboardFocus,
      enabled: enabled,
    );
    final cursor =
        widget.mouseCursor ??
        (enabled ? SystemMouseCursors.click : SystemMouseCursors.basic);
    // Inside a SelectionArea each Text lays its own I-beam region over the
    // control's, and takes a different cursor only from this style.
    final visual = DefaultSelectionStyle.merge(
      mouseCursor: cursor,
      child: widget.builder(context, state, widget.child),
    );

    // Shortcuts and actions sit outside FocusableActionDetector, which would
    // otherwise add and remove its Shortcuts wrapper whenever enabled flips,
    // reparenting the subtree out from under a Focus scope it depends on.
    return Semantics(
      container: true,
      button: widget.button ? true : null,
      link: widget.link ? true : null,
      role: widget.role,
      enabled: enabled,
      label: widget.label,
      hint: widget.hint,
      value: widget.value,
      tooltip: widget.tooltip,
      selected: widget.selected,
      checked: widget.mixed ? false : widget.checked,
      mixed: widget.mixed ? true : null,
      toggled: widget.toggled,
      expanded: widget.expanded,
      inMutuallyExclusiveGroup: widget.inMutuallyExclusiveGroup,
      onTap: enabled ? _handleTap : null,
      onLongPress: enabled ? widget.onLongPress : null,
      customSemanticsActions: enabled ? widget.customSemanticsActions : null,
      child: Shortcuts(
        shortcuts: _shortcuts,
        // Its focusable:false node would merge into this control's node and
        // mask the detector's focusable flag.
        includeSemantics: false,
        child: Actions(
          actions: _actions,
          child: FocusableActionDetector(
            enabled: enabled || widget.focusableWhenDisabled,
            focusNode: _node,
            autofocus: widget.autofocus,
            mouseCursor: cursor,
            // Tracked here rather than through the detector's hover
            // highlight, which only reports in keyboard highlight mode.
            child: MouseRegion(
              onEnter: (_) => _handleHover(true),
              onExit: (_) => _handleHover(false),
              child: _withSerialTaps(
                enabled,
                GestureDetector(
                  behavior: widget.hitTestBehavior,
                  excludeFromSemantics: true,
                  onTapDown: enabled && !_serial
                      ? (_) => _handlePressDown()
                      : null,
                  onTapCancel: enabled && !_serial
                      ? () => _setPressed(false)
                      : null,
                  onTapUp: enabled && !_serial ? _handleTapUp : null,
                  onTap: enabled && !_serial ? _handlePointerTap : null,
                  onLongPress:
                      enabled &&
                          (widget.onLongPress != null ||
                              widget.cancelOnLongPress)
                      ? () {
                          _setPressed(false);
                          widget.onLongPress?.call();
                        }
                      : null,
                  onSecondaryTap: enabled ? widget.onSecondaryTap : null,
                  // Excluded below the focus detector so its focusable and
                  // focused flags still merge into this control's node.
                  child: widget.excludeChildSemantics
                      ? ExcludeSemantics(child: visual)
                      : visual,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  bool get _serial => widget.onDoublePressed != null;

  // A SerialTapGestureRecognizer reports each press as it lands, where a plain
  // onDoubleTap would hold every single tap back for the double-tap timeout to
  // see whether a second one follows.
  Widget _withSerialTaps(bool enabled, Widget child) {
    // Always mounted, with no recognizers when unused, so toggling the double
    // press handler never reparents the subtree.
    return RawGestureDetector(
      behavior: widget.hitTestBehavior,
      excludeFromSemantics: true,
      gestures: !enabled || !_serial
          ? const <Type, GestureRecognizerFactory>{}
          : <Type, GestureRecognizerFactory>{
              SerialTapGestureRecognizer:
                  GestureRecognizerFactoryWithHandlers<
                    SerialTapGestureRecognizer
                  >(
                    // Primary only, so a secondary click still reaches
                    // onSecondaryTap instead of counting as a tap.
                    () => SerialTapGestureRecognizer(
                      allowedButtonsFilter: (buttons) =>
                          buttons == kPrimaryButton,
                    ),
                    (r) => r
                      ..onSerialTapDown = ((_) => _handlePressDown())
                      ..onSerialTapCancel = ((_) => _setPressed(false))
                      ..onSerialTapUp = _handleSerialTapUp,
                  ),
            },
      child: child,
    );
  }

  void _handleSerialTapUp(SerialTapUpDetails details) {
    final box = context.findRenderObject();
    final inside =
        box is! RenderBox ||
        !box.hasSize ||
        (Offset.zero & box.size).contains(
          box.globalToLocal(details.globalPosition),
        );
    if (!inside) {
      _setPressed(false);
    } else if (details.count.isEven) {
      _setPressed(false);
      widget.onDoublePressed?.call();
    } else {
      _handleTap();
    }
  }
}

class _SwallowRepeatIntent extends Intent {
  const _SwallowRepeatIntent();
}

// An action that reports disabled while the control is disabled, so a
// focusable-while-disabled control lets Enter and Space fall through to
// ancestors instead of swallowing them.
class _ActivateAction<T extends Intent> extends Action<T> {
  _ActivateAction(this._owner);

  final _CarbonInteractionState _owner;

  @override
  bool isEnabled(T intent) => _owner.widget.enabled;

  void notifyEnabledChanged() => notifyActionListeners();

  @override
  Object? invoke(T intent) {
    _owner._activate();
    return null;
  }
}
