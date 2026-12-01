import 'package:flutter/foundation.dart';
import 'package:super_clipboard/super_clipboard.dart' show DataReader;
import 'package:super_drag_and_drop/super_drag_and_drop.dart';

/// A drag session carrying one file, the only thing `TerminalDropTarget`
/// inspects. A native drag cannot be synthesized under `flutter_test`, but the
/// region's own callbacks are plain functions on the widget, which is where
/// the accept/refuse decision lives.
class FakeDropSession extends DropSession {
  @override
  final List<DropItem> items = [FakeDropItem()];

  @override
  final Listenable onDisposed = Listenable.merge(const <Listenable?>[]);

  @override
  Set<DropOperation> get allowedOperations => const {DropOperation.copy};
}

class FakeDropItem extends DropItem {
  @override
  bool canProvide(DataFormat f) => f == Formats.fileUri;

  @override
  DataReader? get dataReader => null;

  @override
  Object? get localData => null;

  @override
  List<PlatformFormat> get platformFormats => const [];
}
