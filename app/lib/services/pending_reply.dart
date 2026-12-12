import 'dart:async';

import '../connection/supervisor_state.dart';

/// One in-flight request/reply pair, bounded by a hard timeout.
///
/// Every service that sends a wire message and awaits a matching reply needs
/// the same three guarantees: a lost reply (silent transport drop
/// pre-establish, agent gone mid-request) fails the pending future instead of
/// hanging the awaiting UI forever; [onAbandon] runs BEFORE the failure so the
/// owning field/map is de-registered and a late reply can't complete a dead
/// entry; and teardown can [fail] whatever is still pending. One implementation
/// is what stops the next request path from shipping with no timer at all.
class PendingReply<T> {
  final Completer<T> _completer = Completer<T>();
  Timer? _timer;
  final Duration _timeout;
  final void Function()? _onAbandon;
  final void Function()? _onTimeout;
  final Object Function()? _timeoutError;

  /// [onAbandon] runs on ANY abnormal completion — a timeout, or an explicit
  /// [fail] (including one driven by `ProjectSession`'s down/up registry, not
  /// just this reply's own owner). It is normally the map/field de-registration
  /// every service needs, and must be idempotent: a caller that has already
  /// removed the entry itself (e.g. on the success path) may see it run again.
  ///
  /// [onTimeout] runs ONLY when the hard timeout elapses, strictly for a side
  /// effect that must never fire on a session-down fail — a state notifier
  /// stamping timeout-specific copy, or bookkeeping (retry counters, a cancel
  /// frame) that only makes sense against a reply nothing will ever answer, not
  /// one abandoned because the whole channel just went down.
  ///
  /// [timeoutError] overrides the failure value for services with a typed
  /// error contract (e.g. upload's `UploadException`); the default is a
  /// [TimeoutException].
  ///
  /// [armed] false defers the timer to [arm]. A caller that registers the reply
  /// before the send is accepted must not charge the wait for acceptance
  /// against the bridge's time to answer.
  PendingReply({
    required Duration timeout,
    void Function()? onTimeout,
    void Function()? onAbandon,
    Object Function()? timeoutError,
    bool armed = true,
  }) : _timeout = timeout,
       _onAbandon = onAbandon,
       _onTimeout = onTimeout,
       _timeoutError = timeoutError {
    if (armed) arm();
  }

  /// Starts the hard timeout. Idempotent, and a no-op once completed.
  void arm() {
    if (_timer != null || _completer.isCompleted) return;
    _timer = Timer(_timeout, () {
      if (_completer.isCompleted) return;
      _onAbandon?.call();
      _onTimeout?.call();
      _completer.completeError(
        _timeoutError?.call() ??
            TimeoutException('No reply from the agent', _timeout),
      );
    });
  }

  Future<T> get future => _completer.future;
  bool get isCompleted => _completer.isCompleted;

  void complete(T value) {
    if (_completer.isCompleted) return;
    _timer?.cancel();
    _completer.complete(value);
  }

  void fail(Object error) {
    if (_completer.isCompleted) return;
    _timer?.cancel();
    _onAbandon?.call();
    _completer.completeError(error);
  }
}

/// Raised by `ProjectSession.newPending`'s registry when the transport
/// carrying this project has gone down — a local socket close, or a relay
/// stream/machine session drop — so a tracked reply fails immediately instead
/// of waiting out its own timeout against a channel nothing will ever answer
/// on. Interpolated straight into user-facing copy (the sessions-load banner
/// in `workspace_shell.dart`), so [toString] must read as a sentence.
class SessionDownException implements Exception {
  const SessionDownException();

  @override
  String toString() => 'The connection to the machine dropped. Reconnecting.';
}

/// Raised when a send never left this process because the machine was not
/// connected. A subtype of [SessionDownException] so every existing
/// `on SessionDownException` that suppresses a banner keeps doing so.
class NotConnectedException extends SessionDownException {
  const NotConnectedException({this.blocked});

  /// Why the connection cannot come back on its own, when the supervisor has
  /// stopped climbing.
  final BlockReason? blocked;

  @override
  String toString() => "Not sent — the machine isn't connected.";
}
