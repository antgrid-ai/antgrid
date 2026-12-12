// `establishedChanges` / `whenEstablished` follow `isEstablished` across every
// flip of a control or project transport, so a caller can wait for a
// connection instead of polling it.
import 'dart:async';
import 'dart:convert';

import 'package:antgrid_relay_client/antgrid_relay_client.dart';
import 'package:test/test.dart';

import 'support/fake_live_relay.dart';

const _pause = Duration(milliseconds: 30);

Future<void> readyNotice(FakeLiveRelay relay, String pid) async {
  relay.injectRecord(
    encodeFromAgent(jsonEncode({'type': 'stream-ready', 'projectId': pid})),
  );
  await Future<void>.delayed(const Duration(milliseconds: 10));
}

void main() {
  late FakeLiveRelay relay;
  late MachineSession session;

  setUp(() {
    relay = FakeLiveRelay();
    session = MachineSession(
      relay: relay,
      machineDeviceId: 'm1',
      handshaker: FakeHandshaker(),
      projectStartMessageBuilder: (pid) => {
        'type': 'project:start',
        'projectId': pid,
      },
    )..start();
  });

  tearDown(() async {
    await session.dispose();
    await relay.closeStreams();
  });

  Future<StreamTransport> bind(String pid) async {
    await session.ensureEstablished();
    await readyNotice(relay, pid);
    final opening = session.openProject(pid, {
      'type': 'project:start',
      'projectId': pid,
    });
    await Future<void>.delayed(const Duration(milliseconds: 10));
    relay.openedStreams
        .lastWhere((s) => s.open == ProjectStreamOpen(pid))
        .injectStreamReady(pid);
    return opening;
  }

  test('control: establish, teardown and dispose', () async {
    final control = session.control;
    expect(control.isEstablished, isFalse);
    final edges = <bool>[];
    final done = Completer<void>();
    control.establishedChanges.listen(edges.add, onDone: done.complete);
    var released = false;
    unawaited(control.whenEstablished().then((_) => released = true));
    await Future<void>.delayed(_pause);
    expect(released, isFalse);

    await session.ensureEstablished();
    await Future<void>.delayed(_pause);
    expect(edges, [true]);
    expect(released, isTrue);
    expect(control.isEstablished, isTrue);
    await control.whenEstablished();

    await relay.close();
    await Future<void>.delayed(_pause);
    expect(edges, [true, false]);
    expect(control.isEstablished, isFalse);

    final late = control.whenEstablished();
    final lateResult = expectLater(late, throwsA(isA<RpcException>().having((e) => e.code, 'code', 'E_DISPOSED')));
    await session.dispose();
    await lateResult;
    await done.future.timeout(const Duration(seconds: 2));
  });

  test('a control transport created after establishment starts established',
      () async {
    await session.ensureEstablished();
    final control = session.control;
    expect(control.isEstablished, isTrue);
    await control.whenEstablished();
    final edges = <bool>[];
    control.establishedChanges.listen(edges.add);
    await relay.close();
    await Future<void>.delayed(_pause);
    expect(edges, [false]);
  });

  test('project: bind, stream end, reopen and teardown', () async {
    final x = await bind('X');
    final edges = <bool>[];
    x.establishedChanges.listen(edges.add);
    expect(x.isEstablished, isTrue);

    final stream = relay.openedStreams.lastWhere(
      (s) => s.open == const ProjectStreamOpen('X'),
    );
    stream.end();
    await Future<void>.delayed(_pause);
    expect(edges, [false]);
    var released = false;
    unawaited(x.whenEstablished().then((_) => released = true));
    await Future<void>.delayed(_pause);
    expect(released, isFalse);

    // The stream reopens on its own once the agent advertises it again.
    await readyNotice(relay, 'X');
    await Future<void>.delayed(_pause);
    relay.openedStreams
        .lastWhere((s) => s.open == const ProjectStreamOpen('X'))
        .injectStreamReady('X');
    await Future<void>.delayed(_pause);
    expect(edges, [false, true]);
    expect(released, isTrue);

    await relay.close();
    await Future<void>.delayed(_pause);
    expect(edges, [false, true, false]);
  });

  test('project: a health reset reports not established', () async {
    final x = await bind('X');
    final edges = <bool>[];
    x.establishedChanges.listen(edges.add);
    x.noteNoAnswer();
    await Future<void>.delayed(const Duration(seconds: 6));
    expect(edges, [false]);
    expect(x.isEstablished, isFalse);
  }, timeout: const Timeout(Duration(seconds: 30)));

  test('project: disposing the session fails a waiting whenEstablished',
      () async {
    await session.ensureEstablished();
    final opening = session.openProject('X', {
      'type': 'project:start',
      'projectId': 'X',
    });
    unawaited(opening.then((_) {}, onError: (Object _) {}));
    await Future<void>.delayed(const Duration(milliseconds: 20));
    final x = session.projectTransport('X')!;
    final waiting = expectLater(
      x.whenEstablished(),
      throwsA(isA<RpcException>().having((e) => e.code, 'code', 'E_DISPOSED')),
    );
    await session.dispose();
    await waiting;
  });
}
