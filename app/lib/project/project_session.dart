import 'dart:async';
import 'dart:developer' as developer;

import 'package:antgrid_relay_client/antgrid_relay_client.dart';
import 'package:flutter/foundation.dart';

import '../analytics/analytics_service.dart';
import '../connection/supervisor_state.dart';
import '../models/ab_message.dart';
import '../providers/seeded_stream.dart';
import '../services/command_service.dart';
import '../services/config_service.dart';
import '../services/file_service.dart';
import '../services/agent_session_service.dart';
import '../services/lead_service.dart';
import '../services/opening_starts.dart';
import '../services/preview_service.dart';
import '../services/search_service.dart';
import '../services/sessions_service.dart';
import '../services/terminal_service.dart';
import '../services/upload_service.dart';
import '../services/pending_reply.dart';
import '../storage/cached_sessions_store.dart';
import '../util/device_id.dart';
import '../util/detached.dart';
import 'inbound_frame.dart';
import 'message_router.dart';
import 'project_message_classification.dart';
import 'project_status.dart';

enum ProjectSessionMode { local, relay }

/// How [ProjectSession.awaitUp] ended.
sealed class ConnectWaitResult {
  const ConnectWaitResult();
}

/// The session is up and a send can be accepted.
final class ConnectUp extends ConnectWaitResult {
  const ConnectUp();
}

/// The wait ran out while the machine was still coming up.
final class ConnectTimedOut extends ConnectWaitResult {
  const ConnectTimedOut();
}

/// The supervisor stopped climbing; waiting longer cannot help.
final class ConnectBlocked extends ConnectWaitResult {
  const ConnectBlocked(this.reason);
  final BlockReason reason;
}

/// The session closed while waiting.
final class ConnectClosed extends ConnectWaitResult {
  const ConnectClosed();
}

/// What this client has on screen for one project: the checkout it is showing
/// and whether the Git tab is the visible workspace view.
typedef ViewLease = ({String checkoutId, bool gitTab});

/// Per-project aggregate. Composes the transport, message router, and status
/// notifier. UI consumers will read via the Riverpod family in Task 7.
///
/// Mode-agnostic for everything except [close]: the injected [onClose]
/// callback decides what teardown means (local kills process; relay drops WS).
class ProjectSession {
  /// App-internal identity: for relay this is the compound
  /// `<deviceUuid>.<projectId>` registrationId (the relay focus id, also the
  /// transport routing key); for local it's the bare project id. Used for
  /// cross-provider matching (e.g. sessions.dart gates on this) and cache keys.
  final String projectId;

  /// The bare local project id the BRIDGE keys its file/git/search/command
  /// handlers by. Equal to [projectId] for local sessions; the suffix of the
  /// compound registrationId for relay. Outbound payloads must use this, not the
  /// compound id — see [send].
  final String wireProjectId;

  final AgentTransport transport;
  final ProjectSessionMode mode;
  final CachedSessionsStore cachedSessionsStore;
  final Future<void> Function() _onClose;

  /// Optional analytics sink. Null when telemetry is unavailable (tests, or a
  /// call site that omits it); every `analytics?.track(...)` is null-safe.
  final AnalyticsService? analytics;

  late final MessageRouter _router;
  late final ProjectStatusNotifier status;
  late final CheckoutServices _mainCheckoutServices;
  final Map<String, CheckoutServices> _checkoutServices = {};
  Set<String> _pendingCheckoutSweep = const {};
  Set<String>? _lastLiveCheckouts;
  final Set<Future<void>> _checkoutDisposals = {};

