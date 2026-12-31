import 'package:collection/collection.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../constants/breakpoints.dart';
import '../design/app_toast.dart';
import '../models/agent_descriptor.dart';
import '../models/lead_open_cards.dart'
    show leadApprovalPinned, leadNeedsYouPinned;
import '../models/lead_state.dart';
import '../models/memory.dart' show MemoryTarget;
import '../models/project_catalog.dart' show kLocalMachineKey;
import '../models/session_target.dart';
import '../models/workspace_view.dart';
import '../navigation/nav_controller.dart';
import '../navigation/nav_location.dart';
import '../project/project_session.dart';
import '../project/project_session_registry.dart' show projectSessionProvider;
import '../providers/agent_transport.dart';
import '../providers/lead.dart';
import '../providers/open_target_session.dart';
import '../providers/providers.dart';
import '../providers/sessions.dart';
import '../providers/ui_attention_providers.dart';
import '../providers/value_controller.dart';
import '../providers/visible_surface.dart';
import '../services/lead_service.dart';
import '../services/pending_reply.dart'
    show NotConnectedException, SessionDownException;
import '../util/device_id.dart';
import 'lead_strings.dart';
import 'lead_time.dart';

// The enums are the models' own; re-exported so widgets import one file.
export '../models/lead_state.dart'
    show
        LeadTaskState,
        LeadNeedsYouKind,
        LeadProofKind,
        LeadGoalState,
        LeadQuietPushKind;

/// What the user typed as a task's "waiting on" reason, ready to send: spaces
/// collapsed, cut to what the bridge keeps, null when nothing is left.
String? leadWaitingOnText(String? raw) {
  final t = raw?.replaceAll(RegExp(r'\s+'), ' ').trim();
  if (t == null || t.isEmpty) return null;
  return t.length <= kLeadWaitingOnMax ? t : t.substring(0, kLeadWaitingOnMax).trimRight();
}

/// A task that is done or cancelled.
bool leadTaskFinished(LeadTaskModel t) =>
    t.state == LeadTaskState.done || t.state == LeadTaskState.cancelled;

/// A task past confirmation that is not finished. Closed tasks never arrive in
/// a frame, so they need no check.
bool leadTaskActive(LeadTaskModel t) =>
    t.state != LeadTaskState.draft && !leadTaskFinished(t);

/// Whether the session this task continued is the user's again. Nobody is left
/// to run it then, and the bridge refuses to resume or reopen it.
bool leadTaskReleased(LeadTaskModel t) =>
    t.handOver?.step == LeadHandOverStep.released;

/// A task a message can be aimed at. A finished one still takes a change, a
/// merge or a pull request until it is marked done, unless its session was
/// given back.
bool leadTaskTakesMessages(LeadTaskModel t) =>
    t.state != LeadTaskState.draft &&
    t.state != LeadTaskState.cancelled &&
    !(t.state == LeadTaskState.done && leadTaskReleased(t));

/// The tasks a message can be aimed at: open ones in the bridge's order, then
/// the finished ones.
List<LeadTaskModel> leadMessageTargets(LeadStateModel s) => [
  for (final t in s.tasks)
    if (leadTaskActive(t)) t,
  for (final t in s.tasks)
    if (t.state == LeadTaskState.done && leadTaskTakesMessages(t)) t,
];

/// Whether any task got past its draft: until one has, the workers' settings
/// sit on the draft cards, and after, at the top of the Tasks tab.
bool leadHasStartedTask(LeadStateModel s) =>
    s.tasks.any((t) => t.state != LeadTaskState.draft);

/// The goal the task is on now: the first active one, else the first open one.
LeadGoalModel? leadCurrentGoal(LeadTaskModel t) {
  for (final g in t.goals) {
    if (g.state == LeadGoalState.active) return g;
  }
  for (final g in t.goals) {
    if (g.state == LeadGoalState.open) return g;
  }
  return null;
}

// ---- Requests --------------------------------------------------------------

sealed class LeadOutcome {
  const LeadOutcome();
}

final class LeadOk extends LeadOutcome {
  const LeadOk(this.result);
  final Map<String, Object?> result;
}

final class LeadRefused extends LeadOutcome {
  const LeadRefused(this.code);
  final String code;
}

final class LeadUnreachable extends LeadOutcome {
  const LeadUnreachable({this.sent = false});

  /// The request went out before the answer was lost, so the action may still
  /// happen.
  final bool sent;
}

typedef LeadRequestFn = Future<LeadOutcome> Function(Map<String, Object?> action);

/// Overridable in tests. The default forwards `{kind, ...fields}` to the focused
/// project's [LeadService.request] and maps the result; null while that
/// project's session is not ready, so callers read it as unreachable.
///
/// The service is taken off the session rather than from the throwing
/// per-project façade, which would throw inside a provider whenever the
/// session is still resolving.
final leadRequestFnProvider = Provider<LeadRequestFn?>((ref) {
  final session = focusedSessionOrNull(ref);
  return session == null ? null : _requestOn(session);
});

LeadRequestFn _requestOn(ProjectSession session) {
  final service = session.leadService;
  return (action) async {
    if (session.isClosed) return const LeadUnreachable();
    final fields = {...action}..remove('kind');
    try {
      final r = await service.request(action['kind']! as String, fields);
      if (r.ok) return LeadOk(r.result ?? const {});
      return LeadRefused(r.errorCode ?? 'INTERNAL');
    } on LeadRequestTimeout {
      return const LeadUnreachable(sent: true);
    } on NotConnectedException {
      return const LeadUnreachable();
    } on SessionDownException {
      return const LeadUnreachable(sent: true);
    } catch (_) {
      return const LeadUnreachable();
    }
  };
}

