import 'dart:async';

import 'package:antgrid_relay_client/antgrid_relay_client.dart' show SendOutcome;
import 'package:uuid/uuid.dart';

import '../models/session_entry.dart';
import '../models/ab_message.dart';
import '../project/inbound_frame.dart';
import '../project/project_session.dart';
import '../storage/cached_sessions_store.dart';
import 'pending_reply.dart';
import 'opening_starts.dart';
import 'remote_call.dart';
import 'session_delete_policy.dart';

export 'session_delete_policy.dart' show SessionDeleteAck;

/// Reply timeout for any pending `session:*` request. The agent should answer
/// within milliseconds locally and ≤1 RTT over the relay; 15s is comfortably
/// past either case while still bounding the UI hang if a frame is dropped.
const _kPendingReplyTimeout = Duration(seconds: 15);

/// `session:set-mode` waits out the old runtime's teardown before it can answer,
/// so it must outlast the bridge's own bound (`TEARDOWN_TIMEOUT_MS`, 15s, in
/// `bridge/src/session-manager.ts`) — keep this strictly greater than that, or
/// the client gives up first and the bridge's `ok:false` (and the reason with
/// it) is never observed, while a teardown landing just under the bound reports
/// a failure that did not happen.
const _kModeReplyTimeout = Duration(seconds: 25);

/// `session:restart` waits out the same teardown as set-mode and then the
/// relaunch, so it must stay strictly above the bridge's `TEARDOWN_TIMEOUT_MS`
/// (15s) with room for the start.
const _kRestartReplyTimeout = Duration(seconds: 30);

/// `session:fork` stages the source agent's transcript before it answers, and a
/// long conversation makes that the slow part. Keep this strictly greater than
/// the bridge's staging bound (`HANDOFF_STAGE_DEADLINE_MS`, 60s) plus worktree
/// creation, or the client gives up on a fork the bridge is still about to
/// complete. A lapse means the outcome is unknown, never that the fork failed.
const _kForkReplyTimeout = Duration(seconds: 90);

/// What to tell the user when an action never left this device. [machine] is
/// read before any await, as the focused machine can change while one runs.
String sessionNotSentCopy(String? machine) =>
    "Not sent — ${machine ?? 'the machine'} isn't connected.";

/// What to tell the user when an action found no live connection to the
/// session's project to send it on.
const String kProjectNotConnectedCopy =
    "This project isn't connected right now. Try again in a moment.";

/// What a `session:setup` request asks of an isolated session's provisioning
/// run: [skip] releases the queued agent start and leaves setup running,
/// [cancel] kills the run, [rerun] starts a fresh one from a finished state.
///
/// A closed enum here, unlike the bridge-owned vocabularies decoded onto
/// [SessionSetup]: this side AUTHORS the value, so a name the bridge has not
/// heard of is a bug to catch at the call, not a value to degrade.
enum SessionSetupAction {
  skip,
  cancel,
  rerun;

  String get wire => name;
}

/// Outcome of a `session:set-mode`. The other session verbs collapse a failure
/// to `null` because their callers have nothing to say about it; a mode flip
/// has to snap the toggle back and name the reason, so it carries the reply's
/// `ok` and `error` through instead.
typedef SessionModeResult = ({bool ok, String? error});

/// Outcome of a `session:restart`. [restarted] separates "restarted" from the
/// bridge's `ok` no-op (nothing needed restarting). [errorCode] is
/// `MEMORY_OFF` or `SCHEDULED_RUN` for a refusal that changed nothing, and
/// `TEARDOWN_TIMEOUT` or `RESTART_FAILED` for the two failures that leave the
/// session stopped.
typedef SessionRestartResult = ({
  bool ok,
  bool restarted,
  String? error,
  String? errorCode,
});

/// Typed bridge refusal. UI code can make a safe choice (for example, a dirty
/// worktree confirmation) without parsing a translated/display error string.
class SessionOperationException implements Exception {
  const SessionOperationException(this.errorCode, this.message);

  final String? errorCode;
  final String? message;

  @override
  String toString() => message ?? errorCode ?? 'Session operation failed';
}

class SessionsState {
  final String projectId;
  final List<SessionEntry> sessions;
  final bool loading;

