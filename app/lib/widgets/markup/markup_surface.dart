import 'dart:collection';
import 'dart:math' as math;

import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/services.dart' show KeyDownEvent, LogicalKeyboardKey;
import 'package:flutter/widgets.dart';

import 'markup_marks.dart';
import 'markup_toolbar.dart';

/// One step [MarkupController.undo] can take back: either a mark it owns, or an
/// action the host registered through [MarkupController.pushUndo].
class _UndoEntry {
  _UndoEntry.mark(this.mark) : undo = null;
  _UndoEntry.external(this.undo) : mark = null;

  final PreviewDrawMark? mark;
  final VoidCallback? undo;
}

/// The state behind a [MarkupSurface]: marks, the armed tool and pen, the note
/// being typed, and one undo history.
///
/// Owned by the host rather than the surface so the host's own chrome (a tool
/// bar, a keyboard shortcut, a close guard) drives the same state the gestures
/// do. The history holds more than marks: a host that makes other changes the
/// user can undo (a crop) registers them with [pushUndo], so one Undo walks
/// back through both in the order they happened.
class MarkupController extends ChangeNotifier {
  MarkupController({
    this.returnFocus,
    PreviewDrawTool tool = PreviewDrawTool.pen,
    MarkupPen pen = MarkupPen.red,
  }) : _tool = tool,
       _pen = pen {
    // Committing on focus loss as well as on submit is what makes tapping
    // away from the field (onto the page, onto a tool) finish the note
    // instead of stranding an editor nothing will close.
    noteFocus.addListener(_onNoteFocus);
  }

  /// Takes primary focus back once a note editor closes, so the host's key
  /// handling (Ctrl+Z) keeps reaching it: nothing else on the surface claims
  /// focus on its own once the editor's [noteFocus] gives it up.
  final FocusNode? returnFocus;

  final TextEditingController noteController = TextEditingController();
  final FocusNode noteFocus = FocusNode(debugLabel: 'MarkupNote');

  final List<PreviewDrawMark> _marks = [];
  final List<_UndoEntry> _history = [];

  /// A live read-only view: marks are mutated in place while one is being
  /// drawn, so a painter holding this sees every point as it lands.
  late final List<PreviewDrawMark> marks = UnmodifiableListView(_marks);

  PreviewDrawTool _tool;
  MarkupPen _pen;
  PreviewDrawMark? _editing;
  bool _disposed = false;

  PreviewDrawTool get tool => _tool;
  MarkupPen get pen => _pen;

  /// The note mark being typed into, or null. A note mark is created empty on
  /// tap and dropped again if nothing is typed, so this doubles as "an editor
  /// is open".
  PreviewDrawMark? get editingNote => _editing;

  bool get hasMarks => _marks.isNotEmpty;
  bool get canUndo => _history.isNotEmpty;

  void setTool(PreviewDrawTool tool) {
    commitNote();
    _tool = tool;
    notifyListeners();
  }

  void setPen(MarkupPen pen) {
    _pen = pen;
    notifyListeners();
  }

  /// Registers a change the host made that Undo should take back, in order
  /// with the marks. [undo] runs when the user reaches it.
  void pushUndo(VoidCallback undo) {
    _history.add(_UndoEntry.external(undo));
    notifyListeners();
  }

  /// Seeds the surface with [marks] a host is reopening. They are the starting
  /// content, not something the user did, so Undo does not step through them;
  /// [clear] still removes them.
  void loadMarks(Iterable<PreviewDrawMark> marks) {
    _marks.addAll(marks);
    notifyListeners();
  }

  /// Begins a mark with the armed tool at [at], in mark space.
  void startMark(Offset at, Color color) {
    final mark = PreviewDrawMark(
      tool: _tool,
      color: color,
      points: _tool == PreviewDrawTool.pen ? [at] : [at, at],
    );
    _marks.add(mark);
    _history.add(_UndoEntry.mark(mark));
    notifyListeners();
  }