/// The machine key the Lead support map is written under for the focused
/// project: [kLocalMachineKey] for a local project, else the machine uuid.
String? _focusedMachineKey(SessionTarget? target) => switch (target) {
  null => null,
  LocalProject() => kLocalMachineKey,
  RemoteProject(:final machineUuid) => machineUuid,
  RemoteTarget(:final agentDeviceId) => baseDeviceUuid(agentDeviceId),
};

/// The machine whose custom instructions the focused project's orchestrator
/// reads; null when no project is focused.
final focusedInstructionsTargetProvider = Provider<MemoryTarget?>((ref) {
  final key = _focusedMachineKey(ref.watch(selectedTargetProvider));
  if (key == null) return null;
  return MemoryTarget.machine(machineId: key == kLocalMachineKey ? null : key);
});

/// Whether the focused project's machine can run a Lead; the one app-side gate.
final focusedLeadSupportedProvider = Provider<bool>((ref) {
  final key = _focusedMachineKey(ref.watch(selectedTargetProvider));
  if (key == null) return false;
  return leadSupportedOn(ref.watch(machineLeadSupportProvider), key);
});

/// The agents the focused project's machine offers, for picking a Lead tool.
final focusedMachineAgentsProvider = Provider<List<AgentDescriptor>>((ref) {
  final key = _focusedMachineKey(ref.watch(selectedTargetProvider));
  if (key == null) return const [];
  return ref.watch(machineAgentDescriptorsProvider)[key] ?? const [];
});

/// The focused project's lead state; null while none has arrived or the
/// machine has no Lead support.
final focusedLeadStateProvider = Provider<LeadStateModel?>((ref) {
  if (!ref.watch(focusedLeadSupportedProvider)) return null;
  final entryId = ref.watch(selectedRegistrationIdProvider);
  if (entryId == null) return null;
  return ref.watch(leadStateProvider(entryId)).value;
});

/// A to-do's full task. Items are not in the frame's task list, so the
/// task providers cannot see them; the digest in the key refetches when the
/// item changes under an open review.
final leadTodoItemDetailProvider = FutureProvider.autoDispose
    .family<
      LeadTaskDetailModel?,
      ({String entryId, String taskId, String? digest})
    >((ref, key) async {
      final service = ref.read(leadServiceProvider(key.entryId));
      if (service == null) return null;
      return service.getTask(key.taskId);
    });

/// The focused project's full task (`get_task`; a draft answers locally).
final focusedLeadTaskDetailProvider = Provider.autoDispose
    .family<AsyncValue<LeadTaskDetailModel?>, String>((ref, taskId) {
      final entryId = ref.watch(selectedRegistrationIdProvider);
      if (entryId == null || !ref.watch(focusedLeadSupportedProvider)) {
        return const AsyncData(null);
      }
      final itemDigest = ref.watch(
        focusedLeadStateProvider.select((s) {
          final item = s?.todos.items.firstWhereOrNull((i) => i.id == taskId);
          return item == null ? null : (digest: item.digest);
        }),
      );
      if (itemDigest != null) {
        return ref.watch(
          leadTodoItemDetailProvider((
            entryId: entryId,
            taskId: taskId,
            digest: itemDigest.digest,
          )),
        );
      }
      return ref.watch(
        leadTaskDetailProvider((entryId: entryId, taskId: taskId)),
      );
    });

enum LeadChatMode { none, current, past }

/// The chat a fresh start replaced, while [sessionId] is the project's
/// current Lead chat and began that way.
final leadFreshFromProvider = Provider.family<String?, String>((
  ref,
  sessionId,
) {
  final lead = ref.watch(focusedLeadStateProvider.select((s) => s?.lead));
  return lead?.sessionId == sessionId ? lead?.freshFrom : null;
});

/// True while the user's compaction of [sessionId], the current Lead chat,
/// runs.
final leadCompactingProvider = Provider.family<bool, String>((ref, sessionId) {
  final lead = ref.watch(focusedLeadStateProvider.select((s) => s?.lead));
  return lead?.sessionId == sessionId && lead!.compacting;
});

/// How the transcript of [sessionId] should present: as the project's current
/// Lead chat, as a closed one, or as an ordinary session.
final leadChatModeProvider = Provider.family<LeadChatMode, String>((
  ref,
  sessionId,
) {
  if (!ref.watch(focusedLeadSupportedProvider)) return LeadChatMode.none;
  final role = ref.watch(
    freshSessionsStateProvider.select((s) {
      if (s == null) return null;
      for (final e in s.sessions) {
        if (e.id == sessionId) return e.role;
      }
      return null;
    }),
  );
  if (role == null) return LeadChatMode.none;
  final run = ref.watch(focusedLeadStateProvider)?.lead;
  if (role == 'lead' &&
      run != null &&
      run.sessionId == sessionId &&
      run.status != LeadRunStatus.closed) {
    return LeadChatMode.current;
  }
  return LeadChatMode.past;
});

// ---- Actions ---------------------------------------------------------------

enum LeadApprovalDecision {
  deny('deny'),
  approveOnce('approve_once');

  const LeadApprovalDecision(this.wire);
  final String wire;
}

/// Every user action on the Lead, encoded as its `lead:request` action. Widgets
/// call these and never the service, so a failure toasts in one place and
/// nothing here sends a request twice: the service already resends once.
class LeadActions {
  LeadActions._(this._toaster, this._request);

