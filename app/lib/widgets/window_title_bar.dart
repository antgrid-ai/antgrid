import 'dart:math' as math;

import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../design/ab_carbon.dart';
import '../design/widgets/ab_brand_mark.dart';
import '../navigation/back_intent.dart';
import '../navigation/nav_controller.dart';
import '../providers/providers.dart';
import '../util/detached.dart';
import '../window/window_capabilities.dart';
import '../window/window_chrome.dart';
import 'agent_panel.dart';
import 'carbon_window_controls.dart';
import 'session_search_field.dart';

/// The app-drawn window title bar.
///
/// On Linux this renders as an ordinary in-app row beneath the retained OS bar:
/// no drag region, no controls, no inset. It must still render there — the
/// agent-panel header it replaces is deleted on every desktop platform, so
/// skipping it on Linux would lose the breadcrumb, branch pill and chips.
class WindowTitleBar extends ConsumerWidget {
  const WindowTitleBar({super.key, required this.child});

  // A single child, not a children list: wrapping in a Row here would hand the
  // child unbounded width, and the content row's Spacer/Flexible would throw.
  final Widget child;

  @visibleForTesting
  static const dragRegionKey = Key('window-title-bar-drag');

  @visibleForTesting
  static const insetKey = Key('window-title-bar-inset');

  @visibleForTesting
  static const topResizeKey = Key('window-title-bar-top-resize');

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final content = Padding(
      key: insetKey,
      // Static today. In macOS fullscreen the lights auto-hide and this becomes
      // a dead gap — collapsing it is deferred (see the plan's Deferred list).
      padding: EdgeInsets.only(left: titleBarLeftInset),
      // Both wrappers exist because this bar mounts above every route, outside
      // any Material and any Scaffold. Out here the ambient DefaultTextStyle is
      // WidgetsApp's red-on-yellow error style, and `Text.style` merges with
      // it, so its double underline would survive even a fully-specified
      // style. And a TextField — the session search in the middle —
      // asserts outright on a missing Material ancestor. Transparency, so the
      // Material contributes no paint of its own.
      child: Material(
        type: MaterialType.transparency,
        child: DefaultTextStyle(
          style: Theme.of(context).textTheme.bodyMedium ?? const TextStyle(),
          child: child,
        ),
      ),
    );

    // One scope for everything the bar mounts: the bar sits above every route,
    // outside any other Carbon scope.
    return AbCarbonScope(
      child: Builder(
        builder: (context) {
          final colors = CarbonTheme.of(context).colors;
          return Container(
            height: titleBarHeight,
            decoration: BoxDecoration(
              color: colors.background,
              border: Border(bottom: BorderSide(color: colors.borderSubtle00)),
            ),
            child: appOwnsWindowChrome
                ? Stack(
                    children: [
                      // Beneath the content so buttons keep their taps; the
                      // bar's empty middle is the drag target.
                      Positioned.fill(child: _DragRegion()),
                      Positioned.fill(child: content),
                      if (paintsWindowControls)
                        Positioned(
                          top: 0,
                          left: 0,
                          right: 0,
                          // window_manager's WM_NCCALCSIZE insets the client
                          // rect by 8px on left/right/bottom but leaves the top
                          // flush, so the top edge has no native resize band
                          // and would drag instead.
                          child: MouseRegion(
                            cursor: SystemMouseCursors.resizeUpDown,
                            child: _TopResizeStrip(),
                          ),
                        ),
                    ],
                  )
                : content,
          );
        },
      ),
    );
  }
}

class _TopResizeStrip extends ConsumerWidget {
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final chrome = ref.watch(windowChromeProvider);
    return GestureDetector(
      key: WindowTitleBar.topResizeKey,
      behavior: HitTestBehavior.translucent,
      onPanStart: (_) =>
          detached('WindowTitleBar', 'start resizing', chrome.startResizingTop),
      child: const SizedBox(height: 4),
    );
  }
}

