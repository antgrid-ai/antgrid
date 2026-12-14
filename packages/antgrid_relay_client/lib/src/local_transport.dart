import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:web_socket_channel/io.dart';

import 'agent_transport.dart';
import 'buffered_agent_transport.dart';
import 'relay_service.dart' show RelayNetTap;
import 'upload_stream.dart';

/// Thrown when the local agent's WebSocket closes during the handshake.
///
/// [closeCode] is the WS close code from the server (e.g. 4401 = bad token,
/// 4409 = another app already owns the agent).
class LocalTransportHandshakeException implements Exception {
  final int? closeCode;
  final String? closeReason;
  final String message;
  LocalTransportHandshakeException(
    this.message, {
    this.closeCode,
    this.closeReason,
  });
  @override
  String toString() =>
      'LocalTransportHandshakeException($closeCode, $closeReason): $message';
}

/// Concrete [AgentTransport] that talks to a co-located agent over a
/// loopback WebSocket (the agent's `LocalListener`, started by
/// `antgrid serve --local`).
///
/// Wire protocol (mirror of `evals/helpers/local-client.ts`):
///   1. Open WS to ws://127.0.0.1:[port]
///   2. Send `{type:'hello', token, appPid, appVersion}`
///   3. Wait for `{type:'ready'}` (anything else = handshake failure)
///   4. Subsequent frames are `{channel, ...message}` JSON envelopes.
class LocalTransport extends BufferedAgentTransport {
  final int port;
  final String token;
  final int appPid;
  final String appVersion;

  /// Frame-capture hook, or null when unarmed. See [_dropped] for what this
  /// records and, more importantly, what it deliberately does not.
  RelayNetTap? netTap;

  /// Bounds a single loopback WS upgrade attempt in [connect]. Injectable for
  /// tests.
  ///
  /// Sized for headroom, not network latency: the upgrade is a ~2ms loopback
  /// handshake, but on macOS the app process pays a first-connect tax Windows
  /// never does — lazy Network/Security framework init plus Gatekeeper /
  /// local-network evaluation on a freshly-signed bundle — and that lands on
  /// top of cold-start main-isolate saturation, which delays the Dart-side
  /// completion of an already-open socket. A tight 5s budget tripped on the
  /// first project open (`WS connect timed out`) even though the bridge had
  /// accepted the connection; 15s absorbs it, costing nothing on the warm path.
  final Duration connectTimeout;

  /// Where a loopback upload writes the temp file whose path it hands the
  /// bridge. Must be a directory the bridge process can read too: a packaged
  /// app's system temp can be redirected into a package-private folder, and
  /// the bridge may belong to another install sharing the same host directory.
  /// Null falls back to the system temp, which is only safe when app and
  /// bridge share one filesystem view (tests, unpackaged dev builds).
  final String? uploadTempDir;

  IOWebSocketChannel? _ch;
  StreamSubscription? _sub;

  /// Replies awaited by in-flight `file:upload-local` requests, keyed by
  /// requestId — [dispatchDecoded] claims each `file:upload-result` here
  /// instead of publishing it to [messages].
  final _uploadReplies = <String, Completer<Map<String, dynamic>>>{};

  /// The WS close code from the socket's last teardown after a successful
  /// handshake (e.g. 4409 = another app superseded ownership of the project).
  /// Null until the first post-ready close; a pre-ready refusal surfaces its
  /// code through [LocalTransportHandshakeException.closeCode] instead.
  int? get lastCloseCode => _lastCloseCode;
  int? _lastCloseCode;

  LocalTransport({
    required this.port,
    required this.token,
    required this.appPid,
    this.appVersion = 'app',
    this.connectTimeout = const Duration(seconds: 15),
    this.netTap,
    this.uploadTempDir,
  });

  /// Records a frame that never left, or never reached dispatch.
  ///
  /// This side records DROPS ONLY, and that asymmetry is the design. Loopback
  /// is point to point with no intermediary, so the agent's `LocalListener` is
  /// the far end of this very socket and already sees every frame that crossed
  /// it — capturing the successful ones here too would double every row of a
  /// merged capture. What the bridge cannot see is a frame this app never put
  /// on the wire, and a handshake the bridge refused looks from here like
  /// nothing at all. Those are the gaps this fills.
  ///
  /// Never carries a payload. The app's mirror of the schema has no body field
  /// at all (`app/lib/util/netwatch.dart`), and the one frame this class sends
  /// outside [send] is the hello — which carries the core's shared token, so no
  /// site here may ever record frame text.
  void _dropped(
    String dir,
    String reason, {
    String? channel,
    String? msgType,
    String? frameId,
    int? bytes,
    Map<String, Object?>? detail,
  }) {
    netTap?.call({
      'op': 'frame',
      'dir': dir,
      'kind': 'drop',
      'transport': 'local',
      'channel': channel,
      'msgType': msgType,
      'frameId': frameId,
      'bytes': bytes,
      'reason': reason,
      'detail': detail,
    });
  }

