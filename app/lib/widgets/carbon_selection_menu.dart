import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

/// The menu a read-only text selection shows in place of the platform
/// selection toolbar, built from a `SelectionArea` or `SelectableText`
/// `contextMenuBuilder`.
///
/// This widget stands in the toolbar slot and draws nothing; the Carbon menu
/// itself opens in [host]'s overlay, because the toolbar sits under a
/// CompositedTransformFollower that an anchored popup cannot measure against,
/// and because the toolbar builds in the root overlay, above any Carbon scope,
/// where a theme lookup would find only Carbon White. The menu still lives
/// exactly as long as the toolbar: it closes when the toolbar hides (a
/// selection handle drag hides it and shows it again after), so dragging a
/// handle to widen the selection works as it does with the platform toolbar.
/// It never takes focus, because SelectableRegion clears its selection,
/// handles included, the moment focus leaves it.
class CarbonSelectionMenu extends StatefulWidget {
  const CarbonSelectionMenu({
    super.key,
    required this.host,
    required this.anchors,
    required this.items,
    required this.onDismissed,
  });

  /// The menu for a [SelectableRegion], as `SelectionArea.contextMenuBuilder`
  /// hands it.
  CarbonSelectionMenu.region({
    Key? key,
    required BuildContext host,
    required SelectableRegionState state,
    List<ContextMenuButtonItem> extraItems = const [],
  }) : this(
         key: key,
         host: host,
         anchors: state.contextMenuAnchors,
         items: [...state.contextMenuButtonItems, ...extraItems],
         onDismissed: () => state.hideToolbar(false),
       );

  /// The menu for a read-only [EditableText], as
  /// `SelectableText.contextMenuBuilder` hands it.
  CarbonSelectionMenu.editable({
    Key? key,
    required BuildContext host,
    required EditableTextState state,
  }) : this(
         key: key,
         host: host,
         anchors: state.contextMenuAnchors,
         items: state.contextMenuButtonItems,
         onDismissed: () => state.hideToolbar(false),
       );

  /// A context under the surface's Carbon scope that outlives the toolbar.
  final BuildContext host;

  /// The selection's toolbar anchors, in global coordinates.
  final TextSelectionToolbarAnchors anchors;

  /// Flutter's own items keep their callbacks, which hide the toolbar
  /// themselves; a custom item brings its own label.
  final List<ContextMenuButtonItem> items;

  /// The menu closed itself (outside tap, Escape, back). Hide the toolbar but
  /// keep the handles: a press on a handle is outside the menu.
  final VoidCallback onDismissed;

  @override
  State<CarbonSelectionMenu> createState() => _CarbonSelectionMenuState();
}

String _labelFor(ContextMenuButtonItem item) => switch (item.type) {
  ContextMenuButtonType.copy => 'Copy',
  ContextMenuButtonType.cut => 'Cut',
  ContextMenuButtonType.paste => 'Paste',
  ContextMenuButtonType.selectAll => 'Select all',
  ContextMenuButtonType.delete => 'Delete',
  ContextMenuButtonType.lookUp => 'Look up',
  ContextMenuButtonType.searchWeb => 'Search web',
  ContextMenuButtonType.share => 'Share',
  ContextMenuButtonType.liveTextInput => 'Scan text',
  ContextMenuButtonType.custom => item.label ?? '',
};

bool get _pointerPlatform => switch (defaultTargetPlatform) {
  TargetPlatform.windows ||
  TargetPlatform.linux ||
  TargetPlatform.macOS => true,
  _ => false,
};

class _CarbonSelectionMenuState extends State<CarbonSelectionMenu> {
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
    if (!mounted || !host.mounted || widget.items.isEmpty) return;
    final handle = showCarbonMenuAt(
      host,
      _position(CarbonTheme.of(host)),
      [
        for (final item in widget.items)
          CarbonMenuItem(
            label: _labelFor(item),
            onPressed: item.onPressed == null
                ? null
                : () {
                    _activated = true;
                    item.onPressed!();
                  },
          ),
      ],
      autofocus: false,
    );
    _handle = handle;
    handle.closed.then((_) {
      if (mounted && !_activated) widget.onDismissed();
    });
  }

  // On a pointer platform the toolbar is only ever shown by a secondary click,
  // so the menu opens where the click landed. On touch it goes above the
  // selection, where the platform toolbar goes, so it covers neither the
  // selected text nor the handles that hang below it; below the selection end,
  // past the handles, when there is no room above.
  Offset _position(CarbonThemeData theme) {
    final top = widget.anchors.primaryAnchor;
    if (_pointerPlatform) return top;
    final menuHeight =
        widget.items.length * theme.minTarget + CarbonSpacing.spacing03;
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