  /// Checkouts whose bundles carry the heavy hydrators. Remembered rather than
  /// derived from [_checkoutServices]: the session list can build a bundle for
  /// an id already named here, and it has to come up active.
  Set<String> _activeCheckouts = const {};
  final StreamController<CheckoutServices> _checkoutBundlesController =
      StreamController<CheckoutServices>.broadcast();
  FileService get fileService => _mainCheckoutServices.fileService;
  late final SessionsService sessionsService;
  TerminalService get terminalService => _mainCheckoutServices.terminalService;
  ConfigService get configService => _mainCheckoutServices.configService;
  SearchService get searchService => _mainCheckoutServices.searchService;
  CommandService get commandService => _mainCheckoutServices.commandService;
  PreviewService get previewService => _mainCheckoutServices.previewService;
  late final LeadService leadService;
  late final AgentSessionService agentSessionService;
  UploadService get uploadService => _mainCheckoutServices.uploadService;
  StreamSubscription? _messageTooLargeSub;
  StreamSubscription? _streamReadySub;
  StreamSubscription? _sessionDownSub;
  StreamSubscription<TransportState>? _transportStateSub;
  StreamSubscription? _checkoutSessionSub;
  StreamSubscription? _checkoutRefusalSub;
  StreamSubscription<bool>? _establishedSub;
  StreamSubscription<SupervisorStatus?>? _machineStatusSub;
  bool _closed = false;

  final StreamController<bool> _upController = StreamController<bool>.broadcast();
  final StreamController<void> _downController =
      StreamController<void>.broadcast();
  final Set<Completer<ConnectWaitResult>> _upWaiters = {};
  late bool _lastUp;
  BlockReason? _blockedReason;

  /// Tracked replies registered via [newPending]. Untyped so one registry can
  /// hold every service's `PendingReply<T>` regardless of `T` — Dart's
  /// generics are covariant, so each still narrows correctly for its owner.
  final _pendingReplies = <PendingReply<dynamic>>{};

  /// Whether the transport carrying this project is currently unusable — a
  /// local socket teardown, or (relay) a dropped machine session between
  /// `sessionDownEvents` and the next `streamReadyEvents` for this project.
  /// Drives [newPending]'s immediate-fail path; see [_markDown]/[_markUp].
  bool _down;

  /// [close] has run; nothing sent on this session will be carried again.
  bool get isClosed => _closed;

  /// See [_down].
  bool get isDown => _down;

  /// Whether a send made now can be accepted: the session has not dropped and
  /// the transport is established. [isDown] alone misses a project stream that
  /// is reopening onto a live machine session.
  bool get isUp => !_down && transport.isEstablished;

  /// Every change of [isUp], deduplicated; broadcast with no replay, so seed
  /// from [isUp].
  Stream<bool> get upChanges => _upController.stream;

  /// Fires on each transition to down and once on [close]. A waiter that sent a
  /// message and expects a pushed reply uses it to stop waiting for an answer
  /// the dropped channel can no longer carry.
  Stream<void> get downEvents => _downController.stream;

  /// Set while this project's stream is down (relay mode only) so the next
  /// rebind knows to re-issue the in-flight requests every [FileService] in
  /// [checkoutServiceBundles] dropped mid-flight, instead of on every ordinary
  /// up edge (the first bind after construction re-issues nothing).
  bool _projectStreamLost = false;

