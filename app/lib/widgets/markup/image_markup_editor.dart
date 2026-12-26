import 'dart:math' as math;

import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart'
    show HardwareKeyboard, KeyDownEvent, LogicalKeyboardKey;
import 'package:flutter/widgets.dart';

import '../../design/ab_carbon.dart';
import '../../util/ab_log.dart';
import '../../util/detached.dart';
import '../../util/edited_image_render.dart';
import '../../utils/platform_utils.dart';
import '../carbon_inline_confirm.dart';
import 'crop_frame.dart';
import 'markup_marks.dart';
import 'markup_surface.dart';
import 'markup_toolbar.dart';

/// What the user did in the editor. Kept beside the original bytes so a second
/// Edit reopens the original with the same crop and marks, instead of editing
/// an already-flattened (and already-downscaled) copy.
@immutable
class ImageEditState {
  const ImageEditState({this.cropSrcPx, this.marks = const [], this.markSpace});

  /// The kept region, in oriented source pixels. Null keeps the whole image.
  final Rect? cropSrcPx;

  /// Marks in [markSpace] coordinates, where [markSpace] is the canvas that
  /// displayed exactly the cropped region.
  final List<PreviewDrawMark> marks;
  final Size? markSpace;

  bool get isEmpty => cropSrcPx == null && marks.isEmpty;
}

/// The editor's answer when the user pressed Done. Cancel answers null, and the
/// attachment stays as it was.
@immutable
class ImageEditResult {
  const ImageEditResult({
    required this.bytes,
    required this.fileName,
    required this.mimeType,
    required this.state,
  });

  /// The original bytes when [state] is empty; otherwise the flattened PNG.
  final Uint8List bytes;

  /// The original name when [state] is empty; otherwise `<stem>.png`.
  final String fileName;

  /// The original mime type when [state] is empty; otherwise `image/png`.
  final String? mimeType;

  final ImageEditState state;
}

typedef ShowImageMarkupEditor =
    Future<ImageEditResult?> Function(
      BuildContext context, {
      required Uint8List original,
      required String fileName,
      String? mimeType,
      required Size sourceSize,
      ImageEditState initial,
    });

/// Replaces [showImageMarkupEditor] in a test of a surface that opens it: set
/// it in `setUp`, clear it in `tearDown`.
@visibleForTesting
ShowImageMarkupEditor? debugShowImageMarkupEditorOverride;

/// Opens the crop and mark-up editor on [original], whose oriented size is
/// [sourceSize] (from `probeEditableImage`), starting from [initial].
Future<ImageEditResult?> showImageMarkupEditor(
  BuildContext context, {
  required Uint8List original,
  required String fileName,
  String? mimeType,
  required Size sourceSize,
  ImageEditState initial = const ImageEditState(),
}) {
  final override = debugShowImageMarkupEditorOverride;
  if (override != null) {
    return override(
      context,
      original: original,
      fileName: fileName,
      mimeType: mimeType,
      sourceSize: sourceSize,
      initial: initial,
    );
  }
  return showCarbonModal<ImageEditResult>(
    context,
    // Leaving goes through the editor's own guard, never through the barrier,
    // Escape or system back, so work in progress is not lost to a stray tap.
    barrierDismissible: false,
    canDismiss: () => false,
    presentation: _EditorPresentation(fullScreen: isMobilePlatform),
    builder: (_) => AbCarbonScope(
      child: _ImageMarkupEditor(
        original: original,
        fileName: fileName,
        mimeType: mimeType,
        sourceSize: sourceSize,
        initial: initial,
      ),
    ),
  );
}

/// Places the editor without letting the soft keyboard shrink it.
///
/// The stock presentations pad by the larger of the safe area and the view
/// insets, so opening the keyboard for a note would refit the canvas and move
/// every mark under the user's finger. Only the permanent safe area is
/// reserved here; the note field lifts above the keyboard instead.
class _EditorPresentation extends CarbonModalPresentation {
  const _EditorPresentation({required this.fullScreen});

