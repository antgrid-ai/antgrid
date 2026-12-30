import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../lead/lead_ui_api.dart';
import '../models/lead_state.dart';
import '../services/lead_service.dart' show LeadActionKind;
import 'lead_kept_read.dart';
import 'provider_retry.dart';

/// What a task, open or closed, found; never empty. Read again when a
/// follow-up adds to it, and a failure of that keeps what was already read as
/// the value beside the error. Every error is a [LeadReadFailure].
final leadAnswerProvider = FutureProvider.autoDispose
    .family<LeadAnswers, String>((ref, taskId) async {
      final kept = await readLeadKept(
        ref,
        taskId,
        stamp: (task) => task.answeredAt,
        action: {'kind': LeadActionKind.getAnswer, 'taskId': taskId},
        parse: LeadAnswers.fromJson,
      );
      if (kept.answers.isEmpty) {
        throw const LeadReadFailure(LeadRefused('ANSWER_NOT_FOUND'));
      }
      return kept;
    }, retry: noProviderRetry);