  ProjectSession({
    required this.projectId,
    required this.transport,
    required this.mode,
    required this.cachedSessionsStore,
    required Future<void> Function() onClose,
    this.analytics,
    OpeningStarts? openingStarts,
    Stream<SupervisorStatus?>? machineStatus,
    @visibleForTesting FrameParser? frameParser,
  }) : _onClose = onClose,
       wireProjectId = mode == ProjectSessionMode.relay
           ? baseProjectId(projectId)
           : projectId,
       // Derived, not assumed false: production always builds a session over
       // an already-established transport (see `defaultProjectSessionFactory`
       // and `LocalTransport.connect`), but every test harness constructs one
       // directly, sometimes over a transport that starts down.
       _down = transport is StreamTransport
           ? !transport.isEstablished
           : (transport.currentState == TransportState.disconnected ||
                 transport.currentState == TransportState.error) {
    _lastUp = isUp;
    _establishedSub = transport.establishedChanges.listen((_) => _noteUp());
    _machineStatusSub = machineStatus?.listen((status) {
      _blockedReason = status is Blocked ? status.reason : null;
      _settleUpWaiters();
    });
    _router = MessageRouter(transport: transport, parser: frameParser ?? parseAbMessage);
    // Main's SLICE, not the whole tier. This notifier is the PROJECT's
    // status, and an isolated session's worktree runs its own copy of
    // antgrid.yaml — same service names, its own ports, its own config
    // validity. Fed the raw tier, it folded every checkout's frame in as the
    // project's own, last writer wins, and then cached and persisted that.
    // Scoping at the stream rather than inside the notifier keeps it uniform
    // with every other per-checkout consumer, and a frame carrying no
    // checkoutId still lands here — `checkoutIdForEnvelope` answers 'main'
    // for it, which is what keeps `agent:hello` (about the agent, not a tree)
    // flowing.
    status = ProjectStatusNotifier(checkoutStatusStream('main'));
    _mainCheckoutServices = CheckoutServices(this, 'main');
    _checkoutServices['main'] = _mainCheckoutServices;
    sessionsService = SessionsService.fromSession(
      this,
      cache: cachedSessionsStore,
      openingStarts: openingStarts,
    );
    // Eager construction, not lazy-on-focus: the notification aggregators in
    // providers.dart fan in over [checkoutServiceBundles], so an isolated
    // session that has never been focused would produce no notifications at
    // all. Only the per-checkout PULLS are focus-gated — see
    // [CheckoutServices.activate].
    _checkoutSessionSub = sessionsService.listings.listen((listing) {
      if (_closed) return;
      final live = <String>{'main'};
      for (final entry in listing.sessions) {
        live.add(entry.checkoutId);
      }
      _lastLiveCheckouts = live;
      for (final entry in listing.sessions) {
        if (entry.checkoutId != 'main') servicesForCheckout(entry.checkoutId);
      }
      _sweepCheckouts(live);
    });
    _checkoutRefusalSub = statusStream.listen(_onCheckoutRefusal);
    // Subscribes before any replayed `lead:state` can pass.
    leadService = LeadService.fromSession(this);
    agentSessionService = AgentSessionService.fromSession(this);
    if (transport is StreamTransport) {
      // MessageTooLarge is per-machine (every project stream on a machine
      // shares the session it fires from); the type/bytes it carries are
      // logged, not routed: nothing carries a per-request handle to match it
      // back to the send that produced it.
      final session = (transport as StreamTransport).session;
      _messageTooLargeSub = session.messageTooLarge.listen(_onMessageTooLarge);
      // Relay only: the agent resets `appFocusPaused` for each connection, and
      // sends before the handshake are dropped silently — so re-declare focus
      // once this project's stream is (re)bound. Local mode has no handshake
      // and no such window. Deferred transcript hydration is NOT wired here
      // anymore: it rides the transport's hydrator registry, which
      // refreshSnapshot re-drives on every (re)establish (see
      // AgentSessionService.hydrateIfNeeded).
      // Matched on wireProjectId: projectStreamEvents carries the BARE id the
      // bridge advertises in `agent:projects`, not the compound registrationId.
      //
      // BOTH halves of the focus declaration have to be restated, and the
      // lifecycle one alone is worse than neither: the bridge drops this
      // client's focused SESSION when the socket closes but keeps read tracking
      // armed, so re-arming it without re-naming the session is exactly the
      // state in which the next turn-end paints an unread dot on whatever the
      // user is currently looking at. Losing this hook entirely would paint
      // that wrong unread dot with nothing to catch it — see
      // project_session_stream_events_test.dart.
      _streamReadySub = session.projectStreamEvents
          .where((e) => e.projectId == wireProjectId)
          .listen((e) {
            if (e.open) {
              // The lease FIRST: the bridge reads a focus from a client with
              // no lease on record as an older app's declaration that the
              // focused checkout is on screen, and the stream close just
              // wiped this client's lease. The hydrator replay restates it
              // too, but only after a snapshot round trip.
              _resendViewLease();
              _router.resyncFocusState();
              sessionsService.resyncFocus();
              _markUp();
              if (_projectStreamLost) {
                _projectStreamLost = false;
                for (final bundle in checkoutServiceBundles) {
                  bundle.fileService.reissueAfterStreamReset();
                }
              }
            } else {
              _projectStreamLost = true;
              _markDown();
            }
          });
      // The machine session dropping is also relay-side "down" for a project
      // whose own stream hasn't yet reported its end — the projectStreamEvents
      // listener above is what reports back "up" once a fresh bind lands.
      _sessionDownSub = session.sessionDownEvents.listen((_) {
        _projectStreamLost = true;
        _markDown();
      });
    } else {
      // Local transport (and every test double that is neither this nor a
      // StreamTransport, e.g. FakeAgentTransport/DemoTransport): the socket's
      // own lifecycle IS the down/up signal, with no separate session layer.
      _transportStateSub = transport.stateChanges.listen((s) {
        switch (s) {
          case TransportState.disconnected:
          case TransportState.error:
            _markDown();
          case TransportState.connected:
            _markUp();
          case TransportState.connecting:
            break;
        }
      });
    }
  }

