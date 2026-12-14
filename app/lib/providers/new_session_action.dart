// app/lib/providers/new_session_action.dart
import 'dart:async';

import 'package:antgrid_relay_client/antgrid_relay_client.dart'
    show RpcException;
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:uuid/uuid.dart';

import '../analytics/events.dart';
import '../launcher/host_control_client.dart';
import '../models/session_entry.dart';
import '../models/session_target.dart';
import '../project/project_session.dart';
import '../project/project_session_registry.dart';
import '../services/control_plane_client.dart';
import '../services/pending_reply.dart'
    show NotConnectedException, SessionDownException;
import '../services/remote_call.dart' show kUserActionConnectWait;
import '../services/sessions_service.dart'
    show
        SessionDeleteAck,
        SessionOperationException,
        SessionsService,
        sessionNotSentCopy;
import '../services/upload_service.dart';
import '../widgets/attach_progress.dart';
import '../widgets/transcript/composer/composer_attachments.dart'
    show appendAttachmentPaths;
import '../util/device_id.dart';
import '../utils/platform_utils.dart';
import '../widgets/new_session/picker_sources.dart';
import '../widgets/session_action_notice.dart' show offerSessionRetry;
import '../widgets/session_start_refusal.dart';
import 'account_agents.dart';
import 'agent_catalog.dart';
import 'agent_transport.dart';
import 'analytics.dart';
import 'app_toaster.dart';
import 'cached_sessions.dart';
import 'capability_catalog.dart';
import 'control_plane.dart';
import 'demo_mode.dart';
import 'new_session_attachments.dart';
import 'new_session_model_pick.dart';
import 'new_session_picker.dart';
import 'new_session_start.dart';
import 'projects.dart';
import 'provider_retry.dart';
import 'providers.dart';
import 'recent_agents.dart';
import 'session_opening_prompt.dart';
import 'session_start_hold.dart';
import 'sessions.dart';
import 'ui_attention_providers.dart';
import 'value_controller.dart';

/// The request a create whose outcome is unknown was sent under, with the
/// create it was for. The next Send of the same draft reuses the id so the
/// bridge replays its answer instead of making a second session; a changed
/// draft is a different create and gets a fresh id.
typedef UnknownCreate = ({String fingerprint, String requestId});

final newSessionUnknownCreateProvider =
    NotifierProvider<ValueController<UnknownCreate?>, UnknownCreate?>(
      () => ValueController(null),
    );

/// Convert any failed project:start outcome into the generic retryable surface.
Never throwProjectStartFailure(
  String projectId,
  String machineUuid,
  ControlPlaneError? lastError,
) {
  throw StateError('Could not start project $projectId on $machineUuid');
}

class ActiveSessionsBranchSwitchException implements Exception {
  final String targetId;
  final String branch;
  const ActiveSessionsBranchSwitchException({
    required this.targetId,
    required this.branch,
  });

  @override
  String toString() =>
      'ActiveSessionsBranchSwitchException($targetId, $branch)';
}

