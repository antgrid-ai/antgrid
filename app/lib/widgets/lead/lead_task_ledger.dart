import 'dart:async';

import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../lead/lead_strings.dart';
import '../../lead/lead_time.dart';
import '../../lead/lead_ui_api.dart';
import '../../models/lead_state.dart';
import '../../providers/agent_catalog.dart';
import '../../util/relative_time.dart';
import '../carbon_bottom_sheet.dart';
import 'lead_selectable.dart';

enum LeadLedgerSection { proof, safeguards }

TextStyle _body(CarbonThemeData t, {Color? color}) =>
    t.typography.body.copyWith(color: color ?? t.colors.textPrimary);

TextStyle _mono(CarbonThemeData t, {Color? color}) =>
    t.typography.code.copyWith(color: color ?? t.colors.textPrimary);

/// A bold heading followed by its quieter caption, on one wrapping line.
Widget _heading(CarbonThemeData t, String heading, String caption) => Text.rich(
  TextSpan(
    children: [
      TextSpan(
        text: heading,
        style: t.typography.heading.copyWith(color: t.colors.textPrimary),
      ),
      TextSpan(
        text: ' $caption',
        style: _body(t, color: t.colors.textSecondary),
      ),
    ],
  ),
);

/// The part of a task most people never open: what proves each goal, and the
/// safeguards that stepped in. It stays folded until asked for so the panel
/// reads as the task, not as an audit log.
class LeadTaskLedger extends ConsumerStatefulWidget {
  const LeadTaskLedger({super.key, required this.task});

  final LeadTaskModel task;

  @override
  ConsumerState<LeadTaskLedger> createState() => _LeadTaskLedgerState();
}

class _LeadTaskLedgerState extends ConsumerState<LeadTaskLedger> {
  bool _open = false;
  LeadLedgerSection _section = LeadLedgerSection.proof;
  bool _routineOpen = false;

  @override
  Widget build(BuildContext context) {
    if (!_open) {
      return Align(
        alignment: Alignment.centerLeft,
        child: CarbonLink(
          label: kLeadMoreProofSafeguards,
          button: true,
          expanded: false,
          onPressed: () => setState(() => _open = true),
        ),
      );
    }
    final t = CarbonTheme.of(context);
    final detailAsync = ref.watch(
      focusedLeadTaskDetailProvider(widget.task.id),
    );
    final detail = detailAsync.value;
    final Widget content;
    if (detail == null) {
      content = detailAsync.hasError
          ? Text(
              kLeadCouldNotReach,
              style: _body(t, color: t.colors.textSecondary),
            )
          : const SizedBox.shrink();
    } else {
      content = switch (_section) {
        LeadLedgerSection.proof => _ProofSection(
          task: widget.task,
          detail: detail,
        ),
        LeadLedgerSection.safeguards => _SafeguardsSection(
          task: widget.task,
          detail: detail,
          routineOpen: _routineOpen,
          onToggleRoutine: () => setState(() => _routineOpen = !_routineOpen),
        ),
      };
    }

    return Semantics(
      container: true,
      label: kLeadMoreAria,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Align(
            alignment: Alignment.centerLeft,
            child: CarbonLink(
              label: kLeadMoreExpanded,
              button: true,
              expanded: true,
              onPressed: () => setState(() => _open = false),
            ),
          ),
          CarbonTabs<LeadLedgerSection>(
            tabs: const <CarbonOption<LeadLedgerSection>>[
              CarbonOption(
                value: LeadLedgerSection.proof,
                label: kLeadProofHeading,
              ),
              CarbonOption(
                value: LeadLedgerSection.safeguards,
                label: kLeadSafeguardsHeading,
              ),
            ],
            value: _section,
            onChanged: (s) => setState(() => _section = s),
          ),
          const SizedBox(height: CarbonSpacing.spacing04),
          content,
        ],
      ),
    );
  }
}

class _ProofSection extends ConsumerWidget {
  const _ProofSection({required this.task, required this.detail});

  final LeadTaskModel task;
  final LeadTaskDetailModel detail;