  /// Constructs a [PendingReply] tracked in this session's down/up registry.
  /// Every service that awaits a wire reply should register through here
  /// rather than building a bare [PendingReply] directly: when the transport
  /// carrying this project goes down, every tracked reply is failed with
  /// [SessionDownException] immediately instead of quietly waiting out its own
  /// timer against a channel nothing will ever answer on.
  ///
  /// If the session is ALREADY down when this is called, the reply is still
  /// registered and returned — the caller's own map/field insertion (which
  /// normally follows right after this returns) is what a synchronous fail
  /// here would race ahead of, leaving a dead entry the owner never recorded.
  /// The fail is deferred to a microtask instead, so it reaches the reply only
  /// once the caller has finished registering it — see [_pendingReplies].
  ///
  /// [armed] false leaves the timeout unstarted until `PendingReply.arm`, for a
  /// caller that must not count the wait for a send to be accepted.
  PendingReply<T> newPending<T>({
    required Duration timeout,
    void Function()? onTimeout,
    void Function()? onAbandon,
    Object Function()? timeoutError,
    bool armed = true,
  }) {
    final pending = PendingReply<T>(
      timeout: timeout,
      onTimeout: onTimeout,
      onAbandon: onAbandon,
      timeoutError: timeoutError,
      armed: armed,
    );
    _pendingReplies.add(pending);
    pending.future.whenComplete(() => _pendingReplies.remove(pending)).ignore();
    if (_down) {
      scheduleMicrotask(() => pending.fail(const SessionDownException()));
    }
    return pending;
  }

  void _markDown() {
    if (_down) return;
    _down = true;
    status.clearMachineStats();
    for (final bundle in checkoutServiceBundles) {
      bundle.terminalService.suspendDisplay();
    }
    _failAllPending(const SessionDownException());
    if (!_downController.isClosed) _downController.add(null);
    _noteUp();
  }

  void _markUp() {
    _down = false;
    _noteUp();
  }

  void _noteUp() {
    final up = isUp;
    if (up != _lastUp) {
      _lastUp = up;
      if (!_upController.isClosed) _upController.add(up);
    }
    _settleUpWaiters();
  }

  ConnectWaitResult? _settledWait() {
    if (_closed) return const ConnectClosed();
    if (isUp) return const ConnectUp();
    final blocked = _blockedReason;
    if (blocked != null) return ConnectBlocked(blocked);
    return null;
  }

  void _settleUpWaiters() {
    final result = _settledWait();
    if (result == null || _upWaiters.isEmpty) return;
    final waiters = _upWaiters.toList();
    _upWaiters.clear();
    for (final w in waiters) {
      if (!w.isCompleted) w.complete(result);
    }
  }

  /// Resolves [ConnectUp] as soon as [isUp], [ConnectBlocked] the moment the
  /// machine's supervisor reports a block, [ConnectClosed] when the session
  /// closes, and [ConnectTimedOut] after [wait]. Never throws.
  Future<ConnectWaitResult> awaitUp(Duration wait) {
    final settled = _settledWait();
    if (settled != null) return Future<ConnectWaitResult>.value(settled);
    final waiter = Completer<ConnectWaitResult>();
    _upWaiters.add(waiter);
    final timer = Timer(wait, () {
      if (_upWaiters.remove(waiter) && !waiter.isCompleted) {
        waiter.complete(const ConnectTimedOut());
      }
    });
    return waiter.future.whenComplete(timer.cancel);
  }