  /// Captures the toaster and the request function before any await, so a
  /// reply landing after the widget is gone can still toast.
  factory LeadActions.of(BuildContext context, WidgetRef ref) => LeadActions._(
    AppToaster.maybeOf(context),
    ref.read(leadRequestFnProvider),
  );

  /// For an action on any project's row, which need not be the focused one.
  static Future<LeadActions> forEntry(
    ProviderContainer container,
    AppToaster? toaster,
    String entryId,
  ) async {
    if (entryId == container.read(selectedRegistrationIdProvider)) {
      final focused = container.read(leadRequestFnProvider);
      if (focused != null) return LeadActions._(toaster, focused);
    }
    final session = await warmServiceFor(container, entryId, (s) => s);
    return LeadActions._(
      toaster,
      session == null ? null : _requestOn(session),
    );
  }

  final AppToaster? _toaster;
  final LeadRequestFn? _request;

  /// An already-answered item shows nothing: the next `lead:state` drops it.
  /// [toastOnFailure] false silences every failure, for background reads.
  /// [unanswered] is the text for a request that went out but got no answer.
  Future<LeadOutcome> send(
    Map<String, Object?> action, {
    bool toastOnFailure = true,
    String unanswered = kLeadCouldNotReach,
  }) async {
    final request = _request;
    LeadOutcome outcome;
    if (request == null) {
      outcome = const LeadUnreachable();
    } else {
      try {
        outcome = await request(action);
      } catch (_) {
        outcome = const LeadUnreachable();
      }
    }
    if (toastOnFailure) {
      switch (outcome) {
        case LeadOk():
          break;
        case LeadRefused(:final code):
          if (code != 'ALREADY_ANSWERED') _toast(leadErrorText(code));
        case LeadUnreachable(:final sent):
          _toast(sent ? unanswered : kLeadCouldNotReach);
      }
    }
    return outcome;
  }

  void _toast(String text) =>
      _toaster?.showMessage(text, kind: ToastKind.error);

  /// [seen] is the state of the folder the user was shown; the bridge refuses
  /// the removal if the folder changed since.
  Future<LeadOutcome> removeKeptCopy(
    String taskId,
    String copyId, {
    required String seen,
  }) => send({
    'kind': LeadActionKind.removeKeptCopy,
    'taskId': taskId,
    'copyId': copyId,
    'seen': seen,
  }, unanswered: kLeadRemovalUnanswered);

  /// Null when it could not be read.
  Future<List<LeadKeptCopy>?> keptCopies(String taskId) =>
      _readKeptCopies(_request, taskId);

  /// The bridge refuses [handOverSessionId] together with a [targetTaskId].
  Future<LeadOutcome> say(
    String text, {
    String? targetTaskId,
    String? handOverSessionId,
  }) => send({
    'kind': LeadActionKind.say,
    'text': text,
    'targetTaskId': ?targetTaskId,
    'handOverSessionId': ?handOverSessionId,
  });

  Future<LeadOutcome> rebindMessage(String userMessageId, String? taskId) =>
      send({
        'kind': LeadActionKind.rebindMessage,
        'userMessageId': userMessageId,
        'taskId': taskId,
      });

  /// [digest] is the fingerprint of the draft the owner looked at; the bridge
  /// refuses the start if the draft changed since.
  Future<LeadOutcome> startTask(String taskId, {String? digest}) => send({
    'kind': LeadActionKind.startTask,
    'taskId': taskId,
    'digest': ?digest,
  });

  Future<LeadOutcome> discardDraft(String taskId) =>
      send({'kind': LeadActionKind.discardDraft, 'taskId': taskId});

  Future<LeadOutcome> editDraft(
    String taskId, {
    String? title,
    List<({String goalId, String title})>? goalEdits,
    List<String>? removeGoalIds,
    String? base,
  }) => send({
    'kind': LeadActionKind.editDraft,
    'taskId': taskId,
    'title': ?title,
    if (goalEdits != null)
      'goalEdits': [
        for (final e in goalEdits) {'goalId': e.goalId, 'title': e.title},
      ],
    'removeGoalIds': ?removeGoalIds,
    'base': ?base,
  });

  /// A background read for a picker, so a failure shows in the picker itself.
  Future<LeadOutcome> listBranches() =>
      send({'kind': LeadActionKind.listBranches}, toastOnFailure: false);

  Future<LeadOutcome> addGoal(String taskId, String text) => send({
    'kind': LeadActionKind.addGoal,
    'taskId': taskId,
    'text': text,
  });

  Future<LeadOutcome> addToTask(String taskId, String text) => send({
    'kind': LeadActionKind.addToTask,
    'taskId': taskId,
    'text': text,
  });

  /// The user's words on [task]. A finished task goes through `say`: the
  /// bridge refuses `add_to_task` on it, while a message can reopen it.
  Future<LeadOutcome> messageTask(LeadTaskModel task, String text) =>
      leadTaskFinished(task)
      ? say(text, targetTaskId: task.id)
      : addToTask(task.id, text);

  Future<LeadOutcome> renameTask(String taskId, String title) => send({
    'kind': LeadActionKind.renameTask,
    'taskId': taskId,
    'title': title,
  });

  Future<LeadOutcome> moveUp(String taskId) =>
      send({'kind': LeadActionKind.moveUp, 'taskId': taskId});

  /// [waitingOn] is what the user is holding the task for. The bridge keeps at
  /// most [kLeadWaitingOnMax] characters, so a longer line is cut here rather
  /// than refused, and a blank one is left out.
  Future<LeadOutcome> pauseTask(String taskId, {String? waitingOn}) {
    final reason = leadWaitingOnText(waitingOn);
    return send({
      'kind': LeadActionKind.pauseTask,
      'taskId': taskId,
      'waitingOn': ?reason,
    });
  }