  @override
  bool get isLocal => true;

  @override
  Future<void> connect() async {
    try {
      await _connect();
    } catch (_) {
      // Any connect failure: tear down so a discarded transport doesn't leak
      // its socket, subscription, or the two broadcast controllers. dispose()
      // is idempotent, so this is the single teardown point and callers needn't
      // dispose on failure themselves.
      await dispose();
      rethrow;
    }
  }

  /// Opens the loopback WS, bounding each attempt by [connectTimeout].
  ///
  /// Bounding matters because the upgrade runs before the `ready` guard, so a
  /// port that accepts the socket but stalls the upgrade would hang the open
  /// forever. We retry once on timeout: `Future.timeout` can't cancel the
  /// in-flight `WebSocket.connect`, so on timeout we attach a continuation that
  /// closes the socket if it connects late — otherwise that orphaned socket
  /// would leak an open FD (the caller has already moved on to the retry). By
  /// the retry the main isolate has usually drained, so the second attempt's
  /// completion is scheduled promptly.
  Future<WebSocket> _connectWebSocket() async {
    const maxAttempts = 2;
    for (var attempt = 1; attempt <= maxAttempts; attempt++) {
      // Named `pendingWs` (not `pending`) to avoid shadowing the inherited
      // BufferedAgentTransport.pending RPC table.
      final pendingWs = WebSocket.connect('ws://127.0.0.1:$port');
      try {
        return await pendingWs.timeout(connectTimeout);
      } on TimeoutException {
        // The timed-out connect keeps running; reap it so a late success
        // doesn't leak an open socket. onError swallows the connect's own
        // failure (already abandoned) without an unhandled-rejection.
        unawaited(pendingWs.then((ws) => ws.close(), onError: (_) {}));
        if (attempt == maxAttempts) {
          // Recorded because it is the one connect failure with NO bridge-side
          // counterpart: a port that accepts the socket and never upgrades it
          // leaves the listener with nothing to log, so without this row the
          // capture simply stops with no explanation.
          _dropped(
            'tx',
            'connect-timeout',
            detail: {
              'attempts': maxAttempts,
              'ms': connectTimeout.inMilliseconds,
            },
          );
          throw LocalTransportHandshakeException(
            'WS connect timed out after ${connectTimeout.inMilliseconds}ms'
            ' ($maxAttempts attempts)',
          );
        }
      }
    }
    // Unreachable: the loop either returns or throws on the final attempt.
    throw StateError('unreachable');
  }

