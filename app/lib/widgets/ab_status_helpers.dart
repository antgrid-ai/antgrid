import 'dart:async';

import 'package:antgrid_relay_client/antgrid_relay_client.dart'
    show RpcException;

import '../connection/supervisor_state.dart';
import '../design/ab_status_tone.dart';
import '../launcher/host_control_client.dart' show HostControlException;
import '../models/terminal_models.dart';
import '../project/checkout_readiness.dart';
import '../services/pending_reply.dart' show SessionDownException;
import '../services/sessions_service.dart' show SessionOperationException;

/// Maps [SupervisorStatus] to a (tone, label) pair for status surfaces —
/// the ladder itself, not the raw socket phase, since only the ladder knows
/// whether the agent is actually on the other end.
(AbStatusTone, String) connectionDisplayInfo(SupervisorStatus status) {
  return switch (status) {
    // Reports the MACHINE socket, not the workspace — see readinessDisplayInfo
    // for "is the checkout usable". Reaches only a screen-reader label today
    // (_MachineOnlineDot); a visible "Connected" here would misstate a machine
    // that is up but whose checkout has not painted anything yet.
    Connected() => (AbStatusTone.success, 'Machine linked'),
    Climbing(:final rung) => (AbStatusTone.warning, _rungLabel(rung)),
    Blocked(:final reason) => (
      AbStatusTone.danger,
      blockReasonPresentation(reason).statusLabel,
    ),
    Released() => (AbStatusTone.disabled, 'Disconnected'),
  };
}

/// [Climbing.rung] names the highest rung already SATISFIED, so each label here
/// is the rung ABOVE it — the work actually in progress. Naming the satisfied
/// rung instead would report "Authenticating" for the whole agent-absent
/// window, which is the longest stall a user hits and the one this surface
/// exists to distinguish from socket auth.
String _rungLabel(ConnRung rung) => switch (rung) {
  ConnRung.wanted => 'Locating agent',
  ConnRung.coords => 'Connecting to peer',
  ConnRung.payload => 'Establishing session',
  // No rung above `established`: the supervisor emits Connected once it is
  // satisfied, so this arm is unreachable and must not claim a specific step.
  ConnRung.established => 'Connecting',
};

class BlockReasonPresentation {
  const BlockReasonPresentation({
    required this.statusLabel,
    required this.connectFailure,
    required this.workspaceHeadline,
    required this.workspaceTip,
    required this.retryLabel,
    required this.interruptsWorkspace,
  });

  final String statusLabel;
  final String connectFailure;
  final String workspaceHeadline;
  final String workspaceTip;
  final String retryLabel;
  final bool interruptsWorkspace;
}

BlockReasonPresentation blockReasonPresentation(
  BlockReason reason,
) => switch (reason) {
  BlockReason.licenseExpired => const BlockReasonPresentation(
    // No plan wording: the relay never branches on tier, so LICENSE_EXPIRED
    // means a lapsed or superseded token, which a fresh sign-in fixes. Naming
    // a plan here also contradicts store listings that sell no plan.
    statusLabel: 'Sign-in needed',
    connectFailure: 'Connect failed: this device needs a fresh sign-in.',
    workspaceHeadline: 'this device\'s sign-in has lapsed',
    workspaceTip:
        'The relay declined this connection\'s access token. Retry to mint '
        'a fresh one; if that fails, sign out and back in on this device.',
    retryLabel: 'retry',
    interruptsWorkspace: true,
  ),
  BlockReason.deviceRevoked => const BlockReasonPresentation(
    statusLabel: 'Device revoked',
    connectFailure: "Connect failed: this device's access was revoked.",
    workspaceHeadline: 'the relay would not accept this device',
    workspaceTip:
        'The relay rejected this device\'s access token — it was removed '
        'from your account, or this build is pointed at a different server. '
        'Check you are signed in on the right account, '
        'then sign out and back in to re-provision this device and Retry.',
    retryLabel: 'retry',
    interruptsWorkspace: true,
  ),
  BlockReason.handshakeFailing => const BlockReasonPresentation(
    statusLabel: 'Handshake failing',
    connectFailure: 'Connect failed: could not verify that machine.',
    workspaceHeadline: 'the encrypted session could not be established',
    workspaceTip:
        'The agent answered but the session handshake kept failing — usually '
        'a host that re-provisioned its identity. Retry; if it persists, '
        'forget the machine and pair it again.',
    retryLabel: 'retry',
    interruptsWorkspace: false,
  ),
  BlockReason.peerRejected => const BlockReasonPresentation(
    statusLabel: 'Connection rejected',
    connectFailure:
        'Connect failed: remote access or the peer connection was rejected.',
    workspaceHeadline: 'the remote connection was rejected',
    workspaceTip: 'Check device access and the remote machine before retrying.',
    retryLabel: 'retry',
    interruptsWorkspace: true,
  ),
};

