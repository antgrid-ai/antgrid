import 'dart:async';

import 'package:uuid/uuid.dart';

import '../models/ab_message.dart';
import '../models/lead_messages.dart';
import '../models/lead_state.dart';
import '../project/inbound_frame.dart';
import '../project/project_session.dart';
import 'pending_reply.dart';
import 'remote_call.dart';

/// Per attempt, counted from the moment the send is accepted: a request is
/// sent once more with the same id before it fails.
const Duration kLeadRequestTimeout = Duration(seconds: 15);

/// Re-asserts the view lease well inside the bridge's 90 s expiry.
const Duration kLeadViewRefresh = Duration(seconds: 60);

/// Thrown by [LeadService.request] when no `lead:result` arrives after the retry.
class LeadRequestTimeout implements Exception {
  const LeadRequestTimeout();

  @override
  String toString() => 'The orchestrator did not answer in time.';
}

/// Marks the first attempt's silence so the retry runs; never escapes the service.
class _LeadAttemptTimeout implements Exception {
  const _LeadAttemptTimeout();
}

/// The `lead:request` action kinds. Hand-mirrored from the bridge's
/// `LeadActionSchema`; lead_service_test.dart scrapes the TS union and fails on
/// drift.
abstract final class LeadActionKind {
  static const open = 'open';
  static const close = 'close';
  static const pauseLead = 'pause_lead';
  static const resumeLead = 'resume_lead';
  static const stopAll = 'stop_all';
  static const restartLead = 'restart_lead';
  static const setConcurrency = 'set_concurrency';
  static const say = 'say';
  static const rebindMessage = 'rebind_message';
  static const startTask = 'start_task';
  static const discardDraft = 'discard_draft';
  static const editDraft = 'edit_draft';
  static const listBranches = 'list_branches';
  static const addGoal = 'add_goal';
  static const addToTask = 'add_to_task';
  static const renameTask = 'rename_task';
  static const moveUp = 'move_up';
  static const pauseTask = 'pause_task';
  static const resumeTask = 'resume_task';
  static const cancelTask = 'cancel_task';
  static const closeTask = 'close_task';
  static const closePreview = 'close_preview';
  static const listDone = 'list_done';
  static const listKeptCopies = 'list_kept_copies';
  static const removeKeptCopy = 'remove_kept_copy';
  static const reopenGoal = 'reopen_goal';
  static const answerApproval = 'answer_approval';
  static const answerNeedsYou = 'answer_needs_you';
  static const dropGoal = 'drop_goal';
  static const stepIn = 'step_in';
  static const returnToLead = 'return_to_lead';
  static const takeBack = 'take_back';
  static const handOverNow = 'hand_over_now';
  static const cancelHandOver = 'cancel_hand_over';
  static const view = 'view';
  static const getTask = 'get_task';
  static const undoSafeguard = 'undo_safeguard';
  static const resetStore = 'reset_store';
  static const undoDecision = 'undo_decision';
  static const setDecisionScope = 'set_decision_scope';
  static const notThis = 'not_this';
  static const makeTaskFrom = 'make_task_from';
  static const confirmPlan = 'confirm_plan';
  static const getPlan = 'get_plan';
  static const todoMove = 'todo_move';
  static const todoDrop = 'todo_drop';
  static const todoOk = 'todo_ok';
  static const todoKeep = 'todo_keep';
  static const suggestionAdd = 'suggestion_add';
  static const suggestionDismiss = 'suggestion_dismiss';
  static const setKeepGoing = 'set_keep_going';
  static const nextUpNotNow = 'next_up_not_now';
  static const setWorkerMode = 'set_worker_mode';
  static const setCleanupAfter = 'set_cleanup_after';
  static const cancelWake = 'cancel_wake';
  static const setQuietPushes = 'set_quiet_pushes';
  static const getEvidence = 'get_evidence';
  static const getAnswer = 'get_answer';
  static const getChanges = 'get_changes';
  static const getChangeDiff = 'get_change_diff';
  static const switchTool = 'switch_tool';
  static const compactLead = 'compact_lead';
  static const startFresh = 'start_fresh';

  static const all = <String>{
    open,
    close,
    pauseLead,
    resumeLead,
    stopAll,
    restartLead,
    setConcurrency,
    say,
    rebindMessage,
    startTask,
    discardDraft,
    editDraft,
    listBranches,
    addGoal,
    addToTask,
    renameTask,
    moveUp,
    pauseTask,
    resumeTask,
    cancelTask,
    closeTask,
    closePreview,
    listKeptCopies,
    removeKeptCopy,
    listDone,
    reopenGoal,
    answerApproval,
    answerNeedsYou,
    dropGoal,
    stepIn,
    returnToLead,
    takeBack,
    handOverNow,
    cancelHandOver,
    view,
    getTask,
    undoSafeguard,
    resetStore,
    undoDecision,
    setDecisionScope,
    notThis,
    makeTaskFrom,
    confirmPlan,
    getPlan,
    todoMove,
    todoDrop,
    todoOk,
    todoKeep,
    suggestionAdd,
    suggestionDismiss,
    setKeepGoing,
    nextUpNotNow,
    setWorkerMode,
    setCleanupAfter,
    cancelWake,
    setQuietPushes,
    getEvidence,
    getAnswer,
    getChanges,
    getChangeDiff,
    switchTool,
    compactLead,
    startFresh,
  };
}

