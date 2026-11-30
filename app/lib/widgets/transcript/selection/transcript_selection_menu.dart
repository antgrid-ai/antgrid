import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/widgets.dart';

import 'transcript_clipboard.dart';

/// The copy menu a transcript selection shows in place of the platform
/// selection toolbar, built by `SelectionArea.contextMenuBuilder`.
///
/// This widget stands in the toolbar slot and draws nothing; the Carbon menu
/// itself opens in [host]'s overlay, because the toolbar sits under a
/// CompositedTransformFollower that an anchored popup cannot measure against.
/// The menu still lives exactly as long as the toolbar: it closes when the
/// toolbar hides (a selection handle drag hides it and shows it again after),
/// so dragging a handle to widen the selection works as it does with the
/// platform toolbar. It never takes focus, because SelectableRegion clears its
/// selection, handles included, the moment focus leaves it.
class TranscriptSelectionMenu extends StatefulWidget {
  const TranscriptSelectionMenu({
    super.key,
    required this.host,
    required this.anchors,
    required this.onCopy,
    required this.onDismissed,
  });

  /// A context under the transcript's Carbon scope that outlives the toolbar.
  final BuildContext host;

  /// The selection's toolbar anchors, in global coordinates.
  final TextSelectionToolbarAnchors anchors;
  final ValueChanged<CopyKind> onCopy;

  /// The menu closed itself (outside tap, Escape, back). Hide the toolbar but
  /// keep the handles: a press on a handle is outside the menu.
  final VoidCallback onDismissed;

  @override
  State<TranscriptSelectionMenu> createState() =>
      _TranscriptSelectionMenuState();
}

class _TranscriptSelectionMenuState extends State<TranscriptSelectionMenu> {
  CarbonMenuAtHandle? _handle;
  bool _activated = false;

  @override
  void initState() {
    super.initState();
    // The host's overlay is mid-build while the toolbar mounts.
    WidgetsBinding.instance.addPostFrameCallback((_) => _open());
  }

  void _open() {
    final host = widget.host;
    if (!mounted || !host.mounted) return;
    final handle = showCarbonMenuAt(
      host,
      _position(CarbonTheme.of(host)),
      [
        CarbonMenuItem(label: 'Copy', onPressed: () => _copy(CopyKind.rich)),
        CarbonMenuItem(
          label: 'Copy as Plain Text',
          onPressed: () => _copy(CopyKind.plain),
        ),
        CarbonMenuItem(
          label: 'Copy as Markdown',
          onPressed: () => _copy(CopyKind.markdown),
        ),
      ],
      autofocus: false,
    );
    _handle = handle;
    handle.closed.then((_) {
      if (mounted && !_activated) widget.onDismissed();
    });
  }

  void _copy(CopyKind kind) {
    _activated = true;
    widget.onCopy(kind);
  }

  // Above the selection, where the platform toolbar goes, so the menu covers
  // neither the selected text nor the handles that hang below it; below the
  // selection end, past the handles, when there is no room above.
  Offset _position(CarbonThemeData theme) {
    const items = 3;
    final menuHeight = items * theme.minTarget + CarbonSpacing.spacing03;
    final top = widget.anchors.primaryAnchor;
    final above = top.dy - menuHeight - CarbonSpacing.spacing03;
    if (above >= CarbonSpacing.spacing03) return Offset(top.dx, above);
    final bottom = widget.anchors.secondaryAnchor ?? top;
    return Offset(bottom.dx, bottom.dy + theme.minTarget);
  }

  @override
  void dispose() {
    _handle?.close();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => const SizedBox.shrink();
}
