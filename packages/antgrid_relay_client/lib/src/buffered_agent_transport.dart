import 'dart:async';
import 'dart:typed_data';

import 'agent_transport.dart';
import 'rpc_deadlines.dart';
import 'rpc_failure.dart';
import 'terminal_attachment.dart';
import 'tunnel_stream.dart';
import 'upload_stream.dart';

/// Channel of the [SnapshotEnd] marker. No agent frame rides it, so a reader
/// that keeps only the `control` channel never sees the marker.
const kSnapshotEndChannel = 'transport';

/// The in-band end of an establishment's durable-state (`state.snapshot`)
/// pull: put on [AgentTransport.messages] after the frames that pull carried,
/// or in their place when it ended without them.
///
/// It rides the same stream as the frames so a reader can rely on order:
/// every frame the pull carried is delivered before the marker. A reader that
/// mirrors the agent's durable state is in sync once it sees one, which is
/// what being connected alone cannot say, since the pull lands after the
/// connection is up.
class SnapshotEnd {
  static const type = 'transport:snapshot-end';

  /// Whether the agent answered the pull with its durable frames. False for a
  /// pull that timed out or was refused: a frame not delivered by then is not
  /// coming from this pull.
  final bool answered;

  const SnapshotEnd({required this.answered});

  InboundMessage toMessage() => InboundMessage(kSnapshotEndChannel, {
    'type': type,
    'answered': answered,
  });

  /// The marker [message] carries, or null for any other message.
  static SnapshotEnd? from(InboundMessage message) {
    if (message.channel != kSnapshotEndChannel) return null;
    if (message.json['type'] != type) return null;
    return SnapshotEnd(answered: message.json['answered'] == true);
  }
}

/// Shared scaffolding for [AgentTransport] implementations.
///
/// Holds the request/response correlation table, the snapshot-replay buffer,
/// and the broadcast state/message controllers that the local and native
/// transports need identically. Subclasses supply only the wire-specific
/// pieces: [connect], [send] (loopback WebSocket vs. this project's own
/// native stream), [dispose], and the decode path — which, once it has a
/// decoded frame and its channel, funnels through [dispatchDecoded].
///
/// The non-private members below ([outbound], [snapshotCache],
/// [stateController], [pending], [dispatchDecoded], [failAllPending],
/// [setState], [requestVia], [noteRequestFailed], [noteEstablishedChanged],
/// [endSnapshot])
/// are protected-by-convention: they exist for subclasses and the package's own
/// transports, and callers go through the [AgentTransport] interface. The
/// package does not depend on `package:meta`, so nothing enforces it.
abstract class BufferedAgentTransport implements AgentTransport {
  /// Live frames published to [messages] subscribers.
  final outbound = StreamController<InboundMessage>.broadcast();

  /// Durable frames replayed to every subscriber that attaches later
  /// (see [messages]).
  final snapshotCache = <InboundMessage>[];

  final stateController = StreamController<TransportState>.broadcast();

  /// In-flight RPCs keyed by `requestId`, completed by [dispatchDecoded].
  final pending = <String, Completer<Map<String, dynamic>>>{};

  TransportState _currentState = TransportState.connecting;
  int _nextRequestId = 0;

  final _establishedController = StreamController<bool>.broadcast();
  final _establishedWaiters = <Completer<void>>[];

  /// The last value emitted on [establishedChanges]. A transport is assumed
  /// not established before its first report.
  bool _lastEstablished = false;
  bool _closed = false;

  /// Tier-3 hydrator registry: idempotent view-state pulls (session list,
  /// config, the reopened file, the transcript) re-driven on every
  /// establishment — the reconciliation checkpoint. Keyed so a re-register
  /// supersedes rather than duplicates; torn down with the transport.
  final _hydrators = <String, Future<void> Function()>{};

  /// Socket-path terminal attachments — the default [openTerminalAttachment].
  /// `StreamTransport` (`machine_session.dart`) overrides it to open a native
  /// stream instead when its link supports one, falling back to this over the
  /// same `send`.
  late final SocketTerminalAttachments terminalAttachments =
      SocketTerminalAttachments((m) => send(m));

  @override
  TerminalAttachment openTerminalAttachment({
    required String requestId,
    required String checkoutId,
    required Map<String, dynamic> subscribe,
  }) => terminalAttachments.open(
    requestId: requestId,
    checkoutId: checkoutId,
    subscribe: subscribe,
  );

