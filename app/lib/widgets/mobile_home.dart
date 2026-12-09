import 'dart:math' as math;

import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../demo/demo_identity.dart' show kDemoEntryLabel;
import '../providers/demo_mode.dart';
import '../providers/new_session_picker.dart'
    show newSessionHasValidTargetProvider;
import '../providers/new_session_start.dart';
import '../providers/project_composer.dart';
import '../providers/project_index.dart';
import '../services/app_settings_service.dart';
import '../util/detached.dart';
import 'first_run_checklist.dart';
import 'needs_you_card.dart';
import 'recent_sessions/starting_session_row.dart';
import 'sidebar/sidebar_group_by_menu.dart';
import 'sidebar/sidebar_section_header.dart';
import 'sidebar/sidebar_sessions.dart';

/// The phone's home: what waits on the user across the machines in scope, then
/// every session in scope, by date or by project like the desktop sidebar.
///
/// One scrollable, so the ancestor pull-to-refresh always has a gesture target.
/// Must sit under an `AbCarbonScope`, whose touch density makes every row here
/// a full-size target.
class MobileHome extends ConsumerStatefulWidget {
  const MobileHome({super.key});

  @override
  ConsumerState<MobileHome> createState() => _MobileHomeState();
}

class _MobileHomeState extends ConsumerState<MobileHome> {
  final ScrollController _scroll = ScrollController();

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  /// The starting row is the first sliver, so for a scrolled-down user it
  /// grows and collapses above the viewport and shoves every visible row by its
  /// height. Riding the user's own Send back to the top makes that shift a
  /// motion they caused and lands them where the new session appears.
  void _revealStartingRow() {
    if (!_scroll.hasClients || _scroll.offset <= 0) return;
    final duration = CarbonMotion.resolve(context, CarbonMotion.moderate01);
    if (duration == Duration.zero) {
      _scroll.jumpTo(0);
      return;
    }
    detached('MobileHome', 'scroll to starting row', () async {
      await _scroll.animateTo(
        0,
        duration: duration,
        curve: CarbonMotion.standard,
      );
    });
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(newSessionStartInFlightProvider, (previous, next) {
      if (next && previous != true) _revealStartingRow();
    });
    final needs = ref.watch(needsYouProvider);
    final anyProjects = ref.watch(projectViewsProvider).isNotEmpty;
    final mode = ref.watch(sidebarGroupByProvider);
    return CarbonSideNavScope(
      child: CustomScrollView(
        controller: _scroll,
        // Stated: a scroll view handed a controller no longer defaults to
        // always-scrollable, which would leave a short list refusing the drag
        // and the pull-to-refresh above it inert.
        physics: const AlwaysScrollableScrollPhysics(),
        slivers: [
          const SliverToBoxAdapter(child: StartingSessionRow()),
          if (needs.isNotEmpty) ...[
            SliverToBoxAdapter(
              child: SidebarSectionHeader(
                label: 'Needs you',
                count: needs.length,
                tone: SidebarSectionTone.warning,
              ),
            ),
            SliverList.list(
              children: [
                for (final item in needs)
                  Padding(
                    key: ValueKey(
                      '${item.row.origin.registrationId}/${item.row.session.id}',
                    ),
                    padding: const EdgeInsets.fromLTRB(
                      CarbonSpacing.spacing05,
                      0,
                      CarbonSpacing.spacing05,
                      CarbonSpacing.spacing03,
                    ),
                    child: NeedsYouCard(item: item, compact: true),
                  ),
              ],
            ),
          ],
          if (anyProjects) ...[
            const SliverToBoxAdapter(
              child: SidebarSectionHeader(
                label: 'Sessions',
                trailing: SidebarGroupByMenu(),
              ),
            ),
            SliverToBoxAdapter(
              child: SidebarSessionList(
                mode: mode,
                onProjectTap: (view) =>
                    pointComposerAtProject(ref.container, view),
              ),
            ),
          ] else
            const _NoProjects(),
          const SliverToBoxAdapter(
            child: SizedBox(height: CarbonSpacing.spacing05),
          ),
        ],
      ),
    );
  }
}

/// A phone with no project on any machine: the first-run checklist until it is
/// done or dismissed, then a plain empty state.
///
/// A minimum height rather than a fill-remaining sliver, which sizes its child
/// from its intrinsic height and under-reports a capped-width box, so a tall
/// checklist overflowed instead of scrolling.
class _NoProjects extends ConsumerWidget {
  const _NoProjects();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = CarbonTheme.of(context);
    final showChecklist = mobileFirstRunChecklistVisible(ref);
    // The demo's own sessions list goes momentarily empty too, and offering the
    // way in from inside it is worse than offering nothing.
    final offerDemo =
        !ref.watch(demoModeProvider) &&
        !ref.watch(newSessionHasValidTargetProvider);
    final container = ref.container;
    return SliverLayoutBuilder(
      builder: (context, constraints) => SliverToBoxAdapter(
        child: ConstrainedBox(
          constraints: BoxConstraints(
            minHeight: math.max(
              0,
              constraints.viewportMainAxisExtent -
                  constraints.precedingScrollExtent,
            ),
          ),
          child: Center(
            child: showChecklist
                ? const MobileFirstRunChecklist()
                : Padding(
                    padding: const EdgeInsets.all(CarbonSpacing.spacing06),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          'No projects yet',
                          textAlign: TextAlign.center,
                          style: t.typography.heading.copyWith(
                            color: t.colors.textPrimary,
                          ),
                        ),
                        const SizedBox(height: CarbonSpacing.spacing03),
                        Text(
                          'Connect a machine to see its projects here.',
                          textAlign: TextAlign.center,
                          style: t.typography.body.copyWith(
                            color: t.colors.textSecondary,
                          ),
                        ),
                        if (offerDemo) ...[
                          const SizedBox(height: CarbonSpacing.spacing05),
                          CarbonButton(
                            label: kDemoEntryLabel,
                            kind: CarbonButtonKind.tertiary,
                            onPressed: () => enterDemoMode(container),
                          ),
                        ],
                      ],
                    ),
                  ),
          ),
        ),
      ),
    );
  }
}
