import 'dart:async';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/services.dart'
    show HardwareKeyboard, KeyDownEvent, LogicalKeyboardKey;
import 'package:flutter/widgets.dart';

import '../design/ab_carbon.dart';
import 'carbon_confirm.dart';
import 'markup/markup_marks.dart';
import 'markup/markup_surface.dart';
import 'markup/markup_toolbar.dart';

export 'markup/markup_marks.dart';

/// Flattens [marks] onto [screenshot] at the screenshot's own resolution.
///
/// [overlaySize] is the size the marks were drawn in — the live preview's
/// box, which the capture is a pixel-for-pixel image of — so the width ratio
/// between the two is the only scale factor needed. Returns null if the
/// screenshot can't be decoded or encoded.
Future<Uint8List?> compositePreviewMarks({
  required Uint8List screenshot,
  required List<PreviewDrawMark> marks,
  required Size overlaySize,
}) async {
  if (marks.isEmpty) return screenshot;

  ui.Codec? codec;
  ui.Image? image;
  ui.Image? flattened;
  ui.Picture? picture;
  try {
    codec = await ui.instantiateImageCodec(screenshot);
    image = (await codec.getNextFrame()).image;
    final scale = overlaySize.width > 0 ? image.width / overlaySize.width : 1.0;
    final recorder = ui.PictureRecorder();
    final canvas = Canvas(recorder);
    canvas.drawImage(image, Offset.zero, Paint());
    paintPreviewMarks(
      canvas,
      marks,
      scale,
      bounds: Size(image.width.toDouble(), image.height.toDouble()),
    );
    picture = recorder.endRecording();
    flattened = await picture.toImage(image.width, image.height);
    final data = await flattened.toByteData(format: ui.ImageByteFormat.png);
    return data?.buffer.asUint8List();
  } on Object {
    return null;
  } finally {
    picture?.dispose();
    flattened?.dispose();
    image?.dispose();
    codec?.dispose();
  }
}

/// Draw-on-the-live-preview annotation layer: a transparent capture surface
/// sitting directly over the page, plus one floating tool bar.
///
/// Deliberately NOT a capture-then-annotate flow. Freezing the page into a
/// still and swapping it in for the live view costs a visible flicker and a
/// whole change of surface every time the pencil is pressed, for a step the
/// user never asked for — they want to circle something on the page in front
/// of them. So nothing is captured until [onSend]: the marks live in this
/// overlay's own coordinates, and only then is the viewport rasterized and
/// the drawing flattened onto it (see [compositePreviewMarks]).
///
/// The host (`preview_screen.dart`) supplies [captureScreenshot] and owns
/// uploading the flattened bytes and composing the agent message.
class PreviewDrawOverlay extends StatefulWidget {
  const PreviewDrawOverlay({
    super.key,
    required this.captureScreenshot,
    required this.onClose,
    required this.onSend,
  });

  /// Rasterizes the previewed page's current viewport, or null on failure.
  /// Called once, at send time.
  final Future<Uint8List?> Function() captureScreenshot;

  /// Called once the user has dismissed — after confirming, when there were
  /// marks to lose.
  final VoidCallback onClose;

  /// Called with the screenshot and the drawing flattened together as PNG.
  final ValueChanged<Uint8List> onSend;

  @override
  State<PreviewDrawOverlay> createState() => PreviewDrawOverlayState();
}

class PreviewDrawOverlayState extends State<PreviewDrawOverlay> {
  late final MarkupController _controller;
  final GlobalKey _canvasKey = GlobalKey();

  /// A context under the Carbon scope, for presenting the discard modal: this
  /// State's own context sits above the scope and would hand the modal no
  /// Carbon theme.
  final GlobalKey _scopedKey = GlobalKey();

  /// Holds primary focus for the overlay so Ctrl+Z (Cmd+Z on macOS) reaches
  /// [_controller] the same way the toolbar button does. The note editor's own
  /// [FocusNode] takes it over the moment a note is opened, same as any
  /// other descendant focus.
  final FocusNode _overlayFocus = FocusNode(debugLabel: 'PreviewDrawOverlay');

  bool _sending = false;