  /// Every socket-path transport (`LocalTransport`, `DemoTransport`, the
  /// test subclasses) inherits this: loopback never tunnels, so a preview
  /// forward against one of these fails at once instead of hanging.
  /// `StreamTransport` overrides it with the real native-stream implementation.
  @override
  TunnelTcpChannel openTunnelTcp({
    required String connId,
    required int port,
    String checkoutId = 'main',
    bool probe = false,
  }) => FailedTunnelTcpChannel(
    connId,
    const TunnelExchangeFailure('NOT_SUPPORTED'),
  );

  /// Base default: every native-stream transport (`StreamTransport`)
  /// overrides this with the real implementation. `LocalTransport` overrides
  /// it too, with the loopback `file:upload-local` exchange; this stays only
  /// for a test subclass that ignores uploads.
  @override
  UploadExchange openUpload({
    required String requestId,
    required String projectId,
    required String checkoutId,
    required String fileName,
    required Uint8List bytes,
    String? mimeType,
    void Function(int sent, int total)? onProgress,
  }) => FailedUploadExchange(const UploadFailure('NOT_SUPPORTED'));

  @override
  Stream<InboundMessage> get messages {
    final ctrl = StreamController<InboundMessage>();
    StreamSubscription<InboundMessage>? forward;
    ctrl.onListen = () {
      for (final m in snapshotCache) {
        ctrl.add(m);
      }
      forward = outbound.stream.listen(
        ctrl.add,
        onError: ctrl.addError,
        onDone: ctrl.close,
      );
    };
    ctrl.onCancel = () async {
      await forward?.cancel();
    };
    return ctrl.stream;
  }

  @override
  Stream<TransportState> get stateChanges => stateController.stream;

  @override
  TransportState get currentState => _currentState;

  /// Default: accepted once [send] returns, which hands the frame to the
  /// socket or drops it silently, so a transport whose [send] can drop without
  /// throwing overrides this with an honest answer.
  @override
  Future<SendOutcome> trySend(
    Map<String, dynamic> message, {
    String channel = 'control',
  }) async {
    if (!isEstablished) return SendOutcome.notConnected;
    try {
      await send(message, channel: channel);
      return SendOutcome.accepted;
    } catch (_) {
      return SendOutcome.failed;
    }
  }

  @override
  Future<Map<String, dynamic>> request(
    String method, {
    Map<String, dynamic>? params,
    Duration timeout = RpcDeadline.fast,
    bool viaOwnStream = false,
    String? idempotencyKey,
  }) => requestVia(
    method,
    params: params,
    timeout: timeout,
    idempotencyKey: idempotencyKey,
  );

  @override
  void noteNoAnswer() {}

  /// Goes through the virtual [request] so a subclass that routes a call
  /// somewhere else (a project transport's own stream) is honoured here too.
  @override
  Future<RemoteRequestResult<Map<String, dynamic>>> requestWithOutcome(
    String method, {
    Map<String, dynamic>? params,
    Duration timeout = RpcDeadline.fast,
    bool viaOwnStream = false,
    String? idempotencyKey,
  }) async {
    if (!isEstablished) {
      return const RemoteRequestResult.notSent();
    }
    try {
      final value = await request(
        method,
        params: params,
        timeout: timeout,
        viaOwnStream: viaOwnStream,
        idempotencyKey: idempotencyKey,
      );
      return RemoteRequestResult.confirmed(value);
    } on TimeoutException {
      // A subclass that carries the call elsewhere may surface its own wait
      // limit as a plain timeout; the frame was sent, so the outcome is unknown.
      return const RemoteRequestResult.outcomeUnknown();
    } on RpcException catch (e) {
      switch (classifyRpcFailure(e)) {
        case RpcFailureKind.notSent:
          return const RemoteRequestResult.notSent();
        case RpcFailureKind.noAnswer:
        case RpcFailureKind.lostAfterSend:
          return const RemoteRequestResult.outcomeUnknown();
        case RpcFailureKind.application:
          // A negative application response is still authoritative. Preserve
          // the bridge's typed refusal for existing callers instead of turning
          // it into a transport uncertainty.
          rethrow;
      }
    }
  }