  void extendMark(Offset to) {
    if (_marks.isEmpty) return;
    final mark = _marks.last;
    if (mark.tool == PreviewDrawTool.pen) {
      mark.points.add(to);
    } else {
      mark.points[1] = to;
    }
    notifyListeners();
  }

  /// Drops a shape that never actually moved — a stray tap while a shape tool
  /// is selected would otherwise leave a zero-sized invisible mark behind
  /// that still counts as unsaved work at close time.
  void endMark() {
    if (_marks.isEmpty) return;
    final mark = _marks.last;
    if (mark.tool == PreviewDrawTool.pen) return;
    if (mark.points.first == mark.points.last) {
      _drop(mark);
      notifyListeners();
    }
  }

  void beginNote(Offset at, Color color, TextStyle style) {
    final mark = PreviewDrawMark(
      tool: PreviewDrawTool.note,
      color: color,
      points: [at],
      noteStyle: style,
    );
    _marks.add(mark);
    _history.add(_UndoEntry.mark(mark));
    _editing = mark;
    noteController.clear();
    notifyListeners();
    noteFocus.requestFocus();
  }

  void commitNote() {
    final mark = _editing;
    if (mark == null || _disposed) return;
    final value = noteController.text.trim();
    _editing = null;
    if (value.isEmpty) {
      _drop(mark);
    } else {
      mark.text = value;
    }
    notifyListeners();
    noteController.clear();
    returnFocus?.requestFocus();
  }

  /// Discards the note being typed outright, whatever it currently holds —
  /// unlike [commitNote], which only drops it when empty. This is the
  /// explicit "never mind" the Escape key and the editor's close button use.
  void cancelNote() {
    final mark = _editing;
    if (mark == null) return;
    _editing = null;
    _drop(mark);
    notifyListeners();
    noteController.clear();
    returnFocus?.requestFocus();
  }

  /// Takes back the most recent history step, finishing an open note first.
  void undo() {
    if (_history.isEmpty) return;
    commitNote();
    if (_history.isEmpty) return;
    final entry = _history.removeLast();
    final mark = entry.mark;
    if (mark != null) {
      _marks.remove(mark);
    } else {
      entry.undo!();
    }
    notifyListeners();
  }

  /// Removes every mark. With [undoable] the removal is itself one history
  /// step that puts the marks (and the steps behind them) back; without it the
  /// marks are simply gone, as a preview's Clear has always been.
  void clear({bool undoable = false}) {
    // The note still being typed is settled first, as typed or dropped when
    // blank, so an undone Clear never brings back a note with no text.
    final open = _editing;
    if (open != null) {
      _editing = null;
      final value = noteController.text.trim();
      if (value.isEmpty) {
        _drop(open);
      } else {
        open.text = value;
      }
    }
    if (_marks.isEmpty) {
      if (open != null) {
        notifyListeners();
        noteController.clear();
      }
      return;
    }
    final removedMarks = List<PreviewDrawMark>.of(_marks);
    final priorHistory = List<_UndoEntry>.of(_history);
    _marks.clear();
    _history.removeWhere((e) => e.mark != null);
    if (undoable) {
      _history.add(
        _UndoEntry.external(() {
          _marks.addAll(removedMarks);
          _history
            ..clear()
            ..addAll(priorHistory);
        }),
      );
    }
    notifyListeners();
    noteController.clear();
  }

  void _drop(PreviewDrawMark mark) {
    _marks.remove(mark);
    _history.removeWhere((e) => identical(e.mark, mark));
  }

  void _onNoteFocus() {
    if (!noteFocus.hasFocus) commitNote();
  }

  @override
  void dispose() {
    _disposed = true;
    noteFocus.removeListener(_onNoteFocus);
    noteController.dispose();
    noteFocus.dispose();
    super.dispose();
  }
}

/// The drawing canvas: gestures that lay down marks, the marks themselves, and
/// the note editor. It paints nothing behind the marks and builds no toolbar,
/// so a host can stack it over a live page or a still image.
///
/// Must sit under a Carbon theme (the pen colour and note face come from it)
/// and be given a bounded box.
class MarkupSurface extends StatefulWidget {
  const MarkupSurface({
    super.key,
    required this.controller,
    this.markSpace,
    this.canvasKey = const ValueKey('markup-canvas'),
  });