  Future<void> _connect() async {
    final ws = await _connectWebSocket();
    _ch = IOWebSocketChannel(ws);

    // IOWebSocketChannel.stream is single-subscription — install one
    // listener that routes to the handshake completer until `ready`,
    // then flips into the regular dispatcher.
    final ready = Completer<void>();
    var handshakeDone = false;

    _sub = _ch!.stream.listen(
      (data) {
        if (!handshakeDone) {
          try {
            final m = jsonDecode(data as String) as Map<String, dynamic>;
            if (m['type'] == 'ready') {
              handshakeDone = true;
              if (!ready.isCompleted) ready.complete();
            } else if (!ready.isCompleted) {
              // Only the reply's `type`, never the map: this is the handshake
              // leg, and nothing on it is worth the risk of recording verbatim.
              final replyType = m['type'];
              _dropped(
                'rx',
                'handshake-not-ready',
                msgType: 'hello',
                detail: replyType is String ? {'replyType': replyType} : null,
              );
              ready.completeError(StateError('handshake: $m'));
            }
          } catch (e) {
            // The type alone. A `FormatException` prints the source it choked
            // on, which on this leg is the agent's answer to a frame carrying
            // our token — not a string to copy into a capture file.
            _dropped(
              'rx',
              'handshake-unparseable',
              msgType: 'hello',
              detail: {'error': '${e.runtimeType}'},
            );
            if (!ready.isCompleted) ready.completeError(e);
          }
          return;
        }
        try {
          final env = jsonDecode(data as String) as Map<String, dynamic>;
          final channel = (env['channel'] as String?) ?? 'control';
          env.remove('channel');
          dispatchDecoded(env, channel);
        } catch (e) {
          // A frame the agent sent and this app threw away is invisible in the
          // bridge's half of the capture, which records it as delivered — the
          // two halves disagreeing is the only evidence there is.
          _dropped(
            'rx',
            'unparseable',
            // UTF-8, because the bridge counts the same frame with
            // `Buffer.byteLength`: a String's `length` is UTF-16 code units, and
            // a join printing both in one `bytes` column would show a size
            // discrepancy that reads as truncation on the wire.
            bytes: data is String ? utf8.encode(data).length : null,
            detail: {'error': '${e.runtimeType}'},
          );
        }
      },
      onError: (e) {
        if (!ready.isCompleted) {
          _dropped(
            'rx',
            'handshake-socket-error',
            msgType: 'hello',
            detail: {'error': '${e.runtimeType}'},
          );
          ready.completeError(e);
        } else {
          setState(TransportState.error);
        }
      },
      onDone: () {
        if (!ready.isCompleted) {
          // The close code is the whole message here, and it is the direct
          // counterpart to the listener's own `recordHelloRefused`: 4401 bad
          // token, 4409 superseded, 4410 too old to route a managed checkout.
          // The bridge records WHY it refused; this records that we were
          // refused, so one capture answers "won't connect" from both ends.
          _dropped(
            'rx',
            'handshake-closed',
            msgType: 'hello',
            detail: {if (_ch?.closeCode != null) 'closeCode': _ch!.closeCode!},
          );
          ready.completeError(
            LocalTransportHandshakeException(
              'socket closed before ready',
              closeCode: _ch?.closeCode,
              closeReason: _ch?.closeReason,
            ),
          );
        } else {
          // The loopback listener never reconnects a superseded or dropped
          // socket, and two app instances racing to reopen it would just war
          // over ownership again — so this is a terminal state, not a retry
          // point. failAllPending fails in-flight RPCs immediately instead of
          // letting each one burn its own timeout waiting on a dead channel.
          final code = _ch?.closeCode;
          _lastCloseCode = code;
          _dropped(
            'rx',
            'socket-closed',
            detail: {if (code != null) 'closeCode': code},
          );
          unawaited(_sub?.cancel() ?? Future.value());
          _sub = null;
          _ch = null;
          failAllPending(
            code: code == 4409 ? 'E_SUPERSEDED' : 'E_SOCKET_CLOSED',
            message: code == 4409
                ? 'another app took over this project (close code 4409)'
                : 'local socket closed (close code $code)',
          );
          setState(
            code == 4409 ? TransportState.error : TransportState.disconnected,
          );
        }
      },
    );

    _ch!.sink.add(
      jsonEncode({
        'type': 'hello',
        'token': token,
        'appPid': appPid,
        'appVersion': appVersion,
      }),
    );

    try {
      await ready.future.timeout(const Duration(seconds: 3));
    } catch (e) {
      await _sub?.cancel();
      _sub = null;
      setState(TransportState.error);
      await _ch?.sink.close();
      _ch = null;
      rethrow;
    }

    setState(TransportState.connected);

    try {
      final snap = await request(
        'state.snapshot',
        params: {
          'types': ['*'],
          // The native path excludes the same type for the same reason
          // (`_kHeavyReplayTypes` in machine_session.dart): the tree is listed
          // per directory on demand, and a whole-tree frame folded into the
          // replay would be one per managed worktree that no reader wants.
          'exclude': const ['tree:full'],
        },
        timeout: const Duration(seconds: 5),
      );
      final frames = (snap['frames'] as List?) ?? const [];
      for (final raw in frames) {
        if (raw is Map) {
          snapshotCache.add(
            InboundMessage('control', raw.cast<String, dynamic>()),
          );
        }
      }
      endSnapshot(answered: true);
    } on RpcException {
      // A timed-out or refused snapshot is not fatal: subscribers get live
      // frames only.
      endSnapshot(answered: false);
    }
    // Born established: fire the tier-3 hydrators once. A local session never
    // re-establishes (no handshake), so this is the only replay — no reconnect
    // staleness to reconcile, unlike a StreamTransport.
    redriveHydrators();
  }

  @override
  Future<void> send(
    Map<String, dynamic> message, {
    String channel = 'control',
  }) async {
    await trySend(message, channel: channel);
  }

  @override
  Future<SendOutcome> trySend(
    Map<String, dynamic> message, {
    String channel = 'control',
  }) async {
    final ch = _ch;
    if (ch == null) {
      // A send after teardown (or before connect) reaches no wire at all, so
      // the bridge has no record of it and the caller is left awaiting a reply
      // to a message that was never sent — which is exactly the symptom this
      // row explains.
      _dropped(
        'tx',
        'no-channel',
        channel: channel,
        msgType: message['type'] as String?,
        frameId: message['id'] as String?,
      );
      return SendOutcome.notConnected;
    }
    try {
      ch.sink.add(jsonEncode({'channel': channel, ...message}));
    } catch (e) {
      _dropped(
        'tx',
        'send-failed',
        channel: channel,
        msgType: message['type'] as String?,
        frameId: message['id'] as String?,
        detail: {'error': '${e.runtimeType}'},
      );
      return SendOutcome.failed;
    }
    return SendOutcome.accepted;
  }