  /// Sends one `request` frame and waits for its correlated response.
  ///
  /// Fails at once with `E_NOT_CONNECTED` when not established, and never
  /// queues. [timeout] runs from the moment [sender] reports the frame
  /// accepted, so a slow or backed-up send does not eat the answer's budget;
  /// it is also sent as `deadlineMs`. The wait for acceptance is bounded
  /// separately, by the same [timeout]: a send still unaccepted by then fails
  /// `E_TIMEOUT`, so a call waits at most twice [timeout] in all and a stalled
  /// stream still surfaces as no answer. [sender] defaults to [trySend]; a
  /// transport that carries the call elsewhere passes its own, and [requestId]
  /// when its ids must be unique beyond this transport.
  ///
  /// Every thrown failure is reported once through [noteRequestFailed].
  Future<Map<String, dynamic>> requestVia(
    String method, {
    Map<String, dynamic>? params,
    required Duration timeout,
    String? idempotencyKey,
    String? requestId,
    Future<SendOutcome> Function(Map<String, dynamic> frame)? sender,
    String route = 'stream',
  }) async {
    final watch = Stopwatch()..start();
    var sent = false;
    final id = requestId ?? 'r${_nextRequestId++}';
    try {
      if (!isEstablished) {
        throw RpcException('E_NOT_CONNECTED', 'request $method: not connected');
      }
      final completer = Completer<Map<String, dynamic>>();
      // A teardown can fail this while [sender] is still awaiting, before
      // anything listens to it below.
      completer.future.ignore();
      pending[id] = completer;
      final frame = <String, dynamic>{
        'type': 'request',
        'id': id,
        'timestamp': DateTime.now().millisecondsSinceEpoch,
        'requestId': id,
        'method': method,
        'params': ?params,
        // The bridge refuses a frame whose deadline is outside this range.
        'deadlineMs': timeout.inMilliseconds.clamp(1, 600000).toInt(),
        'idempotencyKey': ?idempotencyKey,
      };
      SendOutcome outcome;
      var acceptWaitExpired = false;
      try {
        // A send settles only once its record is written, so a peer that
        // stops reading (flow control exhausted while the link still acks)
        // would otherwise hold this call before acceptance forever, with no
        // reply timer running and nothing to tell the stream's health check.
        //
        // `then` builds a fresh `Future<SendOutcome>`: a sender's own future
        // may be a covariant `Future<Never>` (a throwing closure), whose
        // `timeout` would reject the fallback value and leave its error
        // unhandled.
        outcome = await Future<SendOutcome>.sync(
          () => (sender ?? (f) => trySend(f))(frame),
        ).then<SendOutcome>(
          (o) => o,
          onError: (Object _) => SendOutcome.failed,
        ).timeout(
          timeout,
          onTimeout: () {
            acceptWaitExpired = true;
            return SendOutcome.failed;
          },
        );
      } catch (_) {
        outcome = SendOutcome.failed;
      }
      if (acceptWaitExpired) {
        if (identical(pending[id], completer)) pending.remove(id);
        // Still queued, so it may yet go out: no answer, not "never sent".
        throw RpcException(
          'E_TIMEOUT',
          'request $method: send not accepted in time',
        );
      }
      if (outcome != SendOutcome.accepted) {
        if (identical(pending[id], completer)) pending.remove(id);
        throw switch (outcome) {
          SendOutcome.notConnected => RpcException(
            'E_NOT_CONNECTED',
            'request $method: not connected',
          ),
          SendOutcome.tooLarge => RpcException(
            'E_REQUEST_TOO_LARGE',
            'request $method: too large to send',
          ),
          _ => RpcException('E_SEND_FAILED', 'request $method: send failed'),
        };
      }
      sent = true;
      if (completer.isCompleted) return await completer.future;
      return await completer.future.timeout(
        timeout,
        onTimeout: () {
          if (identical(pending[id], completer)) pending.remove(id);
          throw RpcException('E_TIMEOUT', 'request $method timed out');
        },
      );
    } catch (e) {
      noteRequestFailed(
        RequestFailure(
          method: method,
          kind: classifyRpcFailure(e),
          code: e is RpcException ? e.code : 'E_UNKNOWN',
          sent: sent,
          elapsedMs: watch.elapsedMilliseconds,
          route: route,
          requestId: id,
        ),
      );
      rethrow;
    }
  }

  /// Called once for every failure [requestVia] throws, including a bridge
  /// refusal. Default no-op; a transport overrides it to log or tap the row.
  void noteRequestFailed(RequestFailure failure) {}

