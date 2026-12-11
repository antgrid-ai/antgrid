import 'dart:typed_data';

import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/widgets.dart';

import '../../../providers/upload_target.dart';
import '../../attach_progress.dart';
import '../../markup/image_markup_editor.dart';

/// [probing] and [held] precede any upload: the first while the bytes are
/// being checked for an editable still image, the second while an editable
/// image waits on the device for the user to send or edit it.
enum AttachmentStatus { probing, held, uploading, done, error }

/// Ceiling on the bytes held unuploaded per session. Held images sit in memory
/// twice over once edited (original plus result), so beyond this new images go
/// straight to the bridge rather than risk the process.
const int kMaxHeldAttachmentBytes = 60 * 1024 * 1024;

/// One file attached to the composer. Mutable: the owning widget updates
/// status/progress in setState as the upload advances.
class ComposerAttachment {
  ComposerAttachment({
    required this.fileName,
    required this.bytes,
    this.mimeType,
    this.status = AttachmentStatus.uploading,
    this.target,
  }) : originalFileName = fileName,
       originalMimeType = mimeType;

  /// Replaced by an edit, which renames the file to the PNG it produced.
  String fileName;

  /// Sent with the upload so the bridge can record the type it was told; a
  /// picked file leaves it null (the name carries the extension).
  String? mimeType;

  /// What the picker or clipboard supplied; the editor always starts from
  /// these, never from an already-flattened result.
  final String originalFileName;
  final String? originalMimeType;

  /// Where the upload goes, captured when the file arrived: focus can move to
  /// another project before the user presses send.
  final UploadTarget? target;

  /// The unedited bytes of an editable image, kept while it can still be
  /// edited or retried; null for anything else and once uploaded.
  Uint8List? original;

  /// Oriented pixel size of [original], from the probe.
  Size? sourceSize;

  ImageEditState editState = const ImageEditState();

  /// Bumped by every upload start and by removal, so an upload that finishes
  /// after its chip was retried or removed can tell it no longer owns it.
  int uploadGeneration = 0;

  /// Bytes this attachment keeps in memory only because it is not uploaded.
  int get heldByteCount {
    if (status != AttachmentStatus.held) return 0;
    final current = bytes;
    final source = original;
    return (current?.length ?? 0) +
        (source == null || identical(source, current) ? 0 : source.length);
  }

  /// Takes the editor's answer as the bytes to upload.
  void applyEdit(ImageEditResult result) {
    bytes = result.bytes;
    fileName = result.fileName;
    mimeType = result.mimeType;
    editState = result.state;
    thumbnail = null;
  }

  /// Kept until the upload succeeds so an error chip can retry without
  /// re-picking; nulled on success to release up to 20 MB promptly.
  Uint8List? bytes;

  AttachmentStatus status;

  /// Read only while [status] is uploading.
  late AttachProgress progress = AttachProgress.staging(fileName);

  /// Absolute path on the bridge machine — what the prompt text references.
  String? path;

  /// Project-relative twin of [path], the only form `file:read` accepts, so it
  /// is what a preview reads by. Null from a bridge predating the field, which
  /// simply means no preview rather than a guessed path.
  String? relPath;

  /// The bridge's own verdict on whether it can render this file, from the same
  /// table `file:read` answers from. Null = no viewer for it. Distinct from
  /// [mimeType], which is only what the app DECLARED at attach time and is not
  /// evidence of anything.
  String? previewMimeType;

  /// Downscaled still, decoded while [bytes] was still held. A pasted image is
  /// named `pasted-image.png`, which identifies nothing — the thumbnail is how
  /// the user tells two of them apart.
  Uint8List? thumbnail;

  /// A preview needs a readable path AND a type the bridge admits to rendering.
  /// Both come from the upload result, so this is only ever true once done.
  bool get canPreview => relPath != null && previewMimeType != null;
}

/// Appends staged upload paths to the outgoing prompt text. Every agent CLI
/// reads local paths with its own tools, so a plain-text reference works
/// uniformly across claude-code/codex/opencode.
String appendAttachmentPaths(String text, List<String> paths) {
  if (paths.isEmpty) return text;
  final block = paths.map((p) => 'Attached file: $p').join('\n');
  return text.isEmpty ? block : '$text\n\n$block';
}

/// Renders one FileUploader-style item per attachment above the composer's
/// control strip. Pure widget: all mutation goes through the callbacks. Only
/// valid inside an `AbCarbonScope`.
///
/// Touch density stacks full-width rows; desktop wraps fixed-width items.
class ComposerAttachmentChips extends StatelessWidget {
  const ComposerAttachmentChips({
    super.key,
    required this.attachments,
    required this.onRemove,
    required this.onRetry,
    this.onPreview,
    this.onEdit,
  });

