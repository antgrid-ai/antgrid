import 'dart:async';

import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../utils/platform_utils.dart';
import 'ab_carbon.dart';

/// What a toast reports, which picks its colour and icon. A failure is
/// [error] and a finished action [success]; anything else is [info].
enum ToastKind { info, success, warning, error }

CarbonNotificationKind _carbonKind(ToastKind kind) => switch (kind) {
  ToastKind.info => CarbonNotificationKind.info,
  ToastKind.success => CarbonNotificationKind.success,
  ToastKind.warning => CarbonNotificationKind.warning,
  ToastKind.error => CarbonNotificationKind.error,
};

/// One toast's content. Rendered by [AppToastHost] as a Carbon toast; the host
/// owns its timer and its close button.
class AppToast {
  const AppToast({
    required this.title,
    this.subtitle,
    this.kind = ToastKind.info,
    this.actionLabel,
    this.onAction,
    this.onTap,
  }) : assert(
         (actionLabel == null) == (onAction == null),
         'an action needs both a label and a callback',
       ),
       assert(
         onAction == null || onTap == null,
         'a card with an action button is not itself pressable',
       );

  /// Often an unbounded program-chosen string (a URL, an exception's
  /// toString()), so the card caps it rather than growing without limit.
  final String title;
  final String? subtitle;
  final ToastKind kind;

  /// A button under the text. Pressing it dismisses the toast first.
  final String? actionLabel;
  final VoidCallback? onAction;

  /// Pressing the card itself, anywhere but its close button: for a toast
  /// that only points somewhere, such as a session. The card closes first.
  /// Unlike [onAction], it does not keep the toast up: it times out as a plain
  /// toast does.
  final VoidCallback? onTap;

  bool _isRepeatOf(AppToast other) =>
      onAction == null &&
      other.onAction == null &&
      onTap == null &&
      other.onTap == null &&
      title == other.title &&
      subtitle == other.subtitle &&
      kind == other.kind;
}

class _ActiveToast {
  _ActiveToast(this.toast, this.duration);
  final AppToast toast;
  final Duration duration;
}

/// Toasts past this many wait out of sight, oldest shown first, behind a
/// counting line, so a burst cannot cover the screen and none is silently
/// lost. A waiting toast's timer starts only once it is shown.
const int _kMaxVisibleToasts = 4;
const int _kMaxToastLines = 3;

const Duration _kDefaultToastDuration = Duration(seconds: 4);

/// The toasts an [AppToastHost] is showing.
///
/// A plain object rather than something read off a widget, so a caller whose
/// widget may be gone by the time its answer lands (a tap that disposes its
/// own row, a reply after a long await) captures it BEFORE the first await
/// and needs no live context afterwards.
class AppToaster extends ChangeNotifier {
  final List<_ActiveToast> _active = [];
  bool _disposed = false;

  /// The toaster of the nearest [AppToastHost], or null outside one. Registers
  /// no dependency, so it is safe to call from a callback.
  static AppToaster? maybeOf(BuildContext context) =>
      context.getInheritedWidgetOfExactType<_AppToastScope>()?.toaster;

  /// Shows [toast], auto-dismissing [duration] after it comes into view.
  ///
  /// A toast with an action ignores [duration] and stays until the user takes
  /// the action or closes it: Carbon keeps actionable toasts up until
  /// dismissed.
  ///
  /// A toast with the same title, subtitle and kind as one already queued,
  /// and no action on either, replaces that one: one card, with a full timer,
  /// in the newest position. A pressable toast never replaces another, since
  /// each carries its own callback.
  void show(AppToast toast, {Duration duration = _kDefaultToastDuration}) {
    // A captured toaster can outlive its owner — a reply landing after the
    // app, or a test's container, has been torn down.
    if (_disposed) return;
    // A repeat REPLACES its entry rather than updating it: the fresh entry gets
    // a fresh widget state and so a fresh timer, while the old card's pending
    // timer or swipe-out lands on an entry no longer queued and does nothing
    // (see [_dismiss]).
    _active.removeWhere((existing) => existing.toast._isRepeatOf(toast));
    _active.add(_ActiveToast(toast, duration));
    notifyListeners();
  }

