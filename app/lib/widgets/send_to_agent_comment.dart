import 'dart:async';
import 'dart:math' as math;

import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../constants/breakpoints.dart';
import '../design/ab_carbon.dart';
import '../design/app_toast.dart';
import 'carbon_code_style.dart';

/// Returns the formatted message string, or null if cancelled.
///
/// [imageBytes], when given, is shown as a thumbnail above the text preview —
/// the capture routes (an element pick, a drawing over the preview) attach a
/// picture the user never otherwise sees before it reaches the agent, and a
/// crop of the wrong element is only obvious when you can look at it.
///
/// [anchorLink] pins the popover under whatever triggered it (typically a
/// `CompositedTransformTarget` around a "Send to Agent" button) instead of
/// the window centre — so the box appears where the user was just looking,
/// beside the selection it's about. Desktop/tablet only: the phone modal is
/// full screen, so there is nothing to anchor and it ignores this.
/// [above] opens the box upward, for a trigger docked at the window's bottom.
Future<String?> showSendToAgentComment({
  required BuildContext context,
  required String selectedText,
  required String sourceLabel,
  Uint8List? imageBytes,
  LayerLink? anchorLink,
  bool above = false,
}) async {
  final screenWidth = MediaQuery.of(context).size.width;
  final isMobile = screenWidth < kCompactBreakpoint;

  if (isMobile) {
    return _showModal(context, selectedText, sourceLabel, imageBytes);
  } else {
    return _showPopover(
      context,
      selectedText,
      sourceLabel,
      imageBytes,
      anchorLink,
      above,
    );
  }
}

void showSentToAgentToast(BuildContext context) {
  showAppToast(
    context,
    'Sent to agent',
    kind: ToastKind.success,
    duration: const Duration(milliseconds: 1500),
  );
}

/// Counterpart to [showSentToAgentToast] for a send the transport refused.
///
/// Nothing was buffered, so this is the user's only notice that the text they
/// captured is gone — every surface that hands text to the agent's terminal
/// owes the same sentence, or the same failure reads differently depending on
/// where it happened.
void showSendRefusedToast(BuildContext context) {
  showAppToast(
    context,
    "couldn't send — the session is reconnecting",
    kind: ToastKind.error,
  );
}

/// The caller's relay when it sits under a Carbon scope, else null: a caller
/// outside any `AbCarbonScope` (the preview screen) must not let the box fall
/// back to the package's Carbon White compact.
CarbonScopeRelay? _relayOf(BuildContext context) =>
    CarbonTheme.listenableOf(context) != null
    ? CarbonScopeRelay.of(context)
    : null;

Widget _scoped(CarbonScopeRelay? relay, Widget child) =>
    relay != null ? relay.wrap(child) : AbCarbonScope(child: child);

/// Form modals stay adaptive: full screen on a phone.
Future<String?> _showModal(
  BuildContext context,
  String selectedText,
  String sourceLabel,
  Uint8List? imageBytes,
) {
  final scoped = CarbonTheme.listenableOf(context) != null;
  Widget form(BuildContext modalContext) => _CommentContent(
    selectedText: selectedText,
    sourceLabel: sourceLabel,
    imageBytes: imageBytes,
    modal: true,
    onSend: (message) => Navigator.of(modalContext).pop(message),
    onCancel: () => Navigator.of(modalContext).pop(),
  );
  return showCarbonModal<String>(
    context,
    // The modal route re-wraps the caller's own theme; only an unscoped
    // caller needs a scope supplied here.
    builder: scoped
        ? form
        : (_) => AbCarbonScope(child: Builder(builder: form)),
  );
}

