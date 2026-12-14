import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'agent_transport.dart';
import 'buffered_agent_transport.dart';
import 'frame.dart';
import 'models/stream_open.dart';
import 'relay_service.dart';
import 'peer_link.dart';
import 'rpc_deadlines.dart';
import 'rpc_failure.dart';
import 'terminal_attachment.dart';
import 'tunnel_stream.dart';
import 'upload_stream.dart';

/// The app's own wedge probe: a bridge whose event loop is stuck but whose
/// QUIC stack still acks would otherwise look alive forever. A dead bridge is
/// `kPeerQuicMaxIdleTimeout`'s job, not this one's — nothing on the bridge
/// mirrors these.
const int kPingSilenceSeconds = 20;
const int kMaxMissedPongs = 2;

/// How long a project stream may take to carry a `project:start` through to
/// its first `stream-ready`. A cold core start is slow (the bridge registers
/// the core before it advertises readiness), so this is far more than a warm
/// reopen needs; the supervisor's own wait for a session is separate.
const Duration kProjectStartAllowance = Duration(seconds: 60);

/// How long an rpc stream keeps reading after its request record could not be
/// written. A bridge that predates the kind refuses the open, FINs and stops
/// reading, so the write can fail before the refusal that explains it is read.
const Duration kRpcPreAcceptanceGrace = Duration(seconds: 2);

/// Reopen backoff for a project stream that ended while its transport is
/// still wanted: the first retry follows almost immediately,
/// later ones back off toward [kProjectStreamReopenMaxBackoff] rather than
/// hammering a bridge that is itself restarting.
const Duration kProjectStreamReopenInitialBackoff = Duration(seconds: 1);
const Duration kProjectStreamReopenMaxBackoff = Duration(seconds: 30);

/// Deadline for the one `state.snapshot` request a (re)establishment, bind or
/// [StreamTransport.refreshDurableState] call sends — long enough that a
/// reply landing after a caller's own [MachineSession.snapshotTimeout] wait is
/// still applied rather than discarded as late.
const Duration kSnapshotPullDeadline = Duration(seconds: 70);

/// Local queue cap handed to [PeerLink.openStream] for a project
/// stream; the same per-stream bound as the bridge's
/// `PROJECT_STREAM_MAX_QUEUED_BYTES` (`bridge/src/project-streams.ts`).
const int kProjectStreamMaxQueuedBytes = 67108864;

/// Drives ONE hello attempt-cycle over a [MachineSession]'s socket, completing
/// only once the bridge's `session:established` arrives. The app implements this
/// wrapping `ConnectionHandshake`; the package stays Flutter-free. Each
/// [perform] must run a FRESH attempt (new `attemptId`).
abstract interface class SessionHandshaker {
  /// Runs one hello to `session:established`. True once it lands, false on timeout /
  /// abort / a link that will not accept the hello.
  Future<bool> perform();

  /// Abort any in-flight [perform] (session teardown / supersession).
  void abort();
}

/// Thrown by [MachineSession.ensureEstablished] when the one handshake attempt
/// it drove did not reach `session:established`. Retry pacing and give-up belong to the
/// caller (the app's connection supervisor), which is why this reports a single
/// failed attempt rather than an exhausted budget.
class HandshakeException implements Exception {
  final String message;
  HandshakeException(this.message);
  @override
  String toString() => 'HandshakeException: $message';
}

/// Thrown by [MachineSession.openProject] when the bridge refuses the project
/// stream, or the `project:start` it sent first is rejected
/// (`control:result {ok:false}` — e.g. `NOT_ALLOWED`, `NOT_READY`) — so the
/// caller fails with the real reason instead of a blind timeout.
class ProjectBindException implements Exception {
  final String code;
  final String message;
  ProjectBindException(this.code, this.message);
  @override
  String toString() => 'ProjectBindException($code): $message';
}

/// `(projectId, open)` — see [MachineSession.projectStreamEvents].
typedef ProjectStreamEvent = ({String projectId, bool open});

/// One outbound message refused locally for exceeding the peer's read cap.
class MessageTooLarge {
  const MessageTooLarge(this.type, this.bytes);
  final String? type;
  final int bytes;
}

/// Outcome of reading a project stream's first record — see
/// [StreamTransport._bindOverStream].
enum _BindOutcome { bound, notReadyRetry }

/// One phone↔machine session multiplexed over a single [PeerLink] socket for
/// its control plane, with each project riding its own native QUIC stream
/// ([PeerLink.openStream]). QUIC/TLS between the
/// two lease-authorized endpoints is the confidentiality layer; this class
/// owns the hello/close driver, liveness, and project-stream lifecycle.
/// A session-stream record is one length-prefixed JSON body — a session
/// frame (`session:hello`, `session:established`, `session:ping`,
/// `session:pong`) or a bare control-plane `AbMessage`, told apart by the
/// JSON `type` alone ([isSessionFrameType]). A project's traffic is bare
/// `AbMessage` JSON on its own stream.
class MachineSession {
  final PeerLink relay;

  /// The bare machine deviceUuid — the routing `to` for every outbound frame.
  final String machineDeviceId;

  final SessionHandshaker _handshaker;
  final RelayLogger? _logger;

  /// Builds the `project:start` control message a project stream (re)open
  /// sends when the project has not already been declared ready — used both
  /// by [openProject]'s first attempt and by a stream's self-driven reopen
  /// after it ends. Injected rather than built here because message
  /// construction (uuid ids) lives in the app layer, not in this pure-Dart
  /// package. Omitted → a stream that ends can only be reopened by a fresh
  /// ready notice, never self-driven.
  final Map<String, dynamic> Function(String projectId)?
  projectStartMessageBuilder;

  /// How long a caller of [StreamTransport.refreshSnapshot] or
  /// [StreamTransport.refreshDurableState] (and [StreamTransport.connect], at
  /// twice this) waits before moving on. The pull itself keeps running until
  /// [snapshotDeadline] regardless — a reply landing after this wait but
  /// before that deadline is still applied.
  final Duration snapshotTimeout;

  /// Silence after which liveness sends a `session:ping`, and the period the
  /// liveness timer itself runs at. Injectable so a test need not wait out the
  /// real interval.
  final Duration pingSilence;

  /// Deadline for the `state.snapshot` request itself. Defaults to
  /// [kSnapshotPullDeadline].
  final Duration snapshotDeadline;

  MachineSession({
    required this.relay,
    required this.machineDeviceId,
    required SessionHandshaker handshaker,
    this.projectStartMessageBuilder,
    this.snapshotTimeout = const Duration(seconds: 5),
    this.pingSilence = const Duration(seconds: kPingSilenceSeconds),
    this.snapshotDeadline = kSnapshotPullDeadline,
    RelayLogger? logger,
  }) : _handshaker = handshaker,
       _logger = logger {
    // [_firstEstablished] is observation-optional: dispose() may
    // completeError before any awaiter attaches. ignore() pre-registers a
    // swallowing listener so that never trips the unhandled-error zone hook;
    // every real awaiter still receives the error.
    _firstEstablished.future.ignore();
  }

  /// `kSessionStreamLabel` -> the session-stream transport, everything else ->
  /// a project's transport. Unified so disposal (`removeStream`) and the
  /// teardown sweep need no special case for the control entry.
  final Map<String, StreamTransport> _streams = {};

  StreamSubscription<IncomingSessionRecord>? _msgSub;
  StreamSubscription<PeerLinkState>? _stateSub;
  Timer? _livenessTimer;

  bool _disposed = false;
  bool _established = false;
  bool _handshakeInFlight = false;
  int _missedPongs = 0;
  DateTime _lastRecv = DateTime.now();

  /// Serializes writes on the session stream so a dequeue-time
  /// [_established] check (see [sendOnSession]) sees frames in the order they
  /// were queued.
  Future<void> _sessionSendChain = Future<void>.value();

  /// The attempt [ensureEstablished] joins instead of starting a second one.
  /// Null whenever no handshake is running.
  Future<void>? _handshakeFuture;

  /// Completes once, at the session's first (and, per-object, only)
  /// establishment — a fresh connection gets a fresh [MachineSession], so
  /// there is no "next" establishment to re-arm for. [_attemptBind] awaits
  /// this because [openProject] can precede establishment.
  final _firstEstablished = Completer<void>();

  final _sessionDown = StreamController<void>.broadcast();
  final _messageTooLarge = StreamController<MessageTooLarge>.broadcast();
  final _projectStreamEvents = StreamController<ProjectStreamEvent>.broadcast();

  /// Set once the bridge refused an rpc open with the signature of a bridge
  /// that predates the kind. Per session on purpose: a new connection brings a
  /// new session, which probes again.
  bool _rpcStreamsUnsupported = false;

  // Unique across every transport and redial of this session: the bridge keys
  // a scoped stream by (peer, kind, id) with no project, so per-transport
  // counters would draw a false "duplicate id".
  late final String _rpcPrefix = List.generate(
    8,
    (_) => _rpcRandom.nextInt(16).toRadixString(16),
  ).join();
  final Random _rpcRandom = Random.secure();
  int _rpcCounter = 0;
  String _nextRpcId() => 'rpc-$_rpcPrefix-${_rpcCounter++}';

  /// Projects the agent has told us are dialable — from a live or
  /// snapshot-replayed `stream-ready {projectId}`, or an `agent:projects`
  /// entry with `running:true`. See [_markReady]/[_markNotReady].
  final Set<String> _readyProjects = {};

  /// Per-project waiter for the FIRST readiness signal after
  /// [openProject]/a reopen sent `project:start` — resolved by [_markReady],
  /// failed by a rejecting `control:result`.
  final Map<String, Completer<void>> _readyWaiters = {};

  /// `true` once the peer session is established at least once and still live.
  bool get isEstablished => _established;

  /// Fires when a hello attempt ends with no live session (the agent never
  /// answered `session:established`).
  ///
  /// Nothing here retries: retry pacing and give-up belong to the caller's
  /// connection supervisor, and a supervisor can only re-drive what it is told
  /// about. Without this signal the socket looks healthy, the `established`
  /// rung reads satisfied off a torn-down session, and the ladder never runs
  /// again. The socket-death path has its own signal, so this one
  /// deliberately does not double-report it.
  Stream<void> get sessionDownEvents => _sessionDown.stream;

  Stream<MessageTooLarge> get messageTooLarge => _messageTooLarge.stream;

  /// `open:true` once per bind (after the bridge's first `stream-ready`
  /// record); `open:false` once per bound stream's end, or at session loss,
  /// whichever comes first.
  Stream<ProjectStreamEvent> get projectStreamEvents =>
      _projectStreamEvents.stream;

  /// The session-stream transport (the machine control plane). Created on
  /// first use and kept until disposed — a later access rebuilds it.
  StreamTransport get control {
    final existing = _streams[kSessionStreamLabel];
    if (existing != null) return existing;
    final st = StreamTransport._control(this);
    _streams[kSessionStreamLabel] = st;
    if (_established) st._establish();
    return st;
  }

  /// The live transport for [projectId], bound or not; null if none.
  StreamTransport? projectTransport(String projectId) => _streams[projectId];

  /// Live project transports this session holds, excluding the control entry
  /// — what [kStreamMaxProjectsPerPeer] bounds.
  int get _projectStreamCount =>
      _streams.length - (_streams.containsKey(kSessionStreamLabel) ? 1 : 0);

  /// Returns [projectId]'s transport once its project stream is bound (the
  /// bridge's first record was `stream-ready`). Creates the transport on
  /// first use; concurrent calls for the same project share one attempt.
  ///
  /// Sequence, under ONE deadline:
  ///  1. wait for establishment;
  ///  2. unless a ready notice for [projectId] has been seen since
  ///     establishment or since this project's last stream end, send
  ///     [startMessage] on the session stream and await
  ///     `stream-ready {projectId}` (or an `agent:projects` entry
  ///     `running:true`) — a rejecting `control:result` fails with
  ///     [ProjectBindException];
  ///  3. over [kStreamMaxProjectsPerPeer] fails at once with
  ///     `ProjectBindException('CAP_EXCEEDED', …)` and never waits;
  ///  4. open the native stream ([PeerLink.openStream]);
  ///  5. first record: `stream-ready` → bound; `stream:refused` → a
  ///     [ProjectBindException] named by the refusal. A `NOT_READY` refusal
  ///     clears the ready mark and repeats from 2 once, then fails.
  ///
  /// A failed call disposes a transport it created for this call.
  Future<StreamTransport> openProject(
    String projectId,
    Map<String, dynamic> startMessage, {
    Duration timeout = kProjectStartAllowance,
  }) async {
    if (_disposed) throw StateError('session disposed');
    final deadline = DateTime.now().add(timeout);
    var st = _streams[projectId];
    // A disposed transport stays registered until its stream drains (it still
    // holds the bridge's cap slot), but it can never carry traffic again:
    // handing it out would give the caller a dead transport. Wait for it to
    // leave, then open fresh.
    while (st != null && st._disposed) {
      try {
        await st._removed.future.timeout(_remainingUntil(deadline));
      } on TimeoutException {
        throw ProjectBindException(
          'E_TIMEOUT',
          'previous project stream is still draining',
        );
      }
      if (_disposed) throw StateError('session disposed');
      st = _streams[projectId];
    }
    if (st == null) {
      // Checked before any wait (step 3 "never waits"): a project not
      // already tracked can only ever draw a fresh slot, and whether one is
      // free is known synchronously.
      if (_projectStreamCount >= kStreamMaxProjectsPerPeer) {
        throw ProjectBindException('CAP_EXCEEDED', 'too many project streams');
      }
      st = StreamTransport._project(this, projectId);
      _streams[projectId] = st;
    }
    st._openCallers++;
    try {
      await st._ensureBound(startMessage, _remainingUntil(deadline));
      st._handedOut = true;
      st._holders++;
      return st;
    } catch (_) {
      // Only a transport no caller ever received and no concurrent open is
      // still waiting on is ours to dispose; one already handed out belongs
      // to its holder, who keeps its reopen path.
      if (st._openCallers == 1 &&
          !st._handedOut &&
          identical(_streams[projectId], st)) {
        _streams.remove(projectId);
        unawaited(st.dispose());
      }
      rethrow;
    } finally {
      st._openCallers--;
    }
  }