  /// The single plain-text toast: [message] as the title. [clearPrevious]
  /// dismisses every toast showing first instead of stacking above them.
  void showMessage(
    String message, {
    ToastKind kind = ToastKind.info,
    Duration? duration,
    bool clearPrevious = false,
  }) {
    if (clearPrevious) clear();
    show(
      AppToast(title: message, kind: kind),
      duration: duration ?? _kDefaultToastDuration,
    );
  }

  /// Immediately dismisses every toast, ahead of its own timer.
  void clear() {
    if (_disposed || _active.isEmpty) return;
    _active.clear();
    notifyListeners();
  }

  /// A no-op if [active] is already gone: the close button, a swipe and the
  /// timer can each fire first, and whichever loses does nothing.
  void _dismiss(_ActiveToast active) {
    if (_disposed || !_active.remove(active)) return;
    notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}

/// Renders [toaster]'s toasts above [child]. Mounted once, around the app's
/// Navigator, so a toast outlives its route and sits above every dialog. It
/// brings its own [Overlay] because none of the Navigator's encloses it, and a
/// card's tooltip needs one.
///
/// Being outside every route also puts the toasts outside every route's focus
/// scope, so Tab never reaches them. F6 jumps into the newest toast instead,
/// as it moves between panes in desktop apps; Tab then cycles the toasts'
/// buttons, and F6 again or Escape goes back to where focus was.
class AppToastHost extends StatefulWidget {
  const AppToastHost({super.key, this.toaster, required this.child});

  /// Fixed for the host's lifetime; the host owns one itself when null.
  final AppToaster? toaster;
  final Widget child;

  @override
  State<AppToastHost> createState() => _AppToastHostState();
}

class _AppToastHostState extends State<AppToastHost> {
  AppToaster? _owned;
  final FocusScopeNode _scope = FocusScopeNode(debugLabel: 'AppToastHost');
  FocusNode? _returnTo;
  late final OverlayEntry _entry = OverlayEntry(
    builder: (_) => FocusTraversalGroup(
      policy: ReadingOrderTraversalPolicy(),
      // No semantics node of its own: anything that renders here sits between
      // the overlay and the stack's Positioned, which must be its direct child.
      child: FocusScope(
        node: _scope,
        includeSemantics: false,
        child: ListenableBuilder(
          listenable: _toaster,
          builder: (_, _) =>
              _ToastStackView(toaster: _toaster, onFocusLost: _restoreFocus),
        ),
      ),
    ),
  );

  AppToaster get _toaster => widget.toaster ?? (_owned ??= AppToaster());

  @override
  void initState() {
    super.initState();
    // Early, ahead of the focus tree: the terminal hands F6 to the program
    // running in it, so an ancestor shortcut would never fire over the app's
    // main view. Claimed only while a toast shows, so the rest of the time F6
    // still reaches that program.
    FocusManager.instance.addEarlyKeyEventHandler(_onEarlyKey);
  }

  KeyEventResult _onEarlyKey(KeyEvent event) {
    if (event is! KeyDownEvent || event.logicalKey != LogicalKeyboardKey.f6) {
      return KeyEventResult.ignored;
    }
    final keys = HardwareKeyboard.instance;
    if (keys.isControlPressed ||
        keys.isAltPressed ||
        keys.isMetaPressed ||
        keys.isShiftPressed) {
      return KeyEventResult.ignored;
    }
    if (_scope.hasFocus) {
      _restoreFocus();
      return KeyEventResult.handled;
    }
    if (_toaster._active.isEmpty) return KeyEventResult.ignored;
    // The bottom-most control is the newest toast's: its action when it has
    // one, which is what a keyboard user jumping in usually came for.
    final target = ReadingOrderTraversalPolicy().findLastFocus(
      _scope,
      ignoreCurrentFocus: true,
    );
    if (identical(target, _scope)) return KeyEventResult.ignored;
    _returnTo = FocusManager.instance.primaryFocus;
    target.requestFocus();
    return KeyEventResult.handled;
  }

