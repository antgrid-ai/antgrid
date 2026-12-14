import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:antgrid_relay_client/antgrid_relay_client.dart';
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:uuid/uuid.dart';

import '../util/ab_log.dart';

/// Opens the tunnel stream for one accepted local connection.
typedef TunnelTcpOpener = TunnelTcpChannel Function(String connId);

/// Listens on a loopback port and turns every accepted TCP connection into one
/// tunnel stream to the same port on the bridge's machine.
///
/// Nothing here parses HTTP: the WebView talks to its dev server byte for byte,
/// so headers, cookies, redirects, WebSockets and TLS all behave as they would
/// on the dev machine itself.
class PreviewPortForwarder {
  PreviewPortForwarder({
    required TunnelTcpOpener open,
    String Function()? mintConnId,
  }) : _open = open,
       _mintConnId = mintConnId ?? (() => const Uuid().v4());

  TunnelTcpOpener? _open;
  final String Function() _mintConnId;

  /// IPv4 first, then IPv6 when the host has it.
  final List<ServerSocket> _servers = [];
  final Set<_Connection> _live = {};
  int _port = 0;
  bool _closed = false;

  _SelfProbe? _probe;
  Future<bool>? _ensuring;

  /// The port the WebView must load. Differs from the requested one only when
  /// that port was already taken locally.
  int get port => _port;

  /// Binds IPv4 and IPv6 loopback on one shared port: [preferredPort] when both
  /// are free, otherwise an ephemeral port free on both. `localhost` resolves
  /// to either family depending on the platform, and a foreign listener on the
  /// other family's loopback would silently answer for the tab, so a port
  /// taken on one family is never used on the other. IPv6 is skipped only when
  /// the host has no IPv6 loopback at all.
  Future<int> start(int preferredPort) async {
    var port = preferredPort;
    for (var attempt = 0; attempt < _maxBindAttempts; attempt++) {
      final ServerSocket v4;
      try {
        v4 = await ServerSocket.bind(InternetAddress.loopbackIPv4, port);
      } on SocketException {
        if (port == 0) rethrow;
        port = 0;
        continue;
      }
      ServerSocket? v6;
      try {
        v6 = await ServerSocket.bind(
          InternetAddress.loopbackIPv6,
          v4.port,
          v6Only: true,
        );
      } on SocketException {
        if (await _ipv6LoopbackExists()) {
          await v4.close();
          port = 0;
          continue;
        }
      }
      _port = v4.port;
      _servers.add(v4);
      v4.listen(_accept, onError: _onServerError);
      if (v6 != null) {
        _servers.add(v6);
        v6.listen(_accept, onError: _onServerError);
      }
      return _port;
    }
    throw const SocketException(
      'no loopback port was free on both IPv4 and IPv6',
    );
  }

  static const _maxBindAttempts = 8;

  static Future<bool> _ipv6LoopbackExists() async {
    try {
      final probe = await ServerSocket.bind(
        InternetAddress.loopbackIPv6,
        0,
        v6Only: true,
      );
      await probe.close();
      return true;
    } on SocketException {
      return false;
    }
  }

  void _onServerError(Object error) {
    AbLog.warn(
      'preview',
      'forwarder accept failed',
      fields: {'port': _port, 'error': '$error'},
    );
  }

  void _accept(Socket socket) {
    final probe = _probe;
    if (probe != null) {
      final source = probe.sourcePort;
      // The accept and the probe's connect complete as two separate events in
      // either order, so until the probe knows its own source port nothing
      // accepted can be told apart from a WebView connection.
      if (source == null) {
        probe.held.add(socket);
        return;
      }
      if (socket.remotePort == source &&
          socket.remoteAddress.type == probe.family) {
        socket.destroy();
        if (!probe.accepted.isCompleted) probe.accepted.complete(true);
        return;
      }
    }
    _admit(socket);
  }

  void _admit(Socket socket) {
    final open = _open;
    if (_closed || open == null) {
      if (open == null) {
        AbLog.info(
          'preview',
          'tunnel connection refused while no session is bound',
          fields: {'port': _port},
        );
      }
      socket.destroy();
      return;
    }
    // Small request/response exchanges dominate a dev-server preview; Nagle
    // would add its delay to every one of them.
    socket.setOption(SocketOption.tcpNoDelay, true);
    final connId = _mintConnId();
    final connection = _Connection(
      socket,
      open(connId),
      _live.remove,
      connId: connId,
      port: _port,
    );
    _live.add(connection);
    connection.start();
  }

