import 'dart:async';

import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:collection/collection.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../constants/breakpoints.dart';
import '../demo/demo_identity.dart' show kDemoMachineName;
import '../lead/custom_instructions.dart';
import '../lead/lead_strings.dart';
import '../lead/open_lead.dart';
import '../models/agent_descriptor.dart';
import '../models/lead_advert.dart';
import '../models/lead_state.dart';
import '../models/memory.dart' show MemoryTarget;
import '../navigation/nav_controller.dart';
import '../navigation/nav_location.dart';
import '../providers/account_machines.dart';
import '../providers/agent_catalog.dart' show agentCatalogProvider;
import '../providers/control_plane.dart' show RefreshRef;
import '../providers/custom_instructions.dart';
import '../providers/demo_mode.dart';
import '../providers/lead.dart';
import '../providers/lead_hand_over.dart' show leadAttachedSessionProvider;
import '../providers/lead_sidebar.dart' show leadMemberName;
import '../providers/lead_summary.dart';
import '../providers/link_status.dart';
import '../providers/project_index.dart';
import '../providers/projects.dart' show projectsProvider;
import '../providers/ui_attention_providers.dart';
import '../util/detached.dart';
import '../utils/platform_utils.dart';
import '../widgets/carbon_machine_selector.dart';
import '../widgets/lead/custom_instructions_editor.dart';
import '../widgets/lead/lead_row_press.dart';
import '../widgets/lead/lead_start_button.dart';
import '../widgets/new_session/launch_pad_header.dart' show launchPadHeadingStyle;

/// The bridge's ceiling on workers at once.
const int kLeadMaxConcurrency = 5;

/// The widest the Start button grows on a wide row.
const double _kActionWidth = CarbonSpacing.spacing13 * 2;

void openLeadsScreen(ProviderContainer container) {
  container.read(workbenchSurfaceProvider.notifier).set(WorkbenchSurface.leads);
  container
      .read(navControllerProvider.notifier)
      .commit(const NavLocation(surface: WorkbenchSurface.leads));
}

/// Leads that need the user, for the sidebar item's badge.
final leadsNeedingYouCountProvider = Provider<int>((ref) {
  var n = 0;
  for (final s in ref.watch(leadSummaryProvider).values) {
    if (s.needsYou > 0) n++;
  }
  return n;
});

/// One project on the selected machine, with its Lead as last advertised.
@immutable
class LeadsScreenRow {
  const LeadsScreenRow({
    required this.entryId,
    required this.name,
    this.folder,
    this.summary,
  });

  final String entryId;
  final String name;

  /// Shown for a local project only: a remote catalog names no folder.
  final String? folder;

  /// Null while the project is cold: its machine advertises a Lead only for a
  /// project it has loaded, so a cold one may or may not have a Lead.
  final LeadAdvertSummary? summary;

  bool get leadOpen => summary?.open == true;
}

/// The selected machine's projects: one that must start an orchestrator for a
/// session waiting to be handed over, then Leads that need the user, then open
/// Leads, then by name.
final leadsScreenRowsProvider = Provider.family<List<LeadsScreenRow>, String>((
  ref,
  machineKey,
) {
  final summaries = ref.watch(leadSummaryProvider);
  final folders = machineKey == kLocalMachineKey
      ? {for (final p in ref.watch(projectsProvider)) p.projectId: p.folder}
      : const <String, String>{};
  final rows = <LeadsScreenRow>[
    for (final g in ref.watch(projectGroupsProvider))
      for (final m in g.members)
        if (m.machineId == machineKey)
          LeadsScreenRow(
            entryId: m.entryId,
            name: leadMemberName(g.name, m),
            folder: folders[m.projectId],
            summary: summaries[m.entryId],
          ),
  ];
  final waiting = {
    for (final r in rows)
      if (!r.leadOpen &&
          ref.watch(leadAttachedSessionProvider(r.entryId)) != null)
        r.entryId,
  };
  int rank(LeadsScreenRow r) => waiting.contains(r.entryId)
      ? -1
      : (r.summary?.needsYou ?? 0) > 0
      ? 0
      : r.leadOpen
      ? 1
      : 2;
  rows.sort((a, b) {
    final byRank = rank(a).compareTo(rank(b));
    if (byRank != 0) return byRank;
    return a.name.toLowerCase().compareTo(b.name.toLowerCase());
  });
  return List.unmodifiable(rows);
});

