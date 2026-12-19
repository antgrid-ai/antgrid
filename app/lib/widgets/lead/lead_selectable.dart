import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/material.dart' show SelectionArea;
import 'package:flutter/widgets.dart';

import '../carbon_selection_menu.dart';

/// Selectable text whose context menu is Carbon's rather than the platform
/// toolbar. Commands in the lead's cards sit outside the transcript list's own
/// selection area, so they need their own.
class LeadSelectable extends StatelessWidget {
  const LeadSelectable({super.key, required this.child, this.inModal = false});

  final Widget child;

  /// A modal route carries only the theme across, so its selection colours are
  /// installed here, with the icon theme re-applied because the scope's
  /// Cupertino theme would otherwise reset it.
  final bool inModal;

  @override
  Widget build(BuildContext context) {
    Widget area = Builder(
      builder: (host) => SelectionArea(
        contextMenuBuilder: (_, state) =>
            CarbonSelectionMenu.region(host: host, state: state),
        child: child,
      ),
    );
    if (inModal) {
      final icons = IconTheme.of(context);
      area = CarbonSelectionScope(
        child: IconTheme(data: icons, child: area),
      );
    }
    return area;
  }
}