/// Human copy for a structured bridge/relay refusal, keyed by error CODE —
/// never by matching message text, which is the bridge's wording and not a
/// contract. Returns null for codes without dedicated copy so each surface
/// keeps its own fallback (usually the raw message).
String? friendlyErrorCopy(String? code) => switch (code) {
  // The bridge refuses every project verb with NOT_ALLOWED while the machine's
  // remote-access switch is off; its raw "mobile access is disabled on this
  // machine" names neither the switch nor where to find it.
  'NOT_ALLOWED' =>
    'Remote access is off on this machine. Turn it on in Antgrid on that '
        'computer — the Remote chip in the title bar.',
  // Same cause, and same no-plan wording, as the licenseExpired presentation.
  'LICENSE_EXPIRED' =>
    'This device\'s sign-in has lapsed. Retry, or sign out and back in.',
  // Isolated-session refusals (WorktreeErrorCode in
  // `bridge/src/worktrees/worktree-manager.ts`). An arm here REPLACES the
  // bridge's own message, so a code earns one only where a single sentence is
  // true of every producer. CONFLICT and CREATE_FAILED are deliberately absent:
  // each spans causes as unlike as a locked checkout and a repository with no
  // commit, so one sentence could only be vague enough to hide the actionable
  // one, and the raw message says which. DIRTY and UNPUSHED are absent too —
  // those are answered by the delete ladder's second question, and copy here
  // would turn a recoverable prompt into a dead end. Every arm names the
  // session's worktree, the user-facing term for an own-worktree session.
  //
  // Every producer is registration- or availability-shaped (no longer
  // registered, manager or project path unavailable) rather than "the files are
  // gone", and three of the five fire on the delete path — so this must not
  // send the user back to delete.
  'WORKTREE_MISSING' =>
    'Antgrid can no longer reach this session\'s worktree.',
  // Claims no cause: one producer throws after the workspace was already
  // removed and only the branch delete failed, another when the session would
  // not stop.
  'WORKTREE_DELETE_FAILED' => 'Antgrid couldn\'t finish deleting this session.',
  // The producer is a build-time kill switch (WORKTREE_SESSIONS_SUPPORTED), not
  // a version gate — updating cannot clear it.
  'WORKTREE_UNSUPPORTED' =>
    'This machine\'s Antgrid can\'t create sessions with their own worktree.',
  // Also produced by the plain branch RPC, and any banner code is rendered
  // through here, so it must not mention isolation.
  'NOT_GIT_REPOSITORY' => 'This project isn\'t a Git repository.',
  'UNKNOWN_BASE_BRANCH' =>
    'That base branch doesn\'t exist in this repository. Pick another one.',
  // One producer rejects ANY absolute path, including one well inside the
  // project, so the rule is "relative", not "inside". Names the key to edit
  // because the machine holding it may not be the one reading this.
  'WORKTREE_WORKING_DIR_UNSAFE' =>
    'This session\'s agent.workingDir must be a path relative to the session\'s '
        'worktree. Fix it in antgrid.yaml on that machine.',
  _ => null,
};

/// One refusal, rendered: dedicated copy for [code], else the bridge's own
/// [message], else [fallback].
///
/// The precedence is the contract. A code that has dedicated copy is never shown
/// the bridge's raw wording — the arm exists precisely because that wording is
/// wrong for the reader — and a code without one is never shown a generic
/// sentence while the bridge has said something specific. [fallback] covers a
/// transport-shaped refusal carrying neither.
String sessionRefusalCopy(String? code, String? message, String fallback) =>
    friendlyErrorCopy(code) ?? message ?? fallback;