/// The Lead column's state word for an advertised Lead.
String leadsStateWord(LeadAdvertSummary s) {
  if (!s.open) return kLeadsNoLead;
  if (s.needsYou > 0) return kLeadStateNeedsYou;
  return switch (s.status) {
    LeadRunStatus.paused => kLeadStatePaused,
    LeadRunStatus.stopped => kLeadStateStopped,
    _ when s.finished => kLeadStateReady,
    // Tasks that ended in an answer are not in the counts.
    _ when s.tasks == 0 && s.unfinished == 0 && s.drafts == 0 =>
      kLeadRowNoOpenTasks,
    _ => kLeadStateWorking,
  };
}

/// The Leads workbench surface, beside the drawer like Memory and the
/// Scheduler: one row per project on the selected machine, to open its Lead
/// or start one. Starting asks for nothing more: the new Lead waits in its
/// chat for the first message.
class LeadsScreen extends ConsumerWidget {
  const LeadsScreen({super.key, this.onOpenDrawer});

  /// Set only where the drawer is an overlay.
  final VoidCallback? onOpenDrawer;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = CarbonTheme.of(context);
    final demo = ref.watch(demoModeProvider);
    final machines = demo
        ? const {kLocalMachineKey: kDemoMachineName}
        : ref.watch(accountMachinesProvider);
    final target = ref.watch(machineTargetProvider);
    final machineKey = target ?? kLocalMachineKey;
    final name =
        machines[machineKey] ??
        (target == null ? kLocalMachineName : 'Remote machine');
    final connected = demo || ref.watch(machineConnectedProvider(target));
    final connecting =
        !connected && ref.watch(machineConnectingProvider(target));
    final supported = leadSupportedOn(
      ref.watch(machineLeadSupportProvider),
      machineKey,
    );
    final rows = ref.watch(leadsScreenRowsProvider(machineKey));

    final drawerButton = isMobilePlatform && onOpenDrawer != null
        ? CarbonButton.iconOnly(
            icon: const CarbonIcon(CarbonIcons.menu),
            semanticLabel: 'Open drawer',
            onPressed: onOpenDrawer,
          )
        : null;

