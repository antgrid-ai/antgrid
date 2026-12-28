import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../lead/lead_ui_api.dart';
import '../models/lead_state.dart';
import '../services/lead_service.dart' show LeadActionKind;
import 'provider_retry.dart';

/// Why a task's answer could not be shown.
@immutable
class LeadAnswerFailure implements Exception {
  const LeadAnswerFailure(this.outcome);

  final LeadOutcome outcome;

  /// The bridge keeps no such answer, so asking again would not help.
  bool get notFound => switch (outcome) {
    LeadRefused(:final code) => code == 'ANSWER_NOT_FOUND',
    _ => false,
  };
}

/// What a task, open or closed, found; never empty. Read again when a
/// follow-up adds to it, and a failure of that keeps what was already read as
/// the value beside the error. Every error is a [LeadAnswerFailure].
final leadAnswerProvider = FutureProvider.autoDispose.family<LeadAnswers, String>((
  ref,
  taskId,
) async {
  final answeredAt = focusedLeadStateProvider.select(
    (s) => s?.taskById(taskId)?.answeredAt,
  );
  final read = ref.read(answeredAt);
  // Not watched: a reconnect briefly has no state, and the answer is the same
  // after it.
  ref.listen(answeredAt, (_, at) {
    if (at != null && at != read) ref.invalidateSelf();
  });
  final request = ref.watch(leadRequestFnProvider);
  final LeadOutcome outcome = request == null
      ? const LeadUnreachable()
      : await leadRequestQuietly(request, {
          'kind': LeadActionKind.getAnswer,
          'taskId': taskId,
        });
  if (outcome is! LeadOk) throw LeadAnswerFailure(outcome);
  final kept = LeadAnswers.fromJson(outcome.result);
  if (kept == null) throw const LeadAnswerFailure(LeadRefused('INTERNAL'));
  if (kept.answers.isEmpty) {
    throw const LeadAnswerFailure(LeadRefused('ANSWER_NOT_FOUND'));
  }
  return kept;
}, retry: noProviderRetry);
