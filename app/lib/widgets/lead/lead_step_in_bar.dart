import 'dart:async';

import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../lead/lead_strings.dart';
import '../../lead/open_lead.dart' show leadEntryIsLocal;
import '../../lead/lead_ui_api.dart';
import '../../models/lead_state.dart';
import '../../models/session_entry.dart';
import '../../providers/agent_catalog.dart';
import '../../providers/lead.dart';
import '../../providers/lead_sidebar.dart' show leadSupportedForEntryProvider;
import '../../providers/project_index.dart' show projectGroupsProvider;
import '../../services/lead_service.dart' show LeadActionKind;
import '../transcript/composer_override.dart';

/// The composer of a lead-made worker typed into from this machine. Only the
/// placeholder changes: the normal send path, attachments and slash commands
/// stay, because typing to a worker steps in on the bridge by itself.
class LeadWorkerComposerOverride extends ComposerOverride {
  const LeadWorkerComposerOverride({
    required this.tool,
    this.inProjectFolder = false,
  });

  final String tool;

  /// The worker of a task without a branch, typing into the user's own folder.
  final bool inProjectFolder;

  @override
  String hintText(BuildContext context) => inProjectFolder
      ? leadStepInFolderPlaceholder(tool)
      : leadStepInPlaceholder(tool);

  @override
  bool get replacesSubmit => false;

  // The base turns each of these off for a composer that talks to something
  // other than the agent; a worker's composer still talks to its agent.
  @override
  bool get slashAndMentions => true;

  @override
  bool get attachments => true;

  @override
  bool get stopKey => true;

  @override
  Widget? panel(BuildContext context, ComposerOverrideInput input) => null;

  @override
  Widget? chip(BuildContext context) => null;
}

/// The goal a worker is on: the task's first open one.
LeadGoalModel? leadWorkerGoal(LeadTaskModel? task) {
  if (task == null) return null;
  for (final g in task.goals) {
    if (g.state == LeadGoalState.open || g.state == LeadGoalState.active) {
      return g;
    }
  }
  return null;
}

/// The strip above the composer of a lead-made worker: the breadcrumb; Return
/// to lead wherever the user holds the agent; Step in on this machine only;
/// elsewhere the composer slot's "on your computer" line.
class LeadSessionStrip extends ConsumerStatefulWidget {
  const LeadSessionStrip({
    super.key,
    required this.entryId,
    required this.session,
  });

  final String entryId;
  final SessionEntry session;

  @override
  ConsumerState<LeadSessionStrip> createState() => _LeadSessionStripState();
}

class _LeadSessionStripState extends ConsumerState<LeadSessionStrip> {
  bool _busy = false;

  Future<void> _send(String kind) async {
    if (_busy) return;
    final actions = LeadActions.of(context, ref);
    setState(() => _busy = true);
    try {
      await actions.send({'kind': kind, 'sessionId': widget.session.id});
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  String _projectName() {
    for (final g in ref.watch(projectGroupsProvider)) {
      for (final m in g.members) {
        if (m.entryId == widget.entryId) return g.name;
      }
    }
    return '';
  }

  @override
  Widget build(BuildContext context) {
    final session = widget.session;
    if (!session.leadOwned ||
        !ref.watch(leadSupportedForEntryProvider(widget.entryId))) {
      return const SizedBox.shrink();
    }
    final state = ref.watch(leadStateProvider(widget.entryId)).value;
    final worker = state?.workerBySession(session.id);
    final task = state?.taskById(worker?.taskId ?? session.leadTaskId ?? '');
    final goal = leadWorkerGoal(task);
    final local = leadEntryIsLocal(ref, widget.entryId);
    final t = CarbonTheme.of(context);

    final project = _projectName();
    final breadcrumb = [
      if (project.isNotEmpty) leadBreadcrumbProject(project),
      if (task != null) task.title,
      if (goal != null) goal.title,
    ].join(kLeadBreadcrumbSeparator);
    final catalog = ref.watch(agentCatalogProvider);
    final style = t.typography.body.copyWith(color: t.colors.textSecondary);

    String? line;
    Widget? button;
    if (state != null && worker != null) {
      if (worker.inControl) {
        line = worker.inControlByTyping
            ? kLeadWaitsForYou
            : leadInControl(goal?.title ?? '');
        button = CarbonButton(
          label: kLeadReturn,
          kind: CarbonButtonKind.primary,
          size: CarbonButtonSize.small,
          onPressed: _busy
              ? null
              : () => unawaited(_send(LeadActionKind.returnToLead)),
        );
      } else if (local) {
        final label = catalog[worker.tool]?.label ?? worker.tool;
        line = task?.noBranch ?? false
            ? '$label · $kLeadNoBranchStepIn'
            : leadStepInOwnCopy(label);
        button = CarbonButton(
          label: kLeadStepIn,
          kind: CarbonButtonKind.ghost,
          size: CarbonButtonSize.small,
          onPressed: _busy
              ? null
              : () => unawaited(_send(LeadActionKind.stepIn)),
        );
      } else {
        // A remote client's composer slot already carries "on your computer".
        line = null;
      }
    }

    return Padding(
      padding: const EdgeInsets.symmetric(
        horizontal: CarbonSpacing.spacing04,
        vertical: CarbonSpacing.spacing03,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          if (breadcrumb.isNotEmpty)
            Text(
              breadcrumb,
              style: style,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          if (line != null)
            Row(
              children: [
                Expanded(child: Text(line, style: style)),
                if (button != null) ...[
                  const SizedBox(width: CarbonSpacing.spacing03),
                  button,
                ],
              ],
            ),
        ],
      ),
    );
  }
}
