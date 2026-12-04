import 'dart:math' as math;

import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/rendering.dart' show ScrollCacheExtent;
import 'package:flutter/widgets.dart';

/// Layer-surface chrome shared by the suggestion panels: raised one layer above
/// the composer it sits on, hairline-bordered, inset from the pane edges.
class SuggestionSurface extends StatelessWidget {
  const SuggestionSurface({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    final theme = CarbonTheme.of(context);
    final level = CarbonLayer.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        CarbonSpacing.spacing03,
        0,
        CarbonSpacing.spacing03,
        CarbonSpacing.spacing02,
      ),
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: theme.layer(level),
          border: Border.all(
            color: theme.borderSubtle(level),
            width: CarbonBorders.hairline,
          ),
        ),
        child: child,
      ),
    );
  }
}

/// Height of one suggestion row: tall enough for the code line and never under
/// the density's touch target. Rows share one extent so the selected row can be
/// scrolled into view by arithmetic.
double suggestionRowExtent(BuildContext context) {
  final theme = CarbonTheme.of(context);
  final style = theme.typography.code;
  final line =
      MediaQuery.textScalerOf(context).scale(style.fontSize!) *
      (style.height ?? 1.3);
  return math
      .max(theme.minTarget, line + 2 * CarbonSpacing.spacing02)
      .ceilToDouble();
}

/// Generic suggestion panel rendered directly above the composer input: the
/// shared chrome and scroll-into-view logic behind the slash-command and
/// @-mention panels. Pure display + tap — filtering, highlight index, and
/// keyboard handling live in the composer (it owns focus + controller), so rows
/// are deliberately not focus targets. [rowBuilder] supplies only the row
/// CONTENT; the highlight/tap container is owned here.
///
/// Not a CarbonOptionListbox: its rows are private, draw labels in the control
/// role (these need the code role and a split path) and its keyboard highlight
/// is a focus ring, where the composer's index is the only selection cue here.
class SuggestionPanel<T> extends StatefulWidget {
  const SuggestionPanel({
    super.key,
    required this.items,
    required this.selectedIndex,
    required this.onPick,
    required this.rowBuilder,
  });

  final List<T> items;
  final int selectedIndex;
  final void Function(T item) onPick;
  final Widget Function(BuildContext context, T item, bool selected) rowBuilder;

  static const int maxVisible = 6;

  @override
  State<SuggestionPanel<T>> createState() => _SuggestionPanelState<T>();
}

class _SuggestionPanelState<T> extends State<SuggestionPanel<T>> {
  final ScrollController _controller = ScrollController();
  double _extent = 0;

  @override
  void initState() {
    super.initState();
    _revealAfterLayout();
  }

  @override
  void didUpdateWidget(SuggestionPanel<T> old) {
    super.didUpdateWidget(old);
    if (old.selectedIndex != widget.selectedIndex ||
        old.items.length != widget.items.length) {
      _revealAfterLayout();
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  // Waits for the list to be laid out: a freshly mounted panel has no scroll
  // clients yet, and a shrunk list has a new maxScrollExtent.
  void _revealAfterLayout() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_controller.hasClients || _extent == 0) return;
      final index = widget.selectedIndex;
      if (index < 0 || index >= widget.items.length) return;
      final position = _controller.position;
      final top = index * _extent;
      final bottom = top + _extent;
      if (top < position.pixels) {
        position.jumpTo(top.clamp(0, position.maxScrollExtent));
      } else if (bottom > position.pixels + position.viewportDimension) {
        position.jumpTo(
          (bottom - position.viewportDimension).clamp(
            0,
            position.maxScrollExtent,
          ),
        );
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    if (widget.items.isEmpty) return const SizedBox.shrink();
    final extent = _extent = suggestionRowExtent(context);
    final visible = math.min(widget.items.length, SuggestionPanel.maxVisible);
    // Touch rows are 44px, so six of them would overflow the transcript column
    // on a short phone with the keyboard up; cap by the space left above it.
    final available =
        MediaQuery.sizeOf(context).height -
        MediaQuery.viewInsetsOf(context).bottom;
    final height = math.min(
      visible * extent,
      math.max(extent * 2, available / 2),
    );
    return SuggestionSurface(
      child: SizedBox(
        height: height,
        child: ScrollConfiguration(
          behavior: ScrollConfiguration.of(context).copyWith(scrollbars: false),
          child: ListView.builder(
            controller: _controller,
            padding: EdgeInsets.zero,
            itemExtent: extent,
            scrollCacheExtent: const ScrollCacheExtent.pixels(0),
            itemCount: widget.items.length,
            itemBuilder: (context, i) {
              final item = widget.items[i];
              final selected = i == widget.selectedIndex;
              return _SuggestionRow(
                selected: selected,
                onTap: () => widget.onPick(item),
                child: widget.rowBuilder(context, item, selected),
              );
            },
          ),
        ),
      ),
    );
  }
}

/// Tap target with hover feedback and button semantics. Deliberately not a
/// focus target: the composer keeps focus and drives the highlight.
class _SuggestionRow extends StatefulWidget {
  const _SuggestionRow({
    required this.selected,
    required this.onTap,
    required this.child,
  });

  final bool selected;
  final VoidCallback onTap;
  final Widget child;

  @override
  State<_SuggestionRow> createState() => _SuggestionRowState();
}

class _SuggestionRowState extends State<_SuggestionRow> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final theme = CarbonTheme.of(context);
    final level = CarbonLayer.of(context);
    final color = widget.selected
        ? theme.layerSelected(level)
        : (_hovered ? theme.layerHover(level) : null);
    return Semantics(
      container: true,
      button: true,
      selected: widget.selected,
      onTap: widget.onTap,
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        onEnter: (_) => setState(() => _hovered = true),
        onExit: (_) => setState(() => _hovered = false),
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: widget.onTap,
          child: DecoratedBox(
            decoration: BoxDecoration(color: color),
            child: Padding(
              padding: const EdgeInsets.symmetric(
                horizontal: CarbonSpacing.spacing04,
              ),
              child: Align(
                alignment: AlignmentDirectional.centerStart,
                child: widget.child,
              ),
            ),
          ),
        ),
      ),
    );
  }
}