  /// Route an already-decoded frame: complete the matching pending request on a
  /// `type: 'response'`, otherwise publish it to [messages] subscribers.
  ///
  /// A late response (whose request already timed out and dropped its
  /// completer) is silently discarded — never leaked to the public stream.
  void dispatchDecoded(Map<String, dynamic> json, String channel) {
    final type = json['type'] as String?;
    if (type == 'response') {
      final requestId = json['requestId'] as String?;
      final completer = requestId != null ? pending.remove(requestId) : null;
      if (completer == null) {
        noteOrphanResponse(requestId, channel);
        return;
      }
      final ok = json['ok'] == true;
      if (ok) {
        final result =
            (json['result'] as Map?)?.cast<String, dynamic>() ?? const {};
        completer.complete(result);
      } else {
        final err = (json['error'] as Map?)?.cast<String, dynamic>();
        completer.completeError(
          _ApplicationRpcException(
            err?['code'] as String? ?? 'E_UNKNOWN',
            err?['message'] as String? ?? '',
          ),
        );
      }
      return;
    }
    // A reply belonging to an open terminal attachment is claimed there
    // instead of reaching the public stream — see [SocketTerminalAttachments.divert].
    if (terminalAttachments.divert(json)) return;
    outbound.add(InboundMessage(channel, json));
  }

  /// A `response` arrived for a request that is already gone — it timed out and
  /// dropped its completer, so the reply is discarded (never leaked to the
  /// public stream). Default no-op; a remote transport overrides it to
  /// record the frame, because "the RPC timed out and the answer landed 200ms
  /// later" is otherwise invisible at BOTH endpoints — the timeout is local,
  /// and the agent only ever saw a request it answered.
  void noteOrphanResponse(String? requestId, String channel) {}

  /// `true` once the transport can carry an RPC (and hence a hydrator's pull).
  /// The base answer — "connected" — is right for [LocalTransport] (born
  /// established, no handshake). [StreamTransport] overrides it with the peer
  /// session's live establishment, since a stream stays `connected` across a
  /// session-down window where a send would silently drop.
  bool get isEstablished => _currentState == TransportState.connected;

  @override
  Future<void> whenEstablished() {
    if (_closed) {
      return Future<void>.error(
        RpcException('E_DISPOSED', 'transport disposed'),
      );
    }
    if (isEstablished) return Future<void>.value();
    final waiter = Completer<void>();
    waiter.future.ignore();
    _establishedWaiters.add(waiter);
    return waiter.future;
  }

  @override
  Stream<bool> get establishedChanges => _establishedController.stream;

  /// Call after anything that can flip [isEstablished]: it emits on
  /// [establishedChanges] when the value differs from the last one emitted and
  /// releases [whenEstablished] callers on true. [setState] calls it; a
  /// subclass whose [isEstablished] depends on more than [currentState] calls
  /// it at every other flip.
  void noteEstablishedChanged() {
    if (_closed) return;
    final now = isEstablished;
    if (now) {
      // Released even when the value did not change: a waiter registered
      // against a flip this class was never told about must not hang.
      final waiters = List.of(_establishedWaiters);
      _establishedWaiters.clear();
      for (final w in waiters) {
        if (!w.isCompleted) w.complete();
      }
    }
    if (now == _lastEstablished) return;
    _lastEstablished = now;
    _establishedController.add(now);
  }

  int _establishmentEpoch = 0;

  @override
  int get establishmentEpoch => _establishmentEpoch;

  /// Tier-3: register [run] as the hydrator for [key] and, when the transport
  /// is already established, invoke it now. Re-invoked on every future
  /// establishment via [redriveHydrators] — that replay is the whole point:
  /// a reopened project stream re-pulls this view-state instead of leaving it
  /// stale. A
  /// re-register under the same [key] supersedes the prior run (e.g. a focus
  /// switch re-registering the same pull). [run] must be idempotent and own its
  /// OWN bounded wait + flag lifecycle (tier-3 pulls are already timed); this
  /// layer adds only the register + establishment re-drive.
  ///
  /// Returns the initial invocation's future, or a completed future when the
  /// transport isn't established yet (the run is registered for the next
  /// establishment).
  Future<void> hydrate(String key, Future<void> Function() run) {
    _hydrators[key] = run;
    if (isEstablished) return _runHydrator(run);
    return Future<void>.value();
  }

  /// Deregister the hydrator for [key] (e.g. a chat session closed). No-op if
  /// absent.
  void unhydrate(String key) => _hydrators.remove(key);