  void _failAllPending(SessionDownException error) {
    final replies = _pendingReplies.toList();
    _pendingReplies.clear();
    for (final p in replies) {
      p.fail(error);
    }
  }

  void _onMessageTooLarge(MessageTooLarge err) {
    // An outbound record exceeded the peer's read cap and was refused before
    // it ever reached the wire. Log rather than fail silently — no app
    // message realistically reaches the cap.
    developer.log(
      'send dropped: MESSAGE_TOO_LARGE ${err.type} ${err.bytes}',
      name: 'antgrid.relay',
    );
  }

  /// Heavy-tier inbound stream. Subscription presence is one of the two inputs
  /// to the agent's `client:focus-state`; see [setLifecyclePaused].
  Stream<InboundFrame> get heavyStream => _router.heavy;

  /// Single-subscription — see [_checkoutStream]. Call this per consumer
  /// rather than sharing one returned stream between listeners.
  Stream<InboundFrame> checkoutHeavyStream(String checkoutId) =>
      _checkoutStream(heavyStream, checkoutId, MessageTier.heavy);

  /// Declares app-level background state to the agent, gating both the heavy
  /// stream and the fallback push. See [MessageRouter.setLifecyclePaused].
  void setLifecyclePaused(bool paused) {
    if (paused) {
      for (final bundle in checkoutServiceBundles) {
        bundle.terminalService.suspendDisplay();
      }
    }
    _router.setLifecyclePaused(paused);
  }

  /// Fires once the app has declared it can render again — with the
  /// declaration already on the wire — so a surface that rebuilds from
  /// snapshots can re-pull into a window the agent is no longer suppressing.
  /// See [MessageRouter.focusResumed]; this is a project-level edge, and every
  /// per-checkout bundle whose state the agent SUPPRESSES subscribes to it to
  /// pull its own — terminals, the file tree, the preview. A bundle carried on
  /// the status tier (config) is never suppressed and needs no subscription.
  Stream<void> get focusResumed => _router.focusResumed;

  /// Status-tier inbound stream. Always-on (no focus gating), used by sessions
  /// and config services which need to react to small state-tier messages
  /// without burdening the agent's heavy pipeline.
  Stream<InboundFrame> get statusStream => _router.status;

  /// Single-subscription — see [_checkoutStream]. Call this per consumer
  /// rather than sharing one returned stream between listeners.
  Stream<InboundFrame> checkoutStatusStream(String checkoutId) =>
      _checkoutStream(statusStream, checkoutId, MessageTier.status);

  /// [checkoutId]'s slice of a tier, seeded with the durable frames the router
  /// has already seen for it.
  ///
  /// The seed is what keeps an isolated session's bundle recoverable. Bundles
  /// are built from the session list, which lands a round trip AFTER the
  /// connect-time `state.snapshot` has already replayed that checkout's
  /// `agent:status` / `git:status` — a plain `.where()` over the
  /// broadcast tier dropped them for want of a subscriber, and nothing re-sends
  /// them, so the session sat on "waiting for agent" until the next reconnect.
  ///
  /// The seed is per-listener, so the returned stream is single-subscription
  /// even though the tier it wraps is broadcast: a broadcast controller runs
  /// `onListen` only for its first listener and would silently hand every later
  /// one an unseeded stream. A duplicate same-value emit is harmless — every
  /// seeded type is a latest-wins snapshot.
  Stream<InboundFrame> _checkoutStream(
    Stream<InboundFrame> tier,
    String checkoutId,
    MessageTier tierKind,
  ) => seededStreamAll<InboundFrame>(
    () => _router.replayFor(checkoutId, tierKind),
    tier.where((f) => f.checkoutId == checkoutId),
  );