  /// Points new connections at another transport, or with null refuses them
  /// while the listener is kept bound. Connections already open stay on the
  /// transport they were opened on.
  void rebind(TunnelTcpOpener? open) => _open = open;

  /// Whether every bound loopback listener still delivers connections to this
  /// forwarder, found by connecting to each one and waiting for that very
  /// connection to be accepted here; it never reaches the tunnel.
  ///
  /// iOS reclaims a suspended app's listening sockets without telling the
  /// owner (Apple TN2277): the `ServerSocket` stream reports no error, and the
  /// WebView's loads are refused until the port is bound again. A connection
  /// that is accepted somewhere else, by another process that took the port,
  /// also counts as not listening.
  Future<bool> isListening() async {
    if (_closed || _servers.isEmpty) return false;
    final addresses = [
      InternetAddress.loopbackIPv4,
      if (_servers.length > 1) InternetAddress.loopbackIPv6,
    ];
    for (final address in addresses) {
      if (!await _acceptsOwnConnection(address)) return false;
    }
    return true;
  }

  static const _probeTimeout = Duration(seconds: 1);

  Future<bool> _acceptsOwnConnection(InternetAddress address) async {
    final probe = _SelfProbe(address.type);
    _probe = probe;
    Socket? socket;
    try {
      socket = await Socket.connect(address, _port, timeout: _probeTimeout);
      probe.sourcePort = socket.port;
      probe.held
        ..forEach(_accept)
        ..clear();
      return await probe.accepted.future.timeout(
        _probeTimeout,
        onTimeout: () => false,
      );
    } on SocketException {
      return false;
    } finally {
      socket?.destroy();
      if (identical(_probe, probe)) _probe = null;
      probe.held.forEach(_admit);
    }
  }

  /// Binds the listeners again when [isListening] finds them gone, preferring
  /// the port already in use so the tab's origin, and with it its cookies and
  /// storage, stays the same. Connections already accepted are left alone.
  /// Returns whether it re-bound; [port] then says where. Concurrent calls
  /// share one check.
  Future<bool> ensureListening() =>
      _ensuring ??= _ensureListening().whenComplete(() => _ensuring = null);

  Future<bool> _ensureListening() async {
    if (await isListening() || _closed) return false;
    await _closeListeners();
    if (_closed) return false;
    await start(_port);
    if (_closed) {
      await _closeListeners();
      return false;
    }
    return true;
  }

  Future<void> _closeListeners() async {
    final stale = List.of(_servers);
    _servers.clear();
    for (final server in stale) {
      try {
        await server.close();
      } on Object {
        // A reclaimed socket may fail to close; the port is free either way.
      }
    }
  }

  /// Stands in for the OS reclaiming the listeners: they stop accepting while
  /// this forwarder still believes it is bound.
  @visibleForTesting
  Future<void> debugDropListeners() async {
    for (final server in _servers) {
      await server.close();
    }
  }

  /// Stops listening and aborts every live connection.
  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    await _closeListeners();
    for (final connection in _live.toList()) {
      connection.end(abort: true);
    }
    _live.clear();
  }
}

/// The forwarder's own connection to one of its listeners, in flight.
class _SelfProbe {
  _SelfProbe(this.family);

  final InternetAddressType family;

  /// The probe's local port, which the listener sees as the remote port.
  int? sourcePort;

  /// Connections accepted before [sourcePort] was known.
  final List<Socket> held = [];
  final Completer<bool> accepted = Completer<bool>();
}

/// One accepted socket paired with its tunnel channel. An end in either
/// direction winds down the whole connection because the bridge cannot model a
/// half-close.
class _Connection {
  _Connection(
    this._socket,
    this._channel,
    this._onGone, {
    required this.connId,
    required this.port,
  });

  final Socket _socket;
  final TunnelTcpChannel _channel;
  final void Function(_Connection) _onGone;