    return LayoutBuilder(
      builder: (context, c) {
        final wide = c.maxWidth >= kMediumBreakpoint;
        final selector = machines.isEmpty
            ? null
            : CarbonMachineSelector(
                machines: machines,
                currentId: machineKey,
                name: name,
                connected: connected,
                wide: wide,
                onPicked: (id) {
                  if (ref.read(demoModeProvider)) return;
                  ref.read(machinePickProvider.notifier).set(id);
                },
              );

        final String? emptyText;
        if (machines.isEmpty && !demo) {
          emptyText = kLeadsNoMachine;
        } else if (!connected) {
          emptyText = kLeadsMachineOffline;
        } else if (!supported) {
          emptyText = kLeadsMachineUnsupported;
        } else if (rows.isEmpty) {
          emptyText = kLeadsNoProjects;
        } else {
          emptyText = null;
        }

        final horizontal = wide
            ? CarbonSpacing.spacing07
            : CarbonSpacing.spacing05;
        return ListView(
          padding: EdgeInsets.symmetric(
            horizontal: horizontal,
            vertical: CarbonSpacing.spacing06,
          ),
          children: [
            Row(
              children: [
                if (drawerButton != null) ...[
                  drawerButton,
                  const SizedBox(width: CarbonSpacing.spacing03),
                ],
                Expanded(
                  child: Text(
                    kLeadsHeading,
                    style: launchPadHeadingStyle(t).copyWith(
                      color: t.colors.textPrimary,
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                ?selector,
              ],
            ),
            const SizedBox(height: CarbonSpacing.spacing03),
            Text(
              kLeadsSub,
              style: t.typography.body.copyWith(color: t.colors.textSecondary),
            ),
            const SizedBox(height: CarbonSpacing.spacing06),
            if (!demo && machines.isNotEmpty && connected && supported)
              CustomInstructionsRow(
                key: ValueKey('custom-instructions:$machineKey'),
                target: MemoryTarget.machine(machineId: target),
              ),
            if (connecting && machines.isNotEmpty)
              CarbonInlineLoading(
                status: CarbonInlineLoadingStatus.active,
                description: connectingLabel(LinkPhase.connectingMachine, name),
              )
            else if (emptyText != null)
              Text(
                emptyText,
                style: t.typography.body.copyWith(
                  color: t.colors.textSecondary,
                ),
              )
            else ...[
              if (wide) _HeaderRow(t: t),
              for (final r in rows)
                LeadsProjectRow(
                  key: ValueKey('leads:${r.entryId}'),
                  row: r,
                  machineKey: machineKey,
                  wide: wide,
                ),
            ],
          ],
        );
      },
    );
  }
}

/// What the user wrote for every project on [target]'s machine, at a glance.
/// Nothing until the machine has answered, or when its bridge has no such text.
class CustomInstructionsRow extends ConsumerWidget {
  const CustomInstructionsRow({super.key, required this.target});

  final MemoryTarget target;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = CarbonTheme.of(context);
    final read = ref.watch(customInstructionsProvider(target));
    final label = Text(
      kCustomInstructions,
      style: t.typography.heading.copyWith(color: t.colors.textPrimary),
    );

    final Widget body;
    if (read.hasError) {
      body = Padding(
        padding: const EdgeInsets.symmetric(vertical: CarbonSpacing.spacing04),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            label,
            const SizedBox(height: CarbonSpacing.spacing02),
            CarbonInlineLoading(
              status: read.isLoading
                  ? CarbonInlineLoadingStatus.active
                  : CarbonInlineLoadingStatus.error,
              description: read.isLoading
                  ? kCustomInstructionsReading
                  : kCustomInstructionsRowFailed,
              retryLabel: kLeadTryAgain,
              onRetry: () => detached(
                'LeadsScreen',
                'read custom instructions again failed',
                () => retryCustomInstructions(RefreshRef.of(ref), target),
              ),
            ),
          ],
        ),
      );
    } else if (read.value case CustomInstructionsLoaded(:final current)) {
      final preview = current.preview;
      final line = preview.isEmpty ? kCustomInstructionsRowEmpty : preview;
      body = CarbonInteraction(
        onPressed: () => detached(
          'LeadsScreen',
          'open custom instructions failed',
          () => openCustomInstructions(context, target: target),
        ),
        label: '$kCustomInstructions, $line',
        excludeChildSemantics: true,
        builder: (context, state, child) =>
            LeadRowSurface(state: state, child: child!),
        child: Padding(
          padding: const EdgeInsets.symmetric(
            vertical: CarbonSpacing.spacing04,
          ),
          child: Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    label,
                    Text(
                      line,
                      style: t.typography.body.copyWith(
                        color: t.colors.textSecondary,
                      ),
                      maxLines: preview.isEmpty ? null : 1,
                      overflow: preview.isEmpty ? null : TextOverflow.ellipsis,
                    ),
                  ],
                ),
              ),
              const SizedBox(width: CarbonSpacing.spacing05),
              CarbonIcon(
                CarbonIcons.chevronRight,
                color: t.colors.iconSecondary,
              ),
            ],
          ),
        ),
      );
    } else {
      return const SizedBox.shrink();
    }
    final rule = BorderSide(color: t.borderSubtle(1));
    return Padding(
      padding: const EdgeInsets.only(bottom: CarbonSpacing.spacing06),
      child: DecoratedBox(
        position: DecorationPosition.foreground,
        decoration: BoxDecoration(border: Border(top: rule, bottom: rule)),
        child: body,
      ),
    );
  }
}

class _HeaderRow extends StatelessWidget {
  const _HeaderRow({required this.t});

  final CarbonThemeData t;

  @override
  Widget build(BuildContext context) {
    final style = t.typography.label.copyWith(color: t.colors.textSecondary);
    return Container(
      padding: const EdgeInsets.symmetric(vertical: CarbonSpacing.spacing03),
      decoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: t.borderSubtle(1))),
      ),
      child: Row(
        children: [
          Expanded(flex: 3, child: Text(kLeadsColProject, style: style)),
          Expanded(flex: 2, child: Text(kLeadsColLead, style: style)),
          Expanded(flex: 2, child: Text(kLeadsColTasks, style: style)),
          const SizedBox(width: _kActionWidth),
        ],
      ),
    );
  }
}

