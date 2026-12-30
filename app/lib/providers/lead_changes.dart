import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../models/lead_state.dart';
import '../services/lead_service.dart' show LeadActionKind;
import 'lead_kept_read.dart';
import 'provider_retry.dart';

/// Which file of which task.
typedef LeadChangeKey = ({String taskId, String fileId});

/// A task's changed files. Read again when the task's count is worked out anew,
/// and a failure of that keeps what was already read as the value beside the
/// error. Every error is a [LeadReadFailure].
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
) => readLeadKept(
  ref,
  taskId,
  stamp: (task) => task.changes?.at,
  action: action,
  parse: parse,
);