  /// Writes [message] as a bare control-plane `AbMessage` record on the
  /// session stream. Dropped when the session is not established
  /// (pre-establishment or torn down) — durable state is re-pulled via
  /// `state.snapshot` by whichever session establishes next.
  ///
  /// Resolves once the message has been handed to the link or dropped, never
  /// when it has merely been queued behind sends already in flight. A caller
  /// that cannot wait for those to drain first must impose its own timeout.
  Future<void> sendOnSession(Map<String, dynamic> message, String channel) =>
      sendOnSessionWithOutcome(message, channel).then((_) {});

  /// [sendOnSession] with the answer a request needs: only
  /// [SendOutcome.accepted] means the record reached the link. Never throws:
  /// `trySend` promises that to every caller, so an unencodable message or a
  /// throwing diagnostic hook reports [SendOutcome.failed] instead.
  Future<SendOutcome> sendOnSessionWithOutcome(
    Map<String, dynamic> message,
    String channel,
  ) {
    try {
      return _enqueueOnSession(message, channel);
    } catch (_) {
      return Future.value(SendOutcome.failed);
    }
  }

  Future<SendOutcome> _enqueueOnSession(
    Map<String, dynamic> message,
    String channel,
  ) {
    final type = message['type'] is String ? message['type'] as String : null;
    if (!_established) {
      // Usually benign (the bridge replays durable state on establishment),
      // but it is also where a session that never comes back shows up first,
      // and nothing else on this path observes it. Dropped rather than
      // queued: the snapshot pull on the next establishment is the reconnect
      // contract, not a backlog of messages the peer has since moved past.
      _dropped(
        'tx',
        'no-established-session',
        channel: channel,
        streamId: kSessionStreamLabel,
        streamKind: 'session',
        msgType: type,
      );
      // Info, not warn: the comment above is right that this is usually the
      // benign reconnect case, and a terminal being typed into reaches here
      // once per keystroke. It earns a line at all because a session that
      // never comes back looks exactly like the benign case until someone can
      // count how long the drops went on.
      _log(
        RelayLogLevel.info,
        'send dropped — no session',
        fields: {'channel': channel, 'msgType': type},
      );
      return Future.value(SendOutcome.notConnected);
    }
    final plaintext = jsonEncode(message);
    final bytes = utf8ByteLength(plaintext);
    if (bytes > kStreamProjectAppRecordMaxBytes) {
      _dropped(
        'tx',
        'message-too-large',
        channel: channel,
        streamId: kSessionStreamLabel,
        streamKind: 'session',
        msgType: type,
        detail: {'bytes': bytes},
      );
      if (!_messageTooLarge.isClosed) {
        _messageTooLarge.add(MessageTooLarge(type, bytes));
      }
      return Future.value(SendOutcome.tooLarge);
    }
    final result = _sessionSendChain.then(
      (_) => _doSendOnSession(plaintext, channel, type),
    );
    // The chain keeps only completion order: one link's throw must not reject
    // every later send behind it.
    _sessionSendChain = result.then<void>((_) {}, onError: (Object _) {});
    return result;
  }

  /// Writes one session-stream record queued by [sendOnSession], rechecking
  /// [_established] at dequeue: a session teardown while this send waited its
  /// turn in [_sessionSendChain] must drop the frame. Never throws.
  Future<SendOutcome> _doSendOnSession(
    String plaintext,
    String channel,
    String? type,
  ) async {
    try {
      return await _writeOnSession(plaintext, channel, type);
    } catch (_) {
      return SendOutcome.failed;
    }
  }

  Future<SendOutcome> _writeOnSession(
    String plaintext,
    String channel,
    String? type,
  ) async {
    if (!_established) {
      _dropped(
        'tx',
        'no-established-session',
        channel: channel,
        streamId: kSessionStreamLabel,
        streamKind: 'session',
        msgType: type,
      );
      // Warn where [sendOnSession]'s twin is info: this frame was accepted for
      // sending, so its caller was told it would go out and is awaiting a
      // hand-off that now never comes.
      _log(
        RelayLogLevel.warn,
        'queued frame dropped — session went down before it was sent',
        fields: {
          'channel': channel,
          'streamId': kSessionStreamLabel,
          'msgType': type,
        },
      );
      return SendOutcome.notConnected;
    }
    final bytes = Uint8List.fromList(utf8.encode(plaintext));
    if (!relay.isDispatchAllowed) return SendOutcome.notConnected;
    PeerSendOutcome outcome;
    try {
      outcome = await relay.sendRecord(bytes);
    } catch (_) {
      return SendOutcome.failed;
    }
    if (outcome != PeerSendOutcome.accepted) return SendOutcome.notConnected;
    // Accepted by the link even if the session went down meanwhile: the
    // caller's request is failed by the teardown, not by this answer.
    if (_established) {
      try {
        _emitSessionFrameRow('tx', type, frameId: _frameId(bytes), bytes: bytes.length);
      } catch (_) {
        // The record already left; a failing diagnostic must not report it
        // as unsent.
      }
    }
    return SendOutcome.accepted;
  }

  /// Detach [streamId]'s transport.
  void removeStream(String streamId) {
    _streams.remove(streamId);
  }

  /// [removeStream] for [st] only: a transport disposed while a fresh one for
  /// the same project was already registered must not evict its successor.
  void _removeTransport(StreamTransport st) {
    if (identical(_streams[st.streamId], st)) removeStream(st.streamId);
    if (!st._removed.isCompleted) st._removed.complete();
  }

  // --- socket transitions ---------------------------------------------------

  /// A session is per-CONNECTION, so only the socket dying invalidates it.
  /// Every other transition is left alone: there is no grant whose loss
  /// could strand an otherwise-live session, and the
  /// supervisor re-drives [ensureEstablished] on whatever it observes.
  void _onState(PeerLinkState s) {
    if (s == PeerLinkState.closed) {
      _teardownSession();
    }
  }

  void _teardownSession() {
    // Drop all session state — called when the socket dies. A session is
    // per-connection, so this invalidates it for good; the app opens a fresh
    // [MachineSession] over a fresh connection rather than reusing this one.
    _established = false;
    _stopLiveness();
    _cancelPendingWork();
    // The control transport has no connection-lost hook of its own, so its
    // establishment edge is reported here.
    for (final s in _streams.values) {
      s.noteEstablishedChanged();
    }
    // Readiness is per-CONNECTION too (a fresh hello re-registers the core
    // from scratch on the bridge side) — cleared wholesale rather than left
    // for each stream's own end to trickle it away.
    _readyProjects.clear();
    for (final w in _readyWaiters.values) {
      if (!w.isCompleted) w.completeError(StateError('session lost'));
    }
    _readyWaiters.clear();
    for (final s in _streams.values) {
      s._onConnectionLost();
    }
  }

  void _cancelPendingWork() {
    // Fail every in-flight RPC now: their replies can never arrive on a dead
    // session, so waiting out each timeout is a pure fail-slow spinner. Tier-3
    // hydration re-drives on the next establishment; tier-2 actions surface
    // the failure for the user to retry.
    for (final s in _streams.values) {
      s.failAllPending(code: 'E_SESSION_DOWN', message: 'relay session down');
      s._cancelRpcExchanges();
    }
  }

  // --- handshake --------------------------------------------------------

  /// Runs a single attempt and publishes it as [_handshakeFuture] so a
  /// concurrent [ensureEstablished] joins it instead of racing a second one.
  Future<void> _runHandshake() {
    if (_disposed || _handshakeInFlight) return Future<void>.value();
    _handshakeInFlight = true;
    late final Future<void> attempt;
    attempt = _handshakeAttempt().whenComplete(() {
      _handshakeInFlight = false;
      if (identical(_handshakeFuture, attempt)) _handshakeFuture = null;
      // Reported only after the in-flight flags clear, so the supervisor's
      // immediate re-drive starts a genuinely fresh attempt instead of joining
      // the one that just failed and scoring it a second time.
      if (!_disposed && !_established && !_sessionDown.isClosed) {
        _sessionDown.add(null);
      }
    });
    _handshakeFuture = attempt;
    return attempt;
  }

  /// ONE attempt, no retry: the app's connection supervisor owns backoff and
  /// give-up, so a loop here would nest inside its backoff and multiply it.
  Future<void> _handshakeAttempt() async {
    final startedAt = DateTime.now();
    final ok = await _handshaker.perform();
    if (_disposed) return;
    if (!ok) {
      // There is never a second hello on the same link — a failed attempt
      // means the connection itself is abandoned, not just the session.
      _teardownSession();
      unawaited(relay.close());
      return;
    }
    // The failure is the supervisor's to report; this line is what lets a
    // slow establishment be told apart from a session that never came up.
    _log(
      RelayLogLevel.info,
      'session established',
      fields: {
        'elapsedMs': DateTime.now().difference(startedAt).inMilliseconds,
      },
    );
    _established = true;
    if (!_firstEstablished.isCompleted) _firstEstablished.complete();
    _lastRecv = DateTime.now();
    _missedPongs = 0;
    _startLiveness();
    // A first-ever establishment never ran a teardown, so this is a
    // defensive re-clear rather than a load-bearing one.
    _readyProjects.clear();
    // A project stream created via [openProject] before this establishment
    // (`_attemptBind` waiting on [_firstEstablished]) drives its own bind
    // once this future resolves — nothing here needs to reopen it. Only the
    // control transport, if already created, needs its snapshot kicked here.
    final control = _streams[kSessionStreamLabel];
    control?._establish();
  }

  // --- liveness -------------------------------------------------------------

  void _startLiveness() {
    _livenessTimer?.cancel();
    _livenessTimer = Timer.periodic(pingSilence, (_) => _checkLiveness());
  }

  void _stopLiveness() {
    _livenessTimer?.cancel();
    _livenessTimer = null;
    _missedPongs = 0;
  }

  /// The app's own wedge probe: a bridge whose event loop is stuck but whose
  /// QUIC stack still acks would otherwise look alive forever. A dead bridge
  /// is caught instead by `kPeerQuicMaxIdleTimeout` closing the connection.
  void _checkLiveness() {
    if (_disposed || !_established) return;
    if (_handshakeInFlight) return;
    final silentFor = DateTime.now().difference(_lastRecv);
    if (silentFor < pingSilence) return;
    if (_missedPongs >= kMaxMissedPongs) {
      // Ahead of _stopLiveness, which zeroes the count this line reports.
      _log(
        RelayLogLevel.warn,
        'session declared dead — closing the link',
        fields: {
          'silentForMs': silentFor.inMilliseconds,
          'missedPongs': _missedPongs,
        },
      );
      // A session with no in-place repair: closing the link is the whole
      // recovery, and the supervisor redials with a fresh session.
      _stopLiveness();
      unawaited(relay.close());
      return;
    }
    _missedPongs++;
    unawaited(_sendSessionFrame({'type': kSessionPing}).catchError((_) {}));
  }

  // --- frame capture --------------------------------------------------------

  /// Read off the socket rather than injected, so a capture is wired in exactly
  /// one place (`app/lib/providers/relay_connection.dart`) and the two layers
  /// can never disagree about whether one is armed.
  RelayNetTap? get _tap => relay.netTap;

  String? _frameId(Uint8List payload) =>
      _tap == null ? null : frameIdOf(payload);

  /// One row per session-stream record, in each direction: applies to session
  /// frames and control-plane `AbMessage`s alike, since both ride this
  /// stream.
  void _emitSessionFrameRow(
    String dir,
    String? type, {
    required String? frameId,
    required int bytes,
  }) {
    final tap = _tap;
    if (tap == null || frameId == null) return;
    tap({
      'op': 'frame',
      'dir': dir,
      'kind': 'frame',
      'transport': 'iroh',
      'channel': 'control',
      'streamKind': 'session',
      'streamId': kSessionStreamLabel,
      'msgType': type,
      'bytes': bytes,
      'frameId': frameId,
    });
  }

  void _log(
    RelayLogLevel level,
    String message, {
    Map<String, Object?>? fields,
  }) {
    _logger?.call(level, message, fields: fields);
  }

  void _dropped(
    String dir,
    String reason, {
    String? channel,
    String? streamId,
    String? streamKind,
    String? msgType,
    String? frameId,
    Map<String, Object?>? detail,
  }) {
    _tap?.call({
      'op': 'frame',
      'dir': dir,
      'kind': 'drop',
      'channel': channel,
      'streamId': streamId,
      'streamKind': streamKind,
      'msgType': msgType,
      'frameId': frameId,
      'reason': reason,
      'detail': detail,
    });
  }

  /// One purpose-specific stream's open/refused/reset/ended, so a capture can
  /// see the shape of a request even when every record on it stays opaque
  /// (an upload's raw bytes, a tunnel's payload). [reason] is `stream-open`,
  /// `stream-refused`, `stream-reset` or `stream-ended`.
  void _tapLifecycle(
    String streamKind,
    String streamId,
    String reason, {
    Map<String, Object?>? detail,
  }) {
    _tap?.call({
      'op': 'frame',
      'dir': 'tx',
      'kind': 'lifecycle',
      'streamKind': streamKind,
      'streamId': streamId,
      'reason': reason,
      'detail': detail,
    });
  }

  // --- inbound dispatch (session stream) -------------------------------------

  /// Synchronous and in order: nothing here awaits, so a small frame can
  /// never overtake a large one.
  void _onSessionRecord(IncomingSessionRecord msg) {
    if (_disposed || !relay.isDispatchAllowed || !_established) return;
    String plaintext;
    try {
      plaintext = utf8.decode(msg.payload);
    } catch (_) {
      _dropped('rx', 'bad-utf8', channel: 'control');
      return;
    }
    // Null unless a tap is armed: a bridge record can be a whole
    // MAX_TRANSFER_BYTES reply, and hashing it serves only the capture.
    final frameId = _frameId(msg.payload);
    _lastRecv = DateTime.now();
    _missedPongs = 0;
    _dispatchDecoded(plaintext, frameId, msg.payload.length);
  }

