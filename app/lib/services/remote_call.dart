import 'dart:async';

import 'package:antgrid_relay_client/antgrid_relay_client.dart';

import '../connection/supervisor_state.dart';
import '../project/project_session.dart';
import 'pending_reply.dart';

/// How a call to the agent ended, in the terms a caller needs to decide what to
/// tell the user and whether repeating it is safe.
sealed class RemoteResult<T> {
  const RemoteResult();
}

/// The agent answered with a value.
final class RemoteConfirmed<T> extends RemoteResult<T> {
  const RemoteConfirmed(this.value);
  final T value;
}

/// The request never left this process, so repeating it cannot double-execute.
/// [blocked] names why the connection will not come back on its own, if known.
final class RemoteNotSent<T> extends RemoteResult<T> {
  const RemoteNotSent({this.blocked});
  final BlockReason? blocked;
}

/// The request was sent and nothing came back in time; a mutation's outcome is
/// unknown. [error] is the site's own timeout error, when it supplied one.
final class RemoteNoAnswer<T> extends RemoteResult<T> {
  const RemoteNoAnswer({this.error});
  final Object? error;
}

/// The request was sent, then the connection dropped before an answer.
final class RemoteLostAfterSend<T> extends RemoteResult<T> {
  const RemoteLostAfterSend();
}

/// The agent answered with a refusal or an error of its own.
final class RemoteRefused<T> extends RemoteResult<T> {
  const RemoteRefused(this.error);
  final Object error;
}

extension RemoteResultX<T> on RemoteResult<T> {
  /// Whether a Retry is worth offering: the agent never answered, or answered
  /// with an error a second attempt may not repeat.
  bool get offersRetry => this is RemoteNoAnswer<T> || this is RemoteRefused<T>;

  /// The value, or the exception the pre-result code threw for this outcome, so
  /// a site that has not moved to result handling keeps its error copy.
  T valueOrThrow() => switch (this) {
    RemoteConfirmed<T>(:final value) => value,
    RemoteNotSent<T>(:final blocked) => throw NotConnectedException(
      blocked: blocked,
    ),
    RemoteNoAnswer<T>(:final error) =>
      throw (error ?? TimeoutException('No reply from the agent')),
    RemoteLostAfterSend<T>() => throw const SessionDownException(),
    RemoteRefused<T>(:final error) => throw error,
  };
}

/// How long a user-initiated action waits for the machine to connect before it
/// gives up as not sent. Automatic work passes no wait and fails at once.
const Duration kUserActionConnectWait = Duration(seconds: 20);

/// Above this a deadline is expected service time (a clone, a push), not a sign
/// the stream is dead, so a missed answer must not make the transport probe it.
const Duration _kProbeDeadlineCeiling = Duration(seconds: 30);

/// One call to the agent with the connection and the answer kept apart: a call
/// that cannot be sent fails at once or waits an explicit [connectWait], and
/// the deadline runs only from the moment the send is accepted, with the wait
/// for that acceptance bounded separately by the same deadline.
class RemoteCall {
  RemoteCall(this.session);

  final ProjectSession session;

  Future<RemoteNotSent<T>?> _gate<T>(Duration? connectWait) async {
    if (session.isUp) return null;
    if (connectWait == null) return const RemoteNotSent();
    return switch (await session.awaitUp(connectWait)) {
      ConnectUp() => null,
      ConnectBlocked(:final reason) => RemoteNotSent<T>(blocked: reason),
      ConnectTimedOut() || ConnectClosed() => const RemoteNotSent(),
    };
  }

  RemoteNoAnswer<T> _noAnswer<T>(Duration deadline, Object? error) {
    if (deadline <= _kProbeDeadlineCeiling) session.transport.noteNoAnswer();
    return RemoteNoAnswer<T>(error: error);
  }

  /// Sends [message] and waits at most [deadline] for the transport to accept
  /// it. Null means the wait ran out with the frame still queued, so it may yet
  /// go out: no answer, not "never sent".
  Future<SendOutcome?> _send(
    Map<String, dynamic> message,
    String? checkoutId,
    Duration deadline,
  ) {
    // A send settles only once its record is written, so a peer that stops
    // reading (flow control exhausted while the link still acks) would
    // otherwise hold the call before its reply timer starts, forever, and the
    // stream's health check would never hear of it.
    //
    // `then` builds a fresh nullable future, so the timeout's null fallback is
    // accepted whatever covariant future the send returned.
    return Future<SendOutcome?>.sync(
      () => checkoutId == null
          ? session.trySend(message)
          : session.trySendForCheckout(checkoutId, message),
    ).then<SendOutcome?>(
      (o) => o,
      onError: (Object _) => SendOutcome.failed,
    ).timeout(deadline, onTimeout: () => null);
  }

