import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:uuid/uuid.dart';

import '../design/app_toast.dart';
import '../models/session_entry.dart';
import '../services/pending_reply.dart';
import '../services/sessions_service.dart';
import '../util/ab_log.dart';
import '../util/detached.dart';
import '../widgets/ab_status_helpers.dart' show sessionRefusalCopy;
import 'providers.dart';
import 'sessions.dart';

export '../services/sessions_service.dart' show SessionSetupAction;

/// What a surface may claim about an isolated session's provisioning run.
///
/// [unknown] is the answer for a `SessionSetup.state` this build cannot name,
/// and it is load-bearing rather than defensive, mirroring
/// `sessionCheckoutHealth`: the bridge owns that vocabulary and may widen it,
/// so an unrecognised value must degrade to the weakest true statement instead
/// of being read as either finished or still going.
enum SessionSetupPhase { running, done, failed, skipped, interrupted, unknown }

/// How long a successful setup confirmation remains above the agent surface.
const Duration kSessionSetupSuccessHold = Duration(seconds: 3);

/// Ephemeral presentation state that must outlive an AgentPanel mount.
///
/// The panel is intentionally absent while the context pane is full-width.
/// Keeping this state in the banner would resurrect dismissed results and
/// re-enable setup actions whenever the user returned to the agent.
class SessionSetupBannerUiState {
  const SessionSetupBannerUiState({
    this.hiddenRunKeys = const <String>{},
    this.expandedSessionId,
    this.actingVerbs = const <String, SessionSetupAction>{},
  });

  final Set<String> hiddenRunKeys;
  final String? expandedSessionId;

  /// The verb in flight per session. One slot per session, shared by every
  /// surface, so the spinner can land on the control that was pressed while
  /// the other stays inert.
  final Map<String, SessionSetupAction> actingVerbs;
}

class SessionSetupBannerUiController
    extends Notifier<SessionSetupBannerUiState> {
  final Map<String, Timer> _successTimers = <String, Timer>{};

  /// Runs watched in progress; the bridge replays a finished run's `done` to
  /// every attach, so without this each reconnect re-announces old setups.
  final Set<String> _observedRunning = <String>{};

  void noteRunning(String runKey) => _observedRunning.add(runKey);

  bool sawRunning(String runKey) => _observedRunning.contains(runKey);

  @override
  SessionSetupBannerUiState build() {
    ref.onDispose(() {
      for (final timer in _successTimers.values) {
        timer.cancel();
      }
    });
    return const SessionSetupBannerUiState();
  }

  void hide(String runKey) {
    _successTimers.remove(runKey)?.cancel();
    state = SessionSetupBannerUiState(
      hiddenRunKeys: {...state.hiddenRunKeys, runKey},
      expandedSessionId: state.expandedSessionId,
      actingVerbs: state.actingVerbs,
    );
  }

  void toggleExpanded(String sessionId, String runKey) {
    _successTimers.remove(runKey)?.cancel();
    state = SessionSetupBannerUiState(
      hiddenRunKeys: state.hiddenRunKeys,
      expandedSessionId: state.expandedSessionId == sessionId
          ? null
          : sessionId,
      actingVerbs: state.actingVerbs,
    );
  }

  /// Records [verb] as in flight for [sessionId], or clears it when null.
  void setActing(String sessionId, SessionSetupAction? verb) {
    final next = {...state.actingVerbs};
    if (verb != null) {
      next[sessionId] = verb;
    } else {
      next.remove(sessionId);
    }
    state = SessionSetupBannerUiState(
      hiddenRunKeys: state.hiddenRunKeys,
      expandedSessionId: state.expandedSessionId,
      actingVerbs: next,
    );
  }

  void hideSuccessAfterDelay(String runKey) {
    if (state.hiddenRunKeys.contains(runKey) ||
        _successTimers.containsKey(runKey)) {
      return;
    }
    _successTimers[runKey] = Timer(kSessionSetupSuccessHold, () {
      _successTimers.remove(runKey);
      hide(runKey);
    });
  }
}