  /// Send an outbound message through the transport.
  ///
  /// Rewrites any `projectId` field to [wireProjectId]: services stamp payloads
  /// with [projectId] (the compound relay registrationId), but the bridge
  /// resolves file/git/search/command verbs by the bare local id and would drop
  /// a compound one as "unknown projectId" (no `file:content` ever returns).
  /// No-op for local sessions and for messages without a `projectId` (e.g. the
  /// high-frequency terminal:input, keyed by terminalId).
  Future<void> send(Map<String, dynamic> message) =>
      transport.send(_stampProjectId(message));

  /// Like [send], but reports whether the frame was handed off and never
  /// throws. Only [SendOutcome.accepted] means it left this process.
  Future<SendOutcome> trySend(Map<String, dynamic> message) {
    if (_closed) return Future.value(SendOutcome.notConnected);
    return transport.trySend(_stampProjectId(message));
  }

  Map<String, dynamic> _stampProjectId(Map<String, dynamic> message) {
    if (mode == ProjectSessionMode.relay && message.containsKey('projectId')) {
      return {...message, 'projectId': wireProjectId};
    }
    return message;
  }

  CheckoutServices servicesForCheckout(String checkoutId) {
    final existing = _checkoutServices[checkoutId];
    if (existing != null) return existing;
    final bundle = CheckoutServices(this, checkoutId);
    _checkoutServices[checkoutId] = bundle;
    final live = _lastLiveCheckouts;
    if (live != null && !live.contains(checkoutId)) {
      _pendingCheckoutSweep = {..._pendingCheckoutSweep, checkoutId};
    }
    if (_activeCheckouts.contains(checkoutId)) bundle.activate();
    _checkoutBundlesController.add(bundle);
    return bundle;
  }

  CheckoutServices? existingServicesForCheckout(String checkoutId) =>
      _checkoutServices[checkoutId];

  Set<String> get activeCheckouts => Set.unmodifiable(_activeCheckouts);

  /// Activates the bundle for every id in [ids] (building it through
  /// [servicesForCheckout] if it doesn't exist yet) and deactivates every
  /// other bundle this session holds. A project switched away from keeps its
  /// last active set — nothing here reacts to focus leaving the project.
  void setActiveCheckouts(Set<String> ids) {
    _activeCheckouts = Set<String>.from(ids);
    for (final id in _activeCheckouts) {
      servicesForCheckout(id).activate();
    }
    // Snapshot first: `servicesForCheckout` above inserts into the map this
    // iterates.
    for (final entry in _checkoutServices.entries.toList()) {
      if (_activeCheckouts.contains(entry.key)) continue;
      entry.value.deactivate();
    }
  }

  /// Releases bundles whose session is gone. Deferred by one listing: the
  /// providers that read a bundle are driven by the SAME session list, so
  /// disposing on the emission that drops the session would tear it down under
  /// a focus that has not moved off it yet. Unchanged listings still advance
  /// cleanup; state equality says nothing about whether readers moved on.
  /// Every service holds transport hydrators, so
  /// leaving them registered replays requests for a deleted checkout on every
  /// reconnect.
  void _sweepCheckouts(Set<String> live) {
    for (final id in _pendingCheckoutSweep) {
      if (live.contains(id)) continue;
      _releaseCheckout(id);
    }
    // Union, not just the bundle map: a checkout can leave durable frames the
    // router retains without ever getting a bundle (an archived session still
    // in the bridge's replay cache), and nothing else would ever evict them.
    _pendingCheckoutSweep = <String>{
      ..._checkoutServices.keys,
      ..._router.replayCheckoutIds,
    }.where((id) => !live.contains(id)).toSet();
  }

  void _onCheckoutRefusal(InboundFrame f) {
    final json = f.json;
    if (_closed || json['type'] != 'control:result' || json['ok'] != false) {
      return;
    }
    final error = json['error'];
    if (error is! Map || error['code'] != 'UNKNOWN_CHECKOUT') return;
    final id = json['checkoutId'];
    final live = _lastLiveCheckouts;
    if (id is! String || live == null || live.contains(id)) return;
    if (!_pendingCheckoutSweep.contains(id)) return;
    _releaseCheckout(id);
    _pendingCheckoutSweep = {..._pendingCheckoutSweep}..remove(id);
  }