/// Start action for the New Session page.
///
/// Activates the picker-selected target project so `selectedRegistrationIdProvider`
/// becomes its id, waits for the per-project [ProjectSession] (transport +
/// services) to construct, then creates a fresh session in it, marks it active
/// and leaves new-session mode so the workspace renders. The `session:start`
/// goes out on the way through and is reconciled after the hand-off — the
/// bridge may only have QUEUED it behind an isolated checkout's setup run, so
/// its reply is no longer worth blocking the navigation on.
///
/// This replaces the old "instant create" path (a pending provider consumed by
/// `_bootstrapSessions`): the New Session page now owns the explicit
/// pick-target → configure → Start flow.
///
/// Per-variant activation mirrors `activateDrawerEntryById` in
/// `drawer_entry_row.dart`: a local target goes through [selectProject]; a
/// remote one resolves its machine (cached recent, else the account inventory)
/// and lets the connection supervisor bring that machine's socket up.
///
/// Throws on activation/create failure; callers surface the error. Every
/// non-throwing bail-out instead records a [NewSessionStartAbortReason], and
/// each stage publishes itself to [newSessionStartProgressProvider] — a start
/// that ends with nothing to show must still be able to say why.
Future<void> startNewSession(
  ProviderContainer ref, {
  bool allowActiveSessions = false,
}) async {
  final target = ref.read(selectedTargetProjectProvider);
  if (target == null) return;
  final selection = ref.read(newSessionBranchSelectionProvider);
  final explicitBranch = (selection != null && selection.targetId == target.id)
      ? selection.branch
      : null;
  final isolated = ref.read(newSessionIsolatedProvider);
  final selectedAgent = ref.read(newSessionAgentProvider);
  final selectedMode = ref.read(newSessionModeProvider);
  final approvalPolicy = ref.read(newSessionApprovalPolicyProvider);
  final start = ref.read(newSessionStartProgressProvider.notifier);
  bool intentIsCurrent() {
    final currentTarget = ref.read(selectedTargetProjectProvider);
    final currentSelection = ref.read(newSessionBranchSelectionProvider);
    final currentBranch =
        currentSelection != null && currentSelection.targetId == target.id
        ? currentSelection.branch
        : null;
    return currentTarget?.id == target.id &&
        ref.read(newSessionIsolatedProvider) == isolated &&
        ref.read(newSessionAgentProvider) == selectedAgent &&
        ref.read(newSessionModeProvider) == selectedMode &&
        ref.read(newSessionApprovalPolicyProvider) == approvalPolicy &&
        currentBranch == explicitBranch &&
        !ref.read(newSessionStartCancelRequestedProvider);
  }

  // A Stop press and a form edit both fail intentIsCurrent; only the reason
  // handed to the composer tells the user which one ended the start.
  NewSessionStartAbortReason bailReason() =>
      ref.read(newSessionStartCancelRequestedProvider)
      ? NewSessionStartAbortReason.cancelled
      : NewSessionStartAbortReason.intentChanged;

  // Latched here rather than read back off newSessionStartAbortProvider: the
  // composer's listener CONSUMES an abort the instant it lands (synchronously,
  // before this function resumes), so the provider cannot tell "nothing was
  // recorded" from "recorded, and already said" — and the `finally` below
  // would answer a Stop that was reported a second time.
  var aborted = false;
  // A hand-off deferred until a settings dialog over this canvas closes. A
  // refused start drops it: the canvas keeps the draft and says why. An
  // unconfirmed one keeps it, as the hand-off on the canvas itself stands.
  ProviderSubscription<WorkbenchSurface>? deferredHandOff;
  var refused = false;
  void abort(
    NewSessionStartAbortReason reason, {
    String? detail,
    bool createUnanswered = false,
  }) {
    aborted = true;
    start.abort(reason, detail: detail, createUnanswered: createUnanswered);
  }

  // Set when `session:create` itself went unanswered, as opposed to the start
  // after it: only that case can be sent again under the kept id.
  var createUnanswered = false;

  // The files are held in memory until now; a start that cannot deliver them
  // must say so before it creates anything, not after.
  final attachments = ref.read(newSessionAttachmentsProvider);
  final tooLarge = ref.read(newSessionAttachmentTooLargeProvider);
  if (tooLarge != null) {
    start.abort(
      NewSessionStartAbortReason.createRefused,
      detail: attachmentTooLargeMessage(tooLarge),
    );
    return;
  }
  // DemoTransport.openUpload always fails, so a demo start would create a
  // session and then abort it.
  if (attachments.isNotEmpty && ref.read(demoModeProvider)) {
    start.abort(
      NewSessionStartAbortReason.createRefused,
      detail: 'Files cannot be attached in the demo',
    );
    return;
  }

  // This gate is deliberately checked before doing a shared checkout. An old
  // bridge strips unknown fields, so sending worktree intent without this
  // catalog capability would silently create a shared session.
  if (isolated && !ref.read(newSessionIsolationReadyProvider)) {
    abort(NewSessionStartAbortReason.isolationUnavailable);
    return;
  }

  // Never in the demo. The sample project's branch menu is fixture data
  // (`newSessionBranchCatalogProvider`), so picking one of its branches is
  // ordinary demo navigation — but the checkout's local arm is an `ensureHost()`
  // caller and the demo's target IS a `LocalProject`, so it would spawn the real
  // bridge and check a branch out in whatever directory the fixture names.
  // Skipping costs the user nothing: the create step further down answers with
  // the demo's own refusal either way.
  final willCheckoutBranch =
      !isolated && explicitBranch != null && !ref.read(demoModeProvider);

  final name = ref.read(newSessionNameProvider).trim();
  start.begin(
    // The checkout runs first when there is one, so the status line must open
    // on it rather than flashing the activation copy for a frame.
    phase: willCheckoutBranch
        ? NewSessionStartPhase.switchingBranch
        : NewSessionStartPhase.activating,
    targetId: target.id,
    targetName: target.name,
    deviceName: target.isLocal ? '' : _machineLabelFor(ref, target),
    agentLabel: _agentLabelFor(ref),
    isolated: isolated,
    title: _startTitle(ref, name),
    branch: explicitBranch,
  );
  // Set while a created session is waiting on its files. Released in the
  // `finally` so every exit, thrown ones included, lets auto-start paths
  // through again.
  String? heldSessionId;
  try {
    // 0. If an explicit branch was selected, perform git checkout BEFORE target activation
    if (willCheckoutBranch) {
      try {
        if (target.isLocal) {
          final host = await ref.read(hostControllerProvider).ensureHost();
          final client = HostControlClient(
            port: host.controlPort,
            token: host.token,
          );
          try {
            await client.gitCheckout(
              projectId: target.id,
              projectPath: target.detail,
              branch: explicitBranch,
              allowActiveSessions: allowActiveSessions,
            );
          } finally {
            client.close();
          }
        } else {
          final machineUuid = target.machineUuid ?? baseDeviceUuid(target.id);
          final client = await ref.read(
            controlPlaneClientForProvider(machineUuid).future,
          );
          if (client == null) {
            throw StateError(
              'Machine $machineUuid is offline; cannot switch branch',
            );
          }
          await client.gitCheckout(
            projectId: target.projectId ?? target.id,
            branch: explicitBranch,
            allowActiveSessions: allowActiveSessions,
          );
        }
      } on HostControlException catch (e) {
        if (e.code == 'ACTIVE_SESSIONS') {
          throw ActiveSessionsBranchSwitchException(
            targetId: target.id,
            branch: explicitBranch,
          );
        }
        rethrow;
      } on RpcException catch (e) {
        if (e.code == 'ACTIVE_SESSIONS') {
          throw ActiveSessionsBranchSwitchException(
            targetId: target.id,
            branch: explicitBranch,
          );
        }
        rethrow;
      }

      // The one step of a start that outlives it. Recorded before the next
      // checkpoint can bail, so whatever ends this start says the tree moved.
      start.markBranchSwitched(explicitBranch);

      // Re-verify selected target and branch selection after await
      if (!intentIsCurrent()) {
        abort(bailReason());
        return;
      }
    }

    // 1. Activate the target so `selectedRegistrationIdProvider` points at it.
    start.advance(NewSessionStartPhase.activating);
    final pid = await _activateTargetProject(ref, target);

    if (!intentIsCurrent()) {
      abort(bailReason());
      return;
    }

    // 2. Wait for the per-project ProjectSession (transport + services) to finish
    // constructing before reading any per-project service façade — otherwise the
    // sync `ref.read(sessionsServiceProvider)` below races the async factory.
    start.advance(NewSessionStartPhase.preparing);
    await ref.read(projectSessionProvider(pid).future);
    if (ref.read(selectedRegistrationIdProvider) != pid || !intentIsCurrent()) {
      abort(bailReason());
      return;
    }

    // 3. Create + start the session, then mark it active.
    final svc = ref.read(sessionsServiceProvider);
    final machineLabel = target.isLocal
        ? 'this computer'
        : _machineLabelFor(ref, target);
    final agent = selectedAgent;
    final customCmd = ref.read(newSessionCustomCmdProvider).trim();
    final cliArgs = ref.read(newSessionCliArgsProvider).trim();
    final tool = newSessionAgentToolKey(agent); // null when custom
    // command is only sent for a custom (non-registry) agent
    final command = tool == null && customCmd.isNotEmpty ? customCmd : null;
    // Chat is only valid for agents KNOWN to be chat-capable
    // (agentSupportsChatResolved: the target's advert, then the persisted
    // catalog). Anything else — including an agent nothing has described —
    // launches Terminal regardless of the (disabled) toggle's last-seen value.
    final chatCapable = agentSupportsChatResolved(
      agent,
      wireChatCapable: ref.read(newSessionChatCapableToolsProvider).value,
      descriptor: tool == null ? null : ref.read(agentCatalogProvider)[tool],
    );
    final mode = (tool != null && chatCapable == true)
        ? selectedMode
        : 'terminal';
    final modelCatalogKey = ref.read(newSessionCatalogKeyProvider);
    final modelCaps = mode == 'chat'
        ? ref.read(newSessionModelCapabilitiesProvider)
        : null;
    final modelPicks = newSessionModelPicks(
      modelCaps,
      ref.read(newSessionModelDraftProvider),
      modelCatalogKey,
    );

    // An agent rejection (`ok:false`) comes back as a null result, but a
    // dropped/late reply completes the pending request with a TimeoutException
    // (a throw, not null). Guard the whole create→start block so that thrown
    // case is handled like the null one — the draft survives and the canvas is
    // retryable — rather than escaping `startNewSession` as an unhandled async
    // error. Progress is still cleared by the outer `finally`.
    try {
      start.advance(NewSessionStartPhase.creating);
      final fingerprint = [
        target.id,
        name,
        tool,
        command,
        cliArgs,
        mode,
        approvalPolicy,
        isolated,
        isolated ? explicitBranch : null,
      ].join('\u0000');
      final unknownCreate = ref.read(newSessionUnknownCreateProvider);
      final createId = unknownCreate?.fingerprint == fingerprint
          ? unknownCreate!.requestId
          : const Uuid().v4();
      final SessionEntry? created;
      try {
        created = await svc.create(
          name: name.isEmpty ? null : name,
          tool: tool,
          command: command,
          args: cliArgs.isEmpty ? null : cliArgs,
          mode: mode,
          approvalPolicy: approvalPolicy,
          isolation: isolated ? 'worktree' : 'shared',
          baseBranch: isolated ? explicitBranch : null,
          requestId: createId,
        );
      } on NotConnectedException {
        // Left untouched: this attempt proves nothing about an earlier one
        // that went unanswered under the kept id, which may still have made
        // the session — a fresh id on the next Send could make a second.
        abort(
          NewSessionStartAbortReason.notSent,
          detail: sessionNotSentCopy(machineLabel),
        );
        return;
      } on SessionOperationException {
        ref.read(newSessionUnknownCreateProvider.notifier).set(null);
        rethrow;
      } on Object {
        ref
            .read(newSessionUnknownCreateProvider.notifier)
            .set((fingerprint: fingerprint, requestId: createId));
        createUnanswered = true;
        rethrow;
      }
      ref.read(newSessionUnknownCreateProvider.notifier).set(null);
      // create failed (e.g. session cap reached); stay on the New Session page
      // so the user can retry. Only CREATE keeps the user here — once the
      // session exists it is theirs, and the place to report anything further
      // about it is the session itself. A refusal carrying a reason — the
      // sample project's included — never reaches here: `SessionsService.create`
      // fails its completer with a `SessionOperationException`, which the
      // composer's own catch renders.
      if (created == null) {
        abort(NewSessionStartAbortReason.createRefused);
        return;
      }
      // NOT intentChanged: create already landed, so a session exists on the
      // bridge that this bail leaves unstarted — saying "nothing was created"
      // here would be a lie the user cannot check.
      if (ref.read(selectedRegistrationIdProvider) != pid) {
        abort(NewSessionStartAbortReason.abandonedAfterCreate);
        return;
      }
      final userPrompt = ref.read(newSessionPromptProvider).trim();
      var prompt = userPrompt;
      if (attachments.isNotEmpty) {
        start.advance(NewSessionStartPhase.copying);
        // The session reports `running: false` while its files copy; without
        // the hold a row tap or the workspace bootstrap would start it bare.
        heldSessionId = created.id;
        ref.read(sessionStartHoldProvider.notifier).hold(created.id);
        // No intent re-check from here: the session exists and finishes
        // starting even if the user walks away, as any started session does.
        final paths = await _copyAttachments(
          ref,
          session: await ref.read(projectSessionProvider(pid).future),
          svc: svc,
          created: created,
          attachments: attachments,
          isolated: isolated,
          machine: machineLabel,
          abort: abort,
        );
        if (paths == null) return;
        prompt = appendAttachmentPaths(userPrompt, paths);
      }
      start.advance(NewSessionStartPhase.launching);

      // Sent ahead of the start, and awaited so it leaves first on the same
      // stream: the bridge keeps a pick for a session that has not started and
      // applies it before the opening prompt. A pick that fails to send costs
      // only the choice; the session starts as if nothing had been picked.
      if (modelPicks.isNotEmpty) {
        try {
          final agents = (await ref.read(
            projectSessionProvider(pid).future,
          )).agentSessionService;
          for (final (key, value) in modelPicks) {
            await agents.presetConfig(created.id, key, value);
          }
        } on Object catch (_) {
          // The session already exists: letting this throw would leave it
          // created but never started, for the sake of a model choice.
        }
        final shownModel = modelCaps?.currentModelId;
        if (modelCatalogKey != null && shownModel != null) {
          ref
              .read(capabilityCatalogProvider.notifier)
              .rememberSelection(
                modelCatalogKey,
                modelId: shownModel,
                effortId: modelCaps?.currentEffortId,
              );
        }
      }

      // 4. Send the start, then navigate on it rather than on its reply. An
      // isolated session's start is QUEUED behind the checkout's setup run and
      // answered `ok: true` immediately with `setup.pendingStart` set, so the
      // reply cannot say whether the agent is live — every surface reads that
      // off the session entry instead, and waiting here would only hold the
      // canvas over a session the user is already owed.
      //
      // Sent BEFORE leaveNewSession, deliberately: that remounts WorkspaceShell,
      // whose bootstrap immediately re-lists the sessions and auto-starts the
      // one it adopts if the list says it is stopped. Issuing the start first
      // puts it ahead of that list on the same stream, so the bridge answers
      // with the start already accounted for instead of taking a second one
      // that carries no initialPrompt. That ordering is all a SHARED session
      // needs; an isolated one whose start is queued reports `running: false`
      // for the whole setup run, and the bootstrap's own `sessionStartQueued`
      // guard is what stops it starting over the top.
      // Minted here so a Retry after an unknown outcome resends THIS id and the
      // bridge replays its answer instead of starting the session twice.
      final startId = const Uuid().v4();
      final sessionId = created.id;
      Future<SessionEntry?> sendStart(
        String requestId, {
        Duration? connectWait,
      }) => svc.start(
        sessionId,
        initialPrompt: prompt.isEmpty ? null : prompt,
        raiseRefusal: true,
        requestId: requestId,
        connectWait: connectWait,
      );
      final starting = sendStart(startId);
      final draftAtStart = _draftKey(ref);
      // Nothing else keeps this sentence: the bridge takes it as one-shot argv
      // and the draft is cleared below. Arming Handler happens later, on
      // another surface, and this is what lets that arm carry the user's own
      // words as the session goal instead of none.
      ref
          .read(sessionOpeningPromptsProvider.notifier)
          .remember(created.id, userPrompt);

      // A start survives the user walking away from the canvas, so only steal
      // the focus of someone still standing on it — otherwise the session they
      // navigated to would be yanked away by work they already left behind.
      // Read here rather than after the reply, because this IS the hand-off:
      // TerminalScreen WATCHES activeSessionIdProvider, so setting it is itself
      // the yank, and by the time the reply lands the user has either been
      // moved or deliberately left behind. After a long copy the user may be on
      // New Session for a different project, whose canvas this must not yank.
      final createdId = created.id;
      bool onThisCanvas() =>
          ref.read(workbenchSurfaceProvider) == WorkbenchSurface.newSession &&
          ref.read(selectedRegistrationIdProvider) == pid;
      void handOff() {
        ref.read(activeSessionIdProvider.notifier).set(createdId);
        ref
            .read(analyticsServiceProvider)
            ?.track(
              AnalyticsEvents.sessionOpened,
              props: {'surface': isMobilePlatform ? 'mobile' : 'desktop'},
            );
        // Leaving the canvas REMOUNTS WorkspaceShell (AppShell swaps the whole
        // route), and its bootstrap re-derives the active session from the
        // bridge's `lastUsedAt` ranking. Name the session we just started so
        // that bootstrap adopts it instead of re-deriving: `lastUsedAt`
        // measures ACTIVITY, so a keystroke or an agent notification in another
        // session between `session:start` and the list reply outranks this one
        // and steals the focus the user just asked for.
        ref.read(pendingActiveSessionIdProvider.notifier).set(createdId);
        leaveNewSession(ref);
      }

      if (onThisCanvas()) {
        handOff();
      } else if (ref.read(workbenchSurfaceProvider) ==
              WorkbenchSurface.appSettings &&
          ref.read(paneSurfaceProvider) == WorkbenchSurface.newSession &&
          ref.read(selectedRegistrationIdProvider) == pid) {
        // Settings as a dialog leaves the canvas showing beneath it, so the
        // user has not walked away. Handing off now would close the dialog
        // under them; wait for it to close instead.
        //
        // Closing may land on this project's workspace rather than the canvas:
        // focusing the project for this start recorded a workspace entry,
        // which is where settings backs out to. That is still this hand-off's
        // destination. Anywhere else, or a session chosen meanwhile by a link
        // or a notification, is walking away, and drops it.
        final activeAtDefer = ref.read(activeSessionIdProvider);
        deferredHandOff = ref.listen(workbenchSurfaceProvider, (_, next) {
          if (next == WorkbenchSurface.appSettings) return;
          deferredHandOff?.close();
          deferredHandOff = null;
          // Out of the surface's own notification before writing it again.
          scheduleMicrotask(() {
            final surface = ref.read(workbenchSurfaceProvider);
            if ((surface == WorkbenchSurface.newSession ||
                    surface == WorkbenchSurface.workspace) &&
                ref.read(selectedRegistrationIdProvider) == pid &&
                ref.read(activeSessionIdProvider) == activeAtDefer &&
                ref.read(pendingActiveSessionIdProvider) == null) {
              handOff();
            }
          });
        });
      }

      // 5. A queued start is a SUCCESS; only a bare rejection leaves the draft
      // intact, while a CODED refusal is reported below.
      final SessionEntry? started;
      try {
        started = await starting;
      } on SessionOperationException catch (error) {
        refused = true;
        // Voiced only here, not rethrown: the composer may still be mounted and
        // would toast the same refusal twice.
        reportStartRefusal(ref.read(appToasterProvider), error);
        return;
      } on NotConnectedException {
        // The session already exists, so this cannot abort back to a draft
        // whose next Send would create a second one. Nothing was sent, which is
        // why resending the same id is safe.
        _settleUnconfirmedStart(
          ref,
          target: target,
          machineLabel: machineLabel,
          draftAtStart: draftAtStart,
          sendStart: sendStart,
          startId: startId,
          notSent: true,
        );
        return;
      } on TimeoutException {
        _settleUnconfirmedStart(
          ref,
          target: target,
          machineLabel: machineLabel,
          draftAtStart: draftAtStart,
          sendStart: sendStart,
          startId: startId,
        );
        return;
      } on SessionDownException {
        _settleUnconfirmedStart(
          ref,
          target: target,
          machineLabel: machineLabel,
          draftAtStart: draftAtStart,
          sendStart: sendStart,
          startId: startId,
        );
        return;
      }
      if (started == null) {
        refused = true;
        abort(NewSessionStartAbortReason.startRefused);
        return;
      }
      // The session IS running, so this is not a refusal — but it belongs to a
      // project the user has since left. Say where it went instead of clearing
      // the draft as if they had landed in it.
      if (ref.read(selectedRegistrationIdProvider) != pid) {
        abort(NewSessionStartAbortReason.startedAfterSwitch);
        return;
      }
      // An accepted start consumes the draft. Navigation itself preserves
      // drafts, so failures and a later return to this canvas remain editable.
      resetNewSessionForm(ref);
    } on SessionDownException {
      // The registry failed create/start immediately rather than the bridge
      // ever refusing them — nothing was left in flight to time out, so this
      // gets its own reason instead of collapsing into replyTimedOut below.
      abort(
        NewSessionStartAbortReason.sessionDown,
        createUnanswered: createUnanswered,
      );
    } on TimeoutException {
      // A dropped/late reply is retryable; typed bridge failures reach the
      // composer. Abort so a CREATE timeout doesn't vanish silently.
      abort(
        NewSessionStartAbortReason.replyTimedOut,
        createUnanswered: createUnanswered,
      );
    }
  } finally {
    // A Stop press the flow never reached a checkpoint to observe — because a
    // throw unwound past every one of them — still ended this start at the
    // user's request. Record it here or it dies with the progress it lived on,
    // and the composer's catch arms report a failure the user pre-empted.
    if (!aborted && ref.read(newSessionStartCancelRequestedProvider)) {
      abort(NewSessionStartAbortReason.cancelled);
    }
    if (refused) deferredHandOff?.close();
    start.end();
    final held = heldSessionId;
    if (held != null) ref.read(sessionStartHoldProvider.notifier).release(held);
  }
}