  final List<ComposerAttachment> attachments;
  final void Function(ComposerAttachment) onRemove;
  final void Function(ComposerAttachment) onRetry;

  /// Opens a preview. Only ever offered for an attachment the BRIDGE said it
  /// can render ([ComposerAttachment.canPreview]) — an item with no viewer
  /// behind it stays inert rather than opening an error.
  final void Function(ComposerAttachment)? onPreview;

  /// Opens the editor on an image that has not been uploaded. Null hides the
  /// Edit button.
  final void Function(ComposerAttachment)? onEdit;

  @override
  Widget build(BuildContext context) {
    if (attachments.isEmpty) return const SizedBox.shrink();
    final touch = CarbonTheme.of(context).isTouch;
    final items = [
      for (final a in attachments)
        _AttachmentItem(
          attachment: a,
          onRemove: onRemove,
          onRetry: onRetry,
          onPreview: a.status == AttachmentStatus.done && a.canPreview
              ? onPreview
              : null,
          onEdit: onEdit,
        ),
    ];
    return Padding(
      padding: const EdgeInsets.fromLTRB(
        CarbonSpacing.spacing03,
        CarbonSpacing.spacing03,
        CarbonSpacing.spacing03,
        0,
      ),
      child: touch
          ? Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                for (var i = 0; i < items.length; i++) ...[
                  if (i > 0) const SizedBox(height: CarbonSpacing.spacing02),
                  items[i],
                ],
              ],
            )
          : Wrap(
              spacing: CarbonSpacing.spacing03,
              runSpacing: CarbonSpacing.spacing02,
              children: [
                for (final item in items)
                  SizedBox(width: _kDesktopItemWidth, child: item),
              ],
            ),
    );
  }
}

class _AttachmentItem extends StatelessWidget {
  const _AttachmentItem({
    required this.attachment,
    required this.onRemove,
    required this.onRetry,
    this.onPreview,
    this.onEdit,
  });

  final ComposerAttachment attachment;
  final void Function(ComposerAttachment) onRemove;
  final void Function(ComposerAttachment) onRetry;
  final void Function(ComposerAttachment)? onPreview;
  final void Function(ComposerAttachment)? onEdit;