class _DragRegion extends ConsumerWidget {
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final chrome = ref.watch(windowChromeProvider);
    void popUpWindowMenu() =>
        detached('WindowTitleBar', 'window menu', chrome.popUpWindowMenu);
    // No pan-end cleanup: once startDragging() hands the mouse loop to the OS,
    // Flutter never receives the pan-end event, so nothing may depend on it.
    // (The suspected macOS background-drag compounding is handled at init if it
    // reproduces on hardware — see the plan's Deferred list.)
    return GestureDetector(
      key: WindowTitleBar.dragRegionKey,
      behavior: HitTestBehavior.translucent,
      onDoubleTap: () =>
          detached('WindowTitleBar', 'toggle maximize', chrome.toggleMaximize),
      onPanStart: (_) =>
          detached('WindowTitleBar', 'start dragging', chrome.startDragging),
      onSecondaryTap: paintsWindowControls ? popUpWindowMenu : null,
      // Touch/stylus only. A mouse long-press must stay a no-op: the arena
      // hands victory to a long press at 500ms, and a pan only claims it once
      // the drag slop is crossed — so press-hold-then-drag, an ordinary way to
      // move a window, would pop the system menu instead of moving anything.
      child: GestureDetector(
        behavior: HitTestBehavior.translucent,
        supportedDevices: const {
          PointerDeviceKind.touch,
          PointerDeviceKind.stylus,
        },
        onLongPress: paintsWindowControls ? popUpWindowMenu : null,
        child: const SizedBox.expand(),
      ),
    );
  }
}

/// Footprint of one icon-button slot in the bar's leading cluster.
///
/// The square a default-size [CarbonButton.iconOnly] occupies: 32 at compact
/// density, the touch target at touch density (the same `max` the button
/// applies to its own height). Both the placeholder that holds an unpublished
/// slot open and [WindowTitleBarContents._searchGutter]'s reserve measure it
/// from here, so neither can disagree with what the buttons actually occupy.
/// Needs the bar's [AbCarbonScope] above it.
@visibleForTesting
double iconSlotExtent(BuildContext context) {
  final theme = CarbonTheme.of(context);
  return math.max(theme.controlHeight, theme.minTarget);
}

/// Gap between the back/forward buttons and the search box.
const double _searchGap = CarbonSpacing.spacing02 + CarbonSpacing.spacing01;

/// One ghost icon button of the bar, with its tooltip opening below it.
///
/// A null [tooltip] is the disabled slot that has no action to describe, so the
/// below-placed action tooltip is off. [label] stands in as the name, and
/// [CarbonButton.iconOnly]'s own name tooltip still shows it on hover, as it
/// does for every disabled Carbon icon button.
class _BarButton extends StatelessWidget {
  const _BarButton({
    required this.icon,
    required this.label,
    this.tooltip,
    required this.onPressed,
  });

  final CarbonIcons icon;
  final String label;
  final String? tooltip;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    return CarbonTooltip(
      message: tooltip ?? label,
      enabled: tooltip != null,
      preferAbove: false,
      excludeFromSemantics: true,
      child: CarbonButton.iconOnly(
        icon: CarbonIcon(icon),
        semanticLabel: tooltip ?? label,
        onPressed: onPressed,
      ),
    );
  }
}

/// Empty stand-in occupying exactly one [iconSlotExtent], for a pane toggle no
/// route has published. A box that doesn't track the button's real footprint
/// lets the row — and the search box centred under it — shift sideways between
/// routes, which is the drift the always-present slot exists to prevent.
class _PaneSlotPlaceholder extends StatelessWidget {
  const _PaneSlotPlaceholder();

  @override
  Widget build(BuildContext context) =>
      SizedBox.square(dimension: iconSlotExtent(context));
}

/// Everything the bar carries: the icon row, plus the session search
/// pixel-centred over it in a [Stack] — see [build].
///
/// The row's own middle is deliberately empty — it is the primary drag
/// target, and neither VS Code nor Zed centres a window title there.
class WindowTitleBarContents extends ConsumerStatefulWidget {
  const WindowTitleBarContents({super.key});

  @visibleForTesting
  static const chipSlotKey = Key('window-title-bar-chip');

  @visibleForTesting
  static const contextPanelSlotKey = Key('window-title-bar-context-panel');

  @visibleForTesting
  static const sidebarSlotKey = Key('window-title-bar-sidebar');

  @visibleForTesting
  static const searchSlotKey = Key('window-title-bar-search');

  @override
  ConsumerState<WindowTitleBarContents> createState() =>
      _WindowTitleBarContentsState();
}

