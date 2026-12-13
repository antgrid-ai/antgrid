import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:collection/collection.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../lead/lead_strings.dart';
import '../../lead/open_lead.dart';
import '../../demo/demo_identity.dart'
    show isDemoEntryId, kDemoBaseName, kDemoDisplayName;
import '../../models/agent_work_status.dart';
import '../../models/drawer_entry.dart';
import '../../models/project_catalog.dart' show kLocalMachineKey;
import '../../project/project_session_registry.dart'
    show projectSessionRegistryProvider, projectStatusProvider;
import '../../providers/agent_transport.dart' show selectedRegistrationIdProvider;
import '../../providers/lead.dart'
    show leadSupportedOn, machineLeadSupportProvider;
import '../../providers/lead_sidebar.dart';
import '../../providers/lead_summary.dart';
import '../../providers/machine_tags.dart';
import '../../providers/new_session_picker.dart' show enterNewSession;
import '../../providers/open_checkout.dart';
import '../../providers/project_composer.dart';
import '../../providers/project_index.dart';
import '../../providers/project_work_status.dart' show recentStatusKey;
import '../../providers/projects.dart';
import '../../services/app_settings_service.dart' show SidebarGroupBy, sidebarGroupByProvider;
import '../../util/detached.dart';
import '../../util/external_open_target.dart';
import '../carbon_status_dot.dart';
import '../drawer/drawer_metrics.dart';
import '../drawer_entry_row.dart'
    show DrawerConfigErrorMark, DrawerRemoveButton, DrawerSampleTag;
import '../session_row.dart';
import 'sidebar_leads.dart';
import '../yielding_pair.dart';

/// Which merged project rows are open in the sidebar, keyed by
/// [ProjectGroup.key]. Holds explicit choices only; a row the user never
/// touched is open while it holds the focused project or has a session running
/// or waiting, so the session on screen and anything asking for attention is
/// never folded away.
final projectGroupExpansionProvider =
    NotifierProvider<ProjectGroupExpansion, Map<String, bool>>(
      ProjectGroupExpansion.new,
    );

class ProjectGroupExpansion extends Notifier<Map<String, bool>> {
  @override
  Map<String, bool> build() => const {};

  void toggle(String key, {required bool byDefault}) {
    state = {...state, key: !(state[key] ?? byDefault)};
  }
}

/// A status dot is 8px on a pointer and 10px on touch, where the row grows.
const double _touchDotSize = 10;

/// One project merged across machines and, while open, its sessions.
class ProjectGroupRow extends ConsumerStatefulWidget {
  const ProjectGroupRow({super.key, required this.view, this.onTap});

  final ProjectView view;

  /// Called after the row has toggled.
  final ValueChanged<ProjectView>? onTap;

  @override
  ConsumerState<ProjectGroupRow> createState() => _ProjectGroupRowState();
}

class _ProjectGroupRowState extends ConsumerState<ProjectGroupRow> {
  // Held while the remove menu or its confirm dialog is up: the pointer leaves
  // the row for the overlay, and the actions would hide under their own menu.
  bool _latched = false;

  void _setLatched(bool v) {
    if (!mounted || _latched == v) return;
    setState(() => _latched = v);
  }