  /// A request whose reply arrives as a pushed message that the caller's router
  /// completes on the [PendingReply] handed to [register]. The reply is
  /// registered before the send so an answer cannot beat it, but its timeout
  /// starts only once the send is accepted. A send not accepted within
  /// [deadline] ends as no answer too, so a call can take up to twice it.
  /// [timeoutError] keeps a site's own timeout error.
  Future<RemoteResult<T>> message<T>({
    required Map<String, dynamic> message,
    required void Function(PendingReply<T> reply) register,
    required Duration deadline,
    String? checkoutId,
    Duration? connectWait,
    void Function()? onAbandon,
    void Function()? onTimeout,
    Object Function()? timeoutError,
  }) async {
    final gate = await _gate<T>(connectWait);
    if (gate != null) return gate;
    var timedOut = false;
    final reply = session.newPending<T>(
      timeout: deadline,
      armed: false,
      onAbandon: onAbandon,
      onTimeout: () {
        timedOut = true;
        onTimeout?.call();
      },
      timeoutError: timeoutError,
    );
    // Failed before anyone awaits it (a refused send, a down during the send):
    // observe it here so that is not an unhandled error.
    reply.future.ignore();
    register(reply);
    final outcome = await _send(message, checkoutId, deadline);
    if (outcome == null && !reply.isCompleted) {
      final error =
          timeoutError?.call() ??
          TimeoutException('No reply from the agent', deadline);
      reply.fail(error);
      onTimeout?.call();
      return _noAnswer<T>(deadline, error);
    }
    if (outcome != null && outcome != SendOutcome.accepted) {
      reply.fail(const NotConnectedException());
      return const RemoteNotSent();
    }
    reply.arm();
    try {
      return RemoteConfirmed<T>(await reply.future);
    } on SessionDownException {
      return const RemoteLostAfterSend();
    } catch (e) {
      if (timedOut) return _noAnswer<T>(deadline, e);
      // A teardown disposes each service first, and each fails its own replies
      // with its own error before the session's down failure reaches them: the
      // agent refused nothing, the channel went away.
      if (session.isDown || session.isClosed) {
        return const RemoteLostAfterSend();
      }
      if (e is TimeoutException) return _noAnswer<T>(deadline, e);
      return RemoteRefused<T>(e);
    }
  }

  /// [message] for a site whose reply is a bare future ([done]) rather than a
  /// [PendingReply]: a `ReplyLatch` or a completer its router completes.
  Future<RemoteResult<void>> latched({
    required Map<String, dynamic> message,
    required Future<void> done,
    required Duration deadline,
    String? checkoutId,
    Duration? connectWait,
    Object Function()? timeoutError,
  }) async {
    // A call that returns before listening below would leave a [done] its
    // router later fails as an unhandled error.
    done.ignore();
    final gate = await _gate<void>(connectWait);
    if (gate != null) return gate;
    final result = Completer<RemoteResult<void>>();
    var accepted = false;
    var downBeforeAcceptance = false;
    Timer? timer;
    void settle(RemoteResult<void> r) {
      if (!result.isCompleted) result.complete(r);
    }

    // Listening before the send: a reply or a drop can land while it is awaited.
    unawaited(
      done.then<void>(
        (_) => settle(const RemoteConfirmed<void>(null)),
        onError: (Object e) {
          // Classified as [message] classifies a failed reply. A service torn
          // down with the session fails its latch with its own error, which
          // is a drop, not the agent's refusal.
          if (e is SessionDownException || session.isDown || session.isClosed) {
            if (accepted) {
              settle(const RemoteLostAfterSend());
            } else {
              // Whether it went out is the send's to say, below.
              downBeforeAcceptance = true;
            }
          } else if (e is TimeoutException) {
            settle(_noAnswer<void>(deadline, e));
          } else {
            settle(RemoteRefused<void>(e));
          }
        },
      ),
    );
    final downSub = session.downEvents.listen((_) {
      if (accepted) {
        settle(const RemoteLostAfterSend());
      } else {
        downBeforeAcceptance = true;
      }
    });
    try {
      final outcome = await _send(message, checkoutId, deadline);
      if (outcome == null) {
        if (!result.isCompleted) {
          settle(_noAnswer<void>(deadline, timeoutError?.call()));
        }
      } else if (outcome != SendOutcome.accepted) {
        settle(const RemoteNotSent());
      } else {
        accepted = true;
        if (downBeforeAcceptance) {
          settle(const RemoteLostAfterSend());
        } else {
          timer = Timer(deadline, () {
            if (result.isCompleted) return;
            settle(_noAnswer<void>(deadline, timeoutError?.call()));
          });
        }
      }
      return await result.future;
    } finally {
      timer?.cancel();
      // Not awaited: a broadcast cancel settles with the next microtask turn, and
      // a caller must not wait on that to be handed its result.
      unawaited(downSub.cancel());
    }
  }