class _WindowTitleBarContentsState
    extends ConsumerState<WindowTitleBarContents> {
  final _trailingKey = GlobalKey();

  /// Measured width of the trailing cluster (project-action chips like
  /// [RemoteAccessControl]/[RemoteHostChip], the context-panel toggle, and
  /// the window controls) — the centred search box must never extend under
  /// it. Null before the first post-frame measurement, when
  /// [_analyticalReservedRight] stands in instead: it knows nothing about the
  /// CHIPS specifically (their width is text-dependent — "Remote on" vs
  /// "Remote off" vs a machine name — so no formula can predict it the way
  /// [_searchGutter] predicts the leading cluster's fixed icon slots), which
  /// is exactly what let the search box paint the chips over on a narrow
  /// window before this measurement existed: [reservedRight] used to cover
  /// only the window-control strip, so nothing ever held the box back from
  /// the dynamic chips sitting between the elastic gap and those controls.
  double? _measuredTrailingWidth;

  double _analyticalReservedRight() =>
      paintsWindowControls ? kCaptionButtonWidth * 3 : 0.0;

  /// The trailing cluster less its chips: what is the same on every route.
  /// Keep in lockstep with [_titleBarRow]'s trailing children after the chip
  /// slot.
  double _fixedTrailingWidth(BuildContext context) =>
      CarbonSpacing.spacing03 +
      iconSlotExtent(context) + // context-panel slot
      CarbonSpacing.spacing03 +
      _analyticalReservedRight();

  /// Re-measures the trailing cluster after every build in which it might
  /// have changed size (a chip's label flipping between "Remote on"/"Remote
  /// off", a host name changing, the context-panel toggle mounting). Cheap to
  /// call unconditionally: the callback only triggers a rebuild when the
  /// measured width actually moved, so a stable trailing cluster costs one
  /// no-op check per frame, not a rebuild loop.
  void _scheduleTrailingMeasure() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final box = _trailingKey.currentContext?.findRenderObject() as RenderBox?;
      if (box == null || !box.hasSize) return;
      final width = box.size.width;
      if (width != _measuredTrailingWidth) {
        setState(() => _measuredTrailingWidth = width);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final panel = ref.watch(contextPanelControlProvider);
    final sidebar = ref.watch(sidebarControlProvider);

    final nav = ref.watch(navControllerProvider);
    final navNotifier = ref.read(navControllerProvider.notifier);

    _scheduleTrailingMeasure();

    return LayoutBuilder(
      builder: (context, constraints) {
        // Pixel-centred on the bar's own width, the way VS Code centres its
        // command/search box — not in the free space left over between the
        // leading and trailing clusters, which drifts off-centre whenever
        // those two clusters aren't the same width. The ENTIRE trailing
        // cluster bounds the region on the right (measured — see
        // [_measuredTrailingWidth], since the project-action chips in it are
        // text-dependent and no formula can size them the way [_searchGutter]
        // sizes the leading cluster's fixed icon slots), so the box never
        // sits under minimize/maximize/close OR under a chip like "Remote
        // on"/"Remote off"/a host name, and [_searchGutter] keeps it off the
        // leading cluster and the two pane toggles.
        final reservedRight =
            _measuredTrailingWidth ?? _analyticalReservedRight();
        final centerWidth = (constraints.maxWidth - reservedRight).clamp(
          0.0,
          double.infinity,
        );
        final gutter = _searchGutter(context, centerWidth);
        final region = centerWidth - gutter * 2;
        final button = iconSlotExtent(context);
        // Back/forward travel WITH the search box, not with the leading
        // cluster — VS Code centres its ⟵⟶ immediately beside the command
        // box, so the two must move as one unit for the bar to read the same
        // way. [_searchGutter] reserves this cluster's full width, not just
        // the box's, so it never overlaps the sidebar toggle.
        final searchFloor = math.min(
          kSessionSearchPopupMinWidth,
          region,
        );
        final searchWidth = math.min(
          math.max(region - button * 2 - _searchGap, searchFloor),
          kSessionSearchWidth,
        );
        final clusterWidth = button * 2 + _searchGap + searchWidth;
        // Anchored on the bar less only the FIXED part of the trailing cluster,
        // so the chips' text-dependent width — which differs between routes
        // ("Remote" while the policy loads, "Remote off", a host name) — can't
        // slide the cluster sideways on every navigation. The measured reserve
        // still bounds it: only a chip wide enough to reach the cluster pushes
        // it left.
        final anchor =
            (constraints.maxWidth - _fixedTrailingWidth(context)) / 2;
        final left = (anchor - clusterWidth / 2).clamp(
          gutter,
          math.max(gutter, gutter + region - clusterWidth),
        ).toDouble();
        return Stack(
          children: [
            // Under the row, not over it: an overlap the reserve can't prevent
            // must cost the box its pixels, never the row its taps. A text
            // field spanning the bar swallowed both pane toggles at tablet
            // widths, and those are the only way back to a hidden pane. With
            // [_measuredTrailingWidth] known this overlap shouldn't happen —
            // it's the pre-measurement frame (and any transient staleness)
            // this paint order still guards, not the everyday case.
            Positioned(
              left: left,
              top: 0,
              bottom: 0,
              child: Center(
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    // Enabled by history OR by a handler that has something to
                    // unwind, so the chevron lights up with a file open and no
                    // history yet — and stays dark when the mounted-but-idle
                    // tabs are all a press would find. `revision` is bumped
                    // out of band by the registry (registration happens
                    // mid-build), which is why this listens rather than
                    // watching a provider.
                    ListenableBuilder(
                      listenable: ref
                          .watch(backHandlerRegistryProvider)
                          .revision,
                      builder: (context, _) {
                        final hasActive = ref
                            .read(backHandlerRegistryProvider)
                            .hasActive;
                        return _BarButton(
                          icon: CarbonIcons.chevronLeft,
                          label: 'Back',
                          tooltip: 'Back',
                          onPressed: nav.canBack || hasActive
                              ? () => resolveBackIntent(
                                  ref.container,
                                  allowExit: false,
                                )
                              : null,
                        );
                      },
                    ),
                    _BarButton(
                      icon: CarbonIcons.chevronRight,
                      label: 'Forward',
                      tooltip: 'Forward',
                      onPressed: nav.canForward ? navNotifier.forward : null,
                    ),
                    const SizedBox(width: _searchGap),
                    SizedBox(
                      width: searchWidth,
                      height: iconSlotExtent(context),
                      child: const KeyedSubtree(
                        key: WindowTitleBarContents.searchSlotKey,
                        child: SessionSearchField(),
                      ),
                    ),
                  ],
                ),
              ),
            ),
            // Filled, not sized by its children: on macOS the caption block
            // draws nothing, so the row would shrink to the buttons' 32px and
            // ride the top of the bar instead of centring like the cluster.
            Positioned.fill(
              child: _titleBarRow(
                ref: ref,
                sidebar: sidebar,
                panel: panel,
                trailingKey: _trailingKey,
              ),
            ),
          ],
        );
      },
    );
  }

  /// Width held back on EACH side of the centred search cluster (back +
  /// forward + box) so it cannot cover the row's own controls.
  ///
  /// One width for both sides because the cluster is centred: reserving
  /// asymmetrically would shift it off the centre the whole arrangement is
  /// built on. The leading cluster is the wider of the two and its every term
  /// is known without measuring ([iconSlotExtent] covers density and the
  /// touch floor) — keep in lockstep with [_titleBarRow]'s children up to
  /// its elastic middle; the side of the region facing the trailing row holds
  /// only the context-panel slot.
  ///
  /// Yields to the cluster once the free middle falls below its own floor: at
  /// that window width no arrangement both clears the
  /// clusters and leaves a legible box, and the row sits above the cluster for
  /// exactly that case.
  static double _searchGutter(BuildContext context, double centerWidth) {
    final button = iconSlotExtent(context);
    final leading =
        CarbonSpacing.spacing03 +
        AbBrandMark.iconHeight +
        CarbonSpacing.spacing04 +
        button; // sidebar slot
    final clusterFloor =
        button * 2 + // back + forward
        _searchGap +
        kSessionSearchPopupMinWidth;
    return math.max(0.0, math.min(leading, (centerWidth - clusterFloor) / 2));
  }

  Widget _titleBarRow({
    required WidgetRef ref,
    required ({bool hidden, VoidCallback toggle})? sidebar,
    required ({bool hidden, VoidCallback toggle})? panel,
    required GlobalKey trailingKey,
  }) {
    return Row(
      children: [
        const SizedBox(width: CarbonSpacing.spacing03),
        const AbBrandMark.icon(),
        const SizedBox(width: CarbonSpacing.spacing04),
        // Not beside the panel control at the far right: this governs the
        // leftmost zone on screen, and the two pane toggles sitting at the two
        // edges is what makes each one read as belonging to the pane it opens.
        // Slot always occupies its space even while no control is published
        // yet — both desktop routes (WorkspaceShell and NewSessionScreen)
        // publish one, but only from a post-frame callback, so the very first
        // frame after either mounts is briefly null — a widget that appears
        // and disappears here changes how much room the centred search field
        // below has on the left, and it visibly hops sideways between routes
        // as a result. Unlike [WindowTitleBarContents.contextPanelSlotKey],
        // `sidebar` is null only in that brief window (every desktop route
        // publishes a real one once mounted), so a same-footprint placeholder
        // is enough here — there's no route where this button should read as
        // permanently disabled.
        KeyedSubtree(
          key: WindowTitleBarContents.sidebarSlotKey,
          child: sidebar == null
              ? const _PaneSlotPlaceholder()
              : _BarButton(
                  // Pane-visibility convention, shared with the panel control
                  // below: the glyph depicts the CURRENT state, not the result
                  // of clicking it.
                  icon: sidebar.hidden
                      ? CarbonIcons.openPanelLeft
                      : CarbonIcons.openPanelFilledLeft,
                  label: sidebar.hidden ? 'Show projects' : 'Hide projects',
                  tooltip: sidebar.hidden ? 'Show projects' : 'Hide projects',
                  onPressed: sidebar.toggle,
                ),
        ),
        // No breadcrumb here, by design: the session's name belongs above the
        // transcript it names, and the agent bar carries it. Rendering it here
        // too meant a project id appeared in this row on focus and was replaced
        // a frame later by the name one row down, which read as the title
        // sliding out from under the user.
        //
        // The elastic middle carries nothing of its own — the session search
        // is pixel-centred over the whole bar by the Stack in [build], not
        // laid out here, so this is just the gap that keeps the leading and
        // trailing clusters apart and gives the drag region room either side
        // of the search box.
        const Expanded(child: SizedBox.shrink()),
        // Wrapped in one measured group (`trailingKey`) so [build] can reserve
        // exactly its width for the centred search box — see
        // [_WindowTitleBarContentsState._measuredTrailingWidth]. Must stay a
        // single subtree with nothing of the elastic gap or the leading
        // cluster inside it, or the measurement covers more than this cluster
        // actually occupies and over-reserves.
        Row(
          key: trailingKey,
          mainAxisSize: MainAxisSize.min,
          children: [
            // Session controls (mode toggle, agent mark, handler shield, name)
            // live ONLY in the agent bar (`AgentBar`/`agent_panel.dart`) and
            // carry no title-bar fallback: a panel mode that unmounts the
            // agent bar (e.g. an expanded context panel) simply leaves them
            // unreachable until the agent bar is restored, rather than
            // relocating any of them up here.
            KeyedSubtree(
              key: WindowTitleBarContents.chipSlotKey,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: titleBarProjectActions(ref),
              ),
            ),
            const SizedBox(width: CarbonSpacing.spacing03),
            // Always shown, unlike the cluster above: hidden is the DEFAULT
            // panel mode on tablets and phone landscape, and dropping this
            // control at narrow widths would strand exactly those users with
            // no way to bring the context panel back.
            //
            // Slot always renders the SAME button, even on routes with no
            // context panel to toggle (New Session/settings) — a null
            // `onPressed` falls into the button's own disabled styling rather
            // than the button disappearing, which both keeps the bar's right-hand chrome from
            // shifting the centred search field sideways when navigating to
            // and from those routes AND keeps the control visible so it reads
            // as "unavailable here", not missing.
            KeyedSubtree(
              key: WindowTitleBarContents.contextPanelSlotKey,
              child: _BarButton(
                icon: (panel?.hidden ?? true)
                    ? CarbonIcons.openPanelRight
                    : CarbonIcons.openPanelFilledRight,
                label: 'Context panel',
                // Same emphasis in both live states: while hidden this button
                // is the ONLY way back (there is no collapsed strip), so
                // dimming it would make the sole recovery affordance the
                // faintest thing in the bar. No action tooltip while disabled
                // — there's no action for it to describe.
                tooltip: panel == null
                    ? null
                    : (panel.hidden
                          ? 'Show context panel'
                          : 'Hide context panel'),
                onPressed: panel?.toggle,
              ),
            ),
            const SizedBox(width: CarbonSpacing.spacing03),
            const CarbonWindowControls(),
          ],
        ),
      ],
    );
  }
}