  final bool fullScreen;

  static const double _kInset = CarbonSpacing.spacing06;
  static const double _kMinWidth = 560;
  static const double _kMaxWidth = 1120;
  static const double _kMinHeight = 420;
  static const double _kMaxHeight = 900;
  static const double _kWidthShare = 0.82;
  static const double _kHeightShare = 0.86;

  @override
  Widget build(
    BuildContext context,
    Animation<double> animation,
    Widget modal,
  ) {
    final safe = MediaQuery.viewPaddingOf(context);
    final Widget placed;
    if (fullScreen) {
      placed = Padding(padding: safe, child: modal);
    } else {
      final screen = MediaQuery.sizeOf(context);
      final maxWidth = screen.width - safe.horizontal - _kInset * 2;
      final maxHeight = screen.height - safe.vertical - _kInset * 2;
      final width = math.min(
        maxWidth,
        math.max(_kMinWidth, math.min(_kMaxWidth, screen.width * _kWidthShare)),
      );
      final height = math.min(
        maxHeight,
        math.max(
          _kMinHeight,
          math.min(_kMaxHeight, screen.height * _kHeightShare),
        ),
      );
      placed = Padding(
        padding: safe,
        child: Center(
          child: SizedBox(width: width, height: height, child: modal),
        ),
      );
    }
    return FadeTransition(
      opacity: animation,
      child: CarbonModalFrame(fullScreen: fullScreen, child: placed),
    );
  }

  @override
  bool operator ==(Object other) =>
      other is _EditorPresentation && other.fullScreen == fullScreen;

  @override
  int get hashCode => fullScreen.hashCode;
}

enum _EditMode { crop, markup }

class _ImageMarkupEditor extends StatefulWidget {
  const _ImageMarkupEditor({
    required this.original,
    required this.fileName,
    required this.mimeType,
    required this.sourceSize,
    required this.initial,
  });

  final Uint8List original;
  final String fileName;
  final String? mimeType;
  final Size sourceSize;
  final ImageEditState initial;

  @override
  State<_ImageMarkupEditor> createState() => _ImageMarkupEditorState();
}

/// Key of the box that is exactly the fitted image (or crop) rect.
const Key kImageMarkupCanvasKey = ValueKey('image-markup-canvas');

/// A decode above this long edge buys nothing on a screen and costs memory.
const int _kDisplayMaxEdge = 4096;

/// Source pixels of slack when deciding a crop is the whole image: a drag that
/// ends a fraction of a pixel short of an edge is not a crop.
const double _kCropEpsilon = 0.5;

class _ImageMarkupEditorState extends State<_ImageMarkupEditor> {
  late final FocusNode _focus = FocusNode(debugLabel: 'ImageMarkupEditor');
  late final MarkupController _controller = MarkupController(
    returnFocus: _focus,
  );
  late final Rect _full = Offset.zero & widget.sourceSize;
  late final Rect? _initialCrop;
  late final List<PreviewDrawMark> _initialMarks;

  late _EditMode _mode;

  /// The crop applied to the image; null keeps all of it.
  Rect? _committed;

  /// The crop being dragged in Crop mode, not yet applied.
  late Rect _draft;

  /// The canvas the marks are stored in. Fixed once the crop is applied, so a
  /// later resize scales the marks instead of re-deriving them.
  Size? _markSpace;

  bool _busy = false;
  bool _failed = false;
  bool _confirming = false;

