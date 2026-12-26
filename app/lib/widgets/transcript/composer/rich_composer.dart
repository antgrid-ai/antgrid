import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:fleather/fleather.dart';
import 'package:flutter/material.dart'
    show TextSelectionTheme, TextSelectionThemeData;
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../../../services/clipboard_image_reader.dart';
import '../../../util/ab_log.dart';
import 'composer_controller.dart';
import 'composer_paste.dart';
import 'composer_theme.dart';
import 'smart_enter.dart';

/// Rich prompt composer: raw FleatherEditor (never FleatherField/Toolbar —
/// Material chrome). Renders bare — border/background chrome is owned by the
/// enclosing composer surface (agent_transcript_view), which tracks
/// hover/focus on the whole instrument. Grows with content up to
/// [_maxEditorHeight], then scrolls internally.
class RichComposer extends StatefulWidget {
  const RichComposer({
    super.key,
    required this.controller,
    required this.onSend,
    this.focusNode,
    this.hintText,
    this.keyEventPrelude,
    this.onImagePasted,
  });

  final ComposerController controller;
  final VoidCallback onSend;
  final FocusNode? focusNode;
  final String? hintText;

  /// Runs before smart-enter (the transcript's slash-suggestion nav). A
  /// non-ignored result consumes the key.
  final KeyEventResult Function(FocusNode, KeyEvent)? keyEventPrelude;

  /// Receives an image pasted into the editor. Null leaves paste entirely on
  /// Fleather's default plain-text path.
  final void Function(PastedImage)? onImagePasted;

  @override
  State<RichComposer> createState() => _RichComposerState();
}

class _RichComposerState extends State<RichComposer> {
  late FocusNode _focus;
  bool _ownsFocus = false;

  // ≈8 body lines incl. line spacing + vertical padding; scrolls beyond.
  static const _maxEditorHeight = 176.0;

  /// Built once so the editor never sees a new manager identity on rebuild;
  /// the closures read `widget` lazily, which State keeps current.
  ///
  /// The clipboard manager is the ONLY seam that catches every paste. An
  /// `Actions` override of `PasteTextIntent` catches the keyboard shortcut but
  /// NOT the selection toolbar's Paste — `contextMenuButtonItems` calls
  /// `pasteText()` on the editor state directly, bypassing Actions — and that
  /// button is the primary paste gesture on touch platforms. Both paths funnel
  /// through `clipboardManager.getData()`.
  late final _clipboardManager = FleatherCustomClipboardManager(
    getData: _getClipboardData,
    setData: _setClipboardData,
  );

  /// Mirrors [PlainTextClipboardManager.setData] — supplying a custom manager
  /// replaces copy as well as paste, and the composer's copy stays plain text.
  Future<void> _setClipboardData(FleatherClipboardData data) async {
    if (data.hasPlainText) {
      await Clipboard.setData(ClipboardData(text: data.plainText!));
    }
  }

  Future<FleatherClipboardData?> _getClipboardData() {
    const clipboard = PlainTextClipboardManager();
    final onImagePasted = widget.onImagePasted;
    if (onImagePasted == null) return clipboard.getData();
    return resolveComposerPaste(
      readImage: readClipboardImage,
      onImagePasted: onImagePasted,
      readText: clipboard.getData,
      onImageReadError: (error, stack) => AbLog.error(
        'RichComposer',
        'clipboard image read failed',
        fields: {'error': '$error', 'stack': '$stack'},
      ),
    );
  }

  @override
  void initState() {
    super.initState();
    _attachFocus();
  }

  void _attachFocus() {
    _focus = widget.focusNode ?? FocusNode();
    _ownsFocus = widget.focusNode == null;
    // The node intercepts keys BEFORE the editor's own shortcuts — same
    // pattern as the transcript's suggestion nav (see agent_transcript_view).
    _focus.onKeyEvent = _onKey;
  }

  @override
  void didUpdateWidget(RichComposer oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.focusNode != widget.focusNode) {
      _focus.onKeyEvent = null;
      if (_ownsFocus) _focus.dispose();
      _attachFocus();
    }
  }

  @override
  void dispose() {
    _focus.onKeyEvent = null;
    if (_ownsFocus) _focus.dispose();
    super.dispose();
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    final prelude = widget.keyEventPrelude?.call(node, event);
    if (prelude != null && prelude != KeyEventResult.ignored) return prelude;
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    final key = event.logicalKey;
    if (key != LogicalKeyboardKey.enter &&
        key != LogicalKeyboardKey.numpadEnter) {
      return KeyEventResult.ignored;
    }
    final keys = HardwareKeyboard.instance;
    final action = decideEnter(
      caretLineIsPlain: widget.controller.caretLineIsPlain,
      isShift: keys.isShiftPressed,
      isCtrlOrCmd: keys.isControlPressed || keys.isMetaPressed,
      // onKeyEvent only ever fires for hardware keys; soft-keyboard Enter
      // reaches the editor directly and stays a newline.
      hasHardwareKeyboard: true,
    );
    if (action == EnterAction.send) {
      widget.onSend();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final t = CarbonTheme.of(context);
    final c = t.colors;
    return Stack(
      children: [
        // Fleather has no placeholder; overlay the hint while empty.
        if (widget.hintText != null)
          ListenableBuilder(
            listenable: widget.controller,
            builder: (context, _) => widget.controller.isEmpty
                ? IgnorePointer(
                    // Same body role and zero inset as the editor's first
                    // line, so the hint sits on the baseline of the first
                    // typed character.
                    child: ExcludeSemantics(
                      child: Text(
                        widget.hintText!,
                        style: t.typography.body.copyWith(
                          color: c.textPlaceholder,
                        ),
                      ),
                    ),
                  )
                : const SizedBox.shrink(),
          ),
        // The hint is a separate text that goes once something is typed, so
        // the editor carries the name itself.
        Semantics(
          container: true,
          textField: true,
          multiline: true,
          label: widget.hintText?.replaceAll('…', '') ?? 'Message',
          child: TextSelectionTheme(
            data: TextSelectionThemeData(
              cursorColor: c.textPrimary,
              selectionColor: c.highlight,
              selectionHandleColor: c.textPrimary,
            ),
            child: FleatherTheme(
              data: buildComposerTheme(context),
              // The cap is applied here because FleatherEditor drops its own
              // maxHeight whenever scrollable is true, and then grows with the
              // text until the composer's control row, send key included, is
              // pushed off screen.
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: _maxEditorHeight),
                child: FleatherEditor(
                  controller: widget.controller.fleather,
                  focusNode: _focus,
                  clipboardManager: _clipboardManager,
                  // Insets come from the parent surface; the prompt marker
                  // beside the editor is seated against the first line's top
                  // edge.
                  padding: EdgeInsets.zero,
                  scrollable: true,
                  expands: false,
                  textCapitalization: TextCapitalization.sentences,
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}
