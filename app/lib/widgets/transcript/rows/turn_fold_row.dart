import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/widgets.dart';

import '../format.dart';
import '../transcript_carbon_kit.dart';
import '../transcript_rows.dart';

class TurnFoldRow extends StatelessWidget {
  final TurnFoldRowData data;
  final bool expanded;
  final VoidCallback onToggle;
  const TurnFoldRow({
    super.key,
    required this.data,
    required this.expanded,
    required this.onToggle,
  });

  @override
  Widget build(BuildContext context) {
    final theme = CarbonTheme.of(context);
    final touch = theme.isTouch;
    final buf = StringBuffer(
      data.duration == null
          ? 'Worked'
          : 'Worked for ${formatDuration(data.duration!)}',
    );
    if (data.cancelled) buf.write(' · cancelled');
    return TranscriptDisclosureRow(
      chevron: TranscriptChevronPlacement.leading,
      expanded: expanded,
      onTap: onToggle,
      title: Text(
        buf.toString(),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: theme.typography.label.copyWith(
          color: touch ? theme.colors.textHelper : theme.colors.textSecondary,
        ),
      ),
      trailing: [
        if (data.hasError) const TranscriptStatusIcon('error'),
        if (!touch)
          Text(
            '${data.hiddenCount} hidden',
            style: transcriptHelperStyle(context),
          ),
      ],
    );
  }
}
