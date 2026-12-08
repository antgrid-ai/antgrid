import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../foundations/icons.dart';
import '../foundations/localizations.dart';
import '../foundations/theme.dart';
import '../foundations/tokens.dart';
import '../primitives/focus_ring.dart';
import '../primitives/interaction.dart';
import '../primitives/option.dart';

/// Where a tab list's variant draws its selected indicator.
enum CarbonTabsVariant {
  /// Tabs sit on the page with a 2px bottom rule under the selected tab.
  line,

  /// Filled tabs with a 3px top rule on the selected tab; the selected tab
  /// takes the fill of the layer it sits on so it joins the panel below.
  contained,
}

/// How keyboard focus relates to selection in a roving-focus group.
enum CarbonActivationMode {
  /// Arrow, Home and End keys move focus and select in one step. Use when
  /// switching is instant and cheap.
  automatic,

  /// Arrow, Home and End keys only move focus; Enter or Space (or a click)
  /// selects. Use when selecting loads content or has side effects, so
  /// arrowing across the list does not trigger every panel.
  manual,
}

/// The tab list: a single row of tabs with a roving tab stop.
///
/// Only the list is provided. The host owns the selected [value] and composes
/// the content, typically with [CarbonTabPanels], which keeps hidden panes
/// mounted (so scroll position and field text survive) while muting their
/// tickers and removing them from focus.
///
/// Keyboard contract:
/// * The list is one tab stop. Tab always enters on the selected tab (the
///   first enabled one when nothing is selected) and leaves past the list;
///   focus that was moved without selecting is not remembered once it leaves.
/// * Left and Right move focus to the previous and next enabled tab, wrapping
///   at the ends; the two swap in right-to-left layouts. Home and End jump to
///   the first and last enabled tab.
/// * With [CarbonActivationMode.automatic] moving focus selects the tab. With
///   [CarbonActivationMode.manual] focus moves alone and Enter or Space
///   selects. A click or tap always selects.
///
/// When the tabs are wider than the list they scroll horizontally, with
/// backward and forward buttons at the ends. The focused and selected tabs are
/// scrolled into view. [wheelScrollsSideways] lets a vertical mouse wheel
/// scroll them too. A label wider than the whole list wraps inside its tab.
///
/// Tabs are identified by [CarbonOption.value]; a disabled option is shown but
/// cannot be focused or selected. [CarbonOption.icon] shows after the label,
/// [CarbonOption.leading] before it.
///
/// [CarbonOption.secondaryLabel] shows quietly after the label on one line in
/// line tabs, and as a second line under it in contained tabs. A tab is spoken
/// as its [CarbonOption.semanticLabel] (or label), then the secondary label.
class CarbonTabs<T> extends StatefulWidget {
  const CarbonTabs({
    super.key,
    required this.tabs,
    required this.value,
    required this.onChanged,
    this.variant = CarbonTabsVariant.line,
    this.activation = CarbonActivationMode.automatic,
    this.semanticLabel,
    this.onClose,
    this.closeLabelBuilder,
    this.onReselect,
    this.wheelScrollsSideways = false,
    this.joinedTo,
  }) : assert(
         joinedTo == null || variant == CarbonTabsVariant.contained,
         'joinedTo is only valid with CarbonTabsVariant.contained.',
       );

  final List<CarbonOption<T>> tabs;

  /// Fills the selected tab with this colour so it reads as part of the surface
  /// below the strip, for tabs that sit on a terminal whose ground colour is
  /// not a Carbon layer. Only valid with [CarbonTabsVariant.contained].
  ///
  /// A joined list draws no top rule or dividers. Unselected tabs paint no fill
  /// at rest, so the host's own band shows through, and take the layer hover
  /// colour while hovered.
  final Color? joinedTo;

  /// Makes every enabled tab dismissible. Called with the tab's value when its
  /// close glyph is pressed or Delete is pressed on the focused tab; the host
  /// decides whether to remove it and where selection and focus go next.
  /// Closing never selects the tab.
  final ValueChanged<T>? onClose;

  /// Names the close action a screen reader offers on a tab, given the tab's
  /// accessible name. Defaults to `Close name` from the localizations.
  final String Function(String name)? closeLabelBuilder;

  /// The selected tab's value. A value no tab carries selects nothing.
  final T? value;

  /// Called with the tab the user selected. Never called for the tab that is
  /// already selected.
  final ValueChanged<T> onChanged;