  final MarkupController controller;

  /// The coordinate space marks are stored in. Null keeps them in the box's own
  /// logical pixels, which is right while the box never resizes underneath the
  /// drawing. Non-null stores marks at their position relative to this size and
  /// paints them scaled to however wide the box is now, so a window resize or a
  /// rotation moves a mark with the pixels it was drawn on rather than off them.
  final Size? markSpace;

  /// Keys the gesture layer; hosts and tests find the canvas by it.
  final Key canvasKey;

  @override
  State<MarkupSurface> createState() => _MarkupSurfaceState();
}

class _MarkupSurfaceState extends State<MarkupSurface> {
  final GlobalKey _boxKey = GlobalKey();

  MarkupController get _c => widget.controller;

  Size get _boxSize {
    final box = _boxKey.currentContext?.findRenderObject() as RenderBox?;
    return box?.size ?? Size.zero;
  }

  /// Mark-space units per box pixel.
  double get _toSpace {
    final space = widget.markSpace;
    final width = _boxSize.width;
    if (space == null || space.width <= 0 || width <= 0) return 1;
    return space.width / width;
  }

  Offset _toStored(Offset boxPoint) => boxPoint * _toSpace;

  /// Confines a point to the surface's own box. A pan gesture keeps reporting
  /// [DragUpdateDetails.localPosition] — including well past the canvas
  /// edge, negative coordinates included — for as long as the drag stays
  /// alive, regardless of where the pointer actually is on screen. Since the
  /// preview sits directly beside the agent panel, an unclamped drag lets a
  /// stroke run off the browser and onto whatever's next to it. Marks are
  /// meant to live entirely inside the previewed page, so every recorded
  /// point is pinned back to it here rather than at paint time.
  Offset _clampToCanvas(Offset point) {
    final size = _boxSize;
    if (size.isEmpty) return point;
    return Offset(
      point.dx.clamp(0.0, size.width),
      point.dy.clamp(0.0, size.height),
    );
  }

