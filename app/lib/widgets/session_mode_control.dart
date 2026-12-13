import 'dart:async' show TimeoutException;

import 'package:carbon_flutter/carbon_flutter.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:uuid/uuid.dart';

import 'carbon_confirm.dart';
import '../design/app_toast.dart' show AppToast, AppToaster, ToastKind;
import '../models/agent_work_status.dart';
import '../models/session_entry.dart';
import '../project/project_session_registry.dart';
import '../providers/agent_catalog.dart';
import '../providers/agent_transport.dart';
import '../providers/app_toaster.dart';
import '../providers/focused_tools.dart';
import '../providers/new_session_picker.dart';
import '../providers/providers.dart' show focusedMachineNameProvider;
import '../providers/session_mode.dart';
import '../providers/sessions.dart';
import '../services/pending_reply.dart'
    show NotConnectedException, SessionDownException;
import '../services/sessions_service.dart';
import '../util/detached.dart';

/// The focused session's terminal/chat switch, as a single [CarbonMenuItem] for
/// the session overflow menu. A menu row has no room to show the option NOT
/// being picked, so the label names the action ("Switch to terminal"/"Switch to
/// chat").
///
/// The two ways the switch can be unavailable are answered differently on
/// purpose. A conversation that can no longer be resumed
/// ([SessionEntry.agentSessionResumable]) drops the row: that is transient,
/// per-session, and there is no honest short copy for "the conversation this
/// would carry over is gone". An agent with no chat driver, or one nothing has
/// yet described, is permanent and knowable, so the row stays, disabled, with
/// the reason.
///
/// Call it from the consumer that owns the menu so the watches below rebuild
/// the entry.
/// [context] presents the confirm dialog, and runs after the menu has closed,
/// so it must be the trigger's: the menu is an overlay, so the row has no
/// route of its own to pop and no context that outlives it.
///
/// A flip in flight disables the row with a reason rather than pulsing it: a
/// Carbon menu row cannot animate, and a disabled row cannot queue a second
/// flip.
CarbonMenuEntry? sessionModeMenuEntry(BuildContext context, WidgetRef ref) {
  final active = ref.watch(activeSessionProvider);
  if (active == null || !active.agentSessionResumable) return null;
  final pending = ref.watch(pendingSessionModeProvider);
  final inFlight = pending?.sessionId == active.id;
  final mode = (ref.watch(activeSessionModeProvider) ?? active.mode) == 'chat'
      ? 'chat'
      : 'terminal';
  final target = mode == 'chat' ? 'terminal' : 'chat';
  final chatCapable = ref.watch(focusedToolChatCapableProvider(active.tool));
  final agent =
      ref.watch(focusedMachineToolsProvider).value?.labels[active.tool] ??
      sessionAgentDisplayLabel(active, ref.watch(agentCatalogProvider));
  final chatEnabled = mode == 'chat' || chatCapable == true;
  // Switching TO terminal is always reachable; switching to chat carries
  // the capability gate.
  final targetEnabled = target == 'terminal' || chatEnabled;
  final container = ref.container;

  return CarbonMenuItem(
    label: target == 'chat' ? 'Switch to chat' : 'Switch to terminal',
    icon: CarbonIcon(
      target == 'chat' ? CarbonIcons.chat : CarbonIcons.terminal,
    ),
    onPressed: targetEnabled && !inFlight
        ? () => detached(
            'SessionModeMenuItem',
            'switch session mode',
            () => _switchMode(context, container, active, target),
          )
        : null,
    disabledReason: inFlight
        ? 'Switching mode…'
        : chatCapable == null
        ? "This machine hasn't said whether $agent supports chat sessions — "
              'it may still be connecting, or its bridge may be too old to '
              'answer.'
        : "$agent doesn't support chat sessions.",
  );
}

/// Marker text of the `session:set-mode` failure where the old runtime never
/// shut down. Kept in lockstep with `TEARDOWN_TIMEOUT_ERROR` in
/// bridge/src/session-manager.ts.
///
/// Matched with `contains`, never `startsWith`: the bridge reports the reason as
/// `String(err)` on a thrown `Error`, so the wire text is prefixed with
/// `"Error: "` and an anchored match silently never fires.
const kTeardownTimeoutError = 'timed out tearing down session';

/// Marker text of the `session:set-mode` failure where the old runtime shut down
/// but the new one wouldn't start. Kept in lockstep with `RESTART_FAILED_ERROR`
/// in bridge/src/session-manager.ts. Same `contains` matching as above.
///
/// These two are the only refusals that leave the session STOPPED; every other
/// one leaves it running in its original mode.
const kRestartFailedError = 'failed to restart session after mode switch';

/// What this session stands to lose by restarting right now, or null when it
/// has nothing in flight and the plain idle copy applies.
///
/// Gated on the session's OWN status. The project-level status fires while a
/// sibling session works, so warning off it would be wrong about half the time
/// — which teaches the user to click through the warning that isn't.
///
/// `attention` and `working` are not one warning. An agent blocked on a prompt
/// loses the pending call outright (a resume does not re-ask it); a churning
/// agent only loses the turn it is mid-way through. A null status means the
/// bridge didn't say, so promise nothing about what survives.
String? _modeSwitchWarning(AgentWorkStatus? status, String agent) =>
    switch (status) {
      AgentWorkStatus.attention =>
        '$agent is waiting on you. Switching restarts it, so whatever it is '
            "waiting on is dropped — it won't be asked again. Everything "
            'before it carries over.',
      AgentWorkStatus.working =>
        '$agent is still replying. Switching restarts it, so that reply is '
            'lost. Everything before it carries over.',
      // Unread is a read state, not work in flight: whatever the switch would
      // restart, the turn behind it already finished.
      AgentWorkStatus.done ||
      AgentWorkStatus.unread ||
      AgentWorkStatus.error ||
      null => null,
    };

