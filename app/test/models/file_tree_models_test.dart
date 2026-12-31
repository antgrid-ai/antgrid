import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:antgrid/models/file_tree_models.dart';

void main() {
  group('FileNode.fromJson', () {
    test('parses a flat file node', () {
      final json = {
        'name': 'foo.ts',
        'path': 'src/foo.ts',
        'type': 'file',
        'size': 123,
        'extension': '.ts',
      };
      final node = FileNode.fromJson(json);
      expect(node, isNotNull);
      expect(node!.name, 'foo.ts');
      expect(node.path, 'src/foo.ts');
      expect(node.type, FileNodeType.file);
      expect(node.size, 123);
      expect(node.extension, '.ts');
      expect(node.children, isEmpty);
    });

    test('parses a directory with children recursively', () {
      final json = {
        'name': 'src',
        'path': 'src',
        'type': 'directory',
        'children': [
          {
            'name': 'utils',
            'path': 'src/utils',
            'type': 'directory',
            'children': [
              {
                'name': 'helper.ts',
                'path': 'src/utils/helper.ts',
                'type': 'file',
                'size': 50,
              },
            ],
          },
          {
            'name': 'index.ts',
            'path': 'src/index.ts',
            'type': 'file',
            'size': 100,
          },
        ],
      };
      final node = FileNode.fromJson(json);
      expect(node, isNotNull);
      expect(node!.type, FileNodeType.directory);
      expect(node.children, hasLength(2));
      // directories first
      expect(node.children[0].name, 'utils');
      expect(node.children[0].type, FileNodeType.directory);
      expect(node.children[0].children, hasLength(1));
      expect(node.children[0].children[0].name, 'helper.ts');
      // then files
      expect(node.children[1].name, 'index.ts');
    });

    test('returns null for invalid JSON (missing name)', () {
      final json = {'path': 'src/foo.ts', 'type': 'file'};
      expect(FileNode.fromJson(json), isNull);
    });

    test('returns null for invalid JSON (missing path)', () {
      final json = {'name': 'foo.ts', 'type': 'file'};
      expect(FileNode.fromJson(json), isNull);
    });

    test('returns null for invalid JSON (missing type)', () {
      final json = {'name': 'foo.ts', 'path': 'src/foo.ts'};
      expect(FileNode.fromJson(json), isNull);
    });

    test('returns null for invalid type string', () {
      final json = {'name': 'foo.ts', 'path': 'src/foo.ts', 'type': 'symlink'};
      expect(FileNode.fromJson(json), isNull);
    });

    test('a file always reads childrenLoaded true, regardless of the wire', () {
      final node = FileNode.fromJson({
        'name': 'foo.ts',
        'path': 'src/foo.ts',
        'type': 'file',
      });
      expect(node, isNotNull);
      expect(node!.childrenLoaded, isTrue);
    });

    test(
      'a directory whose json carried a children list reads childrenLoaded true, even when empty',
      () {
        final node = FileNode.fromJson({
          'name': 'empty',
          'path': 'empty',
          'type': 'directory',
          'children': <Map<String, dynamic>>[],
        });
        expect(node, isNotNull);
        expect(node!.childrenLoaded, isTrue);
        expect(node.children, isEmpty);
      },
    );

    test(
      'a directory whose json carried no children key reads childrenLoaded false',
      () {
        // Depth-1 listing shape: a subdirectory named as an entry but not
        // itself recursed into.
        final node = FileNode.fromJson({
          'name': 'unexpanded',
          'path': 'unexpanded',
          'type': 'directory',
        });
        expect(node, isNotNull);
        expect(node!.childrenLoaded, isFalse);
        expect(node.children, isEmpty);
      },
    );

    test('childrenLoading is never read from the wire', () {
      final node = FileNode.fromJson({
        'name': 'foo.ts',
        'path': 'src/foo.ts',
        'type': 'file',
        'childrenLoading': true,
      });
      expect(node, isNotNull);
      expect(node!.childrenLoading, isFalse);
    });

    test('reads the ignored flag', () {
      final node = FileNode.fromJson({
        'name': 'dist',
        'path': 'dist',
        'type': 'directory',
        'ignored': true,
      });
      expect(node, isNotNull);
      expect(node!.ignored, isTrue);
    });

    test('ignored defaults to false when absent', () {
      final node = FileNode.fromJson({
        'name': 'src',
        'path': 'src',
        'type': 'directory',
      });
      expect(node, isNotNull);
      expect(node!.ignored, isFalse);
    });

    test('sorts children: directories first, then alphabetical by name', () {
      final json = {
        'name': 'root',
        'path': '',
        'type': 'directory',
        'children': [
          {'name': 'zebra.ts', 'path': 'zebra.ts', 'type': 'file'},
          {'name': 'alpha', 'path': 'alpha', 'type': 'directory'},
          {'name': 'beta.ts', 'path': 'beta.ts', 'type': 'file'},
          {'name': 'omega', 'path': 'omega', 'type': 'directory'},
        ],
      };
      final node = FileNode.fromJson(json);
      expect(node, isNotNull);
      // Directories first (alpha, omega), then files (beta.ts, zebra.ts)
      expect(node!.children.map((c) => c.name).toList(), [
        'alpha',
        'omega',
        'beta.ts',
        'zebra.ts',
      ]);
    });
  });

  group('sortFileNodes and applyChildrenDelta', () {
    test('names equal ignoring case sort lowercase first whatever order they arrive in', () {
      List<Map<String, dynamic>> twins(List<String> names) => [
        for (final n in names) {'name': n, 'path': n, 'type': 'file'},
      ];
      List<String> childNames(List<String> names) => FileNode.fromJson({
        'name': 'root',
        'path': '',
        'type': 'directory',
        'children': twins(names),
      })!.children.map((c) => c.name).toList();
      expect(childNames(['README.md', 'readme.md']), ['readme.md', 'README.md']);
      expect(childNames(['readme.md', 'README.md']), ['readme.md', 'README.md']);

      final nodes = <FileNode>[
        for (var i = 0; i < 34; i++)
          FileNode(
            name: 'n${i.toString().padLeft(2, '0')}.txt',
            path: 'n${i.toString().padLeft(2, '0')}.txt',
            type: FileNodeType.file,
          ),
        for (final n in ['Alpha', 'alpha'])
          FileNode(name: n, path: n, type: FileNodeType.directory),
        for (final n in ['README.md', 'readme.md', 'Readme.md', 'ReadMe.md'])
          FileNode(name: n, path: n, type: FileNodeType.file),
      ];
      List<String>? first;
      for (final seed in [1, 2, 3, 4, 5]) {
        final shuffled = [...nodes]..shuffle(Random(seed));
        final paths = sortFileNodes(shuffled).map((c) => c.path).toList();
        first ??= paths;
        expect(paths, first);
      }
      expect(first!.take(2), ['alpha', 'Alpha']);
      expect(first.indexOf('readme.md'), lessThan(first.indexOf('README.md')));
      expect(first.indexOf('readme.md'), lessThan(first.indexOf('Readme.md')));
    });

    test('applyChildrenDelta reconciles each upsert against the entry it replaces', () {
      FileNode file(String p, {int? size}) =>
          FileNode(name: p, path: p, type: FileNodeType.file, size: size);
      final children = [file('a'), file('b'), file('c')];
      final calls = <(String, FileNode?)>[];
      FileNode record(FileNode incoming, FileNode? prior) {
        calls.add((incoming.path, prior));
        return FileNode(
          name: incoming.name,
          path: incoming.path,
          type: incoming.type,
          size: (prior?.size ?? 0) + 1,
        );
      }

      final result = applyChildrenDelta(
        children,
        removed: {'a', 'zzz'},
        upserts: [file('a'), file('b'), file('b'), file('x')],
        reconcile: record,
      );
      expect(calls[0], ('a', null));
      expect(calls[1].$1, 'b');
      expect(identical(calls[1].$2, children[1]), isTrue);
      expect(calls[2].$1, 'b');
      expect(calls[2].$2!.size, 1);
      expect(calls[3], ('x', null));
      expect(result.map((c) => c.path), ['a', 'b', 'c', 'x']);
      expect(result.where((c) => c.path == 'b'), hasLength(1));
      expect(result.firstWhere((c) => c.path == 'b').size, 2);

      final untouched = applyChildrenDelta(
        children,
        removed: {'nope'},
        upserts: const [],
        reconcile: record,
      );
      expect(untouched.map((c) => c.path), ['a', 'b', 'c']);

      final retyped = applyChildrenDelta(
        children,
        removed: {},
        upserts: [
          const FileNode(name: 'c', path: 'c', type: FileNodeType.directory),
        ],
        reconcile: (incoming, prior) => incoming,
      );
      expect(retyped.map((c) => c.path), ['c', 'a', 'b']);
    });
  });

  group('FileTreeState', () {
    test('copyWith preserves expandedPaths when updating root', () {
      final root = FileNode.fromJson({
        'name': 'root',
        'path': '',
        'type': 'directory',
      })!;
      const state = FileTreeState(expandedPaths: {'src', 'lib'});
      final newState = state.copyWith(root: root);
      expect(newState.root, isNotNull);
      expect(newState.expandedPaths, {'src', 'lib'});
    });

    test('copyWith can update individual fields', () {
      const state = FileTreeState();
      final updated = state.copyWith(
        files: state.files.copyWith(
          isLoading: true,
          selectedFilePath: 'foo.ts',
        ),
        projectId: 'proj-1',
      );
      expect(updated.files.isLoading, isTrue);
      expect(updated.files.selectedFilePath, 'foo.ts');
      expect(updated.projectId, 'proj-1');
    });
  });

}