  /// A new establishment, then a replay of every registered hydrator.
  /// [LocalTransport] calls this once after connect (born established). A
  /// [StreamTransport] splits the two, because it replays only after the
  /// establishment's snapshot pull settles and the epoch cannot wait that long.
  void redriveHydrators() {
    beginEstablishment();
    replayHydrators();
  }

  /// Advance [establishmentEpoch]. Call at the moment the transport can first
  /// carry traffic on the new establishment, before anything is sent on it: a
  /// request or pushed frame stamped in between carries the previous epoch
  /// and is then discarded as stale by every service that compares it.
  void beginEstablishment() => _establishmentEpoch++;

  /// Replay every registered hydrator without advancing the epoch. One
  /// failing hydrator never blocks the others.
  void replayHydrators() {
    for (final run in _hydrators.values) {
      unawaited(_runHydrator(run));
    }
  }

  Future<void> _runHydrator(Future<void> Function() run) async {
    try {
      await run();
    } catch (_) {
      // The hydrator's own bounded run already surfaced the failure to its
      // service (flag cleared, error state set). Swallow here so one failing
      // pull can't abort the establishment replay of the others.
    }
  }

  /// Drop all registered hydrators, and end every open terminal attachment
  /// [TerminalAttachmentTransportClosed]. Call from a subclass [dispose] so
  /// the registry lifetime tracks the transport (and the warm-LRU eviction
  /// that disposes it) — every subclass already calls this first in its own
  /// [dispose], which is what lets a terminal attachment's teardown live here
  /// instead of needing its own call at each of them.
  ///
  /// Also closes [establishedChanges] and fails every [whenEstablished] waiter
  /// with `E_DISPOSED`, since this is called only from disposes.
  void clearHydrators() {
    _hydrators.clear();
    terminalAttachments.closeAll();
    if (_closed) return;
    _closed = true;
    final waiters = List.of(_establishedWaiters);
    _establishedWaiters.clear();
    for (final w in waiters) {
      if (!w.isCompleted) {
        w.completeError(RpcException('E_DISPOSED', 'transport disposed'));
      }
    }
    unawaited(_establishedController.close());
  }

  /// Fail every in-flight request and clear the table. Defaults describe a
  /// [dispose] (call it first from a subclass dispose); a session-down teardown
  /// passes its own [code]/[message] so the RPC fails fast with an accurate
  /// reason instead of burning its full timeout.
  void failAllPending({
    String code = 'E_DISPOSED',
    String message = 'transport disposed',
  }) {
    for (final c in pending.values) {
      if (!c.isCompleted) {
        c.completeError(RpcException(code, message));
      }
    }
    pending.clear();
  }

  /// Update [currentState] and emit on [stateChanges] only when it changes.
  void setState(TransportState state) {
    if (_currentState == state) return;
    _currentState = state;
    stateController.add(state);
    noteEstablishedChanged();
  }

  /// Ends a durable-state pull with a [SnapshotEnd] marker, after any frames
  /// it carried. The cache keeps only the latest marker, so a subscriber that
  /// attaches later learns how the last pull ended along with its frames;
  /// without it, one attaching after the pull would wait for an end that
  /// already passed.
  void endSnapshot({required bool answered}) {
    final marker = SnapshotEnd(answered: answered).toMessage();
    snapshotCache
      ..removeWhere((m) => SnapshotEnd.from(m) != null)
      ..add(marker);
    if (!outbound.isClosed) outbound.add(marker);
  }
}

/// One failed [BufferedAgentTransport.requestVia], as handed to
/// [BufferedAgentTransport.noteRequestFailed].
class RequestFailure {
  const RequestFailure({
    required this.method,
    required this.kind,
    required this.code,
    required this.sent,
    required this.elapsedMs,
    required this.route,
    this.replyBytes,
    this.requestId,
  });

  final String method;
  final RpcFailureKind kind;
  final String code;

  /// The send was accepted, so the bridge may have received the request.
  final bool sent;

  /// Time from the call, not from the accepted send.
  final int elapsedMs;

  /// `'stream'` or `'rpc'`.
  final String route;

  /// Size of the reply record when one arrived, else null.
  final int? replyBytes;

  /// The failed call's `requestId`, so a transport can look up what it kept
  /// about that one call rather than about every call of its method.
  final String? requestId;
}

class _ApplicationRpcException extends RpcException {
  _ApplicationRpcException(super.code, super.message);
}
