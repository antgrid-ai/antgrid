import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/widgets.dart';

import '../transcript_carbon_kit.dart';
import '../transcript_rows.dart';

/// A delegated subagent's row: agent/title label plus its status icon.
class SubtaskRow extends StatelessWidget {
  final SubtaskRowData data;
  const SubtaskRow({super.key, required this.data});

  @override
  Widget build(BuildContext context) {
    final item = data.item;
    return TranscriptDisclosureRow(
      leading: const CarbonIcon(CarbonIcons.fork),
      title: Text(
        item.agent ?? item.title ?? 'subagent',
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: transcriptDataStyle(context),
      ),
      trailing: [TranscriptStatusIcon(item.status ?? '')],
    );
  }
}