/// Identifies the draft a start was launched from, so an outcome that lands
/// later can tell whether the form still holds it or the user has moved on.
String _draftKey(ProviderContainer ref) => [
  ref.read(selectedTargetProjectProvider)?.id,
  ref.read(newSessionNameProvider),
  ref.read(newSessionPromptProvider),
  ref.read(newSessionAgentProvider),
  ref.read(newSessionCustomCmdProvider),
  ref.read(newSessionCliArgsProvider),
  ref.read(newSessionModeProvider),
  ref.read(newSessionApprovalPolicyProvider),
  ref.read(newSessionIsolatedProvider),
  ref.read(newSessionBranchSelectionProvider)?.branch,
  ref.read(newSessionAttachmentsProvider).length,
  ref.read(newSessionModelDraftProvider),
].join('\u0000');

/// Says the start of an already-created session went unconfirmed (or never
/// left, with [notSent]) and offers to send it again under the same id.
///
/// Voiced through the app-wide toaster and never as an abort: the flow has
/// already navigated to the new session, so the composer that would speak an
/// abort is usually gone, and one that is still mounted must not repeat it.
///
/// The draft is consumed here, as a confirmed start would consume it, because
/// the session it made exists and its create id is spent: a draft left in the
/// form would make a second session on its next Send. The prompt is not lost
/// with it — the Retry carries it, and once this toast is gone so does any
/// other start of the session (`SessionsService.start`). A draft the user has
/// since edited or replaced is theirs and stays. Nothing here or in the Retry
/// moves the focus.
void _settleUnconfirmedStart(
  ProviderContainer ref, {
  required PickerProject target,
  required String machineLabel,
  required String draftAtStart,
  required Future<SessionEntry?> Function(
    String requestId, {
    Duration? connectWait,
  })
  sendStart,
  required String startId,
  bool notSent = false,
}) {
  if (_draftKey(ref) == draftAtStart) resetNewSessionForm(ref);
  final toaster = ref.read(appToasterProvider);
  offerSessionRetry<SessionEntry?>(
    toaster,
    machine: machineLabel,
    // A remote machine's name is its owner's spelling; only the local stand-in
    // is a phrase that needs a capital to open the sentence.
    unknownMessage: notSent
        ? 'Session created but not started — '
              "${target.isLocal ? 'this computer' : machineLabel} isn't "
              'connected.'
        : "${target.isLocal ? 'This computer' : machineLabel} didn't confirm "
              'the start.',
    run: (id) => sendStart(id, connectWait: kUserActionConnectWait),
    requestId: startId,
    onRefused: (error) => reportStartRefusal(toaster, error),
    onRetried: (started) {
      if (started == null) {
        reportStartRefusal(toaster, const SessionOperationException(null, null));
      }
    },
  );
}

