import 'dart:async';
import 'dart:typed_data';

import 'package:antgrid/design/ab_carbon.dart';
import 'package:antgrid/design/ab_theme.dart';
import 'package:antgrid/widgets/dashed_rule.dart';
import 'package:antgrid/widgets/new_session/composer_drop_zone.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/fake_drop_session.dart';
import 'package:super_clipboard/super_clipboard.dart' show AsyncValueChanged, DataReader, DataReaderFile;
import 'package:super_drag_and_drop/super_drag_and_drop.dart';
import 'package:super_native_extensions/raw_clipboard.dart' show ReadProgress;
import 'package:antgrid/widgets/pending_file.dart';

Widget _host(Widget child) => MaterialApp(
  theme: buildAbTheme(),
  home: Scaffold(body: AbCarbonScope(child: child)),
);

void main() {
  testWidgets('overlay shows the drop copy and the hint', (tester) async {
    await tester.pumpWidget(
      _host(const SizedBox(width: 300, height: 200, child: ComposerDropOverlay(hint: 'Copied to the project'))),
    );
    expect(find.text('Drop to attach'), findsOneWidget);
    expect(find.text('Copied to the project'), findsOneWidget);
    expect(find.byType(DashedOutline), findsOneWidget);
  });

  testWidgets('mobile returns the child without a drop region', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    try {
      await tester.pumpWidget(
        _host(
          ComposerDropZone(
            enabled: true,
            hint: 'h',
            onFiles: (_) {},
            child: const Text('inner'),
          ),
        ),
      );
      expect(find.text('inner'), findsOneWidget);
      expect(find.byType(DropRegion), findsNothing);
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });

  testWidgets('toggling enabled keeps the child mounted', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.windows;
    Widget zone(bool enabled) => _host(
      ComposerDropZone(
        enabled: enabled,
        hint: 'h',
        onFiles: (_) {},
        child: const _Counter(),
      ),
    );
    try {
      await tester.pumpWidget(zone(true));
      await tester.tap(find.byType(_Counter));
      await tester.pump();
      expect(find.text('1'), findsOneWidget);

      await tester.pumpWidget(zone(false));
      expect(find.byType(DropRegion), findsOneWidget);
      expect(find.text('1'), findsOneWidget);
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
  });

  group('drop callbacks', () {
    Future<DropRegion> pump(
      WidgetTester tester, {
      required bool enabled,
      required void Function(List<PendingFile>) onFiles,
      int Function()? maxFiles,
    }) async {
      await tester.pumpWidget(
        _host(
          ComposerDropZone(
            enabled: enabled,
            hint: 'h',
            onFiles: onFiles,
            maxFiles: maxFiles,
            child: const SizedBox(width: 100, height: 100),
          ),
        ),
      );
      return tester.widget<DropRegion>(find.byType(DropRegion));
    }

    DropOverEvent over(DropSession session) => DropOverEvent(
      session: session,
      position: DropPosition(local: Offset.zero, global: Offset.zero),
    );

    PerformDropEvent perform(DropSession session) => PerformDropEvent(
      session: session,
      position: DropPosition(local: Offset.zero, global: Offset.zero),
      acceptedOperation: DropOperation.copy,
    );

    testWidgets('copies a file drag only while enabled', (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      try {
        final enabled = await pump(tester, enabled: true, onFiles: (_) {});
        expect(
          await enabled.onDropOver!(over(FakeDropSession())),
          DropOperation.copy,
        );
        final disabled = await pump(tester, enabled: false, onFiles: (_) {});
        expect(
          await disabled.onDropOver!(over(FakeDropSession())),
          DropOperation.none,
        );
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    });

    testWidgets('refuses a drag with nothing attachable', (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      try {
        final region = await pump(tester, enabled: true, onFiles: (_) {});
        final session = _SessionOf([_TextItem()]);
        expect(await region.onDropOver!(over(session)), DropOperation.none);
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    });

    testWidgets('a drop while disabled never reaches onFiles', (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      try {
        final calls = <List<PendingFile>>[];
        final region = await pump(tester, enabled: false, onFiles: calls.add);
        final reader = _CountingReader();
        await region.onPerformDrop!(perform(_SessionOf([_ReaderItem(reader)])));
        await tester.pump();
        expect(reader.reads, 0);
        expect(calls, isEmpty);
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    });

    testWidgets('an enabled drop delivers the files to onFiles', (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      try {
        final calls = <List<PendingFile>>[];
        final region = await pump(tester, enabled: true, onFiles: calls.add);
        await region.onPerformDrop!(
          perform(_SessionOf([_ReaderItem(_CountingReader())])),
        );
        await tester.runAsync(() => Future<void>.delayed(Duration.zero));
        await tester.pump();
        expect(calls, hasLength(1));
        expect(calls.single.single.name, 'a.bin');
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    });

    testWidgets('a drop reads no more files than maxFiles', (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      try {
        final readers = [for (var i = 0; i < 6; i++) _CountingReader()];
        final calls = <List<PendingFile>>[];
        final region = await pump(
          tester,
          enabled: true,
          onFiles: calls.add,
          maxFiles: () => 3,
        );
        await region.onPerformDrop!(
          perform(_SessionOf([for (final r in readers) _ReaderItem(r)])),
        );
        await tester.runAsync(() => Future<void>.delayed(Duration.zero));
        await tester.pump();
        expect(readers.map((r) => r.reads), [1, 1, 1, 0, 0, 0]);
        expect(calls.single, hasLength(3));
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    });
  });
}

class _Counter extends StatefulWidget {
  const _Counter();

  @override
  State<_Counter> createState() => _CounterState();
}

class _CounterState extends State<_Counter> {
  int _n = 0;

  @override
  Widget build(BuildContext context) => GestureDetector(
    onTap: () => setState(() => _n++),
    child: Text('$_n'),
  );
}

class _SessionOf extends FakeDropSession {
  _SessionOf(this._items);

  final List<DropItem> _items;

  @override
  List<DropItem> get items => _items;
}

class _TextItem extends FakeDropItem {
  @override
  bool canProvide(DataFormat f) => f == Formats.plainText;
}

class _ReaderItem extends FakeDropItem {
  _ReaderItem(this._reader);

  final DataReader _reader;

  @override
  DataReader? get dataReader => _reader;
}

class _CountingReader implements DataReader {
  int reads = 0;

  @override
  bool canProvide(DataFormat f) => f == Formats.fileUri;

  @override
  ReadProgress? getFile(
    FileFormat? format,
    AsyncValueChanged<DataReaderFile> onFile, {
    ValueChanged<Object>? onError,
    bool allowVirtualFiles = true,
    bool synthesizeFilesFromURIs = true,
  }) {
    reads++;
    scheduleMicrotask(() => onFile(_File()));
    return _Progress();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Progress implements ReadProgress {
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _File implements DataReaderFile {
  @override
  String? get fileName => 'a.bin';

  @override
  int? get fileSize => 2;

  @override
  Stream<Uint8List> getStream() => Stream.value(Uint8List.fromList([1, 2]));

  @override
  void close() {}

  @override
  Future<Uint8List> readAll() async => Uint8List.fromList([1, 2]);
}
