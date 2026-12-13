import 'dart:async';

import '../models/ab_config.dart';
import '../models/ab_message.dart';
import '../project/inbound_frame.dart';
import '../project/project_session.dart';
import 'pending_reply.dart';
import 'remote_call.dart';

class DetectedTool {
  final String tool;
  final String? path;
  const DetectedTool({required this.tool, this.path});

  factory DetectedTool.fromJson(Map<String, dynamic> j) =>
      DetectedTool(tool: j['tool'] as String, path: j['path'] as String?);
}

class ConfigState {
  final AbConfig? config;
  final bool loading;
  final String? rawOnError;
  final String? error;
  final List<DetectedTool> detectedTools;

  const ConfigState({
    this.config,
    this.loading = false,
    this.rawOnError,
    this.error,
    this.detectedTools = const [],
  });

  ConfigState copyWith({
    AbConfig? config,
    bool? loading,
    String? rawOnError,
    String? error,
    List<DetectedTool>? detectedTools,
    bool clearError = false,
  }) => ConfigState(
    config: config ?? this.config,
    loading: loading ?? this.loading,
    rawOnError: clearError ? null : (rawOnError ?? this.rawOnError),
    error: clearError ? null : (error ?? this.error),
    detectedTools: detectedTools ?? this.detectedTools,
  );
}

/// Per-project status-tier config service. Subscribes to
/// [ProjectSession.statusStream]; the wire types it consumes
/// (`config:read-result`, `config:write-result`, `config:detect-tools-result`,
/// `config:changed`) are all routed through the status tier.
class ConfigService {
  final ProjectSession session;
  final String checkoutId;

  /// Hard ceiling on every request/reply pair. A reply can be lost (silent
  /// transport drop pre-establish, agent gone mid-request), and without a
  /// timer the returned future — and the UI awaiting it — hangs forever.
  final Duration requestTimeout;

  StreamSubscription<InboundFrame>? _statusSub;
  final _stateController = StreamController<ConfigState>.broadcast();
  ConfigState _state = const ConfigState();
  bool _disposed = false;

  PendingReply<AbConfig?>? _read;
  PendingReply<List<String>?>? _write; // null on success, errors otherwise
  PendingReply<List<DetectedTool>>? _detect;

  Stream<ConfigState> get stateStream => _stateController.stream;
  ConfigState get currentState => _state;
  String get projectId => session.projectId;

  ConfigService.fromSession(
    this.session, {
    this.checkoutId = 'main',
    this.requestTimeout = const Duration(seconds: 15),
  }) {
    _statusSub = session.checkoutStatusStream(checkoutId).listen((f) => _onStatusJson(f.json));
  }

  static const _readHydratorKey = 'config:read';

  /// Registers the config re-read. Deliberately a plain send, NOT read():
  /// config:read-result updates state via _handleReadResult with or without a
  /// tracked _read, so the re-drive neither arms (and leaks) the
  /// caller-timeout timer nor supersedes a settings-screen read() in flight.
  /// Only the checkout on screen carries this — see
  /// [ProjectSession.setActiveCheckouts].
  void activate() {
    if (_disposed) return;
    session.hydrateCheckout(checkoutId, _readHydratorKey, _redriveRead);
  }

  void deactivate() {
    if (_disposed) return;
    session.unhydrateCheckout(checkoutId, _readHydratorKey);
  }

  Future<void> _redriveRead() async {
    await _send(createAbMessage('config:read', {}));
  }

  void _setState(ConfigState s) {
    if (_disposed) return;
    _state = s;
    if (!_stateController.isClosed) _stateController.add(s);
  }

