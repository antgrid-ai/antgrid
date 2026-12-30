import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../lead/lead_ui_api.dart';
import '../models/lead_state.dart';

/// Why something the bridge keeps for a task could not be shown.
@immutable
class LeadReadFailure implements Exception {
  const LeadReadFailure(this.outcome);

  final LeadOutcome outcome;

  /// The bridge's own reason, null when it was not reached.
  String? get code => switch (outcome) {
    LeadRefused(:final code) => code,
    _ => null,
  };
}

/// Reads what the bridge keeps for [taskId], and again when [stamp], the task's
/// time of it, moves. Every error is a [LeadReadFailure].
Future<T> readLeadKept<T>(
  Ref ref,
  String taskId, {
  required int? Function(LeadTaskModel task) stamp,
  required Map<String, Object?> action,
  required T? Function(Map<String, dynamic>) parse,
}) async {
  final stamped = focusedLeadStateProvider.select((s) {
    final task = s?.taskById(taskId);
    return task == null ? null : stamp(task);
  });
  final read = ref.read(stamped);
  // Not watched: a reconnect briefly has no state, and what is kept is the same
  // after it.
  ref.listen(stamped, (_, at) {
    if (at != null && at != read) ref.invalidateSelf();
  });
  final request = ref.watch(leadRequestFnProvider);
  final LeadOutcome outcome = request == null
      ? const LeadUnreachable()
      : await leadRequestQuietly(request, action);
  if (outcome is! LeadOk) throw LeadReadFailure(outcome);
  final parsed = parse(Map<String, dynamic>.from(outcome.result));
  if (parsed == null) throw const LeadReadFailure(LeadRefused('INTERNAL'));
  return parsed;
}

/// Whether [read] should say it is loading: a reload behind something already
/// shown stays quiet unless the last one failed.
bool leadReadShowsLoading(AsyncValue<Object?> read) =>
    read.isLoading && (read.value == null || read.hasError);