Future<void> _switchMode(
  BuildContext context,
  ProviderContainer container,
  SessionEntry session,
  String target,
) async {
  // Takes the container, never a `WidgetRef`: the focused project can
  // re-resolve while the dialog is open, and one caller pops its own popup
  // route before getting here — a ref read past either point throws.
  // Everything downstream goes through it so an unmount mid-flip still clears
  // `pending`.
  final agent =
      container.read(focusedMachineToolsProvider).value?.labels[session.tool] ??
      sessionAgentDisplayLabel(session, container.read(agentCatalogProvider));
  final machine = container.read(focusedMachineNameProvider);

  final warning = _modeSwitchWarning(session.workStatus, agent);
  final confirmed = await showCarbonConfirm(
    context,
    title: 'Switch to $target?',
    // A stopped session is not restarted by the flip (setMode only re-launches
    // what was running), so promising a restart there would be wrong. Every
    // `warning` implies a live runtime, so only the idle copy has to branch.
    body:
        warning ??
        (session.running
            ? 'Switching restarts $agent. Your conversation carries over.'
            : 'Your conversation carries over the next time you start it.'),
    // "Switch anyway" only over a warning — the label has to read as
    // overriding something, or it stops meaning anything when it matters.
    confirmLabel: warning == null ? 'Switch to $target' : 'Switch anyway',
  );
  if (!confirmed) return;

  // Nullable read, not `sessionsServiceProvider`: that façade throws while the
  // project session re-resolves. Same shape the rename paths use.
  //
  // Answered, not swallowed: unlike the rename paths this is reached AFTER a
  // confirmation the user already gave, and a confirmed action that does
  // nothing and says nothing is indistinguishable from a dropped tap.
  final projectId = container.read(selectedRegistrationIdProvider);
  final service = projectId == null
      ? null
      : container
            .read(projectSessionProvider(projectId))
            .value
            ?.sessionsService;
  // The app's toaster, not the header's: the header that asked may be gone
  // by the time these arrive.
  final toaster = container.read(appToasterProvider);
  if (service == null) {
    toaster.showMessage(
      "Couldn't switch to $target — this project isn't connected yet. Try "
      'again in a moment.',
      kind: ToastKind.error,
    );
    return;
  }

  await _sendMode(
    container,
    service,
    toaster,
    machine,
    agent,
    session,
    target,
    const Uuid().v4(),
  );
}

/// Sends the flip and reports it. A repeat after an unanswered attempt reuses
/// [requestId], so the bridge replays its answer rather than tearing the
/// runtime down a second time.
Future<void> _sendMode(
  ProviderContainer container,
  SessionsService service,
  AppToaster toaster,
  String? machine,
  String agent,
  SessionEntry session,
  String target,
  String requestId,
) async {
  final pending = container.read(pendingSessionModeProvider.notifier);
  final ours = PendingSessionMode(sessionId: session.id, mode: target);
  pending.set(ours);
  SessionModeResult result;
  try {
    result = await service.setMode(session.id, target, requestId: requestId);
  } on NotConnectedException {
    toaster.showMessage(
      sessionNotSentCopy(machine),
      kind: ToastKind.error,
      duration: const Duration(seconds: 8),
    );
    return;
  } on TimeoutException {
    _offerModeRetry(
      container, service, toaster, machine, agent, session, target, requestId,
    );
    return;
  } on SessionDownException {
    _offerModeRetry(
      container, service, toaster, machine, agent, session, target, requestId,
    );
    return;
  } catch (e) {
    result = (ok: false, error: '$e');
  } finally {
    // Retract only our own. The slot is app-wide, so a flip started on ANOTHER
    // session while this one was in flight now owns it — clearing that would
    // drop its panel back to the old view and re-enable its toggle mid-flight.
    if (container.read(pendingSessionModeProvider) == ours) pending.set(null);
  }
  if (result.ok) return;
  final error = result.error ?? '';
  final String body;
  if (error.contains(kTeardownTimeoutError)) {
    body =
        "Couldn't switch to $target — $agent didn't shut down. The session is "
        'stopped; try starting it again.';
  } else if (error.contains(kRestartFailedError)) {
    body =
        "Couldn't switch to $target — $agent shut down but wouldn't start "
        'again. The session is stopped in ${session.mode} mode; try starting '
        'it again.';
  } else {
    // Every other refusal (archived, gone, no driver) leaves the runtime
    // untouched, so telling the user to restart it would be a lie.
    body =
        "Couldn't switch to $target. The session is still in "
        '${session.mode} mode.';
  }
  // A toast, not a second modal: the user already confirmed once, and the
  // session is no worse off than before the tap.
  toaster.showMessage(
    body,
    kind: ToastKind.error,
    duration: const Duration(seconds: 8),
  );
}

void _offerModeRetry(
  ProviderContainer container,
  SessionsService service,
  AppToaster toaster,
  String? machine,
  String agent,
  SessionEntry session,
  String target,
  String requestId,
) {
  toaster.show(
    AppToast(
      title: "$agent didn't confirm the switch to $target. It may still go "
          'through.',
      kind: ToastKind.error,
      actionLabel: 'Retry',
      onAction: () => detached(
        'SessionModeMenuItem',
        'retry session mode switch',
        () => _sendMode(
          container,
          service,
          toaster,
          machine,
          agent,
          session,
          target,
          requestId,
        ),
      ),
    ),
    duration: const Duration(seconds: 8),
  );
}
