import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

/// Rows the list shows before it scrolls, as Carbon's list box does.
const double kPickerListMaxRows = 5.5;

/// One choosable row of a [PickerPopup].
class PickerPopupRow<T> {
  const PickerPopupRow({
    required this.value,
    required this.label,
    this.monoLabel = false,
    this.secondary,
    this.leading,
    this.selected = false,
    this.enabled = true,
    this.disabledReason,
  });

  final T value;
  final String label;

  /// Paths and branch names read as data, so they take the code face.
  final bool monoLabel;

  /// A second, quieter line under the label.
  final String? secondary;
  final Widget? leading;
  final bool selected;
  final bool enabled;

  /// Why the row cannot be chosen; shown as a tooltip and announced.
  final String? disabledReason;
}

class PickerPopupSection<T> {
  const PickerPopupSection({this.header, required this.rows});

  final String? header;
  final List<PickerPopupRow<T>> rows;
}

/// Decides whether [row] stays visible for the typed [query].
typedef PickerPopupFilter<T> =
    bool Function(PickerPopupRow<T> row, String query);

bool _defaultFilter(PickerPopupRow<Object?> row, String query) {
  final q = query.trim().toLowerCase();
  if (q.isEmpty) return true;
  return row.label.toLowerCase().contains(q) ||
      (row.secondary?.toLowerCase().contains(q) ?? false);
}

/// A filterable list anchored to its trigger [child].
///
/// The host owns [controller] and wires the trigger to it; this widget owns
/// only the popup surface, the keyboard model and the highlight. Selecting a
/// row closes the popup before reporting, so a handler that opens a dialog does
/// not race the popup's focus restore.
class PickerPopup<T> extends StatefulWidget {
  const PickerPopup({
    super.key,
    required this.controller,
    required this.sections,
    required this.onSelected,
    required this.child,
    this.filterPlaceholder,
    this.filter,
    this.actions = const [],
    this.onAction,
    this.loading = false,
    this.errorText,
    this.emptyText,
    this.preferAbove = false,
    this.minWidth,
    this.maxWidth,
    this.onOpenChanged,
    this.semanticLabel,
    this.restoreFocus,
  });

  final CarbonPopupController controller;
  final List<PickerPopupSection<T>> sections;
  final ValueChanged<T> onSelected;
  final Widget child;

  /// Null hides the filter field.
  final String? filterPlaceholder;

  /// Replaces the default case-insensitive match on label and second line.
  final PickerPopupFilter<T>? filter;

  /// Actions that are never filtered away, such as opening a folder. They sit
  /// above the filter and list, next to a trigger the popup opens below.
  final List<PickerPopupRow<Object?>> actions;
  final ValueChanged<Object?>? onAction;
  final bool loading;
  final String? errorText;
  final String? emptyText;
  final bool preferAbove;
  final double? minWidth;
  final double? maxWidth;
  final ValueChanged<bool>? onOpenChanged;
  final String? semanticLabel;

  /// Where focus returns on close; by default, whatever held it at open.
  final FocusNode? restoreFocus;

  @override
  State<PickerPopup<T>> createState() => _PickerPopupState<T>();
}

class _PickerPopupState<T> extends State<PickerPopup<T>> {
  bool _wasOpen = false;

  @override
  void initState() {
    super.initState();
    _wasOpen = widget.controller.isOpen;
    widget.controller.addListener(_onController);
  }