  String? _needs(LeadGoalModel g) {
    switch (g.proofKind) {
      case LeadProofKind.commands:
        return g.proofCommands.isEmpty
            ? null
            : leadNeedsCommand(g.proofCommands.join(' and '));
      case LeadProofKind.merge:
        final b = detail.baseBranch;
        return b == null ? kLeadBaseRequired : leadNeedsMerge(b);
      case LeadProofKind.report:
        return kLeadNeedsReport;
      case LeadProofKind.pullRequest:
        return kLeadNeedsPullRequest;
      case LeadProofKind.unknown:
        return null;
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = CarbonTheme.of(context);
    final c = t.colors;
    final rows = <Widget>[];
    for (final g in detail.goals) {
      if (g.state == LeadGoalState.dropped) continue;
      final evidence = detail.evidenceFor(g);
      final children = <Widget>[];
      if (g.state == LeadGoalState.done && evidence.isNotEmpty) {
        final e = evidence.last;
        children
          ..add(Text(g.title, style: _body(t)))
          ..add(LeadSelectable(child: Text('\$ ${e.command}', style: _mono(t))))
          ..addAll([
            if (e.summary != null && e.summary!.isNotEmpty)
              Text(e.summary!, style: _body(t, color: c.textSecondary)),
          ])
          ..add(
            Text(
              leadProofRun(e.sha7, clockTime(leadTime(e.finishedAt))),
              style: t.typography.helper.copyWith(color: c.textHelper),
            ),
          )
          ..add(
            Wrap(
              spacing: CarbonSpacing.spacing05,
              children: [
                if (e.workerId != null)
                  CarbonLink(
                    label: kLeadOpenItsTerminal,
                    size: CarbonLinkSize.small,
                    onPressed: () => openLeadWorkerSession(ref, e.workerId!),
                  ),
                CarbonLink(
                  label: kLeadCheckItYourself,
                  size: CarbonLinkSize.small,
                  onPressed: () =>
                      unawaited(showLeadEvidenceSheet(context, e.id)),
                ),
              ],
            ),
          );
      } else {
        final needs = _needs(g);
        children.add(
          Text(
            needs == null ? g.title : leadProofNeedsLine(g.title, needs),
            style: _body(t, color: c.textSecondary),
          ),
        );
      }
      rows.add(
        Padding(
          padding: const EdgeInsets.only(bottom: CarbonSpacing.spacing04),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: children,
          ),
        ),
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        _heading(t, kLeadProofHeading, kLeadProofCaption),
        const SizedBox(height: CarbonSpacing.spacing03),
        ...rows,
      ],
    );
  }
}

class _SafeguardsSection extends ConsumerWidget {
  const _SafeguardsSection({
    required this.task,
    required this.detail,
    required this.routineOpen,
    required this.onToggleRoutine,
  });

  final LeadTaskModel task;
  final LeadTaskDetailModel detail;
  final bool routineOpen;
  final VoidCallback onToggleRoutine;

  String? _goalTitle(String? goalId) {
    if (goalId == null) return null;
    for (final g in detail.goals) {
      if (g.id == goalId) return g.title;
    }
    return null;
  }

  Widget _row(
    BuildContext context,
    WidgetRef ref,
    CarbonThemeData t,
    LeadSafeguardModel s,
  ) {
    final c = t.colors;
    final time = clockTime(leadTime(s.at));
    final goal = _goalTitle(s.goalId);
    final line = s.kind == 'unallowed_prompt_held'
        ? leadSafeguardLine(time, null, leadSafeguardHeld(goal ?? task.title))
        : leadSafeguardLine(time, goal, s.description);
    final undoable = s.snapshotId != null && s.undoneAt == null;
    return Padding(
      padding: const EdgeInsets.only(bottom: CarbonSpacing.spacing04),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(line, style: _body(t)),
          if (undoable)
            Wrap(
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: CarbonSpacing.spacing03,
              children: [
                Text(
                  kLeadSafeguardSaved,
                  style: _body(t, color: c.textSecondary),
                ),
                CarbonLink(
                  label: kLeadUndo,
                  size: CarbonLinkSize.small,
                  onPressed: () {
                    final actions = LeadActions.of(context, ref);
                    unawaited(actions.undoSafeguard(s.id));
                  },
                ),
                Text(
                  kLeadUntilNextCommit,
                  style: t.typography.helper.copyWith(color: c.textHelper),
                ),
              ],
            ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = CarbonTheme.of(context);
    final loud = [
      for (final s in detail.safeguards)
        if (!s.routine) s,
    ];
    final routine = [
      for (final s in detail.safeguards)
        if (s.routine) s,
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        _heading(t, kLeadSafeguardsHeading, kLeadSafeguardsCaption),
        const SizedBox(height: CarbonSpacing.spacing03),
        for (final s in loud) _row(context, ref, t, s),
        if (routine.isNotEmpty) ...[
          Align(
            alignment: Alignment.centerLeft,
            child: CarbonLink(
              label: leadRoutineToggle(routine.length),
              button: true,
              expanded: routineOpen,
              onPressed: onToggleRoutine,
            ),
          ),
          if (routineOpen) ...[
            const SizedBox(height: CarbonSpacing.spacing03),
            for (final s in routine) _row(context, ref, t, s),
          ],
        ],
      ],
    );
  }
}

CarbonModalPresentation _presentation(BuildContext context) =>
    leadIsPhone(context)
    ? const CarbonBottomSheetPresentation()
    : const CarbonModalPresentation.centered();

/// Which agents are working on [taskIds], by the lead's choice. Empty lists
/// every task's running workers.
Future<void> showLeadHowItsDone(
  BuildContext context, {
  required List<String> taskIds,
}) => showCarbonModal<void>(
  context,
  presentation: _presentation(context),
  builder: (sheetContext) => _HowItsDone(taskIds: taskIds),
);

class _HowItsDone extends ConsumerWidget {
  const _HowItsDone({required this.taskIds});

