// Not a `_test.dart` file - shared PeerLink and handshaker fakes for
// MachineSession protocol tests.
import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:antgrid_relay_client/antgrid_relay_client.dart';

class SentRecord {
  final Uint8List payload;
  SentRecord(this.payload);
  Map<String, dynamic> get json =>
      jsonDecode(utf8.decode(payload)) as Map<String, dynamic>;
}

class FakeLiveRelay implements PeerLink {
  FakeLiveRelay({
    RelayConnectionState initial = RelayConnectionState.authenticated,
    this.netTap,
  }) : _state = initial == RelayConnectionState.authenticated
           ? PeerLinkState.ready
           : PeerLinkState.connecting;

  final _messages = StreamController<IncomingSessionRecord>.broadcast();
  final _states = StreamController<PeerLinkState>.broadcast();
  final _errors = StreamController<PeerLinkFailure>.broadcast();
  final sent = <SentRecord>[];
  PeerLinkState _state;

  /// When set, the NEXT [sendRecord] call awaits this before completing (and
  /// clears itself) — lets a test hold one write in flight to observe what
  /// lands behind it on [MachineSession]'s send chain (e.g. a generation
  /// change reaching a queued write before its turn comes).
  Completer<void>? sendGate;

  /// Every stream a test's [MachineSession] has opened, in call order — a
  /// project that reopens (a stream end + backoff, or a fresh establishment)
  /// appends a SECOND [FakePeerStream] rather than replacing the first, so a
  /// test can tell a reopen happened from a bind that just took a while.
  final openedStreams = <FakePeerStream>[];

  /// Set to make the NEXT [openStream] call throw this instead of returning a
  /// stream — for a `STREAM_OPEN_FAILED`-shaped test. Consumed on use.
  Object? openStreamError;

  Completer<void>? _openGate;

  /// Holds the NEXT [openStream] call in flight until the returned completer
  /// resolves — for a test that cancels while the open is still pending.
  /// One-shot.
  Completer<void> gateOpen() {
    final gate = Completer<void>();
    _openGate = gate;
    return gate;
  }

  @override
  Future<PeerStream> openStream(
    StreamOpen open, {
    required int maxRecordBytes,
    required int maxQueuedBytes,
    int? rawAfterRecords,
  }) async {
    final gate = _openGate;
    if (gate != null) {
      _openGate = null;
      await gate.future;
    }
    final err = openStreamError;
    if (err != null) {
      openStreamError = null;
      throw err;
    }
    final stream = FakePeerStream(
      open,
      maxRecordBytes: maxRecordBytes,
      maxQueuedBytes: maxQueuedBytes,
      rawAfterRecords: rawAfterRecords,
    );
    openedStreams.add(stream);
    return stream;
  }

  /// True once [close] has been called. There is no application-layer key to
  /// rotate any more, so a session that decides it is dead closes the whole
  /// link — this is how a test observes that decision without a real socket.
  bool closeCalled = false;

  @override
  Stream<IncomingSessionRecord> get messageStream => _messages.stream;
  @override
  Stream<PeerLinkState> get payloadStateStream => _states.stream;
  @override
  Stream<PeerPath> get pathStream => const Stream.empty();
  @override
  Stream<PeerLinkFailure> get failureStream => _errors.stream;
  @override
  bool get isDispatchAllowed => _state == PeerLinkState.ready;
  @override
  final RelayNetTap? netTap;

  @override
  Future<PeerSendOutcome> sendRecord(Uint8List payload) async {
    final gate = sendGate;
    if (gate != null) {
      sendGate = null;
      await gate.future;
    }
    sent.add(SentRecord(payload));
    return PeerSendOutcome.accepted;
  }

  void inject(IncomingSessionRecord msg) => _messages.add(msg);

  /// Injects one agent → app record straight from a payload, skipping the
  /// [IncomingSessionRecord] boilerplate for the common case.
  void injectRecord(Uint8List payload) =>
      inject(IncomingSessionRecord(payload: payload));

  void setState(AppState state) {
    _state = switch (state.connectionState) {
      RelayConnectionState.authenticated => PeerLinkState.ready,
      RelayConnectionState.disconnected => PeerLinkState.closed,
      _ => PeerLinkState.connecting,
    };
    if (!_states.isClosed) _states.add(_state);
  }