  const SessionsState({
    required this.projectId,
    this.sessions = const [],
    this.loading = false,
  });

  SessionsState copyWith({List<SessionEntry>? sessions, bool? loading}) =>
      SessionsState(
        projectId: projectId,
        sessions: sessions ?? this.sessions,
        loading: loading ?? this.loading,
      );

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    if (other is! SessionsState) return false;
    if (projectId != other.projectId) return false;
    if (loading != other.loading) return false;
    if (sessions.length != other.sessions.length) return false;
    for (var i = 0; i < sessions.length; i++) {
      if (sessions[i] != other.sessions[i]) return false;
    }
    return true;
  }

  @override
  int get hashCode =>
      Object.hash(projectId, loading, Object.hashAll(sessions));
}

typedef SessionListing = ({
  List<SessionEntry> sessions,
  bool isReply,
  bool includeArchived,
});

typedef _ListRequest = ({bool includeArchived, int epoch});

class SessionsService {
  final ProjectSession session;
  final CachedSessionsStore cache;

  StreamSubscription<InboundFrame>? _statusSub;
  final _stateController = StreamController<SessionsState>.broadcast();
  final _listingsController = StreamController<SessionListing>.broadcast();

  /// Refusals no caller was handed, one message each, with no replay — see
  /// [_handleResult] for which those are.
  final _errorController = StreamController<String>.broadcast();
  SessionsState _state;
  bool _disposed = false;

  /// The last session this app declared as on screen for this project, replayed
  /// by [resyncFocus] after a reconnect. Null until the app names one — the
  /// bridge treats "no client has said" and "the client says nothing is on
  /// screen" the same way, so an empty declaration is nothing to restate.
  String? _focused;

  final Map<String, PendingReply<List<SessionEntry>>> _pendingList = {};
  final Map<String, _ListRequest> _listRequests = {};
  final Map<String, PendingReply<SessionEntry?>> _pendingMutations = {};
  final Map<String, PendingReply<SessionEntry?>> _pendingRefusableMutations =
      {};
  final Map<String, PendingReply<SessionEntry?>> _pendingCreates = {};
  final Map<String, PendingReply<SessionDeleteAck>> _pendingDeletes = {};
  final Map<String, PendingReply<SessionModeResult>> _pendingModeChanges = {};
  final Map<String, PendingReply<SessionRestartResult>> _pendingRestarts = {};
  final OpeningStarts _openingStarts;

  Stream<SessionsState> get stateStream => _stateController.stream;
  Stream<SessionListing> get listings => _listingsController.stream;
  Stream<String> get errors => _errorController.stream;
  SessionsState get currentState => _state;
  String get projectId => session.projectId;

  SessionsService.fromSession(
    this.session, {
    required this.cache,
    OpeningStarts? openingStarts,
  }) : _openingStarts = openingStarts ?? OpeningStarts(),
       _state = SessionsState(projectId: session.projectId, sessions: const []) {
    _statusSub = session.statusStream.listen((f) => _onStatusJson(f.json));
    final cached = cache.get(session.projectId);
    if (cached.isNotEmpty) {
      _setState(_state.copyWith(sessions: cached));
    }
    // Tier-3: the session list is idempotent view-state — fetch it on the first
    // establishment and re-fetch on every reconnect (the reconciliation
    // checkpoint) so a re-established stream shows the live list, not the stale
    // cache. Deliberately a plain send, NOT requestList(): the result updates
    // state via _handleListResult regardless of a tracked pending reply, so the
    // re-drive avoids arming (and, on a slow reply, leaking) a caller-timeout
    // timer on every reconnect. The requestId is present only to satisfy the
    // wire schema — no _pendingList entry is registered for it.
    session.hydrate('sessions:list', _hydrateList);
  }

  Future<void> _hydrateList() async {
    final requestId = _newListRequest(false);
    await _send(createAbMessage('session:list', {'requestId': requestId}));
  }

  void _writeThrough(List<SessionEntry> sessions) {
    cache.put(session.projectId, sessions);
  }

  void _setState(SessionsState s) {
    if (_disposed) return;
    if (s == _state) return;
    _state = s;
    if (!_stateController.isClosed) _stateController.add(s);
  }