/// Copies [attachments] into the created session's checkout one at a time and
/// returns the staged paths, or null after recording the abort.
///
/// A Stop cancels the in-flight upload at once and waits for it to settle
/// before the session is deleted, so nothing is still writing into a checkout
/// that is being removed. Either way the session this start created seconds
/// ago is deleted: starting it without its files would silently drop them.
Future<List<String>?> _copyAttachments(
  ProviderContainer ref, {
  required ProjectSession session,
  required SessionsService svc,
  required SessionEntry created,
  required List<NewSessionAttachment> attachments,
  required bool isolated,
  required String machine,
  required void Function(NewSessionStartAbortReason, {String? detail}) abort,
}) async {
  final start = ref.read(newSessionStartProgressProvider.notifier);
  final progress = ref.read(newSessionCopyProgressProvider.notifier);
  final token = UploadCancelToken();
  final cancelSub = ref.listen<bool>(
    newSessionStartCancelRequestedProvider,
    (_, requested) {
      if (requested) token.cancel();
    },
    fireImmediately: true,
  );
  final uploader = ref.read(newSessionUploaderProvider)(
    session,
    created.checkoutId,
  );
  final paths = <String>[];
  Object? failure;
  var failedName = '';
  try {
    for (var i = 0; i < attachments.length; i++) {
      final a = attachments[i];
      start.setCopyProgress(i + 1, attachments.length);
      progress.set(a.id, AttachProgress.staging(a.fileName));
      try {
        final result = await uploader.upload(
          fileName: a.fileName,
          bytes: a.bytes!,
          mimeType: a.mimeType,
          cancelToken: token,
          onProgress: (sent, total) => progress.set(
            a.id,
            AttachProgress.tick(fileName: a.fileName, sent: sent, total: total),
          ),
        );
        progress.set(
          a.id,
          AttachProgress(fileName: a.fileName, phase: AttachPhase.done),
        );
        paths.add(result.path);
      } catch (e) {
        failure = e;
        failedName = a.fileName;
        break;
      }
    }
  } finally {
    cancelSub.close();
    await uploader.dispose();
    progress.clear();
  }

  final stopped =
      token.isCancelled ||
      ref.read(newSessionStartCancelRequestedProvider) ||
      (failure is UploadException && failure.code == 'CANCELLED');
  if (failure == null && !stopped) return paths;

  start.advance(NewSessionStartPhase.removing);
  String? left;
  try {
    final ack = await svc.delete(
      created.id,
      force: true,
      removeCheckout: isolated ? true : null,
      deleteBranch: isolated ? true : null,
    );
    if (ack != SessionDeleteAck.deleted) {
      left =
          "Antgrid couldn't confirm the session was removed from $machine; "
          'check the sidebar';
    }
  } catch (_) {
    left = 'The session was left on $machine; delete it from the sidebar';
  }

  if (stopped) {
    abort(NewSessionStartAbortReason.cancelled, detail: left);
  } else {
    final why = uploadErrorText(failure!, failedName);
    abort(
      NewSessionStartAbortReason.copyFailed,
      detail: left == null ? why : '$why. $left',
    );
  }
  return null;
}

