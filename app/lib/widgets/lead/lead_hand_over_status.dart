import 'dart:async';

import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:collection/collection.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../design/ab_carbon.dart';
import '../../design/app_toast.dart';
import '../../lead/lead_strings.dart';
import '../../lead/lead_tasks_strings.dart';
import '../../lead/lead_ui_api.dart';
import '../../models/agent_work_status.dart';
import '../../models/lead_state.dart';
import '../../models/lead_tasks_view.dart';
import '../../models/session_entry.dart';
import '../../providers/agent_transport.dart'
    show selectedRegistrationIdProvider;
import '../../providers/lead.dart' show leadStateProvider;
import '../../providers/lead_hand_over.dart';
import '../../providers/lead_sidebar.dart' show leadSupportedForEntryProvider;
import '../../providers/project_work_status.dart';
import '../../providers/sessions.dart';
import '../carbon_confirm.dart';

/// The session being taken over, or null when the list does not have it.
SessionEntry? _session(WidgetRef ref, String entryId, String sessionId) =>
    ref.watch(
      freshSessionsStateProvider.select(
        (s) => s?.projectId == entryId
            ? s!.sessions.firstWhereOrNull((e) => e.id == sessionId)
            : null,
      ),
    );

/// Whether the orchestrator does not run, so nothing is taken whatever the
/// session does. Before the first state there is nothing to say about it.
bool _paused(WidgetRef ref, String entryId) => ref.watch(
  leadStateProvider(entryId).select((s) {
    final state = s.value;
    return state != null && state.lead?.status != LeadRunStatus.running;
  }),
);

/// What a hand over the orchestrator does not have yet is waiting on.
enum LeadHandOverPhase { failed, restarting, paused, answer, reply, waiting }

/// Only for a task [leadHandOverShown] accepts.
LeadHandOverPhase leadHandOverPhase(
  WidgetRef ref,
  String entryId,
  LeadHandOverModel handOver,
) {
  final paused = _paused(ref, entryId);
  final session = _session(ref, entryId, handOver.sessionId);
  final work = session == null
      ? null
      : ref.watch(
          sessionWorkStatusProvider((
            entryId: entryId,
            sessionId: session.id,
            running: session.running,
          )),
        );
  if (handOver.failed != null) return LeadHandOverPhase.failed;
  if (handOver.step == LeadHandOverStep.restarting) {
    return LeadHandOverPhase.restarting;
  }
  if (paused) return LeadHandOverPhase.paused;
  if (handOver.now) return LeadHandOverPhase.restarting;
  return switch (work) {
    AgentWorkStatus.attention => LeadHandOverPhase.answer,
    AgentWorkStatus.working => LeadHandOverPhase.reply,
    _ => LeadHandOverPhase.waiting,
  };
}

String _line(
  LeadHandOverPhase phase,
  LeadHandOverModel handOver, {
  required String? elsewhere,
}) => switch (phase) {
  LeadHandOverPhase.failed => leadErrorText(handOver.failed!.code),
  LeadHandOverPhase.restarting => kLeadHandOverRestarting,
  LeadHandOverPhase.paused => leadWaitLine(const LeadWaitOrchestratorPaused()),
  LeadHandOverPhase.answer =>
    elsewhere == null
        ? kLeadHandOverWaitingAnswer
        : leadHandOverWaitingAnswerIn(elsewhere),
  LeadHandOverPhase.reply =>
    elsewhere == null
        ? kLeadHandOverWaitingReply
        : leadHandOverWaitingReplyIn(elsewhere),
  LeadHandOverPhase.waiting =>
    elsewhere == null
        ? kLeadHandOverWaiting
        : leadHandOverWaitingFor(elsewhere),
};

/// One line on where [handOver] stands, for a row outside the session.
String leadHandOverLine(
  WidgetRef ref,
  String entryId,
  LeadHandOverModel handOver,
) => _line(
  leadHandOverPhase(ref, entryId, handOver),
  handOver,
  elsewhere:
      _session(ref, entryId, handOver.sessionId)?.name ?? handOver.name,
);