  Future<LeadOutcome> cancelWake(String taskId) =>
      send({'kind': LeadActionKind.cancelWake, 'taskId': taskId});

  /// The whole set of muted notices; an empty set unmutes both.
  Future<LeadOutcome> setQuietPushes(Set<LeadQuietPushKind> kinds) => send({
    'kind': LeadActionKind.setQuietPushes,
    'kinds': [
      for (final k in LeadQuietPushKind.values)
        if (kinds.contains(k)) k.wire,
    ],
  });

  Future<LeadOutcome> resumeTask(String taskId) =>
      send({'kind': LeadActionKind.resumeTask, 'taskId': taskId});

  Future<LeadOutcome> cancelTask(String taskId, {required bool confirmed}) =>
      send({
        'kind': LeadActionKind.cancelTask,
        'taskId': taskId,
        'confirmed': confirmed,
      });

  Future<LeadOutcome> closeTask(String taskId) =>
      send({'kind': LeadActionKind.closeTask, 'taskId': taskId});

  Future<LeadOutcome> reopenGoal(String goalId) =>
      send({'kind': LeadActionKind.reopenGoal, 'goalId': goalId});

  /// [note] is the user's reason for a deny, passed to whoever asked.
  Future<LeadOutcome> answerApproval(
    String approvalId,
    LeadApprovalDecision decision, {
    String? note,
  }) => send({
    'kind': LeadActionKind.answerApproval,
    'approvalId': approvalId,
    'decision': decision.wire,
    'note': ?note,
  });

  /// Answers a worker's question with the picked [optionIds], the owner's own
  /// [text], or both. An empty list or text is left off: the bridge refuses
  /// either one empty. [plainOptionIndex] picks one of the Lead's plain-terms
  /// options and is sent alone, since the bridge refuses it beside the others.
  Future<LeadOutcome> answerQuestion(
    String needsYouId, {
    List<String>? optionIds,
    String? text,
    int? plainOptionIndex,
  }) => send({
    'kind': LeadActionKind.answerNeedsYou,
    'needsYouId': needsYouId,
    'choice': 'answer',
    if (plainOptionIndex != null)
      'plainOptionIndex': plainOptionIndex
    else ...{
      if (optionIds != null && optionIds.isNotEmpty) 'optionIds': optionIds,
      if (text != null && text.isNotEmpty) 'text': text,
    },
  });

  Future<LeadOutcome> takeQuestion(String needsYouId) =>
      answerNeedsYou(needsYouId, 'take');

  Future<LeadOutcome> wakeLead(String needsYouId) =>
      answerNeedsYou(needsYouId, 'wake_lead');

  /// Answers the Lead's own question card: each answer is exactly one of an
  /// option id or the owner's words.
  Future<LeadOutcome> answerLeadQuestion(
    String needsYouId,
    List<({String questionId, String? optionId, String? text})> answers,
  ) => send({
    'kind': LeadActionKind.answerNeedsYou,
    'needsYouId': needsYouId,
    'choice': 'answer',
    'answers': _answersWire(answers),
  });

  /// [choice] is the wire choice for the item's kind.
  Future<LeadOutcome> answerNeedsYou(String needsYouId, String choice) => send({
    'kind': LeadActionKind.answerNeedsYou,
    'needsYouId': needsYouId,
    'choice': choice,
  });

  Future<LeadOutcome> dropGoal(String goalId) =>
      send({'kind': LeadActionKind.dropGoal, 'goalId': goalId});

  Future<LeadOutcome> stepIn(String sessionId) =>
      send({'kind': LeadActionKind.stepIn, 'sessionId': sessionId});

  Future<LeadOutcome> returnToLead(String sessionId) =>
      send({'kind': LeadActionKind.returnToLead, 'sessionId': sessionId});

  /// Gives a handed-over session back to the user.
  Future<LeadOutcome> takeBack(String sessionId) =>
      send({'kind': LeadActionKind.takeBack, 'sessionId': sessionId});

  /// Skips the wait for the open turn, and tries again after a failure.
  Future<LeadOutcome> handOverNow(String taskId) =>
      send({'kind': LeadActionKind.handOverNow, 'taskId': taskId});

  Future<LeadOutcome> cancelHandOver(String taskId) =>
      send({'kind': LeadActionKind.cancelHandOver, 'taskId': taskId});

  Future<LeadOutcome> resetStore() =>
      send({'kind': LeadActionKind.resetStore});

  Future<LeadOutcome> undoSafeguard(String safeguardId) => send({
    'kind': LeadActionKind.undoSafeguard,
    'safeguardId': safeguardId,
  });

  Future<LeadOutcome> undoDecision(String decisionId) =>
      send({'kind': LeadActionKind.undoDecision, 'decisionId': decisionId});

  Future<LeadOutcome> setDecisionScope(
    String decisionId,
    String scope, {
    String? taskId,
  }) => send({
    'kind': LeadActionKind.setDecisionScope,
    'decisionId': decisionId,
    'scope': scope,
    'taskId': ?taskId,
  });

  Future<LeadOutcome> notThis(String userMessageId) => send({
    'kind': LeadActionKind.notThis,
    'userMessageId': userMessageId,
  });

  Future<LeadOutcome> makeTaskFrom(String userMessageId) => send({
    'kind': LeadActionKind.makeTaskFrom,
    'userMessageId': userMessageId,
  });