/// Anchored to [anchorLink] when one is given — hanging the box off the
/// button that triggered it, top-right of the terminal, rather than dropping
/// it in the window's centre where nothing else on screen points to it. Falls
/// back to centred when there's no link (a caller with no fixed trigger
/// widget to hang off).
///
/// Growth is leftward and downward from the button's bottom-right corner —
/// the button lives at the panel's trailing edge, so leftward is the only
/// direction that stays inside it, same reasoning as `WorkspaceMenuButton`'s
/// popup. [_clampedPopoverWidth] is what keeps that leftward box from
/// overrunning the left edge on a narrow panel.
Future<String?> _showPopover(
  BuildContext context,
  String selectedText,
  String sourceLabel,
  Uint8List? imageBytes,
  LayerLink? anchorLink,
  bool above,
) async {
  final overlay = Overlay.of(context);
  final relay = _relayOf(context);
  final completer = Completer<String?>();
  final previousFocus = FocusManager.instance.primaryFocus;
  final scopeNode = FocusScopeNode(debugLabel: 'send to agent popover');
  late OverlayEntry entry;

  void close([String? message]) {
    if (completer.isCompleted) return;
    entry.remove();
    if (previousFocus?.context?.mounted ?? false) {
      previousFocus!.requestFocus();
    }
    WidgetsBinding.instance.addPostFrameCallback((_) => scopeNode.dispose());
    completer.complete(message);
  }

  entry = OverlayEntry(
    builder: (_) => _scoped(
      relay,
      Builder(
        builder: (context) {
          final theme = CarbonTheme.of(context);
          final size = MediaQuery.sizeOf(context);
          final surface = Container(
            width: _clampedPopoverWidth(size.width),
            // Never taller than the window it floats in — a large capture
            // preview would otherwise push the comment field and the Send
            // button off the bottom.
            constraints: BoxConstraints(maxHeight: size.height * 0.8),
            decoration: BoxDecoration(
              color: theme.layer(1),
              border: Border.all(
                color: theme.borderSubtle(1),
                width: CarbonBorders.hairline,
              ),
            ),
            child: _CommentContent(
              selectedText: selectedText,
              sourceLabel: sourceLabel,
              imageBytes: imageBytes,
              modal: false,
              onSend: close,
              onCancel: close,
            ),
          );
          // An overlay entry gets none of a route's dialog behaviour, so the
          // name, the focus loop and Escape are supplied here.
          final dialog = CallbackShortcuts(
            bindings: {
              const SingleActivator(LogicalKeyboardKey.escape): close,
            },
            child: FocusScope(
              node: scopeNode,
              child: Semantics(
                scopesRoute: true,
                namesRoute: true,
                explicitChildNodes: true,
                label: 'Send to agent',
                child: surface,
              ),
            ),
          );
          return Stack(
            children: [
              // Opaque and full-screen so the click that dismisses the box is
              // swallowed rather than landing on whatever is underneath.
              GestureDetector(
                onTap: close,
                behavior: HitTestBehavior.opaque,
                child: const SizedBox.expand(),
              ),
              anchorLink == null
                  ? Center(child: dialog)
                  : CompositedTransformFollower(
                      link: anchorLink,
                      targetAnchor: above
                          ? Alignment.topRight
                          : Alignment.bottomRight,
                      followerAnchor: above
                          ? Alignment.bottomRight
                          : Alignment.topRight,
                      offset: Offset(
                        0,
                        above
                            ? -CarbonSpacing.spacing03
                            : CarbonSpacing.spacing03,
                      ),
                      // The follower otherwise hangs off the RIGHT edge of its
                      // target with no bound — off the button is off the window
                      // too, since the button itself sits at the panel's own
                      // trailing edge.
                      child: Align(
                        alignment: above
                            ? Alignment.bottomRight
                            : Alignment.topRight,
                        child: dialog,
                      ),
                    ),
            ],
          );
        },
      ),
    ),
  );

  overlay.insert(entry);
  return completer.future;
}

/// [_kPopoverWidth], but never wider than the window can show with a margin
/// on both sides — the anchored placement grows leftward off a button
/// pinned to the right edge, so an unclamped width is what would otherwise
/// run past the LEFT edge on a narrow panel (a docked context pane, a
/// tablet split) that the centred placement never had to worry about.
double _clampedPopoverWidth(double screenWidth) =>
    math.min(_kPopoverWidth, screenWidth - CarbonSpacing.spacing05 * 2);

const double _kPopoverWidth = 480.0;

/// Default ceiling on [CaptureImagePreview]. Tall enough to recognise a
/// cropped element or a drawing without squinting, short enough that the
/// comment field stays in view without scrolling for the common case.
const double _kCapturePreviewMaxHeight = 380.0;

class _CommentContent extends StatefulWidget {
  final String selectedText;
  final String sourceLabel;
  final Uint8List? imageBytes;

  /// The modal layout (title, footer actions) rather than the popover's own
  /// header and Send row.
  final bool modal;
  final ValueChanged<String> onSend;
  final VoidCallback onCancel;

  const _CommentContent({
    required this.selectedText,
    required this.sourceLabel,
    required this.imageBytes,
    required this.modal,
    required this.onSend,
    required this.onCancel,
  });

  @override
  State<_CommentContent> createState() => _CommentContentState();
}

class _CommentContentState extends State<_CommentContent> {
  final _commentController = TextEditingController();
  late final FocusNode _focusNode;

  @override
  void initState() {
    super.initState();
    // Enter sends and Shift+Enter breaks the line, so Send cannot ride on
    // onSubmitted: a multiline field answers Enter with a newline action.
    _focusNode = FocusNode(
      onKeyEvent: (node, event) {
        if (event is KeyDownEvent &&
            event.logicalKey == LogicalKeyboardKey.escape) {
          widget.onCancel();
          return KeyEventResult.handled;
        }
        if (event is KeyDownEvent &&
            event.logicalKey == LogicalKeyboardKey.enter &&
            !HardwareKeyboard.instance.isShiftPressed) {
          _send();
          return KeyEventResult.handled;
        }
        return KeyEventResult.ignored;
      },
    );
    // An overlay entry has no focus containment of its own to hand focus to
    // the field, unlike the modal route, which the field's autofocus joins.
    if (!widget.modal) _focusNode.requestFocus();
  }

  @override
  void dispose() {
    _commentController.dispose();
    _focusNode.dispose();
    super.dispose();
  }