  @override
  void initState() {
    super.initState();
    final initialCrop = widget.initial.cropSrcPx?.intersect(_full);
    _initialCrop = initialCrop == null || initialCrop.isEmpty
        ? null
        : _normalize(initialCrop);
    _committed = _initialCrop;
    _draft = _initialCrop ?? _full;
    _initialMarks = [for (final m in widget.initial.marks) _copy(m)];
    _controller.loadMarks([for (final m in widget.initial.marks) _copy(m)]);
    _markSpace = widget.initial.markSpace;
    // Reopened marks mean the crop is already locked.
    _mode = widget.initial.marks.isEmpty ? _EditMode.crop : _EditMode.markup;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _focus.requestFocus();
    });
  }

  @override
  void dispose() {
    _controller.dispose();
    _focus.dispose();
    super.dispose();
  }

  static PreviewDrawMark _copy(PreviewDrawMark m) => PreviewDrawMark(
    tool: m.tool,
    color: m.color,
    points: List<Offset>.of(m.points),
    text: m.text,
    noteStyle: m.noteStyle,
  );

  bool _sameRect(Rect? a, Rect? b) {
    final x = a ?? _full;
    final y = b ?? _full;
    return (x.left - y.left).abs() < _kCropEpsilon &&
        (x.top - y.top).abs() < _kCropEpsilon &&
        (x.right - y.right).abs() < _kCropEpsilon &&
        (x.bottom - y.bottom).abs() < _kCropEpsilon;
  }

  Rect? _normalize(Rect r) => _sameRect(r, _full) ? null : r;

  bool _sameMarks(List<PreviewDrawMark> a, List<PreviewDrawMark> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      final x = a[i];
      final y = b[i];
      if (x.tool != y.tool ||
          x.color != y.color ||
          x.text != y.text ||
          !listEquals(x.points, y.points)) {
        return false;
      }
    }
    return true;
  }

  /// The crop the user would get if they finished now.
  Rect? get _effectiveCrop =>
      _mode == _EditMode.crop ? _normalize(_draft) : _committed;

  bool get _draftDiffers => !_sameRect(_draft, _committed);

  bool get _dirty =>
      !_sameRect(_effectiveCrop, _initialCrop) ||
      !_sameMarks(_controller.marks, _initialMarks);

  bool get _canUndo =>
      !_busy &&
      (_controller.canUndo || (_mode == _EditMode.crop && _draftDiffers));

  ImageEditState _currentState() {
    final marks = [for (final m in _controller.marks) _copy(m)];
    final crop = _committed;
    if (crop == null && marks.isEmpty) return const ImageEditState();
    return ImageEditState(cropSrcPx: crop, marks: marks, markSpace: _markSpace);
  }

  ImageEditResult _originalResult() => ImageEditResult(
    bytes: widget.original,
    fileName: widget.fileName,
    mimeType: widget.mimeType,
    state: const ImageEditState(),
  );

  void _undo() {
    if (_busy) return;
    if (_mode == _EditMode.crop && _draftDiffers) {
      setState(() => _draft = _committed ?? _full);
      return;
    }
    _controller.undo();
    // Undoing a Clear brings marks back in the applied crop's space; leaving
    // the crop draggable would let a new drag re-frame them onto other pixels.
    if (_mode == _EditMode.crop && _controller.hasMarks) {
      setState(() {
        _draft = _committed ?? _full;
        _mode = _EditMode.markup;
      });
    }
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent || _confirming) return KeyEventResult.ignored;
    if (event.logicalKey != LogicalKeyboardKey.keyZ) {
      return KeyEventResult.ignored;
    }
    final keys = HardwareKeyboard.instance;
    if (keys.isShiftPressed) return KeyEventResult.ignored;
    if (!(keys.isControlPressed || keys.isMetaPressed)) {
      return KeyEventResult.ignored;
    }
    _undo();
    return KeyEventResult.handled;
  }

  /// Applies the dragged crop as one Undo step. Marks are stored in the
  /// canvas that shows exactly the kept region, so a crop that changed starts
  /// a fresh mark space, measured once the refitted canvas is laid out.
  void _commitCrop() {
    final next = _normalize(_draft);
    if (_sameRect(next, _committed)) return;
    final previousCrop = _committed;
    final previousSpace = _markSpace;
    _controller.pushUndo(() {
      if (!mounted) return;
      setState(() {
        _committed = previousCrop;
        _markSpace = previousSpace;
        _draft = previousCrop ?? _full;
      });
    });
    _committed = next;
    _markSpace = null;
  }

  void _setMode(_EditMode next) {
    if (_busy || next == _mode) return;
    _controller.commitNote();
    if (next == _EditMode.crop && _controller.hasMarks) return;
    setState(() {
      if (next == _EditMode.markup) {
        _commitCrop();
      } else {
        _draft = _committed ?? _full;
      }
      _mode = next;
    });
  }

  void _pop([ImageEditResult? result]) => Navigator.of(context).pop(result);

  /// Escape, back and the X: leaves at once when nothing changed, otherwise
  /// asks in the footer. Pressed again while asking, it goes back to editing.
  void _requestClose() {
    if (_busy) return;
    if (_confirming) {
      _keepEditing();
      return;
    }
    _controller.commitNote();
    if (!_dirty) {
      _pop();
      return;
    }
    setState(() => _confirming = true);
  }

  void _keepEditing() {
    setState(() => _confirming = false);
    _focus.requestFocus();
  }

  Future<void> _done() async {
    if (_busy) return;
    _controller.commitNote();
    setState(() {
      if (_mode == _EditMode.crop) _commitCrop();
      _failed = false;
    });
    final state = _currentState();
    if (state.isEmpty) {
      _pop(_originalResult());
      return;
    }
    setState(() => _busy = true);
    final result = await renderEditedImage(
      source: widget.original,
      sourceSize: widget.sourceSize,
      cropSrcPx: state.cropSrcPx,
      marks: state.marks,
      markSpace: state.markSpace,
    );
    if (!mounted) return;
    switch (result) {
      case EditRenderPng(:final bytes):
        _pop(
          ImageEditResult(
            bytes: bytes,
            fileName: '${_stem(widget.fileName)}.png',
            mimeType: 'image/png',
            state: state,
          ),
        );
      case EditRenderUnchanged():
        _pop(
          ImageEditResult(
            bytes: widget.original,
            fileName: widget.fileName,
            mimeType: widget.mimeType,
            state: state,
          ),
        );
      case EditRenderFailed(:final reason):
        AbLog.error(
          'ImageMarkupEditor',
          'render failed',
          fields: {
            'source':
                '${widget.sourceSize.width.round()}x${widget.sourceSize.height.round()}',
            'crop': '${state.cropSrcPx}',
            'marks': state.marks.length,
            'reason': reason,
          },
        );
        setState(() {
          _busy = false;
          _failed = true;
        });
    }
  }

  static String _stem(String name) {
    final dot = name.lastIndexOf('.');
    return dot > 0 ? name.substring(0, dot) : name;
  }

  /// The largest box of [content]'s aspect inside [avail].
  static Size _fit(Size content, Size avail) {
    if (content.isEmpty || avail.isEmpty) return Size.zero;
    final k = math.min(
      avail.width / content.width,
      avail.height / content.height,
    );
    return Size(content.width * k, content.height * k);
  }

  @override
  Widget build(BuildContext context) {
    final theme = CarbonTheme.of(context);
    final colors = theme.colors;
    return PopScope(
      canPop: false,
      // The route's veto turns Escape and back into a refused pop; this is
      // where they become the same guarded close the X runs.
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) {
          _requestClose();
        }
      },
      child: Focus(
        focusNode: _focus,
        autofocus: true,
        onKeyEvent: _onKey,
        child: Semantics(
          scopesRoute: true,
          namesRoute: true,
          explicitChildNodes: true,
          label: 'Edit image',
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: colors.background,
              border: Border.all(color: colors.borderSubtle01),
            ),
            child: ListenableBuilder(
              listenable: _controller,
              builder: (context, _) => Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  _buildHeader(theme),
                  Expanded(
                    // What is on screen is what the question is about, so it
                    // holds still until answered.
                    child: ExcludeFocus(
                      excluding: _confirming,
                      child: IgnorePointer(
                        ignoring: _confirming,
                        child: _buildBody(theme),
                      ),
                    ),
                  ),
                  if (_confirming)
                    Padding(
                      padding: const EdgeInsets.all(CarbonSpacing.spacing03),
                      child: CarbonInlineConfirm(
                        title: 'Discard edits',
                        body: 'The image stays attached as it was.',
                        confirmLabel: 'Discard',
                        cancelLabel: 'Keep editing',
                        danger: true,
                        onConfirm: _pop,
                        onCancel: _keepEditing,
                      ),
                    )
                  else
                    _buildFooter(theme),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildHeader(CarbonThemeData theme) {
    final colors = theme.colors;
    return DecoratedBox(
      decoration: BoxDecoration(
        color: colors.layer01,
        border: Border(bottom: BorderSide(color: colors.borderSubtle01)),
      ),
      child: Padding(
        padding: const EdgeInsetsDirectional.only(
          start: CarbonSpacing.spacing05,
          end: CarbonSpacing.spacing03,
          top: CarbonSpacing.spacing02,
          bottom: CarbonSpacing.spacing02,
        ),
        child: Row(
          spacing: CarbonSpacing.spacing03,
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Semantics(
                    header: true,
                    child: Text(
                      'Edit image',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.typography.heading.copyWith(
                        color: colors.textPrimary,
                      ),
                    ),
                  ),
                  Text(
                    widget.fileName,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.typography.code.copyWith(
                      color: colors.textSecondary,
                    ),
                  ),
                ],
              ),
            ),
            CarbonButton.iconOnly(
              icon: const CarbonIcon(CarbonIcons.close),
              semanticLabel: 'Close',
              onPressed: _busy || _confirming ? null : _requestClose,
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildBody(CarbonThemeData theme) {
    // Half a target of margin on every side: a crop handle is centred on the
    // crop's edge, so on an edge of the image half of its touch target hangs
    // outside the canvas and must still be on screen.
    final margin = theme.minTarget / 2;
    return IgnorePointer(
      ignoring: _busy,
      child: LayoutBuilder(
        builder: (context, constraints) {
          final avail = Size(
            math.max(0, constraints.maxWidth - margin * 2),
            math.max(0, constraints.maxHeight - margin * 2),
          );
          final cropping = _mode == _EditMode.crop;
          final region = cropping ? _full : (_committed ?? _full);
          final size = _fit(region.size, avail);
          final canvas = Rect.fromLTWH(
            margin + (avail.width - size.width) / 2,
            margin + (avail.height - size.height) / 2,
            size.width,
            size.height,
          );
          if (!cropping && !size.isEmpty) _markSpace ??= size;
          final shown = cropping ? _draft : (_committed ?? _full);
          return Stack(
            clipBehavior: Clip.none,
            children: [
              Positioned.fromRect(
                rect: canvas,
                child: Semantics(
                  key: kImageMarkupCanvasKey,
                  container: true,
                  // The note field lives inside the canvas and keeps its own
                  // node rather than merging into the label.
                  explicitChildNodes: true,
                  image: true,
                  label:
                      'Image, crop area ${shown.width.round()} × ${shown.height.round()}',
                  child: Stack(
                    children: [
                      Positioned.fill(
                        child: _ImageLayer(
                          bytes: widget.original,
                          sourceSize: widget.sourceSize,
                          region: region,
                        ),
                      ),
                      if (!cropping)
                        Positioned.fill(
                          child: MarkupSurface(
                            controller: _controller,
                            markSpace: _markSpace,
                          ),
                        ),
                    ],
                  ),
                ),
              ),
              if (cropping && !size.isEmpty)
                Positioned.fill(
                  child: CropFrame(
                    sourceSize: widget.sourceSize,
                    canvas: canvas,
                    crop: _draft,
                    onChanged: (r) => setState(() => _draft = r),
                  ),
                ),
            ],
          );
        },
      ),
    );
  }

  Widget _buildFooter(CarbonThemeData theme) {
    final locked = _controller.hasMarks;
    final marking = _mode == _EditMode.markup;
    return Padding(
      padding: const EdgeInsets.all(CarbonSpacing.spacing03),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.center,
        spacing: CarbonSpacing.spacing03,
        children: [
          if (_failed)
            Semantics(
              liveRegion: true,
              child: SizedBox(
                width: double.infinity,
                child: CarbonNotification(
                  kind: CarbonNotificationKind.error,
                  title: 'Couldn\'t save the edited image',
                  subtitle: 'You can send the original instead.',
                  announce: false,
                  action: CarbonNotificationAction(
                    label: 'Use original',
                    onPressed: () => _pop(_originalResult()),
                  ),
                ),
              ),
            ),
          ConstrainedBox(
            constraints: BoxConstraints(maxWidth: CarbonModalSize.xs.width),
            child: SizedBox(
              width: double.infinity,
              child: IgnorePointer(
                ignoring: _busy,
                child: CarbonContentSwitcher<_EditMode>(
                  expand: true,
                  semanticLabel: 'Edit mode',
                  value: _mode,
                  onChanged: _setMode,
                  options: [
                    // Marks are stored against the cropped region, so once one
                    // exists the crop can no longer move under it.
                    CarbonOption<_EditMode>(
                      value: _EditMode.crop,
                      label: 'Crop',
                      enabled: !locked,
                    ),
                    const CarbonOption<_EditMode>(
                      value: _EditMode.markup,
                      label: 'Mark up',
                    ),
                  ],
                ),
              ),
            ),
          ),
          MarkupToolBar(
            tool: _controller.tool,
            pen: _controller.pen,
            busy: _busy,
            canUndo: _canUndo,
            canClear: marking && !_busy && _controller.hasMarks,
            onTool: _controller.setTool,
            onPen: _controller.setPen,
            onUndo: _undo,
            onClear: () => _controller.clear(undoable: true),
            onClose: _requestClose,
            onPrimary: () => detached('ImageMarkupEditor', 'done', _done),
            primaryLabel: 'Done',
            primaryIcon: CarbonIcons.checkmark,
            showTools: marking,
            showClose: false,
          ),
        ],
      ),
    );
  }
}

/// The part of the image that [region] (source pixels) selects, stretched to
/// fill this widget's box.
///
/// The whole bitmap is laid out at the scale that puts [region] exactly on the
/// box and clipped, rather than painted by region, so the display decode stays
/// an ordinary cached image.
class _ImageLayer extends StatelessWidget {
  const _ImageLayer({
    required this.bytes,
    required this.sourceSize,
    required this.region,
  });

  final Uint8List bytes;
  final Size sourceSize;
  final Rect region;

  @override
  Widget build(BuildContext context) {
    final longEdge = math.max(sourceSize.width, sourceSize.height);
    final capped = longEdge > _kDisplayMaxEdge;
    final wide = sourceSize.width >= sourceSize.height;
    return LayoutBuilder(
      builder: (context, constraints) {
        final k = region.width <= 0 ? 0.0 : constraints.maxWidth / region.width;
        return ClipRect(
          child: Stack(
            clipBehavior: Clip.none,
            children: [
              Positioned(
                left: -region.left * k,
                top: -region.top * k,
                width: sourceSize.width * k,
                height: sourceSize.height * k,
                child: Image.memory(
                  bytes,
                  fit: BoxFit.fill,
                  filterQuality: FilterQuality.medium,
                  gaplessPlayback: true,
                  excludeFromSemantics: true,
                  cacheWidth: capped && wide ? _kDisplayMaxEdge : null,
                  cacheHeight: capped && !wide ? _kDisplayMaxEdge : null,
                  errorBuilder: (context, _, _) => ColoredBox(
                    color: CarbonTheme.of(context).colors.layer02,
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}