  /// [frameId] names the frame this plaintext arrived in, for the capture tap;
  /// [bytes] is the record's payload length.
  void _dispatchDecoded(String plaintext, String? frameId, int bytes) {
    if (_disposed || !_established || !relay.isDispatchAllowed) return;
    Map<String, dynamic> json;
    try {
      json = jsonDecode(plaintext) as Map<String, dynamic>;
    } catch (_) {
      _dropped(
        'rx',
        'plaintext-not-json',
        channel: 'control',
        streamId: kSessionStreamLabel,
        streamKind: 'session',
        frameId: frameId,
      );
      return;
    }
    final type = json['type'];
    if (type is! String) {
      _dropped(
        'rx',
        'unrecognized-plaintext',
        channel: 'control',
        streamId: kSessionStreamLabel,
        streamKind: 'session',
        frameId: frameId,
      );
      return;
    }
    _emitSessionFrameRow('rx', type, frameId: frameId, bytes: bytes);
    if (isSessionFrameType(type)) {
      _handleSessionFrame(json, frameId);
      return;
    }
    _snoopControl(json);
    // Not the `control` getter: creating the transport here would fire a
    // snapshot pull nobody asked for. Adverts were snooped above, so a
    // session with no control transport yet loses nothing.
    _streams[kSessionStreamLabel]?.dispatchFromSession(json, 'control');
  }

  /// Snoop control-plane adverts for project readiness so [openProject] can
  /// resolve and a stream's reopen can self-trigger. Called for LIVE frames
  /// and for `state.snapshot`-replayed frames alike — the bridge's
  /// replay-cache dedup can legally suppress a byte-identical live re-advert
  /// after an app kill+reopen, so the snapshot pull is the reconnect binding
  /// contract, not a cache warm-up.
  void _snoopControl(Object? m) {
    if (m is! Map<String, dynamic>) return;
    final type = m['type'];
    if (type == 'stream-ready') {
      final pid = m['projectId'];
      if (pid is String) _markReady(pid);
    } else if (type == 'agent:projects') {
      final projects = m['projects'];
      if (projects is List) {
        final running = <String>{};
        for (final p in projects) {
          if (p is Map<String, dynamic>) {
            final pid = p['projectId'];
            if (pid is String && p['running'] == true) running.add(pid);
          }
        }
        // The advert is the agent's COMPLETE dialable catalog: a project it
        // does not list as running is not ready, even if an earlier ready
        // notice said otherwise (a restart re-attached it, or it was
        // stopped).
        for (final pid in Set<String>.of(_readyProjects)) {
          if (!running.contains(pid)) _markNotReady(pid);
        }
        for (final pid in running) {
          _markReady(pid);
        }
      }
    } else if (type == 'control:result' &&
        m['ok'] == false &&
        m['verb'] == 'project:start') {
      // A rejected project:start (for example NOT_ALLOWED / NOT_READY) —
      // fail the pending bind with the real reason instead of letting it run
      // out its blind timeout. The `verb` match is load-bearing: the bridge
      // echoes `projectId` on EVERY failed control-plane verb, so matching on
      // `ok:false` alone would let an unrelated rejection kill a healthy
      // bind with a bogus code.
      final pid = m['projectId'];
      if (pid is String) {
        final waiter = _readyWaiters.remove(pid);
        if (waiter != null && !waiter.isCompleted) {
          final err = m['error'];
          waiter.completeError(
            ProjectBindException(
              err is Map && err['code'] is String
                  ? err['code'] as String
                  : 'UNKNOWN',
              err is Map && err['message'] is String
                  ? err['message'] as String
                  : '',
            ),
          );
        }
      }
    }
  }

  /// Marks [projectId] ready and resolves whoever is waiting for that. When
  /// this is a fresh transition (not already ready) and a live transport for
  /// the project is sitting unbound with no bind in flight, opportunistically
  /// starts its (re)open — the "becomes ready while unbound" case in
  /// [openProject]'s doc.
  void _markReady(String projectId) {
    final isNewlyReady = _readyProjects.add(projectId);
    final waiter = _readyWaiters.remove(projectId);
    if (waiter != null && !waiter.isCompleted) waiter.complete();
    if (!isNewlyReady || _disposed) return;
    final st = _streams[projectId];
    if (st == null || st._bound || st._bindInFlight != null) return;
    final builder = projectStartMessageBuilder;
    unawaited(
      st
          ._ensureBound(
            builder == null ? null : builder(projectId),
            kProjectStartAllowance,
          )
          .catchError((_) => st),
    );
  }

  void _markNotReady(String projectId) => _readyProjects.remove(projectId);

  void _handleSessionFrame(Map<String, dynamic> json, String? frameId) {
    switch (json['type']) {
      case kSessionPing:
        unawaited(_sendSessionFrame({'type': kSessionPong}).catchError((_) {}));
        break;
      case kSessionPong:
        _missedPongs = 0;
        break;
      default:
        _dropped('rx', 'unknown-session-frame', frameId: frameId);
    }
  }

  Future<void> _sendSessionFrame(Map<String, dynamic> obj) async {
    final type = obj['type'] as String?;
    if (!_established) {
      _dropped('tx', 'no-established-session', channel: 'control', msgType: type);
      // This path carries ping and pong — the frames the peer reads as proof
      // we are alive. Losing one is indistinguishable at the far end from a
      // link that has gone dead, so it must never be diagnosed only from an
      // unarmed tap.
      _log(
        RelayLogLevel.warn,
        'session frame dropped — no session',
        fields: {'msgType': type},
      );
      return;
    }
    final ct = Uint8List.fromList(utf8.encode(jsonEncode(obj)));
    if (!relay.isDispatchAllowed) return;
    final outcome = await relay.sendRecord(ct);
    if (outcome != PeerSendOutcome.accepted || !_established) {
      // The session went down between the send and its outcome.
      return;
    }
    // Liveness frames are the cheapest signal that a session is alive at all —
    // a capture where ping goes out and pong never comes back is the whole
    // diagnosis for a silently dead socket.
    _emitSessionFrameRow('tx', type, frameId: _frameId(ct), bytes: ct.length);
  }

  Future<void> dispose() async {
    _disposed = true;
    _handshaker.abort();
    _stopLiveness();
    await _msgSub?.cancel();
    await _stateSub?.cancel();
    // Before the transports: a project still waiting on its ready notice
    // must fail now, not hold its transport's dispose until the deadline.
    for (final w in _readyWaiters.values) {
      if (!w.isCompleted) w.completeError(StateError('session disposed'));
    }
    _readyWaiters.clear();
    for (final s in List<StreamTransport>.of(_streams.values)) {
      await s.dispose();
    }
    _streams.clear();
    _readyProjects.clear();
    _tunnelSlots.failAll();
    _uploadSlots.failAll();
    _rpcSlots.failAll();
    await _sessionDown.close();
    await _messageTooLarge.close();
    await _projectStreamEvents.close();
    if (!_firstEstablished.isCompleted) {
      _firstEstablished.completeError(StateError('session disposed'));
    }
  }

  // --- terminal-attachment / tunnel / upload slot pools ---------------------

  /// Terminal attachments fail fast over the cap (`CAP_EXCEEDED`) instead of
  /// stalling on `openBi` against the bridge's own per-peer limit. Tunnel
  /// (tunnel-tcp) and upload streams instead wait FIFO: a page load opens
  /// more parallel connections than any cap, and that is not the user's error.
  final _terminalSlots = _StreamSlots(kStreamMaxTerminalAttachmentsPerPeer);
  final _tunnelSlots = _StreamSlots(kStreamMaxTunnelStreamsPerPeer);
  final _uploadSlots = _StreamSlots(kStreamMaxUploadStreamsPerPeer);

  /// rpc streams fail fast over the cap: the caller falls back to the project
  /// stream, which is always better than queueing behind eight slow replies.
  final _rpcSlots = _StreamSlots(kStreamMaxRpcStreamsPerPeer);

  /// Begin driving the session: subscribe to the socket and liveness.
  /// Call once, right after construction.
  ///
  /// Deliberately does NOT start a handshake. The connection supervisor climbs
  /// the ladder and calls [ensureEstablished] once the agent is reachable —
  /// having two components decide when to handshake is what the level-triggered
  /// supervisor replaced.
  void start() {
    _msgSub = relay.messageStream.listen(_onSessionRecord);
    _stateSub = relay.payloadStateStream.listen(_onState);
  }

  /// Drive ONE handshake attempt unless the session is already established (or
  /// an attempt is already running, in which case this joins it).
  ///
  /// Resolves only once [isEstablished] reads true, and throws
  /// [HandshakeException] otherwise: the caller scores a step that "succeeded"
  /// onto a still-broken rung as a failure, so resolving early would turn a
  /// healthy session into a give-up.
  Future<void> ensureEstablished() async {
    if (_disposed) throw StateError('session disposed');
    if (_established) return;
    await (_handshakeFuture ?? _runHandshake());
    if (!_established) {
      throw HandshakeException('E2E handshake attempt did not establish');
    }
  }
}

/// Time left before [deadline], floored at zero — a negative [Duration] passed
/// to `Future.timeout` is not a meaningful budget.
Duration _remainingUntil(DateTime deadline) {
  final left = deadline.difference(DateTime.now());
  return left.isNegative ? Duration.zero : left;
}

/// Completes when [future] settles or [wait] elapses, whichever is first —
/// never with [future]'s error, since a caller bounded by [wait] only wants to
/// know when to stop waiting. [future] itself is never cancelled and keeps
/// running to its own conclusion; the timer is cancelled the moment it
/// settles, so it never outlives this call.
Future<void> _firstOf(Future<void> future, Duration wait) {
  final completer = Completer<void>();
  Timer? timer;
  void settle() {
    timer?.cancel();
    if (!completer.isCompleted) completer.complete();
  }

  future.then((_) => settle(), onError: (Object _) => settle());
  timer = Timer(wait, settle);
  return completer.future;
}

/// One capped pool of stream slots, shared by the terminal, tunnel and upload
/// exchanges. [tryTake] fails fast (terminal attachments: `CAP_EXCEEDED`
/// beats stalling on `openBi` against the bridge's own limit); [acquire]
/// queues FIFO instead (tunnel and upload: a batch of requests past the cap
/// is not the user's error). [Map] insertion order is what makes the FIFO
/// order — the oldest waiter is always `_waiters.keys.first`.
class _StreamSlots {
  _StreamSlots(this._cap);

  final int _cap;
  int _held = 0;
  final _waiters = <Object, Completer<bool>>{};

  bool tryTake() {
    if (_held >= _cap) return false;
    _held++;
    return true;
  }

  /// `true` once [owner] holds a slot; `false` if [cancelWait] or [failAll]
  /// settles the wait first — the caller distinguishes those (`CANCELLED` vs
  /// `TRANSPORT_CLOSED`) itself, since only it knows which one happened. A
  /// free slot is granted synchronously so the open frame leaves in the same
  /// turn as the call, with no microtask for a racing cancel.
  FutureOr<bool> acquire(Object owner) {
    if (_held < _cap) {
      _held++;
      return true;
    }
    final completer = Completer<bool>();
    _waiters[owner] = completer;
    return completer.future;
  }

  /// No-op once [owner]'s wait has already resolved (a slot was granted, or
  /// [failAll] already failed it).
  void cancelWait(Object owner) {
    final completer = _waiters.remove(owner);
    if (completer != null && !completer.isCompleted) completer.complete(false);
  }

  /// Hands the freed slot straight to the oldest waiter instead of just
  /// decrementing the count: a waiter that never gets told a slot is free
  /// would otherwise starve behind every open that came before it.
  void release() {
    if (_waiters.isNotEmpty) {
      final owner = _waiters.keys.first;
      final completer = _waiters.remove(owner)!;
      completer.complete(true);
      return;
    }
    if (_held > 0) _held--;
  }

  void failAll() {
    for (final w in _waiters.values) {
      if (!w.isCompleted) w.complete(false);
    }
    _waiters.clear();
  }
}

/// The session-stream (control-plane) or one project's [AgentTransport] view
/// over a [MachineSession]. Services and `BufferedAgentTransport` RPC
/// plumbing address it like any other transport; `send()` delegates to the
/// session (control) or to this project's own native stream, and
/// `dispatchFromSession` receives only this transport's decoded messages.
class StreamTransport extends BufferedAgentTransport {
  final MachineSession session;

  /// Null for the control (session-stream) transport; the project id for a
  /// project transport. Fixed for the transport's lifetime — a project's
  /// identity IS its stream now, so there is nothing left to re-point after a
  /// restart.
  final String? projectId;

  StreamTransport._control(this.session) : projectId = null, _bound = true;

  StreamTransport._project(this.session, String this.projectId)
    : _bound = false;

  /// Diagnostic and eval handle only — `"0"` for control, else [projectId].
  String get streamId => projectId ?? kSessionStreamLabel;

  /// `true` for control, always. For a project, `true` only while its native
  /// stream is open and its first `stream-ready` record has arrived.
  bool _bound;
  bool get isProjectBound => _bound;

  // --- project-stream state (unused, and always default, for control) ------

  PeerStream? _peerStream;
  bool _disposed = false;
  bool _openNotified = false;
  Completer<void>? _bindInFlight;
  Completer<void>? _disposeDrained;
  PeerStream? _drainingStream;

  /// Completes once this transport has left the session's registry — what a
  /// racing [MachineSession.openProject] waits on before opening fresh.
  final Completer<void> _removed = Completer<void>();
  Timer? _reopenTimer;
  int _reopenAttempt = 0;
  Future<void> _sendChain = Future<void>.value();

  /// Per-project-stream health accounting (meaningful only when [projectId]
  /// is non-null). Bumped on every fresh bind so an outcome from a binding
  /// this transport has since left behind — a superseded reopen — can never
  /// count against the current one.
  int _bindEpoch = 0;

  /// Consecutive health resets with no answered RPC in between — what
  /// [_onOpen] uses to back the reopen off instead of hammering a stream that
  /// keeps timing out.
  int _healthResets = 0;

  /// The one `stream.ping` allowed in flight; concurrent unanswered requests
  /// share it instead of each asking the same question.
  Future<void>? _probeInFlight;

  /// Calls riding their own rpc stream, by rpc id. They share [pending] with
  /// the project stream's calls but are not that stream's to fail: it ending
  /// or being reset says nothing about a different stream's reply.
  final Map<String, _RpcAttempt> _ownStreamCalls = {};
  final Map<String, _StreamRpcExchange> _rpcExchanges = {};

  /// Diagnostic handle: rpc exchanges this transport still tracks. Each holds
  /// its encoded request until it ends, so this returns to zero once no
  /// own-stream call is in flight.
  int get liveRpcExchangeCount => _rpcExchanges.length;

