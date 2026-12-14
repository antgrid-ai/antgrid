import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../providers/control_plane.dart';
import '../../providers/demo_mode.dart';
import '../../providers/new_session_picker.dart';
import '../../providers/project_composer.dart';
import '../../providers/project_index.dart';
import '../../providers/supervisor_status.dart';
import '../../services/control_plane_client.dart' show AdvertStatus;
import '../../utils/platform_utils.dart';
import '../ab_status_helpers.dart' show emptyAdvertHint, projectsUnlistedCopy;
import '../picker_popup.dart';
import 'where_line_picker.dart';

/// The label [ProjectChip] draws: the project's [name], or the prompt to pick
/// one when there is none.
String projectChipLabel(String? name) => name ?? 'Select project…';

/// Project picker for the New Session composer.
///
/// One row per merged project in the machine scope, so a repo that lives on
/// three machines is one choice; the machine is picked on the Environment chip
/// beside it. A pick points the composer at the machine the project was last
/// used on (see [pointComposerAtProject]).
///
/// The advert is watched only while the menu is open, and only to explain an
/// empty list: the composer is on screen all the time, and watching the advert
/// there would dial a machine the user has not asked about.
class ProjectChip extends ConsumerStatefulWidget {
  const ProjectChip({
    super.key,
    required this.onOpenFolder,
    this.enabled = true,
  });

  final VoidCallback onOpenFolder;

  /// See [EnvironmentChip.enabled] — the composer owns the frozen state.
  final bool enabled;

  @override
  ConsumerState<ProjectChip> createState() => _ProjectChipState();
}

class _ProjectChipState extends ConsumerState<ProjectChip> {
  bool _open = false;

  void _setOpen(bool open) {
    if (!mounted || open == _open) return;
    setState(() => _open = open);
  }

  @override
  Widget build(BuildContext context) {
    final target = ref.watch(selectedTargetProjectProvider);
    final valid = ref.watch(newSessionHasValidTargetProvider);
    // Hidden in the demo: the folder picker upserts into ProjectStore, which
    // registers a REAL project (and mints a host device uuid to hold it) from
    // inside a sample project that promises nothing is connected. A phone has
    // no folders of its own to offer.
    final canOpenFolder = !ref.watch(demoModeProvider) && !isMobilePlatform;
    final container = ref.container;
    final content = _open ? _content() : null;

    return WhereLinePicker<ProjectView>(
      icon: CarbonIcons.folder,
      label: projectChipLabel(valid ? target!.name : null),
      field: 'Project',
      attention: !valid,
      enabled: widget.enabled,
      onOpenChanged: _setOpen,
      filterPlaceholder: 'Filter projects',
      sections: content?.sections ?? const [],
      loading: content?.loading ?? false,
      errorText: content?.errorText,
      emptyText: content?.emptyText,
      actions: canOpenFolder
          ? const [PickerPopupRow<Object?>(value: 'open', label: 'Open folder…')]
          : const [],
      onAction: (_) => widget.onOpenFolder(),
      onSelected: (view) => pointComposerAtProject(container, view),
    );
  }

  _ProjectMenuContent _content() {
    final views = ref.watch(inScopeProjectViewsProvider);
    if (views.isNotEmpty) {
      final current = ref.watch(composerProjectViewProvider)?.group.key;
      // Naming the machine on every row says nothing when they all share one.
      final showWhere =
          {for (final v in views) ...v.machines.map((m) => m.id)}.length > 1;
      return _ProjectMenuContent(
        sections: [
          PickerPopupSection(
            rows: [
              for (final v in views)
                PickerPopupRow<ProjectView>(
                  value: v,
                  label: v.group.name,
                  secondary: _secondary(v, showWhere: showWhere),
                  selected: v.group.key == current,
                  enabled: !v.allOffline,
                  disabledReason: v.allOffline ? 'Offline' : null,
                ),
            ],
          ),
        ],
      );
    }

    // The scope can hide projects that exist: say so, rather than reading as
    // an account with none.
    if (ref.watch(projectViewsProvider).isNotEmpty) {
      return const _ProjectMenuContent(
        emptyText: 'No projects on the machines in scope.',
      );
    }

    final source = ref.watch(visiblePickerSourceProvider);
    final uuid = source?.machineUuid;
    if (source == null || source.isLocal || uuid == null) {
      return const _ProjectMenuContent(emptyText: 'No projects yet');
    }

    final cp = ref.watch(controlPlaneStateProvider(uuid));
    if (cp.isLoading && cp.value == null) {
      // Loading lasts as long as the dial climbs, up to 90 s against a machine
      // the relay already says is gone.
      return ref.watch(machineKnownOfflineProvider(uuid))
          ? const _ProjectMenuContent(errorText: 'Machine offline')
          : const _ProjectMenuContent(loading: true);
    }
    // Error before the advert's tri-state: Riverpod retains the previous value
    // alongside an error, and a stale advert must not claim the switch is off
    // for a machine that is actually unreachable.
    if (cp.hasError) {
      return const _ProjectMenuContent(errorText: 'Machine offline');
    }
    // A connected machine's list is neither "offline" nor "none" until its
    // advert has landed.
    switch (cp.value?.projectsAdvert) {
      case AdvertStatus.pending:
        return const _ProjectMenuContent(loading: true);
      case AdvertStatus.missing:
        return const _ProjectMenuContent(errorText: projectsUnlistedCopy);
      case AdvertStatus.received || AdvertStatus.unknown || null:
        break;
    }
    return _ProjectMenuContent(
      emptyText: emptyAdvertHint(cp.value?.remoteAccessEnabled),
    );
  }
}

class _ProjectMenuContent {
  const _ProjectMenuContent({
    this.sections = const [],
    this.loading = false,
    this.errorText,
    this.emptyText,
  });

  final List<PickerPopupSection<ProjectView>> sections;
  final bool loading;
  final String? errorText;
  final String? emptyText;
}

/// "3 machines · 1 running", "This machine", or the one machine's name; an
/// all-offline project says so instead of counting what ran there.
String? _secondary(ProjectView v, {required bool showWhere}) {
  final machines = v.machines;
  final where = !showWhere
      ? null
      : machines.length > 1
      ? '${machines.length} machines'
      : machines.isEmpty
      ? null
      : machines.single.isLocal
      ? 'This machine'
      : machines.single.name;
  final state = v.allOffline
      ? 'offline'
      : v.liveCount > 0
      ? '${v.liveCount} running'
      : null;
  final parts = [?where, ?state];
  return parts.isEmpty ? null : parts.join(' · ');
}