  /// An RPC on this project's transport. [deadline] starts at acceptance;
  /// [idempotencyKey] lets the bridge replay a stored answer to a repeat.
  Future<RemoteResult<Map<String, dynamic>>> request(
    String method, {
    Map<String, dynamic>? params,
    Duration deadline = RpcDeadline.fast,
    bool viaOwnStream = false,
    String? idempotencyKey,
    Duration? connectWait,
  }) async {
    final gate = await _gate<Map<String, dynamic>>(connectWait);
    if (gate != null) return gate;
    // No probe here: the transport already probes its own fast-class timeouts
    // and deliberately leaves longer ones alone, as their silence is not
    // evidence of a dead stream.
    return _requestResult(
      session.transport,
      method,
      params: params,
      deadline: deadline,
      viaOwnStream: viaOwnStream,
      idempotencyKey: idempotencyKey,
    );
  }
}

/// [RemoteCall.request] for the control plane, which has no [ProjectSession].
/// [machineStatus] lets a wait end at once when the machine is blocked.
Future<RemoteResult<Map<String, dynamic>>> remoteRequest(
  AgentTransport transport,
  String method, {
  Map<String, dynamic>? params,
  Duration deadline = RpcDeadline.fast,
  String? idempotencyKey,
  Duration? connectWait,
  Stream<SupervisorStatus?>? machineStatus,
}) async {
  if (!transport.isEstablished) {
    if (connectWait == null) return const RemoteNotSent();
    final gate = await _awaitEstablished(transport, connectWait, machineStatus);
    if (gate != null) return gate;
  }
  return _requestResult(
    transport,
    method,
    params: params,
    deadline: deadline,
    idempotencyKey: idempotencyKey,
  );
}

Future<RemoteNotSent<Map<String, dynamic>>?> _awaitEstablished(
  AgentTransport transport,
  Duration wait,
  Stream<SupervisorStatus?>? machineStatus,
) async {
  final done = Completer<RemoteNotSent<Map<String, dynamic>>?>();
  void finish(RemoteNotSent<Map<String, dynamic>>? r) {
    if (!done.isCompleted) done.complete(r);
  }

  final timer = Timer(wait, () => finish(const RemoteNotSent()));
  final statusSub = machineStatus?.listen((status) {
    if (status is Blocked) finish(RemoteNotSent(blocked: status.reason));
  });
  unawaited(
    transport.whenEstablished().then<void>(
      (_) => finish(null),
      // Disposed while waiting: nothing will ever carry it.
      onError: (Object _) => finish(const RemoteNotSent()),
    ),
  );
  try {
    return await done.future;
  } finally {
    timer.cancel();
    // Not awaited, as in [RemoteCall.latched]: the cancel must not hold the
    // gate's answer.
    if (statusSub != null) unawaited(statusSub.cancel());
  }
}

Future<RemoteResult<Map<String, dynamic>>> _requestResult(
  AgentTransport transport,
  String method, {
  Map<String, dynamic>? params,
  required Duration deadline,
  bool viaOwnStream = false,
  String? idempotencyKey,
}) async {
  try {
    return RemoteConfirmed(
      await transport.request(
        method,
        params: params,
        timeout: deadline,
        viaOwnStream: viaOwnStream,
        idempotencyKey: idempotencyKey,
      ),
    );
  } catch (e) {
    return switch (classifyRpcFailure(e)) {
      RpcFailureKind.notSent => const RemoteNotSent(),
      // A plain E_TIMEOUT reads as the generic timeout; anything else keeps its
      // own error so an unexpected failure is not rewritten as a timeout.
      RpcFailureKind.noAnswer => RemoteNoAnswer(
        error: e is RpcException && e.code == 'E_TIMEOUT' ? null : e,
      ),
      RpcFailureKind.lostAfterSend => const RemoteLostAfterSend(),
      RpcFailureKind.application => RemoteRefused(e),
    };
  }
}