  /// Puts focus back where F6 found it or, if that is gone, on whatever the
  /// app last focused, so a closed toast never strands the keyboard.
  void _restoreFocus() {
    final target = _returnTo;
    _returnTo = null;
    if (target != null && target.context != null && target.canRequestFocus) {
      target.requestFocus();
    } else if (_scope.hasFocus) {
      _scope.unfocus(disposition: UnfocusDisposition.previouslyFocusedChild);
    }
  }

  @override
  void didUpdateWidget(AppToastHost oldWidget) {
    super.didUpdateWidget(oldWidget);
    assert(
      widget.toaster == oldWidget.toaster,
      'AppToastHost.toaster is fixed',
    );
  }

  @override
  void dispose() {
    FocusManager.instance.removeEarlyKeyEventHandler(_onEarlyKey);
    _entry
      ..remove()
      ..dispose();
    _scope.dispose();
    _owned?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return _AppToastScope(
      toaster: _toaster,
      // Empty space in the toast Overlay hits nothing, so a tap anywhere but
      // on a card falls through to [child].
      child: Stack(
        fit: StackFit.expand,
        children: [
          widget.child,
          Overlay(initialEntries: [_entry]),
        ],
      ),
    );
  }
}

class _AppToastScope extends InheritedWidget {
  const _AppToastScope({required this.toaster, required super.child});

  final AppToaster toaster;

  @override
  bool updateShouldNotify(_AppToastScope oldWidget) =>
      toaster != oldWidget.toaster;
}

/// [AppToaster.showMessage] on the toaster of [context]'s [AppToastHost]. A
/// no-op outside one.
void showAppToast(
  BuildContext context,
  String message, {
  ToastKind kind = ToastKind.info,
  Duration? duration,
  bool clearPrevious = false,
}) => AppToaster.maybeOf(context)?.showMessage(
  message,
  kind: kind,
  duration: duration,
  clearPrevious: clearPrevious,
);

/// [AppToaster.show] on the toaster of [context]'s [AppToastHost]. A no-op
/// outside one.
void showAppToastOverlay(
  BuildContext context, {
  required AppToast toast,
  Duration duration = _kDefaultToastDuration,
}) => AppToaster.maybeOf(context)?.show(toast, duration: duration);

/// [AppToaster.clear] on the toaster of [context]'s [AppToastHost].
void clearAppToasts(BuildContext context) =>
    AppToaster.maybeOf(context)?.clear();

/// Desktop width, Carbon's toast width. A phone toast spans the screen inside
/// the side margins instead.
const double _kDesktopToastWidth = 288;

class _ToastStackView extends StatelessWidget {
  const _ToastStackView({required this.toaster, required this.onFocusLost});

  final AppToaster toaster;
  final VoidCallback onFocusLost;

  @override
  Widget build(BuildContext context) {
    final active = toaster._active;
    // Mounted only while a toast shows, so an idle host adds no second scope
    // beside the screen's own.
    if (active.isEmpty) return const SizedBox.shrink();
    // The host sits above every route, so no screen's Carbon scope reaches it.
    return AbCarbonScope(
      child: Builder(builder: (context) => _buildStack(context, active)),
    );
  }