  /// An empty [answers] is left off: the bridge refuses an empty list.
  /// Each answer names the question row it answers: every row numbers its
  /// questions from `q1`, so the question id alone is ambiguous.
  Future<LeadOutcome> confirmPlan(
    String planId,
    List<
      ({String questionId, String? optionId, String? text, String needsYouId})
    >?
    answers,
  ) => send({
    'kind': LeadActionKind.confirmPlan,
    'planId': planId,
    if (answers != null && answers.isNotEmpty)
      'answers': [
        for (final a in answers)
          {
            'questionId': a.questionId,
            'needsYouId': a.needsYouId,
            if (a.optionId != null) 'optionId': a.optionId else 'text': a.text,
          },
      ],
  });

  /// A background read: the plan card shows its own failure.
  Future<LeadOutcome> getPlan(String planId) => send({
    'kind': LeadActionKind.getPlan,
    'planId': planId,
  }, toastOnFailure: false);

  Future<LeadOutcome> todoMove(String taskId, int toPosition) => send({
    'kind': LeadActionKind.todoMove,
    'taskId': taskId,
    'toPosition': toPosition,
  });

  Future<LeadOutcome> todoDrop(String taskId) =>
      send({'kind': LeadActionKind.todoDrop, 'taskId': taskId});

  Future<LeadOutcome> todoOk(String taskId, {String? digest}) => send({
    'kind': LeadActionKind.todoOk,
    'taskId': taskId,
    'digest': ?digest,
  });

  Future<LeadOutcome> todoKeep(String taskId) =>
      send({'kind': LeadActionKind.todoKeep, 'taskId': taskId});

  Future<LeadOutcome> suggestionAdd(String taskId) =>
      send({'kind': LeadActionKind.suggestionAdd, 'taskId': taskId});

  Future<LeadOutcome> suggestionDismiss(String taskId) =>
      send({'kind': LeadActionKind.suggestionDismiss, 'taskId': taskId});

  Future<LeadOutcome> setKeepGoing(bool on) =>
      send({'kind': LeadActionKind.setKeepGoing, 'on': on});

  Future<LeadOutcome> nextUpNotNow(String changeSetId) => send({
    'kind': LeadActionKind.nextUpNotNow,
    'changeSetId': changeSetId,
  });

  Future<LeadOutcome> setWorkerMode(LeadWorkerMode mode) =>
      send({'kind': LeadActionKind.setWorkerMode, 'mode': mode.wire});

  /// The key is sent even for [LeadCleanupAfter.never]: the bridge's action is
  /// strict and reads a missing `days` as malformed, not as never.
  Future<LeadOutcome> setCleanupAfter(LeadCleanupAfter after) =>
      send({'kind': LeadActionKind.setCleanupAfter, 'days': after.days});

  Future<LeadOutcome> switchTool(String tool) =>
      send({'kind': LeadActionKind.switchTool, 'tool': tool});

  Future<LeadOutcome> compactLead() =>
      send({'kind': LeadActionKind.compactLead});

  Future<LeadOutcome> startFresh() =>
      send({'kind': LeadActionKind.startFresh});

  Future<LeadOutcome> setConcurrency(int n) =>
      send({'kind': LeadActionKind.setConcurrency, 'concurrency': n});
}

List<Map<String, Object?>> _answersWire(
  List<({String questionId, String? optionId, String? text})> answers,
) => [
  for (final a in answers)
    {
      'questionId': a.questionId,
      if (a.optionId != null) 'optionId': a.optionId else 'text': a.text,
    },
];

// ---- Reads -----------------------------------------------------------------

/// Why closing leaves a copy whole, from `close_preview`'s `kept`.
enum LeadCopyKeptReason {
  uncommitted,
  noBranch,
  unowned,
  unknown;

  static LeadCopyKeptReason fromWire(Object? s) => switch (s) {
    'uncommitted' => uncommitted,
    'no_branch' => noBranch,
    'unowned' => unowned,
    _ => unknown,
  };
}

enum LeadCloseAskKind {
  question,
  approval,
  message;

  /// An unknown kind reads as a question: whatever it is, closing drops it.
  static LeadCloseAskKind fromWire(Object? s) =>
      values.firstWhereOrNull((v) => v.name == s) ?? question;
}

/// Something open on a task that closing it would drop unanswered.
typedef LeadCloseAsk = ({LeadCloseAskKind kind, String text});

class LeadClosePreviewView {
  const LeadClosePreviewView({
    required this.removable,
    this.branchesKept = const [],
    this.kept = const [],
    this.asks,
  });

  /// Copies whose folders go.
  final int removable;

  /// Branches left behind by the copies that go.
  final List<String> branchesKept;

  /// Copies left whole.
  final List<({String branch, LeadCopyKeptReason reason})> kept;

  /// Null when the bridge is too old to say; see [leadCloseAsksFromState].
  final List<LeadCloseAsk>? asks;

  int keptFor(LeadCopyKeptReason reason) =>
      kept.where((k) => k.reason == reason).length;
}

typedef LeadClosePreviewKey = ({String taskId, String sig});

/// The key [leadClosePreviewProvider] is asked under. It holds what the answer
/// depends on, so a new agent, question, approval or message asks again: a
/// preview read before a question arrived would close the task over it.
LeadClosePreviewKey leadClosePreviewKey(LeadStateModel s, String taskId) {
  final parts = [
    for (final w in s.workers)
      if (w.taskId == taskId) 'w:${w.sessionId}',
    for (final a in s.approvals)
      if (a.taskId == taskId && a.state == LeadApprovalState.open) 'a:${a.id}',
    for (final n in s.needsYou)
      if (n.taskId == taskId && n.resolvedAt == null) 'n:${n.id}',
    for (final m in s.userMessages)
      if (m.taskId == taskId || m.alsoTaskIds.contains(taskId))
        'm:${m.id}:${m.triage != null}',
  ]..sort();
  return (taskId: taskId, sig: parts.join(','));
}

