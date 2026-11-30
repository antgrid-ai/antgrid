import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/widgets.dart';

import '../selection/block_source.dart';
import '../selection/transcript_selection_scope.dart';
import '../transcript_carbon_kit.dart';
import '../transcript_rows.dart';

class ReasoningBlock extends StatelessWidget {
  final ReasoningRowData data;
  final int rowIndex;
  final bool expanded;
  final VoidCallback onToggle;
  const ReasoningBlock({
    super.key,
    required this.data,
    required this.rowIndex,
    required this.expanded,
    required this.onToggle,
  });

  @override
  Widget build(BuildContext context) {
    final text = data.item.text ?? '';

    if (data.isStreaming) {
      final preview = _lastTwoLines(text);
      return Padding(
        padding: const EdgeInsets.symmetric(
          horizontal: CarbonSpacing.spacing03,
          vertical: CarbonSpacing.spacing02,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                const CarbonSpinner(size: TranscriptDisclosureRow.iconSlot),
                const SizedBox(width: CarbonSpacing.spacing03),
                Text('Thinking…', style: transcriptHelperStyle(context)),
              ],
            ),
            if (preview.isNotEmpty)
              Padding(
                // Spinner + gap: the preview starts under the label, as the
                // settled body does under its title.
                padding: const EdgeInsets.only(
                  left:
                      TranscriptDisclosureRow.iconSlot + CarbonSpacing.spacing03,
                ),
                child: Text(preview, style: transcriptHelperStyle(context)),
              ),
          ],
        ),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        TranscriptDisclosureRow(
          chevron: TranscriptChevronPlacement.leading,
          expanded: expanded,
          onTap: onToggle,
          title: Text(
            'Thought',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: transcriptHelperStyle(context),
          ),
        ),
        if (expanded)
          Padding(
            // Row padding + chevron + gap: the body starts under the title.
            padding: const EdgeInsets.only(
              left:
                  CarbonSpacing.spacing03 * 2 + TranscriptDisclosureRow.iconSlot,
              right: CarbonSpacing.spacing03,
              bottom: CarbonSpacing.spacing03,
            ),
            child: SelectableBlock(
              order: rowIndex * 1000,
              sourceBuilder: () => plainTextSource(text),
              child: Text(text, style: transcriptHelperStyle(context)),
            ),
          ),
      ],
    );
  }
}

// A streaming thought is rebuilt on every emission and only its tail is shown,
// so scan back from the end instead of splitting the whole text. Returns what
// split('\n') would keep of the last two lines.
String _lastTwoLines(String text) {
  final last = text.lastIndexOf('\n');
  if (last <= 0) return text;
  final prev = text.lastIndexOf('\n', last - 1);
  return prev < 0 ? text : text.substring(prev + 1);
}