/// Machine label for the start status line. Mirrors `_remoteMachineLabel` in
/// `recent_session_row.dart` — hostMachineName → pairing label → inventory
/// machineName → displayName — so the status line and the Recents row it
/// becomes name the same machine the same way. The recents pass runs first
/// because an offline machine the inventory has not listed still has a row
/// there.
///
/// Ends on the bare uuid rather than a friendlier guess: an unnamed machine is
/// better shown as its id than folded onto another machine's name.
String _machineLabelFor(ProviderContainer ref, PickerProject target) {
  final uuid = target.machineUuid ?? baseDeviceUuid(target.id);
  String? clean(String? s) =>
      (s != null && s.trim().isNotEmpty) ? s.trim() : null;

  if (ref.exists(recentAgentsProvider)) {
    for (final recent in ref.read(recentAgentsProvider)) {
      if (baseDeviceUuid(recent.agentDeviceId) != uuid) continue;
      // The MATCH ends the recents pass, name or no name — the same machine
      // must not be labelled from the recents here and from the inventory in
      // `_remoteMachineLabel`, or the status line and the Recents row it turns
      // into would name it two different ways.
      return clean(recent.hostMachineName) ?? clean(recent.agentLabel) ?? uuid;
    }
  }
  final inventory = ref.exists(accountAgentsProvider)
      ? ref.read(accountAgentsProvider).value
      : null;
  if (inventory != null) {
    for (final agent in inventory) {
      if (agent.deviceUuid != uuid) continue;
      return clean(agent.machineName) ?? agent.displayName;
    }
  }
  return uuid;
}

