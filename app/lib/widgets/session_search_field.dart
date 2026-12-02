import 'dart:math' as math;

import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../design/ab_carbon.dart';
import '../navigation/nav_controller.dart';
import '../navigation/nav_location.dart';
import '../providers/session_search.dart';
import 'session_search_results.dart';
/// Ceiling for the centred session-search field AND the result popup hung
/// under it. The field shrinks below this on a narrow window; the cap stops a
/// wide one turning a search box into the widest thing in the title bar. The
/// popup measures its own width off the field, so this bounds them together.
const double kSessionSearchWidth = 560;

/// Height at which the search popup stops growing and starts scrolling.
const double kSessionSearchPopupMaxHeight = 420;

/// Floors for a popup measured off its field. The panel takes the field's
/// width and whatever height is free beneath it, so a squeezed title bar or a
/// raised keyboard would otherwise shrink it to a sliver; below these it
/// overhangs instead, which at least keeps rows reachable.
const double kSessionSearchPopupMinWidth = 280;
const double kSessionSearchPopupMinHeight = 160;

/// The DESKTOP session search: a title-bar field that drops a result popup
/// beneath itself. Mobile uses `SessionSearchButton` and its full-screen modal
/// instead — see `session_search_modal.dart` for why the two differ.
///
/// A popup rather than a filter over some list already on screen, because what
/// is being searched usually isn't on screen — sessions span every project and
/// machine, and the field sits in the window title bar, above every route. The
/// popup is what lets the search answer from anywhere and jump straight into a
/// session, instead of quietly rearranging a list the user may not be looking
/// at.
///
/// Takes its [FocusNode] from [sessionSearchFocusProvider] so Ctrl+K can reach
/// it from the shell; only one search surface is ever mounted, so a single
/// shared node is safe.
///
/// A 32 tall [CarbonSearch], the tallest the title bar's row fits.
class SessionSearchField extends ConsumerStatefulWidget {
  const SessionSearchField({super.key});

  @visibleForTesting
  static const popupKey = Key('session-search-popup');

  @override
  ConsumerState<SessionSearchField> createState() => _SessionSearchFieldState();
}

class _SessionSearchFieldState extends ConsumerState<SessionSearchField> {
  static const _gap = CarbonSpacing.spacing02;
  static const _screenMargin = CarbonSpacing.spacing05;

  final _link = LayerLink();
  final _portal = OverlayPortalController();
  late final TextEditingController _controller;
  late final FocusNode _focusNode;

  @override
  void initState() {
    super.initState();
    // Seeded, not bound: the query survives a layout change that swaps which of
    // the two mount points is up, and the field has to come back carrying it.
    _controller = TextEditingController(
      text: ref.read(sessionSearchQueryProvider),
    );
    _focusNode = ref.read(sessionSearchFocusProvider)..addListener(_onFocus);
  }

  @override
  void dispose() {
    // The node is provider-owned and outlives this widget — detach, never
    // dispose.
    _focusNode.removeListener(_onFocus);
    _controller.dispose();
    super.dispose();
  }

  /// Opening on focus (not on the first keystroke) is what makes the popup's
  /// resting state the recent list: click the box and there are already
  /// sessions to pick from; typing only narrows them. It also means Ctrl+K
  /// opens the popup without a second gesture.
  ///
  /// Blur deliberately does NOT close it — the result rows are focusable, so
  /// reaching for one takes focus off the field. The barrier handles the
  /// outside click instead.
  void _onFocus() {
    if (_focusNode.hasFocus) _portal.show();
  }

  void _set(String query) =>
      ref.read(sessionSearchQueryProvider.notifier).set(query);

  void _clear() {
    _controller.clear();
    _set('');
  }

  /// Escape empties a non-empty box and closes an already-empty one, so the one
  /// key does both things a search box is escaped for without the user having
  /// to guess which it will do.
  void _onEscape() {
    if (_controller.text.isEmpty) {
      _dismiss();
      return;
    }
    _clear();
  }

