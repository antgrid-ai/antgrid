import 'dart:async';
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';

import 'package:antgrid/models/file_tree_models.dart';
import 'package:antgrid/models/preferences_models.dart';
import 'package:antgrid/project/project_session.dart';
import 'package:antgrid/services/pending_reply.dart';
import 'package:antgrid/services/file_service.dart';
import 'package:antgrid/services/operational_notice.dart';
import 'package:antgrid/storage/cached_sessions_store.dart';
import 'package:antgrid_relay_client/antgrid_relay_client.dart';
import '../helpers/counting_file_node.dart';
import '../helpers/fake_agent_transport.dart';
import '../helpers/prefs_test_mock.dart';

Map<String, dynamic> _rootNode({
  String name = 'proj',
  String path = '',
  List<Map<String, dynamic>> children = const [],
}) => {'name': name, 'path': path, 'type': 'directory', 'children': children};

Map<String, dynamic> _file(String name, String path) => {
  'name': name,
  'path': path,
  'type': 'file',
};

/// Seeds the tree the way production does: the root's own depth-1 listing,
/// carried on `file:tree:children`. Takes a whole-`tree` shape and flattens it
/// to depth 1, so a fixture can keep declaring the tree it means.
void _emitRootTree(FakeAgentTransport t, Map<String, dynamic> payload) {
  final root = payload['tree'] as Map<String, dynamic>;
  t.emit('file:tree:children', {
    if (payload['checkoutId'] != null) 'checkoutId': payload['checkoutId'],
    'listings': [
      {
        'path': '',
        'children': root['children'] ?? const <Map<String, dynamic>>[],
        if (root['truncated'] == true) 'truncated': true,
      },
    ],
    'seq': payload['seq'],
  });
}

List<Map<String, dynamic>> _treeRequests(FakeAgentTransport t) =>
    t.sent.where((m) => m['type'] == 'file:tree:root:request').toList();

/// The newest frame of [type]: other frames (a tree subscription) may be sent
/// after a request that is itself sent a turn later.
Map<String, dynamic> sentOfType(FakeAgentTransport t, String type) =>
    t.sent.lastWhere((m) => m['type'] == type);

/// Drains pending microtasks WITHOUT a real `Timer` — unlike
/// `Future<void>.delayed(Duration.zero)`, which schedules through the OS
/// timer queue and can take far longer than zero under load. Used between
/// the two triggers in the subscribe-coalescing test below, where the assertion
/// depends on real elapsed wall time staying well under the implementation's
/// 50ms coalescing window; a `Duration.zero` delay there is exactly what made
/// that test race and occasionally send two frames instead of one.
Future<void> _pump([int hops = 3]) async {
  for (var i = 0; i < hops; i++) {
    await Future<void>.value();
  }
}