final sessionSetupBannerUiProvider =
    NotifierProvider<SessionSetupBannerUiController, SessionSetupBannerUiState>(
      SessionSetupBannerUiController.new,
    );

SessionSetupPhase sessionSetupPhase(SessionSetup? setup) =>
    switch (setup?.state) {
      'running' => SessionSetupPhase.running,
      'done' => SessionSetupPhase.done,
      'failed' => SessionSetupPhase.failed,
      'skipped' => SessionSetupPhase.skipped,
      'interrupted' => SessionSetupPhase.interrupted,
      _ => SessionSetupPhase.unknown,
    };

/// Outcome of a [runSessionSetupAction]. Mirrors [SessionModeResult]: the
/// banner is the only surface these verbs have, so a refusal has to arrive with
/// something to render rather than collapsing to a bare failure.
///
/// [retry] is set only when the verb was sent and went unanswered: it resends
/// the same request, which the bridge answers from its record rather than
/// running the verb again.
class SessionSetupResult {
  const SessionSetupResult({required this.ok, this.error, this.retry});

  final bool ok;
  final String? error;
  final Future<SessionSetupResult> Function()? retry;
}

/// Setup state for [sessionId], or null when the session has none — every
/// shared session, a bridge predating the feature, and an isolated session
/// whose project declares no `worktree.setup` block.
///
/// A thin projection of the live session list and nothing more: the bridge owns
/// this state and pushes every transition on `session:updated`, so no surface
/// may hold its own copy or optimistically advance it.
///
/// Deliberately sourced from [freshSessionsStateProvider] alone, never the
/// persisted cache — which carries no `setup` by design, since a stored
/// `running` would restore with nothing alive to finish it and paint a
/// permanent "preparing" banner (`cached_sessions_store.dart`).
///
/// `autoDispose`, unlike most families here: those are keyed by a bounded
/// entryId or projectId, while this one is keyed by sessionId and read once per
/// rendered row of a cross-project Recent list. Kept alive, every session id
/// ever scrolled past — deleted ones included — would leave a provider behind,
/// each re-running its scan of the list on every `session:updated`.
final sessionSetupProvider = Provider.autoDispose.family<SessionSetup?, String>(
  (ref, sessionId) {
    final state = ref.watch(freshSessionsStateProvider);
    if (state == null) return null;
    for (final s in state.sessions) {
      if (s.id == sessionId) return s.setup;
    }
    return null;
  },
);

/// [sessionSetupProvider] for the session the workspace is showing.
final activeSessionSetupProvider = Provider.autoDispose<SessionSetup?>((ref) {
  final id = ref.watch(activeSessionIdProvider);
  if (id == null) return null;
  return ref.watch(sessionSetupProvider(id));
});

/// Whether an agent start is waiting on [sessionId]'s setup to finish.
///
/// Read off the entry rather than remembered from the `session:start` reply:
/// the bridge answers `ok` to a start it has only queued, so the reply cannot
/// tell the two apart and the entry is the only honest source.
final sessionStartQueuedProvider = Provider.autoDispose.family<bool, String>((
  ref,
  sessionId,
) {
  return sessionStartQueued(ref.watch(sessionSetupProvider(sessionId)));
});

/// [sessionStartQueuedProvider]'s predicate, for the callers holding an entry
/// straight off `session:list` rather than a provider.
///
/// Load-bearing wherever a stopped session is auto-started: a queued session
/// reports `running: false` for the whole setup run, so `running` alone reads
/// as "needs starting" and sends a SECOND `session:start`. That one carries no
/// `initialPrompt`, and it replaces the queued one the user actually typed.
bool sessionStartQueued(SessionSetup? setup) => setup?.pendingStart ?? false;

