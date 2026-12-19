import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// A task a notification tap asked to show, consumed by the Lead chat once it
/// is on screen for [sessionId].
@immutable
class PendingLeadTask {
  const PendingLeadTask({
    required this.entryId,
    required this.sessionId,
    required this.taskId,
  });

  final String entryId;
  final String sessionId;
  final String taskId;

  @override
  bool operator ==(Object other) =>
      other is PendingLeadTask &&
      other.entryId == entryId &&
      other.sessionId == sessionId &&
      other.taskId == taskId;

  @override
  int get hashCode => Object.hash(entryId, sessionId, taskId);
}

final pendingLeadTaskProvider =
    NotifierProvider<PendingLeadTaskController, PendingLeadTask?>(
      PendingLeadTaskController.new,
    );

class PendingLeadTaskController extends Notifier<PendingLeadTask?> {
  @override
  PendingLeadTask? build() => null;

  void set(PendingLeadTask? value) => state = value;

  /// Returns and clears the pending task when it names [sessionId]; otherwise
  /// null and unchanged.
  PendingLeadTask? takeFor(String sessionId) {
    final pending = state;
    if (pending == null || pending.sessionId != sessionId) return null;
    state = null;
    return pending;
  }
}
