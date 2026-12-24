import 'dart:async';

import 'package:antgrid/lead/lead_ui_api.dart';
import 'package:antgrid/models/lead_state.dart';
import 'package:antgrid/providers/lead_done.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../lead/lead_fixtures.dart';

final _frame = NotifierProvider<LeadTestFrame, LeadStateModel?>(
  LeadTestFrame.new,
);

/// A bridge holding [ids], newest first.
class _Bridge {
  _Bridge(int n) : ids = [for (var i = n; i > 0; i--) i];

  List<int> ids;
  bool fail = false;
  Completer<void>? gate;
  final sent = <Map<String, Object?>>[];

  Future<LeadOutcome> call(Map<String, Object?> action) async {
    sent.add(action);
    await gate?.future;
    if (fail) return const LeadUnreachable();
    return leadDonePageReply([
      for (final i in ids) leadDoneRecordJson('$i', closedAt: 1000 + i),
    ], action);
  }
}

void main() {
  late _Bridge bridge;
  late ProviderContainer c;

  void frame(int? count, {String project = 'p'}) =>
      c.read(_frame.notifier).set(
        LeadStateModel.fromJson({
          ...leadStateFrame(const []),
          'projectId': project,
          'doneCount': ?count,
        }),
      );

  setUp(() {
    bridge = _Bridge(45);
    c = ProviderContainer(
      overrides: [
        focusedLeadStateProvider.overrideWith((ref) => ref.watch(_frame)),
        leadRequestFnProvider.overrideWithValue(bridge.call),
      ],
    );
    addTearDown(c.dispose);
  });

  Future<void> settle() => Future<void>.delayed(Duration.zero);
  LeadDoneLog log() => c.read(leadDoneLogProvider);
  List<int> ids() => [for (final r in log().rows) int.parse(r.id)];
  Future<void> watch() async {
    c.listen(leadDoneLogProvider, (_, _) {});
    await settle();
  }

  test('nothing is asked until it is watched, then pages of 20', () async {
    frame(45);
    await settle();
    expect(bridge.sent, isEmpty);
    await watch();
    expect(bridge.sent.single, {'kind': 'list_done', 'offset': 0, 'limit': 20});
    expect((log().rows.length, log().total, log().nextCount), (20, 45, 20));

    await c.read(leadDoneLogProvider.notifier).loadMore();
    expect(bridge.sent.last['offset'], 20);
    expect(log().nextCount, 5);
    await c.read(leadDoneLogProvider.notifier).loadMore();
    expect(ids(), [for (var i = 45; i > 0; i--) i]);
    expect(log().nextCount, 0);

    final asked = bridge.sent.length;
    await c.read(leadDoneLogProvider.notifier).loadMore();
    expect(bridge.sent, hasLength(asked));
  });

  test('a task that closes joins the top, and no row shows twice', () async {
    frame(45);
    await watch();
    bridge.ids = [46, ...bridge.ids];
    // The offset now lands one row early, on a row already shown.
    await c.read(leadDoneLogProvider.notifier).loadMore();
    expect(ids().toSet(), hasLength(ids().length));

    frame(46);
    await settle();
    expect(ids().first, 46);
    expect(ids().toSet(), hasLength(ids().length));
    expect(ids(), hasLength(40));
  });

  test('the same count in a new frame asks nothing', () async {
    frame(45);
    await watch();
    frame(45);
    await settle();
    expect(bridge.sent, hasLength(1));
  });

  test('a refresh that skipped past the loaded rows leaves no gap', () async {
    frame(45);
    await watch();
    bridge.ids = [for (var i = 80; i > 0; i--) i];
    frame(80);
    await settle();
    expect(ids(), [for (var i = 80; i > 60; i--) i]);
    await c.read(leadDoneLogProvider.notifier).loadMore();
    expect(ids(), [for (var i = 80; i > 40; i--) i]);
  });

  test('a count that changes mid-read is read again', () async {
    frame(45);
    bridge.gate = Completer();
    await watch();
    expect(log().loading, isTrue);
    bridge.gate!.complete();
    bridge.gate = null;
    bridge.ids = [46, ...bridge.ids];
    frame(46);
    await settle();
    await settle();
    expect(bridge.sent, hasLength(2));
    expect(ids().first, 46);
  });

  test('a failure keeps the rows and retry repeats that page', () async {
    frame(45);
    await watch();
    bridge.fail = true;
    await c.read(leadDoneLogProvider.notifier).loadMore();
    expect((log().failed, log().loading, log().rows.length), (true, false, 20));
    bridge.fail = false;
    await c.read(leadDoneLogProvider.notifier).retry();
    expect(bridge.sent.last['offset'], 20);
    expect((log().failed, log().rows.length), (false, 40));
  });

  test('an older bridge is never asked', () async {
    frame(null);
    await watch();
    expect(bridge.sent, isEmpty);
    expect((log().loading, log().nextCount), (false, 0));
  });

  test('a project switch drops the other project\'s rows', () async {
    frame(45);
    await watch();
    bridge.ids = [3, 2, 1];
    frame(3, project: 'q');
    expect(log().rows, isEmpty);
    await settle();
    expect(ids(), [3, 2, 1]);
  });

  test('a closed task is looked up by id, loading first', () async {
    frame(45);
    final sub = c.listen(leadDoneRecordProvider('30'), (_, _) {});
    final missing = c.listen(leadDoneRecordProvider('nope'), (_, _) {});
    expect(sub.read().isLoading, isTrue);
    await settle();
    expect(sub.read().value!.id, '30');
    expect(missing.read().hasValue, isTrue);
    expect(missing.read().value, isNull);
  });

  test('a lookup that could not be read is an error, not "not found"', () async {
    bridge.fail = true;
    frame(45);
    final sub = c.listen(leadDoneRecordProvider('30'), (_, _) {});
    await settle();
    expect(sub.read().hasError, isTrue);
  });
}