  void _releaseCheckout(String id) {
    if (id == 'main') return;
    final bundle = _checkoutServices.remove(id);
    _router.dropCheckoutReplay(id);
    _activeCheckouts = {..._activeCheckouts}..remove(id);
    if (bundle == null) return;
    bundle.deactivate();
    final disposal = bundle.dispose();
    _checkoutDisposals.add(disposal);
    detached('project_session', 'dispose deleted checkout', () async {
      try {
        await disposal;
      } finally {
        _checkoutDisposals.remove(disposal);
      }
    });
  }

  Iterable<CheckoutServices> get checkoutServiceBundles =>
      _checkoutServices.values;

  Stream<CheckoutServices> get checkoutServiceBundleStream =>
      _checkoutBundlesController.stream;

  Future<void> sendForCheckout(
    String checkoutId,
    Map<String, dynamic> message,
  ) => send(_stampCheckoutId(checkoutId, message));

  Future<SendOutcome> trySendForCheckout(
    String checkoutId,
    Map<String, dynamic> message,
  ) => trySend(_stampCheckoutId(checkoutId, message));

  Map<String, dynamic> _stampCheckoutId(
    String checkoutId,
    Map<String, dynamic> message,
  ) {
    final type = message['type'];
    if (type is String && kCheckoutVariableMessageTypes.contains(type)) {
      return {...message, 'checkoutId': checkoutId};
    }
    return message;
  }

  /// Tier-3 re-drive registration. Registers [run] as the hydrator for [key] on
  /// the transport: it fires now when the session is already established and
  /// re-fires on every future (re)establishment — the receive-side counterpart
  /// of the durable snapshot, so a reconnect re-pulls idempotent view-state
  /// (session list, config, the open file) instead of stranding it stale. A
  /// re-register under [key] supersedes. See [AgentTransport.hydrate].
  Future<void> hydrate(String key, Future<void> Function() run) =>
      transport.hydrate(key, run);

  /// See [AgentTransport.establishmentEpoch] — a service caching a
  /// server-issued revision records this beside it.
  int get establishmentEpoch => transport.establishmentEpoch;

  ViewLease? _viewLease;

  /// Whether [setViewLease] has run at all. Tracked apart from [_viewLease]
  /// because the first null must still be sent: until a client declares a
  /// lease, the bridge cannot tell it from an app that predates the message.
  bool _viewLeaseDeclared = false;

  /// Tells the bridge which checkout of this project this client is showing and
  /// whether the Git tab is the visible view; null when none of it is on
  /// screen. The bridge replaces this client's previous lease on every message,
  /// so the current value is what a re-establish must resend — hence a
  /// hydrator reading the field rather than a captured argument.
  ///
  /// Not [sendForCheckout]: the lease names its checkout itself, and the
  /// message is deliberately outside the checkout-variable set.
  void setViewLease(ViewLease? lease) {
    if (_closed || (_viewLeaseDeclared && lease == _viewLease)) return;
    _viewLeaseDeclared = true;
    _viewLease = lease;
    detached('project_session', 'send view lease', () async {
      await hydrate('view:lease', _sendViewLease);
    });
  }

  Future<void> _sendViewLease() {
    final current = _viewLease;
    return send(
      createAbMessage('client:view-state', {
        'checkoutId': current?.checkoutId,
        'gitTab': current?.gitTab ?? false,
      }),
    );
  }

  void _resendViewLease() {
    if (_closed || !_viewLeaseDeclared) return;
    detached('project_session', 'restate view lease', _sendViewLease);
  }

  Future<void> hydrateCheckout(
    String checkoutId,
    String key,
    Future<void> Function() run,
  ) => hydrate('checkout:$checkoutId:$key', run);

  /// Deregister a hydrator registered via [hydrate]. No-op if absent.
  void unhydrate(String key) => transport.unhydrate(key);

