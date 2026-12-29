import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/widgets.dart';

import '../../../models/agent_event.dart';
import '../format.dart';

/// Quiet token metadata placed at the trailing edge of a message's meta row.
///
/// Shows only the segments that fit, never a clipped one: a faded "8.(" reads
/// as a different number. Segments go in a fixed order of usefulness, so the
/// total (in + out, derivable) goes first, then cached, then out; the full line
/// stays in the tooltip and the semantics label.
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
    // (display order, drop rank): a higher rank is dropped sooner.
    final parts = <(String, int)>[
      if (usage.inputTokens != null) ('${formatTokens(usage.inputTokens!)} in', 0),
      if (usage.outputTokens != null)
        ('${formatTokens(usage.outputTokens!)} out', 1),
      if (usage.totalTokens != null)
        ('${formatTokens(usage.totalTokens!)} tok', 3),
      if ((usage.cacheReadTokens ?? 0) > 0)
        ('${formatTokens(usage.cacheReadTokens!)} cached', 2),
    ];
    if (parts.isEmpty) return const SizedBox.shrink();

    // Numbers are data, so the mono face, at the helper role's size to sit
    // beside the timestamp.
    final style = theme.typography.code.copyWith(
      fontSize: theme.typography.helper.fontSize,
      height: theme.typography.helper.height,
      color: theme.colors.textHelper,
    );
    final full = parts.map((p) => p.$1).join(' · ');

    return LayoutBuilder(
      builder: (context, constraints) {
        final shown = _fitting(context, parts, style, constraints.maxWidth);
        final text = Text(
          shown,
          maxLines: 1,
          softWrap: false,
          overflow: TextOverflow.fade,
          textAlign: TextAlign.end,
          semanticsLabel: full,
          style: style,
        );
        if (shown == full) return text;
        return Align(
          alignment: AlignmentDirectional.centerEnd,
          // Given a loose width, take only what the figures need: a line
          // grouped at the end must not open a gap here.
          widthFactor: 1,
          // The text's semanticsLabel already carries the full line.
          child: CarbonTooltip(
            message: full,
            excludeFromSemantics: true,
            child: text,
          ),
        );
      },
    );
  }

  /// The longest line, keeping display order, that fits [maxWidth], dropping
  /// segments by rank. A lone segment that still overflows is returned as is
  /// and fades.
  static String _fitting(
    BuildContext context,
    List<(String, int)> parts,
    TextStyle style,
    double maxWidth,
  ) {
    var kept = parts;
    final painter = TextPainter(
      textDirection: Directionality.of(context),
      textScaler: MediaQuery.textScalerOf(context),
      maxLines: 1,
    );
    final resolved = DefaultTextStyle.of(context).style.merge(style);
    try {
      while (true) {
        final line = kept.map((p) => p.$1).join(' · ');
        if (kept.length == 1 || !maxWidth.isFinite) return line;
        painter
          ..text = TextSpan(text: line, style: resolved)
          ..layout();
        if (painter.width <= maxWidth) return line;
        final drop = kept.reduce((a, b) => b.$2 > a.$2 ? b : a);
        kept = [...kept]..remove(drop);
      }
    } finally {
      painter.dispose();
    }
  }
}