/// [sessionRefusalCopy] for whatever a `catch` or an `AsyncError` holds: the
/// refusal a machine sent, a sentence for a reply that never came, else
/// [fallback].
///
/// Never the error's `toString()`, which for most exceptions is a class name
/// wrapped around a developer string. Codes the app mints itself carry such a
/// string as their message (`BAD_RESPONSE` holds the malformed JSON), so those
/// fall back too: only a message the bridge wrote for the user is shown.
String caughtErrorCopy(Object error, String fallback) => switch (error) {
  RpcException(code: 'E_TIMEOUT') || TimeoutException() => _noAnswerCopy,
  RpcException(:final code, :final message) ||
  HostControlException(:final code, :final message)
      when !_appMintedCodes.contains(code) =>
    sessionRefusalCopy(code, message.isEmpty ? null : message, fallback),
  SessionOperationException(:final errorCode, :final message) =>
    sessionRefusalCopy(errorCode, message, fallback),
  // Its toString is written as a sentence for exactly this use.
  SessionDownException() => error.toString(),
  _ => fallback,
};

const _noAnswerCopy = "The machine didn't answer. Try again.";

const _appMintedCodes = {
  'BAD_RESPONSE',
  'TRANSPORT',
  'UNKNOWN',
  'E_SEND_FAILED',
};

/// Copy for a machine whose advert lists no projects, keyed by the tri-state
/// machine-level `remoteAccessEnabled` flag: `false` is the machine's
/// remote-access switch (the NOT_ALLOWED verb refusal's copy — one switch, one
/// wording, and the arm is a literal above so the `!` cannot fire), `true` a
/// genuinely empty catalog, and `null` (no advert / flag-less older bridge)
/// the neutral offline copy. Shared by the projects drawer and the New Session
/// picker so the two surfaces can never describe the same machine two ways.
String emptyAdvertHint(bool? remoteAccessEnabled) =>
    switch (remoteAccessEnabled) {
      false => friendlyErrorCopy('NOT_ALLOWED')!,
      true => 'No projects on this machine yet',
      null => 'Machine offline',
    };

/// A machine's installed-agents lookup, still running and failed. Shared by the
/// fork dialog and the New Session agent menu, which ask the same question.
const agentsCheckingCopy = 'Checking installed agents…';
const agentsUnlistedCopy = "Couldn't list installed agents.";

/// A connected machine that did not answer with its project list.
const projectsUnlistedCopy = "Couldn't list this machine's projects.";

/// Maps [TerminalSessionState] to a status tone for the leading dot.
///
/// Green/red/grey and NOT the agent tones an agent session row uses for what
/// looks like the same three states: a terminal is a process, so "running" is
/// genuinely the good outcome and pairs against a red "exited". An agent that
/// stopped has simply finished a turn — nothing failed — which is why that side
/// paints rest as [AbStatusTone.agentIdle] and never as success/danger. Don't
/// unify the two on the strength of the shared word "running".
AbStatusTone sessionStateTone(TerminalSessionState state) {
  return switch (state) {
    TerminalSessionState.running => AbStatusTone.success,
    TerminalSessionState.exited => AbStatusTone.danger,
    TerminalSessionState.starting => AbStatusTone.disabled,
  };
}

/// Reports whether the FOCUSED CHECKOUT is usable. Its counterpart
/// connectionDisplayInfo reports whether a MACHINE is reachable; the two answer
/// different questions and must not be substituted for one another.
///
/// Every tone here is rendered as readable text, so `disabled` is deliberately
/// absent: it resolves to iconMuted, whose 3:1 floor is a glyph bar, not a body
/// text bar.
(AbStatusTone, String) readinessDisplayInfo(CheckoutReadiness r) => switch (r) {
  CheckoutReadiness.cold => (AbStatusTone.muted, 'Not connected'),
  // Callers with a SupervisorStatus in hand should prefer
  // connectionDisplayInfo's block reason, which names the specific block.
  CheckoutReadiness.blocked => (AbStatusTone.danger, 'Blocked'),
  CheckoutReadiness.reachingMachine => (
    AbStatusTone.warning,
    'Reaching machine',
  ),
  CheckoutReadiness.openingSession => (AbStatusTone.warning, 'Opening session'),
  CheckoutReadiness.loadingScreen => (AbStatusTone.warning, 'Loading terminal'),
  // Names the AGENT, not a terminal: this is "no agent:status ever arrived",
  // so the checkout has no terminals to have failed. The per-terminal strip's
  // "couldn't load this terminal" is a different condition and the two can be
  // on screen together.
  CheckoutReadiness.stalled => (AbStatusTone.danger, "Couldn't reach agent"),
  CheckoutReadiness.ready => (AbStatusTone.success, 'Ready'),
};
