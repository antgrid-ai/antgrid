import 'dart:async';
import 'dart:convert';
import 'dart:io' show File, Platform;
import 'dart:typed_data';

import 'package:antgrid_peer_transport/antgrid_peer_transport.dart';
import 'package:antgrid_relay_client/antgrid_relay_client.dart';
import 'package:cryptography/cryptography.dart';
import 'package:http/http.dart' as http;
import 'package:iroh_flutter/iroh_flutter.dart' as iroh;
import 'package:path/path.dart' as path;

import '../services/bounded_http_request.dart';
import '../services/keychain_device_store.dart';
import '../services/license_token_minter.dart';
import '../util/ab_log.dart';

Future<void>? _bundledIrohInitialization;

Future<void> _initializeBundledIroh() {
  // A replacement account runtime can start while the prior endpoint is still
  // initializing. Upstream's idempotence flag does not serialize that window.
  return _bundledIrohInitialization ??= _loadBundledIroh().onError((
    Object error,
    StackTrace stack,
  ) {
    _bundledIrohInitialization = null;
    Error.throwWithStackTrace(error, stack);
  });
}

Future<void> _loadBundledIroh() {
  final executableDirectory = File(Platform.resolvedExecutable).parent.path;
  if (Platform.isWindows) {
    return iroh.Iroh.init(
      libraryPath: path.join(executableDirectory, 'irohdart_ffi.dll'),
    );
  }
  if (Platform.isLinux) {
    return iroh.Iroh.init(
      libraryPath: path.join(executableDirectory, 'lib', 'libirohdart_ffi.so'),
    );
  }
  if (Platform.isAndroid) {
    return iroh.Iroh.init(libraryPath: 'libirohdart_ffi.so');
  }
  // Upstream has no public process-symbol-only initializer for Apple targets.
  // Its default searches disk first; Apple native rollout remains unqualified.
  return iroh.Iroh.init();
}

/// Dials one authorized endpoint: [NativeEndpointOwner.dial] in production.
typedef PeerDial =
    Future<PeerLink> Function({
      required String endpointId,
      required bool Function() authorized,
      PeerLinkDiagnostic? diagnostic,
    });

abstract interface class PeerConnector {
  void retain();
  void release();
  Future<bool> resume();
  void invalidate();
  void notePolicyGeneration(BigInt generation);
  Future<PeerLink> connect({
    required PeerConnectionAttempt attempt,
    PeerLinkDiagnostic? diagnostic,
    required String machineDeviceId,
    required String machinePublicKey,
  });
}

