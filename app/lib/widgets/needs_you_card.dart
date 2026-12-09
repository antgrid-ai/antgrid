import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/agent_work_status.dart';
import '../providers/project_index.dart';
import '../providers/project_work_status.dart';
import '../providers/recent_sessions.dart';
import '../providers/session_attention.dart';
import '../util/detached.dart';
import '../util/relative_time.dart';
import 'carbon_status_dot.dart';

/// Narrowest a card may get before the grid drops to one column.
const double _kMinCardWidth = CarbonSpacing.spacing13 * 2;

/// Lines the detail reserves, so cards side by side stay one height whether
/// their text runs one line or two.
const int _kDetailLines = 2;

/// How many cards fit per row in [width]: 1 or 2.
int needsYouCardColumns(double width) => width >= _kMinCardWidth * 2 ? 2 : 1;

/// The state label a card leads with.
String needsYouStateLabel(AgentWorkStatus status) =>
    status == AgentWorkStatus.error ? 'FAILED' : 'WAITING FOR YOU';

/// The launch pad's one-line summary of how many sessions need the user.
String needsYouStateLine(int n) => switch (n) {
  0 => 'Nothing is waiting on you.',
  1 => '1 session needs you.',
  _ => '$n sessions need you.',
};

/// One session that is waiting on the user or has failed.
///
/// The full card (desktop) adds the age and a detail line; [compact] (phone)
/// keeps the state, title, origin and a full-width action, since a phone row
/// has no room for either.
class NeedsYouCard extends ConsumerWidget {
  const NeedsYouCard({super.key, required this.item, this.compact = false});

  final NeedsYouItem item;
  final bool compact;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = CarbonTheme.of(context);
    final c = t.colors;
    final type = t.typography;
    final session = item.row.session;
    final isError = item.status == AgentWorkStatus.error;
    final stateLabel = needsYouStateLabel(item.status);
    final attention = ref.watch(
      sessionAttentionProvider.select(
        (m) => m[recentStatusKey(item.row.origin.registrationId, session.id)],
      ),
    );
    final age = relativeTime(
      DateTime.fromMillisecondsSinceEpoch(attention?.since ?? session.recency),
    );
    final detail =
        attention?.message ??
        (isError ? 'Stopped with an error.' : 'Waiting for your answer.');
    final actionLabel = isError ? 'Open' : 'Open and respond';
    void open() => detached(
      'NeedsYouCard',
      'open failed',
      () => openRecentSession(context, ref.container, item.row),
    );

    final helper = type.helper.copyWith(color: c.textSecondary);
    final origin = Text.rich(
      TextSpan(
        style: helper,
        children: [
          TextSpan(text: item.projectName),
          const TextSpan(text: ' · '),
          TextSpan(
            text: item.machineName,
            style: type.code.copyWith(
              fontSize: type.helper.fontSize,
              color: c.textSecondary,
            ),
          ),
        ],
      ),
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
    );

    final bodyStyle = type.body.copyWith(color: c.textSecondary);
    // Measured, not multiplied out: the scaled line height is not exactly
    // fontSize * scale * height, and cards a hair apart in height misalign.
    final reserve = TextPainter(
      text: TextSpan(
        text: List.filled(_kDetailLines, 'X').join('\n'),
        style: bodyStyle,
      ),
      textDirection: Directionality.of(context),
      textScaler: MediaQuery.textScalerOf(context),
      maxLines: _kDetailLines,
    )..layout();
    final detailHeight = reserve.height;
    reserve.dispose();

    return Semantics(
      container: true,
      label:
          '${isError ? 'Failed' : 'Waiting for you'}: ${session.name}, '
          '${item.projectName} on ${item.machineName}',
      child: CarbonLayerSurface(
        padding: const EdgeInsets.all(CarbonSpacing.spacing05),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            ExcludeSemantics(
              child: Row(
                children: [
                  CarbonWorkStatusDot(status: item.status, pulse: !isError),
                  const SizedBox(width: CarbonSpacing.spacing03),
                  Flexible(
                    child: Text(
                      stateLabel,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: type.label.copyWith(
                        color: isError ? c.supportError : c.supportWarning,
                      ),
                    ),
                  ),
                  const Spacer(),
                  if (!compact) Text(age, style: helper, maxLines: 1),
                ],
              ),
            ),
            const SizedBox(height: CarbonSpacing.spacing03),
            ExcludeSemantics(
              child: Text(
                session.name,
                style: (t.density == CarbonDensity.touch
                        ? type.heading
                        : type.headingLarge)
                    .copyWith(color: c.textPrimary),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
            if (!compact) ...[
              const SizedBox(height: CarbonSpacing.spacing02),
              ExcludeSemantics(
                child: ConstrainedBox(
                  constraints: BoxConstraints(minHeight: detailHeight),
                  child: Text(
                    detail,
                    style: bodyStyle,
                    maxLines: _kDetailLines,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ),
            ],
            const SizedBox(height: CarbonSpacing.spacing04),
            if (compact) ...[
              ExcludeSemantics(child: origin),
              const SizedBox(height: CarbonSpacing.spacing04),
              CarbonButton(
                label: actionLabel,
                kind: CarbonButtonKind.tertiary,
                expand: true,
                onPressed: open,
              ),
            ] else
              Row(
                children: [
                  Expanded(child: ExcludeSemantics(child: origin)),
                  const SizedBox(width: CarbonSpacing.spacing04),
                  CarbonLink(
                    button: true,
                    label: actionLabel,
                    icon: const CarbonIcon(CarbonIcons.arrowRight),
                    onPressed: open,
                  ),
                ],
              ),
          ],
        ),
      ),
    );
  }
}