  /// Without this row a failed request would be visible only as a thrown
  /// error in the app, and the bridge, which saw nothing, cannot explain it.
  @override
  void noteRequestFailed(RequestFailure failure) {
    _dropped(
      'tx',
      'request-failed',
      msgType: 'request',
      detail: {
        'method': failure.method,
        'failure': failure.kind.name,
        'code': failure.code,
        'sent': failure.sent,
        'elapsedMs': failure.elapsedMs,
      },
    );
  }

  /// The bridge shares this machine's filesystem, so a loopback upload
  /// writes [bytes] to a temp file and names it in one `file:upload-local`
  /// instead of carrying the bytes over the socket.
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
    final exchange = _LocalUploadExchange(requestId);
    // Registered synchronously so a dispose or socket close that lands while
    // the temp file is still being written fails this upload too.
    final reply = Completer<Map<String, dynamic>>();
    reply.future.ignore();
    _uploadReplies[requestId] = reply;
    unawaited(
      _runLocalUpload(exchange, reply.future, {
        'type': 'file:upload-local',
        'projectId': projectId,
        'checkoutId': checkoutId,
        'requestId': requestId,
        'fileName': fileName,
        'mimeType': ?mimeType,
      }, bytes, onProgress),
    );
    return exchange;
  }

  Future<void> _runLocalUpload(
    _LocalUploadExchange exchange,
    Future<Map<String, dynamic>> reply,
    Map<String, dynamic> request,
    Uint8List bytes,
    void Function(int sent, int total)? onProgress,
  ) async {
    Directory? dir;
    try {
      final parent = uploadTempDir == null
          ? Directory.systemTemp
          : await Directory(uploadTempDir!).create(recursive: true);
      dir = await parent.createTemp('antgrid-upload-');
      // The bridge stages under the request's fileName, never the source's.
      final source = File('${dir.path}${Platform.pathSeparator}upload');
      try {
        await source.writeAsBytes(bytes, flush: true);
      } catch (e) {
        throw UploadFailure('WRITE_FAILED', message: '$e');
      }
      if (exchange.settled) return;
      if (_ch == null) throw const UploadFailure('TRANSPORT_CLOSED');
      onProgress?.call(0, bytes.length);
      await send({...request, 'sourcePath': source.path});
      // A cancelled upload still waits here: the bridge may be copying the
      // temp file, which is deleted only once it answers or times out.
      final json = await reply.timeout(
        kUploadResultTimeout,
        onTimeout: () => throw const UploadFailure('TIMEOUT'),
      );
      final result = UploadStreamResult.tryParse(
        json,
        requestId: exchange.requestId,
      );
      if (result == null) throw const UploadFailure('PROTOCOL');
      if (result.ok) onProgress?.call(bytes.length, bytes.length);
      exchange.settle(result);
    } on UploadFailure catch (failure) {
      exchange.settle(failure);
    } catch (e) {
      exchange.settle(UploadFailure('WRITE_FAILED', message: '$e'));
    } finally {
      _uploadReplies.remove(exchange.requestId);
      if (dir != null) {
        unawaited(dir.delete(recursive: true).then((_) {}, onError: (_) {}));
      }
    }
  }

  @override
  void dispatchDecoded(Map<String, dynamic> json, String channel) {
    if (json['type'] == 'file:upload-result') {
      final reply = _uploadReplies[json['requestId']];
      if (reply != null) {
        if (!reply.isCompleted) reply.complete(json);
        return;
      }
    }
    super.dispatchDecoded(json, channel);
  }

  @override
  void failAllPending({
    String code = 'E_DISPOSED',
    String message = 'transport disposed',
  }) {
    for (final reply in _uploadReplies.values) {
      if (!reply.isCompleted) {
        reply.completeError(const UploadFailure('TRANSPORT_CLOSED'));
      }
    }
    super.failAllPending(code: code, message: message);
  }

  @override
  Future<void> dispose() async {
    failAllPending();
    clearHydrators();
    snapshotCache.clear();
    await _sub?.cancel();
    await _ch?.sink.close();
    await outbound.close();
    await stateController.close();
  }
}

class _LocalUploadExchange implements UploadExchange {
  _LocalUploadExchange(this.requestId) {
    _result.future.ignore();
  }

  @override
  final String requestId;
  final _result = Completer<UploadStreamResult>();

  bool get settled => _result.isCompleted;

  void settle(Object outcome) {
    if (settled) return;
    if (outcome is UploadStreamResult) {
      _result.complete(outcome);
    } else {
      _result.completeError(outcome);
    }
  }

  @override
  Future<UploadStreamResult> get result => _result.future;

  @override
  void cancel() => settle(const UploadFailure('CANCELLED'));
}
