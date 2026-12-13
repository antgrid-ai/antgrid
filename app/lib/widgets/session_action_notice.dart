import 'dart:async';

import 'package:uuid/uuid.dart';

import '../design/app_toast.dart';
import '../services/pending_reply.dart';
import '../services/sessions_service.dart';
import '../util/detached.dart';

/// How one [runSessionAction] attempt ended. [completed] is false when the
/// action produced no verdict (never sent, or sent and uncompleted) and the user
/// has already been told; [value] is only meaningful when it is true.
typedef SessionActionOutcome<T> = ({bool completed, bool unknown, T? value});

const Duration _kNoticeDuration = Duration(seconds: 8);

/// Runs a session action under one request id and reports an attempt that
/// reached no verdict.
///
/// A request that never left is told plainly. One that left and went
/// uncompleted offers Retry, which resends the SAME id: the bridge replays its
/// stored answer to a repeat instead of running it again. That memory is
/// in-process and short-lived (and absent on an older desktop), so callers whose
/// repeat would duplicate something, create and fork, say so in their copy.
/// [onRetried] receives the value of a Retry that was completed, so the caller
/// can finish what the first attempt would have.
///
/// Takes the toaster and the machine name rather than a context or a ref: the
/// widget that asked can be gone before the answer, and an answer the user
/// asked for must not vanish with it. A refusal goes to [onRefused], or is
/// rethrown when there is none.
Future<SessionActionOutcome<T>> runSessionAction<T>(
  AppToaster? toaster, {
  required String? machine,
  required String unknownMessage,
  required Future<T> Function(String requestId) run,
  ToastKind unknownKind = ToastKind.error,
  String? requestId,
  void Function(T value)? onRetried,
  void Function(SessionOperationException error)? onRefused,
}) async {
  final id = requestId ?? const Uuid().v4();
  try {
    return (completed: true, unknown: false, value: await run(id));
  } on SessionOperationException catch (error) {
    if (onRefused == null) rethrow;
    onRefused(error);
    return (completed: false, unknown: false, value: null);
  } on NotConnectedException {
    toaster?.showMessage(
      sessionNotSentCopy(machine),
      kind: ToastKind.error,
      duration: _kNoticeDuration,
    );
    return (completed: false, unknown: false, value: null);
  } on TimeoutException {
    _offerRetry<T>(
      toaster,
      machine,
      unknownMessage,
      unknownKind,
      run,
      id,
      onRetried,
      onRefused,
    );
    return (completed: false, unknown: true, value: null);
  } on SessionDownException {
    _offerRetry<T>(
      toaster,
      machine,
      unknownMessage,
      unknownKind,
      run,
      id,
      onRetried,
      onRefused,
    );
    return (completed: false, unknown: true, value: null);
  }
}

/// Offers the Retry toast for an attempt the caller already saw end without a
/// verdict, resending [requestId]. For a caller that sent the first attempt
/// itself (it needed the future, not a finished [runSessionAction]) and so
/// cannot hand the whole action over.
void offerSessionRetry<T>(
  AppToaster? toaster, {
  required String? machine,
  required String unknownMessage,
  required Future<T> Function(String requestId) run,
  required String requestId,
  ToastKind unknownKind = ToastKind.error,
  void Function(T value)? onRetried,
  void Function(SessionOperationException error)? onRefused,
}) => _offerRetry<T>(
  toaster,
  machine,
  unknownMessage,
  unknownKind,
  run,
  requestId,
  onRetried,
  onRefused,
);

void _offerRetry<T>(
  AppToaster? toaster,
  String? machine,
  String message,
  ToastKind kind,
  Future<T> Function(String requestId) run,
  String requestId,
  void Function(T value)? onRetried,
  void Function(SessionOperationException error)? onRefused,
) {
  toaster?.show(
    AppToast(
      title: message,
      kind: kind,
      actionLabel: 'Retry',
      onAction: () => detached('SessionAction', 'retry with the same id', () async {
        final retried = await runSessionAction<T>(
          toaster,
          machine: machine,
          unknownMessage: message,
          unknownKind: kind,
          run: run,
          requestId: requestId,
          onRetried: onRetried,
          onRefused: onRefused,
        );
        if (retried.completed && onRetried != null) {
          onRetried(retried.value as T);
        }
      }),
    ),
    duration: _kNoticeDuration,
  );
}
