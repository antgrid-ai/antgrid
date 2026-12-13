import 'agent_transport.dart';

/// Where a failed RPC stopped, which decides whether repeating it is safe and
/// what the user can be told.
enum RpcFailureKind {
  /// It never left this process; repeating it cannot double-execute.
  notSent,

  /// It was sent and nothing came back in time. The bridge may still be
  /// working on it, so a mutation's outcome is unknown.
  noAnswer,

  /// It was sent, then the path to the bridge broke before an answer arrived.
  /// Bytes may have been delivered, so a mutation's outcome is unknown.
  lostAfterSend,

  /// The bridge answered, with a refusal or an error of its own.
  application,
}

const _notSentCodes = <String>{
  'E_NOT_CONNECTED',
  'E_REQUEST_TOO_LARGE',
  'E_NOT_ESTABLISHED',
};

const _lostAfterSendCodes = <String>{
  'E_SEND_FAILED',
  'E_SESSION_DOWN',
  'E_STREAM_RESET',
  'E_DISPOSED',
  'E_SOCKET_CLOSED',
  'E_SUPERSEDED',
  'E_GENERATION_REPLACED',
  'E_RPC_STREAM_ENDED',
};

/// Classifies by the code, not the exception type: the application subtype is
/// private to the transport and callers' fakes throw a plain [RpcException] to
/// stand in for a bridge refusal. An error that is not an [RpcException] is
/// [RpcFailureKind.noAnswer], so it is surfaced for retry instead of being
/// mistaken for a connection that is merely coming up.
RpcFailureKind classifyRpcFailure(Object error) {
  if (error is! RpcException) return RpcFailureKind.noAnswer;
  final code = error.code;
  if (_notSentCodes.contains(code)) return RpcFailureKind.notSent;
  if (code == 'E_TIMEOUT') return RpcFailureKind.noAnswer;
  if (_lostAfterSendCodes.contains(code)) return RpcFailureKind.lostAfterSend;
  return RpcFailureKind.application;
}