  Widget _projectMenu(
    BuildContext context,
    ProjectView view,
    ProjectMember? localMember,
    String? leadEntryId,
  ) {
    final container = ref.container;
    return CarbonOverflowMenu(
      size: CarbonButtonSize.extraSmall,
      // Distinct from the remove button's own "Actions for <name>" label so
      // each menu can be told apart by assistive technology and by tests.
      semanticLabel: 'Project actions for ${view.group.name}',
      onOpenChanged: _setLatched,
      entries: [
        CarbonMenuItem(
          label: kLeadProjectMenuNewSession,
          onPressed: () {
            pointComposerAtProject(container, view);
            container.read(newSessionLeadTabProvider.notifier).set(false);
            enterNewSession(container);
          },
        ),
        if (leadEntryId != null)
          CarbonMenuItem(
            label: kLeadProjectMenuOpenLead,
            onPressed: () => detached(
              'ProjectGroupRow',
              'open lead failed',
              () => openLeadOrFirstRun(
                context,
                container,
                view,
                entryId: leadEntryId,
              ),
            ),
          ),
        if (localMember != null)
          CarbonMenuItem(
            label: kLeadProjectMenuReveal,
            onPressed: () => detached(
              'ProjectGroupRow',
              'reveal project failed',
              () => openCheckoutIn(
                context,
                container,
                projectId: localMember.projectId,
                checkoutId: 'main',
                target: ExternalOpenTarget.fileManager,
              ),
            ),
          ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final view = widget.view;
    final key = view.group.key;
    final t = CarbonTheme.of(context);
    final c = t.colors;
    final holdsFocus = ref.watch(
      selectedRegistrationIdProvider.select(
        (id) => id != null && view.members.any((m) => m.entryId == id),
      ),
    );
    final openByDefault =
        holdsFocus || view.liveCount > 0 || view.needsYouCount > 0;
    final expanded =
        ref.watch(projectGroupExpansionProvider.select((s) => s[key])) ??
        openByDefault;
    final warm = ref.watch(
      projectSessionRegistryProvider.select(
        (open) => view.members.any((m) => open.contains(m.entryId)),
      ),
    );
    final localMember = view.members.firstWhereOrNull(
      (m) => m.machineId == kLocalMachineKey,
    );
    final localCopy = localMember == null
        ? null
        : ref.watch(
            projectsProvider.select(
              (ps) =>
                  ps.firstWhereOrNull((p) => p.projectId == localMember.projectId),
            ),
          );
    // Removal is of the LOCAL copy only: the remote ones belong to their
    // machines. Offered by the local copy's own sessions alone, so a remote twin
    // in use does not make an empty local copy unremovable.
    final localEntry = localCopy == null ? null : LocalProjectEntry(localCopy);
    final offersRemove =
        localEntry != null && DrawerRemoveButton.offersFor(ref, localEntry);
    final configStatus = localMember == null
        ? null
        : ref.watch(projectStatusProvider(localMember.entryId)).value;
    final multiMachine = view.machines.length > 1;
    final support = ref.watch(machineLeadSupportProvider);
    final capable = [
      for (final m in view.members)
        if (leadSupportedOn(support, m.machineId)) m,
    ];
    // One machine per row: the one whose Lead is already open, else this
    // computer's copy, else the first that can run one.
    final leadEntryId = capable.isEmpty
        ? null
        : ref.watch(
            leadSummaryProvider.select(
              (s) =>
                  (capable.firstWhereOrNull((m) => s[m.entryId]?.open == true) ??
                          capable.firstWhereOrNull(
                            (m) => m.machineId == kLocalMachineKey,
                          ) ??
                          capable.first)
                      .entryId,
            ),
          );
    final leadRows = ref.watch(sidebarGroupByProvider) == SidebarGroupBy.project
        ? [
            for (final r in ref.watch(leadRowsProvider))
              if (r.view.group.key == key) r,
          ]
        : const <LeadSidebarRow>[];
    final tags = expanded && multiMachine
        ? ref.watch(machineShortTagsProvider)
        : const <String, String>{};
    final sample =
        localMember != null &&
        isDemoEntryId(localMember.entryId) &&
        view.group.name == kDemoDisplayName;
    final name = sample ? kDemoBaseName : view.group.name;

    final marks = <Widget>[
      if (!expanded && view.needsYouCount > 0)
        CarbonWorkStatusDot(
          status: AgentWorkStatus.attention,
          pulse: true,
          size: t.isTouch ? _touchDotSize : null,
          semanticLabel: 'Needs you',
          hollowFill: c.background.withValues(alpha: 0),
        ),
      if (view.liveCount > 0)
        Text(
          '${view.liveCount} live',
          style: t.typography.helper.copyWith(color: c.textSecondary),
        ),
      if (view.allOffline)
        Text(
          'offline',
          style: t.typography.helper.copyWith(color: c.textPlaceholder),
        ),
    ];
    // The outermost mark takes the rail cell, so it lines up with the glyphs of
    // the rows around it.
    final trailing = <Widget>[
      for (var i = 0; i < marks.length; i++)
        ExcludeSemantics(
          child: i == marks.length - 1 && !t.isTouch
              ? ConstrainedBox(
                  constraints: BoxConstraints(minWidth: drawerRailCell(t)),
                  child: Center(child: marks[i]),
                )
              : marks[i],
        ),
    ];

    final spoken = [
      name,
      if (sample) 'sample',
      'on ${view.machines.length} machine${view.machines.length == 1 ? '' : 's'}',
      if (view.liveCount > 0) '${view.liveCount} running',
      if (view.needsYouCount > 0) '${view.needsYouCount} need you',
      if (view.allOffline) 'offline',
      if (configStatus?.configError ?? false)
        (configStatus!.configErrorMessage?.isNotEmpty ?? false)
            ? 'Config error: ${configStatus.configErrorMessage}'
            : 'Config error',
    ].join(', ');

    final header = CarbonSideNavMenu(
      title: spoken,
      content: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Flexible(
            child: sample
                // The tag is the part a narrow row lost, so the name gives way
                // first but keeps a few characters.
                ? YieldingPair(
                    leading: Text(name),
                    trailing: const Padding(
                      padding: EdgeInsetsDirectional.only(
                        start: CarbonSpacing.spacing02,
                      ),
                      child: ExcludeSemantics(child: DrawerSampleTag()),
                    ),
                    yielding: YieldingSide.leading,
                    keep: CarbonSpacing.spacing08,
                    keepFraction: 1 / 2,
                    dropHolderUnlessWhole: true,
                  )
                : Text(name),
          ),
          if (configStatus?.configError ?? false) ...[
            const SizedBox(width: CarbonSpacing.spacing02),
            // The tooltip is the pointer's cue that the glyph acts on its own
            // rather than toggling the row.
            CarbonTooltip(
              message: (configStatus!.configErrorMessage?.isNotEmpty ?? false)
                  ? configStatus.configErrorMessage!
                  : 'Config error',
              child: DrawerConfigErrorMark(
                key: ValueKey('drawer-error-dot-${localMember!.entryId}'),
                message: configStatus.configErrorMessage,
              ),
            ),
          ],
        ],
      ),
      // Dimmed while no copy holds an open session. `iconDisabled` would read as
      // a row that cannot be tapped, so a cold folder steps down to the
      // placeholder tone instead.
      leading: CarbonIcon(
        CarbonIcons.folder,
        color: warm ? c.iconSecondary : c.textPlaceholder,
      ),
      expanded: expanded,
      onExpandedChanged: (_) {
        ref
            .read(projectGroupExpansionProvider.notifier)
            .toggle(key, byDefault: openByDefault);
        widget.onTap?.call(view);
      },
      // The folder glyph swaps for the disclosure chevron under a pointer, in
      // the same slot so the title never shifts. No hover fill: the fill
      // previews selection, and this row's tap expands.
      chevron: CarbonSideNavChevron.swapsIcon,
      hoverFill: false,
      trailing: trailing,
      actions: [
        _projectMenu(context, view, localMember, leadEntryId),
        if (offersRemove)
          DrawerRemoveButton(entry: localEntry, onLatch: _setLatched),
      ],
      keepActionsRevealed: _latched,
      children: const <Widget>[],
    );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        header,
        if (expanded)
          CarbonSideNavScope.nested(
            context: context,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              children: [
                for (final r in leadRows)
                  SidebarLeadRow(
                    key: ValueKey('lead:${r.entryId}'),
                    row: r,
                    inProject: true,
                  ),
                for (final r in view.sessions)
                  SessionRow(
                    key: ValueKey(
                      recentStatusKey(r.origin.registrationId, r.session.id),
                    ),
                    entryId: r.origin.registrationId,
                    session: r.session,
                    machineTag: multiMachine
                        ? tags[machineIdOf(r.origin)] ??
                              shortMachineTag(r.origin.deviceName)
                        : null,
                    machineName: r.origin.deviceName,
                  ),
              ],
            ),
          ),
      ],
    );
  }
}
