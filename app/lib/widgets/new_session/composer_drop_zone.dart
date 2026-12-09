import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/widgets.dart';
import 'package:super_drag_and_drop/super_drag_and_drop.dart';

import '../../providers/new_session_attachments.dart';
import '../../utils/platform_utils.dart';
import '../../util/detached.dart';
import '../dashed_rule.dart';
import '../pending_file.dart';
import '../terminal_drop_target.dart';

/// Accepts OS file drags onto the new-session composer, desktop only.
///
/// Files are read into memory here, because there is no session yet to upload
/// them to; the caller decides what to do with them.
class ComposerDropZone extends StatefulWidget {
  const ComposerDropZone({
    super.key,
    required this.child,
    required this.enabled,
    required this.hint,
    required this.onFiles,
    this.maxFiles,
  });

  final Widget child;
  final bool enabled;

  /// Second line of the overlay, saying where the files will go.
  final String hint;

  final ValueChanged<List<PendingFile>> onFiles;

  /// How many files one drop may read. One past the room left keeps the cap
  /// toast reachable; unset, it is one past the attachment cap.
  final int Function()? maxFiles;

  @override
  State<ComposerDropZone> createState() => _ComposerDropZoneState();
}

class _ComposerDropZoneState extends State<ComposerDropZone> {
  bool _hovering = false;

  void _setHovering(bool value) {
    if (!mounted || _hovering == value) return;
    setState(() => _hovering = value);
  }

  @override
  void didUpdateWidget(ComposerDropZone oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!widget.enabled && _hovering) _hovering = false;
  }

  @override
  Widget build(BuildContext context) {
    // Disabled keeps the same tree and refuses drops instead: swapping to the
    // bare child would remount the composer and drop its focus and caret.
    if (isMobilePlatform) return widget.child;
    return DropRegion(
      formats: Formats.standardFormats,
      hitTestBehavior: HitTestBehavior.translucent,
      onDropEnter: (_) => _setHovering(widget.enabled),
      onDropLeave: (_) => _setHovering(false),
      onDropEnded: (_) => _setHovering(false),
      onDropOver: (event) => widget.enabled && dropCanAttach(event)
          ? DropOperation.copy
          : DropOperation.none,
      onPerformDrop: (event) async {
        _setHovering(false);
        if (!widget.enabled) return;
        // The reads start synchronously inside this callback, while the
        // platform's drag data is still live. Not awaited: the callback blocks
        // the platform thread until it returns.
        final reads = readDroppedPendingFiles(
          event,
          maxFiles: widget.maxFiles?.call() ?? kMaxNewSessionAttachments + 1,
        );
        detached('ComposerDropZone', 'dropped file read failed', () async {
          final files = await reads;
          if (!mounted || files.isEmpty) return;
          widget.onFiles(files);
        });
      },
      child: Stack(
        children: [
          widget.child,
          if (_hovering)
            Positioned.fill(child: ComposerDropOverlay(hint: widget.hint)),
        ],
      ),
    );
  }
}

/// The drag-over state. [IgnorePointer] so it never enters a hit test the
/// native drag machinery is walking.
class ComposerDropOverlay extends StatelessWidget {
  const ComposerDropOverlay({super.key, required this.hint});

  final String hint;

  @override
  Widget build(BuildContext context) {
    final theme = CarbonTheme.of(context);
    final colors = theme.colors;
    return IgnorePointer(
      child: DashedOutline(
        color: colors.interactive,
        child: ColoredBox(
          color: theme.layer(1),
          child: Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                CarbonIcon(
                  CarbonIcons.attachment,
                  color: colors.iconSecondary,
                ),
                const SizedBox(height: CarbonSpacing.spacing03),
                Text(
                  'Drop to attach',
                  style: theme.typography.body.copyWith(
                    color: colors.textPrimary,
                  ),
                ),
                const SizedBox(height: CarbonSpacing.spacing02),
                Text(
                  hint,
                  textAlign: TextAlign.center,
                  style: theme.typography.helper.copyWith(
                    color: colors.textSecondary,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