  /// Called with the selected tab's value when it is clicked, tapped, or
  /// activated with Enter or Space again, so the host can hand focus back to
  /// the content the tab shows. Arrow, Home and End never call it.
  final ValueChanged<T>? onReselect;

  /// Lets a vertical mouse wheel scroll an overflowing list sideways, for
  /// mice with no horizontal wheel. Off by default, as on the web: the list
  /// then scrolls only for horizontal deltas (Shift+wheel, trackpads), and a
  /// vertical wheel goes to whatever scrolls around the list.
  final bool wheelScrollsSideways;

  final CarbonTabsVariant variant;
  final CarbonActivationMode activation;

  /// Names the tab list for assistive technology.
  final String? semanticLabel;

  @override
  State<CarbonTabs<T>> createState() => _CarbonTabsState<T>();
}

class _CarbonTabsState<T> extends State<CarbonTabs<T>> {
  final Map<Object?, FocusNode> _nodes = <Object?, FocusNode>{};
  final ScrollController _scroll = ScrollController();
  final GlobalKey _viewportKey = GlobalKey();

  // Last tab that held focus while the list had it; the tab stop when manual
  // focus differs from selection. Cleared when focus leaves the list. The flag
  // exists because null is a legal tab value and cannot double as "no stop".
  Object? _stop;
  bool _hasStop = false;
  bool _overflow = false;
  bool _canBack = false;
  bool _canForward = false;
  double _buttonExtent = 32;

  @override
  void initState() {
    super.initState();
    _syncNodes();
    _revealAfterFrame(widget.value, animate: false);
  }

  @override
  void didUpdateWidget(CarbonTabs<T> oldWidget) {
    super.didUpdateWidget(oldWidget);
    _syncNodes();
    if (widget.value != oldWidget.value) _revealAfterFrame(widget.value);
  }

  @override
  void dispose() {
    for (final node in _nodes.values) {
      node.dispose();
    }
    _scroll.dispose();
    super.dispose();
  }

  void _syncNodes() {
    final values = <Object?>{for (final t in widget.tabs) t.value};
    assert(
      values.length == widget.tabs.length,
      'CarbonTabs values must be distinct.',
    );
    for (final v in values) {
      _nodes.putIfAbsent(v, () => FocusNode(debugLabel: 'CarbonTab'));
    }
    final stale = _nodes.keys.where((k) => !values.contains(k)).toList();
    if (stale.isEmpty) return;
    final removed = <FocusNode>[for (final k in stale) _nodes.remove(k)!];
    // The removed tabs' interaction widgets still hold these nodes until the
    // next build unmounts them.
    SchedulerBinding.instance.addPostFrameCallback((_) {
      for (final node in removed) {
        node.dispose();
      }
    });
    if (_hasStop && stale.contains(_stop)) _clearStop();
  }

  void _clearStop() {
    _stop = null;
    _hasStop = false;
  }

  int _indexOf(Object? value) {
    for (var i = 0; i < widget.tabs.length; i++) {
      if (widget.tabs[i].value == value) return i;
    }
    return -1;
  }

  int _focusedIndex() {
    for (var i = 0; i < widget.tabs.length; i++) {
      if (_nodes[widget.tabs[i].value]?.hasFocus ?? false) return i;
    }
    return -1;
  }

