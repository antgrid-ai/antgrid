import 'dart:async';

import 'package:antgrid_relay_client/antgrid_relay_client.dart';
import 'package:test/test.dart';

void main() {
  RpcFailureKind kindOf(String code) =>
      classifyRpcFailure(RpcException(code, 'x'));

  group('classifyRpcFailure', () {
    test('codes that never left are notSent', () {
      for (final code in [
        'E_NOT_CONNECTED',
        'E_REQUEST_TOO_LARGE',
        'E_NOT_ESTABLISHED',
      ]) {
        expect(kindOf(code), RpcFailureKind.notSent, reason: code);
      }
    });

    test('a timeout is noAnswer', () {
      expect(kindOf('E_TIMEOUT'), RpcFailureKind.noAnswer);
    });

    test('codes that break the path after the send are lostAfterSend', () {
      for (final code in [
        'E_SEND_FAILED',
        'E_SESSION_DOWN',
        'E_STREAM_RESET',
        'E_DISPOSED',
        'E_SOCKET_CLOSED',
        'E_SUPERSEDED',
        'E_GENERATION_REPLACED',
        'E_RPC_STREAM_ENDED',
      ]) {
        expect(kindOf(code), RpcFailureKind.lostAfterSend, reason: code);
      }
    });

    test('every other code is an application answer', () {
      for (final code in [
        'E_UNKNOWN',
        'E_UNKNOWN_METHOD',
        'E_BAD_PARAMS',
        'E_HANDLER',
        'E_STALE_CURSOR',
        'E_RESPONSE_TOO_LARGE',
        'NOT_ALLOWED',
        'UNKNOWN_PROJECT',
        'DELETE_FAILED',
        'SCHEDULE_NOT_FOUND',
      ]) {
        expect(kindOf(code), RpcFailureKind.application, reason: code);
      }
    });

    test('a TimeoutException is noAnswer', () {
      expect(
        classifyRpcFailure(TimeoutException('late')),
        RpcFailureKind.noAnswer,
      );
    });

    test('anything else is noAnswer, never swallowed as not sent', () {
      expect(classifyRpcFailure(StateError('x')), RpcFailureKind.noAnswer);
      expect(classifyRpcFailure(Exception('boom')), RpcFailureKind.noAnswer);
    });
  });

  group('RpcDeadline', () {
    test('keeps the documented classes', () {
      expect(RpcDeadline.fast, const Duration(seconds: 10));
      expect(RpcDeadline.heavy, const Duration(seconds: 60));
      expect(RpcDeadline.long, const Duration(seconds: 150));
      expect(RpcDeadline.probe, const Duration(seconds: 5));
    });
  });
}
