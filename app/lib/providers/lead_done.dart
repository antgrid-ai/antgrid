import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../lead/lead_ui_api.dart';
import '../models/lead_state.dart';
import '../services/lead_service.dart' show LeadActionKind;

/// Rows one "Show more" adds.
const int kLeadDonePageSize = 20;

/// The most rows the bridge answers in one page (`DONE_PAGE_MAX`).
const int kLeadDonePageMax = 50;

/// The focused project's closed tasks, as far as they are loaded.
@immutable
class LeadDoneLog {
  const LeadDoneLog({
    this.rows = const [],
    this.total = 0,
    this.loading = false,
    this.failed = false,
  });

  /// Newest first, each task once.
  final List<LeadDoneRecord> rows;

  /// Rows in the bridge's record.
  final int total;
  final bool loading;

  /// The last read failed; [LeadDoneLogController.retry] repeats it. Rows that
  /// did load stay.
  final bool failed;

  /// Rows the next [LeadDoneLogController.loadMore] adds; 0 at the end.
  int get nextCount =>
      (total - rows.length).clamp(0, kLeadDonePageSize);

  LeadDoneRecord? byId(String id) {
    for (final r in rows) {
      if (r.id == id) return r;
    }
    return null;
  }
}

/// Watching this loads the first page, so watch it only where the rows show.
final leadDoneLogProvider =
    NotifierProvider.autoDispose<LeadDoneLogController, LeadDoneLog>(
      LeadDoneLogController.new,
    );

enum _Read { refresh, more }

class LeadDoneLogController extends Notifier<LeadDoneLog> {
  String? _project;
  bool _busy = false;
  bool _refreshAgain = false;
  _Read _last = _Read.refresh;

  @override
  LeadDoneLog build() {
    // Listened to, not watched: a rebuild would drop the pages already loaded
    // every time a task closes.
    ref.listen(
      focusedLeadStateProvider.select(
        (s) => (project: s?.projectId, count: s?.doneCount),
      ),
      (_, next) {
        // A reconnect briefly has no state; what is loaded stays on screen.
        if (next.project == null) return;
        if (next.project != _project) {
          _project = next.project;
          state = LeadDoneLog(loading: next.count != null);
        }
        if (next.count != null) unawaited(_run(_Read.refresh));
      },
    );
    final s = ref.read(focusedLeadStateProvider);
    _project = s?.projectId;
    if (s != null && s.doneCount == null) return const LeadDoneLog();
    if (s != null) scheduleMicrotask(() => unawaited(_run(_Read.refresh)));
    return const LeadDoneLog(loading: true);
  }

  Future<void> loadMore() =>
      state.nextCount == 0 ? Future.value() : _run(_Read.more);

  Future<void> retry() => _run(_last);

  /// A copy of [taskId] was removed and [left] remain. Set here as well as read
  /// again: a refresh reads only the newest rows, and this one can be older.
  Future<void> copyRemoved(String taskId, {int? left}) {
    if (left != null) {
      state = LeadDoneLog(
        rows: List.unmodifiable([
          for (final r in state.rows)
            r.id == taskId ? r.withCopiesKept(left) : r,
        ]),
        total: state.total,
        loading: state.loading,
        failed: state.failed,
      );
    }
    return _run(_Read.refresh);
  }

  Future<void> _run(_Read read) async {
    if (!ref.mounted) return;
    if (_busy) {
      if (read == _Read.refresh) _refreshAgain = true;
      return;
    }
    _busy = true;
    _last = read;
    final project = _project;
    final before = state;
    state = LeadDoneLog(rows: before.rows, total: before.total, loading: true);
    final page = await _read(
      offset: read == _Read.more ? before.rows.length : 0,
      limit: read == _Read.more
          ? kLeadDonePageSize
          : before.rows.length.clamp(kLeadDonePageSize, kLeadDonePageMax),
    );
    _busy = false;
    if (!ref.mounted) return;
    final again = _refreshAgain;
    _refreshAgain = false;
    if (project != _project) return _run(_Read.refresh);
    // Not `before`: a row can change while the read is out.
    final rows = state.rows;
    state = page == null
        ? LeadDoneLog(rows: rows, total: before.total, failed: true)
        : _merge(rows, page, read);
    if (again) await _run(_Read.refresh);
  }

  Future<LeadDonePage?> _read({required int offset, required int limit}) async {
    final request = ref.read(leadRequestFnProvider);
    if (request == null) return null;
    try {
      final outcome = await request({
        'kind': LeadActionKind.listDone,
        'offset': offset,
        'limit': limit,
      });
      return outcome is LeadOk
          ? LeadDonePage.fromJson(Map<String, dynamic>.from(outcome.result))
          : null;
    } catch (_) {
      return null;
    }
  }

  static LeadDoneLog _merge(
    List<LeadDoneRecord> loaded,
    LeadDonePage page,
    _Read read,
  ) {
    final fresh = {for (final r in page.rows) r.id};
    // Offsets count from the newest row. A refreshed first page that shares no
    // row with what was loaded leaves a gap between them, which no later offset
    // would fill, so the older rows go and load again.
    final gap =
        read == _Read.refresh && !loaded.any((r) => fresh.contains(r.id));
    final rows = [
      ...page.rows,
      if (!gap)
        for (final r in loaded)
          if (!fresh.contains(r.id)) r,
    ]..sort((a, b) => b.closedAt.compareTo(a.closedAt));
    // An empty page is the end, whatever the count says; without this "Show
    // more" would stay and add nothing.
    final ended = read == _Read.more && page.rows.isEmpty;
    return LeadDoneLog(
      rows: List.unmodifiable(rows),
      total: ended ? rows.length : page.total,
    );
  }
}

/// The record of one closed task, for a page or link that names it: found in
/// the loaded rows, which are the first page when nothing more was asked for.
/// Data null when it is not there or the bridge keeps no record.
final leadDoneRecordProvider = Provider.autoDispose
    .family<AsyncValue<LeadDoneRecord?>, String>((ref, taskId) {
      final log = ref.watch(leadDoneLogProvider);
      final found = log.byId(taskId);
      if (found != null) return AsyncData(found);
      if (log.loading) return const AsyncLoading();
      if (log.failed) {
        return AsyncError(const LeadUnreachable(), StackTrace.empty);
      }
      return const AsyncData(null);
    });