  int _stopIndex(int selected) {
    final tabs = widget.tabs;
    var i = _hasStop ? _indexOf(_stop) : -1;
    if (i >= 0 && tabs[i].enabled) return i;
    i = selected;
    if (i >= 0 && tabs[i].enabled) return i;
    return tabs.indexWhere((t) => t.enabled);
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is KeyUpEvent) return KeyEventResult.ignored;
    final keyboard = HardwareKeyboard.instance;
    if (keyboard.isControlPressed ||
        keyboard.isAltPressed ||
        keyboard.isMetaPressed ||
        keyboard.isShiftPressed) {
      return KeyEventResult.ignored;
    }
    final current = _focusedIndex();
    if (current < 0) return KeyEventResult.ignored;
    final rtl = Directionality.of(context) == TextDirection.rtl;
    final key = event.logicalKey;
    int target;
    if (key == LogicalKeyboardKey.arrowRight) {
      target = _step(current, rtl ? -1 : 1);
    } else if (key == LogicalKeyboardKey.arrowLeft) {
      target = _step(current, rtl ? 1 : -1);
    } else if (key == LogicalKeyboardKey.home) {
      target = widget.tabs.indexWhere((t) => t.enabled);
    } else if (key == LogicalKeyboardKey.end) {
      target = widget.tabs.lastIndexWhere((t) => t.enabled);
    } else if (key == LogicalKeyboardKey.delete && widget.onClose != null) {
      final tab = widget.tabs[current];
      if (!tab.enabled) return KeyEventResult.ignored;
      widget.onClose!(tab.value);
      return KeyEventResult.handled;
    } else {
      return KeyEventResult.ignored;
    }
    if (target < 0) return KeyEventResult.handled;
    final tab = widget.tabs[target];
    _nodes[tab.value]?.requestFocus();
    if (widget.activation == CarbonActivationMode.automatic) {
      _select(tab);
    }
    return KeyEventResult.handled;
  }

  int _step(int from, int direction) {
    final tabs = widget.tabs;
    for (var n = 1; n <= tabs.length; n++) {
      final i = (from + direction * n) % tabs.length;
      final j = i < 0 ? i + tabs.length : i;
      if (tabs[j].enabled) return j;
    }
    return -1;
  }

  void _select(CarbonOption<T> tab) {
    if (!tab.enabled || tab.value == widget.value) return;
    widget.onChanged(tab.value);
  }

  /// A press or Enter/Space on a tab, as opposed to arrowing onto it.
  void _activate(CarbonOption<T> tab) {
    if (!tab.enabled) return;
    if (tab.value == widget.value) {
      widget.onReselect?.call(tab.value);
    } else {
      widget.onChanged(tab.value);
    }
  }

  void _onPointerSignal(PointerSignalEvent event) {
    if (event is! PointerScrollEvent || !_scroll.hasClients) return;
    final delta = event.scrollDelta;
    if (delta.dy == 0 || delta.dx.abs() >= delta.dy.abs()) return;
    final position = _scroll.position;
    final target = (position.pixels + delta.dy).clamp(
      position.minScrollExtent,
      position.maxScrollExtent,
    );
    // At an end, leave the wheel to an enclosing vertical scroll view. The
    // list's own scrollable sits deeper and registers first when Shift flips
    // the wheel onto its axis, so that case never reaches this handler.
    if (target == position.pixels) return;
    GestureBinding.instance.pointerSignalResolver.register(event, (e) {
      if (!_scroll.hasClients) return;
      // Down and right both move toward the end of the list, in either
      // reading direction.
      _scroll.position.pointerScroll((e as PointerScrollEvent).scrollDelta.dy);
    });
  }

  void _handleTabFocus(Object? value, bool focused) {
    if (!focused) return;
    if (!_hasStop || _stop != value) {
      setState(() {
        _stop = value;
        _hasStop = true;
      });
    }
    _revealAfterFrame(value);
  }

  void _handleGroupFocus(bool focused) {
    if (focused || !_hasStop) return;
    setState(_clearStop);
  }

  void _revealAfterFrame(Object? value, {bool animate = true}) {
    SchedulerBinding.instance.addPostFrameCallback((_) {
      if (mounted) _reveal(value, animate: animate);
    });
  }

  void _reveal(Object? value, {required bool animate}) {
    final tabBox = _nodes[value]?.context?.findRenderObject();
    final viewBox = _viewportKey.currentContext?.findRenderObject();
    if (tabBox is! RenderBox || viewBox is! RenderBox) return;
    if (!tabBox.attached || !tabBox.hasSize || !viewBox.hasSize) return;
    if (!_scroll.hasClients) return;
    final tab = tabBox.localToGlobal(Offset.zero) & tabBox.size;
    final view = viewBox.localToGlobal(Offset.zero) & viewBox.size;
    var shift = 0.0;
    if (tab.width >= view.width || tab.left < view.left) {
      shift = view.left - tab.left;
    } else if (tab.right > view.right) {
      shift = view.right - tab.right;
    }
    if (shift == 0) return;
    final position = _scroll.position;
    final reversed = position.axisDirection == AxisDirection.left;
    final target = (position.pixels + (reversed ? shift : -shift)).clamp(
      position.minScrollExtent,
      position.maxScrollExtent,
    );
    _scrollTo(target, animate: animate);
  }

  void _scrollTo(double target, {required bool animate}) {
    final position = _scroll.position;
    final duration = animate
        ? CarbonMotion.resolve(context, CarbonMotion.moderate01)
        : Duration.zero;
    if (duration == Duration.zero) {
      position.jumpTo(target);
      return;
    }
    unawaited(
      position
          .animateTo(target, duration: duration, curve: CarbonMotion.standard)
          .then<void>((_) {}, onError: (Object _) {}),
    );
  }

  void _page(int direction) {
    if (!_scroll.hasClients) return;
    final position = _scroll.position;
    final target = (position.pixels + direction * position.viewportDimension * 0.75)
        .clamp(position.minScrollExtent, position.maxScrollExtent);
    _scrollTo(target, animate: true);
  }

  void _updateMetrics(ScrollMetrics m) {
    final content = m.viewportDimension + m.maxScrollExtent - m.minScrollExtent;
    // A button only takes width while it is shown, so the room the tabs have
    // is the viewport plus whichever buttons are currently out.
    final full =
        m.viewportDimension +
        (_canBack ? _buttonExtent : 0) +
        (_canForward ? _buttonExtent : 0);
    final overflow = content > full + 0.5;
    final back = overflow && m.pixels > m.minScrollExtent + 0.5;
    final forward = overflow && m.pixels < m.maxScrollExtent - 0.5;
    if (overflow == _overflow && back == _canBack && forward == _canForward) {
      return;
    }
    void apply() {
      if (!mounted) return;
      final overflowChanged = overflow != _overflow;
      setState(() {
        _overflow = overflow;
        _canBack = back;
        _canForward = forward;
      });
      // The buttons narrow the viewport, which can push the tab that was in
      // view under them.
      if (overflowChanged) {
        _revealAfterFrame(_hasStop ? _stop : widget.value, animate: false);
      }
    }

    if (SchedulerBinding.instance.schedulerPhase ==
        SchedulerPhase.persistentCallbacks) {
      SchedulerBinding.instance.addPostFrameCallback((_) => apply());
    } else {
      apply();
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = CarbonTheme.of(context);
    final level = CarbonLayer.of(context);
    final loc = CarbonLocalizations.of(context);
    final contained = widget.variant == CarbonTabsVariant.contained;
    final height = math.max(theme.isTouch ? theme.touchTarget : 40.0, theme.minTarget);
    // Carbon's overflow buttons are 40 wide on line tabs and 48 on contained
    // tabs; touch density never goes below the finger target.
    _buttonExtent = math.max(theme.minTarget, contained ? 48.0 : 40.0);

    final selected = _indexOf(widget.value);
    final stop = _stopIndex(selected);
    for (var i = 0; i < widget.tabs.length; i++) {
      _nodes[widget.tabs[i].value]?.skipTraversal = i != stop;
    }

    final scroller = LayoutBuilder(
      builder: (context, constraints) {
        final maxTab = constraints.maxWidth;
        return NotificationListener<ScrollMetricsNotification>(
          onNotification: (n) {
            _updateMetrics(n.metrics);
            return false;
          },
          child: NotificationListener<ScrollNotification>(
            onNotification: (n) {
              if (n.depth == 0) _updateMetrics(n.metrics);
              return false;
            },
            child: ScrollConfiguration(
              behavior: ScrollConfiguration.of(
                context,
              ).copyWith(scrollbars: false),
              child: SingleChildScrollView(
                key: _viewportKey,
                controller: _scroll,
                scrollDirection: Axis.horizontal,
                child: Semantics(
                  role: SemanticsRole.tabBar,
                  container: true,
                  explicitChildNodes: true,
                  label: widget.semanticLabel,
                  child: IntrinsicHeight(
                  child: _PixelAlign(
                  devicePixelRatio: MediaQuery.devicePixelRatioOf(context),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: <Widget>[
                      for (var i = 0; i < widget.tabs.length; i++) ...<Widget>[
                        // Carbon puts a 1px gap between line tabs; abutting them
                        // lets the bottom underline run unbroken.
                        ConstrainedBox(
                          constraints: BoxConstraints(maxWidth: maxTab),
                          child: _PixelSnap(
                            devicePixelRatio: MediaQuery.devicePixelRatioOf(
                              context,
                            ),
                            child: _Tab(
                            option: widget.tabs[i],
                            selected: i == selected,
                            divider:
                                i > 0 &&
                                i != selected &&
                                i - 1 != selected &&
                                widget.joinedTo == null,
                            focusNode: _nodes[widget.tabs[i].value]!,
                            contained: contained,
                            joinedTo: widget.joinedTo,
                            level: level,
                            height: height,
                            onSelect: () => _activate(widget.tabs[i]),
                            onClose: widget.onClose == null
                                ? null
                                : () => widget.onClose!(widget.tabs[i].value),
                            closeLabelBuilder: widget.closeLabelBuilder,
                            onFocusChange: (f) =>
                                _handleTabFocus(widget.tabs[i].value, f),
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                  ),
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );

    Widget scrollButton({required bool back}) {
      return ExcludeFocus(
        child: CarbonInteraction(
          onPressed: () => _page(back ? -1 : 1),
          label: back ? loc.scrollBackward : loc.scrollForward,
          excludeChildSemantics: true,
          builder: (context, state, _) {
            // Joined tabs sit see-through on the band, so the buttons do too,
            // and take the band's hover and press like an unselected tab.
            final joined = widget.joinedTo != null;
            final fill = joined
                ? (state.pressed
                      ? theme.layerActive(level - 1)
                      : state.hovered
                      ? theme.layerHover(level - 1)
                      : null)
                : state.pressed
                ? (contained
                      ? _layerAccentActive(theme, level)
                      : theme.colors.backgroundActive)
                : state.hovered
                ? (contained
                      ? _layerAccentHover(theme, level)
                      : theme.colors.backgroundHover)
                : (contained
                      ? _layerAccent(theme, level)
                      : theme.colors.background);
            return Container(
              width: _buttonExtent,
              height: height,
              color: fill,
              alignment: Alignment.center,
              child: CarbonIcon(
                back ? CarbonIcons.chevronLeft : CarbonIcons.chevronRight,
                size: theme.iconSize,
                color: theme.colors.iconPrimary,
              ),
            );
          },
        ),
      );
    }

    final list = Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        if (_canBack) scrollButton(back: true),
        Expanded(
          child: widget.wheelScrollsSideways
              ? Listener(onPointerSignal: _onPointerSignal, child: scroller)
              : scroller,
        ),
        if (_canForward) scrollButton(back: false),
      ],
    );

    return Focus(
      canRequestFocus: false,
      skipTraversal: true,
      onKeyEvent: _onKey,
      onFocusChange: _handleGroupFocus,
      child: list,
    );
  }
}

class _Tab extends StatefulWidget {
  const _Tab({
    required this.option,
    required this.selected,
    required this.divider,
    required this.focusNode,
    required this.contained,
    required this.joinedTo,
    required this.level,
    required this.height,
    required this.onSelect,
    required this.onFocusChange,
    required this.onClose,
    required this.closeLabelBuilder,
  });

  final CarbonOption<Object?> option;
  final bool selected;

  /// Whether a contained tab draws the rule on its leading edge. Carbon
  /// separates contained tabs with a leading rule only, and drops it on both
  /// sides of the selected tab (tabs.scss: `nav-item--selected + nav-item`).
  final bool divider;
  final FocusNode focusNode;
  final bool contained;
  final Color? joinedTo;
  final int level;
  final double height;
  final VoidCallback onSelect;
  final ValueChanged<bool> onFocusChange;
  final VoidCallback? onClose;
  final String Function(String name)? closeLabelBuilder;

  @override
  State<_Tab> createState() => _TabState();
}

class _TabState extends State<_Tab> {
  bool _tabHovered = false;
  bool _closeHovered = false;

  void _setTabHover(bool v) {
    if (_tabHovered != v) setState(() => _tabHovered = v);
  }

  void _setCloseHover(bool v) {
    if (_closeHovered != v) setState(() => _closeHovered = v);
  }

  Widget _content(CarbonThemeData theme, Color textColor, Color iconColor) {
    final option = widget.option;
    final contained = widget.contained;
    final secondary = option.secondaryLabel;
    final labelText = Text(
      option.label,
      style: theme.typography.control.copyWith(color: textColor),
    );
    // Contained tabs follow Carbon (primary when selected); line tabs stay
    // secondary, the app's counts use.
    final secondaryColor = !option.enabled
        ? theme.colors.textDisabled
        : (contained && widget.selected)
        ? theme.colors.textPrimary
        : theme.colors.textSecondary;
    final Widget text;
    if (secondary == null) {
      text = labelText;
    } else if (contained) {
      text = Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          labelText,
          Text(
            secondary,
            style: theme.typography.label.copyWith(color: secondaryColor),
          ),
        ],
      );
    } else {
      text = Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Flexible(child: labelText),
          const SizedBox(width: CarbonSpacing.spacing03),
          Text(
            secondary,
            style: theme.typography.control.copyWith(color: secondaryColor),
          ),
        ],
      );
    }
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        if (option.leading != null) ...<Widget>[
          option.leading!,
          const SizedBox(width: CarbonSpacing.spacing03),
        ],
        Flexible(child: text),
        if (option.icon != null) ...<Widget>[
          SizedBox(
            width: contained
                ? CarbonSpacing.spacing05
                : CarbonSpacing.spacing03,
          ),
          IconTheme(
            data: IconThemeData(color: iconColor, size: theme.iconSize),
            child: option.icon!,
          ),
        ],
      ],
    );
  }

  /// The tab's fill and rule.
  Widget _frame(
    CarbonThemeData theme,
    bool hovered,
    Widget child, {
    required bool leadingRule,
  }) {
    final colors = theme.colors;
    final selected = widget.selected;
    final enabled = widget.option.enabled;
    final level = widget.level;
    final Color? fill;
    final BoxBorder border;
    const transparent = Color(0x00000000);
    final joinedTo = widget.joinedTo;
    if (joinedTo != null) {
      // An unselected joined tab is see-through, so its hover belongs to the
      // band beneath it: the layer below this one.
      fill = selected
          ? joinedTo
          : hovered
          ? theme.layerHover(level - 1)
          : null;
      border = const Border();
    } else if (widget.contained) {
      fill = selected
          ? theme.layer(level)
          : hovered
          ? _layerAccentHover(theme, level)
          : _layerAccent(theme, level);
      border = BorderDirectional(
        top: BorderSide(
          color: selected && enabled ? colors.borderInteractive : transparent,
          width: CarbonBorders.selectedTab,
        ),
        start: leadingRule
            ? BorderSide(
                color: theme.borderStrong(level),
                width: CarbonBorders.hairline,
              )
            : BorderSide.none,
      );
    } else {
      fill = null;
      border = Border(
        bottom: BorderSide(
          color: selected && enabled
              ? colors.borderInteractive
              : (hovered && enabled
                    ? theme.borderStrong(level)
                    : theme.borderSubtle(level)),
          width: CarbonBorders.indicator,
        ),
      );
    }
    return DecoratedBox(
      decoration: BoxDecoration(color: fill, border: border),
      child: child,
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = CarbonTheme.of(context);
    final colors = theme.colors;
    final option = widget.option;
    final enabled = option.enabled;
    final selected = widget.selected;
    final hovered = enabled && (_tabHovered || _closeHovered);
    final name = option.semanticLabel ?? option.label;
    final secondary = option.secondaryLabel;
    final spokenName = secondary == null ? name : '$name, $secondary';
    final Color textColor = !enabled
        ? colors.textDisabled
        : (selected || hovered)
        ? colors.textPrimary
        : colors.textSecondary;
    final Color iconColor = enabled ? textColor : colors.iconDisabled;
    final onClose = widget.onClose;
    final closeLabel = (widget.closeLabelBuilder ??
        (String n) => '${CarbonLocalizations.of(context).close} $n')(name);

    final tab = CarbonInteraction(
      onPressed: enabled ? widget.onSelect : null,
      focusNode: widget.focusNode,
      requestFocusOnTap: true,
      requestFocusOnPress: true,
      onFocusChange: widget.onFocusChange,
      onHoverChange: _setTabHover,
      button: false,
      role: SemanticsRole.tab,
      label: spokenName,
      selected: selected,
      excludeChildSemantics: true,
      // A tab bar may hold only tabs, so the glyph cannot be its own node;
      // screen readers reach closing as an action on the tab.
      customSemanticsActions: onClose == null
          ? null
          : {CustomSemanticsAction(label: closeLabel): onClose},
      builder: (context, state, _) {
        final label = CarbonFocusRing(
          // Carbon outlines a tab on :active as well as :focus.
          visible: state.focusVisible || state.pressed,
          child: Padding(
            padding: EdgeInsetsDirectional.only(
              start: CarbonSpacing.spacing05,
              end: widget.onClose != null ? 0 : CarbonSpacing.spacing05,
              top: CarbonSpacing.spacing03,
              bottom: CarbonSpacing.spacing03,
            ),
            child: Center(
              widthFactor: 1,
              child: _content(theme, textColor, iconColor),
            ),
          ),
        );
        return ConstrainedBox(
          constraints: BoxConstraints(minHeight: widget.height),
          // A dismissible tab is framed around the label and close target
          // together, in build below.
          child: onClose != null
              ? label
              : _frame(
                  theme,
                  hovered,
                  leadingRule: widget.divider && widget.contained,
                  label,
                ),
        );
      },
    );
    if (onClose == null) return tab;

    // 8 before the glyph, 16 after (Dismissible tab structure). Touch widens
    // the target toward the label so the glyph keeps its 16 from the edge.
    final closeWidth = math.max(
      CarbonSpacing.spacing03 + 16 + CarbonSpacing.spacing05,
      theme.minTarget,
    );
    Widget glyph(Color color) => SizedBox(
      width: closeWidth,
      child: Align(
        alignment: AlignmentDirectional.centerEnd,
        child: Padding(
          padding: const EdgeInsetsDirectional.only(
            end: CarbonSpacing.spacing05,
          ),
          child: CarbonIcon(CarbonIcons.close, size: 16, color: color),
        ),
      ),
    );
    final Widget close;
    if (!enabled) {
      close = ExcludeSemantics(child: glyph(colors.iconDisabled));
    } else {
      close = ExcludeSemantics(
        child: ExcludeFocus(
          child: CarbonInteraction(
            onPressed: onClose,
            onHoverChange: _setCloseHover,
            builder: (context, closeState, _) {
              final active = selected || hovered || closeState.pressed;
              return glyph(active ? colors.iconPrimary : colors.iconSecondary);
            },
          ),
        ),
      );
    }
    // The fill is painted once behind both regions: two adjacent filled boxes
    // leave an anti-aliased seam at their fractional shared edge that shows
    // the strip's darker background as a thin line.
    return _frame(
      theme,
      hovered,
      leadingRule: widget.divider && widget.contained,
      Row(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[Flexible(child: tab), close],
      ),
    );
  }
}

/// Lays its child out, then widens it to a whole number of physical pixels so
/// neighbouring tabs abut on a pixel boundary instead of blending across a
/// fractional one.
class _PixelSnap extends SingleChildRenderObjectWidget {
  const _PixelSnap({required this.devicePixelRatio, super.child});

  final double devicePixelRatio;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderPixelSnap(devicePixelRatio);

  @override
  void updateRenderObject(BuildContext context, _RenderPixelSnap renderObject) {
    renderObject.devicePixelRatio = devicePixelRatio;
  }
}

class _RenderPixelSnap extends RenderProxyBox {
  _RenderPixelSnap(this._devicePixelRatio);

  double _devicePixelRatio;
  set devicePixelRatio(double value) {
    if (_devicePixelRatio == value) return;
    _devicePixelRatio = value;
    markNeedsLayout();
  }

  double _snap(double width, double maxWidth) {
    // Text widths carry float32 noise well above 1e-6, so a width that is
    // already whole needs this much slack not to grow by a pixel.
    final up = (width * _devicePixelRatio - 1e-3).ceilToDouble() /
        _devicePixelRatio;
    if (up <= maxWidth) return up;
    return (maxWidth * _devicePixelRatio).floorToDouble() / _devicePixelRatio;
  }

  BoxConstraints _tight(BoxConstraints constraints, double width) =>
      constraints.copyWith(minWidth: width, maxWidth: width);

  @override
  void performLayout() {
    final child = this.child;
    if (child == null) {
      size = constraints.smallest;
      return;
    }
    child.layout(constraints, parentUsesSize: true);
    final width = _snap(child.size.width, constraints.maxWidth);
    if (width != child.size.width && width.isFinite) {
      child.layout(_tight(constraints, width), parentUsesSize: true);
    }
    size = child.size;
  }

  @override
  Size computeDryLayout(BoxConstraints constraints) {
    final child = this.child;
    if (child == null) return constraints.smallest;
    final dry = child.getDryLayout(constraints);
    final width = _snap(dry.width, constraints.maxWidth);
    if (width == dry.width || !width.isFinite) return dry;
    return child.getDryLayout(_tight(constraints, width));
  }
}

/// Paints its child shifted by under half a device pixel so it lands on the
/// pixel grid wherever the list is scrolled: snapped tab widths still blend
/// at their shared edges when a fractional scroll offset moves every edge
/// off the grid.
class _PixelAlign extends SingleChildRenderObjectWidget {
  const _PixelAlign({required this.devicePixelRatio, super.child});

  final double devicePixelRatio;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderPixelAlign(devicePixelRatio);

  @override
  void updateRenderObject(BuildContext context, _RenderPixelAlign renderObject) {
    renderObject.devicePixelRatio = devicePixelRatio;
  }
}

class _RenderPixelAlign extends RenderProxyBox {
  _RenderPixelAlign(this._devicePixelRatio);

  double _devicePixelRatio;
  set devicePixelRatio(double value) {
    if (_devicePixelRatio == value) return;
    _devicePixelRatio = value;
    markNeedsPaint();
  }

  Offset _shift = Offset.zero;

  double _toGrid(double v) =>
      (v * _devicePixelRatio).roundToDouble() / _devicePixelRatio - v;

  @override
  void paint(PaintingContext context, Offset offset) {
    final child = this.child;
    if (child == null) return;
    // The paint offset is relative to the nearest layer, which may itself sit
    // off the grid, so the shift is taken from the screen position.
    final origin = MatrixUtils.transformPoint(getTransformTo(null), Offset.zero);
    _shift = Offset(_toGrid(origin.dx), _toGrid(origin.dy));
    context.paintChild(child, offset + _shift);
  }

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) {
    final child = this.child;
    if (child == null) return false;
    return result.addWithPaintOffset(
      offset: _shift,
      position: position,
      hitTest: (result, position) => child.hitTest(result, position: position),
    );
  }

  @override
  void applyPaintTransform(RenderBox child, Matrix4 transform) {
    transform.translateByDouble(_shift.dx, _shift.dy, 0, 1);
  }
}

Color _layerAccent(CarbonThemeData theme, int level) => switch (level) {
  2 => theme.colors.layerAccent02,
  3 => theme.colors.layerAccent03,
  _ => theme.colors.layerAccent01,
};

Color _layerAccentHover(CarbonThemeData theme, int level) => switch (level) {
  2 => theme.colors.layerAccentHover02,
  3 => theme.colors.layerAccentHover03,
  _ => theme.colors.layerAccentHover01,
};

Color _layerAccentActive(CarbonThemeData theme, int level) => switch (level) {
  2 => theme.colors.layerAccentActive02,
  3 => theme.colors.layerAccentActive03,
  _ => theme.colors.layerAccentActive01,
};

/// One pane of a [CarbonTabPanels].
class CarbonTabPanel<T> {
  const CarbonTabPanel({required this.value, required this.child});

  /// The tab value this pane belongs to.
  final T value;
  final Widget child;
}

/// Shows the pane for the selected tab and keeps the others alive but inert.
///
/// A hidden pane stays mounted when [keepAlive] is true, so its state (scroll
/// offset, entered text, a running terminal view) survives switching tabs. An
/// `Offstage` child alone would keep animating and stay reachable by Tab, so
/// every hidden pane is wrapped in `TickerMode(enabled: false)` and
/// `ExcludeFocus`, and removed from semantics and painting.
///
/// Panes mount lazily: a pane is built the first time its tab is selected.
/// With [keepAlive] false only the selected pane exists, and leaving a tab
/// discards its state.
///
/// Typical composition:
///
/// ```dart
/// Column(children: [
///   CarbonTabs<String>(tabs: tabs, value: selected, onChanged: select),
///   Expanded(child: CarbonTabPanels<String>(
///     value: selected,
///     panels: [
///       CarbonTabPanel(value: 'files', child: FilesView()),
///       CarbonTabPanel(value: 'git', child: GitView()),
///     ],
///   )),
/// ])
/// ```
class CarbonTabPanels<T> extends StatefulWidget {
  const CarbonTabPanels({
    super.key,
    required this.value,
    required this.panels,
    this.keepAlive = true,
  });

  final T? value;
  final List<CarbonTabPanel<T>> panels;
  final bool keepAlive;

  @override
  State<CarbonTabPanels<T>> createState() => _CarbonTabPanelsState<T>();
}

class _CarbonTabPanelsState<T> extends State<CarbonTabPanels<T>> {
  final Set<Object?> _built = <Object?>{};

  @override
  Widget build(BuildContext context) {
    _built.add(widget.value);
    return Stack(
      fit: StackFit.passthrough,
      children: <Widget>[
        for (final panel in widget.panels)
          _pane(panel, active: panel.value == widget.value),
      ],
    );
  }

  Widget _pane(CarbonTabPanel<T> panel, {required bool active}) {
    final key = ValueKey<Object?>(panel.value);
    if (!active && (!widget.keepAlive || !_built.contains(panel.value))) {
      return SizedBox.shrink(key: key);
    }
    return Offstage(
      key: key,
      offstage: !active,
      child: TickerMode(
        enabled: active,
        child: ExcludeFocus(
          excluding: !active,
          child: Semantics(
            role: SemanticsRole.tabPanel,
            container: true,
            child: panel.child,
          ),
        ),
      ),
    );
  }
}
