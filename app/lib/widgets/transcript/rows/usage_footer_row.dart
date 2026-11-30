import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/widgets.dart';

import '../../../models/agent_event.dart';
import '../format.dart';

/// Quiet token metadata placed at the trailing edge of a message's meta row.
class UsageFooterRow extends StatelessWidget {
  const UsageFooterRow({super.key, required this.usage});

  final AgentTokenUsage usage;

  static bool hasContent(AgentTokenUsage usage) =>
      usage.inputTokens != null ||
      usage.outputTokens != null ||
      usage.totalTokens != null ||
      (usage.cacheReadTokens ?? 0) > 0;

  @override
  Widget build(BuildContext context) {
    final theme = CarbonTheme.of(context);
    final parts = <String>[
      if (usage.inputTokens != null) '${formatTokens(usage.inputTokens!)} in',
      if (usage.outputTokens != null)
        '${formatTokens(usage.outputTokens!)} out',
      if (usage.totalTokens != null) '${formatTokens(usage.totalTokens!)} tok',
      if ((usage.cacheReadTokens ?? 0) > 0)
        '${formatTokens(usage.cacheReadTokens!)} cached',
    ];
    if (parts.isEmpty) return const SizedBox.shrink();

    return Text(
      parts.join(' · '),
      maxLines: 1,
      softWrap: false,
      overflow: TextOverflow.fade,
      textAlign: TextAlign.end,
      // Numbers are data, so the mono face, at the helper role's size to sit
      // beside the timestamp.
      style: theme.typography.code.copyWith(
        fontSize: theme.typography.helper.fontSize,
        height: theme.typography.helper.height,
        color: theme.colors.textHelper,
      ),
    );
  }
}