  void _dismiss() {
    _portal.hide();
    _focusNode.unfocus();
  }

  /// The field's on-screen rect, which the popup's barrier leaves uncovered.
  Rect? _fieldRect() {
    final box = context.findRenderObject() as RenderBox?;
    if (box == null || !box.attached || !box.hasSize) return null;
    return box.localToGlobal(Offset.zero) & box.size;
  }

  /// Popup geometry measured off the field itself, rather than fixed.
  ///
  /// Width tracks the field so the panel is exactly as wide as the box that
  /// opened it at either mount point — the title bar's capped 560, mobile's
  /// screen-width row. Height is only what is free below, because mobile puts
  /// the field partway down a canvas with the keyboard up, where a fixed panel
  /// would drop most of its rows behind the keyboard or off the screen.
  ///
  /// The panel hangs downward in both cases; flipping above when the field is
  /// near the bottom is deliberately not handled, since neither mount point
  /// puts it there.
  ({double width, double maxHeight}) _popupBounds(BuildContext overlayContext) {
    const fallback = (width: kSessionSearchWidth, maxHeight: kSessionSearchPopupMaxHeight);
    final box = context.findRenderObject() as RenderBox?;
    final media = MediaQuery.maybeOf(overlayContext);
    if (box == null || !box.hasSize || media == null) return fallback;

    final free =
        media.size.height -
        media.viewInsets.bottom -
        box.localToGlobal(Offset(0, box.size.height)).dy -
        _gap -
        _screenMargin;

    // The floors are themselves capped by the screen: on a small phone a floor
    // wider or taller than the window would be worse than the measurement.
    return (
      width: box.size.width.clamp(
        math.min(kSessionSearchPopupMinWidth, media.size.width),
        kSessionSearchWidth,
      ),
      maxHeight: free.clamp(
        math.min(kSessionSearchPopupMinHeight, media.size.height),
        kSessionSearchPopupMaxHeight,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    // The barrier only catches clicks. A shortcut, a deep link or a
    // notification moves the app under an open popup without one, and the
    // popup would then sit over the new screen's header.
    ref.listen<NavLocation?>(navControllerProvider.select((s) => s.current), (
      prev,
      next,
    ) {
      if (!_portal.isShowing) return;
      // Not a move: the nav controller filling in the session a project switch
      // resolved after the fact — which can land while the user is typing.
      final filledSession =
          prev != null &&
          next != null &&
          prev.sessionId == null &&
          prev == next.copyWith(clearSessionId: true);
      if (!filledSession) _dismiss();
    });
    return OverlayPortal(
      controller: _portal,
      overlayChildBuilder: (overlayContext) {
        final bounds = _popupBounds(overlayContext);
        // The overlay is mounted away from the field's own scope, so the
        // popup brings its own.
        return AbCarbonScope(
          child: _SearchPopupLayer(
            link: _link,
            width: bounds.width,
            maxHeight: bounds.maxHeight,
            fieldRect: _fieldRect,
            onDismiss: _dismiss,
          ),
        );
      },
      child: CompositedTransformTarget(
        link: _link,
        child: CallbackShortcuts(
          bindings: {
            const SingleActivator(LogicalKeyboardKey.escape): _onEscape,
          },
          child: AbCarbonScope(
            child: CarbonSearch(
              controller: _controller,
              focusNode: _focusNode,
              placeholder: 'Search sessions…',
              size: CarbonFieldSize.small,
              // Not debounced: filtering is a local pass over the session
              // cache, so a keystroke costs a rebuild, not a round trip.
              onChanged: _set,
              onCleared: _clear,
            ),
          ),
        ),
      ),
    );
  }
}

/// Everything the popup puts in the overlay: a full-screen dismiss barrier, and
/// the results panel hung under the field by [link].
///
/// `Positioned.fill` at the root because the overlay lays its children out like
/// a Stack — unpositioned, this would be sized by its content and the barrier
/// would cover only the panel.
class _SearchPopupLayer extends StatelessWidget {
  const _SearchPopupLayer({
    required this.link,
    required this.width,
    required this.maxHeight,
    required this.fieldRect,
    required this.onDismiss,
  });

  final LayerLink link;
  final double width;
  final double maxHeight;
  final Rect? Function() fieldRect;
  final VoidCallback onDismiss;

  @override
  Widget build(BuildContext context) {
    return Positioned.fill(
      child: Stack(
        children: [
          // Below the panel in paint order, so a click INSIDE the popup never
          // reaches it, and opaque so a click anywhere else does. The field
          // is the one hole: the popup is open whenever it has focus, so
          // covering it would turn every click that places the caret,
          // selects text or hits the clear button into a dismissal.
          Positioned.fill(
            child: _BarrierHole(
              hole: fieldRect,
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: onDismiss,
              ),
            ),
          ),
          CompositedTransformFollower(
            link: link,
            // Centred under the field rather than anchored to an edge of it:
            // the field is itself centred in the title bar, so an edge anchor
            // would visibly lean the popup off to one side.
            targetAnchor: Alignment.bottomCenter,
            followerAnchor: Alignment.topCenter,
            offset: const Offset(0, _SessionSearchFieldState._gap),
            child: ConstrainedBox(
              constraints: BoxConstraints(
                minWidth: width,
                maxWidth: width,
                // Past this the list scrolls — a tall window must not turn
                // the resting recent list into a full-height wall.
                maxHeight: maxHeight,
              ),
              child: _SearchPanel(onOpened: onDismiss),
            ),
          ),
        ],
      ),
    );
  }
}

/// Misses every hit inside [hole] (global coordinates), so it falls through
/// the overlay to the route beneath instead of reaching [child].
class _BarrierHole extends SingleChildRenderObjectWidget {
  const _BarrierHole({required this.hole, super.child});