/// The needs-you item's card title, for a line that has no question or command
/// to quote.
String leadNeedsYouTitle(LeadNeedsYouModel n, LeadTaskModel task) {
  final goalTitle = task.goals
      .where((g) => g.id == n.goalId)
      .map((g) => g.title)
      .firstOrNull;
  return switch (n.kind) {
    LeadNeedsYouKind.workerExited => leadWorkerStoppedTitle(
      goalTitle ?? task.title,
    ),
    LeadNeedsYouKind.noProof => kLeadNoProofTitle,
    LeadNeedsYouKind.leadStopped => kLeadStoppedTitle,
    LeadNeedsYouKind.cancelConfirm => leadCancelConfirmTitle(task.title),
    LeadNeedsYouKind.cleanupHeld => leadCleanupHeldTitle(task.title),
    LeadNeedsYouKind.approval ||
    LeadNeedsYouKind.unknown => kLeadApprovalDefaultQuestion,
    LeadNeedsYouKind.workerQuestion =>
      n.plain != null ? kLeadPlainQuestionRowTitle : kLeadQuestionRowTitle,
    LeadNeedsYouKind.leadQuestion => kLeadAskRowTitle,
    // A lead outage has no task, so no task row ever shows it.
    LeadNeedsYouKind.leadUnavailable => leadUnavailableTitle(null),
    LeadNeedsYouKind.workerFailed => leadWorkerFailedTitle(
      switch (n.detail['agent']) {
        final String a when a.isNotEmpty => a,
        _ => kLeadAnAgent,
      },
      switch (n.detail['reason']) {
        final String r => r,
        _ => null,
      },
    ),
  };
}

/// What is open on [taskId] as the state frame shows it, for a bridge whose
/// preview does not say. A held cleanup is left out because closing is what
/// finishes it, and an approval row because the approval itself is listed.
List<LeadCloseAsk> leadCloseAsksFromState(LeadStateModel s, String taskId) => [
  for (final n in s.needsYou)
    if (n.taskId == taskId &&
        n.resolvedAt == null &&
        n.kind != LeadNeedsYouKind.cleanupHeld &&
        n.kind != LeadNeedsYouKind.approval)
      for (final text in _askTexts(s, n))
        (kind: LeadCloseAskKind.question, text: _oneLine(text)),
  for (final a in s.approvals)
    if (a.taskId == taskId && a.state == LeadApprovalState.open)
      (kind: LeadCloseAskKind.approval, text: _oneLine(a.command)),
];

List<String> _askTexts(LeadStateModel s, LeadNeedsYouModel n) {
  final prompt = n.plain?.prompt ?? n.question?.prompt;
  if (prompt != null) return [prompt];
  final asked = n.ask?.questions ?? const [];
  if (asked.isNotEmpty) return [for (final q in asked) q.text];
  final task = s.taskById(n.taskId!);
  return [if (task != null) leadNeedsYouTitle(n, task)];
}

String _oneLine(String text) =>
    leadCut(text.replaceAll(RegExp(r'\s+'), ' ').trim(), 200);

/// What closing [taskId] would drop, asked at the moment the user presses the
/// button: a preview still loading is waited for, and one that failed is asked
/// once more before the frame's own view stands in for it. `preview` is null
/// when both failed.
Future<({List<LeadCloseAsk> asks, LeadClosePreviewView? preview})>
leadCloseAsks(
  ProviderContainer c,
  LeadStateModel s,
  String taskId,
) async {
  final provider = leadClosePreviewProvider(leadClosePreviewKey(s, taskId));
  // Held so an auto-disposed preview survives the wait when no widget shows it.
  final hold = c.listen(provider, (_, _) {});
  try {
    var preview = await c.read(provider.future);
    if (preview == null) {
      c.invalidate(provider);
      preview = await c.read(provider.future);
    }
    return (
      asks: preview?.asks ?? leadCloseAsksFromState(s, taskId),
      preview: preview,
    );
  } finally {
    hold.close();
  }
}

/// [asks] as the dialog lists them: one sentence per kind, then its quotes.
List<({String intro, List<String> quotes})> leadCloseAskGroups(
  String title,
  List<LeadCloseAsk> asks,
) {
  final out = <({String intro, List<String> quotes})>[];
  for (final kind in LeadCloseAskKind.values) {
    final quotes = [
      for (final a in asks)
        if (a.kind == kind) leadQuoted(a.text),
    ];
    if (quotes.isEmpty) continue;
    out.add((
      intro: switch (kind) {
        LeadCloseAskKind.question => leadAskQuestions(title, quotes.length),
        LeadCloseAskKind.approval => leadAskApprovals(title),
        LeadCloseAskKind.message => leadAskMessages(title, quotes.length),
      },
      quotes: quotes,
    ));
  }
  return out;
}

/// The dialog's line on where the work stays; null when no branch does.
String? leadCloseAskBranchLine(
  LeadStateModel s,
  LeadTaskModel task,
  LeadClosePreviewView? p,
) {
  final branches = {
    ...?p?.branchesKept,
    for (final k in p?.kept ?? const <({String branch, LeadCopyKeptReason reason})>[])
      k.branch,
  }.where((b) => b.isNotEmpty).toList();
  if (branches.isEmpty) return null;
  // The bridge also keeps a branch without checking whether it is merged: one
  // the user asked for, one whose copy stays, and one that another task builds
  // on. The frame does not say what a started task is based on, so any other
  // task may be that one.
  final unmerged =
      p!.kept.isEmpty &&
      task.newBranch == null &&
      task.pr == null &&
      !task.merged &&
      s.todos.items.isEmpty &&
      s.tasks.every((t) => t.id == task.id);
  return leadBranchStays(branches, unmerged: unmerged);
}