  /// [MachineSession.openProject] calls currently waiting on this transport.
  int _openCallers = 0;

  /// [MachineSession.openProject] successes on this transport not yet given
  /// back through [release].
  int _holders = 0;

  /// Set once an [MachineSession.openProject] call has returned this
  /// transport to a caller.
  bool _handedOut = false;

  @override
  bool get isLocal => false;

  // A stream stays TransportState.connected across a session-down window (the
  // socket may be fine; only the peer session drops), so the base "connected ==
  // established" is wrong here — a hydrator firing then would send into
  // nothing. The live peer session (and, for a project, its own bound stream)
  // is the truth.
  @override
  bool get isEstablished =>
      projectId == null ? session.isEstablished : (session.isEstablished && _bound);

  @override
  Future<void> connect() async {
    setState(TransportState.connected);
    // A project transport's pull belongs to its bind (see [_onOpen]); an
    // unbound one has nothing to pull yet.
    if (projectId != null) return;
    // Seed durable state — but only when the session can carry the request:
    // without keys sendOnSession drops it and the RPC would burn its full
    // timeout to report what is already known. Nothing is lost, since every
    // attached stream is refreshed on each (re)establish.
    if (!session.isEstablished) return;
    await _fetchSnapshot(wait: session.snapshotTimeout * 2);
  }

  @override
  Future<void> send(
    Map<String, dynamic> message, {
    String channel = 'control',
  }) => trySend(message, channel: channel).then((_) {});

  @override
  Future<SendOutcome> trySend(
    Map<String, dynamic> message, {
    String channel = 'control',
  }) => projectId == null
      ? session.sendOnSessionWithOutcome(message, channel)
      : _sendProject(message, channel);

  // --- project-stream bind / reopen ----------------------------------------

  /// Ensures this project transport is bound, sharing one in-flight attempt.
  /// A no-op (returns immediately) for the control transport.
  Future<StreamTransport> _ensureBound(
    Map<String, dynamic>? startMessage,
    Duration timeout,
  ) async {
    final deadline = DateTime.now().add(timeout);
    while (true) {
      if (projectId == null || _bound) return this;
      final inFlight = _bindInFlight;
      if (inFlight == null) break;
      try {
        await inFlight.future.timeout(_remainingUntil(deadline));
        return this;
      } on TimeoutException {
        // The shared attempt ran under the FIRST caller's deadline. A caller
        // that joined it with time to spare runs its own attempt rather than
        // inheriting a shorter caller's give-up; any other failure is the
        // bridge's answer and is shared as is.
        if (_disposed || startMessage == null) rethrow;
        if (!DateTime.now().isBefore(deadline)) rethrow;
      } on ProjectBindException catch (e) {
        // The leader's own wait for the project ran out, which is its deadline
        // and not this caller's.
        if (e.code != 'E_TIMEOUT' || _disposed || startMessage == null) rethrow;
        if (!DateTime.now().isBefore(deadline)) rethrow;
      }
    }

    _reopenTimer?.cancel();
    _reopenTimer = null;
    final completer = Completer<void>();
    completer.future.ignore();
    _bindInFlight = completer;
    Object? error;
    StackTrace? stack;
    try {
      await _attemptBind(startMessage, _remainingUntil(deadline));
    } catch (e, s) {
      error = e;
      stack = s;
    }
    if (identical(_bindInFlight, completer)) _bindInFlight = null;
    if (error != null) {
      completer.completeError(error, stack);
      if (!_disposed && !_bound) _scheduleReopen();
      Error.throwWithStackTrace(error, stack!);
    }
    completer.complete();
    return this;
  }

  Future<void> _attemptBind(
    Map<String, dynamic>? startMessage,
    Duration timeout,
  ) async {
    final pid = projectId!;
    final deadline = DateTime.now().add(timeout);
    // A no-op await once the session is already established — [openProject]
    // can be called before that first happens.
    try {
      await session._firstEstablished.future.timeout(_remainingUntil(deadline));
    } on TimeoutException {
      throw StateError('openProject: session not established');
    }
    var retriedNotReady = false;
    while (true) {
      if (_disposed) throw StateError('transport disposed');
      if (!session._readyProjects.contains(pid)) {
        if (startMessage == null) {
          throw ProjectBindException(
            'NOT_READY',
            'project is not ready; wait for stream-ready',
          );
        }
        await _awaitProjectReady(pid, startMessage, deadline);
      }
      PeerStream stream;
      try {
        stream = await session.relay
            .openStream(
              ProjectStreamOpen(pid),
              maxRecordBytes: kStreamProjectBridgeRecordMaxBytes,
              maxQueuedBytes: kProjectStreamMaxQueuedBytes,
            )
            .timeout(_remainingUntil(deadline));
      } catch (e) {
        throw ProjectBindException('STREAM_OPEN_FAILED', '$e');
      }
      if (_disposed) {
        _quietly(stream.reset());
        throw StateError('transport disposed');
      }
      _peerStream = stream;
      final outcome = await _bindOverStream(stream, pid, deadline);
      if (outcome == _BindOutcome.bound) return;
      // outcome == _BindOutcome.notReadyRetry. The bridge has no live core
      // for the project, so the ready mark this open trusted is stale: clear
      // it so the retry re-sends project:start instead of reopening at once.
      if (identical(_peerStream, stream)) _peerStream = null;
      session._markNotReady(pid);
      if (retriedNotReady || startMessage == null) {
        throw ProjectBindException(
          'NOT_READY',
          'project is not ready; wait for stream-ready',
        );
      }
      retriedNotReady = true;
    }
  }

  Future<void> _awaitProjectReady(
    String pid,
    Map<String, dynamic> startMessage,
    DateTime deadline,
  ) async {
    final waiter = session._readyWaiters.putIfAbsent(pid, () {
      final c = Completer<void>();
      c.future.ignore();
      return c;
    });
    // A raw TimeoutException would be taken by a joiner in [_ensureBound] for
    // its own deadline running out, when it is the leader's ready-wait.
    try {
      await session
          .sendOnSession(startMessage, 'control')
          .timeout(_remainingUntil(deadline));
      await waiter.future.timeout(_remainingUntil(deadline));
    } on TimeoutException {
      throw ProjectBindException('E_TIMEOUT', 'project did not start in time');
    }
  }

  /// Starts the persistent read loop over [stream] and resolves once its
  /// FIRST record settles the bind (or the stream ends before one arrives).
  Future<_BindOutcome> _bindOverStream(
    PeerStream stream,
    String pid,
    DateTime deadline,
  ) async {
    final firstCompleter = Completer<_BindOutcome>();
    unawaited(_runStream(stream, pid, firstCompleter));
    try {
      return await firstCompleter.future.timeout(_remainingUntil(deadline));
    } on TimeoutException {
      // Settled first so a `stream-ready` arriving after this give-up is
      // refused by the read loop rather than binding a stream nobody awaits.
      if (!firstCompleter.isCompleted) {
        firstCompleter.completeError(StateError('bind timed out'));
      }
      _quietly(stream.reset());
      // Let go of it: a transport disposed from here on would otherwise wait
      // for the end of a stream it already reset.
      if (identical(_peerStream, stream)) _peerStream = null;
      throw ProjectBindException(
        'E_TIMEOUT',
        'project stream bind timed out',
      );
    }
  }

  /// The one continuous read loop for a project's native stream: the first
  /// record settles [firstCompleter] (bound / refused / a protocol
  /// violation), and every record after that is ordinary traffic —
  /// mirrors `_StreamTerminalAttachment._readRecords`'s "first flag inside one
  /// loop" shape.
  Future<void> _runStream(
    PeerStream stream,
    String pid,
    Completer<_BindOutcome> firstCompleter,
  ) async {
    var first = true;
    try {
      await for (final record in stream.records) {
        if (first) {
          first = false;
          final refusal = StreamRefused.tryDecode(record);
          if (refusal != null) {
            if (refusal.code == StreamRefusedCode.notReady) {
              if (!firstCompleter.isCompleted) {
                firstCompleter.complete(_BindOutcome.notReadyRetry);
              }
            } else if (!firstCompleter.isCompleted) {
              firstCompleter.completeError(
                ProjectBindException(refusal.code.wireValue, refusal.message),
              );
            }
            continue;
          }
          final json = _tryDecodeJsonRecord(_safeUtf8Decode(record));
          if (json != null &&
              json['type'] == 'stream-ready' &&
              json['projectId'] == pid) {
            // A bind that already gave up (timeout) or a stream a later open
            // has replaced must not bind: the transport would then carry a
            // stream no attempt owns while the bridge holds a second binding.
            if (_disposed ||
                firstCompleter.isCompleted ||
                !identical(_peerStream, stream)) {
              _quietly(stream.reset());
              if (!firstCompleter.isCompleted) {
                firstCompleter.completeError(StateError('transport disposed'));
              }
              continue;
            }
            _bound = true;
            if (!firstCompleter.isCompleted) {
              firstCompleter.complete(_BindOutcome.bound);
            }
            _onOpen();
            continue;
          }
          // A first record that is neither `stream:refused` nor a
          // `stream-ready` naming this project is a protocol error:
          // reset our send half and fail the bind.
          _quietly(stream.reset());
          if (!firstCompleter.isCompleted) {
            firstCompleter.completeError(
              ProjectBindException(
                'INVALID_RECORD',
                'unexpected first record on project stream',
              ),
            );
          }
          continue;
        }
        // Records still buffered on a stream this transport has let go of
        // (session loss, a replacement open) belong to no live binding.
        if (!_bound || !identical(_peerStream, stream)) continue;
        _onProjectRecord(record);
      }
    } catch (_) {
      // The peer's half ending as an error reads the same as a clean FIN
      // here — there is nothing more to distinguish once the stream is gone.
    }
    if (!firstCompleter.isCompleted) {
      firstCompleter.completeError(
        ProjectBindException(
          'STREAM_ENDED',
          'project stream closed before it bound',
        ),
      );
    }
    _onStreamEnded(stream);
  }

  void _onProjectRecord(Uint8List record) {
    final text = _safeUtf8Decode(record);
    if (text == null) {
      session._dropped(
        'rx',
        'bad-record',
        channel: 'control',
        streamId: streamId,
        streamKind: 'project',
      );
      return;
    }
    _dispatchProjectMessage(text);
  }

  void _dispatchProjectMessage(String text) {
    final json = _tryDecodeJsonRecord(text);
    if (json == null) {
      session._dropped(
        'rx',
        'bad-record',
        channel: 'control',
        streamId: streamId,
        streamKind: 'project',
      );
      return;
    }
    dispatchFromSession(json, 'control');
  }

  Future<SendOutcome> _sendProject(
    Map<String, dynamic> message,
    String channel,
  ) {
    final result = _sendChain.then((_) => _doSendProject(message, channel));
    // The chain keeps only completion order: one link's throw must not reject
    // every later send behind it.
    _sendChain = result.then<void>((_) {}, onError: (Object _) {});
    return result;
  }

  /// Never throws: `trySend` promises that, so an unencodable message or a
  /// throwing diagnostic hook reports [SendOutcome.failed] instead.
  Future<SendOutcome> _doSendProject(
    Map<String, dynamic> message,
    String channel,
  ) async {
    try {
      return await _writeProject(message, channel);
    } catch (_) {
      return SendOutcome.failed;
    }
  }

  Future<SendOutcome> _writeProject(
    Map<String, dynamic> message,
    String channel,
  ) async {
    final type = message['type'] is String ? message['type'] as String : null;
    if (!_bound) {
      // The snapshot pull at the next bind is the reconnect contract.
      session._dropped(
        'tx',
        'no-project-stream',
        channel: channel,
        streamId: streamId,
        streamKind: 'project',
        msgType: type,
      );
      return SendOutcome.notConnected;
    }
    final stream = _peerStream;
    // Defensive: `_bound` implies a live stream.
    if (stream == null) return SendOutcome.notConnected;
    final plaintext = jsonEncode(message);
    final bytes = utf8ByteLength(plaintext);
    if (bytes > kStreamProjectAppRecordMaxBytes) {
      session._dropped(
        'tx',
        'message-too-large',
        channel: channel,
        streamId: streamId,
        streamKind: 'project',
        msgType: type,
        detail: {'bytes': bytes},
      );
      if (!session._messageTooLarge.isClosed) {
        session._messageTooLarge.add(MessageTooLarge(type, bytes));
      }
      return SendOutcome.tooLarge;
    }
    if (!_bound || !identical(_peerStream, stream)) {
      return SendOutcome.notConnected;
    }
    PeerSendOutcome outcome;
    try {
      outcome = await stream.send(Uint8List.fromList(utf8.encode(plaintext)));
    } catch (_) {
      _quietly(stream.reset());
      return SendOutcome.failed;
    }
    if (outcome != PeerSendOutcome.accepted) {
      // A dropped SendStream FINs; every error path resets explicitly. The
      // read loop observes the resulting end and runs `_onStreamEnded`.
      _quietly(stream.reset());
      return SendOutcome.failed;
    }
    return SendOutcome.accepted;
  }

  /// Fresh bind (first ever, or a reopen): bump the epoch that fences RPC
  /// timeout/answer accounting to THIS binding, reset backoff unless a
  /// still-unanswered run of health resets says the stream keeps failing,
  /// tell [MachineSession.projectStreamEvents], then begin the establishment
  /// (see [_establish]).
  ///
  /// A stream that keeps failing its ping therefore reopens at 1 s, 2 s, 4 s …
  /// up to [kProjectStreamReopenMaxBackoff] instead of hammering at 1 s; the
  /// first answered RPC ([_noteAnswered]) clears [_healthResets] again.
  void _onOpen() {
    _bindEpoch++;
    if (_healthResets == 0) _reopenAttempt = 0;
    if (!_openNotified) {
      _openNotified = true;
      if (!session._projectStreamEvents.isClosed) {
        session._projectStreamEvents.add((projectId: projectId!, open: true));
      }
    }
    _establish();
  }

  /// Idempotent "the stream is not open any more" notice — called from BOTH
  /// [_onConnectionLost] (session loss) and [_onStreamEnded] (the stream's own
  /// end), whichever fires first; the other becomes a no-op.
  void _emitClosed() {
    if (!_openNotified) return;
    _openNotified = false;
    if (!session._projectStreamEvents.isClosed) {
      session._projectStreamEvents.add((projectId: projectId!, open: false));
    }
  }