/// What to tell the user when a setup verb is refused.
///
/// Shared by the banner and the provisioning pane: both offer `skip` under the
/// same label, and a refusal that read differently depending on which control
/// the user happened to press would describe the same bridge answer twice.
///
/// `skip` is worded for what it does — release the queued agent — rather than
/// for its wire name: the run it is named after keeps going either way.
String sessionSetupFailureCopy(SessionSetupAction verb) => switch (verb) {
  SessionSetupAction.skip => "Couldn't start the agent",
  SessionSetupAction.cancel => "Couldn't stop setup",
  SessionSetupAction.rerun => "Couldn't start setup",
};

/// Sends `session:setup` for [sessionId] in [entryId] and reports what came
/// back.
///
/// Acknowledges the VERB only. The run itself takes minutes and reports through
/// `session:updated`, so a caller must render from [sessionSetupProvider] and
/// never from this future — awaiting the run here would lapse the service's
/// pending-reply timeout on every project with real provisioning to do.
///
/// Keyed on an explicit [entryId], and warmed rather than read, for the reasons
/// in [warmServiceFor]: this is a button press, and the windows where the
/// focused project's services are momentarily absent are exactly the ones the
/// button exists to recover from.
///
/// Never throws — a refusal, a dropped reply and an unreachable project all
/// come back as `ok: false` with a line to show. The callers are `void` tap
/// handlers, where an escaping rejection would reach
/// `PlatformDispatcher.onError` as a fatal.
Future<SessionSetupResult> runSessionSetupAction(
  ProviderContainer container, {
  required String entryId,
  required String sessionId,
  required SessionSetupAction action,
  String? requestId,
}) async {
  final machine = sessionActionMachineName(container, entryId);
  final id = requestId ?? const Uuid().v4();
  Future<SessionSetupResult> again() => runSessionSetupAction(
    container,
    entryId: entryId,
    sessionId: sessionId,
    action: action,
    requestId: id,
  );
  final service = await warmServiceFor(
    container,
    entryId,
    (s) => s.sessionsService,
  );
  if (service == null) {
    return SessionSetupResult(ok: false, error: kProjectNotConnectedCopy, retry: null);
  }
  try {
    await service.setup(sessionId, action, requestId: id);
    return SessionSetupResult(ok: true, error: null, retry: null);
  } on SessionOperationException catch (e) {
    AbLog.warn(
      'SessionSetup',
      'session:setup refused',
      fields: {'errorCode': e.errorCode, 'error': e.message},
    );
    return SessionSetupResult(
      ok: false,
      error: sessionRefusalCopy(e.errorCode, e.message, 'Try again.'),
      retry: null,
    );
  } on NotConnectedException {
    return SessionSetupResult(ok: false, error: sessionNotSentCopy(machine), retry: null);
  } on TimeoutException {
    return SessionSetupResult(ok: false, error: 'The machine didn\'t answer. Setup may still be running.', retry: again);
  } on SessionDownException catch (e) {
    return SessionSetupResult(ok: false, error: e.toString(), retry: again);
  } on StateError {
    // The project's services were torn down under the request (a host restart,
    // an LRU eviction). Nothing was necessarily lost on the bridge, so this
    // says what is known rather than claiming the action failed.
    return SessionSetupResult(ok: false, error: 'This project reconnected. Try again.', retry: null);
  }
}

/// Tells the user a setup verb did not succeed, with Retry when it may still
/// have taken effect. Takes the toaster, not a context, so it can speak after
/// the pane that asked has gone.
void reportSessionSetupFailure(
  AppToaster? toaster,
  SessionSetupAction verb,
  SessionSetupResult result,
) {
  final retry = result.retry;
  toaster?.show(
    AppToast(
      title: '${sessionSetupFailureCopy(verb)} — ${result.error}',
      kind: ToastKind.error,
      actionLabel: retry == null ? null : 'Retry',
      onAction: retry == null
          ? null
          : () => detached('SessionSetup', 'retry session:setup', () async {
              final again = await retry();
              if (!again.ok) reportSessionSetupFailure(toaster, verb, again);
            }),
    ),
    duration: const Duration(seconds: 8),
  );
}