  void _send() {
    final comment = _commentController.text.trim();
    final buffer = StringBuffer();
    if (comment.isNotEmpty) {
      buffer.writeln(comment);
    }
    buffer.writeln(widget.sourceLabel);
    buffer.write(widget.selectedText);
    widget.onSend(buffer.toString());
  }

  Widget _fields(BuildContext context) {
    final theme = CarbonTheme.of(context);
    final preview = widget.selectedText.length > 200
        ? '${widget.selectedText.substring(0, 200)}...'
        : widget.selectedText;
    final previewLines = preview.split('\n');
    final truncatedPreview = previewLines.length > 3
        ? '${previewLines.take(3).join('\n')}...'
        : preview;
    final image = widget.imageBytes;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (image != null) ...[
          CaptureImagePreview(bytes: image),
          const SizedBox(height: CarbonSpacing.spacing03),
        ],
        Container(
          padding: const EdgeInsets.all(CarbonSpacing.spacing03),
          decoration: BoxDecoration(
            color: theme.field(1),
            border: Border.all(
              color: theme.borderSubtle(1),
              width: CarbonBorders.hairline,
            ),
          ),
          child: Text(
            truncatedPreview,
            style: CarbonCodeStyle.of(
              context,
            ).text.copyWith(color: theme.colors.textSecondary),
            maxLines: 3,
            overflow: TextOverflow.ellipsis,
          ),
        ),
        const SizedBox(height: CarbonSpacing.spacing04),
        CarbonTextInput(
          controller: _commentController,
          focusNode: _focusNode,
          variant: CarbonTextInputVariant.multiline,
          minLines: 2,
          maxLines: 2,
          label: 'Comment (optional)',
          autofocus: true,
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    if (widget.modal) {
      return CarbonModal(
        title: 'Send to agent',
        label: widget.sourceLabel,
        body: _fields(context),
        actions: [
          CarbonModalAction(
            label: 'Cancel',
            kind: CarbonButtonKind.secondary,
            onPressed: widget.onCancel,
          ),
          CarbonModalAction(label: 'Send', onPressed: _send),
        ],
      );
    }
    final theme = CarbonTheme.of(context);
    return Padding(
      padding: const EdgeInsets.all(CarbonSpacing.spacing05),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Expanded(
                child: Text(
                  widget.sourceLabel,
                  style: CarbonCodeStyle.baseTextFor(
                    theme,
                  ).copyWith(color: theme.colors.textHelper),
                ),
              ),
              CarbonTooltip(
                message: 'Cancel',
                alignment: CarbonTooltipAlignment.end,
                child: CarbonButton.iconOnly(
                  key: const ValueKey<String>('send-to-agent-cancel'),
                  icon: const CarbonIcon(CarbonIcons.close),
                  semanticLabel: 'Cancel',
                  size: CarbonButtonSize.small,
                  onPressed: widget.onCancel,
                ),
              ),
            ],
          ),
          const SizedBox(height: CarbonSpacing.spacing03),
          Flexible(child: SingleChildScrollView(child: _fields(context))),
          const SizedBox(height: CarbonSpacing.spacing04),
          Align(
            alignment: Alignment.centerRight,
            child: CarbonButton(
              label: 'Send',
              size: CarbonButtonSize.small,
              icon: const CarbonIcon(CarbonIcons.send),
              onPressed: _send,
            ),
          ),
        ],
      ),
    );
  }
}

/// The exact image about to be attached, shown before it is. Shared by the
/// comment popover above and by `showAutoSendCapture` (the draw tool's
/// auto-send dialog), so both surfaces show the pending capture at the same
/// size.
///
/// Decoded at [_kCaptureDecodeWidth] rather than natively: a viewport capture
/// is a multi-megapixel bitmap, and holding one at full size to draw it a
/// couple of hundred pixels wide is the difference between a thumbnail and a
/// spike in memory every time this box opens.
class CaptureImagePreview extends StatelessWidget {
  const CaptureImagePreview({
    super.key,
    required this.bytes,
    this.maxHeight = _kCapturePreviewMaxHeight,
  });

  static const int _kCaptureDecodeWidth = 960;

  final Uint8List bytes;
  final double maxHeight;

  @override
  Widget build(BuildContext context) {
    final theme = CarbonTheme.of(context);
    return ConstrainedBox(
      constraints: BoxConstraints(maxHeight: maxHeight),
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: theme.field(1),
          border: Border.all(
            color: theme.borderSubtle(1),
            width: CarbonBorders.hairline,
          ),
        ),
        child: Image.memory(
          bytes,
          cacheWidth: _kCaptureDecodeWidth,
          fit: BoxFit.contain,
          // A capture that somehow won't decode must not take the whole
          // send flow down with it — the text half of the message is still
          // worth sending.
          errorBuilder: (context, _, _) => Padding(
            padding: const EdgeInsets.all(CarbonSpacing.spacing03),
            child: Text(
              'Preview unavailable',
              style: theme.typography.helper.copyWith(
                color: theme.colors.textHelper,
              ),
            ),
          ),
        ),
      ),
    );
  }
}