/// Where the hand over of [task] stands and what the user can do about it.
/// Only for a task [leadHandOverShown] accepts.
class LeadHandOverStatus extends ConsumerStatefulWidget {
  const LeadHandOverStatus({
    super.key,
    required this.entryId,
    required this.task,
    this.onOpenSession,
    this.onCancelTask,
    this.onHide,
  });

  final String entryId;
  final LeadTaskModel task;

  /// Null where the session is already on screen.
  final VoidCallback? onOpenSession;

  /// Offered once the session is gone and the task has nothing to continue.
  final Future<void> Function()? onCancelTask;

  /// Null where the status is part of the page.
  final VoidCallback? onHide;

  @override
  ConsumerState<LeadHandOverStatus> createState() => _LeadHandOverStatusState();
}

class _LeadHandOverStatusState extends ConsumerState<LeadHandOverStatus> {
  /// The action in flight.
  String? _sending;

  Future<void> _run(String which, Future<void> Function() action) async {
    if (_sending != null) return;
    setState(() => _sending = which);
    try {
      await action();
    } finally {
      if (mounted) setState(() => _sending = null);
    }
  }

  Future<void> _takeNow(LeadHandOverPhase phase) async {
    final lost = switch (phase) {
      LeadHandOverPhase.reply => kLeadHandOverTakeNowReplyBody,
      LeadHandOverPhase.answer => kLeadHandOverTakeNowQuestionBody,
      _ => null,
    };
    if (lost != null) {
      final go = await showCarbonConfirm(
        context,
        title: kLeadHandOverTakeNowTitle,
        body: lost,
        confirmLabel: kLeadHandOverTakeNow,
        cancelLabel: kLeadCancel,
        danger: true,
      );
      if (!go || !mounted) return;
    }
    await _handOverNow(kLeadHandOverTakeNow);
  }

  Future<void> _handOverNow(String which) async {
    final actions = LeadActions.of(context, ref);
    await _run(which, () => actions.handOverNow(widget.task.id));
  }

