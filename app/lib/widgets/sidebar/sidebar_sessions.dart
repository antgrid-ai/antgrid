import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../demo/demo_identity.dart' show kDemoEntryLabel;
import '../../launcher/host_controller.dart' show HostPhase;
import '../../models/recent_session_row.dart';
import '../../providers/account_agents.dart';
import '../../providers/account_machines.dart';
import '../../providers/control_plane.dart' show hostControllerProvider;
import '../../providers/demo_mode.dart';
import '../../providers/host_status.dart' show hostStatusProvider;
import '../../providers/machine_scope.dart';
import '../../providers/machine_tags.dart';
import '../../providers/new_session_picker.dart'
    show newSessionHasValidTargetProvider;
import '../../providers/project_index.dart';
import '../../providers/project_work_status.dart' show recentStatusKey;
import '../../providers/session_timeline.dart';
import '../../providers/value_controller.dart';
import '../../services/app_settings_service.dart' show SidebarGroupBy;
import '../../util/detached.dart';
import '../../utils/platform_utils.dart';
import '../open_folder_button.dart';
import '../session_row.dart';
import 'project_group_row.dart';

/// Whether the date list's "Older" fold is open. In memory only, so it starts
/// folded: the long tail is there to be reached, not to be scrolled past.
final sidebarOlderExpandedProvider =
    NotifierProvider<ValueController<bool>, bool>(
      () => ValueController(false),
    );

/// The sidebar's session list, arranged by date or by project.
///
/// Returns a plain [Column] of rows and does not scroll: the host provides the
/// scroll view, so a surface with its own scrolling (a pull-to-refresh, a
/// phone home) can place this beside other content.
class SidebarSessionList extends ConsumerStatefulWidget {
  const SidebarSessionList({super.key, required this.mode, this.onProjectTap});

  final SidebarGroupBy mode;

  /// Project mode: called after a project row has toggled.
  final ValueChanged<ProjectView>? onProjectTap;

  @override
  ConsumerState<SidebarSessionList> createState() => _SidebarSessionListState();
}

/// The order the date list last painted, as bucket and row keys.
typedef _Layout = List<(SessionDateGroup, List<String>)>;

class _SidebarSessionListState extends ConsumerState<SidebarSessionList> {
  bool _pointerOver = false;
  bool _focusInside = false;

  /// What the list showed when the user last had no hand on it. While they do,
  /// rows keep these places: a bump from the activity debounce must not move
  /// the row about to be clicked.
  _Layout? _settled;

  bool get _engaged => _pointerOver || _focusInside;

  void _setPointerOver(bool v) {
    if (_pointerOver == v || !mounted) return;
    setState(() => _pointerOver = v);
  }

  void _setFocusInside(bool v) {
    if (_focusInside == v || !mounted) return;
    setState(() => _focusInside = v);
  }

  static String _keyOf(RecentSessionRow r) =>
      recentStatusKey(r.origin.registrationId, r.session.id);

  /// [buckets] arranged as [settled] left them: rows that vanished are dropped,
  /// rows that are new go first in Today.
  List<SessionDateBucket> _held(
    List<SessionDateBucket> buckets,
    _Layout settled,
  ) {
    final byKey = {
      for (final b in buckets)
        for (final r in b.rows) _keyOf(r): r,
    };
    final known = {
      for (final (_, keys) in settled) ...keys,
    };
    final fresh = [
      for (final e in byKey.entries)
        if (!known.contains(e.key)) e.value,
    ];
    final out = <SessionDateBucket>[];
    var freshPlaced = fresh.isEmpty;
    for (final (group, keys) in settled) {
      final rows = [
        if (group == SessionDateGroup.today && !freshPlaced) ...fresh,
        for (final k in keys)
          ?byKey[k],
      ];
      if (group == SessionDateGroup.today) freshPlaced = true;
      if (rows.isNotEmpty) out.add(SessionDateBucket(group: group, rows: rows));
    }
    if (!freshPlaced) {
      out.insert(
        0,
        SessionDateBucket(group: SessionDateGroup.today, rows: fresh),
      );
    }
    return out;
  }

  @override
  Widget build(BuildContext context) {
    final body = widget.mode == SidebarGroupBy.date
        ? _dateList(context)
        : _projectList(context);
    return Focus(
      canRequestFocus: false,
      skipTraversal: true,
      onFocusChange: _setFocusInside,
      child: MouseRegion(
        onEnter: (_) => _setPointerOver(true),
        onExit: (_) => _setPointerOver(false),
        child: body,
      ),
    );
  }