  void injectError(PeerLinkFailure error) => _errors.add(error);

  Future<void> closeStreams() async {
    await _messages.close();
    await _states.close();
    await _errors.close();
  }

  @override
  Future<void> close() async {
    closeCalled = true;
    // Idempotent: a session with no application-layer key to rotate closes
    // the link from more than one trigger (RPC timeouts, missed liveness),
    // and only the first must actually transition the state.
    if (_state != PeerLinkState.closed) {
      _state = PeerLinkState.closed;
      if (!_states.isClosed) _states.add(PeerLinkState.closed);
    }
    await closeStreams();
  }
}

/// Resolves to [established] (or each of [sequence] in turn, one per call).
/// There is no key to fabricate any more — MachineSession only cares that
/// `perform()` eventually resolves true or false.
class FakeHandshaker implements SessionHandshaker {
  FakeHandshaker({bool established = true}) : _sequence = [established];
  FakeHandshaker.sequence(this._sequence);

  final List<bool> _sequence;
  int performCalls = 0;
  bool aborted = false;

  /// Optional per-call delay, keyed by call index (0-based) — lets a test hold
  /// an attempt "in flight" to observe ordering around it.
  Duration Function(int callIndex)? delayFor;

  @override
  Future<bool> perform() async {
    final idx = performCalls;
    performCalls++;
    final delay = delayFor?.call(idx);
    if (delay != null) await Future<void>.delayed(delay);
    if (idx < _sequence.length) return _sequence[idx];
    return _sequence.isEmpty ? false : _sequence.last;
  }

  @override
  void abort() => aborted = true;
}

/// One project's (or other purpose-specific) native stream a test drives
/// directly: the bridge side of [PeerStream]. A test injects the bridge's
/// first record ([injectStreamReady]/[injectRefusal]) and any record after
/// it ([injectJson]/[injectRecord]), and reads back what the app wrote in
/// [sent].
class FakePeerStream implements PeerStream {
  FakePeerStream(
    this.open, {
    required this.maxRecordBytes,
    required this.maxQueuedBytes,
    this.rawAfterRecords,
  });

  /// The open frame [MachineSession] sent to create this stream.
  final StreamOpen open;

  /// The caps [MachineSession] passed to `openStream` for this stream.
  final int maxRecordBytes;
  final int maxQueuedBytes;

  /// The raw-phase threshold this stream was opened with, if any — a test
  /// asserts against this rather than re-deriving it, since [PeerStream]
  /// itself has no getter for it.
  final int? rawAfterRecords;

  final _records = StreamController<Uint8List>.broadcast();
  final sent = <Uint8List>[];
  final sentRaw = <Uint8List>[];
  bool resetCalled = false;
  bool finishCalled = false;
  bool _ended = false;

  /// When set, the NEXT [sendRaw] call awaits this before completing (and
  /// clears itself) — holds one raw write in flight, mirroring [FakeLiveRelay
  /// .sendGate] for the session stream.
  Completer<void>? sendRawGate;

  /// Outcome the NEXT [sendRaw] call settles with once its gate (if any)
  /// releases. Defaults to `accepted`; a test sets it to model backpressure
  /// or a closed stream without needing a real queue-overflow condition.
  PeerSendOutcome sendRawOutcome = PeerSendOutcome.accepted;

  PeerSendOutcome? _failNextSendOutcome;

  /// Makes the NEXT [send] call resolve with [outcome] instead of `accepted`
  /// — for a `SEND_FAILED`-shaped test. One-shot.
  void failNextSend(PeerSendOutcome outcome) => _failNextSendOutcome = outcome;

  /// When set, every [send] awaits this before its record counts as written
  /// — a peer that stopped reading, so flow control holds each write open.
  /// Stays set until the test clears it; a [reset] settles the held writes
  /// `closed`, as the native stream does.
  Completer<void>? sendStall;

  @override
  Stream<Uint8List> get records => _records.stream;

  @override
  Future<PeerSendOutcome> send(Uint8List record) async {
    if (_ended) return PeerSendOutcome.closed;
    final stall = sendStall;
    if (stall != null) {
      await stall.future;
      if (resetCalled) return PeerSendOutcome.closed;
    }
    sent.add(record);
    final failed = _failNextSendOutcome;
    if (failed != null) {
      _failNextSendOutcome = null;
      return failed;
    }
    return PeerSendOutcome.accepted;
  }