/// The label of the button that closes a finished task. A cancelled one has
/// nothing to mark done, so it says what the press does; until the preview
/// answers, that is the more serious of the two.
String leadCloseLabel(LeadTaskModel task, LeadClosePreviewView? preview) {
  if (task.state != LeadTaskState.cancelled) return kLeadMarkDone;
  final removes = preview == null
      ? !task.noBranch && task.handOver == null
      : preview.removable > 0;
  return removes ? kLeadRemoveCopy : kLeadRemoveFromList;
}

/// The text over that button; null when closing deletes nothing.
String? leadClosePreviewText(LeadTaskModel task, LeadClosePreviewView p) =>
    leadDeletionText(
      action: leadCloseLabel(task, p),
      removable: p.removable,
      branchesKept: p.branchesKept.length,
      uncommitted: p.keptFor(LeadCopyKeptReason.uncommitted),
      notOnBranch: p.keptFor(LeadCopyKeptReason.noBranch),
    );

/// The sentence on when the bridge closes [task] by itself; null when it will not,
/// or when that would change nothing the user can see.
String? leadClosesLine(
  LeadTaskModel task,
  LeadClosePreviewView? preview,
  DateTime now,
) {
  final at = task.closesAt;
  if (at == null) return null;
  final day = leadCloseDay(leadTime(at), now);
  if (task.state != LeadTaskState.cancelled) {
    return '${leadMarkedDoneAfter(day)}.';
  }
  return (preview?.removable ?? 0) > 0 ? '${leadCopyRemovedAfter(day)}.' : null;
}

/// `close_preview`, keyed by [leadClosePreviewKey].
final leadClosePreviewProvider = FutureProvider.autoDispose
    .family<LeadClosePreviewView?, LeadClosePreviewKey>((
      ref,
      key,
    ) async {
      final request = ref.watch(leadRequestFnProvider);
      if (request == null) return null;
      final outcome = await leadRequestQuietly(
        request,
        {'kind': LeadActionKind.closePreview, 'taskId': key.taskId},
      );
      if (outcome is! LeadOk) return null;
      final removable = outcome.result['removable'];
      final kept = outcome.result['kept'];
      final branchesKept = outcome.result['branchesKept'];
      final asks = outcome.result['asks'];
      if (removable is! num) return null;
      return LeadClosePreviewView(
        removable: removable.toInt(),
        branchesKept: [
          if (branchesKept is List)
            for (final b in branchesKept)
              if (b is String) b,
        ],
        kept: [
          if (kept is List)
            for (final k in kept)
              if (k is Map && k['branch'] is String)
                (
                  branch: k['branch'] as String,
                  reason: LeadCopyKeptReason.fromWire(k['reason']),
                ),
        ],
        asks: asks is! List
            ? null
            : [
                for (final a in asks)
                  if (a is Map && a['text'] is String)
                    (
                      kind: LeadCloseAskKind.fromWire(a['kind']),
                      text: a['text'] as String,
                    ),
              ],
      );
    });

/// `list_kept_copies`. Null when it could not be read, which an older bridge
/// also is; an empty list means no copy is left.
final leadKeptCopiesProvider = FutureProvider.autoDispose
    .family<List<LeadKeptCopy>?, String>(
      (ref, taskId) =>
          _readKeptCopies(ref.watch(leadRequestFnProvider), taskId),
    );

Future<List<LeadKeptCopy>?> _readKeptCopies(
  LeadRequestFn? request,
  String taskId,
) async {
  if (request == null) return null;
  final outcome = await leadRequestQuietly(request, {
    'kind': LeadActionKind.listKeptCopies,
    'taskId': taskId,
  });
  if (outcome is! LeadOk) return null;
  return LeadKeptCopies.fromJson(
    Map<String, dynamic>.from(outcome.result),
  )?.copies;
}

/// [request], with a thrown failure answered as [LeadUnreachable].
Future<LeadOutcome> leadRequestQuietly(
  LeadRequestFn request,
  Map<String, Object?> action,
) async {
  try {
    return await request(action);
  } catch (_) {
    return const LeadUnreachable();
  }
}

/// What to tell the user when a read ended in [outcome] instead of its content.
String leadOutcomeErrorText(LeadOutcome? outcome) => switch (outcome) {
  LeadRefused(:final code) => leadErrorText(code),
  _ => kLeadCouldNotReach,
};

// ---- UI selection state ----------------------------------------------------

/// A plan card's items (`get_plan`, which answers `{plan}`). Plans never change
/// once written, so a plan that loaded is kept; a failed read is not, so the
/// card asks again the next time it shows.
final leadPlanProvider = FutureProvider.autoDispose
    .family<LeadPlanModel?, String>((ref, planId) async {
      final request = ref.watch(leadRequestFnProvider);
      if (request == null) return null;
      final keep = ref.keepAlive();
      final outcome = await leadRequestQuietly(request, {
        'kind': LeadActionKind.getPlan,
        'planId': planId,
      });
      final json = outcome is LeadOk ? outcome.result['plan'] : null;
      final plan = json is Map
          ? LeadPlanModel.fromJson(Map<String, dynamic>.from(json))
          : null;
      if (plan == null) keep.close();
      return plan;
    });

