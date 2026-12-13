// Frame-capture coverage for central control frames and native PeerLink rows.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:antgrid_relay_client/antgrid_relay_client.dart';
import 'package:test/test.dart';

import 'support/fake_live_relay.dart';
import 'support/fake_relay_ws_server.dart';

/// A capture that just collects, standing in for `app/lib/util/netwatch.dart`.
class _Capture {
  final events = <Map<String, Object?>>[];
  RelayNetTap get tap => events.add;

  Iterable<Map<String, Object?>> get frames => events;
  Iterable<Map<String, Object?>> get sessionFrameRows =>
      frames.where((e) => e['op'] == 'frame' && e['streamKind'] == 'session');
  Iterable<Map<String, Object?>> get drops =>
      frames.where((e) => e['kind'] == 'drop');
}

void main() {
  group('frameIdOf', () {
    test('hashes the frame payload — pinned, not merely well-formed', () {
      // The SAME bytes are hashed by `frameIdFor` in bridge/src/netwatch.ts
      // and asserted against this exact string there — the pair is
      // hand-mirrored, so a silent divergence would otherwise surface only as
      // a `--join` that matches nothing.
      final id = frameIdOf(
        Uint8List.fromList(
          utf8.encode('{"type":"session:hello","attemptId":"a1"}'),
        ),
      );
      expect(id, '1e65322bad672889949c1355');
    });

    test('is stable for identical bytes and differs for different ones', () {
      final a = frameIdOf(Uint8List.fromList([1, 2, 3]));
      final b = frameIdOf(Uint8List.fromList([1, 2, 3]));
      final c = frameIdOf(Uint8List.fromList([1, 2, 4]));
      expect(a, b);
      expect(a, isNot(c));
      expect(a, hasLength(24));
    });
  });

  // RelayService opens its control socket itself — hence the loopback server rather than the debug
  // seams above.
  group('RelayService control capture over a live socket', () {
    late FakeRelayWsServer server;
    late _Capture capture;
    late RelayService relay;
    late StreamIterator<FakeRelayConnection> connections;

    setUp(() async {
      server = await FakeRelayWsServer.start();
      capture = _Capture();
      relay = RelayService(crypto: CryptoService(), netTap: capture.tap);
      connections = StreamIterator(server.connections);
    });

    tearDown(() async {
      relay.dispose();
      await connections.cancel();
      await server.close();
    });

    test(
      'records the relay control json crossing in both directions',
      () async {
        final connect = relay.connect(
          server.wsUrl,
          DeviceIdentity(
            deviceId: 'phone-1#machine-1',
            name: 'Test Phone',
            ed25519PrivateKey: Uint8List(32),
            ed25519PublicKey: Uint8List(32),
            x25519PrivateKey: Uint8List(32),
            x25519PublicKey: Uint8List(32),
          ),
          licenseToken: 'tok',
          epoch: 1,
          machineDeviceId: 'machine-1',
        );
        expect(await connections.moveNext(), isTrue);
        connections.current.sendJson({
          'type': 'welcome',
          'deviceId': 'phone-1#machine-1',
          'epoch': 1,
          'serverTime': DateTime.now().toUtc().toIso8601String(),
        });
        await connect;

        final control = capture.frames.where((e) => e['kind'] == 'control');
        expect(
          control.where((e) => e['dir'] == 'tx').map((e) => e['msgType']),
          contains('hello'),
        );
        final welcome = control.singleWhere((e) => e['dir'] == 'rx');
        expect(welcome['msgType'], 'welcome');
        expect(welcome['bytes'], isPositive);
        expect((welcome['detail']! as Map)['epoch'], 1);
        expect(capture.drops, isEmpty);
      },
    );
  });

  group('MachineSession session-stream frame rows', () {
    late _Capture capture;
    late FakeLiveRelay relay;
    late MachineSession session;

    setUp(() async {
      capture = _Capture();
      relay = FakeLiveRelay(netTap: capture.tap);
      session = await establishSession(relay, handshaker: FakeHandshaker());
      capture.events.clear(); // establishment traffic is not what is under test
    });

    tearDown(() async {
      await session.dispose();
      await relay.closeStreams();
    });

    test(
      'one outbound record produces exactly one op:frame row naming the '
      'type the wire could not see',
      () async {
        await session.sendOnSession({
          'type': 'terminal:input',
          'data': 'x',
        }, 'control');

        final payload = relay.sent.single.payload;
        final row = capture.sessionFrameRows.singleWhere(
          (e) => e['dir'] == 'tx',
        );
        expect(row['kind'], 'frame');
        expect(row['transport'], 'iroh');
        expect(row['channel'], 'control');
        expect(row['msgType'], 'terminal:input');
        expect(row['streamId'], session.control.streamId);
        expect(row['streamKind'], 'session');
        expect(row['bytes'], payload.length);
        expect(row['frameId'], frameIdOf(payload));
      },
    );

    test('records the send dropped for want of an established session', () async {
      // A fresh session has not yet completed a hello, so this is the
      // pre-establishment window the app hits on every reconnect.
      final cold = MachineSession(
        relay: relay,
        machineDeviceId: 'machine-1',
        handshaker: FakeHandshaker(),
      );
      await cold.sendOnSession({'type': 'file:read'}, 'control');

      final drop = capture.drops.single;
      expect(drop['reason'], 'no-established-session');
      expect(drop['msgType'], 'file:read');
      expect(drop['streamId'], cold.control.streamId);
      expect(drop['streamKind'], 'session');
      await cold.dispose();
    });

    test(
      'one inbound record produces exactly one op:frame row naming the '
      'decoded type, joined by the frame id',
      () async {
        final payload = encodeFromAgent(
          jsonEncode({'type': 'terminal:output', 'data': 'hi'}),
        );
        relay.injectRecord(payload);
        await Future<void>.delayed(const Duration(milliseconds: 20));

        final row = capture.sessionFrameRows.singleWhere(
          (e) => e['dir'] == 'rx',
        );
        expect(row['msgType'], 'terminal:output');
        expect(row['streamId'], session.control.streamId);
        expect(row['streamKind'], 'session');
        expect(row['frameId'], frameIdOf(payload));
      },
    );

    test(
      'a session:ping produces one tx row and one rx row, and the ping row\'s '
      'frameId matches the shared fixture sample',
      () async {
        final fixture =
            jsonDecode(
                  File(
                    '../../evals/fixtures/peer-transport-vectors.json',
                  ).readAsStringSync(),
                )
                as Map<String, dynamic>;
        final samples =
            (fixture['sessionRecords'] as Map<String, dynamic>)['samples']
                as List;
        final pingSample =
            samples.cast<Map<String, dynamic>>().singleWhere(
                  (s) => s['name'] == 'ping',
                );
        final pingPayload = Uint8List.fromList(
          utf8.encode(pingSample['json'] as String),
        );

        relay.injectRecord(encodeFromAgent(utf8.decode(pingPayload)));
        await Future<void>.delayed(const Duration(milliseconds: 20));

        final rxPing = capture.sessionFrameRows.singleWhere(
          (e) => e['dir'] == 'rx' && e['msgType'] == kSessionPing,
        );
        expect(rxPing['frameId'], pingSample['frameId']);

        final txPong = capture.sessionFrameRows.singleWhere(
          (e) => e['dir'] == 'tx' && e['msgType'] == kSessionPong,
        );
        expect(txPong['streamKind'], 'session');
      },
    );

    test('records an inbound frame that is not valid UTF-8', () async {
      // Lone continuation bytes: never a valid UTF-8 sequence on their own.
      final payload = Uint8List.fromList([0x80, 0x80, 0x80]);
      relay.injectRecord(payload);
      await Future<void>.delayed(const Duration(milliseconds: 20));

      final drop = capture.drops.single;
      expect(drop['reason'], 'bad-utf8');
      expect(drop['channel'], 'control');
      expect(drop['frameId'], isNull); // named only once decoded far enough to know a type
    });

    test('a message-kind frame with no top-level `type` is a protocol drop — '
        'nothing legitimate wraps a message in an `{s, m}` envelope', () async {
      final payload = encodeFromAgent(
        jsonEncode({
          's': 'ghost-project',
          'm': {'type': 'terminal:output'},
        }),
      );
      relay.injectRecord(payload);
      await Future<void>.delayed(const Duration(milliseconds: 20));

      final drop = capture.drops.single;
      expect(drop['reason'], 'unrecognized-plaintext');
      expect(drop['channel'], 'control');
    });

    test('a request that got no answer leaves one request-failed row', () async {
      await expectLater(
        session.control.request('config:read', timeout: const Duration(milliseconds: 20)),
        throwsA(isA<RpcException>()),
      );

      final row = capture.drops.singleWhere(
        (e) => e['reason'] == 'request-failed',
      );
      expect(row['dir'], 'tx');
      expect(row['streamKind'], 'session');
      expect(row['streamId'], session.control.streamId);
      expect(row['msgType'], 'request');
      final detail = row['detail'] as Map<String, Object?>;
      expect(detail['method'], 'config:read');
      expect(detail['failure'], 'noAnswer');
      expect(detail['code'], 'E_TIMEOUT');
      expect(detail['sent'], isTrue);
      expect(detail['elapsedMs'], isA<int>());
    });
  });
}