class PeerRuntime implements PeerConnector {
  PeerRuntime({
    required this.record,
    required String licenseApiUrl,
    required Future<String> Function() mintToken,
    required bool Function(String token) rejectToken,
    this.fenceOnResume = true,
    http.Client? httpClient,
    /// A test seam: production passes nothing and dials through the
    /// enrollment's native endpoint, which needs the bundled Iroh library.
    Future<PeerDial> Function(List<String> relayUrls)? dialerFor,
  }) : _http = httpClient ?? http.Client(),
       _dialerFor = dialerFor,
       _endpointSecret = base64Decode(record.endpointSecret!),
       _deviceSecret = base64Decode(record.ed25519Priv) {
    enrollment = EndpointEnrollmentClient(
      accountId: record.userId,
      deviceId: record.deviceUuid,
      enrollmentId: record.clientId,
      request: (method, path, body) {
        var expired = false;
        void checkCurrent() {
          if (expired || _disposed) {
            throw TimeoutException('Authorization request retired');
          }
        }

        Future<http.Response> send({bool mayRetry = true}) async {
          checkCurrent();
          final String token;
          try {
            token = await mintToken();
          } on DeviceRevokedException {
            throw const PeerAuthorizationDenied();
          }
          checkCurrent();
          final response = await boundedHttpRequest(
            _http,
            method,
            Uri.parse('${licenseApiUrl.replaceAll(RegExp(r'/+$'), '')}$path'),
            headers: {
              'authorization': 'Bearer $token',
              'content-type': 'application/json',
            },
            body: method == 'GET' ? null : jsonEncode(body),
          );
          // Only a 401 is about the token; a 403 judges the request. A reused
          // token can stop verifying while the device is still good (a
          // rotated signing key, a clock step), so its refusal earns one
          // retry with a fresh token.
          if (response.statusCode == 401 && rejectToken(token) && mayRetry) {
            return send(mayRetry: false);
          }
          return response;
        }

        return (() async {
          final response = await send();
          if (response.statusCode == 401 || response.statusCode == 403) {
            throw const PeerAuthorizationDenied();
          }
          if (response.statusCode == 409) {
            throw const PeerConnectionFailure(
              'STALE_ENROLLMENT',
              terminal: true,
            );
          }
          if (response.statusCode < 200 || response.statusCode >= 300) {
            throw StateError('Peer authorization HTTP ${response.statusCode}');
          }
          try {
            return jsonDecode(response.body) as Map<String, dynamic>;
          } catch (_) {
            throw const FormatException('Invalid peer authorization response');
          }
        })().timeout(
          const Duration(seconds: 15),
          onTimeout: () {
            expired = true;
            throw const PeerConnectionFailure(
              'AUTHORIZATION_TIMEOUT',
              terminal: false,
              stage: PeerConnectionStage.authorization,
            );
          },
        );
      },
    );
    lease = AuthorizationLease(
      accountId: record.userId,
      deviceId: record.deviceUuid,
      enrollmentId: record.clientId,
      fetchSnapshot: enrollment.fetchSnapshot,
    );
  }
  final DeviceRecord record;

  /// Whether a resume discards the current lease before asking again. A phone
  /// resumes from real backgrounding, where policy pushes may have been
  /// missed; a desktop "resumes" on every window focus, and fencing there
  /// closed every machine link on each alt-tab.
  final bool fenceOnResume;
  final http.Client _http;
  final Future<PeerDial> Function(List<String> relayUrls)? _dialerFor;
  final Uint8List _endpointSecret, _deviceSecret;
  late final EndpointEnrollmentClient enrollment;
  late final AuthorizationLease lease;
  Future<void>? _preparing;
  Future<NativeEndpointOwner>? _native;
  NativeEndpointOwner? _nativeOwner;
  final Set<Future<void>> _unsettledCloses = {};
  DateTime? _recycledAt;
  void Function()? _retireInitialization;
  String? _nativeRelayPolicy;
  Future<bool>? _resuming;
  int _users = 0;
  bool _disposed = false;
  Future<void>? _leaseDisposal;
  Future<bool>? _disposeAttempt;

  @override
  void retain() {
    _users++;
    lease.startRefreshing();
  }

  @override
  void release() {
    if (_users > 0) _users--;
    if (_users == 0) lease.stopRefreshing();
  }

  @override
  void notePolicyGeneration(BigInt generation) =>
      lease.notePolicyGeneration(generation);
  @override
  void invalidate() => lease.invalidate();
  @override
  Future<bool> resume() =>
      _resuming ??= (fenceOnResume ? lease.refreshFresh() : lease.refresh())
          .whenComplete(() => _resuming = null);

  AuthorizationSnapshot _currentSnapshot() {
    final snapshot = lease.snapshot;
    if (_disposed || snapshot == null) {
      throw const PeerConnectionFailure('LEASE_EXPIRED', terminal: false);
    }
    return snapshot;
  }