  Future<void> _cancel() async {
    final actions = LeadActions.of(context, ref);
    // In the session the status goes with the hand over, so nothing else would
    // say what became of the task.
    final toaster = widget.onOpenSession == null
        ? AppToaster.maybeOf(context)
        : null;
    await _run(kLeadHandOverCancel, () async {
      final outcome = await actions.cancelHandOver(widget.task.id);
      if (outcome is LeadOk) {
        toaster?.show(
          const AppToast(
            title: kLeadHandOverCancelled,
            subtitle: kLeadHandOverCancelledBody,
          ),
        );
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final handOver = widget.task.handOver!;
    final t = CarbonTheme.of(context);
    final phase = leadHandOverPhase(ref, widget.entryId, handOver);
    final session = _session(ref, widget.entryId, handOver.sessionId);
    final known = ref.watch(
      freshSessionsStateProvider.select((s) => s?.projectId == widget.entryId),
    );
    final paused = _paused(ref, widget.entryId);
    final openSession = widget.onOpenSession;
    final failed = phase == LeadHandOverPhase.failed;
    final gone = known
        ? session == null || session.archived
        : handOver.failed?.code == 'HAND_OVER_NO_SESSION';
    final waiting = handOver.step == LeadHandOverStep.waiting && !failed;

    final String line;
    if (failed && gone) {
      line = leadErrorText('HAND_OVER_NO_SESSION');
    } else {
      line = [
        _line(
          phase,
          handOver,
          elsewhere: openSession == null
              ? null
              : session?.name ?? handOver.name,
        ),
        if (failed && session != null)
          session.running
              ? kLeadHandOverSessionRunning
              : kLeadHandOverSessionStopped,
        if (failed && paused) leadWaitLine(const LeadWaitOrchestratorPaused()),
      ].join(' ');
    }

    Widget button(
      String label,
      CarbonButtonKind kind,
      Future<void> Function() onPressed,
    ) => CarbonButton(
      label: label,
      kind: kind,
      size: CarbonButtonSize.small,
      busy: _sending == label,
      onPressed: _sending == null || _sending == label
          ? () => unawaited(onPressed())
          : null,
    );

    final onCancelTask = widget.onCancelTask;
    final controls = <Widget>[
      if (openSession != null && session != null && !session.archived)
        CarbonLink(
          label: phase == LeadHandOverPhase.answer
              ? kLeadHandOverAnswer
              : kLeadOpenSession,
          onPressed: openSession,
        ),
      if (waiting && !paused && !handOver.now)
        button(
          kLeadHandOverTakeNow,
          CarbonButtonKind.tertiary,
          () => _takeNow(phase),
        ),
      if (waiting)
        button(kLeadHandOverCancel, CarbonButtonKind.ghost, _cancel),
      if (failed && !gone && !paused)
        button(
          kLeadTryAgain,
          CarbonButtonKind.tertiary,
          () => _handOverNow(kLeadTryAgain),
        ),
      if (failed && gone && onCancelTask != null)
        button(
          kLeadCancelTask,
          CarbonButtonKind.dangerTertiary,
          () => _run(kLeadCancelTask, onCancelTask),
        ),
    ];
    final onHide = widget.onHide;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          children: [
            Expanded(
              child: Semantics(
                liveRegion: true,
                child: Text(
                  line,
                  style: t.typography.body.copyWith(
                    color: t.colors.textPrimary,
                  ),
                ),
              ),
            ),
            if (onHide != null && (failed || waiting))
              CarbonButton.iconOnly(
                icon: const CarbonIcon(CarbonIcons.close),
                semanticLabel: kLeadHandOverHide,
                size: CarbonButtonSize.small,
                onPressed: onHide,
              ),
          ],
        ),
        if (controls.isNotEmpty) ...[
          const SizedBox(height: CarbonSpacing.spacing03),
          Wrap(
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: CarbonSpacing.spacing03,
            runSpacing: CarbonSpacing.spacing03,
            children: controls,
          ),
        ],
      ],
    );
  }
}

/// The hand over of the session on screen. It is still the user's own session,
/// usually a terminal one, so this mounts with the agent panel and not in the
/// transcript.
class LeadHandOverBanner extends ConsumerStatefulWidget {
  const LeadHandOverBanner({super.key});

  @override
  ConsumerState<LeadHandOverBanner> createState() => _LeadHandOverBannerState();
}

class _LeadHandOverBannerState extends ConsumerState<LeadHandOverBanner> {
  /// What the user closed. A hand over that fails after its wait was hidden
  /// shows again.
  final _hidden = <(String, int, bool)>{};

  @override
  Widget build(BuildContext context) {
    final entryId = ref.watch(selectedRegistrationIdProvider);
    final sessionId = ref.watch(activeSessionIdProvider);
    if (entryId == null ||
        sessionId == null ||
        !ref.watch(leadSupportedForEntryProvider(entryId))) {
      return const SizedBox.shrink();
    }
    final task = ref.watch(
      leadHandOverTaskProvider((entryId: entryId, sessionId: sessionId)),
    );
    if (task == null) return const SizedBox.shrink();
    final handOver = task.handOver!;
    final shown = (task.id, handOver.since, handOver.failed != null);
    if (_hidden.contains(shown)) return const SizedBox.shrink();
    return AbCarbonScope(
      child: Builder(
        builder: (context) {
          final t = CarbonTheme.of(context);
          return DecoratedBox(
            decoration: BoxDecoration(
              color: t.colors.layer01,
              border: Border(
                bottom: BorderSide(
                  color: t.borderSubtle(CarbonLayer.of(context)),
                ),
              ),
            ),
            child: SizedBox(
              width: double.infinity,
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: CarbonSpacing.spacing05,
                  vertical: CarbonSpacing.spacing03,
                ),
                child: LeadHandOverStatus(
                  key: ValueKey(task.id),
                  entryId: entryId,
                  task: task,
                  onHide: () => setState(() => _hidden.add(shown)),
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}