  void _onTapUp(TapUpDetails details, Color color) {
    if (_c.editingNote != null) {
      // The open editor takes the tap: finishing what is being typed is what
      // a tap elsewhere means here, not laying down a second mark.
      _c.commitNote();
      return;
    }
    switch (_c.tool) {
      case PreviewDrawTool.note:
        _c.beginNote(
          _toStored(details.localPosition),
          color,
          previewDrawNoteStyle(CarbonTheme.of(context)),
        );
      case PreviewDrawTool.pen:
        _c.startMark(_toStored(_clampToCanvas(details.localPosition)), color);
      case PreviewDrawTool.line:
      case PreviewDrawTool.rect:
      case PreviewDrawTool.ellipse:
        break;
    }
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: _c,
      builder: (context, _) {
        final theme = CarbonTheme.of(context);
        final color = _c.pen.resolve(theme.colors);
        final noteTool = _c.tool == PreviewDrawTool.note;
        return Stack(
          key: _boxKey,
          fit: StackFit.expand,
          children: [
            GestureDetector(
              key: widget.canvasKey,
              behavior: HitTestBehavior.opaque,
              onTapUp: (d) => _onTapUp(d, color),
              onPanStart: noteTool
                  ? null
                  : (d) => _c.startMark(
                      _toStored(_clampToCanvas(d.localPosition)),
                      color,
                    ),
              onPanUpdate: noteTool
                  ? null
                  : (d) => _c.extendMark(
                      _toStored(_clampToCanvas(d.localPosition)),
                    ),
              onPanEnd: noteTool ? null : (_) => _c.endMark(),
              // Belt-and-suspenders alongside the point clamping above:
              // a `CustomPaint` doesn't clip its own canvas by default,
              // so without this any point that slipped through
              // un-clamped would still paint over whatever sits outside
              // the preview.
              child: ClipRect(
                child: CustomPaint(
                  painter: _MarksPainter(_c.marks, widget.markSpace),
                  child: const SizedBox.expand(),
                ),
              ),
            ),
            if (_c.editingNote != null)
              _buildNoteEditor(theme, color, _c.editingNote!),
          ],
        );
      },
    );
  }

  Widget _buildNoteEditor(
    CarbonThemeData theme,
    Color color,
    PreviewDrawMark note,
  ) {
    final anchor = note.points.first / _toSpace;
    final size = _boxSize;
    // Narrower than the box only when the box itself is: a note field wider
    // than a thin panel would hang off it with its Cancel button unreachable.
    final width = size.width > 0
        ? math.max(
            0.0,
            math.min(_kNoteEditorWidth, size.width - _kNoteEditorInset * 2),
          )
        : _kNoteEditorWidth;
    // Clamp so a mark placed near the right or bottom edge still opens a
    // fully visible field instead of one hanging off the panel.
    final left = size.width > 0
        ? anchor.dx.clamp(0.0, (size.width - width).clamp(0.0, size.width))
        : anchor.dx;
    var top = size.height > 0
        ? anchor.dy.clamp(
            0.0,
            (size.height - theme.controlHeight).clamp(0.0, size.height),
          )
        : anchor.dy;
    // A host that keeps its canvas still while the soft keyboard is up (so
    // marks don't shift) leaves a note placed low on the canvas under the
    // keyboard; the field lifts instead, the mark stays where it was put.
    final keyboard = MediaQuery.viewInsetsOf(context).bottom;
    final box = _boxKey.currentContext?.findRenderObject() as RenderBox?;
    if (keyboard > 0 && box != null && box.hasSize) {
      final visibleBottom = MediaQuery.sizeOf(context).height - keyboard;
      final fieldTop =
          visibleBottom -
          box.localToGlobal(Offset.zero).dy -
          theme.controlHeight -
          _kNoteEditorInset;
      top = math.min(top, math.max(0.0, fieldTop));
    }
    return Positioned(
      left: left,
      top: top,
      width: width,
      child: Focus(
        onKeyEvent: (node, event) {
          if (event is KeyDownEvent &&
              event.logicalKey == LogicalKeyboardKey.escape) {
            _c.cancelNote();
            return KeyEventResult.handled;
          }
          return KeyEventResult.ignored;
        },
        child: CarbonTextInput(
          controller: _c.noteController,
          focusNode: _c.noteFocus,
          placeholder: 'Note',
          semanticLabel: 'Note text',
          autofocus: true,
          // The colour the note will render in, since the field itself cannot
          // be tinted to match.
          prefix: MarkupSwatch(color: color),
          // A field action, not a bare button: its tap counts as inside the
          // field, so a mouse press cannot blur-commit the note before Cancel
          // discards it.
          suffix: CarbonFieldAction(
            icon: const CarbonIcon(CarbonIcons.close),
            semanticLabel: 'Cancel note',
            onPressed: _c.cancelNote,
          ),
          onSubmitted: (_) => _c.commitNote(),
        ),
      ),
    );
  }
}

const double _kNoteEditorWidth =
    CarbonSpacing.spacing13 + CarbonSpacing.spacing10;

const double _kNoteEditorInset = CarbonSpacing.spacing03;

class _MarksPainter extends CustomPainter {
  const _MarksPainter(this.marks, this.markSpace);

  final List<PreviewDrawMark> marks;
  final Size? markSpace;

  @override
  void paint(Canvas canvas, Size size) {
    final space = markSpace;
    final scale = space == null || space.width <= 0
        ? 1.0
        : size.width / space.width;
    paintPreviewMarks(canvas, marks, scale, bounds: size);
  }

  // Marks are mutated in place (same List instance every rebuild) so
  // identity/equality checks against the old delegate would never see a
  // change — repainting on every rebuild is cheap enough here to just always
  // do it rather than track a revision counter for this.
  @override
  bool shouldRepaint(covariant _MarksPainter oldDelegate) => true;
}
