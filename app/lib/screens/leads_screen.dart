import 'dart:async';

import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:collection/collection.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../constants/breakpoints.dart';
import '../demo/demo_identity.dart' show kDemoMachineName;
import '../design/app_toast.dart';
import '../lead/lead_capability.dart';
import '../lead/lead_request_ui.dart';
import '../lead/lead_strings.dart';
import '../lead/open_lead.dart';
import '../models/agent_descriptor.dart';
import '../models/lead_advert.dart';
import '../models/lead_state.dart';
import '../navigation/nav_controller.dart';
import '../navigation/nav_location.dart';
import '../providers/account_machines.dart';
import '../providers/agent_catalog.dart' show agentCatalogProvider;
import '../providers/demo_mode.dart';
import '../providers/lead.dart';
import '../providers/lead_sidebar.dart' show leadMemberName;
import '../providers/lead_summary.dart';
import '../providers/project_index.dart';
import '../providers/projects.dart' show projectsProvider;
import '../providers/providers.dart' show warmServiceFor;
import '../providers/ui_attention_providers.dart';
import '../services/app_settings_service.dart';
import '../services/lead_service.dart' show LeadActionKind;
import '../utils/platform_utils.dart';
import '../widgets/carbon_machine_selector.dart';
import '../widgets/new_session/launch_pad_header.dart' show launchPadHeadingStyle;

/// Workers a new Lead may run at once until the user changes it in the chat.
const int kLeadDefaultConcurrency = 3;

/// The bridge's ceiling on workers at once.
const int kLeadMaxConcurrency = 5;

/// How long a project the app just warmed may take to send its first Lead
/// state before Start reads it as having no Lead.
const Duration _kFirstStateWait = Duration(seconds: 5);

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

/// The selected machine's projects: Leads that need the user first, then open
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
  int rank(LeadsScreenRow r) => (r.summary?.needsYou ?? 0) > 0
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
    _ => s.finished ? kLeadStateDone : kLeadStateWorking,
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
            if (emptyText != null)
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

/// One project: its Lead at a glance and the one action that fits, Open or
/// Start with the remembered tool.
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
  bool _busy = false;

  String _toolLabel(List<AgentDescriptor> descs, String? id) {
    if (id == null) return '';
    return descs.firstWhereOrNull((d) => d.tool == id)?.label ??
        ref.read(agentCatalogProvider)[id]?.label ??
        id;
  }

  Future<void> _open() async {
    await openLeadChat(context, ref.container, entryId: widget.row.entryId);
  }

  /// Opens the project's Lead with [tool] and lands in its chat. A cold
  /// project may already have a Lead the row could not show; that one opens
  /// instead of a second.
  Future<void> _start(String tool) async {
    if (_busy) return;
    final container = ref.container;
    final entryId = widget.row.entryId;
    setState(() => _busy = true);
    try {
      final service = await warmServiceFor(
        container,
        entryId,
        (s) => s.leadService,
      );
      if (!mounted) return;
      if (service == null) {
        showAppToast(context, kLeadCouldNotReach, kind: ToastKind.error);
        return;
      }
      LeadStateModel? state = service.currentState;
      if (state == null) {
        try {
          state = await service.stateStream.first.timeout(
            _kFirstStateWait,
            onTimeout: () => throw TimeoutException('no lead state'),
          );
        } catch (_) {
          state = null;
        }
        if (!mounted) return;
      }
      String? sessionId;
      if (state?.isOpen == true) {
        sessionId = state!.lead!.sessionId;
      } else {
        final opened = await leadRequestOrToast(
          context,
          service,
          LeadActionKind.open,
          {'tool': tool, 'concurrency': kLeadDefaultConcurrency},
        );
        if (opened == null) return;
        sessionId = opened.result?['sessionId'] as String?;
        unawaited(
          container
              .read(appSettingsServiceProvider.notifier)
              .setLastLeadTool(tool),
        );
      }
      await openLeadChat(
        mounted ? context : null,
        container,
        entryId: entryId,
        sessionId: sessionId,
      );
    } finally {
      if (mounted) setState(() => _busy = false);
    }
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

    final action = row.leadOpen
        ? CarbonButton(
            label: kLeadsOpen,
            kind: CarbonButtonKind.ghost,
            size: CarbonButtonSize.small,
            onPressed: _open,
          )
        : _startButton(descs);

    final secondary = t.typography.body.copyWith(color: t.colors.textSecondary);
    final nameBlock = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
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
            child: Align(alignment: AlignmentDirectional.centerEnd, child: action),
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
          const SizedBox(width: CarbonSpacing.spacing03),
          action,
        ],
      );
    }
    return Container(
      padding: const EdgeInsets.symmetric(vertical: CarbonSpacing.spacing04),
      decoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: t.borderSubtle(1))),
      ),
      child: body,
    );
  }

  Widget _startButton(List<AgentDescriptor> descs) {
    final capable = leadCapableTools(descs);
    final incapable = leadIncapableTools(descs);
    final last = ref.watch(
      appSettingsServiceProvider.select((s) => s.lastLeadTool),
    );
    final chosen =
        capable.firstWhereOrNull((d) => d.tool == last) ?? capable.firstOrNull;
    // Ghost, not a combo button: the action repeats on every row, and Carbon
    // keeps row actions quiet so the project names carry the table. Carbon's
    // combo button is primary or tertiary only, so the tool picker is a ghost
    // overflow trigger beside it.
    final start = CarbonButton(
      kind: CarbonButtonKind.ghost,
      size: CarbonButtonSize.small,
      label: leadsStartWith(chosen?.label ?? ''),
      maxLines: 1,
      busy: _busy,
      // Non-null while busy: the button swallows presses itself, and a null
      // handler would grey it out and drop its focus.
      onPressed: _busy
          ? () {}
          : chosen == null
          ? null
          : () => unawaited(_start(chosen.tool)),
    );
    final picker = CarbonOverflowMenu(
      size: CarbonButtonSize.small,
      icon: const CarbonIcon(CarbonIcons.chevronDown),
      semanticLabel: kLeadsChooseTool,
      menuLabel: kLeadsChooseTool,
      enabled: !_busy && descs.isNotEmpty,
      entries: [
        CarbonMenuRadioGroup<String>(
          label: kLeadPickerGroupCan,
          value: chosen?.tool,
          options: [
            for (final d in capable) CarbonOption(value: d.tool, label: d.label),
          ],
          onChanged: (tool) => unawaited(
            ref.read(appSettingsServiceProvider.notifier).setLastLeadTool(tool),
          ),
        ),
        if (incapable.isNotEmpty) ...[
          const CarbonMenuDivider(),
          CarbonMenuGroup(
            label: kLeadPickerGroupCannot,
            children: [
              for (final d in incapable)
                CarbonMenuItem(
                  label: d.label,
                  disabledReason: d.leadUnavailable == 'not_yet'
                      ? kLeadUnavailableNotYet
                      : kLeadUnavailableNoReadOnly,
                ),
            ],
          ),
        ],
      ],
    );
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [Flexible(child: start), picker],
    );
  }
}