/// Human agent name for the status line: the target's advertised tool list
/// first, then the persisted catalog, then the bridge's registry key — showing
/// `kilo` is honest, naming it after some other agent is not.
///
/// Every source is read ONLY where something already holds it. Naming a label
/// is not a reason to CREATE one of these: the tool list probes the target (and
/// spawns the local host to do it) and the catalog hydrates off disk, neither
/// of which a start should trigger. The composer keeps both alive for the whole
/// New Session surface, so in practice they answer.
String _agentLabelFor(ProviderContainer ref) => newSessionAgentLabel(
  ref.read(newSessionAgentProvider),
  ref.exists(newSessionDetectedToolsProvider)
      ? ref.read(newSessionDetectedToolsProvider).value
      : null,
  ref.exists(agentCatalogProvider) ? ref.read(agentCatalogProvider) : null,
);

/// What the optimistic Recents row shows where a real session shows its title.
/// The prompt stands in for an unnamed session because that is what the bridge
/// will name it from anyway.
String _startTitle(ProviderContainer ref, String name) {
  if (name.isNotEmpty) return name;
  final prompt = ref.read(newSessionPromptProvider).trim();
  if (prompt.isEmpty) return 'New session';
  return prompt.split('\n').first;
}

/// Test seam over the private [_activateTargetProject]: the production drill-in
/// flow runs through [startNewSession], but that also creates+starts a session
/// (a full [ProjectSession]); this exposes the activation step alone so its
/// target/return-id contract can be asserted in isolation.
@visibleForTesting
Future<String> activateTargetProjectForTest(
  ProviderContainer ref,
  PickerProject target,
) => _activateTargetProject(ref, target);