  Widget _dateList(BuildContext context) {
    final buckets = ref.watch(sessionDateBucketsProvider);
    if (buckets.isEmpty) {
      _settled = null;
      return const SidebarEmptyState(mode: SidebarGroupBy.date);
    }
    final settled = _settled;
    final List<SessionDateBucket> shown;
    if (_engaged && settled != null) {
      shown = _held(buckets, settled);
    } else {
      shown = buckets;
      _settled = [
        for (final b in buckets) (b.group, [for (final r in b.rows) _keyOf(r)]),
      ];
    }

    final groupByEntry = ref.watch(projectGroupByEntryProvider);
    final multiByGroup = {
      for (final v in ref.watch(inScopeProjectViewsProvider))
        v.group.key: v.machines.length > 1,
    };
    final tags = ref.watch(machineShortTagsProvider);
    final olderOpen = ref.watch(sidebarOlderExpandedProvider);

    Widget row(RecentSessionRow r) {
      final entryId = r.origin.registrationId;
      final group = groupByEntry[entryId];
      final multi = multiByGroup[group?.key] ?? false;
      return SessionRow(
        key: ValueKey(_keyOf(r)),
        entryId: entryId,
        session: r.session,
        projectName: group?.name ?? r.origin.projectName,
        machineTag: multi
            ? tags[machineIdOf(r.origin)] ??
                  shortMachineTag(r.origin.deviceName)
            : null,
        machineName: r.origin.deviceName,
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        for (final b in shown) ...[
          if (b.group == SessionDateGroup.older)
            _OlderToggle(
              count: b.rows.length,
              expanded: olderOpen,
              onToggle: () => ref
                  .read(sidebarOlderExpandedProvider.notifier)
                  .set(!olderOpen),
            )
          else
            _DateGroupLabel(label: b.group.label),
          if (b.group != SessionDateGroup.older || olderOpen)
            for (final r in b.rows) row(r),
        ],
      ],
    );
  }

  Widget _projectList(BuildContext context) {
    final views = ref.watch(inScopeProjectViewsProvider);
    if (views.isEmpty) return const SidebarEmptyState(mode: SidebarGroupBy.project);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        for (final v in views)
          ProjectGroupRow(
            key: ValueKey(v.group.key),
            view: v,
            onTap: widget.onProjectTap,
          ),
      ],
    );
  }
}

/// "Today", "Yesterday" and the like above a run of rows.
class _DateGroupLabel extends StatelessWidget {
  const _DateGroupLabel({required this.label});

  final String label;

  @override
  Widget build(BuildContext context) {
    final t = CarbonTheme.of(context);
    final scope = CarbonSideNavScope.of(context);
    return Padding(
      padding: EdgeInsetsDirectional.only(
        start: scope.inset,
        end: scope.endInset,
        top: CarbonSpacing.spacing03,
        bottom: CarbonSpacing.spacing02,
      ),
      child: Semantics(
        header: true,
        child: Text(
          label,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: t.typography.label.copyWith(color: t.colors.textSecondary),
        ),
      ),
    );
  }
}

/// The fold above the long tail: its label, how many sessions it holds, and a
/// chevron that says which way it opens.
class _OlderToggle extends StatelessWidget {
  const _OlderToggle({
    required this.count,
    required this.expanded,
    required this.onToggle,
  });

  final int count;
  final bool expanded;
  final VoidCallback onToggle;