  /// The bridge logs the same id, so the two ends of one connection can be
  /// lined up across the phone's and the host's logs.
  final String connId;
  final int port;

  final Stopwatch _age = Stopwatch()..start();
  int? _readyMs;
  int _toBridge = 0;
  int _toLocal = 0;

  StreamSubscription<Uint8List>? _localSub;
  StreamSubscription<Uint8List>? _remoteSub;
  bool _localEnded = false;
  bool _ended = false;

  void start() {
    // Held paused until the bridge has replied: raw bytes sent before the ready
    // record would be read by the bridge as part of the control record.
    _localSub = _socket.listen(
      _onLocalData,
      onDone: _onLocalDone,
      onError: (Object _) => _end(abort: true, cause: 'local socket error'),
      cancelOnError: true,
    )..pause();
    _channel.ready.then(
      (_) {
        if (_ended) return;
        _readyMs = _age.elapsedMilliseconds;
        _remoteSub = _channel.incoming.listen(
          _onRemoteData,
          onDone: _onRemoteDone,
          onError: (Object _) => _end(abort: true, cause: 'tunnel error'),
          cancelOnError: true,
        );
        _localSub?.resume();
      },
      onError: (Object error) {
        AbLog.warn(
          'preview',
          'tunnel connection failed to open',
          fields: {
            'connId': connId,
            'port': port,
            'ms': _age.elapsedMilliseconds,
            'error': '$error',
          },
        );
        _end(abort: true, cause: 'open failed');
      },
    );
  }

  void _onLocalData(Uint8List data) {
    final sub = _localSub;
    if (sub == null) return;
    // The channel's queue resets the stream past its cap, so the socket stays
    // paused until each chunk has been handed over.
    sub.pause();
    _toBridge += data.length;
    _channel
        .send(data)
        .then((accepted) {
          if (_ended) return;
          if (!accepted) {
            _end(abort: true, cause: 'send refused');
            return;
          }
          sub.resume();
        })
        .catchError((Object _) {
          _end(abort: true, cause: 'send failed');
        });
  }

  void _onLocalDone() {
    if (_ended) return;
    _localEnded = true;
    // Our send half is over; the bridge answers with its own FIN once the
    // upstream has ended, which is what closes the local socket.
    unawaited(_channel.finish());
    // A bridge that never answers must not keep the connection alive.
    if (_remoteSub == null) {
      _end(abort: true, cause: 'local closed before ready');
    }
  }

  void _onRemoteData(Uint8List data) {
    final sub = _remoteSub;
    if (sub == null) return;
    sub.pause();
    _toLocal += data.length;
    _socket.add(data);
    _socket.flush().then((_) {
      if (!_ended) sub.resume();
    }, onError: (Object _) => _end(abort: true, cause: 'local write failed'));
  }

  Future<void> _onRemoteDone() async {
    if (_ended) return;
    try {
      await _socket.flush();
    } on Object {
      // The peer is already gone; closing below is all that is left.
    }
    _end(
      abort: false,
      cause: _localEnded ? 'closed by local' : 'closed by bridge',
    );
  }

  /// Idempotent. [abort] resets the tunnel stream; otherwise the bridge already
  /// ended its half and ours only needs a graceful finish.
  void end({required bool abort}) =>
      _end(abort: abort, cause: abort ? 'aborted' : 'closed');

  void _end({required bool abort, required String cause}) {
    if (_ended) return;
    _ended = true;
    final fields = {
      'connId': connId,
      'port': port,
      'readyMs': _readyMs,
      'toBridge': _toBridge,
      'toLocal': _toLocal,
      'ms': _age.elapsedMilliseconds,
      'cause': cause,
    };
    if (abort) {
      AbLog.warn('preview', 'tunnel connection aborted', fields: fields);
    } else {
      AbLog.info('preview', 'tunnel connection closed', fields: fields);
    }
    unawaited(_localSub?.cancel());
    unawaited(_remoteSub?.cancel());
    if (abort) {
      _channel.abort();
      _socket.destroy();
    } else {
      unawaited(_channel.finish());
      unawaited(
        _socket.close().then<void>((_) {}, onError: (Object _) {}).whenComplete(
          _socket.destroy,
        ),
      );
    }
    _onGone(this);
  }
}
