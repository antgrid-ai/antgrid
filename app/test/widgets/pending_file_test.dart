import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:antgrid/widgets/clipboard_image.dart';
import 'package:antgrid/widgets/pending_file.dart';
import 'package:file_selector/file_selector.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('readPendingFile', () {
    test('under the limit yields the bytes', () async {
      final file = await readPendingFile(
        reportedName: 'notes.txt',
        declaredSize: 3,
        stream: () => Stream.value([1, 2, 3]),
        limit: 10,
      );
      expect(file.name, 'notes.txt');
      expect(file.size, 3);
      expect(file.bytes, Uint8List.fromList([1, 2, 3]));
    });

    test('over the declared limit keeps the size and never reads', () async {
      var listened = false;
      final file = await readPendingFile(
        reportedName: 'big.bin',
        declaredSize: 50,
        stream: () {
          listened = true;
          return const Stream.empty();
        },
        limit: 10,
      );
      expect(file.bytes, isNull);
      expect(file.size, 50);
      expect(listened, isFalse);
    });

    test('a stream that overruns stops and reports the bytes seen', () async {
      var pulled = 0;
      Stream<List<int>> chunks() async* {
        for (var i = 0; i < 5; i++) {
          pulled++;
          yield List.filled(4, 0);
        }
      }

      final file = await readPendingFile(
        reportedName: 'grows.bin',
        declaredSize: null,
        stream: chunks,
        limit: 10,
      );
      expect(file.bytes, isNull);
      expect(file.size, 12);
      expect(pulled, 3);
    });
  });

  group('pickPendingFiles', () {
    test('reads every picked file and flags the oversized one', () async {
      final picked = await pickPendingFiles(
        openFiles: () async => [
          XFile.fromData(Uint8List.fromList([1, 2]), name: 'a.txt', path: 'a.txt'),
          XFile.fromData(Uint8List(20), name: 'b.bin', path: 'b.bin'),
        ],
        limit: 10,
      );
      expect(picked.map((f) => f.name), ['a.txt', 'b.bin']);
      expect(picked[0].bytes, isNotNull);
      expect(picked[1].bytes, isNull);
      expect(picked[1].size, 20);
    });
  });

  group('readClipboardPendingFiles', () {
    test('a clipboard image is named Pasted image.png', () async {
      final files = await readClipboardPendingFiles(
        readFiles: () async => const [],
        readImage: () async => ClipboardImage(
          fileName: 'pasted-20260101-000000.png',
          mimeType: 'image/png',
          bytes: Uint8List.fromList([1, 2, 3]),
        ),
      );
      expect(files, hasLength(1));
      expect(files.single.name, 'Pasted image.png');
      expect(files.single.mimeType, 'image/png');
    });

    test('stops reading at maxFiles', () async {
      final dir = Directory.systemTemp.createTempSync('clip_cap');
      addTearDown(() => dir.deleteSync(recursive: true));
      final uris = <Uri>[];
      for (var i = 0; i < 5; i++) {
        final f = File('${dir.path}${Platform.pathSeparator}f$i.txt')
          ..writeAsBytesSync([i]);
        uris.add(f.uri);
      }
      final files = await readClipboardPendingFiles(
        readFiles: () async => uris,
        maxFiles: 2,
      );
      expect(files.map((f) => f.name), ['f0.txt', 'f1.txt']);
    });

    test('nothing on the clipboard yields nothing', () async {
      expect(
        await readClipboardPendingFiles(
          readFiles: () async => const [],
          readImage: () async => null,
        ),
        isEmpty,
      );
    });
  });
}