/// Activate the picker target (local folder / recent remote / inventory remote),
/// mirroring `activateDrawerEntryById`. Returns the id that
/// `selectedRegistrationIdProvider` resolves to (local projectId or remote
/// agentDeviceId), so the caller can await the right [projectSessionProvider].
Future<String> _activateTargetProject(
  ProviderContainer ref,
  PickerProject target,
) async {
  if (target.isLocal) {
    // Local folder project: bump lastOpenedAt + persist + select, exactly as
    // the LocalProjectEntry branch in drawer_entry_row does.
    final project = ref
        .read(projectsProvider)
        .where((p) => p.projectId == target.id)
        .firstOrNull;
    if (project != null) {
      project.lastOpenedAt = DateTime.now();
      await ref.read(projectsProvider.notifier).upsert(project);
    }
    selectProject(ref, target.id);
    return target.id;
  }

  // Remote target: machineUuid + projectId are populated (Tasks 1–3).
  //
  // The phase is published from a callback THIS caller supplies rather than by
  // the activation helper itself: that helper is shared with the drawer's
  // remote-row tap, navigation stays unlocked during a start, and a write from
  // there would let an unrelated tap fast-forward this start's phase (`advance`
  // refuses rewinds, not foreign forward jumps). Only this caller is a New
  // Session start.
  //
  // It fires where `connecting` actually begins — after `project:start` is on
  // the wire — because everything before it (resolving the machine, opening its
  // control-plane socket, the promote itself) is `activating`, and publishing
  // `connecting` up here instead superseded `activating` in the same
  // synchronous turn: no frame ever painted it, so "Waking <machine>…" was
  // copy the user could not see.
  return openRemoteProjectForActivation(
    ref,
    machineUuid: target.machineUuid!,
    projectId: target.projectId!,
    onAwaitingRunning: () => ref
        .read(newSessionStartProgressProvider.notifier)
        .advance(NewSessionStartPhase.connecting),
  );
}

/// Opens a remote advertised project for ACTIVATION (focus): pairs the machine,
/// ALWAYS sends `project:start` (the promote trigger; idempotent for an
/// already-dialable core), and sets [selectedTargetProvider] to the per-project
/// [RemoteProject]. Returns the compound `<uuid>.<projectId>` registrationId the
/// caller awaits as the focus id. We never branch on the advert before sending —
/// the host gates the advert's `running` on a real relay register, so a stale
/// read can't cause us to skip a needed promote.
///
/// Shared by the New Session start flow ([_activateTargetProject]) and the
/// drawer's remote session-row tap, so both reach a live project the same way —
/// a session tap on a cold (advertised-but-not-warm) project would otherwise
/// silently no-op (see `drawer_entry_row.dart`).
///
/// Pairing is MACHINE-level: resolve the recent/inventory by the bare machine
/// uuid, but the SELECTED target + returned id are the per-project compound. The
/// transport for regId opens its own project socket; the machine keypair
/// (baseDeviceUuid(regId) == machineUuid) signs its handshake.
/// [onAwaitingRunning] fires once `project:start` has been accepted and the
/// only thing left is the host's advert — the boundary a caller narrating this
/// wait needs, and null for callers that narrate nothing.
Future<String> openRemoteProjectForActivation(
  ProviderContainer ref, {
  required String machineUuid,
  required String projectId,
  void Function()? onAwaitingRunning,
}) async {
  final regId = RemoteProject(
    machineUuid: machineUuid,
    projectId: projectId,
  ).registrationId; // "<uuid>.<projId>"

  // No pairing step: the control-plane read below is what declares the machine
  // socket wanted, and the supervisor owns the dial + session handshake from there.
  // Await the inventory when we hold no cached coordinates, so a still-loading
  // inventory isn't mistaken for "machine unknown".
  final recent = ref
      .read(recentAgentsProvider)
      .where((r) => baseDeviceUuid(r.agentDeviceId) == machineUuid)
      .firstOrNull;
  if (recent == null) {
    final inventory = await ref.read(accountAgentsProvider.future);
    if (!inventory.any((a) => a.deviceUuid == machineUuid)) {
      throw StateError('Selected remote machine $machineUuid is unavailable');
    }
  }

  // ALWAYS send project:start before opening the project stream — never gate
  // on the advert. Activation is idempotent, and awaitProjectRunning waits for
  // the host's post-start advert before the project stream is opened.
  final cpClient = await ref.read(
    controlPlaneClientForProvider(machineUuid).future,
  );
  if (cpClient == null) {
    throw StateError('Machine $machineUuid is offline; cannot start project');
  }
  try {
    await cpClient.startProject(projectId);
  } on RpcException {
    // A control send failure uses the same generic retry surface as an advert
    // timeout; neither changes native connection policy.
    throwProjectStartFailure(
      projectId,
      machineUuid,
      cpClient.currentState.lastError,
    );
  }
  onAwaitingRunning?.call();
  final ok = await awaitProjectRunning(cpClient, projectId);
  if (!ok) {
    throwProjectStartFailure(
      projectId,
      machineUuid,
      cpClient.currentState.lastError,
    );
  }

  ref
      .read(selectedTargetProvider.notifier)
      .set(RemoteProject(machineUuid: machineUuid, projectId: projectId));
  return regId;
}