  /// Eager, synchronous state reset when the whole session dies — see
  /// `MachineSession._teardownSession`. Letting go of [_peerStream] here makes
  /// the dying stream's own later end a stale one [_onStreamEnded] ignores.
  void _onConnectionLost() {
    if (projectId == null) return;
    _reopenTimer?.cancel();
    _reopenTimer = null;
    _bound = false;
    _peerStream = null;
    _emitClosed();
    noteEstablishedChanged();
  }

  /// The read loop ended (peer FIN/reset, connection loss, or our own
  /// disposal draining out). Frees the slot and schedules a reopen — unless
  /// disposed (frees for good) or the session is currently down. A session
  /// establishes at most once per [MachineSession] (a fresh connection gets a
  /// fresh session object), so a stream that outlives its session's teardown
  /// has nothing left to reopen against.
  ///
  /// Only the end of the CURRENT stream counts: a refused, timed-out or
  /// session-lost stream can end long after a newer one took its place, and
  /// acting on it would unbind the live stream.
  void _onStreamEnded(PeerStream stream) {
    if (_disposed) {
      if (identical(_peerStream, stream)) _peerStream = null;
      if (identical(_drainingStream, stream)) {
        _drainingStream = null;
        session._removeTransport(this);
        _disposeDrained?.complete();
        _disposeDrained = null;
      }
      return;
    }
    if (!identical(_peerStream, stream)) return;
    _bound = false;
    _peerStream = null;
    _emitClosed();
    noteEstablishedChanged();
    // Replies on this stream can no longer arrive; waiting out each timeout
    // would only delay the caller learning that.
    _failProjectStreamPending(
      code: 'E_STREAM_RESET',
      message: 'project stream ended',
    );
    session._markNotReady(projectId!);
    // A bind in flight owns its own failure and reopen.
    if (session.isEstablished && _bindInFlight == null) _scheduleReopen();
  }

  /// Schedules a self-driven reopen with growing backoff. A no-op with no
  /// [MachineSession.projectStartMessageBuilder]: without one to build a fresh
  /// `project:start`, this stream can only be reopened by a ready notice (see
  /// `MachineSession._markReady`).
  void _scheduleReopen() {
    if (projectId == null || _disposed || _bound) return;
    final builder = session.projectStartMessageBuilder;
    if (builder == null) return;
    _reopenTimer?.cancel();
    final delay = _nextReopenDelay();
    _reopenTimer = Timer(delay, () {
      _reopenTimer = null;
      unawaited(
        _ensureBound(builder(projectId!), kProjectStartAllowance)
            .catchError((_) => this),
      );
    });
  }

  Duration _nextReopenDelay() {
    final shift = _reopenAttempt.clamp(0, 8);
    if (_reopenAttempt < 8) _reopenAttempt++;
    final ms = kProjectStreamReopenInitialBackoff.inMilliseconds * (1 << shift);
    return Duration(
      milliseconds: ms.clamp(
        kProjectStreamReopenInitialBackoff.inMilliseconds,
        kProjectStreamReopenMaxBackoff.inMilliseconds,
      ),
    );
  }

  // --- RPC / hydration (shared by control and project transports) ----------

  @override
  Future<Map<String, dynamic>> request(
    String method, {
    Map<String, dynamic>? params,
    Duration timeout = RpcDeadline.fast,
    bool viaOwnStream = false,
    String? idempotencyKey,
  }) {
    if (viaOwnStream && projectId != null && !session._rpcStreamsUnsupported) {
      return _requestOnOwnStream(method, params, timeout, idempotencyKey);
    }
    return _requestOnStream(method, params, timeout, idempotencyKey);
  }

  /// A call on this transport's ordered stream. An answer, even an error one,
  /// proves the stream carries traffic; a fast call left unanswered asks the
  /// stream itself with one `stream.ping` before anything is torn down, since
  /// a single slow reply says nothing about the stream. The control transport
  /// and long-deadline calls (the snapshot pull) never probe: their silence is
  /// not evidence about the stream.
  Future<Map<String, dynamic>> _requestOnStream(
    String method,
    Map<String, dynamic>? params,
    Duration timeout,
    String? idempotencyKey,
  ) async {
    final epoch = (projectId != null && _bound) ? _bindEpoch : null;
    try {
      final r = await requestVia(
        method,
        params: params,
        timeout: timeout,
        idempotencyKey: idempotencyKey,
      );
      _noteAnswered(epoch);
      return r;
    } on RpcException catch (e) {
      if (e.code == 'E_TIMEOUT') {
        if (epoch != null && timeout <= RpcDeadline.fast) {
          unawaited(_probe(epoch));
        }
      } else if (classifyRpcFailure(e) == RpcFailureKind.application) {
        _noteAnswered(epoch);
      }
      rethrow;
    }
  }

  /// Reports a call that got no answer, from a caller whose failure this
  /// transport cannot see (a message verb answered by a push, not a request).
  @override
  void noteNoAnswer() {
    if (projectId == null || !_bound || _disposed) return;
    unawaited(_probe(_bindEpoch));
  }

  /// Singleflight. Never throws.
  Future<void> _probe(int epoch) {
    if (epoch != _bindEpoch || !_bound || _disposed) return Future<void>.value();
    final inFlight = _probeInFlight;
    if (inFlight != null) return inFlight;
    final probe = _runProbe(epoch);
    _probeInFlight = probe;
    // Cleared by identity: a probe that outlives a reset must not clear its
    // successor's slot.
    unawaited(
      probe.whenComplete(() {
        if (identical(_probeInFlight, probe)) _probeInFlight = null;
      }),
    );
    return probe;
  }

  Future<void> _runProbe(int epoch) async {
    try {
      await requestVia('stream.ping', timeout: RpcDeadline.probe);
      _noteAnswered(epoch);
    } on RpcException catch (e) {
      if (e.code == 'E_TIMEOUT') {
        if (epoch == _bindEpoch && _bound && !_disposed) _resetForHealth();
      } else if (classifyRpcFailure(e) == RpcFailureKind.application) {
        // A bridge that predates the ping answers E_UNKNOWN_METHOD: it
        // replied, so the stream is alive.
        _noteAnswered(epoch);
      }
    } catch (_) {
      // Nothing to conclude from a failure that is not an answer or silence.
    }
  }

  /// One call on its own rpc stream, so a large reply or a stalled project
  /// stream cannot hold it up. A refusal arrives before the bridge reads the
  /// request, so it never executed and the call is re-issued once on the
  /// project stream with its full timeout.
  Future<Map<String, dynamic>> _requestOnOwnStream(
    String method,
    Map<String, dynamic>? params,
    Duration timeout,
    String? idempotencyKey,
  ) async {
    final id = session._nextRpcId();
    final attempt = _RpcAttempt();
    _ownStreamCalls[id] = attempt;
    try {
      return await requestVia(
        method,
        params: params,
        timeout: timeout,
        idempotencyKey: idempotencyKey,
        requestId: id,
        sender: (frame) => _sendViaRpcStream(frame, attempt),
        route: 'rpc',
      );
    } on _RpcStreamRefused catch (e) {
      attempt.fallBack = true;
      attempt.refusal = e.refusal;
    } on RpcException catch (e) {
      if (e.code == 'E_TIMEOUT') _rpcExchanges[id]?.cancel();
      if (!attempt.fallBack) rethrow;
    } finally {
      _ownStreamCalls.remove(id);
    }
    _noteRpcFallback(attempt, method);
    return _requestOnStream(method, params, timeout, idempotencyKey);
  }

  void _noteRpcFallback(_RpcAttempt attempt, String method) {
    final refusal = attempt.refusal;
    // INVALID is also "duplicate id" and "malformed request", which say
    // nothing about the bridge; only its open-time wording does.
    if (refusal != null &&
        refusal.code == StreamRefusedCode.invalid &&
        refusal.message == 'invalid stream open frame') {
      session._rpcStreamsUnsupported = true;
    }
    session._log(
      RelayLogLevel.info,
      refusal != null
          ? 'rpc stream refused — using the project stream'
          : 'rpc stream unavailable — using the project stream',
      fields: {
        'method': method,
        'code': ?refusal?.code.wireValue,
        'reason': ?attempt.reason,
        'rpcStreamsUnsupported': session._rpcStreamsUnsupported,
      },
    );
  }

  Future<SendOutcome> _sendViaRpcStream(
    Map<String, dynamic> frame,
    _RpcAttempt attempt,
  ) async {
    if (!isProjectBound) return SendOutcome.notConnected;
    final record = _jsonRecord(frame);
    if (record.length > kStreamRpcAppRecordMaxBytes) return SendOutcome.tooLarge;
    final id = frame['requestId'] as String;
    final exchange = _StreamRpcExchange(
      transport: this,
      requestId: id,
      method: frame['method'] as String,
      record: record,
    );
    _rpcExchanges[id] = exchange;
    unawaited(exchange.start());
    final result = await exchange.sent;
    // Only an accepted exchange can still deliver a reply; any other has
    // nothing left to tell the transport, and keeping it would pin its encoded
    // request until the transport goes.
    if (result.kind != _RpcSendKind.accepted &&
        identical(_rpcExchanges[id], exchange)) {
      _rpcExchanges.remove(id);
    }
    switch (result.kind) {
      case _RpcSendKind.accepted:
        return SendOutcome.accepted;
      case _RpcSendKind.notConnected:
        return SendOutcome.notConnected;
      case _RpcSendKind.unavailable:
        attempt.fallBack = true;
        attempt.reason = result.reason;
        return SendOutcome.failed;
      case _RpcSendKind.refused:
        attempt.fallBack = true;
        attempt.refusal = result.refusal;
        return SendOutcome.failed;
      case _RpcSendKind.cancelled:
        return SendOutcome.failed;
    }
  }

  void _cancelRpcExchanges() {
    for (final e in List<_StreamRpcExchange>.of(_rpcExchanges.values)) {
      e.cancel();
    }
  }

  void _failPendingId(String id, Object error) {
    final c = pending.remove(id);
    if (c != null && !c.isCompleted) c.completeError(error);
  }

  /// [failAllPending] for the project stream's own calls: a call on its own
  /// rpc stream is not carried by the stream that just ended or was reset.
  void _failProjectStreamPending({
    required String code,
    required String message,
  }) {
    for (final id in List<String>.of(pending.keys)) {
      if (_ownStreamCalls.containsKey(id)) continue;
      _failPendingId(id, RpcException(code, message));
    }
  }

  @override
  void noteRequestFailed(RequestFailure failure) {
    final call = failure.route == 'rpc'
        ? _ownStreamCalls[failure.requestId]
        : null;
    // An own-stream attempt the bridge never read is re-issued on the project
    // stream, which reports its own outcome; [_noteRpcFallback] logs the
    // switch. Reporting the attempt too would show a failure for a call that
    // may well succeed.
    if (call != null && (call.fallBack || failure.code == _kRpcRefusedCode)) {
      return;
    }
    final replyBytes = failure.replyBytes ?? call?.replyBytes;
    session._log(
      failure.kind == RpcFailureKind.application
          ? RelayLogLevel.info
          : RelayLogLevel.warn,
      'request failed',
      fields: {
        'method': failure.method,
        'failure': failure.kind.name,
        'code': failure.code,
        'sent': failure.sent,
        'elapsedMs': failure.elapsedMs,
        'route': failure.route,
        'streamId': streamId,
        'projectId': projectId,
      },
    );
    session.relay.netTap?.call({
      'op': 'frame',
      'dir': 'tx',
      'kind': 'drop',
      'streamId': streamId,
      'streamKind': failure.route == 'rpc'
          ? 'rpc'
          : (projectId == null ? 'session' : 'project'),
      'msgType': 'request',
      'reason': 'request-failed',
      'detail': {
        'method': failure.method,
        'failure': failure.kind.name,
        'code': failure.code,
        'sent': failure.sent,
        'elapsedMs': failure.elapsedMs,
        'replyBytes': ?replyBytes,
      },
    });
  }

  /// No-op for the control transport (whose [epoch] is always null) or for an
  /// outcome from a binding this transport has since left behind — a
  /// superseded reopen must not clear the count the CURRENT binding is
  /// keeping.
  void _noteAnswered(int? epoch) {
    if (epoch == null || epoch != _bindEpoch) return;
    _healthResets = 0;
  }

  /// A fast call went unanswered and so did the ping that followed: reset and
  /// reopen THAT stream only, never the link — the control transport's only
  /// connection-level escape is the session ping, and a project stream wedged
  /// while every other stream is fine is not the whole session's problem.
  void _resetForHealth() {
    final stream = _peerStream;
    session._log(
      RelayLogLevel.warn,
      'project stream reset after an unanswered ping',
      fields: {
        'streamId': streamId,
        'projectId': projectId,
        'healthResets': _healthResets + 1,
      },
    );
    _healthResets++;
    if (stream != null) _quietly(stream.reset());
    _failProjectStreamPending(
      code: 'E_STREAM_RESET',
      message: 'project stream reset after an unanswered ping',
    );
    // Mirrors what `_onStreamEnded` does for the current stream: the old
    // stream's later end is then stale and ignored, and its buffered records
    // are dropped by the existing identity guard.
    _bound = false;
    _peerStream = null;
    _emitClosed();
    noteEstablishedChanged();
    session._markNotReady(projectId!);
    // A bind in flight owns its own failure and reopen.
    if (session.isEstablished && _bindInFlight == null) _scheduleReopen();
  }

  /// Delivers one decoded control- or project-stream message to this
  /// transport.
  void dispatchFromSession(Map<String, dynamic> json, String channel) =>
      dispatchDecoded(json, channel);

  /// Opens a native terminal stream.
  @override
  TerminalAttachment openTerminalAttachment({
    required String requestId,
    required String checkoutId,
    required Map<String, dynamic> subscribe,
  }) {
    final attachment = _StreamTerminalAttachment(
      transport: this,
      requestId: requestId,
      checkoutId: checkoutId,
      subscribe: subscribe,
    );
    attachment.start();
    return attachment;
  }