  @override
  void didUpdateWidget(PickerPopup<T> oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller.removeListener(_onController);
      _wasOpen = widget.controller.isOpen;
      widget.controller.addListener(_onController);
    }
  }

  @override
  void dispose() {
    widget.controller.removeListener(_onController);
    super.dispose();
  }

  void _onController() {
    final open = widget.controller.isOpen;
    if (open == _wasOpen) return;
    _wasOpen = open;
    widget.onOpenChanged?.call(open);
  }

  @override
  Widget build(BuildContext context) {
    return CarbonAnchoredPopup(
      controller: widget.controller,
      preferAbove: widget.preferAbove,
      minWidth: widget.minWidth ?? 0,
      maxWidth: widget.maxWidth,
      // Same layer as the trigger, as CarbonMenu does: a raised list reads
      // as a lighter slab than every other menu in the app.
      raiseLayer: false,
      restoreFocus: widget.restoreFocus,
      popupBuilder: (context, available) => _PickerPanel<T>(
        maxHeight: available.maxHeight,
        sections: widget.sections,
        actions: widget.actions,
        filterPlaceholder: widget.filterPlaceholder,
        filter: widget.filter ?? _defaultFilter,
        loading: widget.loading,
        errorText: widget.errorText,
        emptyText: widget.emptyText,
        semanticLabel: widget.semanticLabel,
        onSelected: (value) {
          widget.controller.close();
          widget.onSelected(value);
        },
        onAction: (value) {
          widget.controller.close();
          widget.onAction?.call(value);
        },
        onDismiss: widget.controller.close,
      ),
      child: widget.child,
    );
  }
}

class _Entry {
  const _Entry(this.row, {required this.action});

  final PickerPopupRow<Object?> row;
  final bool action;
}

class _PickerPanel<T> extends StatefulWidget {
  const _PickerPanel({
    required this.maxHeight,
    required this.sections,
    required this.actions,
    required this.filterPlaceholder,
    required this.filter,
    required this.loading,
    required this.errorText,
    required this.emptyText,
    required this.semanticLabel,
    required this.onSelected,
    required this.onAction,
    required this.onDismiss,
  });

  final double maxHeight;
  final List<PickerPopupSection<T>> sections;
  final List<PickerPopupRow<Object?>> actions;
  final String? filterPlaceholder;
  final PickerPopupFilter<T> filter;
  final bool loading;
  final String? errorText;
  final String? emptyText;
  final String? semanticLabel;
  final ValueChanged<T> onSelected;
  final ValueChanged<Object?> onAction;
  final VoidCallback onDismiss;

  @override
  State<_PickerPanel<T>> createState() => _PickerPanelState<T>();
}

class _PickerPanelState<T> extends State<_PickerPanel<T>> {
  // Focus stays on the filter, or on this node when there is none; the
  // highlight is virtual so typing and arrowing never fight over focus.
  // Never a Tab stop: the popup closes on Tab, so landing here would leave
  // focus on a node that draws nothing.
  final _root = FocusNode(debugLabel: 'Picker popup', skipTraversal: true);
  final _filterNode = FocusNode(debugLabel: 'Picker filter');
  final _query = TextEditingController();
  final _rowKeys = <int, GlobalKey>{};
  int _highlight = -1;

  // True while the pointer owns the highlight, so the keyboard ring stays off
  // a row the mouse merely passed over.
  bool _hoverDriven = false;

  bool get _hasFilter => widget.filterPlaceholder != null;

