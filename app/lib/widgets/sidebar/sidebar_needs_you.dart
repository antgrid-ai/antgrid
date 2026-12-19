import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../lead/lead_strings.dart';
import '../../lead/open_lead.dart';
import '../../models/agent_work_status.dart';
import '../../providers/lead_sidebar.dart';
import '../../providers/project_index.dart';
import '../../providers/project_work_status.dart' show recentStatusKey;
import '../../providers/recent_sessions.dart' show openRecentSession;
import '../../util/detached.dart';
import '../carbon_status_dot.dart';
import '../drawer/drawer_metrics.dart';
import 'sidebar_section_header.dart';

/// Matches the status dot SessionRow draws on a touch surface, so one session
/// reads the same here and in the list below.
const double _touchDotSize = 10;

/// Sessions waiting on the user, or stopped on an error, across every machine
/// in scope. Renders nothing when there are none: an empty list is not news.
class SidebarNeedsYou extends ConsumerWidget {
  const SidebarNeedsYou({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final items = ref.watch(needsYouProvider);
    final leadItems = ref.watch(leadNeedsYouProvider);
    if (items.isEmpty && leadItems.isEmpty) return const SizedBox.shrink();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        SidebarSectionHeader(
          label: 'Needs you',
          count: items.length + leadItems.length,
          tone: SidebarSectionTone.warning,
        ),
        for (final item in items)
          _NeedsYouRow(
            key: ValueKey(
              recentStatusKey(
                item.row.origin.registrationId,
                item.row.session.id,
              ),
            ),
            item: item,
          ),
        for (final item in leadItems)
          _LeadNeedsYouRow(
            key: ValueKey(
              'lead:${item.entryId}:${item.taskId ?? ''}:${item.since}',
            ),
            item: item,
          ),
        // The Sessions header below takes no space above its band.
        const SizedBox(height: CarbonSpacing.spacing03),
      ],
    );
  }
}

class _NeedsYouRow extends ConsumerWidget {
  const _NeedsYouRow({super.key, required this.item});

  final NeedsYouItem item;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = CarbonTheme.of(context);
    final asking = item.status == AgentWorkStatus.attention;
    final name = item.row.session.name;
    return CarbonSideNavLink(
      label:
          '${asking ? 'Needs you' : 'Failed'}: $name, ${item.machineName}, '
          '${item.projectName}',
      leading: CarbonWorkStatusDot(
        status: item.status,
        // Only a question pulses: a failure is already settled, and a pulse on
        // both would dilute the one that is still open.
        pulse: asking,
        size: t.isTouch ? _touchDotSize : null,
        hollowFill: t.colors.background.withValues(alpha: 0),
      ),
      content: Text(name, maxLines: 1, overflow: TextOverflow.ellipsis),
      trailing: [
        ExcludeSemantics(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: kDrawerPanelWidth / 3),
            child: Text(
              item.projectName,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: t.typography.helper.copyWith(color: t.colors.textSecondary),
            ),
          ),
        ),
      ],
      // The container, not `ref`: opening a session switches projects, which
      // rebuilds this row away mid-activation.
      onPressed: () {
        final container = ref.container;
        detached(
          'SidebarNeedsYou',
          'open session failed',
          () => openRecentSession(context, container, item.row),
        );
      },
    );
  }
}

/// A question a project's Lead or one of its tasks is waiting on.
class _LeadNeedsYouRow extends ConsumerWidget {
  const _LeadNeedsYouRow({super.key, required this.item});

  final LeadNeedsYouRow item;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = CarbonTheme.of(context);
    final text = item.taskId == null
        ? leadNeedsYouLeadRow(item.projectName, item.question)
        : leadNeedsYouTaskRow(item.title, item.question);
    return CarbonSideNavLink(
      label: 'Needs you: $text, ${item.projectName}',
      leading: CarbonWorkStatusDot(
        status: AgentWorkStatus.attention,
        pulse: true,
        size: t.isTouch ? _touchDotSize : null,
        hollowFill: t.colors.background.withValues(alpha: 0),
      ),
      content: Text(text, maxLines: 1, overflow: TextOverflow.ellipsis),
      trailing: [
        ExcludeSemantics(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: kDrawerPanelWidth / 3),
            child: Text(
              item.projectName,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: t.typography.helper.copyWith(color: t.colors.textSecondary),
            ),
          ),
        ),
      ],
      onPressed: () {
        final container = ref.container;
        detached(
          'SidebarNeedsYou',
          'open lead failed',
          () => openLeadChat(
            context,
            container,
            entryId: item.entryId,
            taskId: item.taskId,
          ),
        );
      },
    );
  }
}
