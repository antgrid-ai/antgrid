import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/widgets.dart';

import '../transcript_carbon_kit.dart';
import '../transcript_rows.dart';

/// Divider marking a context-compaction event.
class CompactionDivider extends StatelessWidget {
  final CompactionRowData data;
  const CompactionDivider({super.key, required this.data});

  @override
  Widget build(BuildContext context) {
    final rule = Expanded(
      child: SizedBox(
        height: 1,
        child: ColoredBox(color: CarbonTheme.of(context).colors.borderSubtle01),
      ),
    );
    return Row(
      children: [
        rule,
        Padding(
          padding: const EdgeInsets.symmetric(
            horizontal: CarbonSpacing.spacing03,
          ),
          child: Text('Context compacted', style: transcriptHelperStyle(context)),
        ),
        rule,
      ],
    );
  }
}
