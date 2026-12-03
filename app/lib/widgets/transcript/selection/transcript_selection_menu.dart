import 'package:flutter/widgets.dart';

import '../../carbon_selection_menu.dart';
import 'transcript_clipboard.dart';

/// The copy menu a transcript selection shows in place of the platform
/// selection toolbar, built by `SelectionArea.contextMenuBuilder`: the shared
/// [CarbonSelectionMenu] with the transcript's three copy formats.
class TranscriptSelectionMenu extends StatelessWidget {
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
  Widget build(BuildContext context) => CarbonSelectionMenu(
    host: host,
    anchors: anchors,
    onDismissed: onDismissed,
    items: [
      ContextMenuButtonItem(
        label: 'Copy',
        onPressed: () => onCopy(CopyKind.rich),
      ),
      ContextMenuButtonItem(
        label: 'Copy as Plain Text',
        onPressed: () => onCopy(CopyKind.plain),
      ),
      ContextMenuButtonItem(
        label: 'Copy as Markdown',
        onPressed: () => onCopy(CopyKind.markdown),
      ),
    ],
  );
}
