import 'package:flutter/widgets.dart';

import '../transcript_carbon_kit.dart';
import '../transcript_rows.dart';

/// Fallback row for a transcript item of an unrecognized kind.
class UnknownRow extends StatelessWidget {
  final UnknownRowData data;
  const UnknownRow({super.key, required this.data});

  @override
  Widget build(BuildContext context) {
    final item = data.item;
    return TranscriptDisclosureRow(
      title: Text(
        '${item.kind}: ${item.text ?? ''}',
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: transcriptHelperStyle(context),
      ),
    );
  }
}