  /// Opens a native TCP tunnel stream.
  @override
  TunnelTcpChannel openTunnelTcp({
    required String connId,
    required int port,
    String checkoutId = 'main',
    bool probe = false,
  }) {
    final channel = _StreamTunnelTcpChannel(
      transport: this,
      connId: connId,
      port: port,
      checkoutId: checkoutId,
      probe: probe,
    );
    channel.start();
    return channel;
  }

  /// Opens a native upload stream.
  @override
  UploadExchange openUpload({
    required String requestId,
    required String projectId,
    required String checkoutId,
    required String fileName,
    required Uint8List bytes,
    String? mimeType,
    void Function(int sent, int total)? onProgress,
  }) {
    if (fileName.length > kStreamUploadMaxFileNameLength) {
      return FailedUploadExchange(const UploadFailure('INVALID_NAME'), requestId);
    }
    final exchange = _StreamUploadExchange(
      transport: this,
      requestId: requestId,
      projectId: projectId,
      checkoutId: checkoutId,
      fileName: fileName,
      bytes: bytes,
      mimeType: mimeType != null && mimeType.length <= kStreamUploadMaxMimeTypeLength
          ? mimeType
          : null,
      onProgress: onProgress,
    );
    exchange.start();
    return exchange;
  }

  @override
  void noteOrphanResponse(String? requestId, String channel) {
    session.relay.netTap?.call({
      'op': 'frame',
      'dir': 'rx',
      'kind': 'drop',
      'channel': channel,
      'streamId': streamId,
      'msgType': 'response',
      'reason': 'late-response',
      'detail': {if (requestId != null) 'requestId': requestId},
    });
  }

  /// Re-pull the durable-state snapshot now that the session (or this
  /// project's stream) is (re)bound, then re-drive the tier-3 hydrators.
  /// Order matters: the snapshot replays the durable state first, then
  /// hydrators pull the view-state the snapshot does not carry (session list,
  /// config, the reopened file, the transcript). This is the per-stream
  /// reconciliation checkpoint.
  ///
  /// The pull carries every durable frame but [_kHeavyReplayTypes], and
  /// for a remote app it is the ONLY carrier of a checkout's `agent:status` —
  /// the frame its terminal tabs are built from: `terminal:started` is not
  /// durable, the bridge republishes a checkout's status on nothing an app can
  /// trigger short of starting a session that is already running, and the next
  /// establishment is the only other re-pull.
  ///
  /// One request carries the whole pull, under [MachineSession.snapshotDeadline]
  /// — long enough that a reply landing after this call's own wait
  /// ([MachineSession.snapshotTimeout]) is still applied rather than discarded
  /// as late (see [_fetchSnapshot]). The hydrators do not depend on the
  /// snapshot having landed (a bundle built before it reads the frames live
  /// when they arrive), so they must not wait out a slow pull either.
  Future<void> refreshSnapshot() async {
    await _fetchSnapshot(wait: session.snapshotTimeout);
    replayHydrators();
  }

  /// A new establishment: the session's own for the control transport, a bind
  /// for a project transport. The epoch moves NOW, synchronously, while only
  /// the reconciliation waits for the pull ([refreshSnapshot]). A service
  /// sending in the gap stamps its request with the epoch its reply is later
  /// compared against, and a frame pushed in the gap is recorded under the
  /// establishment it actually arrived on; with the bump deferred to the
  /// pull's end, both were discarded as stale.
  void _establish() {
    beginEstablishment();
    noteEstablishedChanged();
    unawaited(refreshSnapshot());
  }

  /// Re-pull the durable state alone, leaving the tier-3 hydrators as they are.
  ///
  /// [refreshSnapshot] exists for a (re)establishment, where the view-state the
  /// snapshot does not carry is stale too. A user asking one checkout to try
  /// attaching again is not that: the hydrator replay re-asks every ACTIVE
  /// checkout for its full listing state, so routing a tap through it would
  /// answer one stalled workspace with extra round trips for every workspace
  /// on screen beside it. This carries the frame that tap is actually after —
  /// the bridge recomputes each checkout's `agent:status` while serving the
  /// pull, so the reply is no older than the tap.
  ///
  /// Shares [_fetchSnapshot]'s generation stamp, so a pull already airborne is
  /// superseded rather than duplicated. The returned future completes when
  /// the pull settles or this call's own wait elapses, whichever is first —
  /// the pull itself keeps running to [MachineSession.snapshotDeadline]
  /// regardless.
  Future<void> refreshDurableState() =>
      _fetchSnapshot(wait: session.snapshotTimeout);

  /// Stamps each pull so a superseded one's reply is discarded rather than
  /// applied: a (re)establish or a second bind starts a fresh pull on the
  /// live session, and [dispose] ends them all.
  int _snapshotGen = 0;

  /// One `state.snapshot` request, under [MachineSession.snapshotDeadline].
  /// [wait] only bounds how long THIS call waits for it — a reply landing
  /// after [wait] but before the deadline is still applied, because the
  /// request behind it is still pending. That is the point of the long
  /// deadline: a caller that cannot wait moves on, but the eventual reply is
  /// not wasted.
  Future<void> _fetchSnapshot({required Duration wait}) {
    final gen = ++_snapshotGen;
    final pull = _pullSnapshot(gen);
    return _firstOf(pull, wait);
  }

  /// The pull itself. Goes through the counted [request], so a project
  /// stream's pull counts once per binding like any other RPC. Never throws:
  /// a timeout is logged and left for the next establishment, bind or
  /// [refreshDurableState] call to re-ask; any other error leaves the cache as
  /// it is. Either way the pull ends with [endSnapshot] unless it was
  /// superseded or its connection went.
  Future<void> _pullSnapshot(int gen) async {
    const method = 'state.snapshot';
    const params = <String, dynamic>{
      'types': ['*'],
      'exclude': _kHeavyReplayTypes,
    };
    try {
      final snap = await request(
        method,
        params: params,
        timeout: session.snapshotDeadline,
      );
      // Superseded by a fresher pull, or the transport disposed while this
      // one was in flight: leave the cache, outbound and readiness snooping
      // untouched.
      if (gen != _snapshotGen || _disposed) return;
      final frames = (snap['frames'] as List?) ?? const [];
      final fresh = <InboundMessage>[];
      for (final raw in frames) {
        if (raw is Map) {
          final m = raw.cast<String, dynamic>();
          // Snapshot-replayed frames must feed the session's readiness state
          // exactly like live frames: the bridge's replay-cache dedup can
          // suppress the live re-advert after an app kill+reopen, making this
          // pull the ONLY carrier of `agent:projects{running}`. Control-plane
          // only — a project stream's own snapshot carries no adverts.
          if (projectId == null) session._snoopControl(m);
          fresh.add(InboundMessage('control', m));
        }
      }
      snapshotCache
        ..clear()
        ..addAll(fresh);
      if (!outbound.isClosed) {
        for (final m in fresh) {
          outbound.add(m);
        }
      }
      endSnapshot(answered: true);
    } on RpcException catch (e) {
      // The cache is left as it is: an unanswered pull says nothing new
      // about the durable state.
      if (e.code == 'E_TIMEOUT') {
        session._log(
          RelayLogLevel.info,
          'state.snapshot timed out',
          fields: {
            'streamId': streamId,
            'deadlineMs': session.snapshotDeadline.inMilliseconds,
          },
        );
      }
      // A fresher pull, or the next establishment's, ends the snapshot
      // instead: one that lost its connection was not unanswered.
      if (gen != _snapshotGen || _disposed || !isEstablished) return;
      endSnapshot(answered: false);
    }
  }

  /// Gives back one [MachineSession.openProject] hold on this project
  /// transport. It disposes itself once no holder is left and no open is still
  /// waiting on it: a caller superseded while its open was in flight cannot
  /// dispose a transport that a concurrent open is about to hand to someone
  /// else, yet the last one out never leaves it reopening with no owner.
  ///
  /// Only this transport goes; the session and every other stream stay. A
  /// no-op for the control transport, which no open hands out.
  Future<void> release() async {
    if (projectId == null || _disposed) return;
    if (_holders > 0) _holders--;
    if (_holders <= 0 && _openCallers == 0) await dispose();
  }

  @override
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    _snapshotGen++;
    failAllPending();
    _cancelRpcExchanges();
    clearHydrators();
    snapshotCache.clear();
    await outbound.close();
    await stateController.close();
    if (projectId == null) {
      // Control: no native stream of its own to drain.
      session._removeTransport(this);
      return;
    }
    _reopenTimer?.cancel();
    _reopenTimer = null;
    if (session._disposed) {
      // The whole session is going: no later open on it can race this
      // stream for a cap slot, and waiting on the bridge's FIN (or on a bind
      // still waiting for its first record) would let one unresponsive
      // stream hang the session's teardown.
      final stream = _peerStream;
      if (stream != null) {
        _quietly(_bindInFlight != null ? stream.reset() : stream.finish());
      }
      session._removeTransport(this);
      return;
    }
    final inFlight = _bindInFlight;
    if (inFlight != null) await inFlight.future.catchError((_) {});
    final stream = _peerStream;
    if (stream == null) {
      // Never bound, or already unbound between reopens: nothing draining
      // against the bridge's cap, so the slot is free now.
      session._removeTransport(this);
      return;
    }
    // The bridge counts this stream against its per-peer cap until it sees
    // our end AND its own half's end — the same reason as the terminal-
    // attachment carry-over: freeing the slot before the records
    // drain would let the very next openProject race that and draw a
    // spurious CAP_EXCEEDED.
    final drained = Completer<void>();
    _disposeDrained = drained;
    _drainingStream = stream;
    _quietly(stream.finish());
    await drained.future;
  }
}

/// Whole-tree frames the snapshot pull leaves out. The file tree is listed per
/// directory on demand and this app has no handler for a whole-tree frame, so
/// one folded into the pull would be megabytes (one per checkout) received
/// only to be dropped — see [StreamTransport.refreshSnapshot].
const _kHeavyReplayTypes = <String>['tree:full'];

/// Decodes [record] as UTF-8, or null on any failure — never throws.
String? _safeUtf8Decode(Uint8List record) {
  try {
    return utf8.decode(record);
  } catch (_) {
    return null;
  }
}

/// Slot-acquisition strategy for a stream kind: terminal fails fast over the
/// cap (`CAP_EXCEEDED` beats stalling on `openBi` against the bridge's own
/// limit); tunnel and upload queue FIFO instead (a batch of requests past the
/// cap is not the user's error).
enum _SlotPolicy { failFast, queue }

/// The one place the open/record/teardown skeleton for a purpose-specific
/// native stream exists. A slot from [_slots] is held until the stream's
/// records drain once a stream exists (the bridge counts the stream against
/// its cap until it sees the end, so freeing the slot early would let the
/// next open draw a spurious `CAP_EXCEEDED`), and every open/refusal/reset/end
/// reports through the same lifecycle tap.
abstract class _StreamExchange {
  _StreamExchange(
    this.transport, {
    required _StreamSlots slots,
    required _SlotPolicy policy,
    required String kind,
    required String tapId,
  }) : _slots = slots,
       _policy = policy,
       _kind = kind,
       _tapId = tapId;

  final StreamTransport transport;
  final _StreamSlots _slots;
  final _SlotPolicy _policy;
  final String _kind;
  final String _tapId;
  MachineSession get session => transport.session;

  bool _slotTaken = false;
  bool _ended = false;
  bool _recordsDone = false;
  bool _cancelRequested = false;
  // True while openStream is in flight: the bridge counts that stream against
  // its cap from the moment it exists, so the slot must outlive an abort here
  // and go only once the stream's records drain (or the open fails).
  bool _opening = false;
  PeerStream? _stream;
  StreamSubscription<Uint8List>? _recordsSub;
  bool _readPaused = false;

  bool get ended => _ended;

  // ---- per kind: only these ----

  /// The kind's open-frame fields.
  StreamOpen openFrame(String projectId);
  int get maxRecordBytes;
  int get maxQueuedBytes;
  int? get rawAfterRecords => null;

  /// Called when the first record could not be written. Return true to keep
  /// reading instead of resetting and failing `SEND_FAILED`: the rpc kind
  /// needs the bridge's refusal, which an old bridge writes and then stops
  /// reading, so the write can fail before the reason is read.
  bool keepReadingAfterSendFailure(PeerStream stream, Object? error) => false;

  /// Extra precondition beyond `projectId != null` (terminal:
  /// `NO_PROJECT_STREAM` when `!isProjectBound`).
  String? precondition() => null;

  /// The first record after the open frame; null when the kind sends none
  /// (upload — its metadata rides the open frame itself).
  Uint8List? firstRecord();

  /// Runs after the first record was accepted: the upload's slice-send loop. Backgrounds its own work and returns
  /// immediately rather than awaiting it inline — a refusal or peer end
  /// arriving mid-pump must be able to stop it, so it cannot run sequentially
  /// before the record loop below. Returns false only when it already failed
  /// the exchange synchronously (it must have reset the stream itself).
  Future<bool> afterFirstRecord(PeerStream stream) async => true;

  /// Every record after the first-record refusal check. Return false on a
  /// protocol breach; the base resets and fails with [protocolCode].
  bool onRecord(Uint8List record, {required bool first});
  String get protocolCode;

  /// The records stream ended: null on FIN, the error on reset/loss (only
  /// the raw-phase kinds, tunnel-tcp and upload, tell the two apart).
  /// May settle asynchronously; the base releases the slot only once this
  /// returns.
  FutureOr<void> onRecordsDone(Object? error);

  /// Maps a shared failure to this kind's end type. Idempotent (guarded by
  /// [ended]). [refusal] set means [code] is `REFUSED`.
  void fail(String code, {Object? error, StreamRefused? refusal});

  /// This kind's "closed locally, before it fully started" end (terminal
  /// `ClosedLocally`, tunnel-tcp/upload `CANCELLED`).
  void endCancelled();

  // ---- shared, never overridden ----

  void _releaseSlot() {
    if (!_slotTaken) return;
    _slotTaken = false;
    _slots.release();
  }

  /// Marks the exchange ended exactly once (false when it already was). The
  /// slot goes now only if no stream is still draining records.
  bool _markEnded() {
    if (_ended) return false;
    _ended = true;
    if (_recordsDone || (_stream == null && !_opening)) _releaseSlot();
    return true;
  }