/// One project: its Lead at a glance. The name opens an existing Lead; a
/// project without one offers Start with the remembered tool.
class LeadsProjectRow extends ConsumerStatefulWidget {
  const LeadsProjectRow({
    super.key,
    required this.row,
    required this.machineKey,
    required this.wide,
  });

  final LeadsScreenRow row;
  final String machineKey;
  final bool wide;

  @override
  ConsumerState<LeadsProjectRow> createState() => _LeadsProjectRowState();
}

class _LeadsProjectRowState extends ConsumerState<LeadsProjectRow> {
  String _toolLabel(List<AgentDescriptor> descs, String? id) {
    if (id == null) return '';
    return descs.firstWhereOrNull((d) => d.tool == id)?.label ??
        ref.read(agentCatalogProvider)[id]?.label ??
        id;
  }

  Future<void> _open() async {
    await openLeadChat(context, ref.container, entryId: widget.row.entryId);
  }

  @override
  Widget build(BuildContext context) {
    final t = CarbonTheme.of(context);
    final row = widget.row;
    final summary = row.summary;
    final descs =
        ref.watch(machineAgentDescriptorsProvider)[widget.machineKey] ??
        const <AgentDescriptor>[];

    final leadCell = summary == null
        ? ''
        : leadsLeadCell(
            leadsStateWord(summary),
            summary.open ? _toolLabel(descs, summary.tool) : null,
          );
    final tasksCell = summary == null || !summary.open
        ? '–'
        : leadsTasksCell(summary.tasks, summary.needsYou);
    final needsYou = (summary?.needsYou ?? 0) > 0;

    final attached = row.leadOpen
        ? null
        : ref.watch(leadAttachedSessionProvider(row.entryId));

    final action = row.leadOpen
        ? null
        : LeadStartButton(entryId: row.entryId, agents: descs);

    final secondary = t.typography.body.copyWith(color: t.colors.textSecondary);
    final nameBlock = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (row.leadOpen)
          CarbonLink(label: row.name, onPressed: () => unawaited(_open()))
        else
          Text(
            row.name,
            style: t.typography.body.copyWith(color: t.colors.textPrimary),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
        if (row.folder != null)
          Text(
            row.folder!,
            style: t.typography.helper.copyWith(color: t.colors.textSecondary),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
      ],
    );
    final leadText = Text(
      leadCell,
      style: needsYou
          ? t.typography.body.copyWith(color: t.colors.textPrimary)
          : secondary,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
    );

    final Widget body;
    if (widget.wide) {
      body = Row(
        children: [
          Expanded(flex: 3, child: nameBlock),
          Expanded(flex: 2, child: leadText),
          Expanded(
            flex: 2,
            child: Text(
              tasksCell,
              style: secondary,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
          SizedBox(
            width: _kActionWidth,
            child: Align(
              alignment: AlignmentDirectional.centerEnd,
              child: action,
            ),
          ),
        ],
      );
    } else {
      body = Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                nameBlock,
                if (leadCell.isNotEmpty) leadText,
              ],
            ),
          ),
          if (action != null) ...[
            const SizedBox(width: CarbonSpacing.spacing03),
            action,
          ],
        ],
      );
    }
    return Container(
      padding: const EdgeInsets.symmetric(vertical: CarbonSpacing.spacing04),
      decoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: t.borderSubtle(1))),
      ),
      child: attached == null
          ? body
          : Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                body,
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        leadHandOverStartFirst(attached.name),
                        style: t.typography.body.copyWith(
                          color: t.colors.textPrimary,
                        ),
                      ),
                    ),
                    CarbonButton.iconOnly(
                      icon: const CarbonIcon(CarbonIcons.close),
                      semanticLabel: kLeadHandOverRemoveAria,
                      size: CarbonButtonSize.small,
                      onPressed: () => ref
                          .read(
                            leadAttachedSessionProvider(row.entryId).notifier,
                          )
                          .clear(),
                    ),
                  ],
                ),
              ],
            ),
    );
  }
}
