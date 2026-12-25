import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:collection/collection.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../providers/account_agents.dart';
import '../../providers/account_machines.dart'
    show
        MachineInventoryStatus,
        kLocalMachineKey,
        kMachinesFailedCopy,
        kMachinesLoadingCopy,
        kNoMachinesCopy,
        machineInventoryStatusProvider;
import '../../providers/machine_capability_card.dart';
import '../../providers/machine_directory.dart';
import '../../providers/new_session_picker.dart';
import '../../providers/project_composer.dart';
import '../../providers/project_index.dart';
import '../../providers/project_work_status.dart';
import '../../providers/lead_sidebar.dart' show listedRecentSessionsProvider;
import '../carbon_status_dot.dart';
import '../machine_scope_menu.dart' show machineActivityLine;
import '../picker_popup.dart';
import 'picker_sources.dart';
import 'where_line_picker.dart';

/// The menu row that asks for the machine list again after it failed to load.
const _retryMachinesValue = 'retry-machines';

String _machinesCopy(MachineInventoryStatus status) => switch (status) {
  MachineInventoryStatus.loading => kMachinesLoadingCopy,
  MachineInventoryStatus.failed => kMachinesFailedCopy,
  MachineInventoryStatus.ready => kNoMachinesCopy,
};

/// Machine picker for the New Session composer: names the machine the session
/// will run on and, opened, lists the machines that hold the composer's
/// project, each with its branch and what is running there.
///
/// Without a project to speak of it falls back to the picker's sources.
/// Selection goes through [selectComposerMember] (project-first) or
/// [selectNewSessionSource], which write [selectedSourceIdProvider] so
/// control-plane keep-alive and target validation keep working.
class EnvironmentChip extends ConsumerStatefulWidget {
  const EnvironmentChip({super.key, this.enabled = true});

  /// Passed down by the composer rather than read from the start-progress
  /// provider here: one owner decides when the context row is frozen, and the
  /// chip stays mountable on its own in tests.
  final bool enabled;

  @override
  ConsumerState<EnvironmentChip> createState() => _EnvironmentChipState();
}

class _EnvironmentChipState extends ConsumerState<EnvironmentChip> {
  bool _open = false;

  void _setOpen(bool open) {
    if (!mounted || open == _open) return;
    setState(() => _open = open);
  }

  @override
  Widget build(BuildContext context) {
    final source = ref.watch(visiblePickerSourceProvider);
    final directory = ref.watch(machineDirectoryProvider);
    final isLocal = source?.isLocal ?? true;
    // Captured before the menu opens: agent setup can replace the composer
    // while it is up, and a pick must still land.
    final container = ref.container;

    // Capability cards are RPCs to the machine, so the rows that read them are
    // built only while the menu is open.
    final view = _open ? ref.watch(composerProjectViewProvider) : null;
    final sections = !_open
        ? const <PickerPopupSection<String>>[]
        : view != null
        ? _projectSections(view, directory, source)
        : _sourceSections(source);

    void select(String id) {
      if (id == _retryMachinesValue) {
        container.invalidate(accountAgentsProvider);
        return;
      }
      if (view != null) {
        final member = view.members.firstWhereOrNull((m) => m.machineId == id);
        if (member != null) selectComposerMember(container, member);
        return;
      }
      final sources = container.read(pickerSourcesProvider);
      final picked = sources.firstWhereOrNull((s) => s.id == id);
      if (picked != null) selectNewSessionSource(container, picked);
    }

    return WhereLinePicker<String>(
      icon: isLocal ? CarbonIcons.screen : CarbonIcons.laptop,
      label: machineChipLabel(source, directory),
      field: 'Machine',
      enabled: widget.enabled,
      onOpenChanged: _setOpen,
      sections: sections,
      onSelected: select,
    );
  }

