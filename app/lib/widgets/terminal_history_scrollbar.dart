import 'dart:math' as math;
import 'package:flutter/widgets.dart';
import 'package:carbon_flutter/carbon_flutter.dart';

/// The width of the scrollbar rail. The wrapper's scrollbar host and the
/// scrollback reader's right insets must both equal it, so the reader's content
/// never runs under the rail.
double terminalHistoryRailWidth(CarbonThemeData theme) => theme.minTarget;

// Carbon has no 6px token; the thumb keeps the width it had before the
// migration, built from tokens.
const double _thumbWidth = CarbonSpacing.spacing02 + CarbonSpacing.spacing01;

/// An archive-sized track independent of the engine's bounded page cache.
///
/// On a touch density only the thumb is a target: a [terminalHistoryRailWidth]
/// wide box, at least that tall, centred on the visible thumb. Everything else
/// along the edge is transparent to touches, so the terminal's own drags and
/// selection handles work right up to the pane edge. A compact density keeps
/// the whole strip as one target, where a pointer can hit a thin track.
class TerminalHistoryScrollbar extends StatefulWidget {
  const TerminalHistoryScrollbar({
    super.key,
    required this.firstRow,
    required this.liveRow,
    required this.position,
    required this.viewportRows,
    required this.onSeek,
  });

  /// Names the thumb's touch target, the one place a touch can grab it.
  static const Key thumbKey = ValueKey<String>('terminal-history-thumb');

  final int firstRow, liveRow, position, viewportRows;
  final ValueChanged<int> onSeek;
  @override
  State<TerminalHistoryScrollbar> createState() =>
      _TerminalHistoryScrollbarState();
}

class _TerminalHistoryScrollbarState extends State<TerminalHistoryScrollbar> {
  (int, int)? _dragRange;
  double _grab = 0;

  /// A pointer's position along the track. Measured against the whole control
  /// rather than the target that received it: on touch the target moves with
  /// the thumb while the finger is down, and a coordinate relative to it
  /// would shift under the drag.
  double _trackY(Offset global) {
    final box = context.findRenderObject();
    return box is RenderBox ? box.globalToLocal(global).dy : global.dy;
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, size) {
      final theme = CarbonTheme.of(context);
      final first = _dragRange?.$1 ?? widget.firstRow;
      final last = _dragRange?.$2 ?? widget.liveRow;
      final range = math.max(1, last - first);
      final height = math.min(
        size.maxHeight,
        math.max(
          CarbonSpacing.spacing06,
          size.maxHeight * widget.viewportRows / (range + widget.viewportRows),
        ),
      );
      final travel = math.max(1.0, size.maxHeight - height);
      final top = ((widget.position - first) / range).clamp(0.0, 1.0) * travel;
      void seek(double y) => widget.onSeek(
        first + (((y - _grab) / travel).clamp(0.0, 1.0) * range).round(),
      );
      final thumb = Positioned(
        top: top,
        right: CarbonSpacing.spacing01,
        width: _thumbWidth,
        height: height,
        child: IgnorePointer(
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: theme.colors.borderStrong01,
              borderRadius: BorderRadius.circular(_thumbWidth / 2),
            ),
          ),
        ),
      );
      final touchOnly = theme.isTouch;
      final targetHeight = math.min(
        size.maxHeight,
        math.max(theme.minTarget, height),
      );
      final targetTop = (top + height / 2 - targetHeight / 2).clamp(
        0.0,
        size.maxHeight - targetHeight,
      );
      Widget gestures(Widget child) => GestureDetector(
        behavior: HitTestBehavior.opaque,
        onVerticalDragStart: (d) {
          setState(() => _dragRange = (first, last));
          final y = _trackY(d.globalPosition);
          _grab = y >= top && y <= top + height ? y - top : height / 2;
          seek(y);
        },
        onVerticalDragUpdate: (d) => seek(_trackY(d.globalPosition)),
        onVerticalDragEnd: (_) => setState(() => _dragRange = null),
        onVerticalDragCancel: () => setState(() => _dragRange = null),
        onTapUp: (d) {
          _grab = height / 2;
          seek(_trackY(d.globalPosition));
        },
        child: child,
      );
      return Semantics(
        label: 'Terminal scrollback',
        value: widget.position >= last ? 'Live' : 'History',
        increasedValue: 'Newer output',
        decreasedValue: 'Older output',
        onIncrease: () => widget.onSeek(
          math.min(last, widget.position + widget.viewportRows),
        ),
        onDecrease: () => widget.onSeek(
          math.max(first, widget.position - widget.viewportRows),
        ),
        child: touchOnly
            ? Stack(
                fit: StackFit.expand,
                children: [
                  thumb,
                  Positioned(
                    key: TerminalHistoryScrollbar.thumbKey,
                    top: targetTop,
                    right: 0,
                    width: terminalHistoryRailWidth(theme),
                    height: targetHeight,
                    child: gestures(const SizedBox.expand()),
                  ),
                ],
              )
            : gestures(Stack(children: [thumb])),
      );
    },
  );
}