  @override
  Future<PeerSendOutcome> sendRaw(Uint8List bytes) async {
    if (_ended) return PeerSendOutcome.closed;
    final gate = sendRawGate;
    if (gate != null) {
      sendRawGate = null;
      await gate.future;
    }
    sentRaw.add(bytes);
    return sendRawOutcome;
  }

  // Real semantics: our own reset()/finish() ends only OUR send half. The
  // bridge counts the stream until it ALSO sees its own half end, so
  // records must keep flowing (or a test must explicitly call [end]) until
  // that happens — matching [end]'s own doc comment below.
  @override
  Future<void> reset() async {
    resetCalled = true;
    final stall = sendStall;
    if (stall != null && !stall.isCompleted) stall.complete();
  }

  @override
  Future<void> finish() async {
    finishCalled = true;
  }

  /// Injects the bridge's `stream-ready {projectId}` first record.
  void injectStreamReady(String projectId) =>
      injectJson({'type': 'stream-ready', 'projectId': projectId});

  /// Injects a `stream:refused` record, then ends the stream — a real bridge
  /// FINs right after refusing, since Dart cannot read a QUIC reset code.
  void injectRefusal(StreamRefusedCode code, [String message = 'refused']) {
    injectJson(StreamRefused(code: code, message: message).toJson());
    end();
  }

  void injectJson(Map<String, dynamic> json) =>
      injectRecord(Uint8List.fromList(utf8.encode(jsonEncode(json))));

  void injectRecord(Uint8List record) {
    if (!_ended && !_records.isClosed) _records.add(record);
  }

  /// Injects one raw-phase chunk — only meaningful once the stream has
  /// passed [rawAfterRecords] decoded records, same as the real
  /// [NativePeerStream].
  void injectRaw(Uint8List bytes) => injectRecord(bytes);

  /// Injects a raw-phase reset: the peer reset its send half before FIN, so
  /// this side sees one [PeerStreamReset] and then the stream ends —
  /// mirroring [NativePeerStream]'s raw read loop, never a plain [end].
  void injectReset() {
    if (_ended || _records.isClosed) return;
    _ended = true;
    _records.addError(const PeerStreamReset());
    unawaited(_records.close());
  }

  /// Ends the bridge's send half, as a clean close or right after a refusal.
  /// Idempotent, and distinct from [reset]/[finish] (the APP's send half) —
  /// a test can end the bridge side without ever driving the app to close.
  void end() {
    if (_ended) return;
    _ended = true;
    unawaited(_records.close());
  }
}

/// Opens a frame MachineSession sent, as the agent would. Suites decode
/// outbound frames only through this and [encodeFromAgent], so the payload
/// encoding is swapped in one place. Synchronous: QUIC/TLS is the
/// confidentiality layer now, so there is no per-frame crypto step left.
String decodeFromPhone(Uint8List payload) => utf8.decode(payload);

/// Encodes [plaintext] as an inbound agent frame.
Uint8List encodeFromAgent(String plaintext) =>
    Uint8List.fromList(utf8.encode(plaintext));

/// Constructs a [MachineSession] over [relay], starts it and drives it to
/// established.
Future<MachineSession> establishSession(
  FakeLiveRelay relay, {
  required SessionHandshaker handshaker,
  String machineDeviceId = 'machine-1',
  Map<String, dynamic> Function(String projectId)? projectStartMessageBuilder,
  Duration snapshotTimeout = const Duration(seconds: 5),
  Duration pingSilence = const Duration(seconds: kPingSilenceSeconds),
  Duration? snapshotDeadline,
  RelayLogger? logger,
}) async {
  final session = MachineSession(
    relay: relay,
    machineDeviceId: machineDeviceId,
    handshaker: handshaker,
    projectStartMessageBuilder: projectStartMessageBuilder,
    snapshotTimeout: snapshotTimeout,
    pingSilence: pingSilence,
    snapshotDeadline: snapshotDeadline ?? kSnapshotPullDeadline,
    logger: logger,
  );
  session.start();
  await session.ensureEstablished();
  return session;
}
