import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../lead/lead_ui_api.dart';
import '../models/lead_state.dart';
import '../services/lead_service.dart' show LeadActionKind;
import 'provider_retry.dart';

/// Why a task's changed files, or one file's diff, could not be shown.
@immutable
class LeadChangesFailure implements Exception {
  const LeadChangesFailure(this.outcome);

  final LeadOutcome outcome;

  String? get _code => switch (outcome) {
    LeadRefused(:final code) => code,
    _ => null,
  };

  bool get notFound => _code == 'CHANGES_NOT_FOUND';

  /// The bridge keeps nothing to read, or git no longer has the commits, so
  /// asking again would not help.
  bool get gone => notFound || _code == 'CHANGES_GONE';
}

/// Which file of which task.
typedef LeadChangeKey = ({String taskId, String fileId});

/// A task's changed files. Read again when the task's count is worked out anew,
/// and a failure of that keeps what was already read as the value beside the
/// error. Every error is a [LeadChangesFailure].
final leadChangesProvider = FutureProvider.autoDispose
    .family<LeadChangeList, String>(
      (ref, taskId) => _read(
        ref,
        taskId,
        {'kind': LeadActionKind.getChanges, 'taskId': taskId},
        LeadChangeList.fromJson,
      ),
      retry: noProviderRetry,
    );

/// One file's diff, as [leadChangesProvider] reads the list.
final leadChangeDiffProvider = FutureProvider.autoDispose
    .family<LeadChangeDiff, LeadChangeKey>(
      (ref, key) => _read(ref, key.taskId, {
        'kind': LeadActionKind.getChangeDiff,
        'taskId': key.taskId,
        'fileId': key.fileId,
      }, LeadChangeDiff.fromJson),
      retry: noProviderRetry,
    );

Future<T> _read<T>(
  Ref ref,
  String taskId,
  Map<String, Object?> action,
  T? Function(Map<String, dynamic>) parse,
) async {
  final workedOut = focusedLeadStateProvider.select(
    (s) => s?.taskById(taskId)?.changes?.at,
  );
  final read = ref.read(workedOut);
  // Not watched: a reconnect briefly has no state, and nothing changed by it.
  ref.listen(workedOut, (_, at) {
    if (at != null && at != read) ref.invalidateSelf();
  });
  final request = ref.watch(leadRequestFnProvider);
  final LeadOutcome outcome = request == null
      ? const LeadUnreachable()
      : await leadRequestQuietly(request, action);
  if (outcome is! LeadOk) throw LeadChangesFailure(outcome);
  final parsed = parse(Map<String, dynamic>.from(outcome.result));
  if (parsed == null) {
    throw const LeadChangesFailure(LeadRefused('INTERNAL'));
  }
  return parsed;
}