  // --- Message dispatch ---

  void _onStatusJson(Map<String, dynamic> json) {
    final type = json['type'] as String?;
    switch (type) {
      case 'session:list:result':
        _handleListResult(json);
        break;
      case 'session:result':
        _handleResult(json);
        break;
      case 'session:updated':
        _handleUpdated(json);
        break;
    }
  }

  void _handleListResult(Map<String, dynamic> j) {
    final requestId = j['requestId'] as String?;
    final request = _listRequests[requestId];
    if (request != null && request.epoch != session.establishmentEpoch) return;
    final sessions = _parseSessions(j['sessions']);
    _openingStarts.settleLaunched(projectId, sessions);
    final includeArchived =
        request?.includeArchived == true || sessions.any((s) => s.archived);
    if (request != null && !includeArchived) {
      final compatible = _pendingList.keys.where((id) {
        final pending = _listRequests[id];
        return pending != null &&
            !pending.includeArchived &&
            pending.epoch == request.epoch;
      }).toList();
      for (final id in compatible) {
        _pendingList.remove(id)?.complete(sessions);
      }
    } else if (requestId != null) {
      _pendingList.remove(requestId)?.complete(sessions);
    }
    _setState(
      _state.copyWith(
        sessions: sessions,
        loading: _pendingList.isNotEmpty,
      ),
    );
    _writeThrough(sessions);
    _listingsController.add((
      sessions: sessions,
      isReply: true,
      includeArchived: includeArchived,
    ));
  }

  void _handleResult(Map<String, dynamic> j) {
    final requestId = j['requestId'] as String?;
    if (requestId == null) return;

    final ok = j['ok'] as bool? ?? false;
    final error = j['error'] as String?;
    final errorCode = j['errorCode'] as String?;
    final sessionJson = j['session'];
    final entry = sessionJson is Map<String, dynamic>
        ? SessionEntry.fromJson(sessionJson)
        : null;

    final createPending = _pendingCreates.remove(requestId);
    if (createPending != null) {
      if (ok) {
        createPending.complete(entry);
      } else {
        createPending.fail(SessionOperationException(errorCode, error));
      }
      return;
    }

    // Same typed-refusal shape as create, for the mutations whose caller asked
    // for the reason (see [start]). The untyped tail below still collapses a
    // refusal to null for everyone else.
    final refusablePending = _pendingRefusableMutations.remove(requestId);
    if (refusablePending != null) {
      if (ok) {
        refusablePending.complete(entry);
      } else {
        refusablePending.fail(SessionOperationException(errorCode, error));
      }
      return;
    }

    // Delete uses a bool completer and set-mode an ok/error one; everything
    // else uses a session-entry completer.
    final deletePending = _pendingDeletes.remove(requestId);
    if (deletePending != null) {
      if (ok) {
        deletePending.complete(SessionDeleteAck.deleted);
      } else {
        deletePending.fail(SessionOperationException(errorCode, error));
      }
      return;
    }

    final restartPending = _pendingRestarts.remove(requestId);
    if (restartPending != null) {
      restartPending.complete((
        ok: ok,
        restarted: j['restarted'] == true,
        error: error,
        errorCode: errorCode,
      ));
      return;
    }

    final modePending = _pendingModeChanges.remove(requestId);
    if (modePending != null) {
      modePending.complete((ok: ok, error: error));
      return;
    }

    // Only replies no typed caller holds reach here. Announced before the
    // completion so a caller resuming on the null finds the reason delivered.
    if (!ok) _announceRefusal(error);
    _pendingMutations.remove(requestId)?.complete(ok ? entry : null);
  }

  void _announceRefusal(String? message) {
    if (message != null && !_disposed) _errorController.add(message);
  }

  void _handleUpdated(Map<String, dynamic> j) {
    final sessions = _parseSessions(j['sessions']);
    _openingStarts.settleLaunched(projectId, sessions);
    _listingsController.add((
      sessions: sessions,
      isReply: false,
      includeArchived: sessions.any((s) => s.archived),
    ));
    // Each running-session mutation fires `session:updated` twice on the agent
    // (sync `changed()` and async PTY-exit `noteExited`). The two frames are
    // structurally identical for non-`running` fields; skip the second so
    // every Riverpod consumer doesn't rebuild for a no-op.
    if (_listsEqual(sessions, _state.sessions)) return;
    _setState(_state.copyWith(sessions: sessions));
    _writeThrough(sessions);
  }