/// Set by "Answer it"; the Lead chat scrolls the pinned card into view, then
/// clears it.
final leadRevealApprovalProvider =
    NotifierProvider<ValueController<String?>, String?>(
      () => ValueController(null),
    );

/// An approval's card in the pinned stack.
String leadApprovalCardId(String approvalId) => 'approval:$approvalId';

/// Entry ids of the pinned cards the stack held when the user folded it (the
/// stack's own ids: `approval:<id>`, `needs_you:<id>`). The stack is folded
/// while any of them is still pinned, so once every one has resolved the next
/// batch arrives unfolded with nothing to reset, whether or not a Lead chat
/// was on screen. A card that arrives while folded does not open it. One set
/// serves every Lead chat, so change it only through [leadFold] and
/// [leadUnfold], which touch the given chat's own ids and leave another
/// project's fold alone.
final leadNeedsYouFoldedProvider =
    NotifierProvider<ValueController<Set<String>>, Set<String>>(
      () => ValueController(const <String>{}),
    );

/// Entry ids of the cards the pinned stack shows for [s].
Set<String> leadPinnedIds(LeadStateModel s) => {
  for (final a in s.approvals)
    if (leadApprovalPinned(s, a)) leadApprovalCardId(a.id),
  for (final n in s.needsYou)
    if (leadNeedsYouPinned(n)) 'needs_you:${n.id}',
};

/// Whether the stack is folded: some card that was pinned at the fold is still
/// pinned.
bool leadNeedsYouFolded(Set<String> foldedIds, LeadStateModel s) =>
    foldedIds.isNotEmpty && leadPinnedIds(s).any(foldedIds.contains);

Set<String> leadFoldIds(Set<String> foldedIds, LeadStateModel s) => {
  ...foldedIds,
  ...leadPinnedIds(s),
};

Set<String> leadUnfoldIds(Set<String> foldedIds, LeadStateModel s) =>
    foldedIds.difference(leadPinnedIds(s));

void leadFold(ProviderContainer c, LeadStateModel s) => c
    .read(leadNeedsYouFoldedProvider.notifier)
    .set(leadFoldIds(c.read(leadNeedsYouFoldedProvider), s));

void leadUnfold(ProviderContainer c, LeadStateModel s) => c
    .read(leadNeedsYouFoldedProvider.notifier)
    .set(leadUnfoldIds(c.read(leadNeedsYouFoldedProvider), s));

/// The composer's target chip, per Lead chat (keyed by session id). A card's
/// "Reply" and the `#` picker set it.
final leadComposerTargetProvider =
    NotifierProvider.family<ValueController<String?>, String?, String>(
      (sessionId) => ValueController<String?>(null),
    );

/// Client-only navigation to a worker session's transcript.
void openLeadWorkerSession(WidgetRef ref, String sessionId) {
  final container = ref.container;
  if (!focusSessionInFocusedProject(container, sessionId)) return;
  container
      .read(workbenchSurfaceProvider.notifier)
      .set(WorkbenchSurface.workspace);
  container
      .read(navControllerProvider.notifier)
      .commit(
        NavLocation(
          target: container.read(selectedTargetProvider),
          surface: WorkbenchSurface.workspace,
          sessionId: sessionId,
        ),
      );
  // A phone on the Tasks tab has the transcript a page away.
  requestAgentPage(container);
}

// ---- View lease ------------------------------------------------------------

/// Tells the bridge a Lead view is on screen so pushes stay quiet. The 60 s
/// refresh lives in the service; this only signals.
class LeadViewLease extends ConsumerStatefulWidget {
  const LeadViewLease({super.key, this.view, required this.child});

  /// The workspace tab [child] is on, or null for the chat.
  final WorkspaceView? view;

  final Widget child;

  @override
  ConsumerState<LeadViewLease> createState() => _LeadViewLeaseState();
}

class _LeadViewLeaseState extends ConsumerState<LeadViewLease>
    with WidgetsBindingObserver {
  LeadService? _service;
  bool _resumed = true;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  /// Holds the lease on [service] while [visible]; moving to another service
  /// (a session replaced under a steady focus) releases the old one first.
  void _apply(LeadService? service, {required bool visible}) {
    if (!identical(service, _service)) {
      _service?.setViewVisible(false, holder: this);
    }
    _service = service;
    service?.setViewVisible(visible, holder: this);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    switch (state) {
      case AppLifecycleState.resumed:
        _resumed = true;
        setState(() {});
      case AppLifecycleState.paused || AppLifecycleState.hidden:
        _resumed = false;
        _service?.setViewVisible(false, holder: this);
      case AppLifecycleState.inactive || AppLifecycleState.detached:
        break;
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    // The service captured while visible, not a fresh lookup: focus may have
    // moved to another project since, and its lease is not ours to drop.
    _service?.setViewVisible(false, holder: this);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // Watched rather than looked up once: the focused session can still be
    // resolving at mount, or be replaced by a host restart, and the chat must
    // hold the lease on whichever service is current. A chat that is mounted
    // but not on screen (the phone's other page) holds none.
    final id = ref.watch(selectedRegistrationIdProvider);
    final service = id == null
        ? null
        : ref.watch(projectSessionProvider(id)).value?.leadService;
    final view = widget.view;
    final shown = view == null
        ? ref.watch(agentSurfaceVisibleProvider)
        : ref.watch(visibleWorkspaceViewProvider) == view;
    final visible = _resumed && shown;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _apply(service, visible: visible);
    });
    return widget.child;
  }
}

/// Whether the layout is the phone's.
bool leadIsPhone(BuildContext c) =>
    MediaQuery.sizeOf(c).width < kCompactBreakpoint;