  Future<void> prepare() =>
      _preparing ??= _prepare().whenComplete(() => _preparing = null);
  Future<void> _prepare() async {
    if (_disposed) {
      throw const PeerConnectionFailure('DISPOSED', terminal: true);
    }
    if (!await lease.refresh()) {
      final error = lease.lastRefreshFailure;
      throw PeerConnectionFailure(
        'AUTHORIZATION_UNAVAILABLE',
        terminal: error is PeerAuthorizationDenied || error is FormatException,
      );
    }
    final key = await Ed25519().newKeyPairFromSeed(_endpointSecret);
    final pub = await key.extractPublicKey();
    final id = pub.bytes
        .map((byte) => byte.toRadixString(16).padLeft(2, '0'))
        .join();
    final snapshot = _currentSnapshot();
    if (snapshot.endpoint != null && snapshot.endpoint?.endpointId != id) {
      throw const PeerConnectionFailure(
        'LOCAL_ENDPOINT_ROTATED',
        terminal: true,
      );
    }
    if (snapshot.endpoint?.endpointId != id) {
      await enrollment.register(
        deviceSecret: _deviceSecret,
        endpointSecret: _endpointSecret,
        expectedGeneration: snapshot.registrationGeneration,
      );
      if (!await lease.refresh()) {
        final error = lease.lastRefreshFailure;
        throw PeerConnectionFailure(
          'AUTHORIZATION_UNAVAILABLE',
          terminal:
              error is PeerAuthorizationDenied || error is FormatException,
        );
      }
    }
    final registered = _currentSnapshot().endpoint;
    if (registered == null) {
      // A refetch already in flight (a resume's) can be answered from before
      // the registration committed. The next attempt reads it again, so this
      // must not become a sticky peerRejected.
      throw authorizationChangedDuringConnect;
    }
    if (registered.endpointId != id) {
      throw const PeerConnectionFailure(
        'LOCAL_ENDPOINT_ROTATED',
        terminal: true,
      );
    }
  }

  @override
  Future<PeerLink> connect({
    required PeerConnectionAttempt attempt,
    PeerLinkDiagnostic? diagnostic,
    required String machineDeviceId,
    required String machinePublicKey,
  }) async {
    final generation = attempt.generation;
    final requestTimer = Stopwatch()..start();
    const requestedTransport = 'iroh';
    emitPeerLifecycle(
      diagnostic,
      'peer:connection-request',
      transport: requestedTransport,
      elapsedMs: 0,
    );
    await prepare();
    attempt.checkCurrent(generation);
    emitPeerLifecycle(
      diagnostic,
      'peer:authorization-ready',
      transport: requestedTransport,
      elapsedMs: requestTimer.elapsedMilliseconds,
    );
    AuthorizedPeer? peer;
    for (final value in _currentSnapshot().peers) {
      if (value.deviceId == machineDeviceId) peer = value;
    }
    if (peer == null) {
      throw const PeerConnectionFailure('PEER_IDENTITY_DENIED', terminal: true);
    }
    if (peer.ed25519Pub != machinePublicKey) {
      throw const PeerConnectionFailure('PEER_KEY_MISMATCH', terminal: true);
    }
    final registration = peer.endpoint;
    if (registration == null) {
      throw const PeerConnectionFailure(
        'PEER_ENDPOINT_REQUIRED',
        terminal: true,
      );
    }
    final local = _currentSnapshot().endpoint;
    final relayPolicy = _relayPolicy(_currentSnapshot().relayUrls);
    bool authorized() {
      final snapshot = lease.snapshot;
      return !_disposed &&
          snapshot != null &&
          snapshot.endpoint?.endpointId == local?.endpointId &&
          snapshot.endpoint?.generation == local?.generation &&
          _relayPolicy(snapshot.relayUrls) == relayPolicy &&
          snapshot.peers.any(
            (value) =>
                value.deviceId == machineDeviceId &&
                value.ed25519Pub == machinePublicKey,
          ) &&
          lease.permits(
            machineDeviceId,
            endpointId: registration.endpointId,
            generation: registration.generation,
          );
    }

    final relayUrls = _currentSnapshot().relayUrls;
    final dial = await (_dialerFor?.call(relayUrls) ?? _nativeDial(relayUrls));
    attempt.checkCurrent(generation);
    // Disposal is a one-way latch: no later attempt on this runtime can
    // succeed, and prepare() refuses the next one as DISPOSED regardless. The
    // dial reports a lapsed lease as retryable wherever disposal lands in it,
    // so the classification is made here, once, for every path.
    const disposedAfterConnect = PeerConnectionFailure(
      'DISPOSED_AFTER_CONNECT',
      terminal: true,
    );
    final PeerLink selected;
    try {
      selected = await attempt.connect(
        diagnostic: diagnostic,
        iroh: () => dial(
          endpointId: registration.endpointId,
          authorized: authorized,
          diagnostic: diagnostic,
        ),
      );
    } on PeerConnectionFailure catch (error) {
      if (_disposed && error.retryable) throw disposedAfterConnect;
      rethrow;
    }
    if (!authorized()) {
      await selected.close();
      if (_disposed) throw disposedAfterConnect;
      throw authorizationChangedDuringConnect;
    }
    return LeasedPeerLink(
      selected,
      lease,
      peerId: machineDeviceId,
      endpointId: registration.endpointId,
      registrationGeneration: registration.generation,
    );
  }