  @override
  void initState() {
    super.initState();
    _controller = MarkupController(returnFocus: _overlayFocus);
    // `autofocus` on the Focus widget below only wins when nothing else in
    // the scope is already focused — the address bar (or whatever the user
    // last touched before arming the pencil) is still mounted underneath and
    // usually still holds it, which is what left Ctrl+Z with nowhere to
    // land. An explicit request, once the overlay is actually in the tree,
    // forces it over regardless of who had it before.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _overlayFocus.requestFocus();
    });
  }

  @override
  void dispose() {
    _controller.dispose();
    _overlayFocus.dispose();
    super.dispose();
  }

  /// Ctrl+Z (Cmd+Z on macOS) undoes the last mark, mirroring the toolbar
  /// button. Shift is excluded so a future redo shortcut (Ctrl+Shift+Z) has
  /// somewhere to land without this swallowing it first.
  KeyEventResult _onOverlayKey(FocusNode node, KeyEvent event) {
    if (event is! KeyDownEvent) return KeyEventResult.ignored;
    if (event.logicalKey != LogicalKeyboardKey.keyZ) {
      return KeyEventResult.ignored;
    }
    final keys = HardwareKeyboard.instance;
    if (keys.isShiftPressed) return KeyEventResult.ignored;
    final isUndoModifier = keys.isControlPressed || keys.isMetaPressed;
    if (!isUndoModifier) return KeyEventResult.ignored;
    _controller.undo();
    return KeyEventResult.handled;
  }

  Size get _canvasSize {
    final box = _canvasKey.currentContext?.findRenderObject() as RenderBox?;
    return box?.size ?? Size.zero;
  }

  /// Dismissing is only cheap while there is nothing to lose: once marks
  /// exist, the close button sits one slip away from a drawing that cannot be
  /// recovered, which is exactly the case the confirm is for.
  ///
  /// Public so the host can route a system back gesture through the same
  /// guard instead of around it — see `preview_screen.dart`'s
  /// `_backFromPreview`.
  Future<void> requestClose() async {
    _controller.commitNote();
    if (!_controller.hasMarks) {
      widget.onClose();
      return;
    }
    final scoped = _scopedKey.currentContext;
    if (scoped == null) return;
    final discard = await showCarbonConfirm(
      scoped,
      title: 'Discard drawing?',
      body: 'Your marks on this page will be lost.',
      confirmLabel: 'Discard',
      cancelLabel: 'Keep drawing',
      danger: true,
    );
    if (!mounted || !discard) return;
    widget.onClose();
  }

  Future<void> _send() async {
    if (_sending) return;
    _controller.commitNote();
    final size = _canvasSize;
    setState(() => _sending = true);
    try {
      final screenshot = await widget.captureScreenshot();
      if (screenshot == null || !mounted) return;
      final flattened = await compositePreviewMarks(
        screenshot: screenshot,
        marks: _controller.marks,
        overlaySize: size,
      );
      if (flattened == null || !mounted) return;
      widget.onSend(flattened);
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Focus(
      focusNode: _overlayFocus,
      autofocus: true,
      onKeyEvent: _onOverlayKey,
      // One scope at a fixed position: the bar, the note editor and the
      // discard modal's presenting context all need the same Carbon theme,
      // and the canvas between them builds no Carbon widget.
      child: AbCarbonScope(
        child: Builder(
          key: _scopedKey,
          builder: (_) {
            return Stack(
              key: _canvasKey,
              children: [
                Positioned.fill(
                  child: MarkupSurface(
                    controller: _controller,
                    canvasKey: const ValueKey('preview-draw-canvas'),
                  ),
                ),
                Positioned(
                  left: CarbonSpacing.spacing03,
                  right: CarbonSpacing.spacing03,
                  bottom: CarbonSpacing.spacing04,
                  child: Center(
                    child: ListenableBuilder(
                      listenable: _controller,
                      builder: (context, _) => MarkupToolBar(
                        tool: _controller.tool,
                        pen: _controller.pen,
                        busy: _sending,
                        canUndo: _controller.hasMarks,
                        canClear: _controller.hasMarks,
                        onTool: _controller.setTool,
                        onPen: _controller.setPen,
                        onUndo: _controller.undo,
                        onClear: _controller.clear,
                        onClose: () => unawaited(requestClose()),
                        onPrimary: () => unawaited(_send()),
                        primaryLabel: 'Send',
                        primaryIcon: CarbonIcons.send,
                        primarySemantic: 'Send',
                      ),
                    ),
                  ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }
}
