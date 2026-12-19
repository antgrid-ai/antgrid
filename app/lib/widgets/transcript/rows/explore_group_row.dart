import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/widgets.dart';

import '../explore_items.dart';
import '../tool_display.dart';
import '../transcript_carbon_kit.dart';
import '../transcript_rows.dart';

/// Header of a collapsed run of read/list/search calls. The children are
/// emitted as sibling rows by the derive step, so this widget draws only the
/// header.
class ExploreGroupRow extends StatelessWidget {
  final ExploreGroupRowData data;
  final VoidCallback onToggle;
  const ExploreGroupRow({super.key, required this.data, required this.onToggle});

  @override
  Widget build(BuildContext context) {
    final title = exploreGroupTitle(data.items, live: data.live);
    return TranscriptDisclosureRow(
      chevron: TranscriptChevronPlacement.leading,
      leading: const CarbonIcon(CarbonIcons.search),
      expanded: data.expanded,
      onTap: onToggle,
      semanticLabel: title,
      title: Text(
        title,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: transcriptToolTitleStyle(context),
      ),
      trailing: [TranscriptStatusIcon(data.live ? 'running' : 'completed')],
    );
  }
}