  void _failPending(Object error) {
    _read?.fail(error);
    _write?.fail(error);
    _detect?.fail(error);
    _read = null;
    _write = null;
    _detect = null;
  }

  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    session.unhydrateCheckout(checkoutId, _readHydratorKey);
    _failPending(StateError('ConfigService disposed'));
    await _statusSub?.cancel();
    _statusSub = null;
    await _stateController.close();
  }

  Future<void> _send(Map<String, dynamic> msg) async {
    if (_disposed) return;
    await session.sendForCheckout(checkoutId, msg);
  }

  /// Generic request helper. Builds a [PendingReply] bounded by
  /// [requestTimeout] through the session's down/up registry, hands it to
  /// [register] (which stores it on the appropriate field, superseding any
  /// in-flight one), sends the message and returns the bounded future. The
  /// timeout runs from the moment the send is accepted. A request that cannot
  /// be sent throws [NotConnectedException] without touching any state.
  /// Superseding calls [PendingReply.fail], which cancels the timer and runs
  /// [onAbandon] — so [onAbandon] only ever runs for the reply still owning
  /// its field and can clear it unconditionally. [onTimeout] is for a side
  /// effect that must fire only on the hard timeout, never on a session-down
  /// fail (only [read] needs one — see its own doc comment).
  Future<T> _request<T>(
    String type,
    Map<String, dynamic> payload,
    void Function(PendingReply<T>) register, {
    void Function()? onTimeout,
    required void Function() onAbandon,
    Duration? connectWait,
  }) async {
    if (_disposed) throw StateError('ConfigService disposed');
    final result = await RemoteCall(session).message<T>(
      message: createAbMessage(type, payload),
      register: register,
      deadline: requestTimeout,
      checkoutId: checkoutId,
      connectWait: connectWait,
      onAbandon: onAbandon,
      onTimeout: onTimeout,
    );
    return result.valueOrThrow();
  }

  void _setRead(PendingReply<AbConfig?> next) {
    _read?.fail(StateError('superseded by new read'));
    _read = next;
  }

  void _setWrite(PendingReply<List<String>?> next) {
    _write?.fail(StateError('superseded by new write'));
    _write = next;
  }

  void _setDetect(PendingReply<List<DetectedTool>> next) {
    _detect?.fail(StateError('superseded by new detect'));
    _detect = next;
  }

  void _onStatusJson(Map<String, dynamic> json) {
    if (_disposed) return;
    final type = json['type'] as String?;
    switch (type) {
      case 'config:read-result':
        _handleReadResult(json);
        break;
      case 'config:write-result':
        _handleWriteResult(json);
        break;
      case 'config:detect-tools-result':
        _handleDetectResult(json);
        break;
      case 'config:changed':
        _handleChanged(json);
        break;
    }
  }

  void _handleReadResult(Map<String, dynamic> j) {
    final ok = j['ok'] as bool;
    if (ok) {
      final cfgJson = j['config'] as Map<String, dynamic>?;
      final cfg = cfgJson == null
          ? const AbConfig()
          : AbConfig.fromJson(cfgJson);
      _setState(_state.copyWith(config: cfg, loading: false, clearError: true));
      _read?.complete(cfg);
    } else {
      _setState(
        _state.copyWith(
          loading: false,
          rawOnError: j['raw'] as String?,
          error: j['error'] as String?,
        ),
      );
      // `null` means the agent answered and there is no usable config — never
      // "we heard nothing". A timed-out read fails instead (see [read]).
      _read?.complete(null);
    }
    _read = null;
  }

  void _handleWriteResult(Map<String, dynamic> j) {
    final ok = j['ok'] as bool;
    if (ok) {
      _write?.complete(null);
    } else {
      final errors = (j['errors'] as List?)?.cast<String>() ?? const <String>[];
      _write?.complete(errors);
    }
    _write = null;
  }

  void _handleDetectResult(Map<String, dynamic> j) {
    final tools = ((j['tools'] as List?) ?? const [])
        .map((e) => DetectedTool.fromJson(e as Map<String, dynamic>))
        .toList();
    _setState(_state.copyWith(detectedTools: tools));
    _detect?.complete(tools);
    _detect = null;
  }

  void _handleChanged(Map<String, dynamic> j) {
    final cfgJson = j['config'] as Map<String, dynamic>?;
    if (cfgJson != null) {
      _setState(
        _state.copyWith(config: AbConfig.fromJson(cfgJson), clearError: true),
      );
    } else {
      _setState(_state.copyWith(error: j['error'] as String?));
    }
  }

  /// Completes with the agent's config, or `null` when the agent answered but
  /// has no usable one. A lost reply throws [TimeoutException] — it must NOT
  /// resolve to `null`, or the settings screen would draft an empty config over
  /// a project whose real `antgrid.yaml` we simply never heard back about.
  ///
  /// [onTimeout] only stamps its timeout-specific copy on the hard timeout — a
  /// session-down fail carries its own message and must not be overwritten
  /// with stale "config read timed out" text.
  Future<AbConfig?> read() {
    // `loading: true` is stamped from the registration callback, AFTER
    // `_setRead` supersedes any in-flight read — that supersede's own
    // `onAbandon` sets `loading: false`, and it must not win a race against
    // the read it was just replaced by.
    return _request<AbConfig?>(
      'config:read',
      {},
      (next) {
        _setRead(next);
        _setState(_state.copyWith(loading: true, clearError: true));
      },
      onTimeout: () => _setState(
        _state.copyWith(
          error: 'No reply from the agent — config read timed out',
        ),
      ),
      onAbandon: () {
        _read = null;
        _setState(_state.copyWith(loading: false));
      },
    );
  }

  /// Returns `null` on success, list of error strings on failure. A lost reply
  /// throws [TimeoutException]: the write may or may not have landed, which is
  /// not the same as "the agent rejected it".
  Future<List<String>?> save(AbConfig cfg) {
    return _request<List<String>?>(
      'config:write',
      {'config': cfg.toJson()},
      _setWrite,
      onAbandon: () => _write = null,
      connectWait: kUserActionConnectWait,
    );
  }

  /// A lost reply throws [TimeoutException] rather than resolving to an empty
  /// list — "no tools installed" and "the agent never answered" drive different
  /// UI, and only one of them should silently blank the agent picker.
  Future<List<DetectedTool>> detectTools() {
    return _request<List<DetectedTool>>(
      'config:detect-tools',
      {},
      _setDetect,
      onAbandon: () => _detect = null,
    );
  }
}