  List<SessionEntry> _parseSessions(Object? raw) =>
      SessionEntry.listFromJson(raw is List ? raw : null);

  bool _listsEqual(List<SessionEntry> a, List<SessionEntry> b) {
    if (identical(a, b)) return true;
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  String _newRequestId() => const Uuid().v4();

  String _newListRequest(bool includeArchived) {
    final id = _newRequestId();
    _listRequests[id] = (
      includeArchived: includeArchived,
      epoch: session.establishmentEpoch,
    );
    // Keep recently timed-out requests recognizable without retaining an
    // unbounded request log over a long-lived project connection.
    while (_listRequests.length > 256) {
      final expired = _listRequests.keys.where(
        (key) => !_pendingList.containsKey(key) && key != id,
      );
      if (expired.isEmpty) break;
      _listRequests.remove(expired.first);
    }
    return id;
  }

  Future<void> _send(Map<String, dynamic> msg) async {
    await session.send(msg);
  }

  /// One request whose reply the router completes through [map]. The entry is
  /// registered before the send so an answer cannot beat it, and the reply
  /// timer starts only once the send is accepted. A request that never left
  /// throws [NotConnectedException]; one that left and went unanswered throws
  /// the timeout or [SessionDownException], so a caller can tell "not sent"
  /// from "outcome unknown".
  Future<T> _call<T>(
    Map<String, dynamic> msg,
    Map<String, PendingReply<T>> map,
    String requestId,
    Duration timeout, {
    Duration? connectWait,
    void Function()? onAbandoned,
  }) async {
    PendingReply<T>? mine;
    final result = await RemoteCall(session).message<T>(
      message: msg,
      register: (reply) {
        mine = reply;
        map[requestId] = reply;
      },
      deadline: timeout,
      connectWait: connectWait,
      // Idempotent and identity-checked: a retry reuses the id, and a late
      // abandon of the first attempt must not drop the second's entry.
      onAbandon: () {
        if (identical(map[requestId], mine)) map.remove(requestId);
        onAbandoned?.call();
      },
      timeoutError: () => TimeoutException('session reply timed out'),
    );
    return result.valueOrThrow();
  }

  // --- Public requests ---

  /// Sent in the same turn as the call, not through [_call]: a caller (and the
  /// loading flag it reads) must see the request on the wire as soon as it has
  /// asked. A list is view state, so a project that is not up fails at once
  /// with [NotConnectedException] and the hydrator refills it on the next
  /// establishment.
  Future<List<SessionEntry>> requestList({bool includeArchived = false}) {
    if (!session.isUp) return Future.error(const NotConnectedException());
    final requestId = _newListRequest(includeArchived);
    final pending = session.newPending<List<SessionEntry>>(
      timeout: _kPendingReplyTimeout,
      armed: false,
      onAbandon: () {
        _pendingList.remove(requestId);
        if (_pendingList.isEmpty) {
          _setState(_state.copyWith(loading: false));
        }
      },
      timeoutError: () => TimeoutException('session reply timed out'),
    );
    _pendingList[requestId] = pending;
    _setState(_state.copyWith(loading: true));
    unawaited(
      _sendList(
        pending,
        createAbMessage('session:list', {
          'requestId': requestId,
          if (includeArchived) 'includeArchived': true,
        }),
      ),
    );
    return pending.future;
  }

  /// Starts [pending]'s timer only once the list request is accepted. A send
  /// that is dropped is not left to run out the reply timer as a "timed out"
  /// banner: while the project is down it is not-sent, which callers treat as
  /// nothing to report; while it still reads as up no reconnect will re-ask,
  /// so it surfaces as the timeout the banner offers a way out of.
  Future<void> _sendList(
    PendingReply<List<SessionEntry>> pending,
    Map<String, dynamic> msg,
  ) async {
    final outcome = await session
        .trySend(msg)
        .then<SendOutcome?>((o) => o)
        .timeout(_kPendingReplyTimeout, onTimeout: () => null);
    if (outcome == SendOutcome.accepted) {
      pending.arm();
    } else if (outcome == null || session.isUp) {
      pending.fail(TimeoutException('session reply timed out'));
    } else {
      pending.fail(const NotConnectedException());
    }
  }

  Future<SessionEntry?> create({
    String? name,
    String? tool,
    String? command,
    String? args,
    String? mode,
    String approvalPolicy = 'default',
    String isolation = 'shared',
    String? baseBranch,
    String? requestId,
  }) {
    final id = requestId ?? _newRequestId();
    return _call<SessionEntry?>(
      createAbMessage('session:create', {
        'requestId': id,
        'name': ?name,
        'tool': ?tool,
        'command': ?command,
        'args': ?args,
        'mode': ?mode,
        'approvalPolicy': approvalPolicy,
        'isolation': isolation,
        'baseBranch': ?baseBranch,
      }),
      _pendingCreates,
      id,
      _kPendingReplyTimeout,
      connectWait: kUserActionConnectWait,
    );
  }

  /// Forks from bridge-owned transcript and workspace state. The app supplies
  /// no command, native conversation id, transcript, or filesystem path.
  ///
  /// [targetTool] is a registry key naming a different agent to continue in.
  /// Pass it only for a session whose bridge reported `handoffSupported`: an
  /// older bridge drops the key and forks into the same agent without a word.
  Future<SessionEntry?> fork(
    String sourceSessionId, {
    required String workspace,
    String? targetTool,
    String? requestId,
  }) {
    final id = requestId ?? _newRequestId();
    return _call<SessionEntry?>(
      createAbMessage('session:fork', {
        'requestId': id,
        'sourceSessionId': sourceSessionId,
        'workspace': workspace,
        'targetTool': ?targetTool,
      }),
      _pendingCreates,
      id,
      _kForkReplyTimeout,
      connectWait: kUserActionConnectWait,
    );
  }

  /// Starts [id]. With [raiseRefusal], a typed bridge refusal — an isolated
  /// session whose checkout is gone, an antgrid.yaml that moved
  /// `agent.workingDir` out of it — arrives as a [SessionOperationException]
  /// instead of collapsing to null.
  ///
  /// Off by default, and it must stay off for the automatic starts: the project
  /// bootstrap's most-recent-session start and any other non-interactive start
  /// have nowhere to put an error, and a throw from there lands outside any
  /// `build()` as a fatal.
  ///
  /// A start carrying [initialPrompt] is remembered until the bridge answers
  /// it, the session is seen to have launched, or the bridge would no longer
  /// recognise its id, and a later bare start of the same
  /// session sends that prompt under that start's id instead — see
  /// [OpeningStart].
  Future<SessionEntry?> start(
    String id, {
    String? initialPrompt,
    bool raiseRefusal = false,
    String? requestId,
    Duration? connectWait,
  }) {
    var owed = _openingStarts.owed(projectId, id);
    if (initialPrompt != null && owed?.prompt != initialPrompt) {
      owed = OpeningStart(requestId ?? _newRequestId(), initialPrompt);
      _openingStarts.remember(projectId, id, owed);
    }
    if (owed == null) {
      return _mutate(
        'session:start',
        {'sessionId': id},
        raiseRefusal: raiseRefusal,
        requestId: requestId,
        connectWait: connectWait,
      );
    }
    final joined = owed.inflight;
    final reply = joined ?? _sendOpeningStart(id, owed, connectWait);
    if (raiseRefusal) return reply;
    return reply.catchError(
      (Object e) {
        // A caller that joined is not owed the announcement: the start it
        // joined has an owner who reports the refusal already.
        if (joined == null) {
          _announceRefusal((e as SessionOperationException).message);
        }
        return null;
      },
      test: (e) => e is SessionOperationException,
    );
  }

  /// Always sent refusable, so one shared reply can serve a caller that wants
  /// the refusal and one that wants null; [start] adapts it per caller.
  Future<SessionEntry?> _sendOpeningStart(
    String id,
    OpeningStart owed,
    Duration? connectWait,
  ) {
    final reply = _mutate(
      'session:start',
      {'sessionId': id, 'initialPrompt': owed.prompt},
      raiseRefusal: true,
      requestId: owed.requestId,
      connectWait: connectWait,
    );
    owed.inflight = reply;
    unawaited(
      reply.then<void>(
        (_) => _openingStarts.settle(projectId, id, owed),
        onError: (Object e) {
          // Only the bridge's answer settles it. A timeout, a dropped link or
          // this service being torn down by a redial says nothing about
          // whether the agent got the prompt, so the next start still owes it.
          if (e is SessionOperationException) {
            _openingStarts.settle(projectId, id, owed);
          } else if (identical(owed.inflight, reply)) {
            owed.inflight = null;
          }
        },
      ),
    );
    return reply;
  }

  bool _landingAutoStartTaken = false;

  /// True once per service (once per open of this project). Only the first
  /// landing is the open; restarting one found stopped later undoes a stop.
  bool takeLandingAutoStart() {
    if (_landingAutoStartTaken) return false;
    return _landingAutoStartTaken = true;
  }

  Future<SessionEntry?> stopSession(String id, {String? requestId}) {
    return _mutate(
      'session:stop',
      {'sessionId': id},
      requestId: requestId,
      connectWait: kUserActionConnectWait,
    );
  }

  Future<SessionEntry?> rename(String id, String name, {String? requestId}) {
    return _mutate(
      'session:rename',
      {'sessionId': id, 'name': name},
      requestId: requestId,
      connectWait: kUserActionConnectWait,
    );
  }

  Future<SessionEntry?> archive(String id, {String? requestId}) {
    return _mutate(
      'session:archive',
      {'sessionId': id},
      requestId: requestId,
      connectWait: kUserActionConnectWait,
    );
  }

  Future<SessionEntry?> unarchive(String id, {String? requestId}) {
    return _mutate(
      'session:unarchive',
      {'sessionId': id},
      requestId: requestId,
      connectWait: kUserActionConnectWait,
    );
  }

  /// Acts on [id]'s `worktree.setup` run.
  ///
  /// The reply acknowledges the VERB, never the run. A setup takes minutes and
  /// reports through `session:updated`, so awaiting completion here would lapse
  /// [_kPendingReplyTimeout] on every project with real provisioning to do —
  /// and the banner that issued the action is already watching that state.
  ///
  /// Raises [SessionOperationException] on a refusal rather than collapsing it
  /// to null (a `rerun` asked for while the run is still going is the reachable
  /// one): the banner is the only surface this verb has, so it has to be able
  /// to name the reason.
  Future<SessionEntry?> setup(
    String id,
    SessionSetupAction action, {
    String? requestId,
  }) {
    return _mutate(
      'session:setup',
      {'sessionId': id, 'action': action.wire},
      raiseRefusal: true,
      requestId: requestId,
      connectWait: kUserActionConnectWait,
    );
  }

  Future<SessionModeResult> setMode(
    String id,
    String mode, {
    String? requestId,
  }) {
    final rid = requestId ?? _newRequestId();
    return _call<SessionModeResult>(
      createAbMessage('session:set-mode', {
        'requestId': rid,
        'sessionId': id,
        'mode': mode,
      }),
      _pendingModeChanges,
      rid,
      _kModeReplyTimeout,
      connectWait: kUserActionConnectWait,
    );
  }

  /// Restarts [id] so its agent relaunches with Memory, resuming the same
  /// conversation. The bridge re-checks that a restart is still needed and
  /// answers `ok` with `restarted: false` when it is not, so a stale list never
  /// interrupts an agent.
  Future<SessionRestartResult> restartForMemory(String id, {String? requestId}) {
    final rid = requestId ?? _newRequestId();
    return _call<SessionRestartResult>(
      createAbMessage('session:restart', {
        'requestId': rid,
        'sessionId': id,
        'reason': 'memory',
      }),
      _pendingRestarts,
      rid,
      _kRestartReplyTimeout,
      connectWait: kUserActionConnectWait,
    );
  }

  /// Delete [id]. A bridge refusal raises [SessionOperationException]; no reply
  /// completes [SessionDeleteAck.outcomeUnknown]; silence cannot mean failure.
  /// A request that never left raises [NotConnectedException] instead, since
  /// nothing was attempted.
  Future<SessionDeleteAck> delete(
    String id, {
    bool? force,
    bool? removeCheckout,
    bool? deleteBranch,
    String? requestId,
  }) async {
    final rid = requestId ?? _newRequestId();
    try {
      return await _call<SessionDeleteAck>(
        createAbMessage('session:delete', {
          'requestId': rid,
          'sessionId': id,
          'force': ?force,
          'removeCheckout': ?removeCheckout,
          'deleteBranch': ?deleteBranch,
        }),
        _pendingDeletes,
        rid,
        kSessionDeleteAckTimeout,
        connectWait: kUserActionConnectWait,
      );
    } on NotConnectedException {
      rethrow;
    } on Object catch (e) {
      // StateError alongside the lapse: `dispose()` fails everything pending,
      // and a project switch mid-delete would otherwise surface as a generic
      // "couldn't delete" toast for a removal the bridge is still running.
      // SessionDownException too: a reconnect landing inside the two-minute
      // delete window is silence, same as a lapsed timer.
      if (e is TimeoutException ||
          e is StateError ||
          e is SessionDownException) {
        return SessionDeleteAck.outcomeUnknown;
      }
      rethrow;
    }
  }

  /// Declares [id] as the session on screen. [opened] marks an explicit open
  /// gesture (a row tap, a search or notification hit): the bridge counts only
  /// those toward the session's user recency, so a focus the app re-sends on
  /// its own must leave it false.
  void focus(String id, {bool opened = false}) {
    // Fire-and-forget; no requestId, no reply.
    _focused = id;
    _send(
      createAbMessage('session:focus', {
        'sessionId': id,
        if (opened) 'opened': true,
      }),
    );
  }

  /// Re-declare the focused session to an agent that has just become reachable.
  ///
  /// The bridge drops a client's focus entry the moment its socket closes
  /// (`clientGone` in work-status.ts) — it has to, or a client that quit would
  /// keep one session permanently exempt from unread. But the reconnecting app
  /// is still showing whatever it was showing, and `client:focus-state` (the
  /// other half of the resync, in [MessageRouter.resyncFocusState]) re-ARMS read
  /// tracking without naming a session. Without this the first turn to finish
  /// after a reconnect paints an unread dot on the session the user is sitting
  /// on, and only navigating away and back clears it.
  ///
  /// Restores the state the bridge would still have had if the socket had never
  /// dropped, so it re-sends the last focus this app declared and nothing else;
  /// a client that has named no session stays silent.
  ///
  /// Never flagged as an open: a reconnect is not the user choosing the
  /// session, and flagging it would bump its recency on every network blip.
  void resyncFocus() {
    final id = _focused;
    if (id != null) focus(id);
  }

  Future<SessionEntry?> _mutate(
    String type,
    Map<String, dynamic> fields, {
    bool raiseRefusal = false,
    String? requestId,
    Duration? connectWait,
  }) {
    final id = requestId ?? _newRequestId();
    final map = raiseRefusal ? _pendingRefusableMutations : _pendingMutations;
    return _call<SessionEntry?>(
      createAbMessage(type, {'requestId': id, ...fields}),
      map,
      id,
      _kPendingReplyTimeout,
      connectWait: connectWait,
    );
  }

  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    session.unhydrate('sessions:list');
    _failPending(StateError('SessionsService disposed'));
    await _statusSub?.cancel();
    _statusSub = null;
    await _stateController.close();
    await _listingsController.close();
    await _errorController.close();
    _listRequests.clear();
  }

  // Snapshot-then-clear-then-fail, in that order: `fail` runs each reply's
  // `onAbandon`, which is exactly this map's own removal callback — iterating
  // the live map while it fails would be a ConcurrentModificationError.
  void _failPending(Object error) {
    _failAll(_pendingList, error);
    _failAll(_pendingMutations, error);
    _failAll(_pendingRefusableMutations, error);
    _failAll(_pendingCreates, error);
    _failAll(_pendingDeletes, error);
    _failAll(_pendingModeChanges, error);
    _failAll(_pendingRestarts, error);
  }

  static void _failAll<T>(Map<String, PendingReply<T>> pending, Object error) {
    final replies = pending.values.toList();
    pending.clear();
    for (final p in replies) {
      p.fail(error);
    }
  }
}