  @override
  Widget build(BuildContext context) {
    final t = CarbonTheme.of(context);
    final scope = CarbonSideNavScope.of(context);
    final c = t.colors;
    return CarbonInteraction(
      onPressed: onToggle,
      label: 'Older, $count sessions',
      expanded: expanded,
      excludeChildSemantics: true,
      builder: (context, state, _) => CarbonFocusRing(
        visible: state.focusVisible,
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: state.pressed
                ? c.backgroundActive
                : state.hovered
                ? c.backgroundHover
                : null,
          ),
          child: ConstrainedBox(
            constraints: BoxConstraints(
              minHeight: t.isTouch ? t.minTarget : CarbonSizes.sm,
            ),
            child: Padding(
              padding: EdgeInsetsDirectional.only(
                start: scope.inset,
                end: scope.endInset,
              ),
              child: Row(
                children: [
                  CarbonIcon(
                    expanded
                        ? CarbonIcons.chevronDown
                        : CarbonIcons.chevronRight,
                    color: state.hovered ? c.iconPrimary : c.iconSecondary,
                  ),
                  const SizedBox(width: CarbonSpacing.spacing02),
                  Text(
                    'Older',
                    style: t.typography.label.copyWith(
                      color: state.hovered ? c.textPrimary : c.textSecondary,
                    ),
                  ),
                  const SizedBox(width: CarbonSpacing.spacing03),
                  Text(
                    '$count',
                    style: t.typography.label.copyWith(color: c.textPlaceholder),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// What the session list says when it has nothing to list, which depends on why.
///
/// The host-phase states live here because the New Session screen mounts no
/// banner for them: an empty list on a computer whose bridge is down says
/// nothing about whether sessions exist.
class SidebarEmptyState extends ConsumerWidget {
  const SidebarEmptyState({super.key, required this.mode});

  final SidebarGroupBy mode;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = CarbonTheme.of(context);
    final scope = CarbonSideNavScope.of(context);
    final demo = ref.watch(demoModeProvider);
    final hasProjects = ref.watch(projectViewsProvider).isNotEmpty;
    final inScope = ref.watch(inScopeProjectViewsProvider).isNotEmpty;
    final inventory = ref.watch(machineInventoryStatusProvider);
    // This computer's sessions reach the list only through its own bridge.
    // Mobile runs none, and the sample has no machine behind it.
    final hostPhase = demo || isMobilePlatform
        ? null
        : ref.watch(hostStatusProvider).value?.phase;

    Widget text(String s, {bool heading = false}) => Text(
      s,
      style: heading
          ? t.typography.control.copyWith(color: t.colors.textPrimary)
          : t.typography.helper.copyWith(color: t.colors.textSecondary),
    );

    final List<Widget> children;
    if (mode == SidebarGroupBy.date &&
        (hostPhase == HostPhase.starting || hostPhase == HostPhase.restarting)) {
      children = [
        const CarbonInlineLoading(
          status: CarbonInlineLoadingStatus.active,
          description: 'Loading sessions…',
        ),
      ];
    } else if (mode == SidebarGroupBy.date && hostPhase == HostPhase.failed) {
      children = [
        text("Couldn't load this computer's sessions", heading: true),
        const SizedBox(height: CarbonSpacing.spacing03),
        CarbonLink(
          label: 'Restart bridge',
          button: true,
          onPressed: () => detached(
            'SidebarEmptyState',
            'restart bridge',
            () => ref.read(hostControllerProvider).retryNow(),
          ),
        ),
      ];
    } else if (!hasProjects &&
        isMobilePlatform &&
        inventory == MachineInventoryStatus.loading) {
      children = [
        const CarbonInlineLoading(
          status: CarbonInlineLoadingStatus.active,
          description: kMachinesLoadingCopy,
        ),
      ];
    } else if (!hasProjects &&
        isMobilePlatform &&
        inventory == MachineInventoryStatus.failed) {
      children = [
        text(kMachinesFailedCopy, heading: true),
        const SizedBox(height: CarbonSpacing.spacing03),
        CarbonLink(
          label: 'Retry',
          button: true,
          onPressed: () => ref.invalidate(accountAgentsProvider),
        ),
      ];
    } else if (!hasProjects) {
      children = [
        text('No projects yet', heading: true),
        const SizedBox(height: CarbonSpacing.spacing03),
        text(
          // Mobile has no local folders: its projects come from machines on the
          // account, so point there.
          isMobilePlatform
              ? 'Connect a machine to see its projects here.'
              : 'Open a folder to get started.',
        ),
        if (!isMobilePlatform) ...[
          const SizedBox(height: CarbonSpacing.spacing05),
          const OpenFolderButton(),
        ],
      ];
    } else if (!inScope) {
      children = [
        text('No projects on the machines in scope.'),
        const SizedBox(height: CarbonSpacing.spacing03),
        CarbonButton(
          label: 'Show all machines',
          kind: CarbonButtonKind.ghost,
          onPressed: () => ref.read(machineScopeProvider.notifier).selectAll(),
        ),
      ];
    } else {
      // Only reachable in date mode: a project with no sessions is still a row
      // in project mode.
      final offerDemo = !demo && !ref.watch(newSessionHasValidTargetProvider);
      final container = ref.container;
      children = [
        text('No sessions yet.'),
        if (offerDemo) ...[
          const SizedBox(height: CarbonSpacing.spacing03),
          CarbonLink(
            label: kDemoEntryLabel,
            button: true,
            onPressed: () => enterDemoMode(container),
          ),
        ],
      ];
    }

    return Padding(
      padding: EdgeInsetsDirectional.only(
        start: scope.inset,
        end: scope.endInset,
        top: CarbonSpacing.spacing05,
        bottom: CarbonSpacing.spacing05,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: children,
      ),
    );
  }
}