  /// Makes the next dial bind a fresh native endpoint in place of this one.
  ///
  /// The endpoint is the only dial state an app restart replaces that a ladder
  /// restart keeps, and nothing tells it the network changed (the binding has
  /// no network-change hook), so a manual retry offers the same reset. It
  /// serves every machine on the account: the caller recycles only when none
  /// of them is connected.
  void recycleEndpoint() {
    if (_disposed || _native == null) return;
    // One refresh gesture retries every machine concurrently; a second recycle
    // inside the init window would close the endpoint the first one's dial is
    // still climbing on.
    final now = DateTime.now();
    final last = _recycledAt;
    if (last != null && now.difference(last) < const Duration(seconds: 30)) {
      return;
    }
    _recycledAt = now;
    AbLog.info('PeerRuntime', 'recycling the native endpoint');
    _nativeRelayPolicy = null;
  }

  Future<PeerDial> _nativeDial(List<String> relayUrls) async =>
      (await _nativeFor(relayUrls)).dial;

  static String _relayPolicy(List<String> urls) =>
      (urls.toList()..sort()).join('\n');

  Future<NativeEndpointOwner> _nativeFor(List<String> urls) async {
    final policy = _relayPolicy(urls);
    if (_native != null && _nativeRelayPolicy == policy) {
      return _awaitNative(_native!, _retireInitialization!);
    }
    final previous = _native;
    _retireInitialization?.call();
    var retired = false;
    void retire() => retired = true;
    _retireInitialization = retire;
    _nativeRelayPolicy = policy;
    late final Future<NativeEndpointOwner> pending;
    pending =
        (() async {
          if (previous != null) {
            NativeEndpointOwner? previousOwner;
            try {
              previousOwner = await previous;
            } catch (_) {}
            if (previousOwner != null) {
              // The endpoint being replaced may be the wedged one, whose close
              // never settles; the fresh endpoint must not wait on it, or
              // every later dial joins this initialization until it times out.
              // Still tracked after the wait gives up, so dispose() cannot
              // report the endpoint destroyed while this close is unsettled.
              final closing = _closeOwner(
                previousOwner,
              ).catchError((Object _) {});
              _unsettledCloses.add(closing);
              unawaited(
                closing.whenComplete(() => _unsettledCloses.remove(closing)),
              );
              try {
                await closing.timeout(const Duration(seconds: 5));
              } on TimeoutException catch (_) {}
            }
          }
          if (_disposed) {
            throw const PeerConnectionFailure('DISPOSED', terminal: true);
          }
          final native = await NativeEndpointOwner.create(
            enrollmentId: record.clientId,
            keyStore: _RecordEndpointKeyStore(record),
            approvedRelays: urls,
            initializeNative: _initializeBundledIroh,
          );
          _nativeOwner = native;
          if (_disposed || retired || _nativeRelayPolicy != policy) {
            await _closeOwner(native);
            throw const PeerConnectionFailure(
              'SUPERSEDED',
              terminal: false,
              stage: PeerConnectionStage.initialization,
            );
          }
          return native;
        })().onError((Object error, StackTrace stack) {
          if (identical(_native, pending)) _native = null;
          Error.throwWithStackTrace(error, stack);
        });
    _native = pending;
    return _awaitNative(pending, retire);
  }