  @override
  void initState() {
    super.initState();
    final initial = _entries();
    final picked = initial.indexWhere((e) => e.row.selected && e.row.enabled);
    _highlight = picked >= 0 ? picked : _firstChoice(initial);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      (_hasFilter ? _filterNode : _root).requestFocus();
      _reveal();
    });
  }

  @override
  void didUpdateWidget(_PickerPanel<T> oldWidget) {
    super.didUpdateWidget(oldWidget);
    final entries = _entries();
    if (_highlight >= entries.length ||
        (_highlight >= 0 && !entries[_highlight].row.enabled)) {
      _highlight = _firstChoice(entries);
    }
  }

  @override
  void dispose() {
    _root.dispose();
    _filterNode.dispose();
    _query.dispose();
    super.dispose();
  }

  List<PickerPopupSection<T>> _visibleSections() {
    final q = _query.text;
    return [
      for (final s in widget.sections)
        if (s.rows.any((r) => widget.filter(r, q)))
          PickerPopupSection<T>(
            header: s.header,
            rows: [
              for (final r in s.rows)
                if (widget.filter(r, q)) r,
            ],
          ),
    ];
  }

  // Drawn order, so the arrow keys move the way the eye reads.
  List<_Entry> _entries([List<PickerPopupSection<T>>? sections]) => [
    for (final r in widget.actions) _Entry(r, action: true),
    for (final s in sections ?? _visibleSections())
      for (final r in s.rows) _Entry(_erase(r), action: false),
  ];

  PickerPopupRow<Object?> _erase(PickerPopupRow<T> r) => PickerPopupRow<Object?>(
    value: r.value,
    label: r.label,
    monoLabel: r.monoLabel,
    secondary: r.secondary,
    leading: r.leading,
    selected: r.selected,
    enabled: r.enabled,
    disabledReason: r.disabledReason,
  );

  int _firstEnabled(List<_Entry> entries) =>
      entries.indexWhere((e) => e.row.enabled);

  // Where the highlight rests by default: the first choice, not an action
  // above it, so Enter after typing takes the best match.
  int _firstChoice(List<_Entry> entries) {
    final i = entries.indexWhere((e) => !e.action && e.row.enabled);
    return i >= 0 ? i : _firstEnabled(entries);
  }

  void _move(int delta) {
    final entries = _entries();
    final n = entries.length;
    if (n == 0) return;
    var i = _highlight;
    if (i < 0) i = delta > 0 ? -1 : n;
    for (var step = 0; step < n; step++) {
      i = (i + delta) % n;
      if (i < 0) i += n;
      if (entries[i].row.enabled) {
        _setHighlight(i);
        return;
      }
    }
  }

  void _moveToEdge({required bool last}) {
    final entries = _entries();
    final i = last
        ? entries.lastIndexWhere((e) => e.row.enabled)
        : _firstEnabled(entries);
    if (i >= 0) _setHighlight(i);
  }

  void _setHighlight(int i) {
    setState(() {
      _highlight = i;
      _hoverDriven = false;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) => _reveal());
  }

  void _onRowHover(int i, bool hovering) {
    if (hovering) {
      if (_highlight == i && _hoverDriven) return;
      setState(() {
        _highlight = i;
        _hoverDriven = true;
      });
    } else if (_hoverDriven && _highlight == i) {
      setState(() {
        _highlight = -1;
        _hoverDriven = false;
      });
    }
  }

  void _dismissForTab() {
    final back = HardwareKeyboard.instance.isShiftPressed;
    widget.onDismiss();
    FocusManager.instance.applyFocusChangesIfNeeded();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final focus = FocusManager.instance.primaryFocus;
      if (back) {
        focus?.previousFocus();
      } else {
        focus?.nextFocus();
      }
    });
  }

  void _reveal() {
    final ctx = _rowKeys[_highlight]?.currentContext;
    if (ctx != null && ctx.mounted) {
      Scrollable.ensureVisible(ctx, alignmentPolicy: ScrollPositionAlignmentPolicy.keepVisibleAtEnd);
    }
  }

  void _choose(_Entry entry) {
    if (!entry.row.enabled) return;
    if (entry.action) {
      widget.onAction(entry.row.value);
    } else {
      widget.onSelected(entry.row.value as T);
    }
  }

  void _chooseHighlighted() {
    final entries = _entries();
    if (_highlight < 0 || _highlight >= entries.length) return;
    _choose(entries[_highlight]);
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is KeyUpEvent) return KeyEventResult.ignored;
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.tab) {
      if (event is KeyDownEvent) _dismissForTab();
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowDown) {
      _move(1);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.arrowUp) {
      _move(-1);
      return KeyEventResult.handled;
    }
    // With a filter, Home/End move its caret and Space is typed text.
    final plainList = !_hasFilter;
    if (key == LogicalKeyboardKey.home &&
        (plainList || _query.text.isEmpty)) {
      _moveToEdge(last: false);
      return KeyEventResult.handled;
    }
    if (key == LogicalKeyboardKey.end && (plainList || _query.text.isEmpty)) {
      _moveToEdge(last: true);
      return KeyEventResult.handled;
    }
    if (event is KeyDownEvent &&
        (key == LogicalKeyboardKey.enter ||
            key == LogicalKeyboardKey.numpadEnter ||
            (plainList && key == LogicalKeyboardKey.space))) {
      _chooseHighlighted();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final t = CarbonTheme.of(context);
    final level = CarbonLayer.of(context);
    final sections = _visibleSections();
    final entries = _entries(sections);
    final hasRows = sections.isNotEmpty;
    final actionCount = widget.actions.length;
    var index = actionCount;

    final listChildren = <Widget>[
      if (widget.loading)
        Padding(
          padding: const EdgeInsets.all(CarbonSpacing.spacing04),
          child: CarbonInlineLoading(
            status: CarbonInlineLoadingStatus.active,
            description: 'Loading…',
          ),
        ),
      if (widget.errorText != null)
        Padding(
          padding: const EdgeInsets.all(CarbonSpacing.spacing04),
          child: CarbonInlineLoading(
            status: CarbonInlineLoadingStatus.error,
            description: widget.errorText,
          ),
        ),
      if (!hasRows &&
          !widget.loading &&
          widget.errorText == null &&
          widget.emptyText != null)
        Padding(
          padding: const EdgeInsets.all(CarbonSpacing.spacing04),
          child: Text(
            widget.emptyText!,
            style: t.typography.helper.copyWith(color: t.colors.textSecondary),
          ),
        ),
      for (final section in sections) ...[
        if (section.header != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(
              CarbonSpacing.spacing04,
              CarbonSpacing.spacing03,
              CarbonSpacing.spacing04,
              CarbonSpacing.spacing02,
            ),
            child: Text(
              section.header!,
              style: t.typography.label.copyWith(
                color: t.colors.textSecondary,
              ),
            ),
          ),
        for (final _ in section.rows) _tile(entries, index++),
      ],
    ];

    final actionChildren = [
      for (var i = 0; i < actionCount; i++) _tile(entries, i),
    ];
    final rule = SizedBox(
      height: CarbonBorders.hairline,
      child: ColoredBox(color: t.borderSubtle(level)),
    );

    return Focus(
      focusNode: _root,
      onKeyEvent: _onKey,
      includeSemantics: false,
      child: Semantics(
        container: true,
        explicitChildNodes: true,
        label: widget.semanticLabel,
        child: DecoratedBox(
          // CarbonMenu's surface: no frame, the shadow alone lifts it.
          decoration: BoxDecoration(
            color: t.layer(level),
            boxShadow: <BoxShadow>[
              BoxShadow(
                color: t.colors.shadow,
                blurRadius: 6,
                offset: const Offset(0, 2),
              ),
            ],
          ),
          child: ConstrainedBox(
            constraints: BoxConstraints(maxHeight: widget.maxHeight),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (actionChildren.isNotEmpty) ...[...actionChildren, rule],
                if (_hasFilter)
                  CarbonSearch(
                    controller: _query,
                    focusNode: _filterNode,
                    placeholder: widget.filterPlaceholder,
                    semanticLabel: widget.filterPlaceholder,
                    size: CarbonFieldSize.small,
                    onChanged: (_) => setState(() {
                      _highlight = _firstChoice(_entries());
                      _hoverDriven = false;
                    }),
                    onSubmitted: (_) => _chooseHighlighted(),
                  ),
                Flexible(
                  child: ConstrainedBox(
                    // Carbon's list box: 5.5 rows, the cut-off half row the
                    // cue that more sit below.
                    constraints: BoxConstraints(
                      maxHeight:
                          kPickerListMaxRows * t.controlHeight +
                          CarbonSpacing.spacing02 * 2,
                    ),
                    child: ScrollConfiguration(
                    behavior: ScrollConfiguration.of(
                      context,
                    ).copyWith(scrollbars: false),
                    child: SingleChildScrollView(
                      padding: const EdgeInsets.symmetric(
                        vertical: CarbonSpacing.spacing02,
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: listChildren,
                      ),
                    ),
                  ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _tile(List<_Entry> entries, int i) {
    final entry = entries[i];
    return _PickerRowTile(
      key: _rowKeys.putIfAbsent(i, GlobalKey.new),
      row: entry.row,
      highlighted: i == _highlight,
      // The filter keeps focus and draws its own ring; a second ring on the
      // row would show two focused things at once.
      ringOnHighlight: !_hasFilter && !_hoverDriven,
      onHoverChange: (hovering) {
        if (entry.row.enabled) _onRowHover(i, hovering);
      },
      onPressed: () => _choose(entry),
    );
  }
}

class _PickerRowTile extends StatefulWidget {
  const _PickerRowTile({
    super.key,
    required this.row,
    required this.highlighted,
    required this.ringOnHighlight,
    required this.onHoverChange,
    required this.onPressed,
  });

  final PickerPopupRow<Object?> row;
  final bool highlighted;

  /// Whether the highlight draws the focus ring, or only the hover fill.
  final bool ringOnHighlight;
  final ValueChanged<bool> onHoverChange;
  final VoidCallback onPressed;

  @override
  State<_PickerRowTile> createState() => _PickerRowTileState();
}

class _PickerRowTileState extends State<_PickerRowTile> {
  // Rows are reached by the virtual highlight, so they never take focus from
  // the filter while it is being typed in.
  final _node = FocusNode(
    debugLabel: 'Picker row',
    canRequestFocus: false,
    skipTraversal: true,
  );

  @override
  void dispose() {
    _node.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final t = CarbonTheme.of(context);
    final level = CarbonLayer.of(context);
    final row = widget.row;
    final baseStyle = row.monoLabel ? t.typography.code : t.typography.control;
    final tile = CarbonInteraction(
      focusNode: _node,
      onPressed: row.enabled ? widget.onPressed : null,
      onHoverChange: widget.onHoverChange,
      mouseCursor: row.enabled ? null : SystemMouseCursors.forbidden,
      selected: row.selected,
      label: row.label,
      hint: row.enabled ? null : row.disabledReason,
      tooltip: row.disabledReason,
      excludeChildSemantics: true,
      builder: (context, state, _) {
        // CarbonMenu's item: resting rows are dimmed, the highlighted one is
        // brightened over the hover fill, and the pick is marked by its check
        // rather than a fill. Hover moves the highlight, so only one row is
        // ever filled; a touch press never hovers, so it fills on its own.
        final emphasised =
            row.enabled && (state.pressed || widget.highlighted);
        final fill = emphasised ? t.layerHover(level) : null;
        final foreground = !row.enabled
            ? t.colors.textDisabled
            : emphasised
            ? t.colors.textPrimary
            : t.colors.textSecondary;
        final iconColor = !row.enabled
            ? t.colors.iconDisabled
            : emphasised
            ? t.colors.iconPrimary
            : t.colors.iconSecondary;
        return CarbonFocusRing(
          visible: widget.ringOnHighlight
              ? widget.highlighted
              : state.focusVisible,
          child: ConstrainedBox(
            constraints: BoxConstraints(minHeight: t.controlHeight),
            child: DecoratedBox(
              decoration: BoxDecoration(color: fill),
              child: Padding(
                padding: const EdgeInsetsDirectional.only(
                  start: CarbonSpacing.spacing04,
                  end: CarbonSpacing.spacing05,
                  top: CarbonSpacing.spacing02,
                  bottom: CarbonSpacing.spacing02,
                ),
                child: Row(
                  spacing: CarbonSpacing.spacing03,
                  children: [
                    SizedBox(
                      width: t.iconSize,
                      child: row.selected
                          ? CarbonIcon(CarbonIcons.checkmark, color: iconColor)
                          : null,
                    ),
                    if (row.leading != null) row.leading!,
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            row.label,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: baseStyle.copyWith(color: foreground),
                          ),
                          if (row.secondary != null)
                            Text(
                              row.secondary!,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: t.typography.helper.copyWith(
                                color: row.enabled
                                    ? t.colors.textSecondary
                                    : t.colors.textDisabled,
                              ),
                            ),
                        ],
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
    final reason = row.disabledReason;
    if (row.enabled || reason == null) return tile;
    return CarbonTooltip(message: reason, mergeChildSemantics: false, child: tile);
  }
}