  @override
  Widget build(BuildContext context) {
    final theme = CarbonTheme.of(context);
    final colors = theme.colors;
    final a = attachment;
    final uploading = a.status == AttachmentStatus.uploading;
    final failed = a.status == AttachmentStatus.error;
    final held = a.status == AttachmentStatus.held;
    final probing = a.status == AttachmentStatus.probing;
    final level = (CarbonLayer.of(context) + 1).clamp(1, 3);
    final thumbnail = a.thumbnail;
    final code = theme.typography.code;
    final nameColor = uploading || held || probing
        ? colors.textSecondary
        : colors.textPrimary;
    final canEdit = onEdit != null && a.original != null;
    final editable =
        canEdit && (held || failed) && a.bytes != null;

    final Widget name = failed
        ? Text.rich(
            TextSpan(
              children: [
                TextSpan(
                  text: a.fileName,
                  style: TextStyle(color: nameColor),
                ),
                TextSpan(
                  text: ' · failed',
                  style: TextStyle(color: colors.textError),
                ),
              ],
            ),
            style: code,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          )
        : Text(
            uploading ? a.progress.label : a.fileName,
            style: code.copyWith(color: nameColor),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          );

    final body = Padding(
      padding: const EdgeInsets.only(left: CarbonSpacing.spacing03),
      child: Row(
        children: [
          SizedBox.square(
            dimension: _kThumbnailExtent,
            child: thumbnail != null
                ? Image.memory(
                    thumbnail,
                    width: _kThumbnailExtent,
                    height: _kThumbnailExtent,
                    fit: BoxFit.cover,
                    // The still is already decoded at its display size;
                    // letting Flutter re-scale it on every rebuild would undo
                    // that.
                    filterQuality: FilterQuality.medium,
                  )
                : Center(
                    child: CarbonIcon(
                      CarbonIcons.document,
                      color: colors.iconSecondary,
                    ),
                  ),
          ),
          const SizedBox(width: CarbonSpacing.spacing03),
          if (failed) ...[
            CarbonIcon(CarbonIcons.errorFilled, color: colors.supportError),
            const SizedBox(width: CarbonSpacing.spacing02),
          ],
          Expanded(child: name),
        ],
      ),
    );

    // A held chip's body opens the editor, the one thing it can do before the
    // upload; once sent it opens the bridge's preview instead.
    final VoidCallback? onBodyPressed = held && editable
        ? () => onEdit!(a)
        : onPreview == null
        ? null
        : () => onPreview!(a);
    final Widget tappable = onBodyPressed == null
        ? body
        : CarbonInteraction(
            onPressed: onBodyPressed,
            label: a.fileName,
            value: held ? 'Ready to send, not uploaded' : null,
            excludeChildSemantics: true,
            builder: (context, state, _) => CarbonFocusRing(
              visible: state.focusVisible,
              child: ColoredBox(
                color: state.pressed
                    ? theme.layerActive(level)
                    : state.hovered
                    ? theme.layerHover(level)
                    : const Color(0x00000000),
                child: body,
              ),
            ),
          );

    return SizedBox(
      height: theme.isTouch ? theme.minTarget : _kCompactItemHeight,
      child: Stack(
        children: [
          Positioned.fill(child: ColoredBox(color: theme.layer(level))),
          Row(
            children: [
              Expanded(child: tappable),
              if (failed)
                CarbonButton.iconOnly(
                  icon: const CarbonIcon(CarbonIcons.renew),
                  semanticLabel: 'Retry upload',
                  onPressed: () => onRetry(a),
                ),
              if (canEdit)
                CarbonButton.iconOnly(
                  icon: const CarbonIcon(CarbonIcons.edit),
                  semanticLabel: 'Edit image',
                  onPressed: editable ? () => onEdit!(a) : null,
                ),
              CarbonButton.iconOnly(
                icon: const CarbonIcon(CarbonIcons.close),
                semanticLabel: 'Remove attachment',
                onPressed: () => onRemove(a),
              ),
            ],
          ),
          if (uploading)
            // Painted over the bottom edge rather than stacked below the row,
            // so the item keeps the height it settles at.
            Positioned(
              left: 0,
              right: 0,
              bottom: 0,
              height: _kProgressExtent,
              child: _ProgressRule(fraction: a.progress.fraction),
            ),
          if (failed)
            Positioned.fill(
              child: IgnorePointer(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    border: Border.all(
                      color: colors.supportError,
                      width: CarbonBorders.focus,
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// Determinate fill over a track; an unknown [fraction] (staging, finishing)
/// sweeps a short segment instead, so a wait of seconds never looks stalled.
class _ProgressRule extends StatelessWidget {
  const _ProgressRule({required this.fraction});

  final double? fraction;

  @override
  Widget build(BuildContext context) {
    final colors = CarbonTheme.of(context).colors;
    final f = fraction;
    return ColoredBox(
      color: colors.borderSubtle01,
      child: f == null
          ? _IndeterminateSweep(color: colors.interactive)
          : Align(
              alignment: AlignmentDirectional.centerStart,
              child: FractionallySizedBox(
                widthFactor: f.clamp(0.0, 1.0),
                child: ColoredBox(
                  color: colors.interactive,
                  child: const SizedBox.expand(),
                ),
              ),
            ),
    );
  }
}

class _IndeterminateSweep extends StatefulWidget {
  const _IndeterminateSweep({required this.color});

  final Color color;

  @override
  State<_IndeterminateSweep> createState() => _IndeterminateSweepState();
}

class _IndeterminateSweepState extends State<_IndeterminateSweep>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: _kSweepPeriod,
  )..repeat();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _controller,
      builder: (context, child) => Align(
        alignment: AlignmentDirectional(_controller.value * 2 - 1, 0),
        child: child,
      ),
      child: FractionallySizedBox(
        key: _kIndeterminateKey,
        widthFactor: _kSweepWidthFactor,
        child: ColoredBox(color: widget.color, child: const SizedBox.expand()),
      ),
    );
  }
}

/// Marks the sweeping segment so tests can tell it from a determinate fill.
const Key _kIndeterminateKey = ValueKey('attachment-indeterminate-progress');

/// Segment length as a fraction of the rule.
const double _kSweepWidthFactor = 0.3;

const Duration _kSweepPeriod = Duration(milliseconds: 1400);

/// Square side of an item thumbnail, in logical pixels.
const double _kThumbnailExtent = 32;

/// Height of the upload progress bar along an item's bottom edge.
const double _kProgressExtent = 2;

/// Item height at compact density; touch uses the theme's finger target.
const double _kCompactItemHeight = 40;

/// Item width on desktop, where items wrap in a row.
const double _kDesktopItemWidth = 240;