/// One project's Lead: the latest full `lead:state`, one-off notices, and
/// request/result correlation.
class LeadService {
  LeadService.fromSession(this.session) {
    _sub = session.statusStream.listen(_onStatus);
    // A lease sent while the link was down never left, and the refresh timer
    // would not re-assert it for up to a minute.
    _upSub = session.upChanges.listen((up) {
      if (up && viewVisible && !_disposed) _sendView(true);
    });
  }

  final ProjectSession session;
  late final StreamSubscription<InboundFrame> _sub;
  late final StreamSubscription<bool> _upSub;

  final _stateCtrl = StreamController<LeadStateModel>.broadcast();
  final _noticeCtrl = StreamController<LeadNotice>.broadcast();
  final Map<String, PendingReply<LeadResultMessage>> _pending = {};
  LeadStateModel? _state;
  final Set<Object?> _viewHolders = {};
  Timer? _viewTimer;
  bool _disposed = false;

  LeadStateModel? get currentState => _state;

  /// Each event is a full replacement of the last.
  Stream<LeadStateModel> get stateStream => _stateCtrl.stream;

  /// Never replayed: a notice is a moment, not state.
  Stream<LeadNotice> get noticeStream => _noticeCtrl.stream;

  bool get viewVisible => _viewHolders.isNotEmpty;

  void _onStatus(InboundFrame f) {
    if (_disposed) return;
    switch (f.parsed) {
      case LeadStateMessage m:
        _state = m.state;
        _stateCtrl.add(m.state);
      case LeadNoticeMessage m:
        _noticeCtrl.add(m.notice);
      case LeadResultMessage m:
        // An unknown id is a late reply to a call that already failed.
        _pending.remove(m.requestId)?.complete(m);
      default:
        break;
    }
  }

  /// Sends one `lead:request` and awaits its `lead:result`. A request that
  /// cannot be sent fails at once with [NotConnectedException], after waiting
  /// up to [kUserActionConnectWait] for the machine to connect. A sent first
  /// attempt that goes unanswered is resent once with the same id, which the
  /// bridge answers from its replay cache rather than running a
  /// non-idempotent action twice. The stream is never reset on a timeout.
  Future<LeadResultMessage> request(
    String kind, [
    Map<String, Object?> fields = const {},
  ]) => _request(kind, fields, connectWait: kUserActionConnectWait);

  Future<LeadResultMessage> _request(
    String kind,
    Map<String, Object?> fields, {
    Duration? connectWait,
  }) async {
    if (_disposed) throw StateError('LeadService disposed');
    final requestId = const Uuid().v4();
    final frame = createAbMessage('lead:request', {
      'requestId': requestId,
      'action': {'kind': kind, ...fields},
    });

    Future<RemoteResult<LeadResultMessage>> attempt(
      Object Function() timeoutError,
    ) {
      PendingReply<LeadResultMessage>? mine;
      return RemoteCall(session).message<LeadResultMessage>(
        message: frame,
        register: (reply) {
          mine = reply;
          _pending[requestId] = reply;
        },
        deadline: kLeadRequestTimeout,
        connectWait: connectWait,
        // Identity, not presence: attempt 1 abandoning must not drop attempt 2.
        onAbandon: () {
          if (identical(_pending[requestId], mine)) _pending.remove(requestId);
        },
        timeoutError: timeoutError,
      );
    }

    final first = await attempt(() => const _LeadAttemptTimeout());
    if (first is! RemoteNoAnswer<LeadResultMessage>) {
      return first.valueOrThrow();
    }
    if (_disposed) throw const SessionDownException();
    final second = await attempt(() => const LeadRequestTimeout());
    // The first attempt went out, so a retry that cannot be sent still leaves
    // the outcome unknown: no answer, not "never sent".
    if (second is RemoteNotSent<LeadResultMessage>) {
      throw const LeadRequestTimeout();
    }
    return second.valueOrThrow();
  }

  /// `get_task`; null when the result is not ok or does not parse.
  Future<LeadTaskDetailModel?> getTask(String taskId) async {
    final r = await request(LeadActionKind.getTask, {'taskId': taskId});
    final body = r.result;
    if (!r.ok || body == null) return null;
    return LeadTaskDetailModel.fromJson(body);
  }

  /// Counted per [holder]: the chat and the Tasks tab each hold it, and a phone
  /// swiping between them disposes one after the other took it.
  void setViewVisible(bool visible, {Object? holder}) {
    final before = viewVisible;
    if (visible) {
      _viewHolders.add(holder);
    } else {
      _viewHolders.remove(holder);
    }
    if (_disposed || viewVisible == before) return;
    _sendView(viewVisible);
    _viewTimer?.cancel();
    _viewTimer = null;
    if (viewVisible) {
      _viewTimer = Timer.periodic(kLeadViewRefresh, (_) => _sendView(true));
    }
  }

  /// Automatic, so it never waits for a connection: a lease that cannot be
  /// sent is re-sent when the session comes back up.
  void _sendView(bool visible) {
    unawaited(
      _request(
        LeadActionKind.view,
        {'visible': visible},
      ).then((_) {}, onError: (Object _) {}),
    );
  }

  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    _viewTimer?.cancel();
    _viewTimer = null;
    await _sub.cancel();
    await _upSub.cancel();
    // No `view {visible:false}`: the lease lapses on its own, and a send during
    // teardown can throw.
    final pending = _pending.values.toList();
    _pending.clear();
    for (final p in pending) {
      p.fail(const SessionDownException());
    }
    await _stateCtrl.close();
    await _noticeCtrl.close();
  }
}