/// Lazily prepares a remote project for the DRAWER's per-project expand and
/// fetches its session list ONCE — WITHOUT changing the focused project (the
/// drawer is a passive peek, not an activation) and WITHOUT starting the
/// project. Pairs the machine so the control-plane socket is live, then reads
/// the persisted session list over the control plane (`sessions.list`) and
/// writes it through to `cachedSessionsProvider`, which `sessionsForEntryProvider`
/// renders.
///
/// The data plane (and `project:start`/promotion) is reserved for focus/
/// activation — expanding a row never warms a core or runs a stopped project's
/// startup terminals. `running` flags read false here (disk carries no runtime
/// state); the live list is fetched on focus.
///
/// `autoDispose` so each expand re-pulls fresh and the in-flight fetch drops on
/// collapse. Keyed by `regId` ALONE.
final drawerProjectSessionsProvider = FutureProvider.autoDispose.family<void, String>((
  ref,
  regId,
) async {
  final machineUuid = baseDeviceUuid(regId);
  // Needs a compound `<machineUuid>.<projectId>` id. baseDeviceUuid returns the
  // input unchanged when there is no dot, so a bare id would make the substring
  // below throw RangeError — fail with a clear message instead.
  if (machineUuid == regId) {
    throw StateError(
      'drawer session peek needs a <machineUuid>.<projectId> id, got "$regId"',
    );
  }
  final projectId = regId.substring(machineUuid.length + 1);

  // 1. The machine must be one we can reach. The control-plane read in step 2
  // declares its socket wanted (the supervisor dials and handshakes); all this
  // needs to do is fail early on a machine we hold no coordinates for, without
  // mistaking a still-loading inventory for an empty one.
  final recent = ref
      .read(recentAgentsProvider)
      .where((r) => baseDeviceUuid(r.agentDeviceId) == machineUuid)
      .firstOrNull;
  if (recent == null) {
    final inventory = await ref.read(accountAgentsProvider.future);
    if (!inventory.any((a) => a.deviceUuid == machineUuid)) {
      throw StateError('Remote machine $machineUuid is unavailable');
    }
  }

  // 2. Fetch the session list over the CONTROL PLANE — no data-plane socket, no
  // project:start. An RpcException (NOT_ALLOWED / timeout) surfaces as the
  // provider's error state, which the drawer renders as a tap-to-retry hint.
  final cp = await ref.read(controlPlaneClientForProvider(machineUuid).future);
  if (cp == null) {
    throw StateError('Machine $machineUuid is offline');
  }
  final sessions = await cp.listSessions(projectId);

  // 3. Write through to the cache the drawer renders from
  // (sessionsForEntryProvider(regId) → cachedSessionsProvider(regId)).
  await ref.read(cachedSessionsStoreProvider).put(regId, sessions);
}, retry: noProviderRetry);

/// Waits until [client] reports [projectId] as running, or fails.
/// Returns true on running; false on a control-plane error or [timeout].
/// Does NOT throw — the caller stays on the picker on any false.
Future<bool> awaitProjectRunning(
  ControlPlaneClient client,
  String projectId, {
  Duration timeout = const Duration(seconds: 30),
}) async {
  bool isRunning(ControlPlaneState s) =>
      s.projects.any((p) => p.projectId == projectId && p.running);
  if (isRunning(client.currentState)) return true;

  final errorAtStart = client.currentState.lastError;
  final completer = Completer<bool>();
  late final StreamSubscription sub;
  sub = client.stateStream.listen((s) {
    if (isRunning(s)) {
      if (!completer.isCompleted) completer.complete(true);
    } else if (!identical(s.lastError, errorAtStart) && s.lastError != null) {
      // A control-plane error arrived after we sent (NOT_ALLOWED / UNKNOWN_PROJECT
      // / OPEN_FAILED). There is no per-verb correlation id, but we only ever have
      // one start in flight, so any fresh error is ours.
      if (!completer.isCompleted) completer.complete(false);
    }
  });
  try {
    return await completer.future.timeout(timeout, onTimeout: () => false);
  } finally {
    await sub.cancel();
  }
}