  final Rect? Function() hole;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderBarrierHole(hole);

  @override
  void updateRenderObject(
    BuildContext context,
    _RenderBarrierHole renderObject,
  ) => renderObject.hole = hole;
}

class _RenderBarrierHole extends RenderProxyBox {
  _RenderBarrierHole(this.hole);

  Rect? Function() hole;

  @override
  bool hitTest(BoxHitTestResult result, {required Offset position}) {
    if (hole()?.contains(localToGlobal(position)) ?? false) return false;
    return super.hitTest(result, position: position);
  }
}

/// The popup's own chrome around the shared [SessionSearchResults].
class _SearchPanel extends StatelessWidget {
  const _SearchPanel({required this.onOpened});

  final VoidCallback onOpened;

  @override
  Widget build(BuildContext context) {
    final t = CarbonTheme.of(context);
    final level = CarbonLayer.of(context);
    // Carbon's menu surface: the layer fill under a drop shadow, with the
    // optional hairline since the panel floats over same-coloured chrome.
    return DecoratedBox(
      key: SessionSearchField.popupKey,
      decoration: BoxDecoration(
        color: t.layer(level),
        border: Border.all(
          color: t.borderSubtle(level),
          width: CarbonBorders.hairline,
        ),
        boxShadow: [
          BoxShadow(
            color: t.colors.shadow,
            blurRadius: 6,
            offset: const Offset(0, 2),
          ),
        ],
      ),
      // A DecoratedBox does not inset its child for the border, so without
      // this the rows' hover fill would paint over the hairline.
      child: Padding(
        padding: const EdgeInsets.all(CarbonBorders.hairline),
        child: SessionSearchResults(
          onOpened: onOpened,
          // Sized by its content up to the popup's cap, rather than filling a
          // height it was never given.
          shrinkWrap: true,
        ),
      ),
    );
  }
}