  Future<NativeEndpointOwner> _awaitNative(
    Future<NativeEndpointOwner> pending,
    void Function() retire,
  ) {
    return pending.timeout(
      const Duration(seconds: 30),
      onTimeout: () {
        retire();
        throw const PeerConnectionFailure(
          'ENDPOINT_INIT_TIMEOUT',
          terminal: false,
          stage: PeerConnectionStage.initialization,
        );
      },
    );
  }

  Future<void> _closeOwner(NativeEndpointOwner owner) async {
    await owner.close();
    if (identical(_nativeOwner, owner)) _nativeOwner = null;
  }

  /// Fences the runtime immediately and confirms endpoint destruction within
  /// two bounded close windows. A false result keeps ownership locked so a
  /// later cleanup attempt can observe a late initializer and close it.
  Future<bool> dispose() => _disposeAttempt ??= _disposeOnce().whenComplete(() {
    _disposeAttempt = null;
  });

  Future<bool> _disposeOnce() async {
    if (!_disposed) {
      _disposed = true;
      _retireInitialization?.call();
      lease.invalidate();
      _endpointSecret.fillRange(0, _endpointSecret.length, 0);
      _deviceSecret.fillRange(0, _deviceSecret.length, 0);
      _http.close();
      _leaseDisposal = lease.dispose();
    }
    await _leaseDisposal;

    final pending = _native;
    var owner = _nativeOwner;
    if (owner == null && pending != null) {
      try {
        owner = await pending.timeout(const Duration(seconds: 5));
      } on TimeoutException {
        _retireInitialization?.call();
        try {
          owner = await pending.timeout(const Duration(seconds: 5));
        } on TimeoutException {
          return false;
        } catch (_) {
          owner = _nativeOwner;
        }
      } catch (_) {
        owner = _nativeOwner;
      }
    }
    if (owner == null) return _replacedEndpointsClosed();

    final graceful = _closeOwner(owner);
    try {
      await graceful.timeout(const Duration(seconds: 5));
      return await _replacedEndpointsClosed();
    } on TimeoutException {
      try {
        await Future.wait<void>([
          graceful,
          _closeOwner(owner),
        ]).timeout(const Duration(seconds: 5));
        return await _replacedEndpointsClosed();
      } catch (_) {
        return false;
      }
    } catch (_) {
      return false;
    }
  }

  Future<bool> _replacedEndpointsClosed() async {
    if (_unsettledCloses.isEmpty) return true;
    try {
      await Future.wait<void>(
        _unsettledCloses.toList(),
      ).timeout(const Duration(seconds: 5));
      return true;
    } on TimeoutException {
      return false;
    }
  }
}

class _RecordEndpointKeyStore implements EndpointKeyStore {
  _RecordEndpointKeyStore(this.record);
  final DeviceRecord record;
  @override
  Future<Uint8List?> read(String enrollmentId) async {
    if (enrollmentId != record.clientId) {
      throw StateError('Enrollment mismatch');
    }
    return base64Decode(record.endpointSecret!);
  }

  @override
  Future<void> write(String enrollmentId, Uint8List secret) async =>
      throw StateError('Endpoint keys are provisioned in the account keychain');
  @override
  Future<void> delete(String enrollmentId) async =>
      throw StateError('Device revocation owns account keychain deletion');
}