  void unhydrateCheckout(String checkoutId, String key) =>
      unhydrate('checkout:$checkoutId:$key');

  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    // A `newPending` issued after close (a stray late call from a service
    // mid-teardown) must fail immediately through the down path rather than
    // arming a live timer against a session nothing will ever reconnect.
    _down = true;
    if (!_downController.isClosed) _downController.add(null);
    _noteUp();
    // Services own disjoint state; dispose them concurrently so focus-switch
    // teardown latency is bounded by the slowest, not the sum. Each already
    // fails its own in-flight replies with its own dispose-specific message
    // (e.g. "FileService disposed") — the registry's own fail below runs
    // AFTER, so it only ever catches a reply none of them cleaned up, rather
    // than racing ahead of a more specific message with a generic one.
    await Future.wait([
      if (_messageTooLargeSub != null) _messageTooLargeSub!.cancel(),
      if (_streamReadySub != null) _streamReadySub!.cancel(),
      if (_sessionDownSub != null) _sessionDownSub!.cancel(),
      if (_transportStateSub != null) _transportStateSub!.cancel(),
      if (_checkoutSessionSub != null) _checkoutSessionSub!.cancel(),
      if (_checkoutRefusalSub != null) _checkoutRefusalSub!.cancel(),
      if (_establishedSub != null) _establishedSub!.cancel(),
      if (_machineStatusSub != null) _machineStatusSub!.cancel(),
      sessionsService.dispose(),
      leadService.dispose(),
      agentSessionService.dispose(),
      for (final bundle in _checkoutServices.values) bundle.dispose(),
      ..._checkoutDisposals,
    ]);
    // A session torn down with a reply in flight that outlives every
    // service's own cleanup (a future PendingReply site that forgets to
    // implement dispose) fails it now rather than leaving it to time out
    // against a transport nobody will reconnect.
    _failAllPending(const SessionDownException());
    status.dispose();
    await _checkoutBundlesController.close();
    await _upController.close();
    await _downController.close();
    await _router.dispose();
    await _onClose();
  }
}

class CheckoutServices {
  final String checkoutId;
  late final FileService fileService;
  late final TerminalService terminalService;
  late final ConfigService configService;
  late final SearchService searchService;
  late final CommandService commandService;
  late final PreviewService previewService;
  late final UploadService uploadService;

  // Plain field, NOT `late final`: checkout_scoped_service_reads_test.dart
  // scrapes every `late final <Type> <name>;` in this class as a
  // checkout-variable SERVICE.
  bool _active = false;
  bool get isActive => _active;

  CheckoutServices(ProjectSession session, this.checkoutId) {
    fileService = FileService.fromSession(session, checkoutId: checkoutId);
    terminalService = TerminalService.fromSession(
      session,
      checkoutId: checkoutId,
    );
    configService = ConfigService.fromSession(session, checkoutId: checkoutId);
    searchService = SearchService.fromSession(session, checkoutId: checkoutId);
    commandService = CommandService.fromSession(
      session,
      checkoutId: checkoutId,
    );
    previewService = PreviewService.fromSession(
      session,
      checkoutId: checkoutId,
    );
    uploadService = UploadService.fromSession(session, checkoutId: checkoutId);
  }

  /// Registers the pulls that cost a round trip per checkout — the tree, the
  /// config, the preview and terminal snapshots — and subscribes the
  /// focus-resume re-pulls that drive the same set again on every foreground.
  /// A hydrator fires the moment it is registered on an established transport,
  /// so this is the pull as well as the re-drive. Only the checkout on screen
  /// carries them: a project with nine managed checkouts put nine trees on the
  /// wire at once at every bind, which stalled the relay's window.
  void activate() {
    if (_active) return;
    _active = true;
    fileService.activate();
    terminalService.activate();
    configService.activate();
    previewService.activate();
  }

  /// Leaves every service's state intact — switching back renders the last
  /// tree while [activate]'s re-pull refreshes it.
  void deactivate() {
    if (!_active) return;
    _active = false;
    fileService.deactivate();
    terminalService.deactivate();
    configService.deactivate();
    previewService.deactivate();
  }

  Future<void> dispose() => Future.wait([
    terminalService.dispose(),
    fileService.dispose(),
    configService.dispose(),
    searchService.dispose(),
    commandService.dispose(),
    previewService.dispose(),
    uploadService.dispose(),
  ]);
}