  /// Backpressure for kinds that hand records to a slow consumer: pausing the
  /// records subscription stops the native reader pulling from QUIC, so flow
  /// control reaches the bridge instead of the Dart heap absorbing the burst.
  void _setReadPaused(bool paused) {
    if (_readPaused == paused) return;
    _readPaused = paused;
    final sub = _recordsSub;
    if (sub == null) return;
    if (paused) {
      sub.pause();
    } else {
      sub.resume();
    }
  }

  void tap(String reason, [Map<String, Object?>? detail]) =>
      session._tapLifecycle(_kind, _tapId, reason, detail: detail);

  /// Every Dart error path resets explicitly: a dropped send half FINs, which
  /// the bridge would read as a clean end.
  void reset(PeerStream stream) {
    tap('stream-reset');
    _quietly(stream.reset());
  }

  /// The in-band refusal a first record may carry; FINs our half when it is
  /// one, since the bridge has already FINed its own.
  StreamRefused? _refusal(PeerStream stream, Uint8List record) {
    final refusal = StreamRefused.tryDecode(record);
    if (refusal != null) {
      tap('stream-refused', {'code': refusal.code.wireValue});
      _quietly(stream.finish());
    }
    return refusal;
  }

  /// Idempotent. `close()`/`abort()`/`cancel()` of every kind call this for
  /// the "before the stream is fully open" half of cancelling; a kind whose
  /// public method needs more (terminal's finish-not-reset once open;
  /// upload's synchronous settle) overrides and calls `super.cancel()` first.
  void cancel() {
    if (_cancelRequested || _ended) return;
    _cancelRequested = true;
    _slots.cancelWait(this);
    final stream = _stream;
    if (stream != null) reset(stream);
  }

  Future<void> start() async {
    switch (_policy) {
      case _SlotPolicy.failFast:
        if (!_slots.tryTake()) {
          fail('CAP_EXCEEDED');
          return;
        }
        _slotTaken = true;
      case _SlotPolicy.queue:
        final slot = _slots.acquire(this);
        final gotSlot = slot is bool ? slot : await slot;
        if (!gotSlot) {
          if (_cancelRequested) {
            endCancelled();
          } else {
            fail('TRANSPORT_CLOSED');
          }
          return;
        }
        _slotTaken = true;
        if (_ended) {
          // The grant raced an abort that had no slot to release yet.
          _releaseSlot();
          return;
        }
        if (_cancelRequested) {
          endCancelled();
          return;
        }
    }

    final projectId = transport.projectId;
    if (projectId == null) {
      fail('NO_PROJECT');
      return;
    }
    final preconditionCode = precondition();
    if (preconditionCode != null) {
      fail(preconditionCode);
      return;
    }

    if (_cancelRequested) {
      endCancelled();
      return;
    }

    PeerStream stream;
    _opening = true;
    try {
      stream = await session.relay.openStream(
        openFrame(projectId),
        maxRecordBytes: maxRecordBytes,
        maxQueuedBytes: maxQueuedBytes,
        rawAfterRecords: rawAfterRecords,
      );
    } catch (e) {
      _opening = false;
      fail('STREAM_OPEN_FAILED', error: e);
      _releaseSlot();
      return;
    }
    _opening = false;
    tap('stream-open');
    _stream = stream;

    if (_cancelRequested) {
      reset(stream);
      endCancelled();
      await _readRecords(stream);
      return;
    }

    final first = firstRecord();
    if (first != null) {
      PeerSendOutcome? outcome;
      Object? sendError;
      try {
        outcome = await stream.send(first);
      } catch (e) {
        sendError = e;
      }
      if (_cancelRequested) {
        // cancel() already reset while the send was in flight; fall through
        // to draining rather than reporting this send's own outcome.
        await _readRecords(stream);
        return;
      }
      if (outcome != PeerSendOutcome.accepted) {
        if (keepReadingAfterSendFailure(stream, sendError)) {
          await _readRecords(stream);
          return;
        }
        reset(stream);
        fail('SEND_FAILED', error: sendError);
        await _readRecords(stream);
        return;
      }
    }

    if (!_ended) {
      final ok = await afterFirstRecord(stream);
      if (!ok) {
        await _readRecords(stream);
        return;
      }
    }

    await _readRecords(stream);
  }

  Future<void> _readRecords(PeerStream stream) async {
    var checkedRefusal = false;
    var delivered = false;
    Object? loopError;
    // An explicit subscription, not `await for`: onRecord is synchronous, so
    // the loop would never pause the source, and only a paused subscription
    // makes the native reader stop pulling.
    final finished = Completer<void>();
    final sub = stream.records.listen(
      (record) {
        // Ended already (a refusal, a protocol breach, or a mid-open
        // cancel) — keep draining without delivering so the native side's
        // completion still runs its course.
        if (_ended) return;
        if (!checkedRefusal) {
          checkedRefusal = true;
          final refusal = _refusal(stream, record);
          if (refusal != null) {
            fail('REFUSED', refusal: refusal);
            return;
          }
        }
        final first = !delivered;
        delivered = true;
        if (!onRecord(record, first: first)) {
          reset(stream);
          fail(protocolCode);
        }
      },
      onError: (Object e) {
        loopError = e;
        if (!finished.isCompleted) finished.complete();
      },
      onDone: () {
        if (!finished.isCompleted) finished.complete();
      },
      cancelOnError: true,
    );
    _recordsSub = sub;
    if (_readPaused) sub.pause();
    await finished.future;
    _recordsSub = null;
    // The bridge's half ended (FIN or reset — every kind but the raw-phase ones
    // reports this the same way either way, since Dart cannot tell them
    // apart in record mode).
    tap('stream-ended', {'end': 'fin'});
    _recordsDone = true;
    await onRecordsDone(loopError);
    _releaseSlot();
  }
}

Uint8List _jsonRecord(Map<String, dynamic> message) =>
    Uint8List.fromList(utf8.encode(jsonEncode(message)));

/// Fire-and-forget for a stream end whose failure means the link is already
/// gone: an unawaited rejection would otherwise surface as an uncaught error.
void _quietly(Future<void> future) =>
    unawaited(future.catchError((Object _) {}));

/// Awaited version of [_quietly] for a call whose completion this side must
/// wait on before proceeding (releasing the slot only once it settles).
Future<void> _quietlyAwait(Future<void> future) async {
  try {
    await future;
  } catch (_) {
    // The stream, or the connection under it, may already be gone.
  }
}

/// Decodes one record as a JSON object, or null on any failure (bad UTF-8,
/// bad JSON, not an object) — never throws.
Map<String, dynamic>? _tryDecodeJsonRecord(String? text) {
  if (text == null) return null;
  try {
    final decoded = jsonDecode(text);
    return decoded is Map<String, dynamic> ? decoded : null;
  } catch (_) {
    return null;
  }
}

/// A terminal attachment riding its own native QUIC stream. Opens
/// asynchronously and never throws: every failure — including the open
/// itself — ends [done] with a [TerminalAttachmentFailed] instead,
/// so a bridge that briefly cannot serve one attachment never surfaces
/// through [PeerLink.failureStream] or the connection supervisor.
class _StreamTerminalAttachment extends _StreamExchange
    implements TerminalAttachment {
  _StreamTerminalAttachment({
    required StreamTransport transport,
    required this.requestId,
    required this.checkoutId,
    required Map<String, dynamic> subscribe,
  }) : _subscribe = subscribe,
       super(
         transport,
         slots: transport.session._terminalSlots,
         policy: _SlotPolicy.failFast,
         kind: 'terminal',
         tapId: requestId,
       );

  @override
  final String requestId;
  @override
  final String checkoutId;
  final Map<String, dynamic> _subscribe;

  @override
  bool get isStream => true;

  final _messages = StreamController<Map<String, dynamic>>();
  final _doneCompleter = Completer<TerminalAttachmentEnd>();

  // Set by close(): before the stream exists yet, or while its open is still
  // in flight, there is nothing to finish() — only a slot and (once opened) a
  // stream to reset.
  bool _closeRequested = false;

  @override
  Stream<Map<String, dynamic>> get messages => _messages.stream;

  @override
  Future<TerminalAttachmentEnd> get done => _doneCompleter.future;

  void _end(TerminalAttachmentEnd end) {
    if (!_markEnded()) return;
    if (!_doneCompleter.isCompleted) _doneCompleter.complete(end);
    unawaited(_messages.close());
  }

  @override
  StreamOpen openFrame(String projectId) => TerminalStreamOpen(
    projectId: projectId,
    requestId: requestId,
    checkoutId: checkoutId,
  );

  @override
  int get maxRecordBytes => kStreamTerminalBridgeRecordMaxBytes;
  @override
  int get maxQueuedBytes => kTerminalAttachmentMaxQueuedBytes;

  @override
  String? precondition() => transport.isProjectBound ? null : 'NO_PROJECT_STREAM';

  @override
  Uint8List? firstRecord() => _jsonRecord(_subscribe);

  @override
  bool onRecord(Uint8List record, {required bool first}) {
    final decoded = _tryDecodeJsonRecord(_safeUtf8Decode(record));
    if (decoded == null) return false;
    if (!_messages.isClosed) _messages.add(decoded);
    return true;
  }

  @override
  String get protocolCode => 'INVALID_RECORD';

  @override
  Future<void> onRecordsDone(Object? error) async {
    await _quietlyAwait(_stream!.finish());
    _end(const TerminalAttachmentPeerEnded());
  }

  @override
  void fail(String code, {Object? error, StreamRefused? refusal}) {
    // Carry-over: never rethrown, never reported to failureStream or the
    // connection supervisor — this attachment's failures are purely local.
    _end(
      refusal != null
          ? TerminalAttachmentRefused(refusal)
          : TerminalAttachmentFailed(code, error),
    );
  }

  @override
  void endCancelled() => _end(const TerminalAttachmentClosedLocally());

  @override
  Future<void> send(Map<String, dynamic> message) async {
    if (_ended) return;
    final stream = _stream;
    if (stream == null) return; // Still opening; nothing to send onto yet.
    try {
      final outcome = await stream.send(_jsonRecord(message));
      if (outcome != PeerSendOutcome.accepted) {
        _quietly(stream.reset());
      }
    } catch (_) {
      // Never throws — mirrors the socket path's fire-and-forget send.
    }
  }

  @override
  Future<void> close() async {
    if (_closeRequested || _ended) return;
    _closeRequested = true;
    final stream = _stream;
    if (stream == null) {
      // Not yet open (or the open is still in flight) — start()'s own
      // cancel checks pick this up once `cancel()` marks it requested.
      cancel();
      return;
    }
    // Terminal is the one kind that finishes rather than resets on a local
    // close: the bridge answers a graceful `terminal:unsubscribe` sent
    // through [send] first, so there is nothing to abort mid-flight.
    _end(const TerminalAttachmentClosedLocally());
    await _quietlyAwait(stream.finish());
  }
}

/// One forwarded TCP connection riding its own native QUIC stream. Opens
/// asynchronously and never throws: every failure, including the open
/// itself, ends [ready]/[incoming] with a [TunnelExchangeFailure], so a
/// bridge that briefly cannot serve one connection never surfaces through
/// [PeerLink.failureStream] or the connection supervisor.
///
/// Half-close is not modelled: the bridge's FIN and our own [finish] both wind
/// the whole connection down, because the bridge's upstream socket cannot
/// half-close either.
class _StreamTunnelTcpChannel extends _StreamExchange
    implements TunnelTcpChannel {
  _StreamTunnelTcpChannel({
    required StreamTransport transport,
    required this.connId,
    required int port,
    required String checkoutId,
    required bool probe,
  }) : _port = port,
       _checkoutId = checkoutId,
       _probe = probe,
       super(
         transport,
         slots: transport.session._tunnelSlots,
         policy: _SlotPolicy.queue,
         kind: 'tunnel-tcp',
         tapId: connId,
       ) {
    // A caller that aborts before the reply has stopped caring about it, so
    // the CANCELLED it now carries must not surface as an unhandled error.
    _readyCompleter.future.ignore();
  }

  @override
  final String connId;
  final int _port;
  final String _checkoutId;
  final bool _probe;

  final _readyCompleter = Completer<TunnelTcpReady>();
  // Pausing the consumer pauses the QUIC reader (see _setReadPaused). A
  // cancelled listener resumes it so the stream still drains to its end.
  late final _incoming = StreamController<Uint8List>(
    onPause: () => _setReadPaused(true),
    onResume: () => _setReadPaused(false),
    onCancel: () => _setReadPaused(false),
  );

  bool _readyDelivered = false;
  bool _localFinished = false;
  bool _aborted = false;

  @override
  Future<TunnelTcpReady> get ready => _readyCompleter.future;

  @override
  Stream<Uint8List> get incoming => _incoming.stream;

  @override
  StreamOpen openFrame(String projectId) =>
      TunnelTcpStreamOpen(projectId: projectId, connId: connId);

  @override
  int get maxRecordBytes => kStreamTunnelTcpRecordMaxBytes;
  @override
  int get maxQueuedBytes => kTunnelStreamMaxQueuedBytes;
  @override
  int? get rawAfterRecords => 1;

  @override
  Uint8List? firstRecord() => _jsonRecord({
    'type': 'tunnel:tcp-open',
    'connId': connId,
    'port': _port,
    'checkoutId': _checkoutId,
    if (_probe) 'probe': true,
  });

  @override
  bool onRecord(Uint8List record, {required bool first}) {
    if (!first) {
      if (!_incoming.isClosed) _incoming.add(record);
      return true;
    }
    final json = _tryDecodeJsonRecord(_safeUtf8Decode(record));
    if (json == null || json['connId'] != connId) return false;
    switch (json['type']) {
      case 'tunnel:tcp-ready':
        final tls = json['tls'];
        _readyDelivered = true;
        if (!_readyCompleter.isCompleted) {
          _readyCompleter.complete(TunnelTcpReady(tls: tls is bool ? tls : null));
        }
        return true;
      case 'tunnel:tcp-error':
        // The bridge FINs right after; ours is only finished, not reset, since
        // nothing is in flight.
        _quietly(_stream!.finish());
        _end(
          TunnelExchangeFailure(
            'UNREACHABLE',
            message: json['message'] is String ? json['message'] as String : null,
          ),
        );
        return true;
      default:
        return false;
    }
  }

  @override
  String get protocolCode => 'PROTOCOL';

  @override
  Future<void> onRecordsDone(Object? error) async {
    if (_ended) return;
    final stream = _stream!;
    if (_cancelRequested) {
      reset(stream);
      _end(const TunnelExchangeFailure('CANCELLED'));
      return;
    }
    if (error is PeerStreamReset) {
      reset(stream);
      _end(
        const TunnelExchangeFailure('STREAM_LOST'),
        incomingError: error,
      );
      return;
    }
    if (!_readyDelivered) {
      reset(stream);
      _end(const TunnelExchangeFailure('STREAM_LOST'));
      return;
    }
    _end(null);
    await _quietlyAwait(stream.finish());
  }

  /// Ends the channel exactly once. A null [failure] is a clean FIN: [incoming]
  /// just completes. After [ready] the failure travels on [incoming] instead
  /// (as [incomingError] when given), because [ready] has already settled.
  void _end(TunnelExchangeFailure? failure, {Object? incomingError}) {
    if (!_markEnded()) return;
    if (failure != null && !_readyCompleter.isCompleted) {
      _readyCompleter.completeError(failure);
    }
    if (!_incoming.isClosed) {
      final error = incomingError ??
          (failure != null && _readyDelivered && failure.code != 'CANCELLED'
              ? failure
              : null);
      if (error != null) _incoming.addError(error);
      unawaited(_incoming.close());
    }
    // Whatever is still on the wire drains without a consumer.
    _setReadPaused(false);
  }

  @override
  void fail(String code, {Object? error, StreamRefused? refusal}) {
    _end(
      refusal != null
          ? TunnelExchangeFailure(
              code,
              refusal: refusal,
              message: refusal.message,
            )
          : TunnelExchangeFailure(code, error: error),
    );
  }

  @override
  void endCancelled() => _end(const TunnelExchangeFailure('CANCELLED'));

  @override
  Future<bool> send(Uint8List bytes) async {
    if (_ended || _localFinished || _aborted || !_readyDelivered) return false;
    final stream = _stream;
    if (stream == null) return false;
    PeerSendOutcome outcome;
    Object? sendError;
    try {
      outcome = await stream.sendRaw(bytes);
    } catch (e) {
      outcome = PeerSendOutcome.failed;
      sendError = e;
    }
    if (outcome == PeerSendOutcome.accepted) return true;
    if (!_ended) {
      reset(stream);
      fail('SEND_FAILED', error: sendError);
    }
    return false;
  }

  @override
  Future<void> finish() async {
    if (_localFinished || _aborted || _ended) return;
    _localFinished = true;
    final stream = _stream;
    if (stream == null) {
      cancel();
      return;
    }
    await _quietlyAwait(stream.finish());
  }

  @override
  void abort() {
    if (_aborted) return;
    _aborted = true;
    cancel();
    _end(const TunnelExchangeFailure('CANCELLED'));
  }
}

