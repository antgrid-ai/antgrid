import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/widgets.dart';

import '../transcript_carbon_kit.dart';
import '../transcript_rows.dart';

/// Chronological stub standing in for a pending permission/question, which
/// renders fully in the pinned panel rather than inline in the transcript.
class PromptMarkerRow extends StatelessWidget {
  final PromptMarkerRowData data;
  final VoidCallback? onTap;
  const PromptMarkerRow({super.key, required this.data, this.onTap});

  @override
  Widget build(BuildContext context) {
    return TranscriptDisclosureRow(
      onTap: onTap,
      // The filled caution indicator carries a dark inner mark; the outline
      // glyph in support yellow falls below 3:1 on the light themes.
      leading: const SizedBox.square(
        dimension: TranscriptDisclosureRow.iconSlot,
        child: FittedBox(
          child: CarbonIconIndicator(
            kind: CarbonIconIndicatorKind.cautionMinor,
            label: 'Needs input',
            compact: true,
          ),
        ),
      ),
      title: Text(
        data.isPermission
            ? 'Waiting for your approval'
            : data.questionCount > 1
            ? 'Waiting for your answers'
            : 'Waiting for your answer',
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: transcriptHelperStyle(context),
      ),
    );
  }
}