  final List<String> taskIds;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = CarbonTheme.of(context);
    final c = t.colors;
    final state = ref.watch(focusedLeadStateProvider);
    final catalog = ref.watch(agentCatalogProvider);
    final workers = [
      for (final w in state?.workers ?? const <LeadWorkerModel>[])
        if (taskIds.isEmpty ? w.running : taskIds.contains(w.taskId)) w,
    ];

    Widget row(LeadWorkerModel w) {
      final task = state?.taskById(w.taskId);
      final goals = [
        for (final g in task?.goals ?? const <LeadGoalModel>[])
          if (w.goalIds.contains(g.id)) g.title,
      ];
      return Padding(
        padding: const EdgeInsets.only(bottom: CarbonSpacing.spacing04),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              catalog[w.tool]?.label ?? w.tool,
              style: t.typography.heading.copyWith(color: c.textPrimary),
            ),
            if (goals.isNotEmpty) Text(goals.join(' · '), style: _body(t)),
            if (w.branch != null)
              Text(
                leadOwnCopy(w.branch!),
                style: _mono(t, color: c.textSecondary),
              ),
            Align(
              alignment: Alignment.centerLeft,
              child: CarbonLink(
                label: kLeadOpenItsTerminal,
                size: CarbonLinkSize.small,
                onPressed: () {
                  Navigator.of(context).pop();
                  openLeadWorkerSession(ref, w.sessionId);
                },
              ),
            ),
          ],
        ),
      );
    }

    return CarbonModal.informational(
      title: kLeadShowHowItsDone,
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(kLeadHowItsDoneIntro, style: _body(t, color: c.textSecondary)),
          const SizedBox(height: CarbonSpacing.spacing04),
          for (final w in workers) row(w),
          Text(
            kLeadHowItsDoneHidden,
            style: t.typography.helper.copyWith(color: c.textHelper),
          ),
        ],
      ),
    );
  }
}

/// One evidence row in full, the only place its output tail is shown.
Future<void> showLeadEvidenceSheet(BuildContext context, String evidenceId) =>
    showCarbonModal<void>(
      context,
      presentation: _presentation(context),
      builder: (sheetContext) => _EvidenceSheet(evidenceId: evidenceId),
    );

class _EvidenceSheet extends ConsumerWidget {
  const _EvidenceSheet({required this.evidenceId});

  final String evidenceId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final t = CarbonTheme.of(context);
    final c = t.colors;
    final async = ref.watch(leadEvidenceProvider(evidenceId));
    final e = async.value;
    final Widget body;
    if (e == null) {
      body = async.isLoading
          ? const SizedBox.shrink()
          : Text(kLeadCouldNotReach, style: _body(t, color: c.textSecondary));
    } else {
      body = LeadSelectable(
        inModal: true,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text('\$ ${e.command}', style: _mono(t)),
            Text(
              leadExitCode(e.exitCode),
              style: _mono(t, color: c.textSecondary),
            ),
            Text(e.sha, style: _mono(t, color: c.textSecondary)),
            if (e.outputTail != null && e.outputTail!.isNotEmpty) ...[
              const SizedBox(height: CarbonSpacing.spacing03),
              Text(e.outputTail!, style: _mono(t)),
            ],
          ],
        ),
      );
    }
    return CarbonModal.informational(title: kLeadEvidenceTitle, body: body);
  }
}