/// One file upload riding its own native QUIC stream: the open frame, then
/// [_bytes] raw with no framing, then FIN — the bridge answers with one
/// record (a refusal or the result) and its own FIN. Same slot-holding shape
/// as [_StreamTunnelTcpChannel]: every failure ends [result] locally.
class _StreamUploadExchange extends _StreamExchange implements UploadExchange {
  _StreamUploadExchange({
    required StreamTransport transport,
    required this.requestId,
    required String projectId,
    required String checkoutId,
    required String fileName,
    required Uint8List bytes,
    required String? mimeType,
    required void Function(int sent, int total)? onProgress,
  }) : _projectId = projectId,
       _checkoutId = checkoutId,
       _fileName = fileName,
       _bytes = bytes,
       _mimeType = mimeType,
       _onProgress = onProgress,
       super(
         transport,
         slots: transport.session._uploadSlots,
         policy: _SlotPolicy.queue,
         kind: 'upload',
         tapId: requestId,
       ) {
    // [UploadExchange.result] promises never to surface as an unhandled
    // error: a caller that fires an upload and walks away must not crash the
    // zone when the stream later ends. Listeners still see the failure.
    _resultCompleter.future.ignore();
  }

  @override
  final String requestId;
  final String _projectId;
  final String _checkoutId;
  final String _fileName;
  final Uint8List _bytes;
  final String? _mimeType;
  final void Function(int sent, int total)? _onProgress;

  final _resultCompleter = Completer<UploadStreamResult>();
  Timer? _resultTimer;

  @override
  Future<UploadStreamResult> get result => _resultCompleter.future;

  @override
  StreamOpen openFrame(String projectId) => UploadStreamOpen(
    projectId: _projectId,
    checkoutId: _checkoutId,
    requestId: requestId,
    fileName: _fileName,
    size: _bytes.length,
    mimeType: _mimeType,
  );

  @override
  int get maxRecordBytes => kStreamUploadBridgeRecordMaxBytes;
  @override
  int get maxQueuedBytes => kUploadStreamMaxQueuedBytes;

  @override
  Uint8List? firstRecord() => null;

  @override
  Future<bool> afterFirstRecord(PeerStream stream) async {
    unawaited(_sendSlices(stream));
    return true;
  }

  Future<void> _sendSlices(PeerStream stream) async {
    var sent = 0;
    for (; sent < _bytes.length; sent += kStreamRawSliceBytes) {
      if (_cancelRequested || _ended) break;
      final end = min(sent + kStreamRawSliceBytes, _bytes.length);
      final slice = Uint8List.sublistView(_bytes, sent, end);
      PeerSendOutcome outcome;
      try {
        outcome = await stream.sendRaw(slice);
      } catch (e) {
        if (_cancelRequested) return; // cancel() already reset.
        reset(stream);
        fail('SEND_FAILED', error: e);
        return;
      }
      if (_cancelRequested || _ended) break;
      if (outcome != PeerSendOutcome.accepted) {
        reset(stream);
        fail('SEND_FAILED');
        return;
      }
      _onProgress?.call(end, _bytes.length);
    }
    if (_cancelRequested) return;
    if (_ended) {
      // Settled by the bridge's result or refusal. A send half dropped
      // without an explicit end FINs, which would read as a short but
      // complete body, so an unfinished write is always reset.
      if (sent < _bytes.length) {
        reset(stream);
      } else {
        _quietly(stream.finish());
      }
      return;
    }
    await _quietlyAwait(stream.finish());
    _resultTimer = Timer(kUploadResultTimeout, () {
      if (!_ended) {
        reset(stream);
        fail('TIMEOUT');
      }
    });
  }

  @override
  bool onRecord(Uint8List record, {required bool first}) {
    if (!first) return true; // Only the first record ever matters.
    final json = _tryDecodeJsonRecord(utf8.decode(record, allowMalformed: true));
    final parsed = json == null
        ? null
        : UploadStreamResult.tryParse(json, requestId: requestId);
    if (parsed == null) return false;
    _settle(parsed);
    return true;
  }

  @override
  String get protocolCode => 'PROTOCOL';

  @override
  void onRecordsDone(Object? error) {
    if (!_ended) fail(_cancelRequested ? 'CANCELLED' : 'STREAM_ENDED');
  }

  void _settle(UploadStreamResult outcome) {
    if (!_markEnded()) return;
    _resultTimer?.cancel();
    _resultCompleter.complete(outcome);
  }

  @override
  void fail(String code, {Object? error, StreamRefused? refusal}) {
    if (!_markEnded()) return;
    _resultTimer?.cancel();
    _resultCompleter.completeError(
      UploadFailure(
        code,
        refusedCode: refusal?.code,
        message: refusal != null ? refusal.message : (error != null ? '$error' : null),
      ),
    );
  }

  @override
  void endCancelled() => fail('CANCELLED');

  @override
  void cancel() {
    if (_cancelRequested || _ended) return;
    super.cancel();
    // An upload settles synchronously: the slot stays held until the bridge's
    // half ends (it counts the stream against its cap until then), but
    // `result` itself must not wait on that drain.
    fail('CANCELLED');
  }
}

/// Where a call stood when its rpc stream could not carry it, so the caller
/// knows whether to fall back to the project stream.
class _RpcAttempt {
  /// The request never reached the bridge's handler, so the same call may be
  /// re-issued on the project stream.
  bool fallBack = false;
  StreamRefused? refusal;

  /// Why the stream could not carry the call when no refusal says so
  /// (`CAP_EXCEEDED`, `STREAM_OPEN_FAILED`, …).
  String? reason;

  /// Size of this call's error reply record, for its failure report.
  int? replyBytes;
}

const String _kRpcRefusedCode = 'E_RPC_REFUSED';

/// A bridge refusal of the rpc open, delivered through the pending call after
/// its send was accepted.
class _RpcStreamRefused extends RpcException {
  _RpcStreamRefused(this.refusal)
    : super(_kRpcRefusedCode, 'rpc stream refused: ${refusal.message}');

  final StreamRefused refusal;
}

enum _RpcSendKind { accepted, notConnected, unavailable, refused, cancelled }

class _RpcSendResult {
  const _RpcSendResult(this.kind, {this.refusal, this.reason});
  final _RpcSendKind kind;
  final StreamRefused? refusal;
  final String? reason;
}

/// One `request` riding its own native stream: the open frame, one request
/// record, FIN, then at most one response record. [sent] settles once the
/// request's fate on the way out is known, which is what arms the caller's
/// reply timer; the reply itself reaches the caller through the transport's
/// pending table like any other response.
class _StreamRpcExchange extends _StreamExchange {
  _StreamRpcExchange({
    required StreamTransport transport,
    required this.requestId,
    required this.method,
    required Uint8List record,
  }) : _record = record,
       super(
         transport,
         slots: transport.session._rpcSlots,
         policy: _SlotPolicy.failFast,
         kind: 'rpc',
         tapId: requestId,
       );

  final String requestId;
  final String method;
  final Uint8List _record;

  final _sent = Completer<_RpcSendResult>();
  Future<_RpcSendResult> get sent => _sent.future;

  bool _accepted = false;
  bool _responded = false;
  Timer? _grace;

  void _settleSent(
    _RpcSendKind kind, {
    StreamRefused? refusal,
    String? reason,
  }) {
    if (!_sent.isCompleted) {
      _sent.complete(_RpcSendResult(kind, refusal: refusal, reason: reason));
    }
  }

  @override
  StreamOpen openFrame(String projectId) =>
      RpcStreamOpen(projectId, requestId);

  // At least the bridge's largest reply: a record over this cap fails the
  // whole link, not just this stream.
  @override
  int get maxRecordBytes => kStreamRpcBridgeRecordMaxBytes;
  @override
  int get maxQueuedBytes => kStreamRpcAppRecordMaxBytes + 4;

  @override
  String? precondition() => transport.isProjectBound ? null : 'NO_PROJECT_STREAM';

  @override
  Uint8List? firstRecord() => _record;

  @override
  bool keepReadingAfterSendFailure(PeerStream stream, Object? error) {
    _grace = Timer(kRpcPreAcceptanceGrace, () {
      if (_ended) return;
      reset(stream);
      fail('SEND_FAILED', error: error);
    });
    return true;
  }

  @override
  Future<bool> afterFirstRecord(PeerStream stream) async {
    _accepted = true;
    // The record is written, which is all acceptance means: the reply timer
    // must not also wait on the FIN, and the read loop must not either, or a
    // FIN that never completes would hide a reply already on its way.
    _settleSent(_RpcSendKind.accepted);
    unawaited(
      stream.finish().catchError((Object e) {
        // A failed FIN only matters if no answer follows, which the read loop
        // then reports.
        session._log(
          RelayLogLevel.info,
          'rpc stream finish failed',
          fields: {'method': method, 'error': '$e'},
        );
      }),
    );
    return true;
  }

  @override
  bool onRecord(Uint8List record, {required bool first}) {
    // A second record, or any record when the request never left, is a
    // breach: the bridge answers once and only to a request it read.
    if (!first || !_accepted) return false;
    final json = _tryDecodeJsonRecord(_safeUtf8Decode(record));
    if (json == null ||
        json['type'] != 'response' ||
        json['requestId'] != requestId) {
      return false;
    }
    _responded = true;
    // Kept only while the call is still waiting: an orphan reply after a
    // timeout has no failure left to describe.
    if (json['ok'] != true) {
      transport._ownStreamCalls[requestId]?.replyBytes = record.length;
    }
    transport.dispatchDecoded(json, 'control');
    return true;
  }

  @override
  String get protocolCode => 'E_RPC_STREAM_ENDED';

  @override
  Future<void> onRecordsDone(Object? error) async {
    _grace?.cancel();
    if (identical(transport._rpcExchanges[requestId], this)) {
      transport._rpcExchanges.remove(requestId);
    }
    if (!_accepted) {
      // Our half never finished; the bridge's is over.
      final stream = _stream;
      if (stream != null) _quietly(stream.reset());
    }
    if (_ended) return;
    if (_responded) {
      _markEnded();
    } else {
      fail('E_RPC_STREAM_ENDED', error: error);
    }
  }

  @override
  void fail(String code, {Object? error, StreamRefused? refusal}) {
    if (!_markEnded()) return;
    _grace?.cancel();
    if (refusal != null) {
      _settleSent(_RpcSendKind.refused, refusal: refusal);
      if (_accepted) transport._failPendingId(requestId, _RpcStreamRefused(refusal));
      return;
    }
    switch (code) {
      case 'NO_PROJECT_STREAM':
        _settleSent(_RpcSendKind.notConnected);
      case 'CAP_EXCEEDED' || 'NO_PROJECT' || 'STREAM_OPEN_FAILED' || 'SEND_FAILED':
        _settleSent(_RpcSendKind.unavailable, reason: code);
      case 'CANCELLED':
        _settleSent(_RpcSendKind.cancelled);
      default:
        // Never accepted means never executed, so the project stream may carry
        // it; accepted means the bridge may have run it.
        _settleSent(
          _accepted ? _RpcSendKind.accepted : _RpcSendKind.unavailable,
          reason: code,
        );
    }
    if (_accepted) {
      transport._failPendingId(
        requestId,
        RpcException('E_RPC_STREAM_ENDED', 'rpc stream ended without a response'),
      );
    }
  }

  @override
  void endCancelled() => fail('CANCELLED');

  @override
  void cancel() {
    if (_cancelRequested || _ended) return;
    super.cancel();
    _settleSent(_RpcSendKind.cancelled);
  }
}