Future<ProjectSession> _newSession(
  FakeAgentTransport t, {
  String projectId = 'p',
}) async {
  final cache = await CachedSessionsStore.open();
  return ProjectSession(
    projectId: projectId,
    transport: t,
    mode: ProjectSessionMode.local,
    cachedSessionsStore: cache,
    onClose: () async {
      await t.dispose();
    },
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    useInMemoryPrefs();
  });

  test(
    'activation alone does not request a tree; owners share demand',
    () async {
      final t = FakeAgentTransport();
      final session = await _newSession(t);
      final svc = session.fileService;
      svc.activate();
      await Future<void>.delayed(Duration.zero);
      List<Map<String, dynamic>> requests() => t.sent
          .where((m) => m['type'] == 'file:tree:root:request')
          .toList();
      expect(requests(), isEmpty);
      svc.setTreeInterest('files', true);
      svc.setTreeInterest('mentions', true);
      svc.setTreeInterest('files', true);
      await Future<void>.delayed(Duration.zero);
      expect(requests(), hasLength(1));
      svc.setTreeInterest('files', false);
      t.redriveHydrators();
      await Future<void>.delayed(Duration.zero);
      expect(requests(), hasLength(2));
      svc.setTreeInterest('mentions', false);
      t.redriveHydrators();
      await Future<void>.delayed(Duration.zero);
      expect(requests(), hasLength(2));
      await session.close();
    },
  );

  test(
    'tree demand survives checkout deactivation and foreground resume',
    () async {
      final t = FakeAgentTransport();
      final session = await _newSession(t);
      final svc = session.fileService;
      svc.activate();
      svc.setTreeInterest('picker', true);
      await Future<void>.delayed(Duration.zero);
      svc.deactivate();
      session.setLifecyclePaused(true);
      await Future<void>.delayed(Duration.zero);
      t.clearSent();
      session.setLifecyclePaused(false);
      await Future<void>.delayed(Duration.zero);
      expect(
        t.sent.where((m) => m['type'] == 'file:tree:root:request'),
        hasLength(1),
      );
      svc.setTreeInterest('picker', false);
      session.setLifecyclePaused(true);
      await Future<void>.delayed(Duration.zero);
      t.clearSent();
      session.setLifecyclePaused(false);
      await Future<void>.delayed(Duration.zero);
      expect(
        t.sent.where((m) => m['type'] == 'file:tree:root:request'),
        isEmpty,
      );
      await session.close();
    },
  );

  test(
    'hidden sequence gaps require a full tree when demand returns',
    () async {
      final t = FakeAgentTransport();
      final session = await _newSession(t);
      final svc = session.fileService;
      _emitRootTree(t, {'tree': _rootNode(), 'seq': 5});
      await Future<void>.delayed(Duration.zero);
      t.emit('tree:update', {
        'projectId': 'p',
        'seq': 9,
        'added': [_file('new', 'new')],
        'modified': [],
        'removed': [],
      });
      await Future<void>.delayed(Duration.zero);
      expect(
        t.sent.where((m) => m['type'] == 'file:tree:root:request'),
        isEmpty,
      );
      t.emit('file:tree:unchanged', {'seq': 5});
      await Future<void>.delayed(Duration.zero);
      svc.setTreeInterest('picker', true);
      await Future<void>.delayed(Duration.zero);
      final request = t.sent.lastWhere(
        (m) => m['type'] == 'file:tree:root:request',
      );
      expect(request.containsKey('sinceSeq'), isFalse);
      await session.close();
    },
  );

  test(
    'fromSession ctor seeds projectId and subscribes to heavy stream',
    () async {
      final t = FakeAgentTransport();
      final session = await _newSession(t);
      final svc = FileService.fromSession(session);

      await Future<void>.delayed(Duration.zero);
      expect(
        t.sent.where(
          (m) => m['type'] == 'client:focus-state' && m['paused'] == false,
        ),
        hasLength(1),
      );
      expect(svc.currentState.projectId, 'p');

      await svc.dispose();
      await session.close();
    },
  );

  // Superseded by file:tree:root/children — an old bridge still force-resends
  // tree:full on watcher overflow (paired with file:tree:invalidated, which
  // this app reacts to instead), so it must land as a pure no-op rather than
  // reviving the whole-tree push.
  test('tree:full is ignored', () async {
    final t = FakeAgentTransport();
    final session = await _newSession(t);
    final svc = FileService.fromSession(session);

    t.emitJson({
      'id': 'tf1',
      'timestamp': 0,
      'type': 'tree:full',
      'projectId': 'p',
      'root': _rootNode(children: [_file('a.txt', 'a.txt')]),
      'seq': 5,
    });
    await Future<void>.delayed(Duration.zero);

    expect(svc.currentState.root, isNull);

    await svc.dispose();
    await session.close();
  });

  test('stale tree:update (seq <= snapshot seq) is dropped', () async {
    final t = FakeAgentTransport();
    final session = await _newSession(t);
    final svc = FileService.fromSession(session);

    _emitRootTree(t, {
      'tree': _rootNode(children: [_file('a.txt', 'a.txt')]),
      'seq': 5,
    });
    await Future<void>.delayed(Duration.zero);

    t.emitJson({
      'id': 'u1',
      'timestamp': 0,
      'type': 'tree:update',
      'projectId': 'p',
      'seq': 4,
      'added': [_file('stale.txt', 'stale.txt')],
      'modified': const <Map<String, dynamic>>[],
      'removed': const <String>[],
    });
    await Future<void>.delayed(Duration.zero);

    expect(
      svc.currentState.root!.children.any((c) => c.path == 'stale.txt'),
      isFalse,
    );

    await svc.dispose();
    await session.close();
  });

  // A truncated directory's `children` is an ordered PREFIX, not the whole
  // of it — a local insert cannot know whether the added node belongs inside
  // that prefix or past the cut the bridge already made, so a delta into one
  // must force a re-list instead of repairing the tree in place.
  test(
    'a tree:update into a truncated directory triggers a re-list, not a local insert',
    () async {
      final t = FakeAgentTransport();
      final session = await _newSession(t);
      // The re-list this test asserts on fires from `_applyTreeUpdate`
      // unconditionally (it isn't gated on tree interest, matching the old
      // merge behaviour) — a second, independently-constructed FileService
      // on the same session would react to the same broadcast frames and
      // double the send. Drive the session's own instance instead.
      final svc = session.fileService;

      _emitRootTree(t, {
        'tree': {
          ..._rootNode(
            children: [
              {
                'name': 'big',
                'path': 'big',
                'type': 'directory',
                'children': [_file('a.txt', 'big/a.txt')],
                'truncated': true,
              },
            ],
          ),
        },
        'seq': 5,
      });
      await Future<void>.delayed(Duration.zero);

      expect(svc.currentState.root!.children[0].truncated, isTrue);
      t.clearSent();

      t.emitJson({
        'id': 'u-cut',
        'timestamp': 0,
        'type': 'tree:update',
        'projectId': 'p',
        'seq': 6,
        'added': [_file('b.txt', 'big/b.txt')],
        'modified': const <Map<String, dynamic>>[],
        'removed': const <String>[],
      });
      await Future<void>.delayed(Duration.zero);

      final big = svc.currentState.root!.children.firstWhere(
        (c) => c.path == 'big',
      );
      expect(big.children.map((c) => c.path), isNot(contains('big/b.txt')));
      expect(big.truncated, isTrue);

      final relist = t.sent.where(
        (m) =>
            m['type'] == 'file:tree:children:request' &&
            (m['paths'] as List).contains('big'),
      );
      expect(relist, hasLength(1));

      await session.close();
    },
  );

  // A directory this app has never fetched has nothing on the spine to
  // insert into — the delta is dropped rather than fabricating a listing
  // out of a single added/modified node.
  test('a tree:update into an unloaded directory is dropped', () async {
    final t = FakeAgentTransport();
    final session = await _newSession(t);
    final svc = FileService.fromSession(session);

    _emitRootTree(t, {
      'tree': {
        ..._rootNode(
          children: [
            {'name': 'dirA', 'path': 'dirA', 'type': 'directory'},
          ],
        ),
      },
      'seq': 5,
    });
    await Future<void>.delayed(Duration.zero);

    expect(svc.currentState.root!.children[0].childrenLoaded, isFalse);

    t.emitJson({
      'id': 'u-unloaded',
      'timestamp': 0,
      'type': 'tree:update',
      'projectId': 'p',
      'seq': 6,
      'added': [_file('x.txt', 'dirA/x.txt')],
      'modified': const <Map<String, dynamic>>[],
      'removed': const <String>[],
    });
    await Future<void>.delayed(Duration.zero);

    final dirA = svc.currentState.root!.children.firstWhere(
      (c) => c.path == 'dirA',
    );
    expect(dirA.children, isEmpty);

    await svc.dispose();
    await session.close();
  });

  // The spine copy behind both file:tree:children and tree:update must reuse
  // every subtree it did not touch BY REFERENCE — the whole point of
  // replacing the old whole-tree clone (a 6 Hz deep copy on the UI thread).
  test(
    '_updateAt leaves an untouched sibling subtree identical by reference',
    () async {
      final t = FakeAgentTransport();
      final session = await _newSession(t);
      final svc = FileService.fromSession(session)
        ..activate()
        ..setTreeInterest('files-test', true);
      await Future<void>.delayed(Duration.zero);

      t.emit('file:tree:children', {
        'listings': [
          {
            'path': '',
            'children': [
              {'name': 'dirA', 'path': 'dirA', 'type': 'directory'},
              {'name': 'dirB', 'path': 'dirB', 'type': 'directory'},
            ],
          },
        ],
        'seq': 1,
      });
      await Future<void>.delayed(Duration.zero);

      final dirBBefore = svc.currentState.root!.children.firstWhere(
        (c) => c.path == 'dirB',
      );

      unawaited(svc.toggleExpanded('dirA'));
      await Future<void>.delayed(Duration.zero);
      t.emit('file:tree:children', {
        'listings': [
          {
            'path': 'dirA',
            'children': [_file('a.txt', 'dirA/a.txt')],
          },
        ],
        'seq': 2,
      });
      await Future<void>.delayed(Duration.zero);

      final dirBAfter = svc.currentState.root!.children.firstWhere(
        (c) => c.path == 'dirB',
      );
      expect(identical(dirBBefore, dirBAfter), isTrue);

      await svc.dispose();
      await session.close();
    },
  );

  group('lazy expansion', () {
    test('collapse then expand always issues a fresh request', () async {
      final t = FakeAgentTransport();
      final session = await _newSession(t);
      final svc = FileService.fromSession(session);

      t.emit('file:tree:children', {
        'listings': [
          {
            'path': '',
            'children': [
              {'name': 'dirA', 'path': 'dirA', 'type': 'directory'},
            ],
          },
        ],
        'seq': 1,
      });
      await Future<void>.delayed(Duration.zero);

      await svc.toggleExpanded('dirA');
      t.emit('file:tree:children', {
        'listings': [
          {
            'path': 'dirA',
            'children': [_file('a.txt', 'dirA/a.txt')],
          },
        ],
        'seq': 2,
      });
      await Future<void>.delayed(Duration.zero);
      expect(
        svc.currentState.root!.children.first.childrenLoaded,
        isTrue,
      );

      await svc.toggleExpanded('dirA'); // collapse
      t.clearSent();
      await svc.toggleExpanded('dirA'); // re-expand — no cache-hit branch

      final requests = t.sent.where(
        (m) =>
            m['type'] == 'file:tree:children:request' &&
            (m['paths'] as List).contains('dirA'),
      );
      expect(requests, hasLength(1));

      await svc.dispose();
      await session.close();
    });

    test(
      'a stale out-of-order reply for the same path is discarded',
      () async {
        final t = FakeAgentTransport();
        final session = await _newSession(t);
        final svc = FileService.fromSession(session);

        t.emit('file:tree:children', {
          'listings': [
            {
              'path': '',
              'children': [
                {'name': 'dirA', 'path': 'dirA', 'type': 'directory'},
              ],
            },
          ],
          'seq': 1,
        });
        await Future<void>.delayed(Duration.zero);

        // Two overlapping requests for the same path: expand (request A),
        // collapse, expand again (request B) — every expand sends a fresh request,
        // every expand, so this is the realistic shape of "the user tapped
        // twice before the first reply landed".
        unawaited(svc.toggleExpanded('dirA'));
        await Future<void>.delayed(Duration.zero);
        unawaited(svc.toggleExpanded('dirA'));
        await Future<void>.delayed(Duration.zero);
        unawaited(svc.toggleExpanded('dirA'));
        await Future<void>.delayed(Duration.zero);

        // B's reply (the newer request) lands first, A's (older) second.
        t.emit('file:tree:children', {
          'listings': [
            {
              'path': 'dirA',
              'children': [_file('b.txt', 'dirA/b.txt')],
            },
          ],
          'seq': 10,
        });
        await Future<void>.delayed(Duration.zero);
        t.emit('file:tree:children', {
          'listings': [
            {
              'path': 'dirA',
              'children': [_file('a.txt', 'dirA/a.txt')],
            },
          ],
          'seq': 5,
        });
        await Future<void>.delayed(Duration.zero);

        final dirA = svc.currentState.root!.children.firstWhere(
          (c) => c.path == 'dirA',
        );
        expect(dirA.children.map((c) => c.path), ['dirA/b.txt']);

        await svc.dispose();
        await session.close();
      },
    );

    // The bridge's revision counter is per-agent-PROCESS and restarts at
    // zero, while this service outlives the restart. Judging the new
    // process's listings against the dead one's watermark drops every one of
    // them, and the tree on screen never moves again.
    test('a restarted agent\'s lower-seq listings are still applied', () async {
      final t = FakeAgentTransport();
      final session = await _newSession(t);
      final svc = FileService.fromSession(session)
        ..activate()
        ..setTreeInterest('files-test', true);
      await Future<void>.delayed(Duration.zero);

      _emitRootTree(t, {
        'tree': _rootNode(
          children: [
            {'name': 'dirA', 'path': 'dirA', 'type': 'directory'},
          ],
        ),
        'seq': 900,
      });
      await Future<void>.delayed(Duration.zero);
      await svc.toggleExpanded('dirA');
      t.emit('file:tree:children', {
        'listings': [
          {
            'path': 'dirA',
            'children': [_file('old.txt', 'dirA/old.txt')],
          },
        ],
        'seq': 901,
      });
      await Future<void>.delayed(Duration.zero);

      // The agent process restarts; the app reconnects on a new epoch and
      // the replacement counts from zero.
      t.redriveHydrators();
      await Future<void>.delayed(Duration.zero);
      expect(_treeRequests(t).last.containsKey('sinceSeq'), isFalse);

      t.emit('file:tree:children', {
        'listings': [
          {
            'path': '',
            'children': [
              {'name': 'dirA', 'path': 'dirA', 'type': 'directory'},
              {'name': 'dirB', 'path': 'dirB', 'type': 'directory'},
            ],
          },
        ],
        'seq': 3,
      });
      t.emit('file:tree:children', {
        'listings': [
          {
            'path': 'dirA',
            'children': [_file('new.txt', 'dirA/new.txt')],
          },
        ],
        'seq': 4,
      });
      await Future<void>.delayed(Duration.zero);

      final root = svc.currentState.root!;
      expect(root.children.map((c) => c.path), ['dirA', 'dirB']);
      final dirA = root.children.firstWhere((c) => c.path == 'dirA');
      expect(dirA.children.map((c) => c.path), ['dirA/new.txt']);
      expect(dirA.childrenLoading, isFalse);
      // The dead process's claim must not survive either, or the bridge
      // answers `file:tree:unchanged` once the new one counts back up to it.
      expect(_treeRequests(t).last.containsKey('sinceSeq'), isFalse);
      t.redriveHydrators();
      await Future<void>.delayed(Duration.zero);
      expect(_treeRequests(t).last.containsKey('sinceSeq'), isFalse);

      await svc.dispose();
      await session.close();
    });

    // A depth-1 listing names a subdirectory without recursing into it, so
    // installing the wire node bare would discard everything already loaded
    // beneath it — and nothing re-asks: the row stays expanded, empty and
    // without a spinner, indistinguishable from a genuinely empty folder.
    test('re-listing a parent keeps an expanded descendant loaded', () async {
      final t = FakeAgentTransport();
      final session = await _newSession(t);
      final svc = FileService.fromSession(session);

      t.emit('file:tree:children', {
        'listings': [
          {
            'path': '',
            'children': [
              {'name': 'dirA', 'path': 'dirA', 'type': 'directory'},
            ],
          },
        ],
        'seq': 1,
      });
      await Future<void>.delayed(Duration.zero);
      await svc.toggleExpanded('dirA');
      t.emit('file:tree:children', {
        'listings': [
          {
            'path': 'dirA',
            'children': [
              {'name': 'sub', 'path': 'dirA/sub', 'type': 'directory'},
            ],
          },
        ],
        'seq': 2,
      });
      await Future<void>.delayed(Duration.zero);
      await svc.toggleExpanded('dirA/sub');
      t.emit('file:tree:children', {
        'listings': [
          {
            'path': 'dirA/sub',
            'children': [_file('deep.txt', 'dirA/sub/deep.txt')],
          },
        ],
        'seq': 3,
      });
      await Future<void>.delayed(Duration.zero);

      // The refresh gesture: collapse dirA and re-expand it.
      await svc.toggleExpanded('dirA');
      await svc.toggleExpanded('dirA');
      t.emit('file:tree:children', {
        'listings': [
          {
            'path': 'dirA',
            'children': [
              {'name': 'sub', 'path': 'dirA/sub', 'type': 'directory'},
            ],
          },
        ],
        'seq': 4,
      });
      await Future<void>.delayed(Duration.zero);

      final sub = svc.currentState.root!.children
          .firstWhere((c) => c.path == 'dirA')
          .children
          .firstWhere((c) => c.path == 'dirA/sub');
      expect(sub.childrenLoaded, isTrue);
      expect(sub.children.map((c) => c.path), ['dirA/sub/deep.txt']);

      // And the same for a root pull, which rebuilds the whole top level.
      t.emit('file:tree:children', {
        'listings': [
          {
            'path': '',
            'children': [
              {'name': 'dirA', 'path': 'dirA', 'type': 'directory'},
            ],
          },
        ],
        'seq': 5,
      });
      await Future<void>.delayed(Duration.zero);
      final subAfterRootPull = svc.currentState.root!.children
          .firstWhere((c) => c.path == 'dirA')
          .children
          .firstWhere((c) => c.path == 'dirA/sub');
      expect(subAfterRootPull.children, hasLength(1));

      await svc.dispose();
      await session.close();
    });

    // A listing can only be placed under a parent already on the spine, so
    // one frame carrying both must be applied parents-first whatever order
    // it arrived in.
    test('listings are applied shallowest-first within a frame', () async {
      final t = FakeAgentTransport();
      final session = await _newSession(t);
      final svc = FileService.fromSession(session);

      t.emit('file:tree:children', {
        'listings': [
          {
            'path': 'dirA/sub',
            'children': [_file('deep.txt', 'dirA/sub/deep.txt')],
          },
          {
            'path': 'dirA',
            'children': [
              {'name': 'sub', 'path': 'dirA/sub', 'type': 'directory'},
            ],
          },
          {
            'path': '',
            'children': [
              {'name': 'dirA', 'path': 'dirA', 'type': 'directory'},
            ],
          },
        ],
        'seq': 7,
      });
      await Future<void>.delayed(Duration.zero);

      final sub = svc.currentState.root!.children
          .firstWhere((c) => c.path == 'dirA')
          .children
          .firstWhere((c) => c.path == 'dirA/sub');
      expect(sub.children.map((c) => c.path), ['dirA/sub/deep.txt']);

      await svc.dispose();
      await session.close();
    });

    // `missing` on a subdirectory folds into an empty, loaded listing so a
    // deleted folder stops spinning. At the ROOT the same frame means the
    // bridge could not answer at all — the FileWatcher is not up yet — and
    // applying it would erase the tree with nothing left to retry from.
    test('a missing root listing leaves the tree standing', () async {
      final t = FakeAgentTransport();
      final session = await _newSession(t);
      final svc = FileService.fromSession(session)
        ..activate()
        ..setTreeInterest('files-test', true);
      await Future<void>.delayed(Duration.zero);

      // The first pull of a session, where no seq gate stands behind this.
      t.emit('file:tree:children', {
        'listings': [
          {'path': '', 'children': <Map<String, dynamic>>[], 'missing': true},
        ],
        'seq': 0,
      });
      await Future<void>.delayed(Duration.zero);
      expect(svc.currentState.root, isNull);

      _emitRootTree(t, {
        'tree': _rootNode(children: [_file('a.txt', 'a.txt')]),
        'seq': 5,
      });
      await Future<void>.delayed(Duration.zero);
      expect(svc.currentState.root!.children, hasLength(1));

      t.emit('file:tree:children', {
        'listings': [
          {'path': '', 'children': <Map<String, dynamic>>[], 'missing': true},
        ],
        'seq': 6,
      });
      await Future<void>.delayed(Duration.zero);
      expect(svc.currentState.root!.children, hasLength(1));
      // The non-answer must not move the claim either.
      expect(_treeRequests(t).last['sinceSeq'], isNot(6));

      await svc.dispose();
      await session.close();
    });

    // The watcher emits `children: []` for a directory event without ever
    // reading the directory, and on Windows and macOS a file write raises
    // one for the parent — so trusting it as a listing blanks whatever is
    // expanded there.
    test('a tree:update directory entry does not blank a loaded folder', () async {
      final t = FakeAgentTransport();
      final session = await _newSession(t);
      final svc = FileService.fromSession(session);

      t.emit('file:tree:children', {
        'listings': [
          {
            'path': '',
            'children': [
              {'name': 'src', 'path': 'src', 'type': 'directory'},
            ],
          },
        ],
        'seq': 1,
      });
      await Future<void>.delayed(Duration.zero);
      await svc.toggleExpanded('src');
      t.emit('file:tree:children', {
        'listings': [
          {
            'path': 'src',
            'children': [
              _file('one.ts', 'src/one.ts'),
              _file('two.ts', 'src/two.ts'),
            ],
          },
        ],
        'seq': 2,
      });
      await Future<void>.delayed(Duration.zero);

      t.emitJson({
        'id': 'u-dir',
        'timestamp': 0,
        'type': 'tree:update',
        'projectId': 'p',
        'seq': 3,
        'added': [
          {
            'name': 'src',
            'path': 'src',
            'type': 'directory',
            'children': <Map<String, dynamic>>[],
          },
          _file('foo.ts', 'src/foo.ts'),
        ],
        'modified': const <Map<String, dynamic>>[],
        'removed': const <String>[],
      });
      await Future<void>.delayed(Duration.zero);

      final src = svc.currentState.root!.children.firstWhere(
        (c) => c.path == 'src',
      );
      expect(src.childrenLoaded, isTrue);
      expect(src.children.map((c) => c.path), [
        'src/foo.ts',
        'src/one.ts',
        'src/two.ts',
      ]);

      await svc.dispose();
      await session.close();
    });

    // The loading row is the only thing that tells an unlisted directory
    // apart from an empty one, and the restore path is where a user is most
    // likely to be staring at one.
    test('every fetch path marks its directories pending', () async {
      final t = FakeAgentTransport();
      final session = await _newSession(t);
      final svc = FileService.fromSession(session)
        ..activate()
        ..setTreeInterest('files-test', true);
      await Future<void>.delayed(Duration.zero);

      t.emit('file:tree:children', {
        'listings': [
          {
            'path': '',
            'children': [
              {'name': 'dirA', 'path': 'dirA', 'type': 'directory'},
            ],
          },
        ],
        'seq': 1,
      });
      await Future<void>.delayed(Duration.zero);

      svc.applyPreferences(
        ProjectPreferences(expandedPaths: <String>{'dirA'}),
      );
      await Future<void>.delayed(Duration.zero);

      expect(
        svc.currentState.root!.children.single.childrenLoading,
        isTrue,
      );

      await svc.dispose();
      await session.close();
    });

    test('restoring 100 expanded paths issues 2 requests, not 100', () async {
      final t = FakeAgentTransport();
      final session = await _newSession(t);
      final svc = FileService.fromSession(session)
        ..activate()
        ..setTreeInterest('files-test', true);
      await Future<void>.delayed(Duration.zero);
      t.clearSent();

      final hundred = List.generate(100, (i) => 'dir$i');
      svc.applyPreferences(ProjectPreferences(expandedPaths: hundred.toSet()));
      await Future<void>.delayed(Duration.zero);

      final requests = t.sent.where(
        (m) => m['type'] == 'file:tree:children:request',
      );
      expect(requests, hasLength(2));

      await svc.dispose();
      await session.close();
    });
  });

  group('file:tree:subscribe', () {
    // Timing notes for this whole group. Triggers are separated by `_pump()`
    // (pure microtask draining) rather than `Future<void>.delayed(...)` —
    // even `Duration.zero` goes through the OS timer queue and can take far
    // longer than the implementation's 50ms coalescing window under load.
    // Nothing here asserts that ZERO frames have gone out at a given instant:
    // the service announces itself on construction (an account is what lets
    // the bridge filter at all), and any assertion of that shape would go red
    // on a 50ms stall rather than on a code change. Assert the LAST frame's
    // paths, and — for coalescing — that a burst of N triggers produced fewer
    // than N frames.
    // Per the `session.fileService` comment further down the file: a second,
    // independently-constructed `FileService` on the same session reacts to
    // the same broadcast frames and doubles every send counted here — drive
    // the session's own instance instead.
    List<Map<String, dynamic>> subscribes(FakeAgentTransport t) =>
        t.sent.where((m) => m['type'] == 'file:tree:subscribe').toList();

    test('announces itself with no tree interest and nothing loaded', () async {
      final t = FakeAgentTransport();
      final session = await _newSession(t);
      await _pump();

      // A device parked on the terminal tab must still say "nothing", or the
      // bridge cannot filter for the device that IS looking at a tree.
      expect(subscribes(t), isNotEmpty);
      expect(subscribes(t).last['paths'], isEmpty);

      await session.close();
    });

    test(
      'claims a directory when the request is ISSUED, not when the reply '
      'lands',
      () async {
        final t = FakeAgentTransport();
        final session = await _newSession(t);
        final svc = session.fileService;

        t.emit('file:tree:children', {
          'listings': [
            {
              'path': '',
              'children': [
                {'name': 'dirA', 'path': 'dirA', 'type': 'directory'},
              ],
            },
          ],
          'seq': 1,
        });
        await _pump();
        t.clearSent();

        // Expand and then answer NOTHING: the bridge's listing is a snapshot
        // taken at request time, so anything written in the round trip would
        // be filtered away for good if the claim waited for the reply.
        unawaited(svc.toggleExpanded('dirA'));
        await Future<void>.delayed(const Duration(milliseconds: 200));

        expect(subscribes(t), isNotEmpty);
        expect(subscribes(t).last['paths'], ['dirA']);

        await session.close();
      },
    );

    test('coalesces a burst of expands into fewer frames than triggers', () async {
      final t = FakeAgentTransport();
      final session = await _newSession(t);
      final svc = session.fileService;

      t.emit('file:tree:children', {
        'listings': [
          {
            'path': '',
            'children': [
              {'name': 'dirA', 'path': 'dirA', 'type': 'directory'},
              {'name': 'dirB', 'path': 'dirB', 'type': 'directory'},
            ],
          },
        ],
        'seq': 1,
      });
      await _pump();
      t.clearSent();

      // Four triggers: two expand requests and two applied listings.
      unawaited(svc.toggleExpanded('dirA'));
      await _pump();
      t.emit('file:tree:children', {
        'listings': [
          {
            'path': 'dirA',
            'children': [_file('a.txt', 'dirA/a.txt')],
          },
        ],
        'seq': 2,
      });
      await _pump();
      unawaited(svc.toggleExpanded('dirB'));
      await _pump();
      t.emit('file:tree:children', {
        'listings': [
          {
            'path': 'dirB',
            'children': [_file('b.txt', 'dirB/b.txt')],
          },
        ],
        'seq': 3,
      });
      await Future<void>.delayed(const Duration(milliseconds: 250));

      expect(subscribes(t), isNotEmpty);
      expect(
        subscribes(t).length,
        lessThan(4),
        reason: 'four triggers inside one window must not be four frames',
      );
      expect(subscribes(t).last['paths'], unorderedEquals(['dirA', 'dirB']));

      t.clearSent();
      unawaited(svc.toggleExpanded('dirA')); // collapse
      await Future<void>.delayed(const Duration(milliseconds: 250));
      expect(subscribes(t).last['paths'], ['dirB']);

      await session.close();
    });

    test(
      'keeps announcing after tree interest is dropped, and re-announces '
      'on reconnect',
      () async {
        final t = FakeAgentTransport();
        final session = await _newSession(t);
        final svc = session.fileService..setTreeInterest('files-test', true);
        await _pump();

        t.emit('file:tree:children', {
          'listings': [
            {
              'path': '',
              'children': [
                {'name': 'dirA', 'path': 'dirA', 'type': 'directory'},
              ],
            },
          ],
          'seq': 1,
        });
        await _pump();

        unawaited(svc.toggleExpanded('dirA'));
        await _pump();
        t.emit('file:tree:children', {
          'listings': [
            {
              'path': 'dirA',
              'children': [_file('a.txt', 'dirA/a.txt')],
            },
          ],
          'seq': 2,
        });
        await Future<void>.delayed(const Duration(milliseconds: 250));
        t.clearSent();

        // The bridge's subscription store is per-connection — a reconnect
        // must re-announce the set with no further user action.
        t.redriveHydrators();
        await _pump();
        expect(subscribes(t), isNotEmpty);
        expect(subscribes(t).last['paths'], ['dirA']);

        // Closing the Files tab does NOT stop this client accounting for
        // itself: the tree is still held and its deltas still applied, and a
        // silent client turns the filter off for every other device.
        svc.setTreeInterest('files-test', false);
        t.clearSent();
        t.redriveHydrators();
        await _pump();
        expect(subscribes(t), isNotEmpty);
        expect(subscribes(t).last['paths'], ['dirA']);

        await session.close();
      },
    );

    test(
      'an invalidated tree never announces the empty set it is about to '
      'reload',
      () async {
        final t = FakeAgentTransport();
        final session = await _newSession(t);
        final svc = session.fileService..setTreeInterest('files-test', true);
        await _pump();

        t.emit('file:tree:children', {
          'listings': [
            {
              'path': '',
              'children': [
                {'name': 'dirA', 'path': 'dirA', 'type': 'directory'},
              ],
            },
          ],
          'seq': 1,
        });
        await _pump();

        unawaited(svc.toggleExpanded('dirA'));
        await _pump();
        t.emit('file:tree:children', {
          'listings': [
            {
              'path': 'dirA',
              'children': [_file('a.txt', 'dirA/a.txt')],
            },
          ],
          'seq': 2,
        });
        await Future<void>.delayed(const Duration(milliseconds: 250));
        t.clearSent();

        // Invalidation clears every childrenLoaded flag and kicks off its own
        // re-list. The old claim is a superset of what is about to be
        // reloaded, so withdrawing it first would only open a window in which
        // dirA's deltas are filtered away with no gap for the app to notice.
        t.emit('file:tree:invalidated', {'seq': 3});
        await Future<void>.delayed(const Duration(milliseconds: 250));
        for (final frame in subscribes(t)) {
          expect(
            frame['paths'],
            ['dirA'],
            reason: 'must never withdraw a directory it is re-listing',
          );
        }
        expect(subscribes(t), isNotEmpty);

        await session.close();
      },
    );

    test('keeps the open file directory claimed after its folder is collapsed', () async {
      final t = FakeAgentTransport();
      final session = await _newSession(t);
      final svc = session.fileService;

      t.emit('file:tree:children', {
        'listings': [
          {
            'path': '',
            'children': [
              {'name': 'dirA', 'path': 'dirA', 'type': 'directory'},
            ],
          },
        ],
        'seq': 1,
      });
      await _pump();
      unawaited(svc.toggleExpanded('dirA'));
      await _pump();
      t.emit('file:tree:children', {
        'listings': [
          {
            'path': 'dirA',
            'children': [_file('a.txt', 'dirA/a.txt')],
          },
        ],
        'seq': 2,
      });
      await _pump();
      svc.selectFile('dirA/a.txt');
      await _pump();

      // Collapsing dirA drops it from the loaded set, but `_applyTreeUpdate`
      // still reads `modified` for the open file — the viewer's "changed on
      // disk" banner is the only warning the user gets.
      unawaited(svc.toggleExpanded('dirA'));
      t.clearSent();
      await Future<void>.delayed(const Duration(milliseconds: 250));
      expect(subscribes(t).last['paths'], ['dirA']);

      t.emit('tree:update', {
        'projectId': 'p',
        'added': <Map<String, dynamic>>[],
        'modified': [_file('a.txt', 'dirA/a.txt')],
        'removed': <String>[],
        'seq': 3,
      });
      await _pump();
      expect(svc.currentState.files.fileModifiedExternally, isTrue);

      await session.close();
    });
  });

  test('a revealed folder is marked until a file is opened', () async {
    final t = FakeAgentTransport();
    final session = await _newSession(t);
    final svc = session.fileService;

    unawaited(svc.revealDirectory('app/lib/'));
    await _pump();
    expect(svc.currentState.files.revealedDirectoryPath, 'app/lib');
    expect(svc.currentState.expandedPaths, containsAll(['app', 'app/lib']));

    svc.selectFile('app/lib/main.dart');
    await _pump();
    expect(svc.currentState.files.revealedDirectoryPath, isNull);

    await session.close();
  });

  test('fresh tree:update applied after snapshot', () async {
    final t = FakeAgentTransport();
    final session = await _newSession(t);
    final svc = FileService.fromSession(session);

    _emitRootTree(t, {
      'tree': _rootNode(children: [_file('a.txt', 'a.txt')]),
      'seq': 5,
    });
    await Future<void>.delayed(Duration.zero);

    t.emitJson({
      'id': 'u2',
      'timestamp': 0,
      'type': 'tree:update',
      'projectId': 'p',
      'seq': 6,
      'added': [_file('fresh.txt', 'fresh.txt')],
      'modified': const <Map<String, dynamic>>[],
      'removed': const <String>[],
    });
    await Future<void>.delayed(Duration.zero);

    expect(
      svc.currentState.root!.children.any((c) => c.path == 'fresh.txt'),
      isTrue,
    );

    await svc.dispose();
    await session.close();
  });

  test('requestFileContent sends file:read with seeded projectId', () async {
    final t = FakeAgentTransport();
    final session = await _newSession(t, projectId: 'proj-x');
    final svc = FileService.fromSession(session);

    svc.requestFileContent('lib/main.dart');
    await Future<void>.delayed(Duration.zero);

    final readMsg = t.sent.firstWhere((m) => m['type'] == 'file:read');
    expect(readMsg['projectId'], 'proj-x');
    expect(readMsg['path'], 'lib/main.dart');

    await svc.dispose();
    await session.close();
  });

  test('dispose unsubscribes — no further state updates from heavy', () async {
    final t = FakeAgentTransport();
    final session = await _newSession(t);
    final svc = FileService.fromSession(session);

    await svc.dispose();

    _emitRootTree(t, {
      'tree': _rootNode(children: [_file('after.txt', 'after.txt')]),
      'seq': 99,
    });
    await Future<void>.delayed(Duration.zero);

    expect(svc.currentState.root, isNull);
    await session.close();
  });

  test('git:status routed via status tier updates gitFileStatuses', () async {
    final t = FakeAgentTransport();
    final session = await _newSession(t);
    final svc = FileService.fromSession(session);

    t.emit('git:status', {
      'projectId': 'p',
      'files': [
        {'path': 'lib/main.dart', 'status': 'M'},
        {'path': 'lib/new.dart', 'status': 'A'},
      ],
    });
    await Future<void>.delayed(Duration.zero);

    expect(svc.currentState.gitFileStatuses['lib/main.dart'], 'M');
    expect(svc.currentState.gitFileStatuses['lib/new.dart'], 'A');
    expect(svc.currentState.gitFileEntries.length, 2);

    await svc.dispose();
    await session.close();
  });

  test('a tree emission after git:status keeps the same status index', () async {
    final t = FakeAgentTransport();
    final session = await _newSession(t);
    final svc = FileService.fromSession(session);

    t.emit('git:status', {
      'projectId': 'p',
      'files': [
        {'path': 'lib/main.dart', 'status': 'M'},
      ],
    });
    await Future<void>.delayed(Duration.zero);
    final index = svc.currentState.gitStatus;
    expect(index.entries, hasLength(1));

    _emitRootTree(t, {
      'tree': _rootNode(children: [_file('a.txt', 'a.txt')]),
      'seq': 5,
    });
    await Future<void>.delayed(Duration.zero);

    expect(svc.currentState.root, isNotNull);
    expect(identical(svc.currentState.gitStatus, index), isTrue);

    await svc.dispose();
    await session.close();
  });

  test('git:diff-content routed via status tier updates diffContent', () async {
    final t = FakeAgentTransport();
    final session = await _newSession(t);
    final svc = FileService.fromSession(session);

    // Select the diff path first so the handler accepts the reply.
    svc.requestDiff('lib/main.dart');
    await Future<void>.delayed(Duration.zero);

    t.emit('git:diff-content', {
      'projectId': 'p',
      'path': 'lib/main.dart',
      'diff': '@@ -1 +1 @@\n-old\n+new\n',
      'additions': 1,
      'deletions': 1,
    });
    await Future<void>.delayed(Duration.zero);

    expect(svc.currentState.git.diffContent, contains('+new'));
    expect(svc.currentState.git.diffAdditions, 1);
    expect(svc.currentState.git.diffDeletions, 1);
    expect(svc.currentState.git.diffLoading, isFalse);

    await svc.dispose();
    await session.close();
  });

  test('a discard or commit result is announced', () async {
    final t = FakeAgentTransport();
    final session = await _newSession(t);
    final svc = FileService.fromSession(session);
    final feedback = <OperationalNotice>[];
    svc.gitOpFeedback.listen(feedback.add);

    t.emit('git:discard-result', {
      'projectId': 'p',
      'success': true,
      'files': ['a.dart'],
    });
    t.emit('git:commit-result', {'projectId': 'p', 'success': true});
    t.emit('git:commit-result', {
      'projectId': 'p',
      'success': false,
      'error': 'pre-commit: lint failed',
    });
    await Future<void>.delayed(Duration.zero);
    expect(feedback, [
      (message: 'Discarded changes', failed: false),
      (message: 'Committed', failed: false),
      (message: 'pre-commit: lint failed', failed: true),
    ]);

    await svc.dispose();
    await session.close();
  });

  test('discard sends git:discard with files', () async {
    final t = FakeAgentTransport();
    final session = await _newSession(t);
    final svc = FileService.fromSession(session);

    svc.discard(['a.dart']);
    await Future<void>.delayed(Duration.zero);

    final msg = t.sent.firstWhere((m) => m['type'] == 'git:discard');
    expect(msg['projectId'], 'p');
    expect(msg['files'], ['a.dart']);
    // Omitted, not false: an older bridge reads the absence as the narrower
    // worktree-only discard, which is what an unflagged call asked for.
    expect(msg.containsKey('includeStaged'), isFalse);

    await svc.dispose();
    await session.close();
  });

  test('discard(includeStaged: true) flags the revert-to-HEAD form', () async {
    final t = FakeAgentTransport();
    final session = await _newSession(t);
    final svc = FileService.fromSession(session);

    svc.discard(['a.dart'], includeStaged: true);
    await Future<void>.delayed(Duration.zero);

    final msg = t.sent.firstWhere((m) => m['type'] == 'git:discard');
    expect(msg['files'], ['a.dart']);
    expect(msg['includeStaged'], isTrue);

    await svc.dispose();
    await session.close();
  });

  test('commit sends git:commit with message, no file list', () async {
    final t = FakeAgentTransport();
    final session = await _newSession(t);
    final svc = FileService.fromSession(session);

    unawaited(svc.commit('msg'));
    await Future<void>.delayed(Duration.zero);

    final msg = t.sent.firstWhere((m) => m['type'] == 'git:commit');
    expect(msg['projectId'], 'p');
    expect(msg['message'], 'msg');
    expect(msg.containsKey('files'), isFalse);

    await svc.dispose();
    await session.close();
  });

  test('commit resolves with whether the commit landed', () async {
    final t = FakeAgentTransport();
    final session = await _newSession(t);
    final svc = FileService.fromSession(session);

    final refused = svc.commit('msg');
    t.emit('git:commit-result', {
      'projectId': 'p',
      'success': false,
      'error': 'hook failed',
    });
    expect(await refused, isFalse);

    final landed = svc.commit('msg');
    t.emit('git:commit-result', {'projectId': 'p', 'success': true});
    expect(await landed, isTrue);

    // Disposing mid-flight must not leave the caller awaiting forever.
    final abandoned = svc.commit('msg');
    await svc.dispose();
    expect(await abandoned, isFalse);

    await session.close();
  });

  group('commitPaths', () {
    List<Map<String, Object?>> sentOf(FakeAgentTransport t, String type) => [
      for (final m in t.sent)
        if (m['type'] == type) m,
    ];

    test('stages first and commits only after the matching stage-result', () async {
      final t = FakeAgentTransport();
      final session = await _newSession(t);
      final svc = FileService.fromSession(session);

      final result = svc.commitPaths(['a.dart', 'b.dart'], 'msg');
      await Future<void>.delayed(Duration.zero);

      expect(svc.currentState.git.committing, isTrue);
      expect(sentOf(t, 'git:stage').single['files'], ['a.dart', 'b.dart']);
      expect(sentOf(t, 'git:commit'), isEmpty);

      t.emit('git:stage-result', {
        'projectId': 'p',
        'success': true,
        'files': ['b.dart', 'a.dart'],
      });
      await Future<void>.delayed(Duration.zero);
      expect(sentOf(t, 'git:commit').single['message'], 'msg');

      t.emit('git:commit-result', {'projectId': 'p', 'success': true});
      expect(await result, isTrue);
      expect(svc.currentState.git.committing, isFalse);

      await svc.dispose();
      await session.close();
    });

    test('a failed stage sends no commit and resolves false', () async {
      final t = FakeAgentTransport();
      final session = await _newSession(t);
      final svc = FileService.fromSession(session);

      final result = svc.commitPaths(['a.dart'], 'msg');
      await Future<void>.delayed(Duration.zero);
      t.emit('git:stage-result', {
        'projectId': 'p',
        'success': false,
        'files': ['a.dart'],
        'error': 'nope',
      });

      expect(await result, isFalse);
      expect(sentOf(t, 'git:commit'), isEmpty);
      expect(svc.currentState.git.committing, isFalse);

      await svc.dispose();
      await session.close();
    });

    test('a stage-result for a different file set does not settle it', () async {
      final t = FakeAgentTransport();
      final session = await _newSession(t);
      final svc = FileService.fromSession(session);

      final result = svc.commitPaths(['a.dart'], 'msg');
      await Future<void>.delayed(Duration.zero);
      t.emit('git:stage-result', {
        'projectId': 'p',
        'success': true,
        'files': ['other.dart'],
      });
      await Future<void>.delayed(Duration.zero);
      expect(sentOf(t, 'git:commit'), isEmpty);
      expect(svc.currentState.git.committing, isTrue);

      await svc.dispose();
      expect(await result, isFalse);
      await session.close();
    });

    test('returns false while another commit is pending', () async {
      final t = FakeAgentTransport();
      final session = await _newSession(t);
      final svc = FileService.fromSession(session);

      final first = svc.commitPaths(['a.dart'], 'one');
      expect(await svc.commitPaths(['b.dart'], 'two'), isFalse);
      expect(await svc.commit('three'), isFalse);
      await Future<void>.delayed(Duration.zero);
      expect(sentOf(t, 'git:stage'), hasLength(1));

      await svc.dispose();
      expect(await first, isFalse);
      await session.close();
    });

    test('times out when no stage-result arrives', () async {
      final t = FakeAgentTransport();
      final session = await _newSession(t);
      final svc = FileService.fromSession(
        session,
        gitSyncTimeout: const Duration(milliseconds: 20),
      );
      final feedback = <OperationalNotice>[];
      svc.gitOpFeedback.listen(feedback.add);

      expect(await svc.commitPaths(['a.dart'], 'msg'), isFalse);
      await Future<void>.delayed(Duration.zero);

      expect(feedback.single, (message: 'Staging timed out', failed: true));
      expect(sentOf(t, 'git:commit'), isEmpty);
      expect(svc.currentState.git.committing, isFalse);

      await svc.dispose();
      await session.close();
    });
  });

  test('stageFiles sends git:stage with files', () async {
    final t = FakeAgentTransport();
    final session = await _newSession(t);
    final svc = FileService.fromSession(session);

    svc.stageFiles(['a.dart']);
    await Future<void>.delayed(Duration.zero);

    final msg = t.sent.firstWhere((m) => m['type'] == 'git:stage');
    expect(msg['projectId'], 'p');
    expect(msg['files'], ['a.dart']);

    await svc.dispose();
    await session.close();
  });

  test('unstageFiles sends git:unstage with files', () async {
    final t = FakeAgentTransport();
    final session = await _newSession(t);
    final svc = FileService.fromSession(session);

    svc.unstageFiles(['a.dart']);
    await Future<void>.delayed(Duration.zero);

    final msg = t.sent.firstWhere((m) => m['type'] == 'git:unstage');
    expect(msg['projectId'], 'p');
    expect(msg['files'], ['a.dart']);

    await svc.dispose();
    await session.close();
  });

  test('git:stage-result failure surfaces gitOpFeedback', () async {
    final t = FakeAgentTransport();
    final session = await _newSession(t);
    final svc = FileService.fromSession(session);
    final feedback = <OperationalNotice>[];
    svc.gitOpFeedback.listen(feedback.add);

    t.emit('git:stage-result', {
      'projectId': 'p',
      'success': false,
      'files': ['a.dart'],
      'error': 'boom',
    });
    await Future<void>.delayed(Duration.zero);
    expect(feedback, [(message: 'boom', failed: true)]);

    await svc.dispose();
    await session.close();
  });

  test('git:stage-result success stays silent (no toast)', () async {
    final t = FakeAgentTransport();
    final session = await _newSession(t);
    final svc = FileService.fromSession(session);
    final feedback = <OperationalNotice>[];
    svc.gitOpFeedback.listen(feedback.add);

    t.emit('git:stage-result', {
      'projectId': 'p',
      'success': true,
      'files': ['a.dart'],
    });
    await Future<void>.delayed(Duration.zero);
    expect(feedback, isEmpty);

    await svc.dispose();
    await session.close();
  });

  group('reissueAfterStreamReset', () {
    List<Map<String, dynamic>> diffSends(FakeAgentTransport t) =>
        t.sent.where((m) => m['type'] == 'git:diff').toList();
    List<Map<String, dynamic>> commitDiffSends(FakeAgentTransport t) =>
        t.sent.where((m) => m['type'] == 'git:commit-diff').toList();
    List<Map<String, dynamic>> fileReadSends(FakeAgentTransport t, String path) =>
        t.sent
            .where((m) => m['type'] == 'file:read' && m['path'] == path)
            .toList();

    test('F1: re-sends an in-flight git:diff for the pane\'s current path', () async {
      final t = FakeAgentTransport();
      final session = await _newSession(t);
      final svc = FileService.fromSession(session);

      svc.requestDiff('lib/main.dart');
      await Future<void>.delayed(Duration.zero);
      expect(diffSends(t), hasLength(1));

      svc.reissueAfterStreamReset();
      await Future<void>.delayed(Duration.zero);
      expect(diffSends(t), hasLength(2));
      expect(diffSends(t).every((m) => m['path'] == 'lib/main.dart'), isTrue);
      expect(svc.currentState.git.diffLoading, isTrue);

      await svc.dispose();
      await session.close();
    });

    test('F2: re-sends an in-flight git:commit-diff with its sha', () async {
      final t = FakeAgentTransport();
      final session = await _newSession(t);
      final svc = FileService.fromSession(session);

      svc.requestCommitDiff('abc123', 'lib/main.dart');
      await Future<void>.delayed(Duration.zero);
      expect(commitDiffSends(t), hasLength(1));

      svc.reissueAfterStreamReset();
      await Future<void>.delayed(Duration.zero);
      expect(commitDiffSends(t), hasLength(2));
      expect(
        commitDiffSends(t).every(
          (m) => m['sha'] == 'abc123' && m['path'] == 'lib/main.dart',
        ),
        isTrue,
      );
      expect(svc.currentState.git.diffLoading, isTrue);

      await svc.dispose();
      await session.close();
    });

    test(
      'F4: does not re-send the selected file or the preview (hydrators own '
      'them)',
      () async {
        final t = FakeAgentTransport();
        final session = await _newSession(t);
        final svc = FileService.fromSession(session);

        svc.selectFile('src/main.dart');
        await Future<void>.delayed(Duration.zero);
        svc.openPreview('shot.png');
        await Future<void>.delayed(Duration.zero);
        expect(fileReadSends(t, 'src/main.dart'), hasLength(1));
        expect(fileReadSends(t, 'shot.png'), hasLength(1));

        svc.reissueAfterStreamReset();
        await Future<void>.delayed(Duration.zero);
        expect(fileReadSends(t, 'src/main.dart'), hasLength(1));
        expect(fileReadSends(t, 'shot.png'), hasLength(1));

        await svc.dispose();
        await session.close();
      },
    );

    test('F5: does nothing for a diff whose reply already landed', () async {
      final t = FakeAgentTransport();
      final session = await _newSession(t);
      final svc = FileService.fromSession(session);

      svc.requestDiff('lib/main.dart');
      await Future<void>.delayed(Duration.zero);
      t.emit('git:diff-content', {
        'projectId': 'p',
        'path': 'lib/main.dart',
        'diff': '+x',
        'additions': 1,
        'deletions': 0,
      });
      await Future<void>.delayed(Duration.zero);
      expect(svc.currentState.git.diffLoading, isFalse);

      svc.reissueAfterStreamReset();
      await Future<void>.delayed(Duration.zero);
      expect(diffSends(t), hasLength(1));

      await svc.dispose();
      await session.close();
    });

    test(
      'F6: fails the diff pane after kMaxStreamResetReissues consecutive '
      'resets without a reply',
      () async {
        final t = FakeAgentTransport();
        final session = await _newSession(t);
        final svc = FileService.fromSession(session);

        svc.requestDiff('lib/main.dart');
        await Future<void>.delayed(Duration.zero);
        expect(diffSends(t), hasLength(1));

        for (var i = 0; i < FileService.kMaxStreamResetReissues; i++) {
          svc.reissueAfterStreamReset();
          await Future<void>.delayed(Duration.zero);
        }
        expect(
          diffSends(t),
          hasLength(1 + FileService.kMaxStreamResetReissues),
          reason: 'each reset within the budget re-sends once',
        );
        expect(svc.currentState.git.diffLoading, isTrue);

        // One more reset exceeds the budget: the pane fails instead of
        // re-sending again.
        svc.reissueAfterStreamReset();
        await Future<void>.delayed(Duration.zero);
        expect(
          diffSends(t),
          hasLength(1 + FileService.kMaxStreamResetReissues),
          reason: 'no further send once the budget is exhausted',
        );
        expect(svc.currentState.git.diffLoading, isFalse);

        // A further reset is a no-op — there is nothing left in flight.
        svc.reissueAfterStreamReset();
        await Future<void>.delayed(Duration.zero);
        expect(diffSends(t), hasLength(1 + FileService.kMaxStreamResetReissues));

        await svc.dispose();
        await session.close();
      },
    );

    test('F7: does not re-send a diff the user navigated away from', () async {
      final t = FakeAgentTransport();
      final session = await _newSession(t);
      final svc = FileService.fromSession(session);

      svc.requestDiff('lib/main.dart');
      await Future<void>.delayed(Duration.zero);
      svc.clearDiff();
      await Future<void>.delayed(Duration.zero);

      svc.reissueAfterStreamReset();
      await Future<void>.delayed(Duration.zero);
      expect(diffSends(t), hasLength(1));

      await svc.dispose();
      await session.close();
    });
  });

  test(
    'selectFile expands every ancestor so the tree reveals the file',
    () async {
      final t = FakeAgentTransport();
      final session = await _newSession(t);
      final svc = FileService.fromSession(session);

      svc.selectFile('src/widgets/deep/nested_file.dart');

      expect(
        svc.currentState.expandedPaths,
        containsAll(<String>['src', 'src/widgets', 'src/widgets/deep']),
      );
      expect(
        svc.currentState.expandedPaths,
        isNot(contains('src/widgets/deep/nested_file.dart')),
      );

      await svc.dispose();
      await session.close();
    },
  );

  test('selectFile on a top-level file expands nothing', () async {
    final t = FakeAgentTransport();
    final session = await _newSession(t);
    final svc = FileService.fromSession(session);

    svc.selectFile('README.md');

    expect(svc.currentState.expandedPaths, isEmpty);

    await svc.dispose();
    await session.close();
  });

  group('attachment preview', () {
    test('UTF-8 validity reaches both file and preview content', () async {
      final t = FakeAgentTransport();
      final session = await _newSession(t);
      final svc = FileService.fromSession(session);
      svc.selectFile('a.txt');
      svc.openPreview('a.txt');
      await Future<void>.delayed(Duration.zero);

      for (final valid in [false, true, null]) {
        t.emit('file:content', {
          'projectId': 'p',
          'path': 'a.txt',
          'content': '\uFFFD',
          'size': 3,
          'utf8Valid': ?valid,
        });
        await Future<void>.delayed(Duration.zero);
        expect(svc.currentState.files.viewingFile?.utf8Valid, valid);
        expect(svc.currentState.preview.content?.utf8Valid, valid);
      }

      await svc.dispose();
      await session.close();
    });

    // The preview is a THIRD file:content consumer beside the Files and Git
    // panes. It shares the verb and the viewers, but not the slot — routing it
    // through the Files pane would evict the file the user has open there.
    test('openPreview reads without disturbing the Files pane', () async {
      final t = FakeAgentTransport();
      final session = await _newSession(t);
      final svc = FileService.fromSession(session);

      svc.selectFile('src/main.dart');
      await Future<void>.delayed(Duration.zero);
      svc.openPreview('.antgrid/uploads/u1-shot.png', displayName: 'shot.png');
      await Future<void>.delayed(Duration.zero);

      expect(
        t.sent.where(
          (m) =>
              m['type'] == 'file:read' &&
              m['path'] == '.antgrid/uploads/u1-shot.png',
        ),
        hasLength(1),
      );
      expect(svc.currentState.files.selectedFilePath, 'src/main.dart');
      expect(svc.currentState.preview.isLoading, isTrue);
      expect(svc.currentState.preview.displayName, 'shot.png');

      await svc.dispose();
      await session.close();
    });

    test('file:content routes by path — neither slot sees the other', () async {
      final t = FakeAgentTransport();
      final session = await _newSession(t);
      final svc = FileService.fromSession(session);

      svc.selectFile('src/main.dart');
      svc.openPreview('.antgrid/uploads/u1-shot.png');
      await Future<void>.delayed(Duration.zero);

      t.emit('file:content', {
        'projectId': 'p',
        'path': '.antgrid/uploads/u1-shot.png',
        'content': 'AAAA',
        'size': 3,
        'encoding': 'base64',
        'mimeType': 'image/png',
      });
      await Future<void>.delayed(Duration.zero);

      expect(svc.currentState.preview.content?.mimeType, 'image/png');
      expect(svc.currentState.preview.isLoading, isFalse);
      // The staged upload must not have landed in the Files pane, which is
      // still waiting on its own read.
      expect(svc.currentState.files.viewingFile, isNull);
      expect(svc.currentState.files.isLoading, isTrue);

      t.emit('file:content', {
        'projectId': 'p',
        'path': 'src/main.dart',
        'content': 'void main() {}',
        'size': 14,
        'encoding': 'utf8',
      });
      await Future<void>.delayed(Duration.zero);

      expect(svc.currentState.files.viewingFile?.content, 'void main() {}');
      expect(svc.currentState.preview.content?.mimeType, 'image/png');

      await svc.dispose();
      await session.close();
    });

    test('a read landing after close cannot reopen the overlay', () async {
      final t = FakeAgentTransport();
      final session = await _newSession(t);
      final svc = FileService.fromSession(session);

      svc.openPreview('.antgrid/uploads/u1-shot.png');
      await Future<void>.delayed(Duration.zero);
      svc.closePreview();
      expect(svc.currentState.preview.isOpen, isFalse);

      // The in-flight read still answers; with the slot cleared its path
      // matches nothing, which is what keeps a dismissed dialog dismissed.
      t.emit('file:content', {
        'projectId': 'p',
        'path': '.antgrid/uploads/u1-shot.png',
        'content': 'AAAA',
        'size': 3,
        'encoding': 'base64',
        'mimeType': 'image/png',
      });
      await Future<void>.delayed(Duration.zero);

      expect(svc.currentState.preview.isOpen, isFalse);
      expect(svc.currentState.preview.content, isNull);

      await svc.dispose();
      await session.close();
    });
  });

  group('tree hydration', () {
    // A managed checkout's tree:full is pushed while its runtime is prepared —
    // before the session list that makes the app build the bundle. The push
    // itself is ignored (no handler — see file_service.dart's `tree:full`
    // comment), so a bundle built afterward has to pull its own tree rather
    // than rely on it.
    test('a bundle built after the push pulls its own tree', () async {
      final t = FakeAgentTransport();
      final session = await _newSession(t);
      t.emit('tree:full', {
        'projectId': 'p',
        'checkoutId': 'wt-1',
        'root': _rootNode(children: [_file('a.txt', 'a.txt')]),
      });
      await Future<void>.delayed(Duration.zero);

      final svc = FileService.fromSession(session, checkoutId: 'wt-1')
        ..activate()
        ..setTreeInterest('files-test', true);
      await Future<void>.delayed(Duration.zero);
      final request = t.sent.lastWhere(
        (m) => m['type'] == 'file:tree:root:request',
      );
      expect(request['checkoutId'], 'wt-1');

      _emitRootTree(t, {
        'checkoutId': 'wt-1',
        'seq': 1,
        'tree': _rootNode(children: [_file('a.txt', 'a.txt')]),
      });
      await Future<void>.delayed(Duration.zero);
      expect(svc.currentState.root!.children, hasLength(1));

      await svc.dispose();
      await session.close();
    });

    test('re-pulls on reconnect and stops after dispose', () async {
      final t = FakeAgentTransport();
      final session = await _newSession(t);
      final svc = FileService.fromSession(session, checkoutId: 'wt-1')
        ..activate()
        ..setTreeInterest('files-test', true);
      await Future<void>.delayed(Duration.zero);

      t.redriveHydrators();
      await Future<void>.delayed(Duration.zero);
      var requests = t.sent.where(
        (m) =>
            m['type'] == 'file:tree:root:request' &&
            m['checkoutId'] == 'wt-1',
      );
      expect(requests, hasLength(2));

      await svc.dispose();
      t.redriveHydrators();
      await Future<void>.delayed(Duration.zero);
      requests = t.sent.where(
        (m) =>
            m['type'] == 'file:tree:root:request' &&
            m['checkoutId'] == 'wt-1',
      );
      expect(requests, hasLength(2));

      await session.close();
    });
  });

  // Backgrounding declares focus for EVERY open project, and every checkout of
  // each re-pulls on the resume edge — so on an idle project the answer used to
  // be a byte-identical tree per checkout, per app switch.
  group('focus-resume re-pull names the revision it holds', () {
    Future<void> resume(ProjectSession session) async {
      session.setLifecyclePaused(true);
      await Future<void>.delayed(Duration.zero);
      session.setLifecyclePaused(false);
      await Future<void>.delayed(Duration.zero);
      await Future<void>.delayed(Duration.zero);
    }

    test(
      'a resume claims the snapshot seq; a hydrator run claims none',
      () async {
        final t = FakeAgentTransport();
        final session = await _newSession(t);
        final svc = FileService.fromSession(session)
          ..activate()
          ..setTreeInterest('files-test', true);
        await Future<void>.delayed(Duration.zero);
        expect(_treeRequests(t).last.containsKey('sinceSeq'), isFalse);

        _emitRootTree(t, {
          'tree': _rootNode(children: [_file('a.txt', 'a.txt')]),
          'seq': 5,
        });
        await Future<void>.delayed(Duration.zero);

        await resume(session);
        expect(_treeRequests(t).last['sinceSeq'], 5);

        // A hydrator run means the transport re-established, and the agent behind
        // it may be a new process counting from zero — a claim there could be
        // confirmed by coincidence against a tree this app no longer holds.
        t.redriveHydrators();
        await Future<void>.delayed(Duration.zero);
        expect(_treeRequests(t).last.containsKey('sinceSeq'), isFalse);

        await svc.dispose();
        await session.close();
      },
    );

    // Activation follows the focused checkout, so a user moving between two
    // sessions in one project deactivates and re-activates these bundles
    // constantly. The transport never dropped, so the agent is the same one
    // that issued the seq and the claim still holds — without this every switch
    // bought a full tree.
    test('re-activating on the same establishment claims the seq', () async {
      final t = FakeAgentTransport();
      final session = await _newSession(t);
      final svc = FileService.fromSession(session)
        ..activate()
        ..setTreeInterest('files-test', true);
      await Future<void>.delayed(Duration.zero);

      _emitRootTree(t, {
        'tree': _rootNode(children: [_file('a.txt', 'a.txt')]),
        'seq': 5,
      });
      await Future<void>.delayed(Duration.zero);

      svc.setTreeInterest('files-test', false);
      svc.deactivate();
      svc.activate();
      svc.setTreeInterest('files-test', true);
      await Future<void>.delayed(Duration.zero);
      expect(_treeRequests(t).last['sinceSeq'], 5);

      await svc.dispose();
      await session.close();
    });

    // The other half: a checkout that was off screen through a reconnect has no
    // comparable claim, because the agent it would be claiming against may be a
    // different process counting from zero.
    test('re-activating after a reconnect claims nothing', () async {
      final t = FakeAgentTransport();
      final session = await _newSession(t);
      final svc = FileService.fromSession(session)
        ..activate()
        ..setTreeInterest('files-test', true);
      await Future<void>.delayed(Duration.zero);

      _emitRootTree(t, {
        'tree': _rootNode(children: [_file('a.txt', 'a.txt')]),
        'seq': 5,
      });
      await Future<void>.delayed(Duration.zero);

      svc.setTreeInterest('files-test', false);
      svc.deactivate();
      t.redriveHydrators();
      await Future<void>.delayed(Duration.zero);
      svc.activate();
      svc.setTreeInterest('files-test', true);
      await Future<void>.delayed(Duration.zero);
      expect(_treeRequests(t).last.containsKey('sinceSeq'), isFalse);

      await svc.dispose();
      await session.close();
    });

    // Pull-to-refresh is the user saying the tree on screen is wrong. Answering
    // `file:tree:unchanged` would make that gesture do visibly nothing.
    test('requestFullTree claims nothing', () async {
      final t = FakeAgentTransport();
      final session = await _newSession(t);
      final svc = FileService.fromSession(session)
        ..activate()
        ..setTreeInterest('files-test', true);
      await Future<void>.delayed(Duration.zero);

      _emitRootTree(t, {
        'tree': _rootNode(children: [_file('a.txt', 'a.txt')]),
        'seq': 5,
      });
      await Future<void>.delayed(Duration.zero);

      svc.requestFullTree();
      await Future<void>.delayed(Duration.zero);
      expect(_treeRequests(t).last.containsKey('sinceSeq'), isFalse);

      await svc.dispose();
      await session.close();
    });

    test('file:tree:unchanged keeps both the tree and the claim', () async {
      final t = FakeAgentTransport();
      final session = await _newSession(t);
      final svc = FileService.fromSession(session)
        ..activate()
        ..setTreeInterest('files-test', true);

      _emitRootTree(t, {
        'tree': _rootNode(children: [_file('a.txt', 'a.txt')]),
        'seq': 5,
      });
      await Future<void>.delayed(Duration.zero);

      await resume(session);
      t.emit('file:tree:unchanged', {'seq': 5});
      await Future<void>.delayed(Duration.zero);

      expect(svc.currentState.root!.children.single.path, 'a.txt');
      await resume(session);
      expect(_treeRequests(t).last['sinceSeq'], 5);

      await svc.dispose();
      await session.close();
    });

    test('only a contiguous tree:update advances the claim', () async {
      final t = FakeAgentTransport();
      final session = await _newSession(t);
      final svc = FileService.fromSession(session)
        ..activate()
        ..setTreeInterest('files-test', true);

      _emitRootTree(t, {
        'tree': _rootNode(children: [_file('a.txt', 'a.txt')]),
        'seq': 5,
      });
      await Future<void>.delayed(Duration.zero);

      void update(int seq, String name) => t.emitJson({
        'id': 'u$seq',
        'timestamp': 0,
        'type': 'tree:update',
        'projectId': 'p',
        'seq': seq,
        'added': [_file(name, name)],
        'modified': const <Map<String, dynamic>>[],
        'removed': const <String>[],
      });

      update(6, 'b.txt');
      await Future<void>.delayed(Duration.zero);
      await resume(session);
      expect(_treeRequests(t).last['sinceSeq'], 6);

      // A gap is the agent having suppressed and DROPPED updates while this app
      // was backgrounded: the tree here is missing whatever those carried, so
      // the claim must stay behind and buy a full tree on the next resume.
      update(9, 'c.txt');
      await Future<void>.delayed(Duration.zero);
      await resume(session);
      expect(_treeRequests(t).last['sinceSeq'], isNull);

      await svc.dispose();
      await session.close();
    });

    test(
      'a forced tree:full push moves neither the tree nor the claim',
      () async {
        final t = FakeAgentTransport();
        final session = await _newSession(t);
        final svc = FileService.fromSession(session)
          ..activate()
          ..setTreeInterest('files-test', true);

        _emitRootTree(t, {
          'tree': _rootNode(children: [_file('a.txt', 'a.txt')]),
          'seq': 5,
        });
        await Future<void>.delayed(Duration.zero);

        t.emit('tree:full', {
          'projectId': 'p',
          'seq': 11,
          'root': _rootNode(children: [_file('b.txt', 'b.txt')]),
        });
        await Future<void>.delayed(Duration.zero);

        expect(
          svc.currentState.root!.children.any((c) => c.path == 'b.txt'),
          isFalse,
        );

        await resume(session);
        expect(_treeRequests(t).last['sinceSeq'], 5);

        await svc.dispose();
        await session.close();
      },
    );
  });

  group('includeIgnored override', () {
    test(
      'defaults to including git-ignored files, sent explicitly on the wire',
      () async {
        final t = FakeAgentTransport();
        final session = await _newSession(t);
        final svc = FileService.fromSession(session)
          ..activate()
          ..setTreeInterest('files-test', true);
        await Future<void>.delayed(Duration.zero);

        // The tree shows everything out of the box — the decision most
        // likely to be "tidied" into the opposite by someone who finds a
        // show-everything tree surprising.
        expect(svc.includeIgnoredInTree, isTrue);
        expect(_treeRequests(t).last['includeIgnored'], isTrue);

        await svc.dispose();
        await session.close();
      },
    );

    test(
      'setIncludeIgnoredInTree changes what the tree requests and re-lists '
      'rather than leaving stale rows',
      () async {
        final t = FakeAgentTransport();
        final session = await _newSession(t);
        final svc = FileService.fromSession(session)
          ..activate()
          ..setTreeInterest('files-test', true);
        await Future<void>.delayed(Duration.zero);

        _emitRootTree(t, {
          'tree': _rootNode(
            children: [
              {'name': 'dirA', 'path': 'dirA', 'type': 'directory'},
            ],
          ),
          'seq': 1,
        });
        await Future<void>.delayed(Duration.zero);

        await svc.toggleExpanded('dirA');
        t.emit('file:tree:children', {
          'listings': [
            {
              'path': 'dirA',
              'children': [_file('ghost.log', 'dirA/ghost.log')],
            },
          ],
          'seq': 2,
        });
        await Future<void>.delayed(Duration.zero);
        expect(svc.currentState.root!.children.first.childrenLoaded, isTrue);

        t.clearSent();
        svc.setIncludeIgnoredInTree(false);
        // Cleared synchronously, before either reply lands — a rebuild right
        // after the toggle must not still show the old includeIgnored:true
        // listing as loaded.
        expect(svc.currentState.root!.childrenLoaded, isFalse);
        expect(svc.currentState.root!.children.first.childrenLoaded, isFalse);

        await Future<void>.delayed(Duration.zero);
        expect(_treeRequests(t).last['includeIgnored'], isFalse);
        // Same as a manual refresh, never a claimed pull — see
        // [FileService.requestFullTree]: toggling this doesn't move the
        // bridge's watcher revision, so a claimed pull could come back
        // `file:tree:unchanged` and silently no-op the toggle.
        expect(_treeRequests(t).last.containsKey('sinceSeq'), isFalse);

        final childrenRequests = t.sent.where(
          (m) =>
              m['type'] == 'file:tree:children:request' &&
              (m['paths'] as List).contains('dirA'),
        );
        expect(childrenRequests, isNotEmpty);
        expect(childrenRequests.last['includeIgnored'], isFalse);

        t.emit('file:tree:children', {
          'listings': [
            {
              'path': 'dirA',
              'children': [_file('a.txt', 'dirA/a.txt')],
            },
          ],
          'seq': 3,
        });
        await Future<void>.delayed(Duration.zero);
        expect(svc.currentState.root!.children.first.childrenLoaded, isTrue);
        expect(
          svc.currentState.root!.children.first.children
              .map((c) => c.name)
              .toList(),
          ['a.txt'],
        );

        await svc.dispose();
        await session.close();
      },
    );

    test(
      'toggling it never touches an explicit find() call — the @-mention '
      'path stays on its own includeIgnored',
      () async {
        final t = FakeAgentTransport();
        final session = await _newSession(t);
        final svc = FileService.fromSession(session);

        svc.setIncludeIgnoredInTree(false);
        final future = svc.find('needle', includeIgnored: true);
        await Future<void>.delayed(FileService.findDebounce);
        await Future<void>.delayed(Duration.zero);
        final sent = t.sent.lastWhere((m) => m['type'] == 'file:find');
        // find()'s caller decides, not the tree's override — an @-mention
        // caller passing true here is not downstream of the tree at all.
        expect(sent['includeIgnored'], isTrue);
        t.emit('file:find-result', {
          'projectId': 'p',
          'requestId': sent['requestId'],
          'entries': const [],
          'truncated': false,
          'engine': 'git-ls-files',
        });
        await future;

        await svc.dispose();
        await session.close();
      },
    );
  });

  group('git:diff bounded by tier-2 action', () {
    test('requestDiff whose content never arrives clears diffLoading after '
        'the timeout', () async {
      final t = FakeAgentTransport();
      final session = await _newSession(t);
      final svc = FileService.fromSession(
        session,
        gitActionTimeout: const Duration(milliseconds: 40),
      );

      svc.requestDiff('a.txt');
      expect(svc.currentState.git.diffLoading, isTrue);

      // No git:diff-content and no frag abort — the send-dropped strand the
      // frag backstop can't see. The tier-2 action must clear the spinner.
      await Future<void>.delayed(const Duration(milliseconds: 150));
      expect(svc.currentState.git.diffLoading, isFalse);
      expect(svc.currentState.git.diffFailed, isTrue);

      await svc.dispose();
      await session.close();
    });

    test('a file with no diff never shows the previous file\'s', () async {
      final t = FakeAgentTransport();
      final session = await _newSession(t);
      final svc = FileService.fromSession(session);
      Future<void> answer(String path, String? diff, {bool? failed}) async {
        svc.requestDiff(path);
        t.emit('git:diff-content', {
          'projectId': 'p',
          'path': path,
          'diff': diff,
          'additions': 0,
          'deletions': 0,
          'failed': ?failed,
        });
        await Future<void>.delayed(Duration.zero);
      }

      await answer('a.txt', '@@ -1 +1 @@');
      await answer('b.txt', null, failed: true);
      expect(svc.currentState.git.diffContent, isNull);
      expect(svc.currentState.git.diffFailed, isTrue);

      await answer('c.txt', null);
      expect(svc.currentState.git.diffContent, isNull);
      expect(svc.currentState.git.diffFailed, isFalse);

      await svc.dispose();
      await session.close();
    });

    test(
      'git:diff-content cancels the action — no spurious re-clear',
      () async {
        final t = FakeAgentTransport();
        final session = await _newSession(t);
        final svc = FileService.fromSession(
          session,
          gitActionTimeout: const Duration(milliseconds: 40),
        );

        svc.requestDiff('a.txt');
        t.emit('git:diff-content', {
          'projectId': 'p',
          'path': 'a.txt',
          'diff': '@@ -1 +1 @@',
          'additions': 1,
          'deletions': 0,
        });
        await Future<void>.delayed(Duration.zero);
        expect(svc.currentState.git.diffLoading, isFalse);
        expect(svc.currentState.git.diffContent, '@@ -1 +1 @@');

        // Past the window: the settled action must not touch the diff state.
        await Future<void>.delayed(const Duration(milliseconds: 100));
        expect(svc.currentState.git.diffContent, '@@ -1 +1 @@');

        await svc.dispose();
        await session.close();
      },
    );
  });

  group('History tab', () {
    test('loadHistory replaces the list; loadMoreHistory appends', () async {
      final t = FakeAgentTransport();
      final session = await _newSession(t);
      final svc = FileService.fromSession(session);

      svc.loadHistory();
      expect(svc.currentState.git.history.initialLoad, isTrue);
      await Future<void>.delayed(Duration.zero);
      expect(sentOfType(t, 'git:log')['type'], 'git:log');
      expect(sentOfType(t, 'git:log')['skip'], 0);

      t.emit('git:log-result', {
        'projectId': 'p',
        'commits': [
          {
            'sha': 'a' * 40,
            'shortSha': 'aaaaaaa',
            'subject': 'first',
            'authorName': 'Ada',
            'authorEmail': 'ada@example.com',
            'authorDate': '2026-01-01T00:00:00Z',
          },
        ],
        'skip': 0,
        'hasMore': true,
      });
      await Future<void>.delayed(Duration.zero);
      expect(svc.currentState.git.history.commits, hasLength(1));
      expect(svc.currentState.git.history.initialLoad, isFalse);
      expect(svc.currentState.git.history.hasMore, isTrue);

      svc.loadMoreHistory();
      await Future<void>.delayed(Duration.zero);
      expect(sentOfType(t, 'git:log')['type'], 'git:log');
      expect(sentOfType(t, 'git:log')['skip'], 1);

      t.emit('git:log-result', {
        'projectId': 'p',
        'commits': [
          {
            'sha': 'b' * 40,
            'shortSha': 'bbbbbbb',
            'subject': 'second',
            'authorName': 'Ada',
            'authorEmail': 'ada@example.com',
            'authorDate': '2025-12-31T00:00:00Z',
          },
        ],
        'skip': 1,
        'hasMore': false,
      });
      await Future<void>.delayed(Duration.zero);
      expect(svc.currentState.git.history.commits.map((c) => c.subject), [
        'first',
        'second',
      ]);
      expect(svc.currentState.git.history.hasMore, isFalse);

      // No more pages and nothing loading — a scroll-triggered call must not
      // fire a third request.
      svc.loadMoreHistory();
      expect(t.sent.where((m) => m['type'] == 'git:log'), hasLength(2));

      await svc.dispose();
      await session.close();
    });

    group('follows HEAD', () {
      Map<String, dynamic> syncFrame(String? head) => {
        'projectId': 'p',
        'branch': 'main',
        'ahead': 0,
        'behind': 0,
        'hasUpstream': true,
        'hasRemote': true,
        'head': head,
      };

      int logRequests(FakeAgentTransport t) =>
          t.sent.where((m) => m['type'] == 'git:log').length;

      Future<void> settle() => Future<void>.delayed(Duration.zero);

      test('a new head after history was claimed reloads from skip 0', () async {
        final t = FakeAgentTransport();
        final session = await _newSession(t);
        final svc = FileService.fromSession(session);

        expect(svc.claimHistoryLoad(), isTrue);
        svc.loadHistory();
        t.emit('git:log-result', {
          'projectId': 'p',
          'commits': const <Object?>[],
          'skip': 0,
          'hasMore': false,
        });
        t.emit('git:sync-state', syncFrame('a' * 40));
        await settle();
        expect(logRequests(t), 1);

        t.emit('git:sync-state', syncFrame('b' * 40));
        await settle();
        expect(logRequests(t), 2);
        expect(t.sent.last['type'], 'git:log');
        expect(t.sent.last['skip'], 0);

        await svc.dispose();
        await session.close();
      });

      test('a head reload refetches as deep as the user has paged', () async {
        final t = FakeAgentTransport();
        final session = await _newSession(t);
        final svc = FileService.fromSession(session);
        List<Map<String, Object?>> page(int from, int n) => [
          for (var i = from; i < from + n; i++)
            {
              'sha': i.toRadixString(16).padLeft(40, '0'),
              'shortSha': 'c$i',
              'subject': 's$i',
              'authorName': 'Ada',
              'authorEmail': 'ada@example.com',
              'authorDate': '2026-01-01T00:00:00Z',
            },
        ];

        svc.claimHistoryLoad();
        svc.loadHistory();
        t.emit('git:log-result', {
          'projectId': 'p',
          'commits': page(0, FileService.historyPageSize),
          'skip': 0,
          'hasMore': true,
        });
        await settle();
        svc.loadMoreHistory();
        t.emit('git:log-result', {
          'projectId': 'p',
          'commits': page(FileService.historyPageSize, 10),
          'skip': FileService.historyPageSize,
          'hasMore': false,
        });
        t.emit('git:sync-state', syncFrame('a' * 40));
        t.emit('git:sync-state', syncFrame('b' * 40));
        await settle();

        final reload = t.sent.lastWhere((m) => m['type'] == 'git:log');
        expect(reload['skip'], 0);
        expect(reload['limit'], FileService.historyPageSize + 10);

        await svc.dispose();
        await session.close();
      });

      test('a head change while a first page is in flight sends no second', () async {
        final t = FakeAgentTransport();
        final session = await _newSession(t);
        final svc = FileService.fromSession(session);

        svc.claimHistoryLoad();
        t.emit('git:sync-state', syncFrame('a' * 40));
        await settle();
        svc.loadHistory();
        t.emit('git:sync-state', syncFrame('b' * 40));
        await settle();
        expect(logRequests(t), 1);

        await svc.dispose();
        await session.close();
      });

      test('the first commit on an unborn branch reloads', () async {
        final t = FakeAgentTransport();
        final session = await _newSession(t);
        final svc = FileService.fromSession(session);
        svc.claimHistoryLoad();

        t.emit('git:sync-state', syncFrame(null));
        t.emit('git:sync-state', syncFrame(null));
        await settle();
        expect(logRequests(t), 0);
        t.emit('git:sync-state', syncFrame('a' * 40));
        await settle();
        expect(logRequests(t), 1);

        await svc.dispose();
        await session.close();
      });

      test('a head reload never asks past the bridge\'s largest page', () async {
        final t = FakeAgentTransport();
        final session = await _newSession(t);
        final svc = FileService.fromSession(session);
        svc.claimHistoryLoad();
        svc.loadHistory();
        t.emit('git:log-result', {
          'projectId': 'p',
          'commits': [
            for (var i = 0; i < 550; i++)
              {
                'sha': i.toRadixString(16).padLeft(40, '0'),
                'shortSha': 'c$i',
                'subject': 's$i',
                'authorName': 'Ada',
                'authorEmail': 'ada@example.com',
                'authorDate': '2026-01-01T00:00:00Z',
              },
          ],
          'skip': 0,
          'hasMore': true,
        });
        t.emit('git:sync-state', syncFrame('a' * 40));
        t.emit('git:sync-state', syncFrame('b' * 40));
        await settle();
        expect(t.sent.lastWhere((m) => m['type'] == 'git:log')['limit'], 500);

        await svc.dispose();
        await session.close();
      });

      test('a reload held for an in-flight page is paid when that page times out', () async {
        final t = FakeAgentTransport();
        final session = await _newSession(t);
        final svc = FileService.fromSession(
          session,
          gitActionTimeout: const Duration(milliseconds: 40),
        );
        svc.claimHistoryLoad();
        t.emit('git:sync-state', syncFrame('a' * 40));
        await settle();
        svc.loadHistory();
        t.emit('git:sync-state', syncFrame('b' * 40));
        await settle();
        expect(logRequests(t), 1);

        // Paid once: the retry timing out too owes nothing further.
        await Future<void>.delayed(const Duration(milliseconds: 150));
        expect(logRequests(t), 2);
        expect(t.sent.lastWhere((m) => m['type'] == 'git:log')['skip'], 0);

        await svc.dispose();
        await session.close();
      });

      test('the same head again does not reload', () async {
        final t = FakeAgentTransport();
        final session = await _newSession(t);
        final svc = FileService.fromSession(session);
        svc.claimHistoryLoad();

        t.emit('git:sync-state', syncFrame('a' * 40));
        t.emit('git:sync-state', syncFrame('a' * 40));
        await settle();
        expect(logRequests(t), 0);

        await svc.dispose();
        await session.close();
      });

      test('a head change before history was claimed does not load it', () async {
        final t = FakeAgentTransport();
        final session = await _newSession(t);
        final svc = FileService.fromSession(session);

        t.emit('git:sync-state', syncFrame('a' * 40));
        t.emit('git:sync-state', syncFrame('b' * 40));
        await settle();
        expect(logRequests(t), 0);

        await svc.dispose();
        await session.close();
      });

      test('the first frame only seeds the head', () async {
        final t = FakeAgentTransport();
        final session = await _newSession(t);
        final svc = FileService.fromSession(session);
        svc.claimHistoryLoad();

        t.emit('git:sync-state', syncFrame('a' * 40));
        await settle();
        expect(logRequests(t), 0);

        await svc.dispose();
        await session.close();
      });

      test('a frame without a head never reloads', () async {
        final t = FakeAgentTransport();
        final session = await _newSession(t);
        final svc = FileService.fromSession(session);
        svc.claimHistoryLoad();

        t.emit('git:sync-state', syncFrame('a' * 40));
        t.emit('git:sync-state', syncFrame(null));
        t.emit('git:sync-state', syncFrame('a' * 40));
        await settle();
        expect(logRequests(t), 0);

        await svc.dispose();
        await session.close();
      });
    });

    test('a dropped git:log leaves an error after the timeout', () async {
      final t = FakeAgentTransport();
      final session = await _newSession(t);
      final svc = FileService.fromSession(
        session,
        gitActionTimeout: const Duration(milliseconds: 40),
      );

      svc.loadHistory();
      await Future<void>.delayed(const Duration(milliseconds: 150));
      expect(svc.currentState.git.history.loadingMore, isFalse);
      expect(svc.currentState.git.history.error, isNotNull);

      await svc.dispose();
      await session.close();
    });

    test(
      'toggleCommitExpanded fetches a commit\'s files once and caches them',
      () async {
        final t = FakeAgentTransport();
        final session = await _newSession(t);
        final svc = FileService.fromSession(session);

        svc.toggleCommitExpanded('sha1');
        expect(svc.currentState.git.history.expandedShas, {'sha1'});
        await Future<void>.delayed(Duration.zero);
        expect(sentOfType(t, 'git:commit-files')['type'], 'git:commit-files');
        expect(sentOfType(t, 'git:commit-files')['sha'], 'sha1');

        t.emit('git:commit-files-result', {
          'projectId': 'p',
          'sha': 'sha1',
          'files': [
            {'path': 'a.txt', 'status': 'M', 'additions': 3, 'deletions': 1},
          ],
        });
        await Future<void>.delayed(Duration.zero);
        expect(svc.currentState.git.history.filesBySha['sha1'], hasLength(1));

        // Collapse, then re-expand: the cache means no second fetch.
        svc.toggleCommitExpanded('sha1');
        expect(svc.currentState.git.history.expandedShas, isEmpty);
        svc.toggleCommitExpanded('sha1');
        expect(svc.currentState.git.history.expandedShas, {'sha1'});
        expect(
          t.sent.where((m) => m['type'] == 'git:commit-files'),
          hasLength(1),
        );

        await svc.dispose();
        await session.close();
      },
    );

    test('requestCommitDiff opens a commit-scoped diff distinct from a '
        'working-tree diff for the same path', () async {
      final t = FakeAgentTransport();
      final session = await _newSession(t);
      final svc = FileService.fromSession(session);

      svc.requestCommitDiff('sha1', 'a.txt');
      expect(svc.currentState.git.diffLoading, isTrue);
      expect(svc.currentState.git.diffCommitSha, 'sha1');
      await Future<void>.delayed(Duration.zero);
      expect(sentOfType(t, 'git:commit-diff')['type'], 'git:commit-diff');
      expect(sentOfType(t, 'git:commit-diff')['sha'], 'sha1');
      expect(sentOfType(t, 'git:commit-diff')['path'], 'a.txt');

      // A working-tree diff-content reply for the SAME path must not
      // overwrite the commit-scoped one that's in flight.
      t.emit('git:diff-content', {
        'projectId': 'p',
        'path': 'a.txt',
        'diff': 'stale working-tree diff',
        'additions': 9,
        'deletions': 9,
      });
      await Future<void>.delayed(Duration.zero);
      expect(svc.currentState.git.diffLoading, isTrue);
      expect(svc.currentState.git.diffContent, isNull);

      t.emit('git:commit-diff-content', {
        'projectId': 'p',
        'sha': 'sha1',
        'path': 'a.txt',
        'diff': '@@ -1 +1 @@',
        'additions': 1,
        'deletions': 0,
      });
      await Future<void>.delayed(Duration.zero);
      expect(svc.currentState.git.diffLoading, isFalse);
      expect(svc.currentState.git.diffContent, '@@ -1 +1 @@');
      expect(svc.currentState.git.diffCommitSha, 'sha1');

      // Switching to the working-tree diff for a different path clears the
      // commit scope.
      svc.requestDiff('b.txt');
      expect(svc.currentState.git.diffCommitSha, isNull);

      await svc.dispose();
      await session.close();
    });
  });

  group('find (file:find)', () {
    test('debounces, then sends includeIgnored/kinds/limit explicitly', () async {
      final t = FakeAgentTransport();
      final session = await _newSession(t);
      final svc = FileService.fromSession(session);

      final future = svc.find('foo', includeIgnored: false);
      // Still inside the debounce window — nothing sent yet.
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(t.sent.where((m) => m['type'] == 'file:find'), isEmpty);

      await Future<void>.delayed(FileService.findDebounce);
      await Future<void>.delayed(Duration.zero);
      final sent = t.sent.singleWhere((m) => m['type'] == 'file:find');
      expect(sent['query'], 'foo');
      // Never rely on the bridge's Zod default (F1) — every field the wire
      // contract declares a default for is sent explicitly.
      expect(sent['includeIgnored'], isFalse);
      expect(sent['kinds'], 'both');
      expect(sent['limit'], 100);

      t.emit('file:find-result', {
        'projectId': 'p',
        'requestId': sent['requestId'],
        'entries': [
          {'path': 'foo.txt', 'isDir': false},
        ],
        'truncated': false,
        'engine': 'ripgrep',
      });
      final result = await future;
      expect(result.entries, hasLength(1));
      expect(result.entries.single.path, 'foo.txt');
      expect(result.entries.single.isDir, isFalse);
      expect(result.error, isNull);
      expect(result.truncated, isFalse);

      await svc.dispose();
      await session.close();
    });

    test(
      'a later call still debouncing supersedes the earlier one',
      () async {
        final t = FakeAgentTransport();
        final session = await _newSession(t);
        final svc = FileService.fromSession(session);

        final first = svc.find('f', includeIgnored: false);
        expect(first, throwsA(isA<FileFindSuperseded>()));
        await Future<void>.delayed(const Duration(milliseconds: 50));
        final second = svc.find('fo', includeIgnored: false);

        await Future<void>.delayed(FileService.findDebounce);
        await Future<void>.delayed(Duration.zero);
        final sends = t.sent.where((m) => m['type'] == 'file:find').toList();
        expect(sends, hasLength(1));
        expect(sends.single['query'], 'fo');

        t.emit('file:find-result', {
          'projectId': 'p',
          'requestId': sends.single['requestId'],
          'entries': const [],
          'truncated': false,
          'engine': 'ripgrep',
        });
        await second;

        await svc.dispose();
        await session.close();
      },
    );

    test(
      'a later call supersedes one already answered by the bridge — the '
      'stale reply is dropped rather than resolving the new call',
      () async {
        final t = FakeAgentTransport();
        final session = await _newSession(t);
        final svc = FileService.fromSession(session);

        final first = svc.find('f', includeIgnored: true);
        expect(first, throwsA(isA<FileFindSuperseded>()));
        await Future<void>.delayed(FileService.findDebounce);
        await Future<void>.delayed(Duration.zero);
        final firstSent = t.sent.singleWhere((m) => m['type'] == 'file:find');

        final second = svc.find('fo', includeIgnored: true);
        // There is no file:find-cancel; the bridge answers the superseded
        // request anyway. Its reply must be a silent no-op.
        t.emit('file:find-result', {
          'projectId': 'p',
          'requestId': firstSent['requestId'],
          'entries': [
            {'path': 'stale.txt', 'isDir': false},
          ],
          'truncated': false,
          'engine': 'ripgrep',
        });
        await Future<void>.delayed(Duration.zero);

        await Future<void>.delayed(FileService.findDebounce);
        await Future<void>.delayed(Duration.zero);
        final secondSent = t.sent.lastWhere((m) => m['type'] == 'file:find');
        expect(secondSent['requestId'], isNot(firstSent['requestId']));
        t.emit('file:find-result', {
          'projectId': 'p',
          'requestId': secondSent['requestId'],
          'entries': [
            {'path': 'fo.txt', 'isDir': false},
          ],
          'truncated': false,
          'engine': 'ripgrep',
        });
        final result = await second;
        expect(result.entries.single.path, 'fo.txt');

        await svc.dispose();
        await session.close();
      },
    );

    test('dispose fails a still-debouncing call', () async {
      final t = FakeAgentTransport();
      final session = await _newSession(t);
      final svc = FileService.fromSession(session);

      final debouncing = svc.find('f', includeIgnored: false);
      // Registered BEFORE dispose, not after: dispose's own cleanup spans
      // more than one microtask, and a Future that completes with an error
      // before anything is listening reports itself unhandled to the zone —
      // this is exactly the shape [FileFindSuperseded] exists to avoid.
      expect(debouncing, throwsA(isA<FileFindSuperseded>()));
      await svc.dispose();

      await session.close();
    });

    test(
      'dispose fails a call already sent and awaiting the bridge — supersede '
      'runs before the pending-reply drain, so the caller sees the same '
      'FileFindSuperseded either way',
      () async {
        final t = FakeAgentTransport();
        final session = await _newSession(t);
        final svc = FileService.fromSession(session);

        final inFlight = svc.find('f', includeIgnored: false);
        await Future<void>.delayed(FileService.findDebounce);
        await Future<void>.delayed(Duration.zero);
        expect(t.sent.where((m) => m['type'] == 'file:find'), hasLength(1));
        // Registered BEFORE dispose — see the still-debouncing test above for
        // why the order matters here, not just style.
        expect(inFlight, throwsA(isA<FileFindSuperseded>()));
        await svc.dispose();

        await session.close();
      },
    );

    test(
      'a reply carrying an error still resolves the call — it arrives on the '
      'status tier, not the heavy one',
      () async {
        // classifyAbMessage coerces ANY envelope with an `error` field to
        // MessageTier.status, which beats `file:find-result`'s place in the
        // heavy set. Handled on the heavy stream alone, every failure the
        // bridge can report (no finder, checkout deleting, a killed or
        // timed-out engine) was parsed and then dropped, and the caller sat
        // out its 8s timeout instead.
        final t = FakeAgentTransport();
        final session = await _newSession(t);
        final svc = FileService.fromSession(session);

        final future = svc.find('x', includeIgnored: false);
        await Future<void>.delayed(FileService.findDebounce);
        await Future<void>.delayed(Duration.zero);
        final sent = t.sent.singleWhere((m) => m['type'] == 'file:find');
        t.emit('file:find-result', {
          'projectId': 'p',
          'requestId': sent['requestId'],
          'entries': const [],
          'truncated': true,
          'engine': 'none',
          'error': 'file listing timed out',
        });

        final result = await future;
        expect(result.error, 'file listing timed out');
        expect(result.entries, isEmpty);
        expect(result.truncated, isTrue);

        await svc.dispose();
        await session.close();
      },
    );

    test('checkout-scoped find carries checkoutId', () async {
      final t = FakeAgentTransport();
      final session = await _newSession(t);
      final svc = FileService.fromSession(session, checkoutId: 'wt-1');

      final future = svc.find('x', includeIgnored: false);
      // dispose() below supersedes this call — catch it rather than
      // `unawaited`, which does not stop a Future that completes with an
      // error before anything is listening from reporting itself unhandled.
      expect(future, throwsA(isA<FileFindSuperseded>()));
      await Future<void>.delayed(FileService.findDebounce);
      await Future<void>.delayed(Duration.zero);
      final sent = t.sent.singleWhere((m) => m['type'] == 'file:find');
      expect(sent['checkoutId'], 'wt-1');

      await svc.dispose();
      await session.close();
    });
  });

  group('tree:update frame application', () {
    int nextSeq = 6;

    void emitUpdate(
      FakeAgentTransport t, {
      List<Map<String, dynamic>> added = const [],
      List<Map<String, dynamic>> modified = const [],
      List<String> removed = const [],
    }) {
      t.emitJson({
        'id': 'u$nextSeq',
        'timestamp': 0,
        'type': 'tree:update',
        'projectId': 'p',
        'seq': nextSeq++,
        'added': added,
        'modified': modified,
        'removed': removed,
      });
    }

    Map<String, dynamic> dir(
      String path, {
      List<Map<String, dynamic>>? children,
      bool truncated = false,
    }) => {
      'name': path.substring(path.lastIndexOf('/') + 1),
      'path': path,
      'type': 'directory',
      'children': ?children,
      if (truncated) 'truncated': true,
    };

    List<Map<String, dynamic>> childRequests(
      FakeAgentTransport t,
      String path,
    ) => t.sent
        .where(
          (m) =>
              m['type'] == 'file:tree:children:request' &&
              (m['paths'] as List).contains(path),
        )
        .toList();

    String pad(int i) => i.toString().padLeft(3, '0');

    TreeUpdateMessage frame(List<FileNode> added) => TreeUpdateMessage(
      id: 'u',
      timestamp: 0,
      projectId: 'p',
      added: added,
      modified: const [],
      removed: const [],
    );

    FileNode plainFile(String path, {int? size}) => FileNode(
      name: path.substring(path.lastIndexOf('/') + 1),
      path: path,
      type: FileNodeType.file,
      size: size,
    );

    test('a frame of additions to one directory sorts it once', () {
      final children = [
        for (var i = 0; i < 40; i++) CountingFileNode('f${pad(i)}.txt'),
      ];
      final root = FileNode(
        name: '',
        path: '',
        type: FileNodeType.directory,
        children: children,
      );
      final added = [
        for (var i = 0; i < 5; i++) plainFile('f${pad(i * 8 + 3)}a.txt'),
      ];
      final result = FileService.applyTreeDelta(root, frame(added));
      for (final c in children) {
        expect(c.nameReads, lessThanOrEqualTo(1));
      }
      final expected = [
        ...children.map((c) => c.path),
        ...added.map((c) => c.path),
      ]..sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
      expect(result.root.children.map((c) => c.path), expected);
      expect(result.relist, isEmpty);
    });

    test('a frame of in-place rewrites reads no untouched sibling\'s name', () {
      final srcChildren = [
        for (var i = 0; i < 8; i++) CountingFileNode('src/f$i.ts'),
      ];
      final rootFiles = [
        for (var i = 0; i < 4; i++) CountingFileNode('r$i.txt'),
      ];
      final root = FileNode(
        name: '',
        path: '',
        type: FileNodeType.directory,
        children: [
          FileNode(
            name: 'src',
            path: 'src',
            type: FileNodeType.directory,
            children: srcChildren,
          ),
          ...rootFiles,
        ],
      );
      const rewritten = {0, 4};
      final result = FileService.applyTreeDelta(
        root,
        frame([
          for (final i in rewritten) plainFile(srcChildren[i].path, size: 2),
          const FileNode(name: 'src', path: 'src', type: FileNodeType.directory),
        ]),
      );
      final src = result.root.children.first;
      expect(src.children.map((c) => c.path), srcChildren.map((c) => c.path));
      for (var i = 0; i < srcChildren.length; i++) {
        if (rewritten.contains(i)) {
          expect(src.children[i].size, 2);
          continue;
        }
        expect(srcChildren[i].nameReads, 0);
        expect(identical(src.children[i], srcChildren[i]), isTrue);
      }
      for (var i = 0; i < rootFiles.length; i++) {
        expect(rootFiles[i].nameReads, 0);
        expect(identical(result.root.children[i + 1], rootFiles[i]), isTrue);
      }
      expect(result.relist, isEmpty);
    });

    test('a directory removed in a frame is re-listed only if it comes back from a truncated listing', () async {
      // Each row starts from a loaded `big` holding big/a.txt.
      final rows = [
        // Shallowest parent first: `big` is gone before its contents route.
        (
          truncated: true,
          removed: ['big/a.txt', 'big'],
          added: <Map<String, dynamic>>[],
          big: 'absent',
          relists: 0,
        ),
        // Recreated, whichever order its removals arrive in.
        for (final removed in [
          ['big/a.txt', 'big'],
          ['big', 'big/a.txt'],
        ])
          (
            truncated: true,
            removed: removed,
            added: [dir('big', children: [])],
            big: 'directory loaded=false loading=true children=0',
            relists: 1,
          ),
        // A complete listing owes no re-list, and nothing routed under the
        // recreated directory lands in it.
        (
          truncated: false,
          removed: ['big/a.txt', 'big'],
          added: [dir('big', children: []), _file('x.txt', 'big/x.txt')],
          big: 'directory loaded=false loading=false children=0',
          relists: 0,
        ),
        (
          truncated: false,
          removed: ['big'],
          added: [_file('big', 'big'), _file('x.txt', 'big/x.txt')],
          big: 'file loaded=true loading=false children=0',
          relists: 0,
        ),
      ];
      for (final (i, row) in rows.indexed) {
        final t = FakeAgentTransport();
        final session = await _newSession(t);
        _emitRootTree(t, {
          'tree': _rootNode(
            children: [
              dir(
                'big',
                children: [_file('a.txt', 'big/a.txt')],
                truncated: row.truncated,
              ),
            ],
          ),
          'seq': 5,
        });
        await Future<void>.delayed(Duration.zero);
        t.clearSent();
        nextSeq = 6;

        emitUpdate(t, added: row.added, removed: row.removed);
        await Future<void>.delayed(Duration.zero);

        final big = session.fileService.currentState.root!.children
            .where((c) => c.path == 'big')
            .firstOrNull;
        expect(
          big == null
              ? 'absent'
              : '${big.type.name} loaded=${big.childrenLoaded} '
                    'loading=${big.childrenLoading} '
                    'children=${big.children.length}',
          row.big,
          reason: 'row $i',
        );
        expect(childRequests(t, 'big'), hasLength(row.relists), reason: 'row $i');
        await session.close();
      }
    });

    test('random tree:update frames leave the root in explorer order', () async {
      for (final seed in [1, 2, 3]) {
        final rng = Random(seed);
        nextSeq = 6;
        final prefixes = ['n', 'N', '_n', '-n'];
        final names = <String>[];
        for (var i = 0; i < 60; i++) {
          if (i.isOdd) {
            // A case twin of the name before it.
            final prev = names[i - 1];
            names.add(
              prev == prev.toLowerCase()
                  ? prev.toUpperCase()
                  : prev.toLowerCase(),
            );
          } else {
            names.add(
              '${prefixes[rng.nextInt(4)]}${pad(i)}${rng.nextBool() ? '.txt' : ''}',
            );
          }
        }
        final model = <String, ({bool isDir, bool loaded})>{};
        final seedJson = <Map<String, dynamic>>[];
        for (final name in names.take(40)) {
          switch (rng.nextInt(3)) {
            case 0:
              model[name] = (isDir: false, loaded: true);
              seedJson.add(_file(name, name));
            case 1:
              model[name] = (isDir: true, loaded: false);
              seedJson.add({'name': name, 'path': name, 'type': 'directory'});
            default:
              model[name] = (isDir: true, loaded: true);
              seedJson.add(dir(name, children: []));
          }
        }
        final t = FakeAgentTransport();
        final session = await _newSession(t);
        final svc = FileService.fromSession(session);
        _emitRootTree(t, {'tree': _rootNode(children: seedJson), 'seq': 5});
        await Future<void>.delayed(Duration.zero);

        Map<String, dynamic> entry(String name, bool asDir) =>
            asDir ? dir(name, children: []) : _file(name, name);

        for (var f = 0; f < 30; f++) {
          final existing = model.keys.toList();
          final removed = <String>[
            for (var k = rng.nextInt(4); k > 0 && existing.isNotEmpty; k--)
              existing[rng.nextInt(existing.length)],
          ];
          final added = <({String name, bool isDir})>[
            for (var k = rng.nextInt(5); k > 0; k--)
              (name: names[rng.nextInt(names.length)], isDir: rng.nextBool()),
          ];
          final modified = <({String name, bool isDir})>[
            for (var k = rng.nextInt(4); k > 0 && existing.isNotEmpty; k--)
              (name: existing[rng.nextInt(existing.length)], isDir: false),
          ];
          if (removed.isNotEmpty && rng.nextInt(3) == 0) {
            added.add((name: removed.first, isDir: rng.nextBool()));
          }
          if (added.isNotEmpty && rng.nextInt(3) == 0) {
            modified.add((name: added.first.name, isDir: rng.nextBool()));
          }

          emitUpdate(
            t,
            removed: removed,
            added: [for (final a in added) entry(a.name, a.isDir)],
            modified: [for (final m in modified) entry(m.name, m.isDir)],
          );
          await Future<void>.delayed(Duration.zero);

          final removedSet = removed.toSet();
          final frameNext = <String, ({bool isDir, bool loaded})>{};
          for (final u in [...added, ...modified]) {
            final prior = frameNext.containsKey(u.name)
                ? frameNext[u.name]
                : (removedSet.contains(u.name) ? null : model[u.name]);
            frameNext[u.name] = u.isDir
                ? (isDir: true, loaded: prior != null && prior.isDir && prior.loaded)
                : (isDir: false, loaded: true);
          }
          for (final r in removedSet) {
            model.remove(r);
          }
          model.addAll(frameNext);
          final expected = model.entries.toList()
            ..sort((a, b) {
              if (a.value.isDir != b.value.isDir) return a.value.isDir ? -1 : 1;
              final c = a.key.toLowerCase().compareTo(b.key.toLowerCase());
              // Case twins: lowercase first.
              return c != 0 ? c : b.key.compareTo(a.key);
            });
          expect(
            svc.currentState.root!.children.map(
              (c) => '${c.type.name}:${c.path}:${c.childrenLoaded}',
            ),
            [
              for (final e in expected)
                '${e.value.isDir ? 'directory' : 'file'}:${e.key}:${e.value.loaded}',
            ],
            reason: 'seed $seed frame $f',
          );
        }
        await svc.dispose();
        await session.close();
      }
    });

    test('a subscription past the cap keeps expanded directories ahead of shallower collapsed ones', () async {
      final t = FakeAgentTransport();
      final session = await _newSession(t);
      final svc = session.fileService;
      final subs = [for (var i = 0; i < 4; i++) 'd${pad(i)}/sub'];
      svc.applyPreferences(ProjectPreferences(expandedPaths: subs.toSet()));
      _emitRootTree(t, {
        'tree': _rootNode(
          children: [
            for (var i = 0; i < 520; i++)
              dir(
                'd${pad(i)}',
                children: [
                  if (i < subs.length) dir(subs[i], children: []),
                ],
              ),
          ],
        ),
        'seq': 5,
      });
      await Future<void>.delayed(const Duration(milliseconds: 250));

      final paths = (t.sent.lastWhere((m) => m['type'] == 'file:tree:subscribe')['paths'] as List)
          .cast<String>();
      expect(paths, hasLength(512));
      expect(paths.sublist(0, subs.length), unorderedEquals(subs));
      for (final p in paths.sublist(subs.length)) {
        expect(p.contains('/'), isFalse);
      }
      await session.close();
    });

    test('a chunked restore requests the shallowest directories first', () async {
      final t = FakeAgentTransport();
      final session = await _newSession(t);
      final svc = FileService.fromSession(session)
        ..activate()
        ..setTreeInterest('files-test', true);
      await Future<void>.delayed(Duration.zero);
      t.clearSent();

      final shallow = [for (var i = 0; i < 64; i++) 'd${pad(i)}'];
      final deep = [for (var i = 0; i < 6; i++) 'x/y$i'];
      svc.applyPreferences(
        ProjectPreferences(expandedPaths: <String>{...deep, ...shallow}),
      );
      await Future<void>.delayed(Duration.zero);

      final requests = t.sent
          .where((m) => m['type'] == 'file:tree:children:request')
          .toList();
      expect(requests, hasLength(2));
      expect(requests[0]['paths'] as List, unorderedEquals(shallow));
      expect(requests[1]['paths'] as List, unorderedEquals(deep));

      await svc.dispose();
      await session.close();
    });
  });

  group('resolveTerminalPath', () {
    Map<String, dynamic> request(FakeAgentTransport t) =>
        t.sent.singleWhere((m) => m['type'] == 'file:resolve-path');

    test('sends terminalId and base only when given', () async {
      final t = FakeAgentTransport();
      final session = await _newSession(t);
      final svc = session.fileService;

      unawaited(
        svc
            .resolveTerminalPath('src/a.ts', terminalId: 't1', base: 's')
            .then((_) {}, onError: (_) {}),
      );
      await _pump();
      final withBoth = request(t);
      expect(withBoth['path'], 'src/a.ts');
      expect(withBoth['terminalId'], 't1');
      expect(withBoth['base'], 's');

      t.clearSent();
      unawaited(
        svc.resolveTerminalPath('src/a.ts').then((_) {}, onError: (_) {}),
      );
      await _pump();
      final bare = request(t);
      expect(bare.containsKey('terminalId'), isFalse);
      expect(bare.containsKey('base'), isFalse);

      await session.close();
    });

    Future<FileResolvePathResultMessage> resolveWith(
      Map<String, dynamic> extra,
    ) async {
      final t = FakeAgentTransport();
      final session = await _newSession(t);
      final future = session.fileService.resolveTerminalPath('src/a.ts');
      await _pump();
      t.emit('file:resolve-path-result', {
        'projectId': 'p',
        'requestId': request(t)['requestId'],
        'relPath': null,
        'isDirectory': false,
        'externalImagePath': null,
        ...extra,
      });
      final result = await future;
      await session.close();
      return result;
    }

    test('parses exists as true, false, or null when absent', () async {
      expect((await resolveWith({'exists': true})).exists, isTrue);
      expect((await resolveWith({'exists': false})).exists, isFalse);
      expect((await resolveWith({})).exists, isNull);
    });

    test('a non-bool exists is null rather than a throw', () async {
      expect((await resolveWith({'exists': 'yes'})).exists, isNull);
      expect((await resolveWith({'exists': 1})).exists, isNull);
      expect((await resolveWith({'exists': null})).exists, isNull);
    });

    test('parses timedOut, defaulting to false when absent or malformed', () async {
      expect((await resolveWith({'timedOut': true})).timedOut, isTrue);
      expect((await resolveWith({'timedOut': false})).timedOut, isFalse);
      expect((await resolveWith({})).timedOut, isFalse);
      expect((await resolveWith({'timedOut': 'yes'})).timedOut, isFalse);
      expect((await resolveWith({'timedOut': 1})).timedOut, isFalse);
      expect((await resolveWith({'timedOut': null})).timedOut, isFalse);
    });

    test('a timed-out answer keeps its exists value unchanged', () async {
      final result = await resolveWith({'exists': false, 'timedOut': true});
      expect(result.exists, isFalse);
      expect(result.timedOut, isTrue);
    });
  });
  group('connection and answer kept apart', () {
    late FakeAgentTransport t;
    late ProjectSession session;
    late FileService svc;
    late List<OperationalNotice> feedback;

    setUp(() async {
      t = FakeAgentTransport();
      session = await _newSession(t);
      svc = FileService.fromSession(
        session,
        gitSyncTimeout: const Duration(milliseconds: 60),
        gitActionTimeout: const Duration(milliseconds: 60),
      );
      feedback = <OperationalNotice>[];
      svc.gitOpFeedback.listen(feedback.add);
    });

    tearDown(() async {
      await svc.dispose();
      await session.close();
    });

    Future<void> settle() => Future<void>.delayed(
      const Duration(milliseconds: 150),
    );

    test('a commit that cannot be sent says so and clears the flag', () async {
      t.forcedSendOutcome = SendOutcome.notConnected;

      expect(await svc.commit('msg'), isFalse);
      await settle();

      await Future<void>.delayed(Duration.zero);
      expect(feedback.single, (
        message: "Not sent — the machine isn't connected.",
        failed: true,
      ));
      expect(svc.currentState.git.committing, isFalse);
      expect(t.sent.where((m) => m['type'] == 'git:commit'), isEmpty);
    });

    test('a commit lost after it was sent reads as unconfirmed', () async {
      final result = svc.commit('msg');
      await Future<void>.delayed(Duration.zero);
      expect(t.sent.where((m) => m['type'] == 'git:commit'), hasLength(1));

      t.emitState(TransportState.disconnected);

      expect(await result, isFalse);
      await Future<void>.delayed(Duration.zero);
      expect(feedback.single, (
        message: 'Connection dropped before the machine confirmed the commit.',
        failed: true,
      ));
      expect(svc.currentState.git.committing, isFalse);
    });

    test('a commit nobody answers keeps the timed out copy', () async {
      expect(await svc.commit('msg'), isFalse);
      await Future<void>.delayed(Duration.zero);
      expect(feedback.single, (message: 'Commit timed out', failed: true));
    });

    test('a commit reuses the request id it was given', () async {
      unawaited(svc.commit('msg', requestId: 'again-1'));
      await Future<void>.delayed(Duration.zero);

      expect(
        t.sent.singleWhere((m) => m['type'] == 'git:commit')['requestId'],
        'again-1',
      );
    });

    test('a commit waits for the connection instead of failing at once', () async {
      t.setEstablished(false);

      final result = svc.commit('msg');
      await Future<void>.delayed(const Duration(milliseconds: 10));
      expect(t.sent.where((m) => m['type'] == 'git:commit'), isEmpty);
      expect(feedback, isEmpty);

      t.setEstablished(true);
      await Future<void>.delayed(Duration.zero);
      expect(t.sent.where((m) => m['type'] == 'git:commit'), hasLength(1));
      t.emit('git:commit-result', {'projectId': 'p', 'success': true});
      expect(await result, isTrue);
    });

    test('a push that cannot be sent clears the spinner with a notice', () async {
      t.forcedSendOutcome = SendOutcome.notConnected;

      svc.push();
      await settle();

      expect(svc.currentState.git.syncing, isNull);
      await Future<void>.delayed(Duration.zero);
      expect(feedback.single, (
        message: "Not sent — the machine isn't connected.",
        failed: true,
      ));
    });

    test('a pull lost after it was sent names the pull', () async {
      svc.pull();
      await Future<void>.delayed(Duration.zero);
      t.emitState(TransportState.disconnected);
      await Future<void>.delayed(Duration.zero);

      expect(svc.currentState.git.syncing, isNull);
      await Future<void>.delayed(Duration.zero);
      expect(feedback.single, (
        message: 'Connection dropped before the machine confirmed the pull.',
        failed: true,
      ));
    });

    test('an unanswered push keeps the timed out copy', () async {
      svc.push();
      await settle();

      await Future<void>.delayed(Duration.zero);
      expect(feedback.single, (message: 'Push timed out', failed: true));
    });

    test('a stage that cannot be sent never sends the commit', () async {
      t.forcedSendOutcome = SendOutcome.notConnected;

      expect(await svc.commitPaths(['a.dart'], 'msg'), isFalse);

      await Future<void>.delayed(Duration.zero);
      expect(feedback.single, (
        message: "Not sent — the machine isn't connected.",
        failed: true,
      ));
      expect(svc.currentState.git.committing, isFalse);
    });

    List<Map<String, dynamic>> sentReads(String type) =>
        t.sent.where((m) => m['type'] == type).toList();

    test('a diff refused while connected clears the spinner like a timeout', () async {
      t.forcedSendOutcome = SendOutcome.notConnected;

      svc.requestDiff('a.dart');
      expect(svc.currentState.git.diffLoading, isTrue);
      await settle();

      expect(svc.currentState.git.diffLoading, isFalse);
      expect(feedback, isEmpty);
    });

    test('a diff asked for while disconnected keeps loading and goes on reconnect', () async {
      t.setEstablishedQuietly(false);

      svc.requestDiff('a.dart');
      await settle();
      expect(svc.currentState.git.diffLoading, isTrue);
      expect(sentReads('git:diff'), isEmpty);

      t.setEstablishedQuietly(true);
      await Future<void>.delayed(Duration.zero);

      expect(sentReads('git:diff'), hasLength(1));
      expect(svc.currentState.git.diffLoading, isTrue);
    });

    test('a parked diff is sent once when a stream reset also re-sends it', () async {
      t.setEstablishedQuietly(false);
      svc.requestDiff('a.dart');
      await settle();

      // The relay path marks the session up and re-sends in one turn.
      t.setEstablishedQuietly(true);
      svc.reissueAfterStreamReset();
      await Future<void>.delayed(Duration.zero);
      await Future<void>.delayed(Duration.zero);

      expect(sentReads('git:diff'), hasLength(1));
    });

    test('a closed diff is not re-sent on reconnect', () async {
      t.setEstablishedQuietly(false);
      svc.requestDiff('a.dart');
      await settle();
      svc.clearDiff();

      t.setEstablishedQuietly(true);
      await Future<void>.delayed(Duration.zero);

      expect(sentReads('git:diff'), isEmpty);
    });

    test('history refused while connected shows the timeout error', () async {
      t.forcedSendOutcome = SendOutcome.notConnected;

      svc.loadHistory();
      await settle();

      final history = svc.currentState.git.history;
      expect(history.loadingMore, isFalse);
      expect(history.error, contains('timed out'));
    });

    test('history asked for while disconnected keeps loading, then loads', () async {
      t.setEstablishedQuietly(false);

      svc.loadHistory();
      await settle();

      var history = svc.currentState.git.history;
      expect(history.initialLoad, isTrue);
      expect(history.loadingMore, isTrue);
      expect(history.error, isNull);
      expect(sentReads('git:log'), isEmpty);

      t.setEstablishedQuietly(true);
      await Future<void>.delayed(Duration.zero);

      expect(sentReads('git:log').single['skip'], 0);
      history = svc.currentState.git.history;
      expect(history.initialLoad, isTrue);
      expect(history.error, isNull);
    });

    test('history lost after it was sent loads again on reconnect', () async {
      svc.loadHistory();
      await Future<void>.delayed(Duration.zero);
      expect(sentReads('git:log'), hasLength(1));

      t.emitState(TransportState.disconnected);
      await Future<void>.delayed(Duration.zero);
      expect(svc.currentState.git.history.error, isNull);
      expect(svc.currentState.git.history.initialLoad, isTrue);

      t.emitState(TransportState.connected);
      await Future<void>.delayed(Duration.zero);

      expect(sentReads('git:log'), hasLength(2));
    });

    test('history nobody answers keeps the timeout error', () async {
      svc.loadHistory();
      await settle();

      expect(svc.currentState.git.history.error, contains('timed out'));
    });

    test('a commit file list refused while connected shows its error', () async {
      t.forcedSendOutcome = SendOutcome.notConnected;

      svc.toggleCommitExpanded('abc');
      await settle();

      final history = svc.currentState.git.history;
      expect(history.filesLoadingShas, isEmpty);
      expect(history.filesErrorBySha['abc'], contains('timed out'));
    });

    test('a commit file list asked for while disconnected loads on reconnect', () async {
      t.setEstablishedQuietly(false);

      svc.toggleCommitExpanded('abc');
      await settle();

      var history = svc.currentState.git.history;
      expect(history.filesLoadingShas, {'abc'});
      expect(history.filesErrorBySha, isEmpty);
      expect(sentReads('git:commit-files'), isEmpty);

      t.setEstablishedQuietly(true);
      await Future<void>.delayed(Duration.zero);

      expect(sentReads('git:commit-files').single['sha'], 'abc');
      history = svc.currentState.git.history;
      expect(history.filesLoadingShas, {'abc'});
    });

    test('a commit diff refused while connected clears the spinner', () async {
      t.forcedSendOutcome = SendOutcome.notConnected;

      svc.requestCommitDiff('abc', 'a.dart');
      await settle();

      expect(svc.currentState.git.diffLoading, isFalse);
      expect(feedback, isEmpty);
    });

    test('a commit diff asked for while disconnected goes on reconnect', () async {
      t.setEstablishedQuietly(false);

      svc.requestCommitDiff('abc', 'a.dart');
      await settle();
      expect(svc.currentState.git.diffLoading, isTrue);

      t.setEstablishedQuietly(true);
      await Future<void>.delayed(Duration.zero);

      final sent = sentReads('git:commit-diff').single;
      expect(sent['sha'], 'abc');
      expect(sent['path'], 'a.dart');
    });

    test('resolveTerminalPath fails at once when not connected', () async {
      t.forcedSendOutcome = SendOutcome.notConnected;

      await expectLater(
        svc.resolveTerminalPath('a.ts'),
        throwsA(isA<NotConnectedException>()),
      );
    });

    test('find fails at once when not connected', () async {
      t.forcedSendOutcome = SendOutcome.notConnected;

      await expectLater(
        svc.find('x', includeIgnored: false),
        throwsA(isA<NotConnectedException>()),
      );
    });
  });
}