  List<PickerPopupSection<String>> _projectSections(
    ProjectView view,
    List<MachineInfo> directory,
    PickerSource? source,
  ) {
    final rows = ref.watch(listedRecentSessionsProvider);
    final statuses = ref.watch(recentSessionStatusesProvider);
    final currentId = source == null || source.isLocal
        ? kLocalMachineKey
        : source.machineUuid;

    PickerPopupRow<String> holdingRow(MachineInfo m, ProjectMember member) {
      final branch = m.online ? _branchOn(m, member) : null;
      final secondary = m.online
          ? [
              ?branch,
              machineActivityLine(m, rows, statuses) ?? 'idle',
              if (m.isLocal) 'this machine',
            ].join(' · ')
          : 'Offline';
      return PickerPopupRow<String>(
        value: m.id,
        label: m.name,
        monoLabel: true,
        secondary: secondary,
        leading: _dot(m.online),
        selected: m.id == currentId,
        enabled: m.online,
      );
    }

    final holding = {for (final m in view.machines) m.id};
    final missing = [
      for (final m in scopeCandidates(directory))
        if (!holding.contains(m.id)) m,
    ];
    return [
      PickerPopupSection(
        header: 'Has ${view.group.name}',
        rows: [
          for (final m in view.machines)
            for (final member in view.members)
              if (member.machineId == m.id) holdingRow(m, member),
        ],
      ),
      if (missing.isNotEmpty)
        PickerPopupSection(
          header: 'Not on these machines yet',
          rows: [
            for (final m in missing)
              PickerPopupRow<String>(
                value: m.id,
                label: m.name,
                monoLabel: true,
                secondary: 'Online',
                leading: _dot(true),
                enabled: false,
              ),
          ],
        ),
    ];
  }

  /// The branch [member]'s checkout is on, from the machine's own card.
  String? _branchOn(MachineInfo m, ProjectMember member) {
    final card = m.isLocal
        ? ref.watch(localCapabilityCardProvider(member.projectId)).value
        : ref.watch(machineCapabilityCardProvider(m.id)).value;
    return card?.projects[member.projectId]?.branch;
  }

  List<PickerPopupSection<String>> _sourceSections(PickerSource? visible) {
    final sources = ref.watch(pickerSourcesProvider);
    final locals = sources.where((s) => s.isLocal);
    final machines = sources.where((s) => !s.isLocal && s.machineUuid != null);
    final inventory = ref.watch(machineInventoryStatusProvider);
    PickerPopupRow<String> row(PickerSource s) => PickerPopupRow<String>(
      value: s.id,
      label: s.label,
      monoLabel: true,
      selected: s.id == visible?.id,
    );
    return [
      if (locals.isNotEmpty)
        PickerPopupSection(
          header: 'Local',
          rows: [for (final s in locals) row(s)],
        ),
      PickerPopupSection(
        header: 'Machines',
        rows: machines.isEmpty
            ? [
                inventory == MachineInventoryStatus.failed
                    ? const PickerPopupRow<String>(
                        value: _retryMachinesValue,
                        label: 'Retry',
                        secondary: kMachinesFailedCopy,
                      )
                    : PickerPopupRow<String>(
                        value: '',
                        label: _machinesCopy(inventory),
                        enabled: false,
                      ),
              ]
            : [for (final s in machines) row(s)],
      ),
    ];
  }

  Widget _dot(bool online) => CarbonLivenessDot(
    liveness: online ? DrawerLiveness.connected : DrawerLiveness.offline,
    semanticLabel: online ? 'Online' : 'Offline',
  );
}

/// The machine the next session runs on, named as the account names it; the
/// label [EnvironmentChip] draws, so the composer can measure what it seats.
String machineChipLabel(PickerSource? source, List<MachineInfo> directory) {
  if (source == null || source.isLocal) {
    return directory.firstWhereOrNull((m) => m.isLocal)?.name ?? 'This machine';
  }
  return directory.firstWhereOrNull((m) => m.id == source.machineUuid)?.name ??
      source.label;
}

/// The same choice as [EnvironmentChip] as a labelled field, for agent setup,
/// where it sits over left-aligned text that a borderless trigger's inset
/// label would be out of line with. A flat list has no Machines heading to
/// say why only Local is offered, so the field's helper text says it.
class EnvironmentDropdown extends ConsumerWidget {
  const EnvironmentDropdown({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final source = ref.watch(visiblePickerSourceProvider);
    final sources = ref.watch(pickerSourcesProvider);
    final container = ref.container;
    final inventory = ref.watch(machineInventoryStatusProvider);
    final noMachines = _machinesCopy(inventory);
    final hasMachines = sources.any((s) => s.machineUuid != null);
    final dropdown = CarbonDropdown<String>(
      label: 'Environment',
      helperText: hasMachines ? null : noMachines,
      value: source?.id,
      options: [
        for (final s in sources)
          if (s.isLocal || s.machineUuid != null)
            CarbonOption(value: s.id, label: s.label),
      ],
      emptyText: noMachines,
      onChanged: (id) {
        final picked = sources.where((s) => s.id == id).firstOrNull;
        if (picked != null) selectNewSessionSource(container, picked);
      },
    );
    if (hasMachines || inventory != MachineInventoryStatus.failed) {
      return dropdown;
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        dropdown,
        CarbonLink(
          label: 'Retry',
          button: true,
          onPressed: () => container.invalidate(accountAgentsProvider),
        ),
      ],
    );
  }
}
