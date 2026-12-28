import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../lead/lead_ui_api.dart';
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

/// The answer of a task, open or closed, as Markdown. Read again when a
/// follow-up adds to it, and a failure of that keeps the text already read as
/// the value beside the error. Every error is a [LeadAnswerFailure].
final leadAnswerProvider = FutureProvider.autoDispose.family<String, String>((
  ref,
  taskId,
) async {
  final answeredAt = focusedLeadStateProvider.select(
    (s) => s?.taskById(taskId)?.answeredAt,
  );
  final read = ref.read(answeredAt);
  // Not watched: a reconnect briefly has no state, and the text is the same
  // after it.
  ref.listen(answeredAt, (_, at) {
    if (at != null && at != read) ref.invalidateSelf();
  });
  final request = ref.watch(leadRequestFnProvider);
  LeadOutcome outcome;
  try {
    outcome = request == null
        ? const LeadUnreachable()
        : await request({'kind': LeadActionKind.getAnswer, 'taskId': taskId});
  } catch (_) {
    outcome = const LeadUnreachable();
  }
  if (outcome is! LeadOk) throw LeadAnswerFailure(outcome);
  final text = outcome.result['text'];
  if (text is! String) throw const LeadAnswerFailure(LeadRefused('INTERNAL'));
  if (text.trim().isEmpty) {
    throw const LeadAnswerFailure(LeadRefused('ANSWER_NOT_FOUND'));
  }
  return text;
}, retry: noProviderRetry);