  Widget _buildStack(BuildContext context, List<_ActiveToast> active) {
    final theme = CarbonTheme.of(context);
    const margin = CarbonSpacing.spacing05;
    // Bottom, not top: the top-right corner holds the window's caption buttons
    // and the context panel's tab bar on desktop. padding excludes whatever
    // the keyboard already covers, so padding + viewInsets is the larger of
    // the system inset and the keyboard rather than their sum.
    final bottom =
        MediaQuery.paddingOf(context).bottom +
        MediaQuery.viewInsetsOf(context).bottom +
        margin;
    final touch = isMobilePlatform;
    final shown = active.length > _kMaxVisibleToasts
        ? active.sublist(0, _kMaxVisibleToasts)
        : active;
    final hidden = active.length - shown.length;
    // The overlay theater hands a bottom/right-only Positioned unbounded
    // width, and the card's flex children assert without a finite max. The
    // clamp also floors at 0: a window dragged below the margins would
    // otherwise produce negative (invalid) constraints.
    final available = (MediaQuery.sizeOf(context).width - margin * 2).clamp(
      0.0,
      double.infinity,
    );
    final column = ConstrainedBox(
      constraints: BoxConstraints(
        maxWidth: touch
            ? available
            : available.clamp(0.0, _kDesktopToastWidth),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        // Oldest first so the newest sits nearest the anchor edge, closest to
        // where the trigger happened.
        children: [
          for (final a in shown)
            Padding(
              key: ObjectKey(a),
              padding: const EdgeInsets.only(top: CarbonSpacing.spacing03),
              child: _DismissingToast(
                active: a,
                onExpire: () => toaster._dismiss(a),
                onFocusLost: onFocusLost,
              ),
            ),
          if (hidden > 0)
            Padding(
              padding: const EdgeInsets.only(top: CarbonSpacing.spacing03),
              child: Semantics(
                container: true,
                liveRegion: true,
                child: Align(
                  alignment: AlignmentDirectional.centerEnd,
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      color: theme.colors.backgroundInverse,
                    ),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: CarbonSpacing.spacing04,
                        vertical: CarbonSpacing.spacing02,
                      ),
                      child: Text(
                        '$hidden more',
                        style: theme.typography.helper.copyWith(
                          color: theme.colors.textInverse,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
    if (touch) {
      return Positioned(
        left: margin,
        right: margin,
        bottom: bottom,
        child: column,
      );
    }
    return Positioned(bottom: bottom, right: margin, child: column);
  }
}

/// Owns the one auto-dismiss [Timer] for [active] (none for a toast with an
/// action, which only the user ends), started when the card is
/// first built and cancelled in [dispose] — bound to the toast's OWN widget
/// lifecycle, so a toast that is queued but never shown (waiting past the
/// visible limit, or a test that ends without a further `pump`) never starts a
/// timer, and one that IS shown has it cancelled the moment the card leaves
/// the tree, however that happens.
///
/// The timer pauses while the pointer is over the card or focus is inside it,
/// and does not run at all while the platform reports screen-reader
/// navigation, because a toast can vanish before it is heard.
class _DismissingToast extends StatefulWidget {
  const _DismissingToast({
    required this.active,
    required this.onExpire,
    required this.onFocusLost,
  });

  final _ActiveToast active;
  final VoidCallback onExpire;

  /// Called when the card leaves while focus is inside it.
  final VoidCallback onFocusLost;

  @override
  State<_DismissingToast> createState() => _DismissingToastState();
}

class _DismissingToastState extends State<_DismissingToast> {
  Timer? _timer;
  bool _hovered = false;
  bool _focused = false;
  bool _screenReader = false;
  bool _closing = false;

  // Touch's extra dismiss gesture. Tracked here rather than on the card
  // because dismissing is a STACK concern.
  double _dragExtent = 0;
  bool _dragging = false;

  static const _kSwipeDismissDistance = 80.0;
  static const _kSwipeFlingVelocity = 600.0;
  static const _kSwipeExitDistance = 400.0;
  static const _kSwipeExitDuration = Duration(milliseconds: 180);

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // Accessibility focus is neither hover nor input focus, so the platform
    // flag is the only signal that someone is navigating by screen reader.
    _screenReader = MediaQuery.maybeAccessibleNavigationOf(context) ?? false;
    _syncTimer();
  }

  @override
  void dispose() {
    _timer?.cancel();
    // However the card goes (close, Escape, its action, a clear), the focused
    // button goes with it and would otherwise leave focus nowhere.
    if (_focused) widget.onFocusLost();
    super.dispose();
  }

  void _syncTimer() {
    if (_closing) return;
    if (widget.active.toast.onAction != null) return;
    if (_hovered || _focused || _screenReader) {
      _timer?.cancel();
      _timer = null;
    } else {
      // A resume restarts the full duration rather than the remainder: the
      // user just showed attention, so a fresh window beats a sliver.
      _timer ??= Timer(widget.active.duration, widget.onExpire);
    }
  }

  void _dismissNow() {
    _closing = true;
    _timer?.cancel();
    widget.onExpire();
  }

  void _onDragStart(DragStartDetails _) => setState(() => _dragging = true);

  void _onDragUpdate(DragUpdateDetails details) =>
      setState(() => _dragExtent += details.delta.dx);

  void _onDragEnd(DragEndDetails details) {
    final velocity = details.velocity.pixelsPerSecond.dx;
    final committed =
        _dragExtent.abs() > _kSwipeDismissDistance ||
        velocity.abs() > _kSwipeFlingVelocity;
    if (!committed) {
      setState(() {
        _dragging = false;
        _dragExtent = 0;
      });
      return;
    }
    // Committed to closing: stop the timer now, but let the exit animation
    // finish before removing the card from the stack.
    _closing = true;
    _timer?.cancel();
    final direction = _dragExtent != 0
        ? _dragExtent.sign
        : (velocity < 0 ? -1.0 : 1.0);
    setState(() {
      _dragging = false;
      _dragExtent = direction * _kSwipeExitDistance;
    });
    Future.delayed(_kSwipeExitDuration, () {
      if (mounted) widget.onExpire();
    });
  }

  @override
  Widget build(BuildContext context) {
    final toast = widget.active.toast;
    final onAction = toast.onAction;
    // The boundary keeps a swipe or a stack change from repainting the card's
    // shadow every frame.
    final card = RepaintBoundary(
      // CarbonToast's text sets no maxLines, so it inherits this cap.
      child: DefaultTextStyle.merge(
        maxLines: _kMaxToastLines,
        overflow: TextOverflow.ellipsis,
        child: CarbonToast(
        kind: _carbonKind(toast.kind),
        title: toast.title,
        subtitle: toast.subtitle,
        action: onAction == null
            ? null
            : CarbonNotificationAction(
                label: toast.actionLabel!,
                kind: CarbonButtonKind.tertiary,
                onPressed: () {
                  _dismissNow();
                  onAction();
                },
              ),
          onClose: _dismissNow,
          closeLabel: 'Dismiss',
        ),
      ),
    );
    final onTap = toast.onTap;
    final body = onTap == null
        ? card
        // The close button inside still wins its own taps: the innermost
        // recognizer takes the gesture.
        : CarbonInteraction(
            label: toast.title,
            onPressed: () {
              _dismissNow();
              onTap();
            },
            builder: (_, s, child) =>
                CarbonFocusRing(visible: s.focusVisible, child: child!),
            child: card,
          );
    final attended = MouseRegion(
      onEnter: (_) {
        _hovered = true;
        _syncTimer();
      },
      onExit: (_) {
        _hovered = false;
        _syncTimer();
      },
      child: Focus(
        canRequestFocus: false,
        skipTraversal: true,
        includeSemantics: false,
        onFocusChange: (focused) {
          _focused = focused;
          _syncTimer();
        },
        onKeyEvent: (_, event) {
          if (event is! KeyDownEvent ||
              event.logicalKey != LogicalKeyboardKey.escape) {
            return KeyEventResult.ignored;
          }
          _dismissNow();
          return KeyEventResult.handled;
        },
        child: body,
      ),
    );
    if (!isMobilePlatform) return attended;
    final reduced = CarbonMotion.reduced(context);
    return GestureDetector(
      onHorizontalDragStart: _onDragStart,
      onHorizontalDragUpdate: _onDragUpdate,
      onHorizontalDragEnd: _onDragEnd,
      // Zero duration WHILE dragging makes the card track the finger 1:1; a
      // real duration once released animates the spring-back or fling-away.
      child: AnimatedContainer(
        duration: _dragging || reduced ? Duration.zero : _kSwipeExitDuration,
        curve: Curves.easeOut,
        transform: Matrix4.translationValues(_dragExtent, 0, 0),
        child: attended,
      ),
    );
  }
}
