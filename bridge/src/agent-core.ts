import { memoryMcpCommandForLaunch } from "./agent-host";
import {
  isCurrentLead, isHandedOver, isLeadRow, leadOwned, LeadRefusal, LEAD_TOOL_SPECS,
  type LeadGuardContext, type LeadServiceHost, type WorkerPermissionInfo,
} from "./lead/contracts";
import { leadEnabled } from "./lead/enabled";
import { LeadPushPlanner } from "./lead/push";
import type { ComposedPush } from "./push/compose";
import { createLeadService, staticLeadToolStatus, type LeadService } from "./lead/service";
import { leadVerbRefusal } from "./lead/session-guards";
import { BackgroundWaits } from "./lead/stall";
import { leadInstructions } from "./lead/instructions";
import { readSavedHistory } from "./lead/saved-history";
import {
  createLeadStateEmitter, FAIL_CLOSED_GUARD_CONTEXT, guardVerbOf, lastAssistantReport, LeadRequestReplay, permissionInfoFrom,
  refusalReply, runningTransitions, type LeadResultBody,
} from "./lead/core-binding";
import { evalLeadScriptPath, scriptedLeadDriverFor, type ScriptedDriverRole } from "./lead/eval-drivers";
import { leadViolationCode } from "antgrid-agents/lead-profile";
import type { DriverExit } from "antgrid-agents/contracts";
import { resolveMcpCommand } from "./hook-command";
import { TerminalClipboardRouter, type ClipboardOwner } from "./terminal-clipboard/router";
import { TerminalClipboardMessageSchema, CLIPBOARD_INBOUND_TYPES, type ClipboardContext } from "./terminal-clipboard/protocol";
import { readHostClipboard } from "./terminal-clipboard/host-reader";
import { isClipboardUserInput } from "./terminal-clipboard/interaction";
import { agentRuntime } from "./agent-runtime";
import { z } from "zod";
import { VERSION } from "./version";
import { join } from "node:path";
import { spawn, type ChildProcess } from "node:child_process";
import { logger } from "./logger";
import { captureBridgeError } from "./crash-reporting";
import { errorName, lineKey } from "./line-key";
import { selfMachineLabel, selfMachineName } from "./machine-label";
const log = logger.child({ component: "agent-core" });
// A machine's project streams share each physical viewer's terminal budget.
const terminalConnectionBudgets = new Map<ClientKey, { bytes: number; users: number }>();
import { TerminalManager, type TerminalSpawnConfig } from "./terminal-manager";
import { StatusShadowTracker } from "./status-shadow-tracker";
import { shadowAgent } from "./status-shadow";
import {
  TerminalFrameHub, TerminalViewerConnection,
  type TerminalAddress, type TerminalViewerTransport,
} from "./terminal-frames/delivery";
import { createKeyedLock } from "./keyed-lock";
import {
  hasTypedContent,
  isCtrlC,
  isLoneEsc,
  isSubmitKeystroke,
  isTerminalReport,
  opensCommandLine,
  submittedLine,
} from "./keystrokes";
import { transcriptInterruptFor } from "antgrid-agents/builtins";
import { authoredText } from "antgrid-agents/handoff";
import { memoryRegistered } from "antgrid-agents/memory-guidance";
import { createInterruptConfirmer, type InterruptConfirmDeps } from "./interrupt-confirm";
import { HOOK_ALIVE_PROBE_MS, HookAliveProbe } from "./hook-alive-probe";
import type { ProgramStatus } from "./notification-scanner";
import { programStatusSignal } from "./program-status";
import { AGENT_GRACE_MS, killChildTree, processGroupSpawn } from "./terminal-session";
import { createConnState, type ConnState } from "./conn-state";
import type { PeerSessionView, SendTarget, TerminalStreamHooks } from "./project-streams";
import { FileWatcher, unresolvedResolvePathReply } from "./file-watcher";
import { linkHistoryRows } from "./terminal-links/history-links";
import type { LinkBases } from "./terminal-links/resolver";
import { FileUploadManager, type UploadResultFields, type UploadStreamServer } from "./file-upload";
import { FileSearcher } from "./file-search";
import { FileFinder } from "./file-find";
import { PortDetector } from "./port-detector";
import { TunnelManager, type TunnelStreamServer } from "./tunnel-manager";
import type { SendOutcome } from "./peer/stream-records";
import { type DeviceIdentity } from "./device";
import { displayStartupBanner } from "./banner";
import { loadConfig, findConfigFile, projectName, type AbConfig } from "./config";
import { buildConfigFromBootstrap, consoleBootstrapIO, writeConfigYaml } from "./bootstrap";
import { resolveAgent, listKnownTools, oscTitleForNaming, isOscTitleUnusable } from "./agent-runtime";
import { augmentAgentLaunch } from "./agent-runtime";
import { createSessionBusApi, type SessionBusApi } from "./session-bus/api";
import type { BusRequestResult } from "./session-bus/bus-requests";
import type { SessionDirectory } from "./session-bus/directory";
import { removeSessionBusSession } from "./session-bus/store-fs";
import { SessionBusCoordinator, type SessionBusEvent, type SessionBusSelf } from "./session-bus/coordinator";
import { lineForEvent } from "./session-bus/deliver-event";
import { isRefusal } from "./session-bus/errors";
import { neutralizeFenced } from "./session-bus/delivery";
import type { BusInjectOutcome, QueuedLine } from "./session-bus/delivery-queue";
import { agentNotification, bridgeNotification, CHECKOUT_VARIABLE_MESSAGE_TYPES, createMessage, LeadRequestWire, PREVIEW_CHANNEL_MESSAGE_TYPES, readRpcDeadlineMs, type AbMessage, type RpcRequest, type SessionEntry, type WorkStatus } from "./protocol";
import { startApiServer, type ApiServerHandle } from "./api-server";
import { resolveSchedulerCaller, type SchedulerCallerDeps } from "./scheduler-caller";
import { SchedulerRefusal, type SchedulerForAgent } from "./scheduler/agent";
import { MemoryError } from "antgrid-memory";
import { ClientViewStateMessage, MemoryRequestMessage } from "./protocol";
import { chatMemoryGuidance, memoryFailure, resolveMemoryCaller, type MemoryCallerDeps, type MemoryForAgent, type MemoryForApp } from "./memory";
import { MessageBus, clientKeyOf, type Channel, type ClientKey, type InboundSource } from "./message-bus";
import { resolveAbDir } from "./antgrid-dir";
import { computeProjectId } from "./project-id";
import { loadPairedPhones, type PairedPhonesStore } from "./paired-phones";
import { readMachineStats, type DeviceStatsStore } from "./device-stats";
import { ConfigController } from "./config-controller";
import { detectAvailableTools } from "./tool-detector";
import { modelwatch } from "./modelwatch";
import { SessionManager, SessionVerbError, isDefaultSessionName, type SessionLaunchSpec, type DeleteSessionOptions, type ScheduledSessionSpec, type ScheduledSessionIdentity, type ScheduledSessionObservation, type PreparedScheduledSession } from "./session-manager";
import { WorktreeError } from "./worktrees/worktree-manager";
import { WorktreeManager } from "./worktrees/worktree-manager";
import { CheckoutStore } from "./worktrees/checkout-store";
import { resolveProject } from "./worktrees/project-resolver";
import { CheckoutRuntimeRegistry } from "./worktrees/checkout-runtime-registry";
import type { CheckoutRecord, CheckoutSetupProgress } from "./worktrees/checkout-types";
import { CheckoutSetupRunner, setupTerminalId } from "./worktrees/checkout-setup";
import { SessionNamer } from "./session-namer";
import { resolveStructuredTitle } from "./agent-runtime";
import { buildTitleContext, generateTitleFromContext, type TitleGeneration } from "./agents/title-generate";
import { TitleAttempts, type TitleOutcome } from "antgrid-agents/title-attempts";
import { AGENTS, agentSpec, BY_HOOK_NAME, isChatCapableTool, reportsTurnStart } from "./agent-runtime";
import { OpenAgentPrompts } from "./agents/open-prompts";
import { alertChannelEnv, HookAlertTwins } from "./agents/project-hook-alerts";
import { createDispatchAdapter, createPtyAdapter } from "./session-inject/session-adapter";
import { createStructuredAdapter, renderSnapshotText } from "./session-inject/structured-adapter";
import { dispatchRpc } from "./rpc/methods";
import type { RpcStreamServer } from "./rpc/rpc-stream-server";
import { snapshotAsksFor } from "./rpc/state-snapshot";
import { StructuredAgentManager } from "./structured/structured-manager";
import { pageTranscriptFrames } from "./structured/transcript-pages";
import { IdempotencyCache, type IdempotencyClaim } from "./idempotency-cache";
import { TOOL_UPDATE_SPECS, createToolUpdateChecker, execToolUpdate, execToolVersion, parseAgentVersion, runAgentUpdate, updateSpecFor } from "./update/specs";
import { forgetGitScanMemos, getGitStatus, gitCommit, gitDiscard, gitStage, gitUnstage, type GitFileEntry } from "./git";
import { runGit } from "./git-spawn";
import { listLocalBranches, checkoutLocalBranch, checkBranchAgainstRemote } from "./git-branches";
import { getGitLog, getCommitFiles, getCommitFileDiff } from "./git-log";
import { gitPull, gitPush, readSyncState, EMPTY_SYNC_STATE, type GitSyncState } from "./git-sync";
import { GitScheduler, type GitJobPriority } from "./git-scheduler";
import { GitDirWatcher, resolveGitDirs, type GitDirs } from "./git-dir-watcher";
import {
  createGitPollCadence,
  noteGitPollResult,
  resetGitPollCadence,
  shouldRunPollTick,
  type GitPollCadence,
} from "./git-poll-cadence";
import { WORKTREE_SESSIONS_SUPPORTED } from "./worktree-capability";

/** Hand the event loop one full turn. `setImmediate` fires in libuv's check
 *  phase, i.e. AFTER poll, so pending loopback accepts and reads are serviced
 *  before we resume — a microtask (`await Promise.resolve()`) would not be.
 *  Placed before each checkout's synchronous file-tree walk: bun runs one JS
 *  thread, a project open walks the repo AND every managed worktree, and back
 *  to back those walks outlast the app's 2s `project:list` liveness ping, which
 *  reaps a healthy host mid-open (see file-watcher.ts's startWatching note). */
const yieldToEventLoop = () => new Promise<void>((r) => setImmediate(r));

type CheckoutAgentSpec = {
  command: string;
  name: string;
  args?: string[];
  workingDir?: string;
};

interface PublishGitOptions {
  forceStatus?: boolean;
  sync?: boolean;
}

/** All filesystem-sensitive state for one checkout. Repository-wide session,
 * the session and structured-agent coordinators intentionally live outside it. */
interface CheckoutRuntime {
  checkout: CheckoutRecord;
  config: AbConfig;
  agentSpec: CheckoutAgentSpec;
  configController: ConfigController;
  fileWatcher: FileWatcher | null;
  fileSearcher: FileSearcher | null;
  fileFinder: FileFinder | null;
  uploadManager: FileUploadManager | null;
  portDetector: PortDetector | null;
  tunnelManager: TunnelManager | null;
  runningCommands: Map<string, ChildProcess>;
  cachedGitBranch: string | null;
  cachedGitFiles: GitFileEntry[];
  /** Ahead/behind against the upstream REF. Refreshed alongside the git status
   * it rides with, which is only affordable because [readSyncState] reaches no
   * remote — a probe here would be one network round trip per checkout every
   * 10s on the backstop poll alone. */
  cachedGitSync: GitSyncState;
  /** One serialization of the two caches above, recomputed wherever
   *  [refreshGitStatus] applies a winning ticket: its "did this read move
   *  anything" answer, which steps the poll ladder. Never what decides a send
   *  — see [publishGitState]. */
  gitReadFingerprint: string;
  gitBranchInterval: ReturnType<typeof setInterval> | null;
  /** Backoff state for [gitBranchInterval]'s backstop poll — see
   *  git-poll-cadence.ts. A skipped tick spawns nothing, so slowing the poll
   *  adds no teardown surface: the timer set [stopCheckoutServices] clears is
   *  unchanged. */
  gitPoll: GitPollCadence;
  /** Background `git fetch` while some client has this checkout's Git tab on
   * screen — see [syncGitVisibility]. Its own timer, on a much longer period
   * than [gitBranchInterval]: that one is a cheap LOCAL read, this one reaches
   * the network. */
  gitFetchInterval: ReturnType<typeof setInterval> | null;
  /** The fetch was wanted before any sync state had been read, so whether the
   *  branch is tracked (fetchable) was still unknown; the first read asks. */
  gitFetchAwaitingRead: boolean;
  gitRefreshTimer: ReturnType<typeof setTimeout> | null;
  /** Whether a client leases this checkout — see [visibleCheckouts]. Only a
   *  visible checkout spends background git; any other only marks
   *  [gitDirty] and is read once when it next becomes visible. */
  gitVisible: boolean;
  /** Something moved (worktree, git dir, an agent turn, a fetch) while nobody
   *  was looking. Cleared when a read STARTS, so a change during the read
   *  keeps it set. */
  gitDirty: boolean;
  /** When the last read was applied (ms epoch); 0 = never. */
  gitReadAt: number;
  gitDirs: GitDirs | null;
  gitDirWatcher: GitDirWatcher | null;
  stopFetchedListener: (() => void) | null;
  /** The git block of the last `agent:status` published from this runtime.
   *  `agent:status` is costly to build, so it is re-sent only when this moves
   *  — compared against what was SENT, never against the previous read. */
  publishedGitBlock: string;
  /** Fire-and-forget `git status` reads still running against this checkout —
   * see [trackGitRefresh] for why teardown has to wait them out. */
  pendingGitRefreshes: Set<Promise<unknown>>;
  /** Start-order tickets for [refreshGitStatus]; `gitStatusApplied` is the
   * highest whose result reached `cachedGitFiles`. */
  gitStatusSeq: number;
  gitStatusApplied: number;
  configuredTerminalIds: Map<string, string>;
  /** True while the `services` block is held back for a `worktree.setup` run.
   * [startDeferredServices] is the only thing that clears it — a service
   * started against a worktree whose dependencies are still installing fails
   * before the user has seen the session. */
  servicesDeferred: boolean;
  started: boolean;
  /** This runtime is being torn down, or already has been. Never cleared — a
   * torn-down runtime is replaced, never revived.
   *
   * Not the mechanism that keeps a build and a teardown apart; that is
   * [withCheckoutRuntimeLock]. This is for the two readers that cannot take
   * that lock and would otherwise touch a checkout mid-delete: `resyncState`,
   * which runs on every app handshake, and the process-wide shutdown sweep.
   * Both walk the registry, and the row survives until the sweep's last line.
   *
   * `started` cannot carry it: that is a claim-the-slot flag set on the way IN,
   * so it reads `true` for a runtime half-built, fully built, or already dead. */
  disposed: boolean;
}

/**
 * Whether a lone Esc/Ctrl+C keystroke on [sessionId] (agent [tool]) should arm
 * the transcript-interrupt confirmation (`interrupt-confirm.ts`), given
 * whether its turn is currently open and whether its transcript path is known.
 *
 * A bare key is ambiguous — it closes a picker, a dialog or a task view as
 * readily as it aborts a turn — so this answers only "is there anything to
 * confirm", never "did the key interrupt": [data] not being a lone Esc/Ctrl+C,
 * an idle turn, an agent with no {@link transcriptInterruptFor} predicate
 * (every agent but claude and codex), or an unknown transcript path each mean
 * nothing happens and answer undefined here.
 *
 * Exported and pure so a test can drive it directly, without a real PTY, a
 * real transcript file, or a running core.
 */
export function shouldArmInterruptConfirm(
  tool: string | undefined,
  data: string,
  turnOpen: boolean,
  transcriptPath: string | undefined,
): ((record: unknown) => boolean) | undefined {
  if (!turnOpen || !transcriptPath) return undefined;
  if (!isLoneEsc(data) && !isCtrlC(data)) return undefined;
  return transcriptInterruptFor(tool);
}

/** The push for a settled setup run. Setup can finish while an agent started
 *  beside it is mid-turn, so it must carry the bridge's origin: an unmarked
 *  `task_complete` is read as that agent's turn end. */
export function setupSettledPush(
  sessionId: string,
  progress: CheckoutSetupProgress,
  projectId: string,
  sessionTitle?: string,
): AbMessage {
  return bridgeNotification({
    notificationType: progress.state === "done" ? "task_complete" : "error",
    message: progress.state === "done"
      ? "Workspace is ready."
      : progress.message ?? "Workspace setup failed.",
    sessionId,
    ...(sessionTitle ? { sessionTitle } : {}),
    projectId,
  });
}

export function buildAgentHello(cfg: AbConfig, version: string): AbMessage {
  return createMessage("agent:hello", {
    tool: cfg.agent?.tool,
    command: cfg.agent?.command,
    version,
    flags: cfg.agent?.flags,
  });
}

// Integrations must address the chat slot and this core's API. Profiles can
// omit terminal hooks when their structured driver owns the same observations.
export function buildChatSpawnAugment(
  tool: string,
  slotId: string,
  apiPort: number | null,
  abDir?: string,
  runId?: string,
  opts?: { leadWorker?: boolean },
): { args: string[]; env: Record<string, string>; memoryWithheld: boolean; memoryRegistered: boolean } {
  const aug = augmentAgentLaunch(tool, { abDir, mode: "chat" });
  return {
    memoryWithheld: aug.memoryWithheld === true,
    memoryRegistered: memoryRegistered(aug.env),
    args: aug.args,
    env: {
      ...aug.env,
      ...alertChannelEnv(slotId, aug.observation),
      ANTGRID_TERMINAL_ID: slotId,
      ...(runId ? { ANTGRID_RUN_ID: runId } : {}),
      ...(apiPort != null ? { ANTGRID_API_PORT: String(apiPort) } : {}),
      // Read by the `mcp` subcommand to hide the tools a lead-made worker must not hold.
      ...(opts?.leadWorker ? { ANTGRID_MCP_PROFILE: "lead-worker" } : {}),
    },
  };
}

/**
 * Launch facts of the project's lead. It carries no hook or memory plugin: the
 * tool secret, minted per run, is what binds its Lead tool calls to this run.
 * The run id is exported only when its launch carries the Memory server, which
 * names its caller by run id. Takes the service as a parameter so the binding
 * is testable alone.
 */
export function buildLeadSpawnAugment(
  lead: Pick<LeadServiceHost, "mintToolSecret">,
  slotId: string,
  apiPort: number | null,
  runId: string | undefined,
  opts?: { memory?: boolean },
): { args: []; env: Record<string, string>; memoryWithheld: false; memoryRegistered: boolean } {
  if (apiPort == null || !runId) throw new LeadRefusal("LEAD_NOT_OPEN", "The orchestrator's tools are not available yet.");
  const memory = opts?.memory === true;
  return {
    args: [],
    memoryWithheld: false,
    memoryRegistered: memory,
    env: {
      // The Lead's cards announce it. Its Claude still loads the project's hooks,
      // whose unattributed alerts would get past the push rules for Lead sessions.
      ...alertChannelEnv(slotId, { notifications: true }),
      ANTGRID_TERMINAL_ID: slotId,
      ANTGRID_API_PORT: String(apiPort),
      ANTGRID_LEAD_SECRET: lead.mintToolSecret(slotId, runId),
      ANTGRID_MCP_PROFILE: "lead",
      ...(memory ? { ANTGRID_RUN_ID: runId } : {}),
    },
  };
}

export interface BusSessionSpec {
  name?: string;
  tool?: string;
  mode?: "terminal" | "chat";
  isolation?: "shared" | "worktree";
  baseBranch?: string;
}

export interface BusSessionFailure {
  ok: false;
  code: "AGENT_NOT_READY" | "UNKNOWN_SESSION" | "SESSION_NOT_BUS_ELIGIBLE" | "REQUEST_FAILED";
}

export interface AgentCore {
  /** Wire up an outbound transport. The bus's inbound handler is set so the
   *  transport can dispatch incoming messages back into core. */
  attachTransport(bus: MessageBus): void;
  /** Tear down all managers and intervals. Caller closes its own transport.
   *  Returns the number of terminals that were closed. */
  shutdown(): Promise<number>;
  /** Identity + transport configuration the caller uses to construct a
   *  the native peer-session owner (or another transport). */
  readonly relayUrl: string | null;
  readonly identity: DeviceIdentity;
  readonly projectId: string;
  /** The resolved project name — antgrid.yaml's `name:` when set, else the
   *  folder basename (`config.ts`'s `projectName()`). The one place this must
   *  stay in agreement with is the session-bus wire label a machine-level
   *  `self()` stamps for THIS project: see `HostServer`'s own `sessionBus.self`
   *  for why it reads this rather than a project-index snapshot. */
  readonly projectName: string;
  readonly abDir: string;
  /** Machine-level phone registry (identity, label, push routing), shared across
   *  projects. Not an authorization store — see remote-access-policy.ts. */
  readonly pairedPhones: PairedPhonesStore;
  /** The session bus this project's sessions read and write through: the
   *  message log, the held store and the threads for their contexts.
   *  Host-injected, this is shared with every other project the host has
   *  open — a MACHINE-level object that happens to be reachable
   *  from here, not "this project's own" — so a caller that means to affect
   *  only this project's sessions must go through this core's own methods
   *  (`setSessionBusListener`, `injectBusLine`) rather than the coordinator's
   *  machine-wide ones directly. Its frames leave through the relay transport
   *  the host wired into the coordinator and NEVER through the MessageBus,
   *  which has no addressing and would put agent traffic on the human's
   *  phone. */
  readonly sessionBus: SessionBusCoordinator;
  /** Wire the one consumer that turns a bus event into a line an agent reads.
   *  A core with none still records and holds — it just delivers nothing,
   *  which is the honest state for a build whose delivery layer is absent. */
  setSessionBusListener(fn: ((event: SessionBusEvent) => void) | null): void;
  /** Submit one rendered session-bus line into a live session, through the same
   *  adapter a supervisor reply uses. `"refused"` means it did not go in — the
   *  session has no live agent — so the caller's queue keeps the line for the
   *  next boundary rather than reporting a delivery that never happened, and
   *  `"awaiting-turn"` means it went in but nothing yet says the agent read it
   *  (see {@link BusInjectOutcome}). */
  injectBusLine(sessionId: string, text: string): BusInjectOutcome;
  /** The owner's work reduction moved: re-emit `session:updated` so the
   *  `workStatus` stamped on each entry (from
   *  {@link BuildAgentCoreOptions.sessionWorkStatusFor}) is current. No-op
   *  before setupServices. */
  refreshSessionWork(): void;
  /** Host-level checkouts bypass the inbound Git handler, so callers use this
   *  to keep the core's branch and file snapshots coherent immediately. */
  refreshGitState(): Promise<void>;
  onHandshakeComplete(): void;
  /** Admits a tunnel (preview) QUIC stream: `TunnelStreamRegistry` calls
   *  this once a stream's head record names a checkout, after the switch,
   *  checkout-routing and checkout-existence checks all pass. Never opens or
   *  promotes a core — `checkoutRuntimes.runtime(checkoutId)` is a lookup over
   *  what is already running. */
  readonly tunnelStreams: TunnelStreamServer;
  /** Admits an upload QUIC stream: `UploadStreamRegistry` calls this once
   *  the open frame names a checkout, after the switch and checkout-routing
   *  checks pass. Unlike `tunnelStreams.admit`, this may PREPARE a checkout
   *  runtime that is not yet running, replicating the lazy prepare
   *  `attachTransport` runs for a `CHECKOUT_VARIABLE_MESSAGE_TYPES` frame —
   *  a stream open bypasses that bus-level machinery entirely. */
  readonly uploadStreams: UploadStreamServer;
  /** Answers the one request an `rpc` QUIC stream carries, through the same
   *  remote-access gate and deadline as a request on the project stream. It
   *  does not join the client roster: admission requires an open project
   *  stream, which registered this client already, and a stream that carries
   *  no broadcasts must not count towards the delta filter. */
  readonly rpcStreams: RpcStreamServer;
  /** Wire a lookup from an app session's route id to what this core may know
   *  about it: the verified pubkey behind it (the push registry's key) and the
   *  capabilities it declared. A machine holds one session per attached device,
   *  so every question that used to be asked of "the" phone is asked of the
   *  device the frame came from.
   *
   *  Wiring it for the first time also latches this core as relay-attached, and
   *  that latch is STICKY: clearing the provider on detach does not undo it.
   *  Two facts live here and must stay apart — whether this core faces the
   *  relay at all (the latch, which is what `remoteFrameAllowed` reads) and what
   *  one device may do (the lookup's return value). Reading the lookup's
   *  PRESENCE for the first question hands a relay frame the local-core
   *  carve-out the moment a provider is cleared on a warm core, while reading
   *  its absence as "unknown device" refuses that same frame one gate later; a
   *  miss on a latched core is a reportable fault, never a capability the
   *  device failed to declare.
   *
   *  Pass `null` to clear the lookup when the transport detaches. */
  setPeerSessionProvider(fn: ((peerId: string) => PeerSessionView | null) | null): void;
  /** Wire the project-stream registry's terminal-stream hooks: `retired` and `subscribeSettled`
   *  callbacks so this core can end a terminal attachment's stream from the
   *  ordinary session-teardown and subscribe-reply paths without knowing a
   *  stream exists. Pass `null` to clear it alongside {@link setPeerSessionProvider}. */
  setTerminalStreamHooks(hooks: TerminalStreamHooks | null): void;
  /** Stream-gating state. The transport's peer-online/offline callbacks flip
   *  `peerOnline` to suppress the heavy stream while the paired phone is gone. */
  readonly connState: ConnState;
  /** The lead service, or null while the lead is off; push planning subscribes through it. */
  readonly lead: LeadServiceHost | null;
  /** The work-status edges `commitWork` computed, handed on so the lead's own
   *  queue releases and confirms exactly when the bus queue does. */
  leadDeliveryEdges(released: readonly string[], opened: readonly string[]): void;
  leadDrain(): void;
  /** Forwarded to the lead service; false with no lead. */
  leadKeepsWarm(): boolean;
  /** Delete a session via the live SessionManager (kills its PTY, flushes
   *  sessions.json, emits session:updated). Returns false if sessions aren't
   *  initialized yet (pre-handshake). The control-plane delete RPC calls this
   *  for a warm core so the on-disk file and in-memory state stay consistent. */
  deleteSession(id: string, options?: DeleteSessionOptions): boolean | Promise<boolean>;
  /** Starts (or re-announces) a session this core owns, by id, with no initial
   *  prompt — the same bare restart `session:start` drives. Fire-and-forget: a
   *  caller that needs the outcome watches `session:updated` rather than
   *  awaiting this. A no-op for an id this core does not hold, or one already
   *  running. Exists for the session-bus wake path's same-machine carve-out —
   *  `host-server.ts` resolves the owning core by session id and
   *  calls through here, since only that core's own `SessionManager` can start
   *  a session it persists. `false` means the start was refused outright (a
   *  row the lead owns), not that it failed to launch. */
  startSession(id: string): boolean;
  /** The session-bus request seams. They return their outcome instead of
   *  broadcasting `session:result`, because the asker is another machine and not
   *  an attached app. `createSessionForBus` takes no command, args or approval
   *  policy; `startSessionForBus` refuses a session a person made with any of
   *  them. */
  createSessionForBus(spec: BusSessionSpec): Promise<{ ok: true; session: SessionEntry } | BusSessionFailure>;
  startSessionForBus(sessionId: string, initialPrompt?: string): Promise<{ ok: true } | BusSessionFailure>;
  stopSessionForBus(sessionId: string): Promise<{ ok: true } | BusSessionFailure>;
  prepareScheduledSession(spec: ScheduledSessionSpec, bind: (identity: ScheduledSessionIdentity) => Promise<void>): Promise<PreparedScheduledSession>;
  observeScheduledSessions(callback: (observation: ScheduledSessionObservation & { projectId: string }) => void): () => void;
  stopScheduledSession(sessionId: string): Promise<void>;
  releaseScheduleCheckout(scheduleId: string, checkoutId: string): Promise<void>;
  /** Live session list with true per-session `running` (via SessionManager's
   *  in-memory PTY/chat sets), for the control-plane `sessions.list` peek when a
   *  warm core owns the project — the disk-only `readPersisted` reports every
   *  session not-running. Returns null before sessions are initialized
   *  (pre-handshake), signalling the caller to fall back to the on-disk list. */
  listSessions(includeArchived: boolean): SessionEntry[] | null;
  /** The running sessions flagged `startedWithoutMemory`; empty before sessions are initialized. */
  listStartedWithoutMemory(): SessionEntry[];
  /** True when a work-status key is bound to the main checkout (or is not a
   *  session at all). Pre-handshake this answers true — nothing is isolated
   *  yet, so no guard should be narrowed away. */
  isMainCheckoutSession(id: string): boolean;
  /** [client]'s socket closed — it stops vouching for whatever it had on
   *  screen. Mirrors the work reduction's own `clientGone`: without it a
   *  desktop that quit, or a phone that dropped off the relay, would keep one
   *  session permanently "on screen" and mute its setup push forever. */
  noteClientGone(client: ClientKey): void;
  revokeClipboardAccess(): void;
  /** Whether [client] has declared it can render nothing here
   *  (`client:focus-state`); `undefined` when it has declared nothing at all.
   *  Per-client, unlike {@link ConnState.appFocusPaused}, which is the
   *  conjunction across every client: push targeting has to ask about ONE
   *  device, because a backgrounded phone is a push target no matter what a
   *  foregrounded desktop on the same machine is doing. */
  clientFocusPaused(client: ClientKey): boolean | undefined;
}

export interface BuildAgentCoreOptions {
  /** Where the Lead's own pushes go. Read at send time, so the planner can
   *  outlive a relay stream that comes and goes. */
  leadPushSend?: (composed: ComposedPush, collapseSuffix: string) => void;
  folder: string;
  configPath?: string;
  /**
   * Determines which transport the agent will use.
   * - "local": loopback-only, no relay required
   * - "remote": connects to the relay using the supplied identity + OAuth token
   */
  mode: "local" | "remote";
  /**
   * Always required. In remote mode, populated from the stdin bootstrap payload.
   * In local mode, synthesized with a random UUID.
   */
  identity: DeviceIdentity;
  /** Shared machine-level paired-phones store. When omitted, a machine-level
   *  store is loaded from abDir (single shared file, not per-project). Identity,
   *  labels and push routing only — it carries no authorization. */
  pairedPhones?: PairedPhonesStore;
  /** Shared machine-level `device:stats` store the host's device roster reads.
   *  A bare agent with no host omits it and drops the frames: nothing here
   *  would ever show them. */
  deviceStats?: DeviceStatsStore;
  /** Whether this machine is reachable from mobile — the sole authorization gate
   *  for a remote phone (see remote-access-policy.ts). Host-supplied; a bare
   *  agent with no host omits it and the gate reads FAIL-CLOSED, so an
   *  unwired core can never be driven by a phone. */
  remoteAccessEnabled?: () => boolean;
  /** Fired when a turn-start hook pings the api-server (`POST /turn-start`), so
   *  the owning ProjectCore can reset its control-plane work status to "working"
   *  on a fresh turn. Bridge-internal — never surfaces to the app.
   *  [sessionId] is the session the hook fired for, when it carried one. */
  onTurnStart?: (sessionId?: string) => void;
  /** Fired when a per-tool-call hook pings the api-server (`POST /turn-activity`)
   *  — a catch-all "the agent is still here" signal, not a turn boundary. Unlike
   *  {@link onTurnStart} it must never clear a pending request or a
   *  call-to-action notification (see {@link turnActivity} in work-status.ts).
   *  Bridge-internal — never surfaces to the app. [sessionId] is the session the
   *  hook fired for, when it carried one. */
  onTurnActivity?: (sessionId?: string) => void;
  /** Fired when the user types into [sessionId]'s PTY, so the owning ProjectCore
   *  can clear a block the hook reported. Bridge-internal, and NOT a turn-start
   *  on its own: typing in an idle session is not work. `submitted` (the input
   *  carried a CR) is a turn-start only for agents that have no pre-turn hook,
   *  and only once `typed` has reported content for that session — a bare enter
   *  submits nothing (see {@link hasTypedContent}) — and only when that content
   *  was a prompt, not a CLI `/` command (see {@link opensCommandLine}). */
  onUserReply?: (
    sessionId: string,
    opts: { submitted: boolean; typed: boolean; command?: boolean },
  ) => void;
  /** Fired when the user resolves a permission/question on [sessionId], so the
   *  owning ProjectCore can clear the block and resume the turn. Distinct from
   *  {@link onTurnStart}: it opens a turn only if something was actually
   *  pending. Bridge-internal — never surfaces to the app. */
  onAnswer?: (sessionId: string, requestId?: string) => void;
  /** Fired once [sessionId]'s own transcript confirms a keystroke actually
   *  interrupted its turn (see `interrupt-confirm.ts` and
   *  {@link shouldArmInterruptConfirm}), so the owning ProjectCore can close the
   *  turn the hook model has no other way to end, and once a Claude CLI's own
   *  Interrupt hook reports `turn_interrupted`. A Stop/completion hook never
   *  fires on a manual interrupt, and only Claude 2.1.337+ reports one through a
   *  hook — without this the working dot outlives a turn that genuinely
   *  aborted. Bridge-internal
   *  — never surfaces to the app, and purely a work-status close: the
   *  keystroke itself already reached the CLI via the normal PTY write and is
   *  what actually interrupts it. A later real turn-end/notification for the
   *  same turn is harmless (closeTurn is idempotent on an already-closed
   *  turn). */
  onInterrupt?: (sessionId: string) => void;
  /** A hook reported [sessionId]'s turn ENDED on a channel filing no notification
   *  (codex's `notify` argv) — the second closer, so a turn opened by keystroke
   *  inference does not hang on one. Bridge-internal. See {@link hookTurnEnd}. */
  onHookTurnEnd?: (sessionId: string) => void;
  /** [sessionId]'s injected hooks were written off, so the owning ProjectCore
   *  stops inferring turn-starts — the channel that closed them is the dead one. */
  onHookChannelLost?: (sessionId: string) => void;
  /** Fired when [sessionId]'s hooks ping `/hook-alive` — proof the channel works
   *  after all, so the mark {@link onHookChannelLost} left is dropped. */
  onHookChannelRestored?: (sessionId: string) => void;
  /** Fired when a client says [sessionId] is on screen (`session:focus`), so the
   *  owning ProjectCore can clear its unread mark and record where that client
   *  is looking. [client] is the client key — the desktop over loopback vs each
   *  attached app device over its own relay session — and the read state is
   *  per-client, so no two ever take each other's dots down. Bridge-internal — never surfaces to the
   *  app. */
  onSessionFocus?: (sessionId: string, client: ClientKey) => void;
  /** Fired when a client declares whether it can render this project at all
   *  (`client:focus-state`), so the owning ProjectCore knows THAT client is
   *  looking at nothing here and a turn ending now is unseen by it. Separate
   *  from {@link ConnectionState.appFocusPaused}, which gates the heavy stream
   *  and the fallback push: this one only feeds the work-status read state. */
  onClientFocusState?: (paused: boolean, client: ClientKey) => void;
  /** This session's status in the owner's work reduction, stamped onto each
   *  `session:updated` entry so the app has a per-session status on the LIVE
   *  session stream rather than only on the advert. The owner must call
   *  {@link AgentCore.refreshSessionWork} when the reduction moves — the list
   *  is otherwise only re-emitted when the sessions themselves change. */
  sessionWorkStatusFor?: (sessionId: string) => WorkStatus | undefined;
  /** True when this slot's own turn already ended, so an injected hook's
   *  ambiguous `awaiting_input` can only be its post-completion idle nudge. The
   *  owner answers from the same work-status reduction that already drops the
   *  nudge's phone push; an absent hook forwards, which is the direction a
   *  supervisor has to fail in. */
  isStaleIdleNudge?: (sessionId: string) => boolean;
  /** Close [sessionId]'s turn if nothing on record waits on the user, and say
   *  whether it did — see `AgentContext.absorbIdleNudge`. Absent forwards the
   *  nudge as before. */
  absorbIdleNudge?: (sessionId: string) => boolean;
  /** True while [sessionId] has an open turn, per the owner's own work-status
   *  reduction — the gate {@link shouldArmInterruptConfirm} asks before arming a
   *  transcript-interrupt confirmation on a lone Esc/Ctrl+C: idle Ctrl+C is
   *  reflexive on some CLIs (it exits Codex outright) and an idle double-Esc
   *  opens Codex's transcript overlay, neither of which has anything for a
   *  confirmation to watch for. Absent means never open, which only costs the
   *  confirmation a keystroke it would have declined to arm anyway. */
  isTurnOpenFor?: (sessionId: string) => boolean;
  /** Test-only: replaces the transcript-interrupt confirmer's real clock, timer
   *  and file I/O (`interrupt-confirm.ts`) so a test can drive a confirmation
   *  window deterministically, with no real sleep and no real file on disk.
   *  Never set outside a test. */
  interruptConfirmDeps?: InterruptConfirmDeps;
  /** Relay base URL of the machine socket this core attaches to. Host-supplied
   *  in remote mode: only a standalone agent with an explicit `relayUrl:` in its
   *  antgrid.yaml can learn it from config, so without this a host-spawned
   *  remote core has no relay coordinate to report. */
  relayUrl?: string;
  /** This machine's relay device id: its half of every session-bus address.
   *  Supplied for local cores too — a lead is a desktop-opened project and still
   *  stamps its own address on every frame it sends. Null only when
   *  the host has no relay identity at all, and a session with no address is
   *  refused `AGENT_NOT_READY` rather than given a synthesized one. */
  machineId?: () => string | null;
  /** Sends a bus request to another machine (the host's `BusRequests`). Absent
   *  for a core with no host, which then cannot make requests. */
  busRequest?: (i: { to: string; method: string; params?: unknown; timeoutMs: number }) => Promise<BusRequestResult>;
  /** A host-injected, MACHINE-level session bus shared with every
   *  other project the host has open. Absent means a per-core fallback is
   *  built instead, scoped to this project alone — the same
   *  `opts.X ?? new Y(...)` idiom `pairedPhones` and the rest of this file
   *  already use for a project with no host. The host resumes an injected
   *  coordinator itself, once, machine-wide, at process start; a fallback
   *  resumes itself on construction — see where `sessionBus` is built below. */
  sessionBus?: SessionBusCoordinator;
  /** The host's machine-level session directory, which answers who else
   *  shares this project's repository. Travels with `sessionBus` and for the
   *  same reason: both are machine-wide facts a single core cannot hold. Absent
   *  means `listSessions` is refused rather than narrowed — see
   *  `SessionBusApiDeps.directory`. */
  sessionDirectory?: SessionDirectory;
  /** Host-level hook that starts a session THIS MACHINE holds, by id, wherever
   *  it lives — this core's own project or a sibling one. Travels with
   *  `sessionDirectory` and resolves the same way `deliverLocal` does
   *  (`host-server.ts`'s `sessionIndex.lookup` → the owning warm core →
   *  `ProjectCore.startSession`). Absent means the session-bus wake never
   *  fires — a bare core with no host, or a session on a project this host has
   *  not warmed, cannot be started from here. Returns false when no warm core
   *  holds that session (never throws); true only means the start was asked
   *  for, not that it finished — see `SessionBusApiDeps.startSession`. */
  startSession?: (sessionId: string) => boolean;
  /** Hand one rendered line to the turn-boundary queue that owns delivery.
   *  Absent means there is no queue to hold it: the turn-open set
   *  lives in the reduction ABOVE this core, so a core built without one has
   *  nothing to wait on and submits immediately instead. */
  queueBusLine?: (line: Omit<QueuedLine, "queuedAt">) => void;
  /** Drop every line that queue is still holding for a session. A held line is
   *  retried at the head of its session's queue forever, so a deleted session's
   *  would sit against the project-wide cap and evict a live session's assign.
   *  Absent for the same reason {@link queueBusLine} is. */
  forgetBusLines?: (sessionId: string) => void;
  /** The host's scheduler entry for agent callers, with this core's catalog
   *  project id already bound. The core proves WHICH session is calling; the host
   *  decides what that session may do. Absent means a bare core, and every
   *  scheduler route answers SCHEDULER_UNAVAILABLE. */
  schedulerForAgent?: SchedulerForAgent;
  memoryForAgent?: MemoryForAgent;
  memoryForApp?: MemoryForApp;
  /** Test-only release-gate override. Production callers omit this and use the
   * central capability constant. */
  worktreeSessionsSupported?: boolean;
  /** Environment the lead's flag and the eval script path are read from. Tests
   *  inject it so none has to write `process.env`. */
  env?: Record<string, string | undefined>;
  /** Whether the work-status reduction would let a line into this session now.
   *  The lead's own queue asks the same question the bus queue does. Absent
   *  reads as never deliverable. */
  leadCanDeliver?: (sessionId: string) => boolean;
  /** Base period of the per-runtime git backstop poll, in ms. The seam a test
   *  needs: the backoff ladder is expressed in MULTIPLES of this (see
   *  git-poll-cadence.ts), so at the production default a single tier costs
   *  tens of seconds of wall clock to observe. Production callers omit it. */
  gitPollBaseMs?: number;
  /** The host's shared git scheduler: one concurrency budget and one fetch
   *  per repository across every warm core. Absent (a bare core in tests)
   *  means this core makes its own. */
  gitScheduler?: GitScheduler;
  /** How long a relay client may stay attached without declaring a
   *  `client:view-state` before it is taken for an app that predates it — see
   *  [visibleCheckouts]. Test seam; production callers omit it. */
  legacyLeaseGraceMs?: number;
}

/** A current app declares its lease as the first thing it sends on a stream
 *  (re)open; this is far past that, and short enough that an older app's
 *  checkout is not stale for long. */
const LEGACY_LEASE_GRACE_MS = 5_000;

/** Period of the git backstop poll — the interval the cadence tiers multiply.
 *  Not the watcher path: that is [GIT_REFRESH_DEBOUNCE_MS], and it is what
 *  makes the Git view move while the user is looking at it. */
const GIT_POLL_BASE_MS = 10_000;


export async function buildAgentCore(opts: BuildAgentCoreOptions): Promise<AgentCore> {
  // The interactive bootstrap (`consoleBootstrapIO` → @inquirer/prompts) reads
  // stdin. Only the standalone `antgrid init` / `bun run dev` CLI has a TTY;
  // every host-spawned agent (local always, remote when the app starts a
  // project) is headless. Without this gate a host-spawned REMOTE project with
  // no antgrid.yaml deadlocks on the first "Which coding agent?" prompt —
  // core.start() never returns, so the app's project:start times out at 30s
  // ("Could not start project"). Headless → defaults, exactly like local mode.
  const interactive = !!process.stdin.isTTY;

  const gitPollBaseMs = opts.gitPollBaseMs ?? GIT_POLL_BASE_MS;
  const legacyLeaseGraceMs = opts.legacyLeaseGraceMs ?? LEGACY_LEASE_GRACE_MS;
  const ownsGitScheduler = !opts.gitScheduler;
  const gitScheduler = opts.gitScheduler ?? new GitScheduler();

  // Load config (or run interactive bootstrap if none found)
  let config: AbConfig;
  if (opts.configPath || findConfigFile(opts.folder)) {
    config = loadConfig(opts.configPath, opts.folder);
  } else if (opts.mode === "local" || !interactive) {
    log.info(`No antgrid.yaml found; using defaults (${opts.mode} mode, headless)`);
    config = loadConfig(undefined, opts.folder); // returns DEFAULT_CONFIG
  } else {
    console.log("No antgrid.yaml found. Let's set up this workspace.");
    const io = consoleBootstrapIO();
    config = await buildConfigFromBootstrap({ cwd: opts.folder, io });
    const save = await io.confirmSave();
    if (save) {
      writeConfigYaml(join(opts.folder, "antgrid.yaml"), config);
      console.log("Written to antgrid.yaml.");
    }
  }
  const agentName = projectName(config, opts.folder);

  const abDir = resolveAbDir();

  // Identity is always caller-supplied.
  const identity = opts.identity;

  // relayBase is optional: required for remote mode, not for local mode. The
  // host-supplied URL wins — config.relayUrl only exists for a standalone agent
  // that pinned one in its antgrid.yaml.
  const relayBase = opts.relayUrl ?? config.relayUrl ?? null;

  // Lightweight project info used by subsystems
  const project = {
    path: opts.folder,
    name: agentName,
    id: computeProjectId(opts.folder),
  };

  const mainCheckout: CheckoutRecord = {
    id: "main",
    projectId: project.id,
    kind: "main",
    path: project.path,
    branch: null,
    baseRef: null,
    managed: false,
    sessionId: null,
    createdAt: 0,
  };
  const checkoutRuntimes = new CheckoutRuntimeRegistry<
    AbConfig,
    CheckoutAgentSpec,
    CheckoutRuntime
  >(new CheckoutStore(abDir, project.id), mainCheckout);
  const worktreeManager = new WorktreeManager({
    abDir,
    resolveRepoPath: async (projectId) => projectId === project.id ? project.path : undefined,
  });

  // Lazy and memoized, NEVER resolved during setup: it costs a `git` spawn, and
  // a spawn on the boot path delays every core's first frames past the window
  // the app waits for its state snapshot in. Only isolated creation asks.
  let gitRepositoryProbe: Promise<boolean> | null = null;
  function isGitRepository(): Promise<boolean> {
    gitRepositoryProbe ??= resolveProject(project.path)
      .then((resolved) => resolved.isGitRepository)
      .catch(() => false);
    return gitRepositoryProbe;
  }

  const configPath = join(project.path, "antgrid.yaml");
  const configController = new ConfigController(configPath);
  const hasConfigFile = opts.configPath !== undefined || findConfigFile(opts.folder) !== null;
  let needsFirstRun = false;
  // Tool detection is deferred — the first-run wizard requests it on mount
  // via `config:detect-tools`. Running it eagerly here would do up to ~10
  // tools × ~20 PATH dirs × ~4 Windows extensions of sync existsSync/statSync
  // calls before the discovery file is written, blocking app attach.
  // Headless remote-open with no config took the defaults path above (same as
  // local), so it needs the same first-run wizard — otherwise it advertises
  // running with a placeholder, tool-less agent that can't open sessions.
  if (!hasConfigFile && (opts.mode === "local" || !interactive)) {
    needsFirstRun = true;
  }

  // Paired-phone identity/push registry, constructed eagerly so it exists
  // whether the agent runs in local or remote mode.
  const pairedPhones = opts.pairedPhones ?? loadPairedPhones(abDir);
  const remoteAccessEnabled = opts.remoteAccessEnabled ?? (() => false);

  // Resolve synthetic agent terminal (if any)
  interface AgentTerminalSpec {
    terminalId: string;
    name: string;
    command: string;
    args?: string[];
    workingDir?: string;
  }

  function buildAgentTerminalSpec(): AgentTerminalSpec | null {
    if (needsFirstRun) return null;
    if (!config.agent?.tool && !config.agent?.command) return null;
    const tool = config.agent?.tool;
    const knownTools = new Set(listKnownTools());
    let command: string | undefined;
    if (tool && knownTools.has(tool)) {
      command = agentSpec(tool)?.cli?.bin ?? "";
    } else if (config.agent?.command) {
      command = config.agent.command;
    } else if (tool) {
      // tool set but unknown and no explicit command — fall back to tool name
      command = tool;
    }
    if (!command) return null;
    return {
      terminalId: "agent",
      name: tool ?? "agent",
      command,
      args: config.agent?.flags,
      workingDir: config.agent?.workingDir,
    };
  }

  function agentSpecFromConfig(): { command: string; name: string; args?: string[]; workingDir?: string } {
    const spec = buildAgentTerminalSpec();
    if (spec) return { command: spec.command, name: spec.name, args: spec.args, workingDir: spec.workingDir };
    // No agent configured yet (first-run wizard not complete). Use a
    // placeholder; sessions can't be started until config supplies an
    // agent.tool/command. Cold-start logic guards against this.
    return { command: "", name: "agent" };
  }

  function agentSpecForConfig(source: AbConfig): { command: string; name: string; args?: string[]; workingDir?: string } {
    const tool = source.agent?.tool;
    let command = source.agent?.command;
    if (tool && new Set(listKnownTools()).has(tool)) command = agentSpec(tool)?.cli?.bin ?? "";
    if (!command && tool) command = tool;
    return {
      command: command ?? "",
      name: tool ?? "agent",
      args: source.agent?.flags,
      workingDir: source.agent?.workingDir,
    };
  }

  function getServices(): NonNullable<AbConfig["services"]> {
    return config.services ?? [];
  }

  // The banner is human-facing. In local mode the agent is spawned headless by
  // the App; banner output goes to a log nobody reads — skip it.
  if (opts.mode === "remote") {
    await displayStartupBanner({
      version: VERSION,
      relayUrl: relayBase,
      identity,
      terminalCount: (buildAgentTerminalSpec() ? 1 : 0) + getServices().length || 1,
      commandCount: config.commands?.length,
      proxyCount: config.ports?.length,
      projectPath: project.path,
      projectId: project.id,
    }).catch((err) => log.warn("Banner display failed: %s", err));
  }

  let manager: TerminalManager | null = null;
  let sessions: SessionManager | null = null;
  const scheduledObservers = new Set<(observation: ScheduledSessionObservation & { projectId: string }) => void>();
  let namer: SessionNamer | null = null;
  let titleObservers: Array<{ stop(): void }> = [];
  // Title-generation budget per conversation, per terminal. The /session-title
  // post repeats every turn, so without this a session whose agent never names
  // itself would pay a model call per turn, forever. Keyed by agent session
  // where there is one, not by slot, so a fresh thread in the same slot gets a
  // fresh budget — see TitleTarget for why a chat slot keys on itself instead.
  const titleAttempts = new TitleAttempts();
  /** Conversation id for the attempt gate — see TitleTarget for why a chat slot
   *  keys on itself rather than on an agent session id. */
  const titleAttemptKey = (target: { terminalId: string; agentSessionId?: string }) =>
    target.agentSessionId ?? target.terminalId;
  function forgetTitleAttempts(terminalId: string): void {
    titleAttempts.forget(terminalId);
  }
  /** Which agent each LIVE chat slot runs — see the driverFactory that fills it. */
  const chatTools = new Map<string, string>();
  let structured: StructuredAgentManager | null = null;
  // Holds this core's api-server handle. Declared before `manager` so the
  // TerminalManager's late-bound getApiPort getter can read `apiServer.port`
  // once the server has started (it starts after the manager is constructed).
  let apiServer: ApiServerHandle | null = null;
  const sessionCallerDeps: Pick<SchedulerCallerDeps, "session" | "isLiveRun" | "runAgent" | "leadRow" | "leadOwned"> = {
    session: (id) => sessions?.get(id),
    isLiveRun: (id, runId) => sessions?.isLiveRun(id, runId) ?? false,
    runAgent: (id, runId) => sessions?.liveRunAgent(id, runId),
    leadRow: (id) => { const e = sessions?.get(id); return e !== undefined && isLeadRow(e); },
    leadOwned: (id) => { const e = sessions?.get(id); return e !== undefined && leadOwned(e); },
  };
  const memoryCallerDeps: MemoryCallerDeps = {
    ...sessionCallerDeps,
    // The Lead searches and saves like any session; only a damaged lead role stays contained.
    leadRow: (id) => { const e = sessions?.get(id); return e !== undefined && isLeadRow(e) && e.role !== "lead"; },
    checkoutExists: (id) => {
      const runtime = checkoutRuntimes.runtime(id);
      return runtime !== undefined && !runtime.disposed && sessions?.isCheckoutDeleting(id) !== true;
    },
  };
  // Ids whose next running-to-stopped flip was asked for (by the lead service or a
  // person), so the exit observer below reports only the flips nobody asked for.
  const expectedStops = new Set<string>();
  // The driver's exit code, held only for the synchronous stop it triggers:
  // SessionManager.changed() notifies observers inside that call, so the
  // onChange loop reads it there and nothing outlives it, Lead on or off.
  const chatExits = new Map<string, DriverExit>();
  function onChatExited(id: string, runId: string | undefined, tool: string, exit: DriverExit): void {
    log.warn({ sessionId: id, tool, exitCode: exit.exitCode }, "chat_agent_exited");
    chatExits.set(id, exit);
    try {
      sessions?.chatExited(id, runId);
    } finally {
      chatExits.delete(id);
    }
  }
  /** The delete both the control-plane verb and the lead service's own cleanup run through. */
  function deleteRow(id: string, options?: DeleteSessionOptions): boolean | Promise<boolean> {
    if (!sessions) return false;
    // The control-plane `sessions.delete` RPC (a phone's own delete) reaches
    // a warm core through the public method, never through the session:delete
    // AbMessage arm — so the bus sweep has to live here too, or that
    // route leaks the message log, held store and artifact bytes forever.
    // Only after a confirmed delete: a refused delete (dirty worktree) leaves a
    // live session with an exchange still open.
    const sweep = (deleted: boolean): boolean => {
      if (deleted) {
        sessionBus.forget(id);
        opts.forgetBusLines?.(id);
        try {
          removeSessionBusSession(abDir, project.id, id);
        } catch (err) {
          log.warn("could not remove the session-bus store for %s: %s", id, err);
        }
      }
      return deleted;
    };
    expectedStops.add(id);
    const result = sessions.delete(id, options);
    return result instanceof Promise ? result.then(sweep) : sweep(result);
  }
  const env = opts.env ?? process.env;
  // The service's tool checks are synchronous while detection is not, so the
  // result of the last probe is kept here and refreshed ahead of each call. A
  // scripted driver stands in for the vendor, so nothing needs installing then.
  let installedTools: ReadonlySet<string> | undefined;
  const scriptedLeadDrivers = evalLeadScriptPath(env) !== undefined;
  const leadToolInstalled = (tool: string): boolean =>
    scriptedLeadDrivers || installedTools === undefined || installedTools.has(tool);
  // Built before the session manager and closed over it lazily: the manager's
  // start guard asks the service which row is the current lead.
  // Assigned right after the service exists; the service only calls
  // `onStoreLoaded` from start(), which runs after that assignment.
  let leadPlanner: LeadPushPlanner | null = null;
  const lead: LeadService | null = leadEnabled(env)
    ? createLeadService({
        onStoreLoaded: () => leadPlanner?.seed(),
        // readTranscript is hoisted and only called after the core is built.
        transcript: (id) => readTranscript(id).then((r) => ({ liveTurn: r.liveBefore, frames: r.frames })),
        savedTranscript: async (id, checkoutPath) => {
          const row = sessions?.get(id);
          const tool = agentKeyFor(id);
          const fork = tool === undefined ? undefined : agentRuntime.get(tool)?.fork;
          if (!row || !fork) return undefined;
          return readSavedHistory({
            sessionId: id,
            fork,
            snapshotOpts: {
              maxMsgs: 500,
              projectPath: checkoutPath,
              sourceCwd: checkoutPath,
              sourceCreatedAt: row.createdAt,
              ...(row.agentSessionId ? { agentSessionId: row.agentSessionId } : {}),
              ...(sessions?.getAgentTranscriptPath(id) ? { transcriptPath: sessions.getAgentTranscriptPath(id) } : {}),
            },
          });
        },
        projectId: project.id,
        projectPath: project.path,
        abDir,
        // An internal call: the guard on a Lead row locks the session-action frame, which stays blocked for everyone else.
        compactLead: (id) => {
          if (!structured) throw new Error("Chat runtime is unavailable");
          return structured.beginCompaction(id);
        },
        sessions: {
          get: (id) => sessions?.get(id),
          list: () => sessions?.list(true) ?? [],
          create: (name, spec) => {
            if (!sessions) throw new Error("Project sessions are not ready");
            return sessions.create(name, spec);
          },
          forkLead: (sourceId, tool) => {
            if (!sessions) throw new Error("Project sessions are not ready");
            return sessions.forkLead(sourceId, tool);
          },
          start: (id, initialPrompt) => sessions?.start(id, initialPrompt),
          stop: (id) => {
            expectedStops.add(id);
            return sessions?.stop(id);
          },
          archive: (id) => sessions?.archive(id),
          delete: (id, options) => deleteRow(id, options),
          isRunning: (id) => sessions?.get(id)?.running === true,
          isLiveRun: (id, runId) => sessions?.isLiveRun(id, runId) ?? false,
          isFlipping: (id) => sessions?.isFlipping(id) ?? false,
          handOverRefusal: (id, folder) => {
            if (!sessions) throw new Error("Project sessions are not ready");
            return sessions.handOverRefusal(id, folder);
          },
          // Not added to expectedStops: these stops happen while the session is
          // flipping, and a leftover id would swallow a later real exit.
          handOverToLead: async (id, taskId, folder, record) => {
            if (!sessions) throw new Error("Project sessions are not ready");
            await sessions.handOverToLead(id, taskId, folder, record);
          },
          releaseFromLead: async (id, options) => {
            if (!sessions) throw new Error("Project sessions are not ready");
            return sessions.releaseFromLead(id, options);
          },
        },
        worktrees: worktreeManager,
        delivery: { busDeliverable: (id) => opts.leadCanDeliver?.(id) ?? false },
        inject: (line) => injectBusLine(line.sessionId, line.text),
        answerPermission: (sessionId, permissionId, optionId, note) => {
          // A bridge-made answer still has to unblock the work-status reduction
          // the way an app-sent resolve does.
          opts.onAnswer?.(sessionId, permissionId);
          void structured?.handleAgentMessage(
            createMessage("agent:permission-resolve", { sessionId, permissionId, optionId, ...(note ? { note } : {}) }),
          );
        },
        answerQuestion: (sessionId, questionId, answer) => {
          // A bridge-made answer must unblock the work-status reduction, and with
          // it the Lead's held lines, the way an app resolve does.
          opts.onAnswer?.(sessionId, questionId);
          void structured?.handleAgentMessage(
            createMessage("agent:question-resolve", { sessionId, questionId, answer }),
          );
        },
        reportError: (err, context) => {
          log.error({ component: "lead", context, errorName: errorName(err) }, "lead_unexpected");
          captureBridgeError(err, context);
        },
        refreshToolAvailability: async () => {
          installedTools = new Set((await detectAvailableTools()).map((t) => t.tool));
        },
        // An agent this machine does not have reads as unknown: to the user the
        // two are the same, and only the registry-wide facts differ.
        leadToolStatus: (tool) => {
          const known = staticLeadToolStatus(tool);
          if (known === "unknown") return known;
          if (!leadToolInstalled(tool)) return "unknown";
          return known === "ok" && isChatCapableTool(tool) ? "ok" : "not_capable";
        },
        workerToolAvailable: (tool) => leadToolInstalled(tool) && isChatCapableTool(tool),
        gatedChatMode: (tool, modeId) =>
          agentSpec(tool ?? "")?.chatPermissionModes?.some((m) => m.id === modeId && m.gated) === true,
        workerChatMode: (tool, mode) => agentSpec(tool)?.leadWorkerChatModes?.[mode],
        applyWorkerMode: (id, mode) => structured?.applyWorkerMode(id, mode),
      })
    : null;
  // Built once with the core, not with a relay stream: a planner that restarted
  // on every reconnect would re-announce everything already waiting.
  if (lead) {
    leadPlanner = new LeadPushPlanner({
      api: lead,
      projectLabel: () => agentName,
      send: (c, suffix) => opts.leadPushSend?.(c, suffix),
    });
  }
  const leadStateEmitter = lead
    ? createLeadStateEmitter((w) => sendAb(createMessage("lead:state", w)))
    : null;
  lead?.onChange(() => leadStateEmitter?.schedule(() => lead.wire()));
  lead?.onNotice((n) => sendAb(createMessage("lead:notice", { projectId: project.id, notice: n })));
  const leadReplay = new LeadRequestReplay();
  /** Options of each open lead-made worker prompt, so a direct resolve can be judged by its option's kind. */
  const workerPromptOptions = new Map<string, Map<string, WorkerPermissionInfo["options"]>>();
  const backgroundWaits = new BackgroundWaits();
  const leadGuardContext = (): LeadGuardContext => {
    const base = lead?.guardContext() ?? FAIL_CLOSED_GUARD_CONTEXT;
    return {
      ...base,
      permissionOptionKind: (sessionId, permissionId, optionId) =>
        workerPromptOptions.get(sessionId)?.get(permissionId)?.find((o) => o.optionId === optionId)?.kind
          ?? base.permissionOptionKind(sessionId, permissionId, optionId),
    };
  };
  const connState: ConnState = createConnState();
  let configWatchStarted = false;
  const fileWatchers = new Map<string, FileWatcher>();
  let uploadManager: FileUploadManager | null = null;
  const fileSearchers = new Map<string, FileSearcher>();
  let portDetector: PortDetector | null = null;
  let tunnelManager: TunnelManager | null = null;
  // Owner of every terminal id the runtimes have minted, keyed by the id the PTY
  // actually runs under. A configured `terminals:` slot in a non-main checkout
  // runs under a namespaced `<checkoutId>:<name>` id, so neither the session
  // store nor the raw id can say which checkout it belongs to — only the site
  // that minted it can. Session PTYs are keyed by their own id, unnamespaced.
  const terminalOwners = new Map<string, { checkoutId: string; externalId: string }>();

  // --- Terminal-frame delivery ---------------------------------------------
  //
  // One hub per project core, mirroring `manager` (one `TerminalManager` per
  // core too) — `TerminalAddress` already carries `projectId`, so a
  // machine-wide hub would work, but a per-core one dies with the core
  // instead of outliving a project close/reopen with stale `Run`s no spawn
  // will ever re-register.
  const frameHub = new TerminalFrameHub();
  // Each authenticated app owns its attachments and acknowledgment window.
  const viewerConnections = new Map<ClientKey, TerminalViewerConnection>();
  const pendingClipboard = new Map<string, { owner: ClipboardOwner; controller: AbortController }>();
  const clipboardContext = (value: ClipboardContext): ClipboardContext => ({
    checkoutId: value.checkoutId, terminalId: value.terminalId, runId: value.runId, attachmentId: value.attachmentId,
  });
  function clipboardEligible(value: ClipboardContext, client: ClientKey, generation: number): boolean {
    return client !== "relay" && (clientGenerations.get(client) ?? 0) === generation &&
      viewerConnections.get(client)?.clipboardEligible({ projectId: project.id, ...clipboardContext(value) }, value.runId, value.attachmentId) === true;
  }
  const clipboardRouter = new TerminalClipboardRouter(
    (owner) => clipboardEligible(owner, owner.client as ClientKey, owner.generation),
    (owner, reason) => {
      const key = `${owner.client}\0${owner.runId}`;
      pendingClipboard.get(key)?.controller.abort();
      pendingClipboard.delete(key);
      sendAbToItsChannel(createMessage("terminal:clipboard:revoked", {
        ...clipboardContext(owner), claimId: owner.claimId, epoch: owner.epoch, reason,
      }), owner.client as ClientKey);
    },
  );
  const hostReads = new Map<string, AbortController>();
  /** Concurrent `file:resolve-path` stats per client: every one can hit the
   *  disk, so a client that floods them is cut off at a small constant. */
  const resolveInFlight = new Map<ClientKey, number>();
  let resolveDroppedWarnAt = 0;
  // Authorization is rechecked for each viewer; one backgrounded app must not
  // pause a sibling, and loopback control remains exempt from remote access.
  function viewerTransportFor(source: ClientKey): TerminalViewerTransport {
    let budget = terminalConnectionBudgets.get(source);
    if (!budget) terminalConnectionBudgets.set(source, budget = { bytes: 0, users: 0 });
    budget.users++;
    return {
      budget,
      authorized(address: TerminalAddress): boolean {
        if (sessions?.isCheckoutDeleting(address.checkoutId) === true) return false;
        if (focusPausedByClient.get(source) === true) return false;
        if (source !== "loopback" && (connState.suppressed || !remoteFrameAllowed("relay"))) return false;
        return true;
      },
      async send(message, signal): Promise<void> {
        if (signal.aborted) return;
        // Targeted at the wire that subscribed: a frame answers ONE viewer's
        // subscription, so broadcasting it would charge every other connected
        // client for a stream it never asked for. `runId`/`attachmentId` still
        // ride the message so the requester's own stale generation can ignore
        // one, exactly like `terminal:history:page`'s `history` label.
        // Only the bulk per-frame payload rides "preview" — `subscribed`/
        // `display:status` are small, latched, one-shot control replies the
        // requester is actively waiting on, and belong with the rest of the
        // control plane's priority instead of queued behind preview traffic.
        // The channel comes off PREVIEW_CHANNEL_MESSAGE_TYPES rather than a
        // literal, because the app-side gate reads the same set.
        await sendTerminalTo(message, source, signal);
      },
      retired(_address, attachmentId) {
        clipboardRouter.dropClient(source, attachmentId);
        const key = `${source}\0${_address.checkoutId}\0${_address.terminalId}`;
        hostReads.get(key)?.abort();
        hostReads.delete(key);
        if (source !== "loopback") terminalStreamHooks?.retired(source, attachmentId);
      },
    };
  }

  function viewerConnectionFor(source: ClientKey): TerminalViewerConnection {
    let connection = viewerConnections.get(source);
    if (!connection) {
      connection = frameHub.connect(viewerTransportFor(source));
      viewerConnections.set(source, connection);
    }
    return connection;
  }

  /** Bumped by `noteClientGone`. A `terminal:subscribe` resolves across the
   *  checkout-preparation await in `attachTransport`, so a close landing in
   *  that gap would otherwise hand a socket that no longer exists a fresh
   *  connection (`viewerConnectionFor` builds lazily) and a mark
   *  `noteClientGone` has already swept — output suppressed indefinitely for
   *  whoever reconnects under that same client key. */
  const clientGenerations = new Map<ClientKey, number>();

  /** Every ClientKey that has reached this core's inbound dispatch and has not
   *  since gone (`noteClientGone`). Core-wide, unlike a watcher's own
   *  per-checkout subscription map, so it is injected into every checkout's
   *  FileWatcher as the delta filter's attached-client roster: no client
   *  accounted for here means nobody has vouched for a narrower union, and a
   *  watcher with an empty roster sends every delta unfiltered — fail open
   *  rather than silently starve a client nobody has heard from yet.
   *
   *  Fed from the inbound choke point in `attachTransport` rather than from
   *  stream admission, so an RPC-only client (`state.snapshot` returns above
   *  `handleAbMessage`) still counts. */
  const attachedClients = new Set<ClientKey>();

  function dropViewerConnection(source: ClientKey): void {
    clipboardRouter.dropClient(source);
    for (const [key, controller] of hostReads) {
      if (key.startsWith(`${source}\0`)) { controller.abort(); hostReads.delete(key); }
    }
    if (!viewerConnections.has(source)) return;
    viewerConnections.get(source)?.close();
    viewerConnections.delete(source);
    const budget = terminalConnectionBudgets.get(source);
    if (budget && --budget.users === 0) terminalConnectionBudgets.delete(source);
  }
  // --- end terminal-frame delivery state ------------------------------------

  // What each client last said is on screen (`session:focus`), dropped when it
  // declares it can render nothing here (`client:focus-state`) or when its
  // socket goes away (`noteClientGone`). A dropped socket is the app's to
  // restate (`resyncFocus`); a pause is NOT — the app sends no `session:focus`
  // on the resume edge, so this file restores it from [pausedFocusByClient].
  // Read by the setup push (a run whose banner the user is watching must not
  // also buzz their phone) and by [visibleCheckouts] for a client that predates
  // `client:view-state`. The work-status read
  // state keeps its own copy in ProjectCore; this one exists because a core has
  // no way back into that reduction.
  const focusedSessionByClient = new Map<ClientKey, string>();
  /** What each paused client was focused on, so the resume edge can put it
   *  back. Keyed per DEVICE like everything else here: one app backgrounding
   *  must not restore focus into another's entry. */
  const pausedFocusByClient = new Map<ClientKey, string>();
  // Whether each client has declared it can render nothing here
  // (`client:focus-state`). connState.appFocusPaused is DERIVED from this rather
  // than last-writer-wins: with two apps attached, one of them backgrounding
  // would otherwise freeze the terminal stream of the device still in the
  // user's hand. An empty map reads unpaused — nobody has declared anything.
  const focusPausedByClient = new Map<ClientKey, boolean>();
  /** Each client's `client:view-state` lease: the checkout it shows (null =
   *  none of this project) and whether its Git tab is the visible view. A
   *  client present here has declared its own leases, so its `session:focus`
   *  no longer implies one — see [visibleCheckouts]. */
  const viewLeaseByClient = new Map<ClientKey, { checkoutId: string | null; gitTab: boolean }>();
  /** Relay clients that stayed attached past [legacyLeaseGraceMs] without a
   *  lease: apps older than `client:view-state`, read as showing main. */
  const legacyClients = new Set<ClientKey>();
  const legacyGraceTimers = new Map<ClientKey, ReturnType<typeof setTimeout>>();
  /** Starts the grace clock for a client that has declared no lease. Loopback
   *  is exempt: the desktop app ships with this bridge, so it is never older
   *  than the message. */
  function noteClientSeen(client: ClientKey): void {
    if (client === "loopback" || viewLeaseByClient.has(client)) return;
    if (legacyClients.has(client) || legacyGraceTimers.has(client)) return;
    const timer = setTimeout(() => {
      legacyGraceTimers.delete(client);
      if (viewLeaseByClient.has(client) || !attachedClients.has(client)) return;
      legacyClients.add(client);
      syncGitVisibility();
    }, legacyLeaseGraceMs);
    timer.unref?.();
    legacyGraceTimers.set(client, timer);
  }
  function forgetClientDeclarations(client: ClientKey): void {
    focusedSessionByClient.delete(client);
    if (focusPausedByClient.delete(client)) recomputeFocusPaused();
    pausedFocusByClient.delete(client);
    viewLeaseByClient.delete(client);
    forgetLegacyClient(client);
  }
  function forgetLegacyClient(client: ClientKey): void {
    const timer = legacyGraceTimers.get(client);
    if (timer) clearTimeout(timer);
    legacyGraceTimers.delete(client);
    legacyClients.delete(client);
  }
  function recomputeFocusPaused(): void {
    let any = false;
    for (const paused of focusPausedByClient.values()) {
      if (!paused) { connState.appFocusPaused = false; return; }
      any = true;
    }
    connState.appFocusPaused = any;
  }

  function createCheckoutRuntime(
    checkout: CheckoutRecord,
    runtimeConfig: AbConfig,
    agentSpec: CheckoutAgentSpec,
  ): CheckoutRuntime {
    return {
      checkout,
      config: runtimeConfig,
      agentSpec,
      configController: checkout.id === "main"
        ? configController
        : new ConfigController(join(checkout.path, "antgrid.yaml")),
      fileWatcher: null,
      fileSearcher: null,
      fileFinder: null,
      uploadManager: null,
      portDetector: null,
      tunnelManager: null,
      runningCommands: new Map(),
      cachedGitBranch: null,
      cachedGitFiles: [],
      cachedGitSync: EMPTY_SYNC_STATE,
      gitReadFingerprint: JSON.stringify([[], EMPTY_SYNC_STATE]),
      gitBranchInterval: null,
      gitPoll: createGitPollCadence(),
      gitFetchInterval: null,
      gitFetchAwaitingRead: false,
      gitRefreshTimer: null,
      gitVisible: false,
      gitDirty: false,
      gitReadAt: 0,
      gitDirs: null,
      gitDirWatcher: null,
      stopFetchedListener: null,
      publishedGitBlock: "",
      pendingGitRefreshes: new Set(),
      gitStatusSeq: 0,
      gitStatusApplied: 0,
      configuredTerminalIds: new Map(),
      servicesDeferred: false,
      started: false,
      disposed: false,
    };
  }

  const mainRuntime = createCheckoutRuntime(mainCheckout, config, agentSpecFromConfig());
  checkoutRuntimes.setRuntime("main", mainRuntime);

  function checkoutIdOf(msg: { checkoutId?: string }): string {
    return msg.checkoutId ?? "main";
  }

  function runtimeFor(msg: AbMessage): CheckoutRuntime {
    const checkoutId = "checkoutId" in msg && typeof msg.checkoutId === "string"
      ? msg.checkoutId
      : "main";
    return checkoutRuntimes.runtime(checkoutId) ?? mainRuntime;
  }

  function sendFromRuntime(runtime: CheckoutRuntime, msg: AbMessage, force = false): void {
    const stamped = { ...msg, checkoutId: runtime.checkout.id } as AbMessage;
    if (force) republishAb(stamped); else sendAb(stamped);
  }

  /** [sendFromRuntime] for a reply that answers ONE client's request rather
   *  than describing the project.
   *
   *  A directory listing is computed against the `includeIgnored` the
   *  REQUESTER asked for, and that flag is a per-install setting, so a
   *  broadcast reply rewrites every other client's tree with a picture built
   *  to someone else's preference — the frame carries no requestId and no echo
   *  of the flag, so nothing downstream can tell the two apart. Safe to target
   *  only because listings are not a replayed type: the replay cache is keyed
   *  by type, not by audience (see MessageBus.publishOnly). */
  function sendFromRuntimeTo(runtime: CheckoutRuntime, msg: AbMessage, only: ClientKey): void {
    sendAbTo({ ...msg, checkoutId: runtime.checkout.id } as AbMessage, only);
  }

  // parseMessageFast validates the message TYPE alone, so file:tree:children:request's
  // Zod `.max(64)` never runs on the live path — see git-log.ts's MAX_LOG_PAGE
  // comment. Clamped here instead.
  const MAX_CHILDREN_REQUEST_PATHS = 64;
  const MAX_RESOLVE_IN_FLIGHT = 8;

  function internalTerminalId(runtime: CheckoutRuntime, terminalId: string): string {
    if (sessions?.get(terminalId) || runtime.checkout.id === "main") return terminalId;
    const computed = runtime.configuredTerminalIds.get(terminalId)
      ?? `${runtime.checkout.id}:${terminalId}`;
    // The provisioning PTY owns `<checkoutId>:setup` (see `setupTerminalId`),
    // and `services:`/terminal slot names are unconstrained — a slot literally
    // named `setup` would otherwise land in the same TerminalManager slot and
    // reap the live run, or take over its retained transcript once it exits.
    const namespaced = computed === setupTerminalId(runtime.checkout.id)
      ? `${computed}:slot`
      : computed;
    runtime.configuredTerminalIds.set(terminalId, namespaced);
    // Re-recorded on every call, not just the first: terminal exit drops the
    // owner row, and a restarted slot reuses the same namespaced id.
    terminalOwners.set(namespaced, { checkoutId: runtime.checkout.id, externalId: terminalId });
    return namespaced;
  }

  /** internalTerminalId's lookup without its writes: a client-supplied id must
   *  not grow configuredTerminalIds or terminalOwners. */
  function peekInternalTerminalId(runtime: CheckoutRuntime, externalId: string): string | undefined {
    if (sessions?.get(externalId) || runtime.checkout.id === "main") return externalId;
    return runtime.configuredTerminalIds.get(externalId);
  }

  function terminalOwner(terminalId: string): { runtime: CheckoutRuntime; externalId: string } {
    const owner = terminalOwners.get(terminalId);
    const checkoutId = sessions?.get(terminalId)?.checkoutId ?? owner?.checkoutId ?? "main";
    return {
      runtime: checkoutRuntimes.runtime(checkoutId) ?? mainRuntime,
      externalId: owner?.externalId ?? terminalId,
    };
  }

  function sendTerminalFrame(msg: AbMessage): void {
    const terminalId = "terminalId" in msg && typeof msg.terminalId === "string"
      ? msg.terminalId
      : null;
    if (!terminalId) { sendAb(msg); return; }
    const { runtime, externalId } = terminalOwner(terminalId);
    const session = msg.type === "terminal:notification" ? sessions?.get(terminalId) : undefined;
    // Never in a session: its own notice says which session asks, the hook's does not.
    if (msg.type === "terminal:notification" && !session && hookAlertTwins.claim(msg)) return;
    const tool = session?.tool ?? (session?.command ? undefined : runtime.config.agent?.tool);
    const notice = msg.type === "terminal:notification" ? msg : undefined;
    const spec = notice && tool ? agentSpec(tool) : undefined;
    if (session && notice && spec?.repeatsHookNotification?.(notice)
      && sessions?.terminalObservation(session.id)?.notifications) return;
    const normalized = notice && spec?.normalizeTerminalNotification?.(notice);
    if (session && normalized) {
      // Route semantic requests through the shared channel so push and work
      // status observe the same prompt without a duplicate terminal toast.
      sendFromRuntime(runtime, agentNotification({
        notificationType: normalized.type,
        message: normalized.message,
        sessionId: session.id,
        sessionTitle: session.name,
        projectId: project.id,
      }));
      statusShadow?.observe(session.id, { kind: "notify", type: normalized.type });
      return;
    }
    const stamped = { ...msg, terminalId: externalId } as AbMessage;
    sendFromRuntime(runtime, stamped);
  }

  // Per-device view of the app sessions attached to this core's transport.
  // Wired by the remote/promotion transports; unset (null) in local mode, where
  // there is no relay transport at all.
  let peerSessionProvider: ((peerId: string) => PeerSessionView | null) | null = null;
  // Whether this core has EVER faced the relay. Sticky on purpose: a promotion
  // handle's stop() and the wizard stream's detach both null the provider while
  // leaving the core warm on its bus, and a core that then read itself as local
  // would hand a relay-origin frame the loopback carve-out — ungated by the
  // machine switch. A core that has faced the relay once stays gated for life.
  let relayEverAttached = false;
  function setPeerSessionProvider(fn: ((peerId: string) => PeerSessionView | null) | null) {
    peerSessionProvider = fn;
    if (fn) relayEverAttached = true;
  }
  // The project-stream registry's terminal-stream hooks, wired alongside peerSessionProvider so
  // a relay attachment's own QUIC stream can be ended from the ordinary
  // retirement/subscribe-reply paths without those paths knowing it exists.
  let terminalStreamHooks: TerminalStreamHooks | null = null;
  function setTerminalStreamHooks(hooks: TerminalStreamHooks | null) {
    terminalStreamHooks = hooks;
  }
  // Mobile-access gate, shared by every inbound path (bus verbs AND the
  // tunnel path, which bypasses the bus). An account-trusted app may
  // drive this project only while the machine is mobile-reachable. A LOOPBACK
  // frame is never gated: local control's trust boundary is the loopback socket
  // + token, and the desktop must keep driving its own machine with mobile
  // access off. The skip for a core that has never faced the relay is what the
  // old "no phone pubkey right now" test always meant: there is no relay-origin
  // frame for the switch to refuse, so the question does not arise. Fail-closed
  // otherwise: an unwired host provider reads as disabled.
  function remoteFrameAllowed(source: InboundSource): boolean {
    if (source === "loopback") return true;
    // NOT delegated to the outbound twin below, though the two read the same
    // switch. This carve-out is about where a frame CAME FROM, and only an
    // inbound gate can conclude anything from that; see `offMachineSendAllowed`.
    if (!relayEverAttached) return true;
    return remoteAccessEnabled();
  }

  /** {@link remoteFrameAllowed}'s outbound twin: whether a session here may
   *  send to another MACHINE. Deliberately no loopback carve-out of its own:
   *  the caller is always loopback (an agent through the MCP surface), so the
   *  source says nothing about whether the frame crosses a machine boundary;
   *  the destination does, and `api.ts` has already decided that before it asks.
   *
   *  And deliberately NO `relayEverAttached` carve-out, which is the whole
   *  difference from the inbound gate: by that same argument the source cannot
   *  settle this, and a core reaches a peer MACHINE through rows the app pushes
   *  into its directory — no relay of its own need ever have attached. Reading
   *  the switch as "on" there let `api.ts` offer an off-machine peer as
   *  addressable, accept the send, and hand it to a `dispatch` gate that holds
   *  it forever: the caller was told "it goes when the link is back" about a
   *  link the switch is what is keeping down. Fail-closed when unwired, for the
   *  same reason the inbound gate is. */
  function offMachineSendAllowed(): boolean {
    return remoteAccessEnabled();
  }

  // A session this bridge may address on the bus. Every session this bridge
  // holds is addressable — a session is the unit and there is no membership to
  // join — so the only two refusals left are
  // a session id this bridge does not hold and a machine with no relay device id
  // to stamp an address with. The coordinator's `addressable` is what tells
  // those two nulls apart for the caller.
  //
  // This is not the consent gate. The session directory's repo-key check and
  // the machine's remote-access switch are, and they sit in front of the
  // directory rather than here; a sender can still only reach a session it
  // was told the id of.
  //
  // Used only by the per-core FALLBACK coordinator below: when `opts.sessionBus`
  // is injected, the host answers `self` machine-wide through its own session
  // index (see host-server.ts), which resolves a session created moments ago
  // off the LIVE SessionManager the same way this does — never a debounce-lagged
  // disk snapshot.
  function sessionBusSelf(sessionId: string): SessionBusSelf | null {
    const machineId = opts.machineId?.() ?? null;
    if (!machineId) return null;
    const entry = sessions?.get(sessionId);
    if (!entry) return null;
    // Stamped here as well as on the host's own `self()`, because a core built
    // without a host answers for its own sessions and its deliveries render
    // from this ref — the same reason `projectLabel`/`sessionName` are here.
    const machineLabel = selfMachineLabel();
    return {
      key: { machineId, projectId: project.id, sessionId },
      ref: {
        machineId,
        projectId: project.id,
        sessionId,
        ...(machineLabel === undefined ? {} : { machineLabel }),
        projectLabel: project.name,
        sessionName: entry.name,
      },
    };
  }

  let busEventListener: ((event: SessionBusEvent) => void) | null = null;

  // The session bus for this project's sessions. Host-supplied and shared with
  // every other project the host has open (one coordinator per
  // MACHINE, not one per project) whenever a host built this core; a bare
  // agent with no host (14+ test files call `buildAgentCore` directly) falls
  // back to a coordinator scoped to this project alone — the exact idiom
  // `opts.pairedPhones ?? loadPairedPhones(abDir)` already uses above.
  const sessionBus: SessionBusCoordinator = opts.sessionBus ?? new SessionBusCoordinator({
    abDir,
    projectIdFor: () => project.id,
    self: sessionBusSelf,
    // A bare core has no relay link, so an off-machine send is refused
    // AGENT_NOT_READY instead of being held for a transport that never comes.
    addressable: () => false,
    offMachineSendAllowed,
  });
  // Declared ahead of the listener below, unlike the hoisted functions that use
  // it: a `const` in the temporal dead zone would throw on an event that arrived
  // during construction.

  // The consumer that turns THIS project's bus events into lines its own
  // agents read (defined below; hoisted, so the forward reference is safe).
  // Registered on the coordinator rather than passed at construction, because
  // a host-shared coordinator fires one `onEvent` for every project on the
  // machine and must fan each one to the right project's own consumer — see
  // `setListener`'s doc.
  sessionBus.setListener(project.id, (event) => {
    deliverBusEvent(event);
    busEventListener?.(event);
  });
  if (!opts.sessionBus) {
    // Fallback path only: a standalone/test core with no host to have resumed
    // the coordinator on its behalf.
    // Hydrate whatever a previous process left in flight. Without it a cold
    // coordinator holds no sessions, so nothing re-arms the retries a killed
    // bridge queued and a finished task's report never goes. The host-injected
    // case resumes once, machine-wide, at host start instead (see
    // HostServer's constructor) — every warm core calling this too would
    // re-enumerate the whole machine on every core start, the reconnect-storm
    // shape this repo has already paid for twice.
    sessionBus.resume();
  }

  /** Turn one inbound bus event into the line its session reads, and hand that
   *  line to whoever owns delivery. The mapping lives in `deliver-event.ts`, so
   *  the core decides nothing about WHAT an arrival says — only where the
   *  rendered line goes. */
  function deliverBusEvent(event: SessionBusEvent): void {
    let line: Omit<QueuedLine, "queuedAt"> | null = null;
    try {
      line = lineForEvent(event);
    } catch (err) {
      // The coordinator has already folded and acked by the time it announces,
      // so throwing back into it would fail a settled fold over a rendering
      // problem that costs one delivery.
      // The name alone: the renderer holds the peer's own words, and a throw
      // from it is the most likely place for one to reach a log line.
      log.warn("could not render a session-bus delivery: %s", errorName(err));
      return;
    }
    if (!line) return;
    deliverLine(line);
  }

  /** Hand a rendered line to whoever owns delivery: the turn-boundary queue when
   *  one is wired, this core's own submit otherwise. */
  function deliverLine(line: Omit<QueuedLine, "queuedAt">): void {
    if (opts.queueBusLine) { opts.queueBusLine(line); return; }
    injectBusLine(line.sessionId, line.text);
  }

  /** Will a turn-open edge follow a submit into this session?
   *
   *  The live observation first: a session whose hook integration was
   *  invalidated reports false however its spec reads, and a caller that waited
   *  on its word would hold the line until the attempt cap dropped it. The spec
   *  answers for a session the manager has not launched. */
  function busSubmitIsConfirmable(sessionId: string): boolean {
    const live = sessions?.terminalObservation(sessionId);
    return live ? live.turnStart : reportsTurnStart(agentKeyFor(sessionId));
  }

  /** Submit one line into a session, or report that it did not land.
   *
   *  `injectReply` returns nothing, so the outcome has to be decided here: a
   *  session with no live agent swallows the submit, and a queue told the line
   *  went in would drop the only notice the other side is ever getting. Even a
   *  successful write is not evidence the agent read the text — it can sit
   *  unsubmitted in a composer — so an agent that announces its turns is
   *  reported `"awaiting-turn"` and left for its own turn-start to settle. */
  function injectBusLine(sessionId: string, text: string): BusInjectOutcome {
    const key = lineKey(text);
    if (!sessions?.get(sessionId)?.running) {
      // A refusal here is invisible everywhere else: the queue keeps the line
      // at its head and retries quietly, the sender was acked long before, and
      // no stage below is reached to say anything. `known` separates a session
      // this core has never heard of from one it holds and is not running.
      log.debug({ ...key, sessionId, known: sessions?.get(sessionId) !== undefined }, "bus inject: refused, session not running");
      return "refused";
    }
    // The last boundary before another machine's words become keystrokes. The
    // renderer already neutralized them, so a difference here is an upstream bug
    // rather than an expected input — hence the warn.
    //
    // Reduced and NOT refused, deliberately: `drain` leaves an undelivered line
    // at the head of its session's queue, so refusing here would make one bad
    // line a poison pill that blocks every later delivery to that session for
    // good. The characters are gone either way; only the queue survives.
    const safe = neutralizeFenced(text);
    if (safe !== text) {
      log.warn("stripped control characters from a session-bus line to %s", sessionId);
    }
    try {
      busAdapter.injectReply(sessionId, safe);
      const confirmable = busSubmitIsConfirmable(sessionId);
      // The sanitized key too when it differs, because that is the key every
      // stage BELOW this one will carry, and a walk that stopped joining here
      // would otherwise look like a delivery that never reached the PTY.
      log.debug(
        { ...key, sessionId, confirmable, ...(safe === text ? {} : { sanitizedSha: lineKey(safe).sha }) },
        "bus inject: handed to the adapter",
      );
      return confirmable ? "awaiting-turn" : "submitted";
    } catch (err) {
      log.warn({ ...key, sessionId, err: errorName(err) }, "bus inject: adapter threw");
      return "refused";
    }
  }

  /** The one place a session is built from a launch spec, shared by the app's
   *  `session:create` and the bus's, so the two cannot drift on defaults. */
  function createSessionFromSpec(
    s: SessionManager,
    name: string | undefined,
    spec: SessionLaunchSpec,
  ): SessionEntry | Promise<SessionEntry> {
    return s.create(name, {
      ...spec,
      approvalPolicy: spec.approvalPolicy ?? "default",
      isolation: spec.isolation ?? "shared",
    });
  }

  const sessionBusApi: SessionBusApi = createSessionBusApi({
    coordinator: sessionBus,
    abDir,
    projectId: project.id,
    projectName: project.name,
    machineId: () => opts.machineId?.() ?? null,
    // The terminal id IS the session id for every agent session, so a tool
    // caller's slot resolves its own session; a service PTY names none and is
    // answered as having no bus surface at all.
    ...(opts.sessionDirectory ? { directory: opts.sessionDirectory } : {}),
    ...(opts.startSession ? { startSession: opts.startSession } : {}),
    ...(opts.busRequest ? { request: opts.busRequest } : {}),
    membership: (terminalId) => {
      const entry = sessions?.get(terminalId);
      if (!entry) return null;
      return {
        sessionId: entry.id,
        ...(entry.name ? { sessionName: entry.name } : {}),
      };
    },
    remoteAccessEnabled: offMachineSendAllowed,
  });

  /** Admits a tunnel QUIC stream: called by `TunnelStreamRegistry` once a
   *  stream's head record names `checkoutId`, so the checks a tunnel verb used
   *  to run inline in `handleTunnelMessage` run here instead, in the same
   *  order. Never opens or promotes a core — `checkoutRuntimes.runtime` is a
   *  lookup over what is already running. */
  const tunnelStreams: TunnelStreamServer = {
    admit(peerId, checkoutId) {
      // Tunnel streams forward raw TCP to localhost:<port> and return what it
      // answers, so a phone could otherwise read a project's dev-server/preview
      // data without ever touching the bus dispatch gate. Gate here too. Only
      // relay traffic reaches a native stream — the loopback owner speaks the
      // bus (and opens no such stream).
      if (!remoteFrameAllowed("relay")) {
        return { ok: false, refusal: { code: "NOT_ALLOWED", message: "mobile access is disabled" } };
      }
      const runtime = checkoutRuntimes.runtime(checkoutId);
      if (!runtime) {
        return { ok: false, refusal: { code: "NOT_ALLOWED", message: "unknown checkout" } };
      }
      if (!runtime.tunnelManager) {
        return { ok: false, refusal: { code: "NOT_ALLOWED", message: "tunnels are not available for this checkout" } };
      }
      return { ok: true, manager: runtime.tunnelManager };
    },
  };

  /** Admits an upload QUIC stream: called by `UploadStreamRegistry` once
   *  a stream's open frame names `checkoutId`. Shares the switch and
   *  checkout-routing gate with `tunnelStreams.admit`, but a preview stream
   *  only ever reads an ALREADY-running checkout while an upload may need to
   *  start one — a stream open bypasses `attachTransport`'s bus-level dispatch
   *  entirely, so this replicates its lazy `checkoutRuntimes.resolve` +
   *  `prepareCheckoutRuntime` for the socket-path upload verbs
   *  (`CHECKOUT_VARIABLE_MESSAGE_TYPES`) directly. */
  const uploadStreams: UploadStreamServer = {
    async admit(peerId, checkoutId) {
      if (!remoteFrameAllowed("relay")) {
        return { ok: false, refusal: { code: "NOT_ALLOWED", message: "mobile access is disabled" } };
      }
      if (sessions?.isCheckoutDeleting(checkoutId)) {
        return { ok: false, refusal: { code: "NOT_ALLOWED", message: "this checkout is being deleted" } };
      }
      let runtime: CheckoutRuntime;
      try {
        const checkout = await checkoutRuntimes.resolve(checkoutId);
        if (!checkout) {
          return { ok: false, refusal: { code: "NOT_ALLOWED", message: "unknown checkout" } };
        }
        // Re-checked after the store lookup: a delete that started during that
        // await would otherwise have its checkout re-prepared right here.
        if (sessions?.isCheckoutDeleting(checkoutId)) {
          return { ok: false, refusal: { code: "NOT_ALLOWED", message: "this checkout is being deleted" } };
        }
        runtime = checkoutId === "main" ? mainRuntime : await prepareCheckoutRuntime(checkout);
      } catch (error) {
        log.warn("Checkout lookup failed for upload stream, checkout %s: %s", checkoutId, error);
        return { ok: false, refusal: { code: "NOT_ALLOWED", message: "checkout lookup failed" } };
      }
      if (!runtime.uploadManager) {
        return { ok: false, refusal: { code: "NOT_ALLOWED", message: "uploads are not available for this checkout" } };
      }
      return { ok: true, manager: runtime.uploadManager };
    },
  };

  /** Answers to the session verbs and commits a retry must not run twice,
   *  keyed by the action's own requestId: a retry whose first answer was lost
   *  gets that answer back instead of a second create or commit. Only
   *  successes are kept, since a refusal or failure may well pass on a retry.
   *  Lost with the core, which ends every action in flight anyway. */
  const verbReplies = new IdempotencyCache<AbMessage>();
  type VerbClaim = Extract<IdempotencyClaim<AbMessage>, { state: "new" }>;
  const MAX_VERB_REQUEST_ID_LENGTH = 200;

  /** The action's own parameters, so a reused requestId that asks for
   *  something different runs instead of replaying an earlier success. Never
   *  the stream or client: a retry arrives on a new connection. */
  function verbParams(...params: unknown[]): string {
    return JSON.stringify(params);
  }

  function verbKey(scope: string[], requestId: unknown): string | undefined {
    if (typeof requestId !== "string" || requestId.length === 0 || requestId.length > MAX_VERB_REQUEST_ID_LENGTH) return undefined;
    return [...scope, requestId].join("\0");
  }

  /** undefined: no usable key, so the verb runs uncached. null: this asker has
   *  been answered already and the verb must not run. */
  function claimVerb(key: string | undefined, label: string, client: ClientKey): VerbClaim | null | undefined {
    if (key === undefined) return undefined;
    const claim = verbReplies.claim(key);
    if (claim.state === "new") return claim;
    if (claim.state === "done") {
      sendAbTo(claim.reply, client);
    } else {
      // The first attempt's result is broadcast to every attached client, the
      // retrying one included, so a second copy would only be noise.
      log.debug("Dropping a duplicate %s while the first attempt is still running", label);
    }
    return null;
  }

  /** Stores the result BEFORE it goes out, so a retry that races the
   *  broadcast finds it rather than running the verb again. */
  function finishVerb(claim: VerbClaim | null | undefined, result: AbMessage): void {
    const succeeded = result.type === "session:result" ? result.ok
      : result.type === "git:commit-result" ? result.success
      : false;
    if (succeeded) claim?.settle(result); else claim?.release();
    sendAb(result);
  }

  // [client] is who sent this frame — needed only by the work-status read state,
  // which tracks what each client has on screen separately. Everything else in
  // here is authorized at the bus handler and does not care.
  function handleAbMessage(msg: AbMessage, client: ClientKey, peerId?: string, clientGeneration = clientGenerations.get(client) ?? 0) {
    if ((clientGenerations.get(client) ?? 0) !== clientGeneration) return;
    if (client !== "loopback" && !remoteFrameAllowed("relay")) return;
    if (msg.type.startsWith("terminal:clipboard:")) {
      if (!CLIPBOARD_INBOUND_TYPES.has(msg.type)) return;
      const parsed = TerminalClipboardMessageSchema.safeParse(msg);
      if (!parsed.success) return;
      const record = parsed.data;
      if (!clipboardEligible(record, client, clientGeneration)) return;
      const context = clipboardContext(record);
      switch (record.type) {
        case "terminal:clipboard:claim": {
          const owner = clipboardRouter.claim(context, client, clientGeneration);
          sendAbToItsChannel(createMessage("terminal:clipboard:claimed", {
            ...context, requestId: record.requestId,
            ...(owner ? { grant: { claimId: owner.claimId, epoch: owner.epoch, lifetimeMs: 5000 } } : { reason: "conflict" as const }),
          }), client);
          break;
        }
        case "terminal:clipboard:release":
          clipboardRouter.release(context, client, record.claimId, record.epoch);
          break;
        case "terminal:clipboard:read-host": {
          const key = `${client}\0${record.checkoutId}\0${record.terminalId}`;
          if (hostReads.has(key)) return;
          const controller = new AbortController();
          hostReads.set(key, controller);
          void readHostClipboard({ signal: controller.signal }).then(async (result) => {
            if (controller.signal.aborted || !clipboardEligible(context, client, clientGeneration)) return;
            await sendTerminalTo(createMessage("terminal:clipboard:host-text", {
              ...context, requestId: record.requestId,
              ...("text" in result ? { text: Buffer.from(result.text, "utf8").toString("base64") } : result),
            }), client, controller.signal);
          }).catch(() => {}).finally(() => { if (hostReads.get(key) === controller) hostReads.delete(key); });
          break;
        }
        case "terminal:clipboard:result": break;
      }
      return;
    }
    // Every frame that acts on a session row passes the lead's row table first,
    // before any handler below can see it. It runs with the lead off too: a lead
    // row or a lead-made worker that outlives a flag flip stays contained.
    const guarded = guardVerbOf(msg);
    if (guarded) {
      const row = sessions?.get(guarded.sessionId);
      if (row && (isLeadRow(row) || leadOwned(row))) {
        const refusal = leadVerbRefusal(
          row, guarded.verb, guarded.detail, leadGuardContext(),
        );
        if (refusal) {
          log.warn({ component: "lead", verb: guarded.verb, code: refusal.code }, "lead_row_verb_refused");
          const reply = refusalReply(msg, refusal);
          if (reply) sendAbTo(reply, client);
          return;
        }
        if (guarded.verb === "session:stop" || guarded.verb === "terminal:stop") expectedStops.add(guarded.sessionId);
        else if (guarded.verb === "agent:permission-resolve" && guarded.detail?.permissionId) {
          workerPromptOptions.get(guarded.sessionId)?.delete(guarded.detail.permissionId);
        } else if (guarded.verb === "agent:prompt" && leadOwned(row) && msg.type === "agent:prompt") {
          lead?.onUserPromptToWorker(guarded.sessionId, msg.text, msg.commandId);
        } else if (msg.type === "agent:question-resolve" && leadOwned(row)) {
          // Before the forward below: ChatSession.resolveQuestion emits its
          // retraction synchronously, and the service must already know why.
          lead?.onWorkerQuestionAnsweredInSession(guarded.sessionId, msg.questionId, msg.answer);
        }
      }
    }
    switch (msg.type) {
      case "lead:request": {
        const stillAttached = () =>
          (clientGenerations.get(client) ?? 0) === clientGeneration
          && (client === "loopback" || (remoteFrameAllowed("relay") && !!peerId && !!peerSessionProvider?.(peerId)));
        if (!stillAttached()) break;
        const requestId = typeof msg.requestId === "string" ? msg.requestId : "";
        const reply = (body: LeadResultBody) => {
          if (!stillAttached()) return;
          sendAbTo(createMessage("lead:result", { requestId, ...body }), client);
        };
        if (!lead) {
          reply({ ok: false, error: { code: "LEAD_DISABLED", message: "The orchestrator is turned off on this computer." } });
          break;
        }
        const request = LeadRequestWire.safeParse(msg);
        if (!request.success) {
          reply({ ok: false, error: { code: "INVALID_ARGUMENT", message: "That request is not valid." } });
          break;
        }
        const { action } = request.data;
        void leadReplay
          .run(client, request.data.requestId, async (): Promise<LeadResultBody> => {
            try {
              return { ok: true, result: await lead.request(action, { clientId: client, local: client === "loopback" }) };
            } catch (err) {
              if (err instanceof LeadRefusal) {
                return { ok: false, error: { code: err.code, message: err.message, ...(err.detail ? { detail: err.detail } : {}) } };
              }
              captureBridgeError(err, "lead:request");
              log.error({ component: "lead", errorName: errorName(err) }, "lead_request_failed");
              return { ok: false, error: { code: "INTERNAL", message: "The orchestrator request failed." } };
            }
          }, action.kind)
          .then(reply);
        break;
      }
      // Outbound only; one arriving from a client is not applied.
      case "lead:result":
      case "lead:state":
      case "lead:notice":
        break;
      case "memory:request": {
        const validate = () => {
          if ((clientGenerations.get(client) ?? 0) !== clientGeneration
            || (client !== "loopback" && (!remoteFrameAllowed("relay") || !peerId || !peerSessionProvider?.(peerId)))) {
            throw new MemoryError("FORBIDDEN", "The authenticated project connection is no longer available.");
          }
        };
        try { validate(); } catch { break; }
        const request = MemoryRequestMessage.safeParse(msg);
        if (!request.success) {
          sendAbTo(createMessage("memory:result", { requestId: msg.requestId, ok: false, error: memoryFailure(request.error) }), client);
          break;
        }
        const respond = (fields: { ok: boolean; result?: Record<string, unknown>; error?: { code: string; message: string } }) => {
          try { validate(); } catch { return; }
          sendAbTo(createMessage("memory:result", { requestId: request.data.requestId, ...fields }), client);
        };
        if (!opts.memoryForApp) {
          respond({ ok: false, error: { code: "UNAVAILABLE", message: "Memory is unavailable in this process." } });
          break;
        }
        void opts.memoryForApp(request.data.request, validate, peerId)
          .then((result) => respond({ ok: true, result }))
          .catch((error) => respond({ ok: false, error: memoryFailure(error) }));
        break;
      }
      case "memory:result": break;
      // Bus frames travel sealed over the relay, never on a project stream, so
      // one arriving here is not applied.
      case "session-bus:notify":
      case "session-bus:fetch":
      case "session-bus:fetch:result":
        log.warn("Dropping %s: bus frames are not accepted on a project stream (project %s)", msg.type, project.id);
        break;
      // The app reading THIS machine's bus, as against another
      // machine's frames, which never arrive here. All three are answered from `sessionBusApi` —
      // the same object the loopback MCP routes spend — rather than reaching
      // into the coordinator here: a human surface and an agent tool that each
      // decided who is reachable would eventually disagree, with nothing to say
      // which was right.
      //
      // The frame names a SESSION and the api takes a terminal id: for an agent
      // session those are one value (`api-server.ts` resolves every loopback
      // route on the same identity), and a frame naming anything else resolves
      // to no session and is REFUSED rather than answered about someone.
      //
      // These carry no context, so what bounds them is the gate every
      // relay-origin frame already passes — `remoteFrameAllowed` — plus the
      // api's own membership check, which admits only a session this project
      // holds.
      case "session-bus:directory": {
        const { requestId, sessionId } = msg;
        // Off the switch: the directory reads a branch per project, which is a
        // git spawn, and every other frame on this stream would queue behind it.
        void (async () => {
          const answer = await sessionBusApi.listSessions(sessionId);
          sendAb(
            isRefusal(answer)
              ? createMessage("session-bus:directory:result", { requestId, error: answer.error, code: answer.code })
              : createMessage("session-bus:directory:result", {
                requestId,
                sessions: answer.sessions,
                truncated: answer.truncated,
                reach: answer.reach,
                machineId: answer.machineId,
              }),
          );
        })();
        break;
      }
      case "agent:prompt":
      case "agent:permission-resolve":
      case "agent:question-resolve":
        // A human answer from the app. Injected prompts call
        // structured.handleAgentMessage directly and never pass through here.
        sessionBus.clearHalt(msg.sessionId);
        sessions?.markUserActivity(msg.sessionId);
        // A RESOLVE additionally unblocks the session: the block is gone and the
        // agent resumes on THIS session, so report it now rather than waiting for
        // the driver's next outbound frame — that is what flips the session's dot
        // from "needs you" back to "working" the instant the user replies. A bare
        // prompt is excluded; its driver emits a real `agent:turn-start`. Not
        // onTurnStart either: a resolve that raced a retraction has nothing to
        // resume, and must not open a turn nothing will close.
        if (msg.type !== "agent:prompt") {
          opts.onAnswer?.(
            msg.sessionId,
            msg.type === "agent:permission-resolve" ? msg.permissionId : msg.questionId,
          );
        }
        void structured?.handleAgentMessage(msg);
        return;
      case "agent:cancel":
        void structured?.handleAgentMessage(msg);
        return;
      // Pure routing, deliberately: stopping ONE background task neither answers
      // a prompt nor ends the turn the task was spawned from — the agent keeps
      // working.
      case "agent:task-stop":
      case "agent:set-config":
      case "agent:session-action":
        void structured?.handleAgentMessage(msg);
        return;
    }
    // Before the `!manager` gate: the app sends its lease on every (re)establish,
    // which can land before setupServices has started the runtimes — the lease
    // must still be on record when they start.
    if (msg.type === "client:view-state") {
      // parseMessageFast never ran the schema.
      const lease = ClientViewStateMessage.safeParse(msg);
      if (!lease.success) return;
      viewLeaseByClient.set(client, { checkoutId: lease.data.checkoutId, gitTab: lease.data.gitTab });
      forgetLegacyClient(client);
      syncGitVisibility();
      return;
    }
    // Answered here, before the `!manager` gate below: neither frame touches
    // a PTY, and a request arriving in the gap before setupServices or after
    // teardownServices must still get a reply — the app's `childrenLoading`
    // has no backstop poll to fall back on the way the old whole-tree pull
    // does, so a silent drop there spins forever.
    if (msg.type === "file:tree:root:request" || msg.type === "file:tree:children:request") {
      const runtime = runtimeFor(msg);
      // Answer only the checkout that ASKED.
      // `runtimeFor` falls back to mainRuntime for an id with no runtime yet,
      // and sendFromRuntimeTo restamps the reply with the RESOLVED runtime's
      // id — so a fallback answer is filtered out by the requester and
      // force-pushes main's picture to everyone else instead.
      if (runtime.checkout.id !== checkoutIdOf(msg)) return;
      const fw = runtime.fileWatcher;
      const includeIgnored = msg.includeIgnored !== false; // default TRUE: the tree browses
      if (msg.type === "file:tree:root:request") {
        if (!fw) {
          sendFromRuntimeTo(runtime, createMessage("file:tree:children", {
            listings: [{ path: "", children: [], missing: true as const }],
            seq: 0,
          }), client);
          return;
        }
        // `> 0` is not redundant. Seq 0 is both "this watch root has never
        // flushed" and the seq the no-watcher answer above had to invent, so a
        // caller holding 0 may be holding that empty root. Re-listing costs one
        // depth-1 readdir; answering `unchanged` would leave the app empty
        // until some unrelated edit happened to bump the seq.
        if (msg.sinceSeq !== undefined && msg.sinceSeq > 0 && msg.sinceSeq === fw.currentSeq()) {
          sendFromRuntimeTo(runtime, createMessage("file:tree:unchanged", { seq: msg.sinceSeq }), client);
        } else {
          sendFromRuntimeTo(runtime, createMessage("file:tree:children", {
            listings: [fw.getRootListing(includeIgnored)],
            seq: fw.currentSeq(),
          }), client);
        }
        // Outside the branch above on purpose: staging, a branch move and a
        // commit all change the decorations without touching a watched path,
        // so an unchanged tree says nothing about the status drawn on it.
        // The app asks for this on every (re)connect and on a pull-to-refresh,
        // and the git decorations belong to the same picture as the tree —
        // answering with a listing alone left the changes list showing
        // whatever the replay cache last held. Forced, not merely
        // unconditional: the request means the app doubts what it has, and a
        // doubted status is usually byte-identical to the cached one — which
        // the bus's dedup drops before any subscriber, leaving a
        // pull-to-refresh with no answer and no way to ever get one.
        trackGitRefresh(runtime, refreshAndPublish(runtime, { forceStatus: true }).catch(() => {}));
        return;
      }
      // file:tree:children:request. `paths` may be anything the wire sends —
      // parseMessageFast never validated it (D-A) — so a non-array or a
      // non-string entry must not reach listDirectoryBatch.
      const asked = (Array.isArray(msg.paths) ? msg.paths : [])
        .filter((p): p is string => typeof p === "string");
      const distinct = [...new Set(asked)];
      const paths = distinct.slice(0, MAX_CHILDREN_REQUEST_PATHS);
      // Every path that survived the type filter gets a listing, even the ones
      // the clamp refused: the reply carries no requestId and no echo of the
      // request, so the app can only clear a path's loading flag by seeing that
      // path named. A silently dropped path spins forever.
      const refused = distinct.slice(MAX_CHILDREN_REQUEST_PATHS)
        .map((p) => ({ path: p, children: [], missing: true as const }));
      if (!fw) {
        sendFromRuntimeTo(runtime, createMessage("file:tree:children", {
          listings: distinct.map((p) => ({ path: p, children: [], missing: true as const })),
          seq: 0,
        }), client);
        return;
      }
      sendFromRuntimeTo(runtime, createMessage("file:tree:children", {
        listings: [...fw.getChildListings(paths, includeIgnored), ...refused],
        seq: fw.currentSeq(),
      }), client);
      return;
    }
    // No reply and no ack (wire contract) — answered here, before `manager`,
    // for the same reason as the pair above: there being nothing to hand
    // back is what makes that safe rather than merely convenient. `client`
    // is the subscription's key (message-bus.ts's ClientKey — already the
    // "loopback" sentinel for the desktop owner and a peerId for everyone
    // else, so no new identity space is needed here).
    if (msg.type === "file:tree:subscribe") {
      const runtime = runtimeFor(msg);
      // Same wrong-checkout guard as the pair above: a fallback answer would
      // apply this client's subscription to mainRuntime's watcher instead of
      // the checkout it actually asked about.
      if (runtime.checkout.id !== checkoutIdOf(msg)) return;
      runtime.fileWatcher?.setSubscription(client, msg.paths);
      return;
    }
    // Same reasoning as the file:tree:*:request pair above: a mention popup's
    // loading state has no backstop poll either, so file:find must answer even
    // in the setup/teardown gap where `manager` is absent.
    if (msg.type === "file:find") {
      const runtime = runtimeFor(msg);
      if (runtime.checkout.id !== checkoutIdOf(msg)) return;
      const requestId = typeof msg.requestId === "string" ? msg.requestId : "";
      const projectId = typeof msg.projectId === "string" ? msg.projectId : "";
      // `disposed` is set by teardownCheckoutRuntime while the registry row
      // deliberately survives until the sweep's last line, so without this a
      // find fired from a still-open popup spawns a fresh engine process
      // holding a worktree `git worktree remove` is about to delete.
      if (runtime.disposed) {
        sendFromRuntime(runtime, createMessage("file:find-result", {
          projectId,
          requestId,
          entries: [],
          truncated: true,
          engine: "none" as const,
          error: "checkout is being deleted",
        }));
        return;
      }
      if (!runtime.fileFinder) {
        sendFromRuntime(runtime, createMessage("file:find-result", {
          projectId,
          requestId,
          entries: [],
          truncated: true,
          engine: "none" as const,
          error: "file search unavailable",
        }));
        return;
      }
      void runtime.fileFinder.find(msg).catch((err: unknown) => {
        sendFromRuntime(runtime, createMessage("file:find-result", {
          projectId,
          requestId,
          entries: [],
          truncated: true,
          engine: "none" as const,
          error: err instanceof Error ? err.message : String(err),
        }));
      });
      return;
    }
    if (!manager) return;
    const runtime = runtimeFor(msg);
    switch (msg.type) {
      case "terminal:bell":
        // Only the authoritative VT may originate side effects.
        break;
      case "terminal:input": {
        // The app sends a composer send as one `line + CR` frame, so the split has to happen here: two
        // relay-routed frames arrive back to back and the bridge writes them as
        // they arrive, which gives the phone no way to time the gap itself.
        const id = internalTerminalId(runtime, msg.terminalId);
        const runId = manager.runId(id);
        if (runId && isClipboardUserInput(msg.data)) {
          clipboardRouter.interact({ checkoutId: runtime.checkout.id, terminalId: msg.terminalId, runId, attachmentId: "" }, client);
        }
        const line = submittedLine(msg.data);
        // Baseline the transcript-interrupt confirmation BEFORE the key reaches
        // the PTY — Codex's own interrupt marker lands ~36ms after the key, so
        // reading the transcript's size after the write below risks losing that
        // race on a fast CLI. sessions?.get, not agentKeyFor: the latter falls
        // back to the project's default tool for ANY terminal id, including a
        // service PTY or a config `terminals:` slot — neither runs a turn a
        // transcript could confirm interrupted. See shouldArmInterruptConfirm.
        if (sessions?.get(msg.terminalId)) {
          const transcriptPath = sessions.getAgentTranscriptPath(msg.terminalId);
          const predicate = shouldArmInterruptConfirm(
            agentKeyFor(msg.terminalId), msg.data,
            opts.isTurnOpenFor?.(msg.terminalId) ?? false, transcriptPath,
          );
          if (predicate) {
            interruptConfirmer.arm(msg.terminalId, transcriptPath!, predicate, () => endInterruptedTurn(msg.terminalId));
          }
        }
        if (line === null) manager.write(id, msg.data);
        else manager.submit(id, line);
        statusShadow?.input(msg.terminalId, msg.data, "user");
        // Everything below reads the frame as "the user did something". A focus
        // or mouse report is the viewer's VT engine answering a mode the guest
        // turned on, so it goes to the PTY and stops there.
        if (isTerminalReport(msg.data)) break;
        // Typing into a session counts as activity — float it up the drawer.
        // No-ops for non-session terminals (service PTYs).
        sessions?.touch(msg.terminalId);
        // Only a submit is the user acting on the session; a bare keystroke is
        // typing in progress and would re-sort the list on every key.
        if (isSubmitKeystroke(msg.data)) sessions?.markUserActivity(msg.terminalId);
        // Answers whatever the hook reported this session as blocked on.
        // A terminal-mode session has no resolve frame — the keystroke IS the
        // answer — so without this its "needs you" dot outlives the block. A
        // SUBMIT additionally means "prompt started", the only turn-start an
        // agent without a pre-turn hook can give us (see work-status.ts).
        // Not while the agent itself says it is still blocked: that key moved
        // around in the prompt, or answered the first of several.
        if (!agentPromptStates.get(msg.terminalId)?.blocked) {
          opts.onUserReply?.(msg.terminalId, {
            submitted: isSubmitKeystroke(msg.data),
            typed: hasTypedContent(msg.data),
            command: opensCommandLine(msg.data),
          });
        }
        // ...and lifts a session-bus no-progress halt. The halt waits on a human
        // looking; a human submitting into that session is the only such
        // signal a bridge can observe, and an agent cannot forge it because
        // nothing an agent submits arrives as terminal input.
        if (isSubmitKeystroke(msg.data)) {
          sessionBus.clearHalt(msg.terminalId);
          // ...and starts the /hook-alive deadline. Internal id on purpose.
          hookAliveProbe.arm(id);
        }
        break;
      }
      case "terminal:start": {
        const savedService = (runtime.config.services ?? []).find((s) => s.name === msg.terminalId);
        const isSession = !!sessions?.get(msg.terminalId);
        if (isSession) {
          // Sessions are started via session:start (which goes through pending).
          // A stray terminal:start for a session is ignored.
          break;
        }
        const savedCommand = savedService?.command;
        const savedArgs = savedService?.args;
        const savedCwd = savedService?.workingDir;
        const savedEnv = savedService?.env;
        const savedName = savedService?.name;
        manager.spawn({
          terminalId: internalTerminalId(runtime, msg.terminalId),
          name: msg.name ?? savedName,
          command: msg.command ?? savedCommand,
          args: msg.args ?? savedArgs,
          cwd: msg.cwd ?? savedCwd ?? runtime.checkout.path,
          env: msg.env ?? savedEnv,
          type: savedService ? "service" : undefined,
        });
        sendStatus();
        break;
      }
      case "terminal:stop": {
        // A session id reaches this verb — `internalTerminalId` returns one
        // verbatim — and a session PTY is `type: "agent"`, so it takes the
        // grace. It has to take it through `SessionManager`, which is the only
        // thing that records a session as stopping: without that the row keeps
        // reading as running for the whole grace and the Start pressed inside
        // it hits `startNow`'s already-running guard, exactly as `terminal:start`
        // above refuses a session id rather than racing `session:start`.
        if (sessions?.get(msg.terminalId)) {
          sessions.stop(msg.terminalId);
          sendStatus();
          break;
        }
        // Budgeted, not promised: `gracefulBudget` answers 0 for a service or
        // an ad-hoc terminal, and a user terminal someone is running an agent
        // in is the case the budget exists for.
        manager.kill(internalTerminalId(runtime, msg.terminalId), AGENT_GRACE_MS);
        sendStatus();
        break;
      }
      case "terminal:forget": {
        // Closing a user terminal's tab. A stop alone leaves the stopped row and
        // its saved screen behind, so the tab returns on the next connection
        // (a restart, another device). Services and sessions are never closed
        // this way: their rows belong to the config and the session list.
        if (sessions?.get(msg.terminalId)
          || (runtime.config.services ?? []).some((s) => s.name === msg.terminalId)) break;
        const forgetId = internalTerminalId(runtime, msg.terminalId);
        manager.kill(forgetId, AGENT_GRACE_MS);
        manager.forget(forgetId);
        sendStatus();
        break;
      }
      case "terminal:resize":
        manager.resize(
          internalTerminalId(runtime, msg.terminalId),
          msg.clientId,
          msg.cols,
          msg.rows,
          msg.baseDriverClientId,
          msg.intent,
        );
        break;
      case "file:read": {
        const fw = runtime.fileWatcher;
        if (fw) {
          fw.handleFileReadRequest(msg.path);
        } else {
          log.warn("file:read for unknown projectId: %s", msg.projectId);
        }
        break;
      }
      case "file:resolve-path": {
        // A request this case will not resolve still gets an answer: the app
        // waits on the requestId, and silence reads there as an unreachable
        // machine after its timeout. `busy` marks a request turned away
        // unexamined, which is not evidence that the path is absent.
        const answerUnresolved = (busy: boolean): void => {
          sendAbToItsChannel(createMessage("file:resolve-path-result", {
            ...unresolvedResolvePathReply(msg.projectId, msg.requestId, busy),
            checkoutId: runtime.checkout.id,
          }), client);
        };
        const fw = runtime.fileWatcher;
        if (!fw) {
          log.warn("file:resolve-path for unknown projectId: %s", msg.projectId);
          answerUnresolved(false);
          break;
        }
        const pending = resolveInFlight.get(client) ?? 0;
        if (pending >= MAX_RESOLVE_IN_FLIGHT) {
          const now = Date.now();
          if (now - resolveDroppedWarnAt > 5000) {
            resolveDroppedWarnAt = now;
            log.warn("file:resolve-path dropped: client already has %d in flight", pending);
          }
          answerUnresolved(true);
          break;
        }
        // `parseMessageFast` checked the type and nothing else.
        const raw = msg as { path?: unknown; terminalId?: unknown; base?: unknown };
        const terminalId = typeof raw.terminalId === "string" && raw.terminalId.length <= 256
          ? raw.terminalId : undefined;
        const base = raw.base === "a" || raw.base === "l" || raw.base === "s" || raw.base === "r"
          ? raw.base : undefined;
        let extra: LinkBases | undefined;
        if (terminalId !== undefined && manager) {
          const internal = peekInternalTerminalId(runtime, terminalId);
          // A terminal of another checkout would hand this request its cwd.
          if (internal !== undefined && manager.has(internal)
            && terminalOwner(internal).runtime.checkout.id === runtime.checkout.id) {
            extra = manager.linkBases(internal);
          }
        }
        resolveInFlight.set(client, pending + 1);
        fw.resolvePath(raw.path, { base, liveCwd: extra?.liveCwd, spawnCwd: extra?.spawnCwd, requestId: msg.requestId })
          // Targeted: `externalImagePath` is an absolute path, and only the
          // requester asked for it.
          .then((reply) => sendAbToItsChannel(
            createMessage("file:resolve-path-result", { ...reply, checkoutId: runtime.checkout.id }), client))
          .catch((error) => log.warn("file:resolve-path reply failed: %s", error))
          .finally(() => {
            const left = (resolveInFlight.get(client) ?? 1) - 1;
            if (left <= 0) resolveInFlight.delete(client);
            else resolveInFlight.set(client, left);
          });
        break;
      }
      case "file:upload-local": {
        // Defense in depth: the real chokepoint is the source check in
        // attachTransport's inbound handler, which never lets a relay-origin
        // frame reach here at all (see `handleAbMessage`'s caller).
        if (client !== "loopback") break;
        const reply = (fields: UploadResultFields) => sendAbTo(createMessage("file:upload-result", {
          requestId: msg.requestId, checkoutId: runtime.checkout.id, ...fields,
        }), "loopback");
        // The loopback socket belongs to one core, already admitted through
        // seenProjects/isSafeProjectId when it opened — this only catches a
        // mismatched frame, never selects among projects.
        if (msg.projectId !== project.id) {
          reply({ ok: false, error: "NOT_ALLOWED", message: "wrong project" });
          break;
        }
        if (!runtime.uploadManager) {
          reply({ ok: false, error: "NOT_ALLOWED", message: "uploads are not available for this checkout" });
          break;
        }
        // `.catch` before the reply: an escaped rejection reaches index.ts's
        // `unhandledRejection` hook, which shuts the whole host down.
        void runtime.uploadManager.copyLocal({
          requestId: msg.requestId, fileName: msg.fileName, sourcePath: msg.sourcePath,
        }).catch((err): UploadResultFields => {
          log.error("file:upload-local failed: %s", err);
          return { ok: false, error: "WRITE_FAILED", message: "Could not copy the file" };
        }).then(reply);
        break;
      }
      case "file:search": {
        const fs = runtime.fileSearcher;
        if (fs) {
          fs.search({
            projectId: msg.projectId,
            query: msg.query,
            caseSensitive: msg.caseSensitive,
            regex: msg.regex,
            wholeWord: msg.wholeWord,
            requestId: msg.requestId,
          }).catch((err) => log.error("file:search handler failed: %s", err));
        } else {
          log.warn("file:search for unknown projectId: %s", msg.projectId);
        }
        break;
      }
      case "file:search-cancel": {
        const fs = runtime.fileSearcher;
        if (fs) {
          fs.cancel(msg.requestId);
        }
        break;
      }
      case "git:diff": {
        handleGitDiffRequest(runtime, msg.projectId, msg.path).catch((err) =>
          log.error("git:diff handler failed: %s", err)
        );
        break;
      }
      case "git:list-branches": {
        handleGitListBranches(runtime, msg.projectId).catch((err) =>
          log.error("git:list-branches handler failed: %s", err)
        );
        break;
      }
      case "git:log": {
        handleGitLog(runtime, msg.projectId, msg.skip, msg.limit).catch((err) =>
          log.error("git:log handler failed: %s", err)
        );
        break;
      }
      case "git:commit-files": {
        handleGitCommitFiles(runtime, msg.projectId, msg.sha).catch((err) =>
          log.error("git:commit-files handler failed: %s", err)
        );
        break;
      }
      case "git:commit-diff": {
        handleGitCommitDiff(runtime, msg.projectId, msg.sha, msg.path).catch((err) =>
          log.error("git:commit-diff handler failed: %s", err)
        );
        break;
      }
      case "git:checkout": {
        handleGitCheckout(runtime, msg.projectId, msg.branch).catch((err) =>
          log.error("git:checkout handler failed: %s", err)
        );
        break;
      }
      case "git:commit": {
        const claim = claimVerb(verbKey([msg.type, project.id, runtime.checkout.id, verbParams(msg.message)], msg.requestId), msg.type, client);
        if (claim === null) break;
        handleGitCommit(runtime, msg.projectId, msg.message, msg.requestId, claim).catch((err) =>
          log.error("git:commit handler failed: %s", err)
        ).finally(() => claim?.release());
        break;
      }
      case "git:discard": {
        handleGitDiscard(runtime, msg.projectId, msg.files, msg.includeStaged === true).catch((err) =>
          log.error("git:discard handler failed: %s", err)
        );
        break;
      }
      case "git:stage": {
        handleGitStage(runtime, msg.projectId, msg.files).catch((err) =>
          log.error("git:stage handler failed: %s", err)
        );
        break;
      }
      case "git:unstage": {
        handleGitUnstage(runtime, msg.projectId, msg.files).catch((err) =>
          log.error("git:unstage handler failed: %s", err)
        );
        break;
      }
      case "git:sync": {
        // Tracked, not merely fired: a push/pull holds the checkout as its
        // child's cwd for up to the transfer timeout, and `awaitGitRefreshes`
        // is what teardown waits on before `git worktree remove`. Untracked,
        // a session deleted mid-push takes a Windows sharing violation and is
        // then undeletable forever.
        trackGitRefresh(
          runtime,
          handleGitSync(runtime, msg.projectId, msg.op).catch((err) =>
            log.error("git:sync handler failed: %s", err)
          ),
        );
        break;
      }
      case "git:sync-status": {
        handleGitSyncStatus(runtime, msg.projectId, msg.probeRemote === true).catch((err) =>
          log.error("git:sync-status handler failed: %s", err)
        );
        break;
      }
      case "command:run": {
        const cmdConfig = runtime.config.commands?.find((c) => c.name === msg.commandName);
        if (!cmdConfig) {
          log.warn("command:run for unknown command: %s", msg.commandName);
          sendFromRuntime(runtime, createMessage("command:done", {
            projectId: msg.projectId,
            commandName: msg.commandName,
            exitCode: 1,
          }));
          break;
        }

        // Reject unconfirmed runs of commands marked confirm: true
        if (cmdConfig.confirm && !msg.confirmed) {
          log.warn("command:run rejected — '%s' requires confirmation", msg.commandName);
          sendFromRuntime(runtime, createMessage("command:output", {
            projectId: msg.projectId,
            commandName: msg.commandName,
            data: "Error: command requires confirmation (confirmed: true)\n",
          }));
          sendFromRuntime(runtime, createMessage("command:done", {
            projectId: msg.projectId,
            commandName: msg.commandName,
            exitCode: 1,
          }));
          break;
        }

        const args = cmdConfig.args ?? [];
        const cwd = cmdConfig.workingDir ?? runtime.checkout.path;
        const env = cmdConfig.env ? { ...process.env, ...cmdConfig.env } : undefined;

        // Commands are defined in the local config file, not supplied by remote clients.
        // shell: true is safe here because command strings come from antgrid.yaml.
        // That wrapper is also why the spawn must lead its own process group:
        // the handle below is the shell, and teardown has to reach past it to
        // the command actually sitting in the checkout.
        const proc = spawn(cmdConfig.command, args, {
          cwd,
          env,
          shell: true,
          stdio: ["ignore", "pipe", "pipe"],
          ...processGroupSpawn(),
        });

        const cmdKey = `${msg.projectId}:${msg.commandName}`;
        runtime.runningCommands.set(cmdKey, proc);

        const streamOutput = (stream: NodeJS.ReadableStream) => {
          stream.on("data", (chunk: Buffer) => {
            sendFromRuntime(runtime, createMessage("command:output", {
              projectId: msg.projectId,
              commandName: msg.commandName,
              data: chunk.toString(),
            }));
          });
        };

        if (proc.stdout) streamOutput(proc.stdout);
        if (proc.stderr) streamOutput(proc.stderr);

        proc.on("close", (code) => {
          runtime.runningCommands.delete(cmdKey);
          sendFromRuntime(runtime, createMessage("command:done", {
            projectId: msg.projectId,
            commandName: msg.commandName,
            exitCode: code,
          }));
        });

        proc.on("error", (err) => {
          runtime.runningCommands.delete(cmdKey);
          sendFromRuntime(runtime, createMessage("command:output", {
            projectId: msg.projectId,
            commandName: msg.commandName,
            data: `Error: ${err.message}\n`,
          }));
          sendFromRuntime(runtime, createMessage("command:done", {
            projectId: msg.projectId,
            commandName: msg.commandName,
            exitCode: 1,
          }));
        });

        log.info("Command '%s' started for project '%s'", msg.commandName, msg.projectId);
        break;
      }
      case "agent:update": {
        // In-app self-update. Reaches here only through the mobile-access gate, so no
        // extra authz. Dispatch by canonical tool id; a tool with no known self-
        // updater fails soft with a message (never touches an install).
        const spec = updateSpecFor(msg.tool);
        if (!spec) {
          sendAb(createMessage("agent:updateResult", {
            tool: msg.tool, sessionId: msg.sessionId, ok: false,
            output: `In-app update is not supported for ${msg.tool}.`,
          }));
          break;
        }
        // Quiesce EVERY live chat session of THIS tool, not just the requesting
        // one: the update replaces one machine-global binary, and any peer left
        // running would hold it (a Windows in-use failure). Snapshot the ids now,
        // before we stop them, so we know exactly what to bring back afterward.
        // Via agentKeyFor, not `s.tool`: a SessionEntry carries `tool` only when
        // it OVERRODE the project's agent.tool, so every default-spec session
        // reads as untooled. A literal default here quiesces the wrong agent's
        // sessions, and the ones actually holding the binary keep holding it.
        const chatIds = (sessions?.list(true) ?? [])
          .filter((s) => s.mode === "chat" && agentKeyFor(s.id) === spec.tool && s.running)
          .map((s) => s.id);
        log.info("agent:update — quiescing %d %s session(s) to update", chatIds.length, spec.tool);
        updatingTools.set(spec.tool, (updatingTools.get(spec.tool) ?? 0) + 1);
        // A run that dies without an outcome must not let the previous run's
        // result settle a client waiting on this one.
        lastUpdateResults.delete(spec.tool);
        void runAgentUpdate({
          sessionIds: chatIds,
          // stopChat resolves only once the process has exited (its dispose awaits
          // proc.exited), so awaiting it releases the binary handle + any per-tool
          // lock. start() re-spawns on the fresh binary and resumes the thread.
          stop: (id) => structured?.stopChat(id) ?? Promise.resolve(),
          // Returned, not discarded: an isolated session's start is async and
          // rejects when its worktree has gone, and runAgentUpdate's per-session
          // try/catch is what keeps one dead restart from sinking the rest.
          start: (id) => sessions?.start(id),
          execUpdate: () => execToolUpdate(spec),
          installedAfter: async () => parseAgentVersion(await execToolVersion(spec)),
        }).then((outcome) => {
          const result = createMessage("agent:updateResult", {
            tool: spec.tool, sessionId: msg.sessionId, ok: outcome.ok,
            exitCode: outcome.exitCode,
            installed: outcome.installed ?? undefined,
            // Bound the tail so a chatty updater can't bloat the encrypted frame.
            output: outcome.output.slice(-4_000) || undefined,
          });
          lastUpdateResults.set(spec.tool, result);
          sendAb(result);
        }).finally(() => {
          const left = (updatingTools.get(spec.tool) ?? 1) - 1;
          if (left > 0) updatingTools.set(spec.tool, left);
          else updatingTools.delete(spec.tool);
        });
        break;
      }
      case "config:read": {
        emitConfigState(runtime);
        break;
      }
      case "config:write": {
        const w = runtime.configController.write(msg.config as import("./config").AbConfig);
        sendFromRuntime(runtime, createMessage("config:write-result", {
          ok: w.ok,
          errors: w.ok ? undefined : w.errors,
        }));
        break;
      }
      case "config:detect-tools": {
        void detectAvailableTools({ refresh: true }).then((tools) => {
          sendFromRuntime(runtime, createMessage("config:detect-tools-result", { tools }));
        }).catch((error) => log.error("Agent discovery failed: %s", error));
        break;
      }
      case "session:list": {
        if (!sessions) {
          // Pre-handshake or post-disconnect: respond rather than leave the
          // app's pending request hanging until its own timeout fires.
          sendAb(createMessage("session:list:result", {
            requestId: msg.requestId,
            sessions: [],
          }));
          break;
        }
        sendAb(createMessage("session:list:result", {
          requestId: msg.requestId,
          sessions: sessions.list(msg.includeArchived ?? false),
        }));
        break;
      }
      case "session:create": {
        if (!sessions) {
          sendAb(createMessage("session:result", {
            requestId: msg.requestId, ok: false, error: "agent not ready",
          }));
          break;
        }
        const claim = claimVerb(verbKey([msg.type, project.id, verbParams(
          msg.name, msg.tool, msg.command, msg.args, msg.mode, msg.approvalPolicy, msg.isolation, msg.baseBranch,
        )], msg.requestId), msg.type, client);
        if (claim === null) break;
        void (async () => {
          try {
            const created = await createSessionFromSpec(sessions, msg.name, {
              tool: msg.tool,
              command: msg.command,
              args: msg.args,
              mode: msg.mode,
              approvalPolicy: msg.approvalPolicy,
              isolation: msg.isolation,
              baseBranch: msg.baseBranch,
            });
            finishVerb(claim, createMessage("session:result", {
              requestId: msg.requestId, ok: true, session: created, checkoutId: created.checkoutId,
            }));
          } catch (err) {
            finishVerb(claim, createMessage("session:result", {
              requestId: msg.requestId,
              ok: false,
              error: err instanceof Error ? err.message : "Could not create the session.",
              ...(err instanceof WorktreeError ? { errorCode: err.code } : {}),
            }));
          }
        })().finally(() => claim?.release());
        break;
      }
      case "session:fork": {
        if (!sessions) {
          sendAb(createMessage("session:result", {
            requestId: msg.requestId, ok: false, error: "agent not ready",
          }));
          break;
        }
        const s = sessions;
        const claim = claimVerb(verbKey([msg.type, project.id, verbParams(
          msg.sourceSessionId, msg.workspace, msg.targetTool,
        )], msg.requestId), msg.type, client);
        if (claim === null) break;
        // The manager resolves the source session, transcript, native tool and
        // checkout. This handler intentionally forwards no path or native id.
        void s.fork(msg.sourceSessionId, msg.workspace, msg.targetTool).then(
          (entry) => finishVerb(claim, createMessage("session:result", {
            requestId: msg.requestId, ok: true, session: entry, checkoutId: entry.checkoutId,
          })),
          (err) => finishVerb(claim, createMessage("session:result", {
            requestId: msg.requestId,
            ok: false,
            error: err instanceof Error ? err.message : "Could not fork the session.",
            ...(err instanceof WorktreeError ? { errorCode: err.code } : {}),
          })),
        ).finally(() => claim?.release());
        break;
      }
      case "session:start":
      case "session:stop":
      case "session:rename":
      case "session:archive":
      case "session:unarchive":
      case "session:delete":
      case "session:set-mode":
      case "session:restart":
      case "session:setup": {
        // Bound to consts so the switch's narrowing and the not-null check below
        // survive into the async closure.
        const verb = msg;
        const s = sessions;
        if (!s) {
          sendAb(createMessage("session:result", {
            requestId: verb.requestId, ok: false, error: "agent not ready",
          }));
          break;
        }
        const claim = claimVerb(verbKey([verb.type, project.id, verb.sessionId, verbParams(
          "initialPrompt" in verb ? verb.initialPrompt : undefined,
          "name" in verb ? verb.name : undefined,
          "mode" in verb ? verb.mode : undefined,
          "action" in verb ? verb.action : undefined,
          "force" in verb ? verb.force : undefined,
          "removeCheckout" in verb ? verb.removeCheckout : undefined,
          "deleteBranch" in verb ? verb.deleteBranch : undefined,
        )], verb.requestId), verb.type, client);
        if (claim === null) break;
        // Only set-mode and restart (they wait out the old runtime's teardown
        // before relaunching) and setup (a cancel waits out the setup
        // process tree) await. Every other verb still runs straight through to
        // its reply without yielding, since an async body runs synchronously
        // until its first await.
        void (async () => {
          const checkoutId = s.get(verb.sessionId)?.checkoutId ?? "main";
          let restarted: boolean | undefined;
          try {
            if (verb.type === "session:start") await s.start(verb.sessionId, verb.initialPrompt);
            else if (verb.type === "session:stop") s.stop(verb.sessionId);
            else if (verb.type === "session:rename") s.rename(verb.sessionId, verb.name);
            else if (verb.type === "session:archive") s.archive(verb.sessionId);
            else if (verb.type === "session:unarchive") s.unarchive(verb.sessionId);
            else if (verb.type === "session:delete") {
              await s.delete(verb.sessionId, {
                force: verb.force,
                removeCheckout: verb.removeCheckout,
                deleteBranch: verb.deleteBranch,
              });
              // The bus half of the row goes with the row, on THIS path and on
              // `deleteSession` (a phone's control-plane delete) — without it
              // the coordinator would keep retrying held messages for a
              // session that no longer exists, and the on-disk log and
              // artifact bytes would outlive every reader of them. Deliberately
              // after the delete succeeded — a refused delete (dirty worktree)
              // leaves a live session with an exchange still open.
              sessionBus.forget(verb.sessionId);
              opts.forgetBusLines?.(verb.sessionId);
              try {
                removeSessionBusSession(abDir, project.id, verb.sessionId);
              } catch (err) {
                // A file another process still holds costs disk, never the
                // delete the app is waiting on — and never a second
                // session:result for a requestId this arm is about to answer.
                log.warn("could not remove the session-bus store for %s: %s", verb.sessionId, err);
              }
            }
            else if (verb.type === "session:set-mode") await s.setMode(verb.sessionId, verb.mode);
            else if (verb.type === "session:restart") restarted = await s.restartForMemory(verb.sessionId);
            else if (verb.type === "session:setup") await s.applySetupAction(verb.sessionId, verb.action);
            const entry = s.get(verb.sessionId);
            finishVerb(claim, createMessage("session:result", {
              requestId: verb.requestId, ok: true, session: entry, checkoutId,
              ...(restarted !== undefined ? { restarted } : {}),
            }));
          } catch (err) {
            finishVerb(claim, createMessage("session:result", {
              requestId: verb.requestId,
              ok: false,
              error: err instanceof Error ? err.message : "Session operation failed.",
              ...(err instanceof SessionVerbError || err instanceof WorktreeError ? { errorCode: err.code } : {}),
              checkoutId,
            }));
          }
        })().finally(() => claim?.release());
        break;
      }
      case "session:focus": {
        // No requestId on session:focus — silent break is correct.
        // The work-status read state is told FIRST and unconditionally: it is
        // keyed by session id across the whole project, so it must not be lost
        // to a runtime that has no session manager (or has not built one yet).
        opts.onSessionFocus?.(msg.sessionId, client);
        focusedSessionByClient.set(client, msg.sessionId);
        if (!sessions) break;
        sessions.focus(msg.sessionId);
        // Read defensively: parseMessageFast skips the schema, and a plain focus
        // (tab restore, reconnect replay) must never count as the user acting.
        if ((msg as { opened?: unknown }).opened === true) sessions.markUserActivity(msg.sessionId);
        // For a client without a lease, focusing is what declares the checkout
        // shown, and the visibility edge reads it.
        if (!viewLeaseByClient.has(client)) syncGitVisibility();
        break;
      }
      case "client:focus-state": {
        if (msg.paused) {
          clipboardRouter.dropClient(client, undefined, false);
          for (const [key, controller] of hostReads) {
            if (key.startsWith(`${client}\0`)) { controller.abort(); hostReads.delete(key); }
          }
        }
        focusPausedByClient.set(client, msg.paused);
        recomputeFocusPaused();
        // Both edges, because the app restates its focus only on a STREAM
        // re-establish (`resyncFocus`, driven by `projectStreamEvents`) — a
        // background/foreground inside one live connection sends this frame
        // and nothing else. Dropping the entry without putting it back left
        // the checkout the user is sitting on reading as not visible to a
        // client that predates `client:view-state` — see [visibleCheckouts].
        if (msg.paused) {
          const focused = focusedSessionByClient.get(client);
          if (focused !== undefined) pausedFocusByClient.set(client, focused);
          focusedSessionByClient.delete(client);
        } else {
          const resumed = pausedFocusByClient.get(client);
          pausedFocusByClient.delete(client);
          if (resumed !== undefined && !focusedSessionByClient.has(client)) {
            focusedSessionByClient.set(client, resumed);
          }
        }
        syncGitVisibility();
        opts.onClientFocusState?.(msg.paused, client);
        log.info("focus-state: paused=%s", msg.paused);
        break;
      }
      // The frame display protocol. All four arrive here already
      // checkout-resolved — `attachTransport`'s CHECKOUT_VARIABLE_MESSAGE_TYPES
      // branch (these eight types are all in that set)
      // has already run `isCheckoutDeleting` -> `checkoutRuntimes.resolve` ->
      // re-`isCheckoutDeleting` -> `prepareCheckoutRuntime` before calling this
      // function at all. The single re-check below is the extra one that
      // dance itself documents: a delete can still start in the gap between
      // that resolution and this switch actually running. Resolved
      // explicitly here rather than through the `runtime` this switch already
      // computed above — `runtimeFor` silently falls back to `mainRuntime` for
      // an unresolved checkout, which would let a request naming a just-deleted
      // or not-yet-prepared checkout read or drive main's terminal instead.
      // None of the four carries a viewer/attachment id that is trusted as
      // authorization — `client` (the authenticated transport) is what
      // `viewerConnectionFor` and `TerminalViewerTransport.authorized` key on.
      case "terminal:subscribe": {
        const checkoutId = checkoutIdOf(msg);
        // Every exit below settles the requestId with the terminal-stream
        // registry, or a relay attachment that got no attachmentId here waits
        // out its own subscribe deadline with its stream still open. Never for
        // loopback, which never binds a stream.
        const settleSubscribe = (attachmentId: string | undefined) => {
          if (client !== "loopback") terminalStreamHooks?.subscribeSettled(client, msg.requestId, attachmentId);
        };
        if (sessions?.isCheckoutDeleting(checkoutId) === true) { settleSubscribe(undefined); break; }
        const owner = checkoutId === "main" ? mainRuntime : checkoutRuntimes.runtime(checkoutId);
        if (!owner || owner.disposed) { settleSubscribe(undefined); break; }
        const internalId = internalTerminalId(owner, msg.terminalId);
        if ((clientGenerations.get(client) ?? 0) !== clientGeneration) { settleSubscribe(undefined); break; }
        const connection = viewerConnectionFor(client);
        void (async () => {
          await manager?.restoreArchivedTerminal(internalId);
          if (owner.disposed || sessions?.isCheckoutDeleting(checkoutId) === true ||
              (clientGenerations.get(client) ?? 0) !== clientGeneration) return;
          return connection.subscribe(
            { projectId: project.id, checkoutId, terminalId: msg.terminalId }, msg.version, msg.requestId, msg.clipboardVersion,
          );
        })()
          .then((attachmentId) => {
            settleSubscribe(attachmentId);
            // Retired already, between the hub reporting the id and this
            // continuation: the release fired before there was a mark, so
            // recording one now would leave it set for good.
            if (!attachmentId || !connection.hasAttachment(attachmentId)) return;
            if ((clientGenerations.get(client) ?? 0) !== clientGeneration) {
              // The socket went away while this was resolving. Tear the whole
              // connection down rather than just this attachment: every
              // attachment on it belongs to the same dead socket, and a
              // reconnect gets a fresh one from `viewerConnectionFor`.
              dropViewerConnection(client);
              return;
            }
          }).catch((error) => {
            if (owner.disposed || sessions?.isCheckoutDeleting(checkoutId) === true ||
                (clientGenerations.get(client) ?? 0) !== clientGeneration) { settleSubscribe(undefined); return; }
            log.warn("terminal %s attach failed: %s", internalId, error);
            sendAbToItsChannel(createMessage("terminal:display:status", {
              checkoutId, terminalId: msg.terminalId, requestId: msg.requestId,
              code: "DISPLAY_FAILED", message: "Terminal display unavailable. Reconnect to retry.",
            }), client);
            settleSubscribe(undefined);
          });
        break;
      }
      // `viewerConnections.get`, never `viewerConnectionFor`: an ack or an
      // unsubscribe for a connection this core does not hold names an
      // attachment that cannot exist, and building one to answer it would
      // register an empty connection in the hub that nothing is left to close.
      case "terminal:ack": {
        const checkoutId = checkoutIdOf(msg);
        viewerConnections.get(client)?.acknowledge(
          { projectId: project.id, checkoutId, terminalId: msg.terminalId },
          { runId: msg.runId, attachmentId: msg.attachmentId, sequence: msg.sequence },
        );
        break;
      }
      case "terminal:unsubscribe": {
        const checkoutId = checkoutIdOf(msg);
        // The mode-exclusivity mark is NOT dropped here. `unsubscribe` ignores
        // an attachmentId/runId pair the connection does not hold, so acting
        // on the wire's word would un-suppress a terminal whose attachment is
        // still streaming — a stale unsubscribe after a re-subscribe does it
        // by accident, an invented id does it on purpose. The `retired` hook
        // fires only if something really was retired.
        viewerConnections.get(client)?.unsubscribe(
          { projectId: project.id, checkoutId, terminalId: msg.terminalId }, msg.runId, msg.attachmentId,
        );
        break;
      }
      case "terminal:history:request": {
        const checkoutId = checkoutIdOf(msg);
        if (sessions?.isCheckoutDeleting(checkoutId) === true) break;
        const owner = checkoutId === "main" ? mainRuntime : checkoutRuntimes.runtime(checkoutId);
        if (!owner || owner.disposed || !manager) break;
        const internalId = internalTerminalId(owner, msg.terminalId);
        // `internalTerminalId` returns a SESSION terminal's id unchanged
        // whichever runtime it is handed, so the deletion check above ran
        // against the checkout the CLIENT named while the rows below belong to
        // whichever checkout actually owns the terminal. The frame path has no
        // such hole — its address is keyed on the true checkout, so a
        // mismatched wire id simply misses `hub.find()` — and this makes the
        // history path agree with it.
        if (terminalOwner(internalId).runtime.checkout.id !== checkoutId) break;
        // An evicted or foreign run exposes only the caller's cursor, never
        // another terminal's retained rows or retention boundaries.
        if (!manager.ownsHistoryRun(internalId, msg.runId)) {
          sendAbToItsChannel(createMessage("terminal:history:page", {
            checkoutId, terminalId: msg.terminalId, runId: msg.runId,
            attachmentId: msg.attachmentId, requestId: msg.requestId,
            // `gapped: false` is not a claim about the run's archive — this
            // refuses a cursor into a run the caller does not own, so there is
            // no archive here to describe. `expired` below is the whole answer.
            history: {
              epoch: msg.epoch, firstRowId: msg.beforeRowId, nextRowId: msg.beforeRowId,
              status: "disabled", gapped: false,
            },
            expired: true, beforeRowId: msg.beforeRowId, rows: [],
          }), client);
          break;
        }
        const page = manager.historyPage(msg.runId, msg.epoch, msg.beforeRowId);
        if (!page) break;
        // A dead run's rows resolve against the checkout alone: its own cwds
        // went with it, and the live terminal's belong to a different run.
        const liveRun = manager.runId(internalId) === msg.runId;
        const bases: LinkBases = liveRun
          ? { ...manager.linkBases(internalId), checkoutRoot: owner.checkout.path }
          : { checkoutRoot: owner.checkout.path };
        // The page is the only point where every archived row is reachable with
        // its neighbours and there is time to await a stat; archived rows never
        // carry detected links themselves.
        //
        // Bulk row data, targeted rather than broadcast: a history page answers
        // one request's own `beforeRowId` cursor into scrollback the requester
        // may already partly hold, so the wire it did not arrive on has no use
        // for it and must not be charged for it, including sibling relay apps.
        void linkHistoryRows(page.rows, bases, {
          context: manager.historyContext(msg.runId, page, liveRun ? internalId : undefined),
        })
          .catch(() => page.rows)
          .then((rows) => sendAbToItsChannel(createMessage("terminal:history:page", {
            checkoutId,
            terminalId: msg.terminalId,
            runId: msg.runId,
            attachmentId: msg.attachmentId,
            requestId: msg.requestId,
            history: page.history,
            expired: page.expired,
            beforeRowId: page.beforeRowId,
            rows,
          }), client))
          .catch((error) => log.warn("terminal:history:page reply failed: %s", error));
        break;
      }
      case "preview:snapshot:request": {
        // Same wrong-checkout guard as the file:tree:root:request handler.
        if (runtime.checkout.id !== checkoutIdOf(msg)) break;
        if (!runtime.tunnelManager) break;
        sendFromRuntime(runtime, createMessage("preview:snapshot", {
          urls: runtime.tunnelManager.getPreviewSnapshot(),
        }));
        // The snapshot carries only config-declared proxies; ad-hoc detections
        // ride `ports:update`, which is pushed on CHANGE alone. Same pairing as
        // the tree request's git status: a caller asking for the preview
        // picture has no other way to learn about a port found before it was
        // listening (an isolated session's bundle is built a round trip after
        // its runtime detected them, and nothing re-pushes a stable set).
        runtime.portDetector?.emitCurrent();
        break;
      }
      case "push:register": {
        // The ASKING device's own row, never "the" connected phone: with two
        // apps attached, resolving anything else has them overwrite each
        // other's push token. A loopback register resolves nothing and is
        // ignored — a desktop owner has no push row.
        const peer = peerId ? peerSessionProvider?.(peerId) ?? null : null;
        if (!peer?.peerPubkey) { log.warn("push:register with no relay session; ignoring"); break; }
        const phone = pairedPhones.get(peer.peerPubkey);
        if (!phone) { log.warn("push:register from unknown phone; ignoring"); break; }
        // The app re-registers on every handshake, once per warm project, so
        // the common frame repeats what the row already holds. An upsert is a
        // non-silent store write: the paired-phones watcher answers it with a
        // re-advertise to every connected phone. Nothing reads `pushUpdatedAt`,
        // so leaving it unbumped on a repeat is unobservable.
        const clear = msg.pushToken === "";
        const unchanged = clear
          ? phone.pushToken === undefined && phone.pushProvider === undefined && phone.pushPubkey === undefined
          : phone.pushToken === msg.pushToken && phone.pushProvider === msg.provider && phone.pushPubkey === msg.pushPubkey;
        if (unchanged) {
          log.debug("push:register for phone %s repeats its stored registration; not rewriting", phone.phoneDeviceId);
          break;
        }
        if (clear) {
          // Clear signal (sign-out): stop pushing to this phone.
          pairedPhones.upsert({
            ...phone,
            pushToken: undefined,
            pushProvider: undefined,
            pushPubkey: undefined,
            pushUpdatedAt: new Date().toISOString(),
          });
          log.info("Cleared push token for phone %s", phone.phoneDeviceId);
          break;
        }
        pairedPhones.upsert({
          ...phone,
          pushToken: msg.pushToken,
          pushProvider: msg.provider,
          pushPubkey: msg.pushPubkey,
          pushUpdatedAt: new Date().toISOString(),
        });
        log.info("Registered push token for phone %s", phone.phoneDeviceId);
        break;
      }
      case "machine:stats:request": {
        // Read on demand rather than pushed: the figures are only shown while
        // someone is looking, so a core nobody asks samples nothing, and only
        // the asker is answered.
        // Caught rather than voided: an escaped rejection reaches index.ts's
        // `unhandledRejection` hook, which takes the whole host down. A read that
        // settles after shutdown must not publish into the torn-down transport.
        readMachineStats()
          .then((stats) => { if (!isShuttingDown) sendAbTo(createMessage("machine:stats", stats), client); })
          .catch((err) => log.warn("machine:stats send failed: %s", err));
        break;
      }
      case "device:stats": {
        // Keyed to the ASKING device's row for the same reason as
        // push:register: with two apps attached, anything else lets one
        // overwrite the other's numbers.
        const peer = peerId ? peerSessionProvider?.(peerId) ?? null : null;
        if (!peer?.peerPubkey || !pairedPhones.has(peer.peerPubkey)) break;
        opts.deviceStats?.record(peer.peerPubkey, {
          model: msg.model,
          ramTotalBytes: msg.ramTotalBytes,
          ramAvailableBytes: msg.ramAvailableBytes,
          storageTotalBytes: msg.storageTotalBytes,
          storageFreeBytes: msg.storageFreeBytes,
          reportedAt: new Date().toISOString(),
        });
        break;
      }
    }
  }

  async function teardownServices() {
    if (ownsGitScheduler) gitScheduler.dispose();
    for (const timer of legacyGraceTimers.values()) clearTimeout(timer);
    legacyGraceTimers.clear();
    const pending: Promise<void>[] = [];
    for (const runtime of checkoutRuntimes.values()) {
      for (const proc of runtime.runningCommands.values()) {
        pending.push(killChildTree(proc));
      }
      runtime.runningCommands.clear();
      runtime.configController.stopWatch();
      runtime.fileWatcher?.stop();
      runtime.uploadManager?.stop();
      runtime.portDetector?.stop();
      runtime.tunnelManager?.stop();
      stopGitBackground(runtime);
      runtime.started = false;
      // Shutdown does NOT take the runtime lock — it cannot, it is the thing
      // every lock holder would be waiting behind — so this is what stops a
      // `startCheckoutRuntime` parked on a suspension from resuming and
      // re-arming a watcher the core has already stopped. It also spawns
      // through `manager`, nulled two lines below.
      runtime.disposed = true;
    }
    manager?.killAll();
    manager = null;
    for (const fw of fileWatchers.values()) fw.stop();
    fileWatchers.clear();
    uploadManager?.stop();
    uploadManager = null;
    portDetector?.stop();
    portDetector = null;
    tunnelManager?.stop();
    tunnelManager = null;
    sessions?.flushNow();
    sessions = null;
    namer?.dispose();
    namer = null;
    statusShadow?.reset();
    for (const observer of titleObservers) observer.stop();
    titleObservers = [];
    // Awaited with the rest, not voided: a chat runtime's dispose now waits out
    // its own soft ask (codex exits on stdin EOF) before it terminates, so a
    // discarded promise lets `process.exit` land first and leaves the
    // app-server alive holding the ~/.codex sqlite lock the next start needs.
    // Caught, because `pending` must stay reject-free for the `Promise.all`.
    if (structured) pending.push(structured.disposeAll().catch(() => {}));
    structured = null;
    await Promise.all(pending);
  }

  // Outbound senders — initially no-op until a transport is attached.
  let sendAb: (msg: AbMessage) => void = (_m) => {};
  /** Same wire as [sendAb] but bypasses the bus's payload-equality dedup. Only
   *  the explicit re-sync paths use it — see MessageBus.republish. */
  let republishAb: (msg: AbMessage) => void = (_m) => {};
  /** Terminal replies belong to the subscribing app, including when several
   *  authenticated apps share the relay transport. */
  let sendAbTo: (msg: AbMessage, only: ClientKey) => void = (_m, _o) => {};
  let sendTerminalTo: (msg: AbMessage, only: ClientKey, signal: AbortSignal) => Promise<void> = async () => {};
  /** The same narrowing on the "preview" channel: a terminal's bulk display
   *  payloads (a live screen, a requested scrollback page) get their own
   *  `LocalTransport` queue, separate from the control plane, so a full
   *  terminal transfer cannot stall every control-plane message queued
   *  behind it. This is loopback-only plumbing — an attachment with its own
   *  native QUIC stream bypasses both channels entirely, since `route()`
   *  in `peer/terminal-streams.ts` intercepts it before this sender is ever
   *  reached, so the split matters only for the desktop client, which has no
   *  stream of its own. */
  let sendPreviewAbTo: (msg: AbMessage, only: ClientKey) => void = (_m, _o) => {};
  /** Which channel a message rides is a property of its TYPE, not of the call
   *  site. `PREVIEW_CHANNEL_MESSAGE_TYPES` is mirrored into the app, which drops
   *  anything arriving on "preview" the set does not name; a site that hard-codes
   *  the channel therefore keeps sending on "preview" after its type leaves the
   *  set, and every frame is discarded with no error on either side. Deriving it
   *  here makes that drift benign — the type falls back to "control", which the
   *  app still accepts — so every targeted terminal reply goes out through this. */
  function sendAbToItsChannel(msg: AbMessage, only: ClientKey): void {
    (PREVIEW_CHANNEL_MESSAGE_TYPES.has(msg.type) ? sendPreviewAbTo : sendAbTo)(msg, only);
  }
  // Replay-cache eviction for torn-down chat sessions; bound with the bus in
  // attachTransport, like sendAb.
  let dropSessionReplay: (sessionId: string) => void = (_s) => {};
  let dropCheckoutReplay: (checkoutId: string) => void = (_c) => {};
  let isShuttingDown = false;

  // Needs the injected work-status read to have anything to compare against, so
  // a core built without it (most tests) tracks nothing.
  const statusShadow = opts.sessionWorkStatusFor && process.env.ANTGRID_STATUS_SHADOW !== "0"
    ? new StatusShadowTracker({ oldStatusFor: opts.sessionWorkStatusFor })
    : null;

  /** An OSC 7501 report from an agent whose CLI declares it ({@link AgentSpec.programStatus}),
   *  folded into the same turn and attention signals a hook would send. An agent
   *  whose hooks already report these facts must not send them twice: copilot's
   *  report only says when its prompts are over, and codex's is ignored. */
  function handleProgramStatus(terminalId: string, status: ProgramStatus): void {
    const session = sessions?.get(terminalId);
    const tool = session?.tool ?? (session?.command ? undefined : terminalOwner(terminalId).runtime.config.agent?.tool);
    const use = tool ? agentSpec(tool)?.programStatus : undefined;
    if (!session || session.mode !== "terminal" || !use) return;
    if (use === "prompts-end") {
      const was = agentPromptStates.get(terminalId);
      if (status.state === "blocked") {
        agentPromptStates.set(terminalId, { blocked: true, endedAt: was?.endedAt ?? 0 });
      } else if (was?.blocked) {
        agentPromptStates.set(terminalId, { blocked: false, endedAt: Date.now() });
        opts.onUserReply?.(terminalId, { submitted: false, typed: false });
      }
      return;
    }
    const signal = programStatusSignal(status);
    switch (signal.kind) {
      case "turn-start":
        openAgentPrompts.clear(terminalId);
        sessions?.observeScheduledSession(terminalId, sessions.hookRunId(terminalId), "running");
        opts.onTurnStart?.(terminalId);
        break;
      case "notify":
        sendNotifying(agentNotification({
          notificationType: signal.notificationType, message: signal.message,
          sessionId: session.id, sessionTitle: session.name, projectId: project.id,
        }));
        break;
      case "turn-end": opts.onHookTurnEnd?.(terminalId); break;
      case "answered": opts.onAnswer?.(terminalId); break;
    }
  }

  // Kept as the single funnel for notification:push producers even though it now
  // only forwards: the work reduction folds these off the bus
  // (ProjectCore.observeWorkStatus), so a producer that bypassed sendAb entirely
  // is the one mistake that would still lose the signal.
  function sendNotifying(msg: AbMessage): void {
    if (msg.type === "notification:push" && msg.origin === "agent" && !msg.sessionId) hookAlertTwins.reported(msg.notificationType);
    sendAb(msg);
    if (msg.type === "notification:push" && msg.origin === "agent" && msg.sessionId) {
      statusShadow?.observe(msg.sessionId, { kind: "notify", type: msg.notificationType });
      const state = msg.notificationType === "task_complete" ? "completed"
        : msg.notificationType === "error" ? "failed"
        : msg.notificationType === "permission_request" || msg.notificationType === "awaiting_input"
          || msg.notificationType === "question" ? "needs-input" : undefined;
      if (state && sessions?.get(msg.sessionId)?.mode === "terminal") {
        sessions.observeScheduledSession(msg.sessionId, sessions.hookRunId(msg.sessionId), state,
          state === "failed" ? "Agent reported a turn failure" : undefined);
      }
    }
  }

  // Eager, factory-scoped (NOT in setupServices): handleAbMessage and startApiServer
  // are wired synchronously and can fire before setupServices resolves. The arrow
  // deps defer their reads, so a later-assigned sendAb/manager/sessions is picked
  // up correctly, same pattern as the existing manager? deps.
  // Which agent this slot ACTUALLY runs, or undefined when the project names
  // only a custom `agent.command` — an arbitrary binary attributable to no spec.
  const agentKeyFor = (terminalId?: string): string | undefined =>
    (terminalId ? sessions?.get(terminalId)?.tool : undefined) ?? config.agent?.tool;
  // A self-update's outcome is one live frame, so an app away when it lands
  // would spin forever; the transcript snapshot re-serves both, keyed by tool
  // because the update replaces one machine-global binary.
  // A count, not a set: the first of two overlapping runs to finish must not
  // report the other as done.
  const updatingTools = new Map<string, number>();
  const lastUpdateResults = new Map<string, AbMessage>();
  // One adapter for every injected line, so a chat session never has a line
  // written into a PTY it does not have.
  const busAdapter = createDispatchAdapter({
    isChat: (id) => sessions?.get(id)?.mode === "chat",
    pty: createPtyAdapter({
      // The join key is attached here and nowhere above: everything arriving
      // through this adapter is text a renderer produced, where a digest is a
      // diagnostic. The other way into `manager.submit` is `terminal:input`,
      // which is a human's own keystrokes and gets none.
      submit: (terminalId, line) => {
        const r = manager?.submit(terminalId, line, lineKey(line).sha);
        statusShadow?.observe(terminalId, { kind: "key", key: "submit", via: "bus" });
        return r;
      },
      getRecentOutput: (terminalId) => manager?.getScrollback(terminalId)?.text ?? "",
      getTranscriptPath: (terminalId) => sessions?.getAgentTranscriptPath(terminalId),
    }),
    chat: createStructuredAdapter({
      // Never re-enters handleAbMessage, so an injected prompt is never
      // mistaken for a user's own.
      prompt: (id, text, commandId) => { void structured?.injectPrompt(id, text, commandId); },
      getTranscriptPath: (id) => sessions?.getAgentTranscriptPath(id),
      getSnapshot: (id) => structured?.getTranscriptSnapshot(id) ?? Promise.resolve([]),
      commandCatalog: (id) => structured?.commandCatalog(id),
    }),
  });

  /** Provisions a freshly cut worktree — copies the untracked files a `git
   *  worktree add` cannot bring and runs the project's install steps — before
   *  its agent and its services start. Eager and factory-scoped like
   *  like the bus adapter: the terminal reads defer, so whatever `manager` exists
   *  when a run actually spawns is the one it uses. */
  const setupRunner = new CheckoutSetupRunner({
    projectPath: project.path,
    terminals: {
      spawn: (spawnConfig) => {
        if (!manager) throw new Error("terminal manager is not ready");
        return manager.spawn(spawnConfig);
      },
      killAndAwaitTree: (terminalId) => manager?.killAndAwaitTree(terminalId) ?? Promise.resolve(),
    },
  });

  /** Put the setup transcript under the checkout's runtime so
   *  [teardownCheckoutRuntime] reaches it with killAndAwaitTree before `git
   *  worktree remove` runs: on Windows a live `bun install` holding the
   *  checkout as its cwd aborts that sweep mid-tree and strands the session
   *  undeletable. Mapped to itself rather than namespaced, because the session
   *  entry hands the app this exact id — translating it on the way out would
   *  point the app's snapshot request at a terminal nobody has. */
  /** Setup transcripts this process has spawned, live or finished.
   *
   *  Separate from `CheckoutSetupRunner.runs`, which is emptied by `finish()`
   *  — and `finish()` runs BEFORE the PTY's exit on every kill path, because
   *  `killAndAwaitTree` resolves on `killProcessTree` + `pty.kill()` returning,
   *  which is strictly earlier than node-pty dispatching `onExit`. So a
   *  cancelled, timed-out or rerun-over run reaches `onTerminalExited` with
   *  `handleExit` already answering false, and only this set still knows what
   *  the terminal was. Emptied with the rest of the checkout in
   *  `sweepCheckoutRuntime`. */
  const setupTerminalIds = new Set<string>();

  const hookAlertTwins = new HookAlertTwins();

  /** What each slot's agent is displaying, feeding the api-server's suppression
   *  of the CLI's second announcement of one block. See {@link OpenAgentPrompts}
   *  for why it is keyed by prompt and tool rather than by slot. */
  const openAgentPrompts = new OpenAgentPrompts();
  /** Whether each session's agent says a prompt is open, and when it last said
   *  they were all over (epoch ms). Only for an agent that reports it, see
   *  {@link AgentSpec.programStatus}; a session with no entry never has. */
  const agentPromptStates = new Map<string, { blocked: boolean; endedAt: number }>();

  /** Watches a session's transcript for its agent's own interrupt marker after
   *  a lone Esc/Ctrl+C — see {@link shouldArmInterruptConfirm} and
   *  `interrupt-confirm.ts`. Its deps are test-injected. */
  const interruptConfirmer = createInterruptConfirmer(opts.interruptConfirmDeps);

  const hookAliveProbe = new HookAliveProbe({
    probeAgent: (terminalId) => manager?.hookAliveProbeAgent(terminalId),
    startupPromptShowing: (terminalId) => manager?.startupPromptShowing(terminalId) ?? false,
    // Silence means the injected hooks are not running, so fall back to the
    // OSC scanner.
    onSilent: (terminalId, agent) => {
      manager?.enableHookFallback(terminalId);
      // Only for a session still live enough to be misread; a dead row's inferred
      // turn is closed by the prune in `foldSessions` anyway.
      if (manager?.isRunning(terminalId)) {
        sessions?.invalidateHookObservation(terminalId, "Agent monitoring did not respond");
        opts.onHookChannelLost?.(terminalId);
      }
      log.warn(
        "%s hooks did not ping /hook-alive for %s within %ds of the first submitted " +
        "prompt — its injected hooks are not running; re-enabled OSC scanner " +
        "(notifications + title) as fallback",
        agent,
        terminalId,
        HOOK_ALIVE_PROBE_MS / 1000,
      );
    },
  });

  /** The agent's own word that [terminalId]'s turn was interrupted: Claude's
   *  Interrupt hook (2.1.337+), or the transcript marker the confirmer above
   *  finds. An escaped question or permission dialog reports no completion
   *  hook on any Claude, so every prompt the turn had on screen ends here, not
   *  just the work turn. Idempotent, which matters because a CLI with the
   *  Interrupt hook also writes the marker. Nothing else acts on it: whoever interrupted is
   *  at the keyboard, the rule a cancelled chat turn follows. */
  function endInterruptedTurn(terminalId: string): void {
    opts.onInterrupt?.(terminalId);
    openAgentPrompts.clear(terminalId);
  }

  function registerSetupTerminal(checkoutId: string, terminalId: string): void {
    checkoutRuntimes.runtime(checkoutId)?.configuredTerminalIds.set(terminalId, terminalId);
    terminalOwners.set(terminalId, { checkoutId, externalId: terminalId });
    setupTerminalIds.add(terminalId);
  }

  /** Below this a run finished while the user was still on the create flow, and
   *  a push would be noise on every project whose setup is a cache hit. */
  const SETUP_PUSH_MIN_MS = 20_000;

  /** One push per run, and only for a run nobody watched to the end. A cancel
   *  says nothing: the user is the one who ended it. */
  function notifySetupSettled(sessionId: string, progress: CheckoutSetupProgress, elapsedMs: number): void {
    if (progress.state !== "done" && progress.state !== "failed") return;
    if (elapsedMs < SETUP_PUSH_MIN_MS) return;
    if (isSessionOnScreen(sessionId)) return;
    sendNotifying(setupSettledPush(sessionId, progress, project.id, sessions?.get(sessionId)?.name));
  }

  function isSessionOnScreen(sessionId: string): boolean {
    for (const focused of focusedSessionByClient.values()) {
      if (focused === sessionId) return true;
    }
    return false;
  }

  // Results are applied in START order, never arrival order. Several triggers
  // overlap on one checkout (the backstop poll, the watcher debounce, a
  // tree-snapshot request, a post-mutation refresh), and a slower earlier
  // `git status` finishing last would otherwise overwrite the newer snapshot —
  // and get pushed and cached for replay as if it were current.
  //
  // Reads only; [publishGitState] sends. Answers whether the read moved
  // anything, which is only the poll ladder's business — never a reason to
  // skip a send.
  async function refreshGitStatus(runtime: CheckoutRuntime = mainRuntime): Promise<boolean> {
    const ticket = ++runtime.gitStatusSeq;
    runtime.gitDirty = false;
    let files: GitFileEntry[];
    let sync: GitSyncState;
    try {
      // Read together and applied together under ONE ticket: they are two
      // halves of the same snapshot, and a separate sequence for each lets a
      // reader see this refresh's file list beside the previous one's counts.
      [files, sync] = await Promise.all([
        getGitStatus(runtime.checkout.path),
        readSyncState(runtime.checkout.path),
      ]);
    } catch {
      // `Bun.spawn` throws SYNCHRONOUSLY when cwd is gone, which is the normal
      // state once the checkout has been removed under an in-flight refresh.
      // Letting this propagate rejects whatever awaited it — including a
      // session start, which then badges the session `failed` with an
      // unrelated cause.
      runtime.gitDirty = true;
      return false;
    }
    if (ticket < runtime.gitStatusApplied) return false;
    runtime.gitStatusApplied = ticket;
    runtime.gitReadAt = Date.now();
    const fingerprint = JSON.stringify([files, sync]);
    // `agent:status` has always carried the literal "HEAD" for a detached
    // checkout — what `rev-parse --abbrev-ref HEAD` answers there.
    const branch = sync.branch ?? (sync.head ? "HEAD" : null);
    const changed = fingerprint !== runtime.gitReadFingerprint
      || branch !== runtime.cachedGitBranch;
    runtime.cachedGitFiles = files;
    runtime.cachedGitSync = sync;
    runtime.cachedGitBranch = branch;
    runtime.gitReadFingerprint = fingerprint;
    if (runtime.gitFetchAwaitingRead) {
      runtime.gitFetchAwaitingRead = false;
      requestBackgroundFetch(runtime);
    }
    return changed;
  }

  /** Sends this checkout's cached git picture. Unconditional on purpose: the
   *  bus drops a replay-type frame identical to the last one it sent
   *  (message-bus.ts), so an unmoved picture costs nothing on the wire. Never
   *  gate it on "did the READ change" — a read whose answer was cached without
   *  being sent then compares equal forever, and the app shows a stale list
   *  until the user presses Refresh. Only `agent:status`, which carries far
   *  more than git, is gated, and on what was SENT ([publishedGitBlock]).
   *  [forceStatus] is for a client that doubts what it holds: its doubted copy
   *  is usually byte-identical, and the dedup would leave it unanswered.
   *  [sync] false leaves the sync half to a caller that sends its own. */
  function publishGitState(
    runtime: CheckoutRuntime,
    { forceStatus = false, sync = true }: PublishGitOptions = {},
  ): void {
    if (gitBlockOf(runtime) !== runtime.publishedGitBlock) sendStatus(runtime);
    sendGitStatus(runtime, forceStatus);
    if (sync) sendGitSyncState(runtime, runtime.cachedGitSync);
  }

  function gitBlockOf(runtime: CheckoutRuntime): string {
    const s = runtime.cachedGitSync;
    return JSON.stringify([runtime.cachedGitBranch, s.ahead, s.behind, s.hasUpstream]);
  }

  /** A read a user verb or a client's request is waiting on: straight to git,
   *  never queued behind background work in [gitScheduler]. */
  async function refreshAndPublish(runtime: CheckoutRuntime, publish?: PublishGitOptions): Promise<void> {
    resetGitPollCadence(runtime.gitPoll);
    await refreshGitStatus(runtime);
    publishGitState(runtime, publish);
  }

  /** The watcher, then the first read published so the bus CACHES it for
   *  replay — a welcome-replay that already carries the counts keeps a
   *  reconnect from showing a synced branch for one round trip — then the
   *  visibility edge. The edge comes after the read: a lease already on record
   *  would otherwise read the checkout a second time, concurrently with this
   *  one. Tracked, not merely awaited: the read spawns `git` children holding
   *  the checkout as their cwd, and [awaitGitRefreshes] is what teardown waits
   *  on before `git worktree remove` runs. */
  function startGitRuntime(runtime: CheckoutRuntime): Promise<void> {
    trackGitRefresh(runtime, startGitTracking(runtime));
    const first = (async () => {
      await refreshGitStatus(runtime);
      if (runtime.disposed) return;
      publishGitState(runtime);
      applyGitVisibility(runtime);
    })();
    trackGitRefresh(runtime, first);
    return first;
  }

  /** A background read, through the host's scheduler: one concurrency budget
   *  across every warm core, coalesced per checkout. */
  function requestGitRead(runtime: CheckoutRuntime, priority: GitJobPriority): void {
    if (runtime.disposed) return;
    trackGitRefresh(runtime, gitScheduler.refresh(runtime.checkout.path, priority, async () => {
      // Queued work can start after teardown began, and a `git` child cwd'd
      // inside a worktree being removed is the hazard [trackGitRefresh] names.
      if (runtime.disposed) return;
      // Hidden while it waited for a slot: the next edge reads it instead.
      if (!runtime.gitVisible) {
        runtime.gitDirty = true;
        return;
      }
      const changed = await refreshGitStatus(runtime);
      publishGitState(runtime);
      if (priority === "poll") noteGitPollResult(runtime.gitPoll, changed);
    }));
  }

  /** Which checkouts some client is showing, and whether any of those clients
   *  has the Git tab up. A paused client shows nothing. A client without a
   *  lease shows the checkout of the session it focused, without the Git tab;
   *  one confirmed as predating `client:view-state` ([legacyClients]) and
   *  focused on nothing shows main, the project's own Git view. */
  function visibleCheckouts(): Map<string, boolean> {
    const out = new Map<string, boolean>();
    const add = (id: string, gitTab: boolean) => out.set(id, (out.get(id) ?? false) || gitTab);
    for (const [client, lease] of viewLeaseByClient) {
      if (focusPausedByClient.get(client) === true) continue;
      if (lease.checkoutId !== null) add(lease.checkoutId, lease.gitTab);
    }
    // Paused clients are already absent: their focus is parked in
    // [pausedFocusByClient].
    for (const [client, sessionId] of focusedSessionByClient) {
      if (viewLeaseByClient.has(client)) continue;
      add(sessions?.get(sessionId)?.checkoutId ?? "main", false);
    }
    for (const client of legacyClients) {
      if (focusPausedByClient.get(client) === true) continue;
      if (focusedSessionByClient.has(client)) continue;
      add("main", false);
    }
    return out;
  }

  function syncGitVisibility(): void {
    const visible = visibleCheckouts();
    for (const runtime of checkoutRuntimes.values()) applyGitVisibility(runtime, visible);
  }

  /** Background git exists only for checkouts on someone's screen. A checkout
   *  nobody shows arms no timer and spawns nothing unprompted (a handshake's
   *  resync and the user's own verbs still read it) — on a desktop with a dozen
   *  warm projects that is the difference between git running constantly and
   *  git running for the one being looked at. Whatever moves meanwhile only
   *  sets [gitDirty], and the edge below reads it once. */
  function applyGitVisibility(runtime: CheckoutRuntime, visible = visibleCheckouts()): void {
    if (!runtime.started || runtime.disposed) return;
    const id = runtime.checkout.id;
    const shown = visible.has(id);
    if (shown && !runtime.gitVisible) {
      runtime.gitVisible = true;
      resetGitPollCadence(runtime.gitPoll);
      armGitPoll(runtime);
      runtime.fileWatcher?.revalidateSubscribedDirs();
      // The age test keeps a flapping lease (tab switches, a phone waking) from
      // re-reading a checkout that was read a moment ago.
      if (runtime.gitDirty || Date.now() - runtime.gitReadAt >= gitPollBaseMs) {
        requestGitRead(runtime, "edge");
        // The branch or upstream may have moved while hidden: what to fetch is
        // decided by the read just requested, not by the cache it replaces.
        runtime.gitFetchAwaitingRead = true;
      }
    } else if (!shown && runtime.gitVisible) {
      runtime.gitVisible = false;
      if (runtime.gitBranchInterval) clearInterval(runtime.gitBranchInterval);
      runtime.gitBranchInterval = null;
      // A debounced read still armed would spawn git for a checkout nobody
      // shows; what it was going to read is owed to the next edge instead.
      if (runtime.gitRefreshTimer) {
        clearTimeout(runtime.gitRefreshTimer);
        runtime.gitRefreshTimer = null;
        runtime.gitDirty = true;
      }
    }
    const wantFetch = shown && visible.get(id) === true;
    if (wantFetch && !runtime.gitFetchInterval) {
      runtime.gitFetchInterval = setInterval(() => requestBackgroundFetch(runtime), gitScheduler.fetchIntervalMs);
      if (!runtime.gitFetchAwaitingRead) requestBackgroundFetch(runtime);
    } else if (!wantFetch && runtime.gitFetchInterval) {
      clearInterval(runtime.gitFetchInterval);
      runtime.gitFetchInterval = null;
      runtime.gitFetchAwaitingRead = false;
    }
  }

  /** The backstop for what no watcher reports — Windows' recursive watcher
   *  drops events under churn (FileWatcher.revalidateSubscribedDirs). Armed
   *  only while visible, on the ladder in git-poll-cadence.ts. */
  function armGitPoll(runtime: CheckoutRuntime): void {
    if (runtime.gitBranchInterval) return;
    runtime.gitBranchInterval = setInterval(() => {
      if (!shouldRunPollTick(runtime.gitPoll)) return;
      if (runtime.disposed) return;
      // Synchronous and off the git read's promise chain: it must run even on
      // a tick whose git spawn fails.
      runtime.fileWatcher?.revalidateSubscribedDirs();
      requestGitRead(runtime, "poll");
    }, gitPollBaseMs);
  }

  /** Asks the scheduler to fetch this checkout's upstream. The scheduler
   *  decides whether it is due (3-minute window, backoff after failures) and
   *  merges it with the other branches due in the same repository. */
  function requestBackgroundFetch(runtime: CheckoutRuntime): void {
    if (runtime.disposed || !runtime.gitFetchInterval) return;
    // Whether the branch is tracked is unknown until the first read lands;
    // that read calls back here.
    if (runtime.gitStatusApplied === 0) {
      runtime.gitFetchAwaitingRead = true;
      return;
    }
    const sync = runtime.cachedGitSync;
    const dirs = runtime.gitDirs;
    // An untracked branch — every `antgrid/*` isolated one until it is pushed
    // with an upstream — has nothing to fetch. No dirs yet: [startGitTracking]
    // calls back here once it has them.
    if (!sync.tracked || !sync.remote || !sync.remoteBranch || !dirs) return;
    void gitScheduler.requestFetch({
      commonDir: dirs.commonDir,
      // The project's own checkout, never an isolated one: a fetch is the
      // longest-lived git child there is, and one cwd'd inside an isolated
      // worktree blocks its `git worktree remove` on Windows. Not the common
      // dir either — git resolves a relative remote URL (`../origin.git`)
      // against the working tree it runs in, and from inside `.git` there is
      // none.
      cwd: mainRuntime.checkout.path,
      remote: sync.remote,
      branch: sync.remoteBranch,
    });
  }

  /** Watches the checkout's git dir and joins its repository's fetch fan-out.
   *  A commit, stage, branch switch or pull made anywhere — a terminal, an
   *  agent — touches only the git dir, which the worktree watcher ignores. */
  async function startGitTracking(runtime: CheckoutRuntime): Promise<void> {
    const dirs = await resolveGitDirs(runtime.checkout.path).catch(() => null);
    if (!dirs || runtime.disposed || !runtime.started) return;
    runtime.gitDirs = dirs;
    const watcher = new GitDirWatcher(dirs, () => scheduleGitRefresh(runtime));
    runtime.gitDirWatcher = watcher;
    watcher.start();
    // A fetch run for ANY checkout of this repository moves the remote refs
    // every one of them counts against.
    runtime.stopFetchedListener = gitScheduler.onFetched(dirs.commonDir, () => scheduleGitRefresh(runtime));
    requestBackgroundFetch(runtime);
  }

  function stopGitBackground(runtime: CheckoutRuntime): void {
    if (runtime.gitBranchInterval) clearInterval(runtime.gitBranchInterval);
    runtime.gitBranchInterval = null;
    if (runtime.gitFetchInterval) clearInterval(runtime.gitFetchInterval);
    runtime.gitFetchInterval = null;
    if (runtime.gitRefreshTimer) clearTimeout(runtime.gitRefreshTimer);
    runtime.gitRefreshTimer = null;
    runtime.gitFetchAwaitingRead = false;
    runtime.gitVisible = false;
    runtime.gitDirWatcher?.stop();
    runtime.gitDirWatcher = null;
    runtime.stopFetchedListener?.();
    runtime.stopFetchedListener = null;
  }

  // Coalescing window for a watcher-driven git refresh. Long enough that a
  // save storm (an agent rewriting a dozen files, a formatter sweeping the
  // tree) costs one `git status` rather than a dozen, short enough that the
  // Git view moves while the user is still looking at what caused it.
  const GIT_REFRESH_DEBOUNCE_MS = 250;

  // Every git refresh below is fire-and-forget, so teardown has to be able to
  // find the ones still running: `git status` is a child process holding the
  // checkout as its cwd, and on Windows that handle keeps the directory locked
  // after the core has otherwise stopped — an isolated session's worktree
  // cannot be removed while one is in flight.
  //
  // Tracked PER RUNTIME, not once for the core: deleting a session tears down
  // only that checkout while the rest of the process keeps running, so a
  // core-wide set would leave [teardownCheckoutRuntime] with nothing it could
  // wait on that wasn't also every other checkout's traffic.
  //
  // Settled either way, so a rejected refresh is neither leaked from the set
  // nor reported as an unhandled rejection by the tracking itself.
  function trackGitRefresh(runtime: CheckoutRuntime, work: Promise<unknown>): void {
    runtime.pendingGitRefreshes.add(work);
    const forget = () => void runtime.pendingGitRefreshes.delete(work);
    void work.then(forget, forget);
  }

  function awaitGitRefreshes(runtime: CheckoutRuntime): Promise<unknown> {
    return Promise.allSettled([...runtime.pendingGitRefreshes]);
  }

  // Upper bound on the shutdown-only drain below. Kept under
  // `killAllGracefully`'s own 5s so the two together still fit inside the grace
  // a supervisor allows the host — `owner-watchdog.ts` and the pre-update drain
  // both give it seconds, not minutes.
  const SHUTDOWN_GIT_DRAIN_MS = 3_000;

  /** The shutdown-only, BOUNDED form of {@link awaitGitRefreshes}. The wait in
   *  [teardownCheckoutRuntime] gates a `git worktree remove` and must stay
   *  unbounded — a `git status` still holding the checkout as its cwd is what
   *  aborts that sweep on Windows. Shutdown removes nothing, so there the same
   *  wait only buys us not orphaning a child, which is never worth holding the
   *  process open for: `git` against a very large or network-backed tree can
   *  stop answering for far longer than anything waiting on us will allow.
   *  False when the deadline won, so the caller can say so. */
  async function drainGitRefreshes(timeoutMs: number): Promise<boolean> {
    // Never rejects (every element is an allSettled), so the loser of the race
    // running on unawaited is not an unhandled rejection.
    const drained = Promise.all([...checkoutRuntimes.values()].map(awaitGitRefreshes));
    let timer: ReturnType<typeof setTimeout> | undefined;
    const deadline = new Promise<false>((resolve) => {
      timer = setTimeout(() => resolve(false), timeoutMs);
    });
    try {
      return await Promise.race([drained.then(() => true), deadline]);
    } finally {
      clearTimeout(timer);
    }
  }

  // Something moved in the checkout: its worktree (the file watcher), its git
  // dir, its repository's remote refs (a fetch), or an agent just ended a turn
  // in it. Visible: re-read and push, coalesced. Not visible: remember it, and
  // let the visibility edge read it once.
  function scheduleGitRefresh(runtime: CheckoutRuntime) {
    // A watcher event queued before teardown still lands after it — deleting the
    // tree is itself one — and the timer it arms outlives the shutdown drain, then
    // spawns `git` with a cwd the caller has removed.
    if (runtime.disposed) return;
    if (!runtime.gitVisible) {
      runtime.gitDirty = true;
      return;
    }
    // Reset on the SIGNAL, not on the coalesced run: a checkout the watcher is
    // still firing on is a checkout under active work, and it must never drift
    // into a slow tier while a build is writing into it.
    resetGitPollCadence(runtime.gitPoll);
    if (runtime.gitRefreshTimer) return;
    runtime.gitRefreshTimer = setTimeout(() => {
      runtime.gitRefreshTimer = null;
      requestGitRead(runtime, "event");
    }, GIT_REFRESH_DEBOUNCE_MS);
  }

  function sendGitStatus(runtime: CheckoutRuntime = mainRuntime, force = false) {
    sendFromRuntime(runtime,
      createMessage("git:status", {
        projectId: project.id,
        files: runtime.cachedGitFiles,
      }),
      force,
    );
  }

  function sendGitSyncState(
    runtime: CheckoutRuntime = mainRuntime,
    state: GitSyncState = runtime.cachedGitSync,
    probed?: Awaited<ReturnType<typeof checkBranchAgainstRemote>>,
    force = false,
  ) {
    sendFromRuntime(runtime, createMessage("git:sync-state", {
      projectId: project.id,
      branch: state.branch,
      remote: state.remote,
      remoteBranch: state.remoteBranch,
      // A probe ASKED the remote, so its counts supersede the local ones for
      // the frame that reports its verdict — sending `state: "behind"` beside
      // a pre-fetch `behind: 0` describes two different moments as one.
      // `checkBranchAgainstRemote` omits both whenever it could not count
      // (`differs`, `unreachable`, `gone`), which is when the local pair is
      // still the best answer there is.
      ahead: probed?.ahead ?? state.ahead,
      behind: probed?.behind ?? state.behind,
      hasUpstream: state.hasUpstream,
      hasRemote: state.hasRemote,
      head: state.head,
      ...(state.userName ? { userName: state.userName } : {}),
      ...(state.userEmail ? { userEmail: state.userEmail } : {}),
      ...(state.unpushed ? { unpushed: state.unpushed } : {}),
      ...(probed ? { state: probed.state } : {}),
    }), force);
  }

  async function handleGitListBranches(runtime: CheckoutRuntime, projectId: string) {
    try {
      const catalog = await listLocalBranches(runtime.checkout.path);
      if (!catalog.isRepository) return;

      sendFromRuntime(runtime, createMessage("git:branches", {
        projectId,
        current: catalog.current ?? runtime.cachedGitBranch ?? "",
        branches: catalog.branches,
      }));
    } catch {
      // ignore
    }
  }

  async function handleGitLog(runtime: CheckoutRuntime, projectId: string, skip: number, limit: number) {
    try {
      const { commits, hasMore } = await getGitLog(runtime.checkout.path, skip, limit);
      sendFromRuntime(runtime, createMessage("git:log-result", {
        projectId,
        commits,
        skip,
        hasMore,
      }));
    } catch (err: any) {
      sendFromRuntime(runtime, createMessage("git:log-result", {
        projectId,
        commits: [],
        skip,
        hasMore: false,
        error: err?.message || String(err),
      }));
    }
  }

  async function handleGitCommitFiles(runtime: CheckoutRuntime, projectId: string, sha: string) {
    try {
      const files = await getCommitFiles(runtime.checkout.path, sha);
      sendFromRuntime(runtime, createMessage("git:commit-files-result", {
        projectId,
        sha,
        files,
      }));
    } catch (err: any) {
      sendFromRuntime(runtime, createMessage("git:commit-files-result", {
        projectId,
        sha,
        files: [],
        error: err?.message || String(err),
      }));
    }
  }

  async function handleGitCommitDiff(runtime: CheckoutRuntime, projectId: string, sha: string, path: string) {
    try {
      const { diff, additions, deletions, failed } = await getCommitFileDiff(runtime.checkout.path, sha, path);
      sendFromRuntime(runtime, createMessage("git:commit-diff-content", {
        projectId,
        sha,
        path,
        diff,
        additions,
        deletions,
        ...(failed ? { failed } : {}),
      }));
    } catch {
      sendFromRuntime(runtime, createMessage("git:commit-diff-content", {
        projectId,
        sha,
        path,
        diff: null,
        additions: 0,
        deletions: 0,
        failed: true,
      }));
    }
  }

  async function handleGitCheckout(runtime: CheckoutRuntime, projectId: string, branch: string) {
    try {
      const res = await checkoutLocalBranch(runtime.checkout.path, branch);
      sendFromRuntime(runtime, createMessage("git:checkout-result", {
        projectId,
        branch,
        success: true,
      }));

      runtime.cachedGitBranch = res.current;
      sendStatus(runtime);
      await refreshAndPublish(runtime);
    } catch (err: any) {
      sendFromRuntime(runtime, createMessage("git:checkout-result", {
        projectId,
        branch,
        success: false,
        error: err?.message || String(err),
      }));
    }
  }

  async function handleGitCommit(runtime: CheckoutRuntime, projectId: string, message: string, requestId?: string, claim?: VerbClaim) {
    const result = await gitCommit(runtime.checkout.path, message);
    // Stamped as sendFromRuntime would, so a replay names the same checkout.
    finishVerb(claim, {
      ...createMessage("git:commit-result", {
        projectId,
        success: result.success,
        ...(result.sha ? { sha: result.sha } : {}),
        ...(result.error ? { error: result.error } : {}),
        ...(requestId ? { requestId } : {}),
      }),
      checkoutId: runtime.checkout.id,
    } as AbMessage);
    if (result.success) await refreshAndPublish(runtime);
  }

  // Serialized per checkout. The app disables its own buttons while one runs,
  // but that guards ONE client — a desktop and a phone driving the same
  // project is the ordinary case here, and a pull rewriting HEAD underneath a
  // push is a state neither result can describe. A lock rather than a flag for
  // the reason keyed-lock.ts gives: the hazard is a suspension window, and
  // every await added later would be a fresh hole in a flag.
  const withGitSyncLock = createKeyedLock();

  async function handleGitSync(
    runtime: CheckoutRuntime,
    projectId: string,
    op: "push" | "pull",
  ) {
    // A throw here owes a result frame just as much as a git failure does. The
    // app's only other way out is a 150s wall-clock latch, and `Bun.spawn`
    // throws SYNCHRONOUSLY when the cwd is gone — the normal state once a
    // managed checkout is removed under an in-flight push (see
    // [refreshGitStatus]) — so the common case would be a dead Push button for
    // two and a half minutes reporting a timeout for a failure that was
    // instant.
    let result: Awaited<ReturnType<typeof gitPush>>;
    try {
      result = await withGitSyncLock(runtime.checkout.id, () =>
        op === "push" ? gitPush(runtime.checkout.path) : gitPull(runtime.checkout.path),
      );
    } catch (err: any) {
      sendFromRuntime(runtime, createMessage("git:sync-result", {
        projectId,
        op,
        success: false,
        branch: runtime.cachedGitSync.branch,
        failureKind: "unknown" as const,
        error: err?.message || String(err),
      }));
      return;
    }

    sendFromRuntime(runtime, createMessage("git:sync-result", {
      projectId,
      op,
      success: result.success,
      branch: result.branch,
      ...(result.remote ? { remote: result.remote } : {}),
      ...(result.remoteBranch ? { remoteBranch: result.remoteBranch } : {}),
      ...(result.summary ? { summary: result.summary } : {}),
      ...(result.error ? { error: result.error } : {}),
      ...(result.failureKind ? { failureKind: result.failureKind } : {}),
      ...(result.command ? { command: result.command } : {}),
      ...(result.stderr ? { stderr: result.stderr } : {}),
    }));

    // Refreshed on BOTH outcomes, for the reason [handleGitDiscard] gives: a
    // pull is several git invocations and a fetch that succeeded before the
    // ff-only refusal has already moved `refs/remotes`, so even a failure
    // changes the counts. And the user is waiting on the answer: the git-dir
    // watcher would get there too, but only for a checkout on screen and only
    // after its debounce.
    await refreshAndPublish(runtime);
  }

  async function handleGitSyncStatus(
    runtime: CheckoutRuntime,
    projectId: string,
    probeRemote: boolean,
  ) {
    await refreshAndPublish(runtime, { sync: false });
    const state = runtime.cachedGitSync;
    // Forced on every arm: this verb IS the app's hydrator, re-fired on every
    // (re)establish, and `git:sync-state` is a replay type — so for an idle
    // checkout the answer is byte-identical to the cached frame and the bus's
    // dedup drops it before the asker sees it. Same reason [resyncState]
    // forces its pair.
    if (!probeRemote || !state.branch) {
      sendGitSyncState(runtime, state, undefined, true);
      return;
    }
    try {
      // Bounded and non-prompting inside itself; a branch the remote cannot be
      // asked about reports `unreachable`, which the app renders as nothing
      // rather than as an error — the local counts beside it are still true.
      const probed = await checkBranchAgainstRemote(runtime.checkout.path, state.branch);
      sendGitSyncState(runtime, state, probed, true);
    } catch {
      sendGitSyncState(runtime, state, undefined, true);
    }
  }

  async function handleGitDiscard(
    runtime: CheckoutRuntime,
    projectId: string,
    files: string[],
    includeStaged: boolean,
  ) {
    // gitDiscard classifies tracked vs untracked from live git state itself —
    // don't thread a (possibly stale) cachedGitFiles snapshot through.
    const result = await gitDiscard(runtime.checkout.path, files, { includeStaged });
    sendFromRuntime(runtime, createMessage("git:discard-result", {
      projectId,
      success: result.success,
      files,
      ...(result.error ? { error: result.error } : {}),
    }));
    // Refreshed on BOTH outcomes, unlike the single-command stage/unstage
    // handlers below: a discard is several git invocations and the later ones
    // can fail after the index has already been reset, so a failed one still
    // moves the tree. The verb's own read is what corrects the view: the
    // git-dir watcher only reads a checkout someone is showing, and only
    // after its debounce.
    await refreshAndPublish(runtime);
  }

  async function handleGitStage(runtime: CheckoutRuntime, projectId: string, files: string[]) {
    const result = await gitStage(runtime.checkout.path, files);
    sendFromRuntime(runtime, createMessage("git:stage-result", {
      projectId,
      success: result.success,
      files,
      ...(result.error ? { error: result.error } : {}),
    }));
    if (result.success) await refreshAndPublish(runtime);
  }

  async function handleGitUnstage(runtime: CheckoutRuntime, projectId: string, files: string[]) {
    const result = await gitUnstage(runtime.checkout.path, files);
    sendFromRuntime(runtime, createMessage("git:unstage-result", {
      projectId,
      success: result.success,
      files,
      ...(result.error ? { error: result.error } : {}),
    }));
    if (result.success) await refreshAndPublish(runtime);
  }

  async function handleGitDiffRequest(runtime: CheckoutRuntime, projectId: string, path: string) {
    try {
      // `git diff HEAD` emits nothing for untracked files (they're in neither
      // HEAD nor the index), so a tapped "U" file would render a blank diff.
      // Diff it against /dev/null via `--no-index` to show its full content as
      // additions. (`--no-index` exits 1 when files differ — normal for a new
      // file — so treat 0 and 1 as success.)
      const isUntracked = runtime.cachedGitFiles.some(
        (f) => f.path === path && f.status === "U",
      );
      const args = isUntracked
        ? ["diff", "--no-index", "--", "/dev/null", path]
        : ["diff", "HEAD", "--relative", "--", path];
      const { exitCode, stdout: output } = await runGit(runtime.checkout.path, args);
      if (isUntracked ? exitCode > 1 : exitCode !== 0) {
        sendFromRuntime(runtime, createMessage("git:diff-content", {
          projectId,
          path,
          diff: null,
          additions: 0,
          deletions: 0,
          failed: true,
        }));
        return;
      }

      let additions = 0;
      let deletions = 0;
      for (const line of output.split("\n")) {
        if (line.startsWith("+") && !line.startsWith("+++")) additions++;
        if (line.startsWith("-") && !line.startsWith("---")) deletions++;
      }

      sendFromRuntime(runtime, createMessage("git:diff-content", {
        projectId,
        path,
        diff: output || null,
        additions,
        deletions,
      }));
    } catch {
      sendFromRuntime(runtime, createMessage("git:diff-content", {
        projectId,
        path,
        diff: null,
        additions: 0,
        deletions: 0,
        failed: true,
      }));
    }
  }

  /** [force] re-sends an unchanged snapshot past the bus dedup. Set it only on
   *  the paths that exist BECAUSE a client is missing this state. */
  function sendStatus(runtime: CheckoutRuntime = mainRuntime, force = false) {
    if (!manager) return;
    runtime.publishedGitBlock = gitBlockOf(runtime);
    // All terminals (agent + services + ad-hoc) flow through `terminals`;
    // the app filters by `type` to route them to the right UI surface.
    // Sessions advertise themselves through `session:updated`; the terminals
    // list now only reflects actually-spawned PTYs (agent or service).
    const terminalsForApp = manager.getStatus().flatMap((terminal) => {
      if (terminal.terminalId.includes(":") && !terminalOwners.has(terminal.terminalId)) {
        const prefix = `${runtime.checkout.id}:`;
        if (runtime.checkout.id === "main" || !terminal.terminalId.startsWith(prefix)) return [];
        const suffix = terminal.terminalId.slice(prefix.length);
        if (suffix === "setup") return [];
        const externalId = suffix === "setup:slot" ? "setup" : suffix;
        if (internalTerminalId(runtime, externalId) !== terminal.terminalId) return [];
      }
      const owner = terminalOwner(terminal.terminalId);
      const session = sessions?.get(terminal.terminalId);
      // A shell left over from an earlier host lifetime has no process, no
      // Restart and nobody who asked for it: listed, it is only a dead tab that
      // the app cannot get rid of. Sessions and services are named by other
      // means, so only an untyped, unowned row is dropped.
      const { archived, ...status } = terminal;
      if (archived && !status.type && !session
        && !(runtime.config.services ?? []).some((s) => s.name === owner.externalId)) return [];
      return owner.runtime === runtime
        ? [{ ...status, terminalId: owner.externalId, name: session?.name ?? terminal.name,
          type: terminal.type ?? (session ? "agent" as const : undefined) }]
        : [];
    });

    // Service status: merge declared services with runtime session info
    const serviceStatus = (runtime.config.services ?? []).map((s) => {
      const live = terminalsForApp.find((t) => t.terminalId === s.name);
      return {
        id: s.name,
        name: s.name,
        running: live?.running ?? false,
        command: s.command,
      };
    });

    // Ports: derive from config.ports, attaching detected URL when available
    const detected = runtime.portDetector?.getLastDetections() ?? new Map<number, { url: string; scheme: "http" | "https"; source: "process" | "output" }>();
    const portStatus = (runtime.config.ports ?? []).map((p) => {
      const hit = detected.get(p.port);
      return hit
        ? {
            port: p.port,
            name: p.name,
            onDetect: p.onDetect,
            url: hit.url,
            scheme: hit.scheme,
            source: hit.source,
          }
        : {
            port: p.port,
            name: p.name,
            onDetect: p.onDetect,
            source: "declared" as const,
          };
    });

    sendFromRuntime(runtime,
      createMessage("agent:status", {
        projectId: project.id,
        projectName: agentName,
        hostMachineName: selfMachineName(),
        terminals: terminalsForApp,
        services: serviceStatus,
        commands: runtime.config.commands?.map((c) => ({
          name: c.name,
          confirm: c.confirm,
          description: c.description,
          icon: c.icon,
        })),
        ports: portStatus,
        checkoutPath: runtime.checkout.path,
        git: runtime.cachedGitBranch
          ? {
              branch: runtime.cachedGitBranch,
              ahead: runtime.cachedGitSync.ahead,
              behind: runtime.cachedGitSync.behind,
              hasUpstream: runtime.cachedGitSync.hasUpstream,
            }
          : undefined,
        agent: {
          tool: runtime.config.agent?.tool,
          name: agentName,
          version: VERSION,
          flags: runtime.config.agent?.flags,
        },
        needsFirstRun,
      }),
      force,
    );
  }

  async function resyncState() {
    log.info("App reconnected, re-syncing existing state");
    // Use cached git state for the immediate resync; refresh in background.
    for (const runtime of checkoutRuntimes.values()) {
      // A resync runs on every app handshake, independent of any delete, and
      // the registry still lists a checkout whose teardown is in flight — the
      // row goes last. Everything below would hand that dying checkout two
      // fresh `git` children cwd'd inside it, so the sweep that follows finds
      // holders it never saw. See the same guard on the two loops below.
      if (runtime.disposed) continue;
      // Forced: a resync exists because a client believes it has nothing, and
      // for an idle checkout the snapshot is byte-identical to the cached one —
      // exactly what the bus's dedup drops before any subscriber sees it.
      sendStatus(runtime, true);
      sendGitStatus(runtime, true);
      sendGitSyncState(runtime, runtime.cachedGitSync, undefined, true);
      trackGitRefresh(runtime, refreshAndPublish(runtime).catch(() => {}));
    }

    // Re-emit the detected-port list. ports:update is only pushed on change,
    // so a phone that binds after detection would otherwise never see ports
    // found before it connected (preview:snapshot only covers config-declared
    // preview ports, not ad-hoc detections).
    for (const runtime of checkoutRuntimes.values()) {
      if (runtime.disposed) continue;
      runtime.portDetector?.emitCurrent();
    }
  }

  async function startCheckoutRuntime(
    runtime: CheckoutRuntime,
    opts?: { deferServices?: boolean },
  ): Promise<void> {
    if (runtime.started || !manager) return;
    runtime.started = true;
    runtime.servicesDeferred = opts?.deferServices ?? false;
    const send = (msg: AbMessage) => sendFromRuntime(runtime, msg);
    const pd = new PortDetector({
      ports: (runtime.config.ports ?? []).map((p) => ({ port: p.port, name: p.name, onDetect: p.onDetect })),
    });
    runtime.portDetector = pd;
    const previewPorts = new Set(
      (runtime.config.ports ?? []).filter((p) => p.onDetect !== "ignore").map((p) => p.port),
    );
    const relayHost = relayBase ? new URL(relayBase).host : "";
    const tm = new TunnelManager({
      projectId: project.id,
      portLabels: pd.getPortLabels(),
      previewPorts,
      sendEncrypted: send,
      relayHost,
      connState,
    });
    runtime.tunnelManager = tm;
    pd.onPortsChange = (ports) => {
      send(createMessage("ports:update", { projectId: project.id, ports }));
      tm.onPortsUpdate(ports);
    };
    pd.onDetection((event) => {
      const declared = (runtime.config.ports ?? []).find((p) => p.port === event.port);
      if (declared?.onDetect === "ignore") return;
      send(createMessage("port:detected", {
        port: event.port,
        url: event.url,
        scheme: event.scheme,
        source: event.source,
        sourceSessionId: event.sourceSessionId,
        attributes: { name: declared?.name, onDetect: declared?.onDetect ?? "notify" },
      }));
    });

    const fw = new FileWatcher(
      { id: project.id, path: runtime.checkout.path, name: project.name },
      (msg) => sendFromRuntime(runtime, msg),
      connState,
      () => scheduleGitRefresh(runtime),
      () => [...attachedClients],
    );
    runtime.fileWatcher = fw;
    runtime.fileSearcher = new FileSearcher(runtime.checkout.path, project.id, send, [abDir]);
    runtime.fileFinder = new FileFinder(runtime.checkout.path, project.id, send, [abDir], () => fw.currentSeq());
    runtime.uploadManager = new FileUploadManager({
      projectId: project.id,
      projectPath: runtime.checkout.path,
    });
    runtime.uploadManager.startSweeper();
    await yieldToEventLoop();
    // A shutdown can still land here — it does not take the runtime lock, and
    // by this point it has already nulled `manager`. The delete path cannot:
    // [withCheckoutRuntimeLock] holds teardown behind this whole function.
    if (runtime.disposed || !manager) return;
    fw.startWatching();

    runtime.configController.watch((result, diff) => {
      // stopWatch() has already run for a torn-down runtime, but a callback
      // debounced before it can still land — and this one spawns PTYs into the
      // checkout and re-registers the runtime, undoing the teardown.
      if (runtime.disposed) return;
      if (!result.ok) {
        if (!result.missing) send(createMessage("config:changed", {
          agentRestartRequired: false, invalid: true, error: result.error,
        }));
        return;
      }
      for (const name of diff.servicesRemoved) {
        manager?.kill(internalTerminalId(runtime, name));
      }
      for (const changed of [...diff.servicesAdded, ...diff.servicesModified]) {
        const service = result.config.services?.find((candidate) => candidate.name === changed.name);
        if (!service || !manager) continue;
        // A setup step that edits antgrid.yaml must not spawn what the deferral
        // is holding back; [startDeferredServices] starts the whole block from
        // the config this callback is about to assign.
        if (runtime.servicesDeferred) continue;
        const terminalId = internalTerminalId(runtime, service.name);
        if (diff.servicesModified.some((candidate) => candidate.name === changed.name)) {
          manager.kill(terminalId);
        }
        spawnService({
          terminalId,
          name: service.name,
          command: service.command,
          args: service.args,
          cwd: service.workingDir ?? runtime.checkout.path,
          env: service.env,
          type: "service",
        });
      }
      Object.assign(runtime.config, result.config);
      runtime.agentSpec = agentSpecForConfig(result.config);
      void checkoutRuntimes.prepare(runtime.checkout, runtime.config, runtime.agentSpec, runtime);
      send(createMessage("config:changed", {
        config: result.config,
        agentRestartRequired: diff.agentRestartRequired,
      }));
      sendStatus(runtime);
    });

    if (!runtime.servicesDeferred) startCheckoutServices(runtime);
    // Besides each handshake's resync, the one read a warm checkout spends
    // without anyone looking at it.
    await startGitRuntime(runtime);
  }

  /** One service whose launch throws (a command Windows cannot carry, a binary
   *  that will not start) must not stop the services after it or project setup,
   *  nor, from a config-watch timer, reach the uncaught-exception shutdown. */
  function spawnService(service: TerminalSpawnConfig): void {
    try {
      manager?.spawn(service);
    } catch (error) {
      log.warn(`Service "${service.name}" could not start: %s`, error);
    }
  }

  /** Spawn the checkout's `services` block. Manual-start slots stay listed in
   *  status rather than running, same as the main project's own pass. */
  function startCheckoutServices(runtime: CheckoutRuntime): void {
    for (const service of runtime.config.services ?? []) {
      if (service.autoStart === false) continue;
      spawnService({
        terminalId: internalTerminalId(runtime, service.name),
        name: service.name,
        command: service.command,
        args: service.args,
        cwd: service.workingDir ?? runtime.checkout.path,
        env: service.env,
        type: "service",
      });
    }
  }

  /** Release the `services` a `deferServices` preparation held back. Called
   *  once a `worktree.setup` run reaches a terminal state, whatever that state
   *  is: a failed setup still gets its dev server, because `onFailure: warn`
   *  means the session runs regardless. */
  async function startDeferredServices(checkoutId: string): Promise<void> {
    const runtime = checkoutRuntimes.runtime(checkoutId);
    if (!runtime?.servicesDeferred) return;
    runtime.servicesDeferred = false;
    startCheckoutServices(runtime);
    // `agent:status` is what carries services[].running to the app, and the
    // checkout's last push happened while they were still held back.
    sendStatus(runtime);
  }

  /** Serializes a checkout's runtime lifecycle. Building a runtime and tearing
   * one down both suspend repeatedly, and everything they touch — a recursive
   * watcher, `services:` PTYs, `git` children — holds the checkout directory
   * open. `deleteManaged` runs `git worktree remove` the instant teardown
   * resolves, so the two interleaving is what strands a session undeletable: on
   * Windows one handle opened by a resuming start aborts Git's sweep mid-tree,
   * and the runtime is out of the registry by then, so no later teardown can
   * find that handle to close it. Measured in the field as 131 watcher starts
   * against 31 stops. */
  const withCheckoutRuntimeLock = createKeyedLock();

  function prepareCheckoutRuntime(
    checkout: CheckoutRecord,
    opts?: { deferServices?: boolean },
  ): Promise<CheckoutRuntime> {
    return withCheckoutRuntimeLock(checkout.id, async () => {
      const existing = checkoutRuntimes.runtime(checkout.id);
      if (existing) {
        await startCheckoutRuntime(existing, opts);
        return existing;
      }
      const runtimeConfig = loadConfig(undefined, checkout.path);
      const spec = agentSpecForConfig(runtimeConfig);
      const runtime = createCheckoutRuntime(checkout, runtimeConfig, spec);
      await checkoutRuntimes.prepare(checkout, runtimeConfig, spec, runtime);
      await startCheckoutRuntime(runtime, opts);
      return runtime;
    });
  }

  /** Release every holder a checkout runtime owns. Returns the watcher's close
   * promise: chokidar's `close()` is asynchronous and resolves only once its
   * per-directory `fs.watch()` subscriptions are gone, so a caller about to
   * delete the directory has to wait on it. Everything else stops
   * synchronously. */
  function stopCheckoutServices(runtime: CheckoutRuntime): Promise<void> {
    runtime.configController.stopWatch();
    const watcherClosed = runtime.fileWatcher?.stop() ?? Promise.resolve();
    // Both spawn with the checkout as cwd, and `deleteManaged` runs
    // `git worktree remove` the moment the sweep resolves — on Windows a
    // surviving child is enough to abort it mid-tree and strand the session
    // undeletable, the same hazard [trackGitRefresh] exists for. A find fires
    // on a 250ms debounce from an open @-mention popup, so it is the likelier
    // of the two to still be listing when the user deletes the session.
    const findStopped = runtime.fileFinder?.stop() ?? Promise.resolve();
    const searchStopped = runtime.fileSearcher?.stop() ?? Promise.resolve();
    runtime.uploadManager?.stop();
    runtime.portDetector?.stop();
    runtime.tunnelManager?.stop();
    stopGitBackground(runtime);
    return Promise.all([watcherClosed, findStopped, searchStopped]).then(() => {});
  }

  function teardownCheckoutRuntime(checkoutId: string): Promise<void> {
    // Under the lock, so a build already in flight for this checkout finishes
    // before the sweep starts and every holder it opened is visible to it.
    return withCheckoutRuntimeLock(checkoutId, async () => {
      const runtime = checkoutRuntimes.runtime(checkoutId);
      if (!runtime || checkoutId === "main") return;
      // For the readers that do NOT take the lock — `resyncState`, which runs on
      // every app handshake, and the process-wide shutdown sweep. Both walk the
      // registry, and the row survives until this function's last line.
      runtime.disposed = true;
      await sweepCheckoutRuntime(runtime, checkoutId);
    });
  }

  async function sweepCheckoutRuntime(runtime: CheckoutRuntime, checkoutId: string): Promise<void> {
    const pending: Promise<void>[] = [];
    for (const proc of runtime.runningCommands.values()) {
      pending.push(killChildTree(proc));
    }
    runtime.runningCommands.clear();
    const ownedTerminalIds = [...runtime.configuredTerminalIds.values()];
    for (const internalId of ownedTerminalIds) {
      if (manager) pending.push(manager.killAndAwaitTree(internalId));
    }
    // Stops run while the kills are in flight — they are the only holders left
    // once the trees are gone.
    pending.push(stopCheckoutServices(runtime));
    // Both waits guard the same sweep, and both are placed after the timers are
    // cleared so nothing new can be scheduled behind them: `deleteManaged` runs
    // `git worktree remove` the moment this resolves, and on Windows either an
    // abandoned `git status` still holding the checkout as its cwd (see
    // [trackGitRefresh]) or a single surviving child of a killed terminal is
    // enough to abort that sweep mid-tree and strand the session undeletable.
    // This is the one place a tree kill must be WAITED on rather than issued.
    await Promise.all([...pending, awaitGitRefreshes(runtime)]);
    // Nothing can name these ids again once the runtime is gone, and the setup
    // transcript among them is retained past its own exit on purpose — so this
    // is the only site that can release it.
    // `forget` releases the owner row and the setup marker through
    // `onTerminalForgotten`, so this loop names only what the manager holds.
    for (const internalId of ownedTerminalIds) manager?.forget(internalId);
    dropCheckoutReplay(checkoutId);
    // Keyed by path, and this path is about to stop existing: nothing will
    // ever scan it again to prune the memos the way a live checkout does.
    forgetGitScanMemos(runtime.checkout.path);
    await checkoutRuntimes.remove(checkoutId);
  }

  async function setupServices() {
    // If services are already running (app reconnected), just re-sync state
    if (manager) {
      await resyncState();
      return;
    }

    const pd = new PortDetector({
      ports: (config.ports ?? []).map((p) => ({ port: p.port, name: p.name, onDetect: p.onDetect })),
    });
    portDetector = pd;
    mainRuntime.portDetector = pd;

    const previewPorts = new Set<number>();
    for (const p of config.ports ?? []) {
      if (p.onDetect !== "ignore") previewPorts.add(p.port);
    }

    // In local mode there is no relay; preview tunneling is not available,
    // so an empty host is fine — TunnelManager only uses it to format URLs.
    const relayHost = relayBase ? new URL(relayBase).host : "";
    const tm = new TunnelManager({
      projectId: project.id,
      portLabels: pd.getPortLabels(),
      previewPorts,
      sendEncrypted: (msg) => sendAb(msg),
      relayHost,
      connState,
    });
    tunnelManager = tm;
    mainRuntime.tunnelManager = tm;

    pd.onPortsChange = (ports) => {
      sendAb(createMessage("ports:update", { projectId: project.id, ports }));
      tm.onPortsUpdate(ports);
    };

    manager = new TerminalManager((msg: AbMessage) => sendTerminalFrame(msg), {
      captureClipboardOwner: (id) => {
        const runId = manager?.runId(id);
        if (!runId) return;
        const { runtime, externalId } = terminalOwner(id);
        return clipboardRouter.capture({ checkoutId: runtime.checkout.id, terminalId: externalId, runId });
      },
      onClipboardWrite: (owner: ClipboardOwner, text: string) => {
        if (!clipboardRouter.current(owner)) return;
        const key = `${owner.client}\0${owner.runId}`;
        pendingClipboard.get(key)?.controller.abort();
        const controller = new AbortController();
        pendingClipboard.set(key, { owner, controller });
        const timeout = setTimeout(() => controller.abort(), Math.max(0, owner.expiresAt - performance.now()));
        timeout.unref();
        void sendTerminalTo(createMessage("terminal:clipboard:write", {
          ...clipboardContext(owner), claimId: owner.claimId, epoch: owner.epoch,
          eventId: crypto.randomUUID(), text: Buffer.from(text, "utf8").toString("base64"),
        }), owner.client as ClientKey, controller.signal).catch(() => {}).finally(() => {
          clearTimeout(timeout);
          if (pendingClipboard.get(key)?.controller === controller) pendingClipboard.delete(key);
        });
      },
      onTerminalOutput: (id, data) => terminalOwner(id).runtime.portDetector?.feed(id, data),
      onTerminalExited: (id, runId, readOutputTail) => {
        terminalOwner(id).runtime.portDetector?.removeTerminal(id);
        scheduleGitRefresh(terminalOwner(id).runtime);
        // A setup transcript belongs to no session, so its exit settles the run
        // and takes none of the session-scoped cleanup below. Its owner row
        // stays, too: the scrollback is retained on purpose, and `sendStatus`
        // routes a terminal by that row — dropping it would advertise the
        // finished transcript on MAIN and prune it from the checkout bundle the
        // banner's "View setup log" reads, exactly when the run has failed.
        // Released with the rest of the checkout in `teardownCheckoutRuntime`.
        if (setupRunner.handleExit(id) || setupTerminalIds.has(id)) return;
        // Before noteExited: that fires session:updated synchronously and the
        // status prune would otherwise resolve an open span as "unobservable".
        statusShadow?.exited(id);
        // Whatever the agent was displaying died with its terminal, and a slot
        // is reused by a same-id restart — a stale entry would silence the new
        // run's every block.
        openAgentPrompts.clear(id);
        agentPromptStates.delete(id);
        sessions?.noteExited(id, runId);
        sessions?.noteResumeOutcome(id, runId, readOutputTail);
        // A pending confirmation's timer is unref'd, so a leaked one costs
        // nothing at process exit — but a same-id restart must not inherit a
        // dead run's watch on a transcript the new run may never touch.
        interruptConfirmer.cancel(id);
        // Drop buffered title state so a stale title from this run can't leak
        // into a restarted same-id session (start() reuses the entry id). A
        // mode flip or restart is exempt: the
        // agent-native conversation carries over across the runtime swap, so
        // its name — and the precedence rank protecting it — must too.
        if (!sessions?.isFlipping(id)) { namer?.forget(id); forgetTitleAttempts(id); }
      },
      // The owner row outlives the PTY and dies with the manager's own
      // knowledge of the terminal, never with the process. `sendStatus` routes
      // every row `getStatus()` reports through `terminalOwner`, and a stopped
      // terminal is reported until it is forgotten — so a row released at exit
      // leaves its corpse resolving through the "main" default: the tab
      // disappears from the checkout the user is looking at and reappears in
      // the primary workspace under its namespaced internal id.
      onTerminalForgotten: (id) => {
        const { runtime, externalId } = terminalOwner(id);
        frameHub.remove({ projectId: project.id, checkoutId: runtime.checkout.id, terminalId: externalId });
        terminalOwners.delete(id);
        setupTerminalIds.delete(id);
        statusShadow?.exited(id);
      },
      // Register/evict this terminal's run with the frame-delivery
      // hub. `terminalOwner` (not `runtimeFor`/`?? mainRuntime`) is the same
      // resolution `sendTerminalFrame` itself uses for this id, so a hub
      // `TerminalAddress` and the legacy stream's rewritten checkout can never
      // disagree about which checkout owns this terminal.
      onRunStarted: (id, runId, source) => {
        const { runtime, externalId } = terminalOwner(id);
        // Before register: a restored screen is captured by register's own tick,
        // and that frame must already know where relative paths resolve. Links
        // are optional; a root that cannot be set must not fail the run.
        try { source.setLinkRoot(runtime.checkout.path); } catch { /* unlinked paths */ }
        frameHub.register({ projectId: project.id, checkoutId: runtime.checkout.id, terminalId: externalId }, source, runId);
      },
      // The graceful close, available only where the emulator outlives the PTY
      // (see the callback's own doc): the hub settles the final screen, sends
      // what is left, and ends each viewer with the exit code. Every other exit
      // reaches `onRunEnded` below with the screen already disposed, where
      // `remove` announces the same ENDED without a final flush. Caught rather
      // than voided: an unhandled rejection here reaches `index.ts`'s
      // `unhandledRejection` hook, which takes the whole host down.
      onRunExited: (id, runId, exitCode) => {
        clipboardRouter.dropRun(runId);
        const { runtime, externalId } = terminalOwner(id);
        return frameHub
          .finish({ projectId: project.id, checkoutId: runtime.checkout.id, terminalId: externalId }, runId, exitCode)
          .catch((error) => log.warn("terminal %s: settling run %s for its viewers failed: %s", id, runId, error));
      },
      onRunEnded: (id, runId, exitCode) => {
        clipboardRouter.dropRun(runId);
        const { runtime, externalId } = terminalOwner(id);
        // Each retired attachment releases its own mode-exclusivity mark
        // through `TerminalViewerTransport.retired`.
        frameHub.releaseFinished({ projectId: project.id, checkoutId: runtime.checkout.id, terminalId: externalId }, runId, exitCode);
      },
      // A notification (osc9/osc777) means the session did something worth
      // surfacing — float it up the drawer. No-ops for non-session terminals.
      onTerminalNotification: (id) => sessions?.touch(id),
      onTerminalProgramStatus: (id, status) => handleProgramStatus(id, status),
      // OSC 0/2 terminal title → auto-name policy. Translate an agent's raw OSC
      // title to a usable session name: most agents publish a good name (claude →
      // "Claude Code", cursor → "Cursor Agent"), but antigravity's agy publishes
      // its executable path — we substitute the display name until the plugin hook
      // supplies the real conversation title.
      onTerminalTitle: (id, title) => {
        // Every title on a live setup transcript is a step marker, so it goes to
        // the runner and NOWHERE else — the namer would otherwise read setup
        // progress as the session's conversation name.
        if (setupRunner.handleTitle(id, title)) return;
        // A non-session PTY (a config `terminals:` slot) is attributable to no
        // agent, so its raw title passes through untouched.
        const session = sessions?.get(id);
        if (!session) {
          namer?.onOscTitle(id, title);
          return;
        }
        // agentKeyFor, not the wire `tool`: the latter is undefined for a
        // default-spec (antgrid.yaml) session, which would read agy's exe-path
        // OSC title as a usable name (undefined tool ⇒ not oscTitleUnusable) and
        // let the terminal clobber the hook-resolved title.
        const tool = agentKeyFor(id);
        // oscTitleForNaming maps agy's exe-path title to the "Antigravity"
        // placeholder. That placeholder may only label a still-default slot: on
        // resume the good persisted name is already set, but the OSC title fires
        // before the hook/watcher re-resolve, so applying it would clobber the
        // name back to "Antigravity" and persist it.
        if (isOscTitleUnusable(tool) && !isDefaultSessionName(session.name)) return;
        namer?.onOscTitle(id, oscTitleForNaming(tool, title));
      },
    }, connState, () => apiServer?.port ?? null, project.id);

    // One update-checker per tool for this project, built straight from the spec
    // table so a new tool needs only an `update` field in agents/registry.ts —
    // not a bespoke checker wired here. Each shares a latest-version cache across the project's
    // sessions of that tool (concurrent starts collapse onto one npm fetch).
    // Advisory-only signal; every checker swallows its own errors.
    const updateCheckers = new Map(
      Object.values(TOOL_UPDATE_SPECS).map((spec) => [spec.tool, createToolUpdateChecker(spec)]),
    );
    // Fire-and-forget "a newer <tool> exists" nudge for one session's start.
    // Never blocks or fails session start. No-op for a tool with no spec.
    const emitUpdateCheck = (tool: string, sessionId: string, send: (m: AbMessage) => void) => {
      void updateCheckers.get(tool)?.().then((upd) => {
        if (upd) send(createMessage("agent:updateAvailable", {
          tool, installed: upd.installed, latest: upd.latest, sessionId,
        }));
      });
    };

    // StructuredAgentManager is constructed BEFORE `sessions` so the chat
    // bridges below can reference it directly. Its factory depends only on
    // project/config/spawnCodex/spawnOpencode, not on `sessions`; the one back-
    // reference (onAgentSession → sessions) is a closure that resolves at call
    // time, after `sessions` is assigned. Both stay hoisted `let` bindings.
    //
    // Structured drivers emit turn frames in-process, so tap the outbound
    // funnel instead of relying on injected hooks. The PTY path keeps its hook
    // POSTs; onHandlerEvent drops hook events for chat slots so claude/codex
    // chat spawns (which reuse the terminal-mode plugin) don't fire every
    // turn_end twice.
    const observeChatFrame = (msg: AbMessage) => {
      // Every stop reason, cancelled included: what matters here is that the
      // agent may have committed.
      if (msg.type === "agent:turn-end") scheduleGitRefresh(terminalOwner(msg.sessionId).runtime);
    };
    // The Lead's view of the same funnel. It only reads frames, and the frame is
    // always forwarded afterwards, so what the app sees is the same with the lead off.
    const observeChatFrameForLead = (msg: AbMessage) => {
      if (!lead) return;
      switch (msg.type) {
        case "agent:turn-end": {
          workerPromptOptions.delete(msg.sessionId);
          if (!lead.isLeadOwned(msg.sessionId)) {
            // The Lead's own turn end, ahead of the forward: forwarding releases the outbox.
            if (lead.isCurrentLeadRow(msg.sessionId)) {
              lead.onLeadTurnEnding(msg.sessionId, {
                stopReason: msg.stopReason,
                ...(msg.error ? { error: msg.error } : {}),
                at: Date.now(),
              });
            }
            return;
          }
          const sessionId = msg.sessionId;
          const info = {
            stopReason: msg.stopReason,
            ...(msg.error ? { error: msg.error } : {}),
            at: Date.now(),
            ...(backgroundWaits.onTurnEnd(sessionId) ? { awaitingBackground: true } : {}),
          };
          // Now, before the frame is forwarded: forwarding it can release the outbox.
          lead.onWorkerTurnEnding(sessionId, info);
          // The report is read after the turn closes, so the service is told once it has the text.
          void (async () => {
            let reportTail = "";
            try {
              // An errored turn wrote no report; the last assistant text belongs to an earlier turn.
              if (info.stopReason !== "error") {
                const worker = lead.state().workers.find((w) => w.sessionId === sessionId);
                reportTail = lastAssistantReport(
                  (await structured?.getTranscriptSnapshot(sessionId)) ?? [],
                  worker && isHandedOver(worker) ? worker.startedAt : undefined,
                );
              }
            } catch (err) {
              log.warn({ component: "lead", errorName: errorName(err) }, "lead_report_unreadable");
            }
            lead.onWorkerTurnEnd(sessionId, { ...info, reportTail });
          })();
          return;
        }
        case "agent:background-tasks":
          if (lead.isLeadOwned(msg.sessionId)) backgroundWaits.onTasks(msg.sessionId, msg.tasks.map((t) => t.taskId));
          return;
        case "agent:item-added":
        case "agent:item-updated":
        case "agent:item-delta":
          if (lead.isLeadOwned(msg.sessionId)) {
            lead.onWorkerItem(msg.sessionId, Date.now());
            if (msg.type !== "agent:item-delta" && msg.item.kind === "plan" && msg.item.entries) {
              lead.onWorkerPlan(msg.sessionId, msg.item.entries, Date.now());
            }
          } else if (msg.type !== "agent:item-delta" && msg.item.kind === "compaction" && lead.isCurrentLeadRow(msg.sessionId)) {
            lead.onLeadCompacted(msg.sessionId);
          }
          return;
        case "agent:permission-request": {
          if (lead.isCurrentLeadRow(msg.sessionId)) {
            lead.onLeadPermissionRequest(msg.sessionId, permissionInfoFrom(msg));
            return;
          }
          if (!lead.isLeadOwned(msg.sessionId)) return;
          const info = permissionInfoFrom(msg);
          const open = workerPromptOptions.get(msg.sessionId) ?? new Map();
          open.set(msg.permissionId, info.options);
          workerPromptOptions.set(msg.sessionId, open);
          lead.onWorkerPermissionRequest(msg.sessionId, info);
          return;
        }
        case "agent:question": {
          if (!lead.isLeadOwned(msg.sessionId)) return;
          const runId = sessions?.hookRunId(msg.sessionId);
          lead.onWorkerQuestion(msg.sessionId, {
            questionId: msg.questionId,
            ...(msg.itemId !== undefined ? { itemId: msg.itemId } : {}),
            kind: msg.kind,
            prompt: msg.prompt,
            ...(msg.isSecret !== undefined ? { isSecret: msg.isSecret } : {}),
            ...(msg.options ? { options: msg.options } : {}),
            ...(runId !== undefined ? { runId } : {}),
          });
          return;
        }
        case "agent:request-retracted":
          // The Lead's own request is a card like a worker's, so the same retraction withdraws it.
          if (!lead.isLeadOwned(msg.sessionId) && !(msg.permissionId && lead.isCurrentLeadRow(msg.sessionId))) return;
          if (msg.permissionId) {
            workerPromptOptions.get(msg.sessionId)?.delete(msg.permissionId);
            lead.onWorkerRequestRetracted(msg.sessionId, msg.permissionId);
          } else if (msg.questionId) {
            lead.onWorkerQuestionRetracted(msg.sessionId, msg.questionId);
          }
          return;
      }
    };
    structured = new StructuredAgentManager({
      sendMessage: (msg) => {
        if ("sessionId" in msg && typeof msg.sessionId === "string") {
          const state = msg.type === "agent:turn-start" ? "running"
            : msg.type === "agent:permission-request" || msg.type === "agent:question" ? "needs-input"
            : msg.type === "agent:request-retracted" ? "running"
            : msg.type === "agent:turn-end" ? msg.stopReason === "end_turn" ? "completed" : msg.stopReason === "cancelled" ? "interrupted" : "failed"
            : msg.type === "agent:error" ? "failed" : undefined;
          if (state) sessions?.observeScheduledSession(msg.sessionId, sessions.hookRunId(msg.sessionId), state,
            state === "failed" ? "Agent reported a turn failure" : state === "interrupted" ? "Agent turn was cancelled" : undefined);
        }
        observeChatFrame(msg);
        observeChatFrameForLead(msg);
        sendAb(msg);
      },
      dropSessionReplay: (sessionId) => dropSessionReplay(sessionId),
      onAgentSession: (sessionId, agentSessionId) => sessions?.setAgentSession(sessionId, agentSessionId),
      onSetConfig: (sessionId, key, value) => sessions?.setSessionConfig(sessionId, key, value),
      // The bridge hands every chat prompt to the driver itself, so a chat
      // session is named from its first message with no hook in the loop — the
      // only naming path an agent that ships neither hooks nor a title of its
      // own (opencode) has.
      onUserPrompt: (sessionId, text) => {
        const tool = chatTools.get(sessionId);
        if (!tool) return;
        maybeGenerateTitle(tool, { terminalId: sessionId, prompt: text })
          .catch((err) => log.error("Title generation failed: %s", err));
      },
      driverFactory: (sessionId, tool, send, _resumeId, approvalPolicy = "default", run) => {
        // Chat mode is gated on isChatCapableTool, which IS "the spec has a
        // driver" — so an unreachable tool here means the two disagreed.
        const driver = agentSpec(tool)?.driver;
        if (!driver) throw new Error(`tool "${tool}" has no chat driver`);
        // Recorded where the driver is built, so the prompt tap names a session
        // with the agent it is actually talking to: a SessionEntry carries
        // `tool` only when it overrode the project default.
        chatTools.set(sessionId, tool);
        const sessionCheckoutId = sessions?.get(sessionId)?.checkoutId ?? "main";
        const sessionRuntime = checkoutRuntimes.runtime(sessionCheckoutId) ?? mainRuntime;
        const hookRunId = sessions?.hookRunId(sessionId);
        const memoryForAgent = opts.memoryForAgent;
        let chatMemoryRegistered = false;
        const row = sessions?.get(sessionId);
        const isLeadSession = lead !== null && row !== undefined && isCurrentLead(row, lead.state());
        const isWorker = lead !== null && lead.isLeadOwned(sessionId);
        if (leadOwned(row ?? {}) && lead?.workerProfile(sessionId) === undefined) {
          throw new Error("An orchestrator-made agent has no recorded profile, so no driver is built for it.");
        }
        // Read once, so the launch's Memory server and the run id it needs agree.
        const leadMemoryCommand = isLeadSession ? memoryMcpCommandForLaunch() : undefined;
        const leadAugment = () => buildLeadSpawnAugment(lead!, sessionId, apiServer?.port ?? null, hookRunId, {
          memory: leadMemoryCommand !== undefined,
        });
        const scriptRole: ScriptedDriverRole | undefined = isLeadSession
          ? { kind: "lead", augment: leadAugment }
          : isWorker ? { kind: "worker", checkoutPath: sessionRuntime.checkout.path } : undefined;
        const scripted = scriptedLeadDriverFor(sessionId, send, evalLeadScriptPath(env), scriptRole);
        if (scripted) return scripted;
        return agentRuntime.createDriver(tool, {
          scope: run!.scope,
          sessionId,
          send,
          projectPath: sessionRuntime.checkout.path,
          projectId: project.id,
          approvalPolicy,
          chatAugment: isLeadSession
            ? leadAugment
            : () => {
                const aug = buildChatSpawnAugment(tool, sessionId, apiServer?.port ?? null, abDir, hookRunId, {
                  leadWorker: leadOwned(sessions?.get(sessionId) ?? {}),
                });
                chatMemoryRegistered = aug.memoryRegistered;
                if (hookRunId) sessions?.noteChatRunMemory(sessionId, hookRunId, aug.memoryWithheld);
                return aug;
              },
          // The Memory server's own instructions guide the lead, so no guidance is built for it here.
          ...(isLeadSession && lead
            ? {
                lead: {
                  instructions: leadInstructions(),
                  mcp: {
                    command: resolveMcpCommand(),
                    toolNames: LEAD_TOOL_SPECS.map((spec) => spec.name),
                    claudeConfigPath: join(abDir, "mcp", "claude-lead.json"),
                  },
                  ...(leadMemoryCommand ? { memory: { command: leadMemoryCommand } } : {}),
                  onReadOnlyViolation: (detail) => {
                    log.warn({ component: "lead", code: leadViolationCode(detail) }, "lead_read_only_violation");
                    lead.onLeadExited({ exitCode: null });
                  },
                },
              }
            : {}),
          ...(isWorker && lead ? { worker: lead.workerProfile(sessionId) } : {}),
          // Gated here, not in each driver, so no driver can offer guidance for
          // a server its launch was not handed.
          memoryGuidance: !isLeadSession && hookRunId && memoryForAgent
            ? async () => chatMemoryRegistered
              ? chatMemoryGuidance(memoryForAgent, () => resolveMemoryCaller(memoryCallerDeps, sessionId, hookRunId))
              : undefined
            : undefined,
          onAgentSession: run?.onAgentSession ?? ((agentSessionId) => sessions?.setAgentSession(sessionId, agentSessionId)),
          onLifecycle: (evt) => {
            if (run && !run.isCurrent()) return;
            const state = evt.event === "limit_hit" ? "needs-input" : evt.event === "limit_cleared" ? "running" : "failed";
            sessions?.observeScheduledSession(sessionId, hookRunId, state,
              state === "failed" ? "Agent reported a turn failure" : undefined);
          },
          onExited: (exit) => {
            if (run && !run.isCurrent()) return;
            onChatExited(sessionId, hookRunId, tool, exit);
          },
          emitUpdateCheck: () => emitUpdateCheck(tool, sessionId, send),
        });
      },
    });

    // SessionManager owns the persistent list of coding-agent sessions for this
    // project. PTY lifecycle is delegated to `manager` (TerminalManager); the
    // agent.tool config drives the spawn command for every session. A mode:'chat'
    // session bypasses the PTY and rides the chat bridges into `structured`.
    mainRuntime.started = true;
    await checkoutRuntimes.prepare(mainCheckout, config, agentSpecFromConfig(), mainRuntime);
    sessions = new SessionManager({
      agentRuntime,
      // Passed with the lead off too: a lead row that survives a flag flip must
      // not be startable as an ordinary session.
      startGuard: (e) => {
        if (isLeadRow(e) && !(lead?.isCurrentLeadRow(e.id) ?? false)) {
          return { code: "LEAD_ROW_LOCKED", message: "This is the orchestrator's own session." };
        }
        // Fail closed: a worker launched without its profile would run under the
        // user's own settings while taking instructions from the lead.
        if (leadOwned(e) && lead?.workerProfile(e.id) === undefined) {
          if (e.leadHandedOver && lead?.storeUnreadable) {
            return { code: "LEAD_STORE_UNREADABLE", message: "The orchestrator's data cannot be read, so this session cannot start." };
          }
          return { code: "LEAD_WORKER_GATED", message: "This agent's limits are not on record, so it cannot start." };
        }
        return null;
      },
      onScheduledObservation: (observation) => {
        for (const observer of scheduledObservers) {
          try { observer({ ...observation, projectId: project.id }); }
          catch { log.warn("Scheduled session observer failed for %s", observation.sessionId); }
        }
      },
      onAgentEvent: (sessionId, event) => {
        switch (event.type) {
          case "title": namer?.onStructuredTitle(sessionId, event.title, event.kind); break;
          case "turn-start": opts.onTurnStart?.(sessionId); break;
          case "notification":
            sendNotifying(agentNotification({ sessionId, projectId: project.id, notificationType: event.notificationType, message: event.message }));
            break;
        }
      },
      projectId: project.id,
      storeDir: abDir,
      projectPath: project.path,
      terminalManager: manager,
      agentSpec: agentSpecFromConfig(),
      worktreeSessionsSupported:
        opts.worktreeSessionsSupported ?? WORKTREE_SESSIONS_SUPPORTED,
      worktreeManager,
      isGitRepository,
      prepareCheckoutRuntime: async (checkout, prepareOpts) => {
        await prepareCheckoutRuntime(checkout, prepareOpts);
      },
      startDeferredServices,
      runCheckoutSetup: (checkout, sessionId, onProgress) => {
        const startedAt = Date.now();
        setupRunner.start(checkout, sessionId, (progress) => {
          // Before the report, and off the runner's own id rather than a
          // computed one: a checkout with no setup block never spawns a PTY,
          // and registering an id nothing runs under makes every delete warn.
          if (progress.terminalId) registerSetupTerminal(checkout.id, progress.terminalId);
          // Reported before the push so the entry it reads — the session title
          // included — is the one the session manager has just settled.
          onProgress(progress);
          notifySetupSettled(sessionId, progress, Date.now() - startedAt);
        });
      },
      cancelCheckoutSetup: (checkoutId) => setupRunner.cancel(checkoutId),
      checkoutSetupPolicy: (checkout) => {
        // A config that will not parse cannot say there is nothing to run, nor
        // that the agent may skip the wait: the doubt is reported as "declares"
        // so the user gets the banner, and as "afterSetup" regardless of the
        // schema default, so it does not also launch an agent into a tree
        // nothing can vouch for.
        try {
          const setup = setupRunner.resolveSetup(checkout);
          // An EMPTY `steps` list is a declaration of nothing, and the same
          // answer `begin()` gives it. The nudge writes exactly that block for
          // a project it cannot fingerprint (`buildStarterWorktreeSetup`), so
          // reading it as "declares" would defer services for a run that only
          // ever reports `done`, and stamp that durably.
          if (!setup || setup.steps.length === 0) {
            return { declares: false, startAgent: "afterSetup" as const };
          }
          return { declares: true, startAgent: setup.startAgent };
        } catch { return { declares: true, startAgent: "afterSetup" as const }; }
      },
      announceCheckoutRuntime: (checkoutId) => {
        const runtime = checkoutRuntimes.runtime(checkoutId);
        if (!runtime) return;
        // Forced, for the same reason as resyncState: an announce for an
        // already-warm runtime carries the state the app is waiting for and is
        // identical to what the replay cache holds.
        sendStatus(runtime, true);
        sendGitStatus(runtime, true);
        sendGitSyncState(runtime, runtime.cachedGitSync, undefined, true);
      },
      teardownCheckoutRuntime,
      resolveCheckout: async (checkoutId) => {
        const checkout = await checkoutRuntimes.resolve(checkoutId);
        if (checkout && checkoutId !== "main") await prepareCheckoutRuntime(checkout);
        return checkout;
      },
      knownAgentSpec: (checkoutId) => checkoutRuntimes.agentSpec(checkoutId),
      resolveAgentSpec: async (checkoutId) => {
        const known = checkoutRuntimes.agentSpec(checkoutId);
        if (known) return known;
        const checkout = await checkoutRuntimes.resolve(checkoutId);
        if (!checkout) return agentSpecFromConfig();
        const checkoutConfig = loadConfig(undefined, checkout.path);
        const spec = agentSpecForConfig(checkoutConfig);
        await prepareCheckoutRuntime(checkout);
        return spec;
      },
      sendMessage: (msg) => sendAb(msg as AbMessage),
      sessionWorkStatusFor: opts.sessionWorkStatusFor,
      onStartChat: async (opts) => {
        // startChat rejects on a non-chat-capable tool or a driver spawn/start
        // failure. Catch it — otherwise it's a silent unhandled rejection and the
        // app sees a chat session that never comes alive with no reason. Surface
        // it as agent:error so the transcript can show the failure.
        const runId = sessions?.hookRunId(opts.sessionId);
        try {
          if (!structured) throw new Error("Chat runtime is unavailable");
          // The same row can come back without its conversation, as when the user deleted it in the vendor's own store.
          if (opts.resumeId === undefined && lead?.isCurrentLeadRow(opts.sessionId)) lead.onLeadConversationStarted(opts.sessionId);
          const outcome = await structured.startChat({ ...opts, runId });
          if (outcome === "cancelled") throw new Error("Agent startup cancelled");
        } catch (err) {
          if (!sessions?.acceptsHookRun(opts.sessionId, runId)) return;
          sendAb(createMessage("agent:error", {
            sessionId: opts.sessionId,
            error: {
              category: "unknown",
              message: err instanceof Error ? err.message : String(err),
              retryable: false,
            },
          }));
          throw err;
        }
      },
      onStopChat: (id) => {
        // A chat slot has no PTY, so onTerminalExited never runs for it and
        // nothing else would ever release its buffered title — leaving the
        // stopped conversation's name, and its rank, to veto the next one.
        if (!sessions?.isFlipping(id)) { namer?.forget(id); forgetTitleAttempts(id); }
        chatTools.delete(id);
        // Returned, not discarded: it settles only once the driver's backend is
        // gone and has released the agent's process lock (codex's ~/.codex
        // sqlite), which anything restarting this slot has to wait out.
        return structured?.stopChat(id);
      },
    });
    // With the Lead off nobody would ever give these back, and they are the user's own sessions.
    if (!lead) sessions.releaseAllFromLead();

    // Policy unit that turns title signals (OSC-2 + injected hook/plugin POSTs)
    // into session names, honoring manual-rename precedence via applyAutoName.
    namer = new SessionNamer({
      applyAutoName: (id, name, rank) => sessions?.applyAutoName(id, name, rank),
    });

    titleObservers = Object.entries(AGENTS).flatMap(([tool, spec]) => {
      const observer = spec.observeTitles?.((conversationId, title, kind) => {
        const slot = sessions?.findSlotByAgentSession(conversationId);
        if (slot && agentKeyFor(slot) === tool) namer?.onStructuredTitle(slot, title, kind);
      });
      return observer ? [observer] : [];
    });

    let runningBefore: ReadonlyMap<string, boolean> = new Map();
    sessions.onChange(() => {
      if (!sessions) return;
      if (lead) {
        const { stopped, next } = runningTransitions(
          runningBefore,
          sessions.list(true).map((e) => ({ id: e.id, running: e.running === true })),
        );
        runningBefore = next;
        // A row that is running again is no longer waiting for its asked-for stop.
        for (const [id, running] of next) if (running) expectedStops.delete(id);
        for (const id of stopped) {
          // A restart or mode swap stops the old run on purpose.
          if (expectedStops.delete(id) || sessions.isFlipping(id)) {
            // The driver is disposed with its retractions muted, so whatever it
            // still asked would otherwise wait on a card nothing can answer.
            if (lead.isLeadOwned(id)) lead.onWorkerStopped(id);
            continue;
          }
          const exitCode = chatExits.get(id)?.exitCode ?? null;
          if (lead.isLeadOwned(id)) lead.onWorkerExited(id, { exitCode });
          else if (lead.isCurrentLeadRow(id)) lead.onLeadExited({ exitCode });
        }
      }
      sendAb(createMessage("session:updated", {
        sessions: sessions.list(true),
      }));
    });

    // Forward each session's raw PTY output to the port detector's URL observer.
    // The replay loop in onSessionCreated covers any sessions already in the map.
    manager.onSessionCreated((session) => {
      // Session PTYs run under their own id, so record ownership here — the
      // session entry is gone by the time a delete's trailing frames resolve.
      // A configured terminal is already recorded by internalTerminalId under
      // its namespaced id; re-stamping it would lose its external id.
      if (!terminalOwners.has(session.terminalId)) {
        terminalOwners.set(session.terminalId, {
          checkoutId: sessions?.get(session.terminalId)?.checkoutId ?? "main",
          externalId: session.terminalId,
        });
      }
      session.onOutput((chunk) => {
        terminalOwner(session.terminalId).runtime.portDetector?.observeOutput(
          session.terminalId,
          chunk,
        );
      });
    });

    // Clears the previous spawn's verdict; the first submit arms the new
    // deadline. Unconditional, or a no-probe respawn leaves the id stale.
    manager.onSessionCreated((session) => hookAliveProbe.reset(session.terminalId));

    // Same spec resolution the spawn used: checkoutRuntimes.prepare has cached
    // the checkout's spec by now, and main reads the project config.
    manager.onSessionCreated((session) => {
      const entry = sessions?.get(session.terminalId);
      if (!entry || !statusShadow) return;
      const spec = entry.checkoutId && entry.checkoutId !== "main" ? checkoutRuntimes.agentSpec(entry.checkoutId) : undefined;
      const agent = shadowAgent(entry.tool ?? (entry.command ? undefined : (spec ?? agentSpecFromConfig()).name));
      if (!agent) return;
      statusShadow.track(session.terminalId, agent, session);
      session.onTitleObserved((t) => statusShadow.title(session.terminalId, session, t));
    });

    // Forward URL detections to the app as port:detected messages.
    pd.onDetection((event) => {
      const declared = (config.ports ?? []).find((p) => p.port === event.port);
      if (declared?.onDetect === "ignore") return;
      sendAb(createMessage("port:detected", {
        port: event.port,
        url: event.url,
        scheme: event.scheme,
        source: event.source,
        sourceSessionId: event.sourceSessionId,
        attributes: {
          name: declared?.name,
          onDetect: declared?.onDetect ?? "notify",
        },
      }));
    });

    // Start services (respecting autoStart; manual-start ones stay listed in status)
    for (const s of getServices()) {
      if (s.autoStart === false) continue;
      spawnService({
        terminalId: s.name,
        name: s.name,
        command: s.command,
        args: s.args,
        cwd: s.workingDir ?? project.path,
        env: s.env,
        type: "service",
      });
    }

    if (!configWatchStarted) {
      configWatchStarted = true;
      configController.watch((result, diff) => {
        if (!result.ok) {
          if (result.missing) return;
          sendAb(createMessage("config:changed", {
            agentRestartRequired: false,
            invalid: true,
            error: result.error,
          }));
          return;
        }
        for (const name of diff.servicesRemoved) {
          manager?.kill(name);
        }
        for (const svc of diff.servicesAdded) {
          const def = result.config.services?.find((s) => s.name === svc.name);
          if (!def || !manager) continue;
          spawnService({
            terminalId: def.name,
            name: def.name,
            command: def.command,
            args: def.args,
            cwd: def.workingDir ?? project.path,
            env: def.env,
            type: "service",
          });
        }
        for (const svc of diff.servicesModified) {
          const def = result.config.services?.find((s) => s.name === svc.name);
          if (!def || !manager) continue;
          manager.kill(def.name);
          spawnService({
            terminalId: def.name,
            name: def.name,
            command: def.command,
            args: def.args,
            cwd: def.workingDir ?? project.path,
            env: def.env,
            type: "service",
          });
        }
        Object.assign(config, {
          ports: result.config.ports,
          commands: result.config.commands,
          agent: result.config.agent,
          services: result.config.services,
        });
        needsFirstRun = false;
        // Push the latest spec into SessionManager so the next `start()` (or
        // pending session that materializes) uses the new command/flags.
        const newSpec = buildAgentTerminalSpec();
        if (newSpec && sessions) {
          sessions.setAgentSpec({
            command: newSpec.command,
            name: newSpec.name,
            args: newSpec.args,
            workingDir: newSpec.workingDir,
          });
          // First-run mode may have left a placeholder "default" terminal alive;
          // kill it once the wizard provides an agent block to avoid a stale
          // placeholder terminal persisting in the workspace.
          if (manager?.has("default")) manager.kill("default");
        }
        // diff.agentRestartRequired: stop any running sessions so the next
        // start() uses the updated spec.
        if (diff.agentRestartRequired && sessions) {
          for (const s of sessions.list(false)) {
            if (s.running) sessions.stop(s.id);
          }
        }
        // Post-wizard auto-create removed: the app's New Session page owns first
        // session creation now (per-session agent selection). The wizard still
        // updates the default spec via setAgentSpec above.
        sendAb(createMessage("config:changed", {
          config: result.config,
          agentRestartRequired: diff.agentRestartRequired,
        }));
        sendStatus();
      });
    }

    // Send the initial status immediately with no git data — `git rev-parse`
    // and `git diff HEAD` can take 200–600ms on Windows with a cold FS cache,
    // and the App tolerates a missing `git` block (the branch chip just
    // lights up a tick later). Kick off the refresh in the background and
    // re-send when it lands.
    sendStatus();
    sendGitStatus();
    void startGitRuntime(mainRuntime).catch(() => {});

    const fw = new FileWatcher(
      project,
      (msg: AbMessage) => sendAb(msg),
      connState,
      () => scheduleGitRefresh(mainRuntime),
      () => [...attachedClients],
    );
    fileWatchers.set(project.id, fw);
    mainRuntime.fileWatcher = fw;
    uploadManager = new FileUploadManager({
      projectId: project.id,
      projectPath: project.path,
    });
    uploadManager.startSweeper();
    mainRuntime.uploadManager = uploadManager;
    await yieldToEventLoop();
    fw.startWatching();

    const mainSearcher = new FileSearcher(
      project.path,
      project.id,
      (msg) => sendFromRuntime(mainRuntime, msg),
      [abDir],
    );
    fileSearchers.set(project.id, mainSearcher);
    mainRuntime.fileSearcher = mainSearcher;
    mainRuntime.fileFinder = new FileFinder(
      project.path,
      project.id,
      (msg) => sendFromRuntime(mainRuntime, msg),
      [abDir],
      () => fw.currentSeq(),
    );
    // Last: recovery resumes workers, which needs the session manager, the API
    // port and the structured manager all in place.
    void lead?.start().catch((err) => log.error({ component: "lead", errorName: errorName(err) }, "lead_start_failed"));
  }

  // Emit current config validity as a config:read-result. Mirrors the
  // `config:read` request handler, and is also pushed on every connect (see
  // onHandshakeComplete): the file watcher fires only on a CHANGE, not on
  // connect, and the app's drawer config-error dot clears only on a config
  // frame — so without this a stale cached dot would persist after the YAML
  // was fixed while disconnected.
  function emitConfigState(runtime: CheckoutRuntime = mainRuntime) {
    const r = runtime.configController.read();
    if (r.ok) {
      sendFromRuntime(runtime, createMessage("config:read-result", { ok: true, config: r.config }));
    } else if (r.missing) {
      sendFromRuntime(runtime, createMessage("config:read-result", { ok: false }));
    } else {
      sendFromRuntime(runtime, createMessage("config:read-result", { ok: false, raw: r.raw, error: r.error }));
    }
  }

  function onHandshakeComplete() {
    log.info("app:ready / owner-connect — emitting hello and (re)syncing state");
    // Re-emit hello on every handshake; app-side notifiers are
    // latest-wins, so this is a no-op when unchanged and self-healing
    // otherwise.
    sendAb(buildAgentHello(config, VERSION));
    // Re-sync the config-error dot on every connect (see emitConfigState).
    emitConfigState();
    if (lead) leadStateEmitter?.schedule(() => lead.wire());
    // Sessions are no longer auto-created on connect; the app routes the user
    // to the New Session page when the list is empty so they pick an agent.
    // Existing sessions are still restored + listed by session:list.
    void setupServices().catch((err) => log.error("setupServices failed: %s", err));
  }

  /**
   * Which conversation a naming run is for.
   *
   * `agentSessionId` is the agent's own conversation id, and only the hook path
   * has one: a chat slot is named from the prompt the bridge itself delivered,
   * which can arrive before the driver has reported an id — and would then
   * CHANGE mid-session, spending a second attempt on a conversation already
   * named. Chat therefore keys on the slot, which is 1:1 with its conversation.
   */
  type TitleTarget = {
    terminalId: string;
    agentSessionId?: string;
    prompt?: string;
    transcriptPath?: string;
  };

  /**
   * Name the session ourselves, which is the ONLY thing that produces a real
   * title — no agent's own name is read (see ResolvedTitle).
   * Still gated, because it costs a model spawn: once per agent session, never
   * for a session the user already renamed, and only where the native read
   * turned up nothing better than the opening prompt.
   *
   * Fire-and-forget by design: /session-title is posted from a hook the agent is
   * blocking on, so the reply must not wait on the spawn.
   */
  async function maybeGenerateTitle(
    tool: string, target: TitleTarget, fallback?: string,
  ): Promise<void> {
    if (sessions && !sessions.isAutoNameable(target.terminalId)) return;
    // Keyed by SLOT, unlike everything below it. A mode flip keeps the session's
    // name and its rank (see the isFlipping exemptions) but re-keys the attempt,
    // because a terminal keys on the agent's session id and a chat slot on
    // itself — so the count alone would let the flipped session rename itself
    // from whatever the user typed next.
    if (namer?.hasFinalTitle(target.terminalId)) return;
    // The durable half of the same question, and the one that answers it after a
    // restart: the namer is empty by then, the attempt budget below is empty
    // too, and only the session row still knows its name is one we generated.
    // Without it every stop/start pays another model spawn and renames the
    // session from wherever the conversation had since drifted to.
    if (sessions?.hasFinalAutoTitle(target.terminalId)) return;

    const key = titleAttemptKey(target);
    // Tested twice, and the two tests answer different questions. This one is a
    // pure early-out: every turn of the session posts here, and without it each
    // one pays the transcript read below only to be refused after it. It claims
    // nothing, so it cannot burn an attempt.
    if (titleAttempts.refused(target.terminalId, key)) return;

    // Read the conversation BEFORE claiming the attempt. The budget is per
    // agent session, and the first post of a session arrives from SessionStart
    // — before the user has typed — so claiming first spent a Claude session's
    // whole budget on an empty transcript, and the turn that finally had
    // something to name from was refused.
    //
    // A post carrying `prompt` needs no read at all: the hook handed us the
    // message the user just submitted, which is both the context and the reason
    // this fires before the transcript has been written.
    //
    // Unless it is Antgrid's handoff prompt, which names no task: the read below
    // drops it too, and the row keeps its fork name until the agent has worked.
    const submitted = target.prompt ? authoredText(target.prompt)?.trim() : undefined;
    const context = submitted || await buildTitleContext({
      tool,
      transcriptPath: target.transcriptPath,
      agentSessionId: target.agentSessionId,
      fallbackContext: fallback,
    });
    if (!context) return;

    // Claimed BEFORE awaiting the spawn: two turns can end while the first is
    // still running, and both would otherwise pass the early-out above. The
    // transcript read already awaited, but this check-and-set does not, so only
    // one caller gets past it.
    if (!titleAttempts.begin(target.terminalId, key)) return;
    // Only the paths that reach a verdict overwrite this. Every other exit is a
    // title thrown away for reasons unrelated to generating it, which releases
    // the claim without spending the budget.
    let outcome: TitleOutcome = "abandoned";
    // Held out here so the record below can name the call the verdict belongs
    // to: the two exits after a successful spawn settle as `abandoned`, and
    // those are the calls that were paid for and their answer thrown away.
    let result: TitleGeneration | undefined;
    try {
      // No cwd: a naming spawn runs in a throwaway directory of its own
      // (headlessScratchCwd), never this session's checkout.
      result = await generateTitleFromContext(context, { tool, terminalId: target.terminalId });
      if (!result.ok) {
        outcome = result.reason;
        return;
      }
      // Re-check: the spawn takes tens of seconds, and the user may have renamed
      // the session in that window.
      if (sessions && !sessions.isAutoNameable(target.terminalId)) return;
      // …or started a NEW conversation in the same slot (`/clear`), whose own
      // title this would outrank at `self` and which carries a budget of its
      // own. The title describes the conversation it was generated from, not
      // the slot. Only answerable when we were naming a conversation the agent
      // had identified; see TitleTarget.
      const live = sessions?.get(target.terminalId)?.agentSessionId;
      if (target.agentSessionId && live && live !== target.agentSessionId) return;
      outcome = "named";
      log.info("generated a session title for %s (%s)", target.terminalId, tool);
      namer?.onStructuredTitle(target.terminalId, result.title, "self");
    } finally {
      titleAttempts.settle(target.terminalId, key, outcome);
      // After the settle and inside a catch of its own: that call decides
      // whether this session may ever be named again, and an observer must
      // never be what breaks it. `abandoned` is recorded like any other verdict
      // — it is the one outcome nothing else counts, and the only place the
      // spawn's own records can be told a paid-for answer was discarded.
      try {
        if (result) modelwatch.record({
          callId: result.callId, phase: "outcome", purpose: "title", attempt: 1,
          requestedTool: tool, actualTool: result.actualTool, reach: result.reach,
          terminalId: target.terminalId, outcome,
        });
      } catch { /* an observer must never fail a naming run */ }
    }
  }

  // Start local API server for MCP/hook integration (works in both modes)
  apiServer = startApiServer({
    acceptsHookRun: (terminalId, runId) => {
      if (!terminalId) return true;
      const accepted = sessions?.acceptsHookRun(terminalId, runId) ?? true;
      if (!accepted && runId === undefined) {
        manager?.enableHookFallback(terminalId);
        sessions?.invalidateHookObservation(terminalId);
        opts.onHookChannelLost?.(terminalId);
      }
      return accepted;
    },
    // Bounded, so an agent that changed its clock's unit could never have every
    // alert taken for an old one.
    answeredSince: (terminalId, raisedAt) => {
      const state = agentPromptStates.get(terminalId);
      return state !== undefined && !state.blocked
        && raisedAt > Date.now() - 60_000 && state.endedAt > raisedAt;
    },
    manager: () => manager,
    config: () => config,
    project: () => project,
    // Checkout-scoped routing for the loopback callers: the MCP server names
    // the slot it was spawned in, and `terminalOwner` is the same lookup the
    // message plane routes terminal frames by, so a tool call resolves against
    // the session's own tree rather than main's.
    checkoutFor: (terminalId) => {
      const runtime = terminalId ? terminalOwner(terminalId).runtime : mainRuntime;
      return { id: runtime.checkout.id, path: runtime.checkout.path, config: runtime.config };
    },
    sendAb: (msg) => sendNotifying(msg),
    sessionName: (terminalId) => sessions?.get(terminalId)?.name,
    sessionBus: sessionBusApi,
    ...(lead
      ? {
          lead: (call: { terminalId?: string; secret?: unknown; name: unknown; args: unknown; callId?: string }) =>
            lead.tool(
              { terminalId: call.terminalId, secret: typeof call.secret === "string" ? call.secret : undefined },
              call.name,
              call.args,
              call.callId ? { callId: call.callId } : undefined,
            ),
        }
      : {}),
    leadOwned: (id) => leadOwned(sessions?.get(id) ?? {}),
    leadRow: (id) => isLeadRow(sessions?.get(id) ?? {}),
    isLiveRun: (id, runId) => sessions?.isLiveRun(id, runId) ?? false,
    memory: async ({ terminalId, runId, request }) => {
      const caller = () => resolveMemoryCaller(memoryCallerDeps, terminalId, runId);
      caller();
      if (!opts.memoryForAgent) throw new MemoryError("UNAVAILABLE", "Memory is unavailable in this process.");
      return opts.memoryForAgent(caller, request);
    },
    scheduler: async ({ terminalId, runId, method, params }) => {
      if (!opts.schedulerForAgent) {
        throw new SchedulerRefusal("SCHEDULER_UNAVAILABLE", "The scheduler is not available in this process.");
      }
      const caller = resolveSchedulerCaller({
        ...sessionCallerDeps,
        launchedBySchedule: (id) => sessions?.launchedBySchedule(id) ?? false,
        registryAgent: (name) => agentSpec(name),
      }, terminalId, runId);
      return opts.schedulerForAgent(caller, method, params);
    },
    onHandlerEvent: (body) => {
      // What the agent is DISPLAYING is settled ahead of the chat guard, because
      // it is a fact about the agent's own screen rather than about supervision:
      // a chat spawn runs the very same hooks (buildChatSpawnAugment reuses the
      // terminal injection) and the api-server reads this latch for every slot,
      // so leaving it unpopulated there costs exactly the duplicate "Permission
      // needed" it exists to drop.
      if (body.event === "question") {
        openAgentPrompts.open(body.terminalId, body.promptId, body.promptTool);
        statusShadow?.observe(body.terminalId, { kind: "ask-open" });
      } else if (body.event === "prompt_answered") {
        openAgentPrompts.close(body.terminalId, body.promptId);
        statusShadow?.observe(body.terminalId, { kind: "ask-answered" });
      } else if (body.event === "turn_end" || body.event === "turn_failed" || body.event === "turn_interrupted") {
        // An agent's turn is when its commits and stages land, and those touch
        // only the git dir. The git-dir watcher should already have seen them;
        // this is the backstop that costs nothing when nobody is looking.
        scheduleGitRefresh(terminalOwner(body.terminalId).runtime);
        // A prompt cannot outlive its turn, which is the same rule work-status's
        // closeTurn already applies. A question the user escaped out of reports
        // no completion hook at all; `turn_interrupted` here and the transcript
        // check (endInterruptedTurn) are what clear one. Kept ahead of the
        // chat guard for the reason above.
        openAgentPrompts.clear(body.terminalId);
        statusShadow?.observe(body.terminalId, { kind: "turn-end" });
      }
      // Chat slots are fed by the in-process driver tap (observeChatFrame);
      // the reused title plugin's hooks still POST here for claude/codex chat
      // spawns — drop those or every turn_end fires twice.
      if (sessions?.get(body.terminalId)?.mode === "chat") return;
      // Backstop for the /session-title pipeline's setAgentSession, which
      // withholds the path when it refuses the accompanying agent-session id
      // (an ephemeral helper thread — see setAgentSession's doc): the
      // transcript-interrupt confirmation only needs a file to read, not a
      // matched conversation identity, so a session with no path yet takes
      // whatever a hook reports here instead of never arming at all.
      if (body.transcriptPath) sessions?.noteTranscriptPath(body.terminalId, body.transcriptPath);
      const scheduledState = body.event === "turn_end" ? "completed"
        : body.event === "turn_failed" ? "failed"
        : body.event === "turn_interrupted" ? "interrupted"
        : body.event === "question" || body.event === "awaiting_input" || body.event === "limit_hit" ? "needs-input"
        : body.event === "prompt_answered" || body.event === "limit_cleared" ? "running" : undefined;
      if (scheduledState) sessions?.observeScheduledSession(body.terminalId, body.runId, scheduledState,
        scheduledState === "failed" ? "Agent reported a turn failure"
          : scheduledState === "interrupted" ? "Agent turn was cancelled" : undefined);
      // The work reduction's SECOND closer: codex fires this and its Stop hook
      // independently. `turn_end` alone, never `turn_failed` — that is claude
      // a failed turn already reports itself through its own notification.
      if (body.event === "turn_end") {
        // Ahead of the turn end, which leaves notifications alone on purpose. A
        // background agent's prompt can outlive the main agent's turn.
        if (body.closesPrompts && !agentPromptStates.get(body.terminalId)?.blocked) opts.onUserReply?.(body.terminalId, { submitted: false, typed: false });
        opts.onHookTurnEnd?.(body.terminalId);
      }
      if (body.event === "turn_interrupted") {
        endInterruptedTurn(body.terminalId);
        return;
      }
      // A prompt that is over closes the block its question opened.
      if (body.event === "prompt_answered") {
        // The block the `question` notification recorded is gone, and this is the
        // only thing that ever says so: a terminal-mode session's next signal is
        // its Stop hook, minutes of real work later, so without this the dot
        // reads "needs you" for the rest of the turn. Reported as a reply rather
        // than through `onAnswer`, which would also OPEN a turn — and an
        // interrupted question fires no Stop hook to close one again.
        opts.onUserReply?.(body.terminalId, { submitted: false, typed: false });
        return;
      }
    },
    onSessionTitle: async (body) => {
      // A hook installed machine-wide (Kimi's SessionStart) also fires for an
      // agent that another agent's shell tool runs inside this PTY, carrying the
      // slot's inherited ids. That conversation is not the slot's: its id would
      // be resumed on the next Start and its prompt would name the slot.
      const runAgent = body.runId ? sessions?.liveRunAgent(body.terminalId, body.runId) : undefined;
      if (body.agent && runAgent && agentSpec(runAgent) && BY_HOOK_NAME[body.agent] !== runAgent) return;
      // Persist the agent's native resume id for this slot every turn
      // (overwrite-latest), independent of title resolution. terminalId is the
      // slot id (stamped as ANTGRID_TERMINAL_ID at spawn).
      // True only when the manager REFUSED this id — an ephemeral thread the
      // agent's own store disowns. The slot still holds a different
      // conversation, so nothing below may name it after the id in this post.
      // An UNKNOWN slot is not a refusal: a service PTY never had an identity.
      let idRefused = false;
      if (!body.titleOnly && sessions) {
        const slot = sessions.get(body.terminalId);
        const prevAgentSession = slot?.agentSessionId;
        idRefused = slot !== undefined
          && !sessions.setAgentSession(body.terminalId, body.sessionId, body.transcriptPath);
        // A new conversation under a STILL-LIVE PTY (`/clear`, `/new`) reaches
        // no exit path, so this is the only place the previous conversation's
        // title rank can be released. Left latched, it vetoes every
        // first-message title the new conversation resolves.
        if (!idRefused && prevAgentSession && prevAgentSession !== body.sessionId) {
          namer?.forgetStructuredTitle(body.terminalId);
        }
      }
      // Chat slots are named from the in-process prompt tap (onUserPrompt): the
      // bridge delivers every chat prompt itself, so it sees the first message
      // before the agent does and needs no hook to carry it. The reused title
      // plugin's hooks still POST here for claude/codex chat spawns — they keep
      // the resume id above current, but must never start a second naming spawn
      // (same reason onHandlerEvent drops chat-mode posts).
      const hookTool = body.agent ? BY_HOOK_NAME[body.agent] : undefined;
      const chatSlot = sessions?.get(body.terminalId)?.mode === "chat";
      const nameFromHook = (fallback?: string) => {
        if (!hookTool || !body.sessionId || chatSlot || idRefused) return;
        maybeGenerateTitle(hookTool, {
          terminalId: body.terminalId,
          agentSessionId: body.sessionId,
          prompt: body.prompt,
          transcriptPath: body.transcriptPath,
        }, fallback).catch((err) => log.error("Title generation failed: %s", err));
      };
      // A post carrying the submitted prompt is PRE-turn (Claude's
      // UserPromptSubmit). Naming starts here rather than at the turn-end post,
      // which on a real task is many minutes later — and the prompt text is the
      // whole context, so nothing on disk is read. Nothing else on this path
      // applies: no title has been written for a turn that has not run.
      //
      // Trimmed, matching the test maybeGenerateTitle applies to it: a
      // whitespace-only submission is not context, and taking this branch for
      // one would name nothing AND skip the native read it displaced.
      if (body.prompt?.trim()) {
        nameFromHook();
        return;
      }
      // opencode's plugin still posts its server-generated conversation name
      // inline; the schema declares no field for it, so it is stripped rather
      // than applied — we name sessions ourselves (see ResolvedTitle), and an
      // older installed plugin must keep parsing.
      //
      // Claude/Codex/Copilot/Antigravity post only correlation ids, so the
      // manual-rename-or-opening-prompt read comes off their on-disk session
      // files (async, off the event loop). resolveStructuredTitle swallows its
      // own errors, so the unawaited promise can't reject.
      const resolved = await resolveStructuredTitle(body.agent, {
        sessionId: body.sessionId,
        transcriptPath: body.transcriptPath,
      });
      if (sessions?.acceptsHookRun(body.terminalId, body.runId) === false) return;
      // Apply the native read first either way: a first-message title beats
      // "Session 3" while generation is in flight, and it is what we keep if
      // generation fails. Pass the kind through — the first-message signal
      // repeats the same opening prompt on every turn of the session, and only
      // the rank stops it overwriting the generated name (see TitleRank).
      if (resolved) namer?.onStructuredTitle(body.terminalId, resolved.title, resolved.kind);
      if (!resolved || resolved.kind === "first-message") nameFromHook(resolved?.title);
    },
    onHookAlive: (terminalId) => {
      hookAliveProbe.pinged(terminalId);
      manager?.confirmHookAlive(terminalId);
      // A ping is proof, so it undoes the guess — nothing else reconsiders one.
      sessions?.restoreHookObservation(terminalId);
      opts.onHookChannelRestored?.(terminalId);
    },
    onTurnStart: (terminalId) => {
      if (terminalId) openAgentPrompts.clear(terminalId);
      if (terminalId) sessions?.observeScheduledSession(terminalId, sessions.hookRunId(terminalId), "running");
      opts.onTurnStart?.(terminalId);
    },
    // Deliberately does not touch openAgentPrompts: a sibling tool completing
    // must not clear a pending AskUserQuestion's open-prompt latch the way a
    // real new turn does above.
    onTurnActivity: (terminalId) => {
      opts.onTurnActivity?.(terminalId);
    },
    isStaleIdleNudge: (terminalId) => opts.isStaleIdleNudge?.(terminalId) ?? false,
    absorbIdleNudge: (terminalId) => {
      // A keystroke through a held AskUserQuestion has already cleared the work
      // reduction's record of that block.
      if (openAgentPrompts.hasAny(terminalId)) return false;
      const absorbed = opts.absorbIdleNudge?.(terminalId) ?? false;
      if (absorbed) statusShadow?.observe(terminalId, { kind: "at-prompt" });
      return absorbed;
    },
    hasOpenAgentPrompt: (terminalId, promptTool) => openAgentPrompts.has(terminalId, promptTool),
    claimUnnamedPromptFollowUp: (terminalId, channel) => openAgentPrompts.claimUnnamedFollowUp(terminalId, channel),
  });

  const TranscriptSnapshotParams = z.object({
    sessionId: z.string(),
    limitTurns: z.number().int().min(1).max(200).optional(),
    beforeTurnId: z.string().min(1).max(200).optional(),
  }).refine((p) => p.beforeTurnId === undefined || p.limitTurns !== undefined, {
    message: "beforeTurnId requires limitTurns",
  });

  type TranscriptRead = { liveBefore: string | null | undefined; frames: AbMessage[] };
  /** One driver read per session at a time: a client that hydrates on every
   *  reconnect can otherwise stack full transcript re-derivations behind each
   *  other. Joiners share the leader's `liveBefore` as well as its frames,
   *  because the liveBefore-then-read order below has to hold for whatever
   *  frames a request is answered with. The shared array is never mutated. */
  const transcriptReads = new Map<string, Promise<TranscriptRead>>();

  function readTranscript(sessionId: string): Promise<TranscriptRead> {
    const pending = transcriptReads.get(sessionId);
    if (pending) return pending;
    const read = (async (): Promise<TranscriptRead> => {
      // Read before the snapshot, not after: a turn that ends during the read
      // is then still reported live, so the client keeps the open turn its own
      // turn-end will close, instead of dropping content the read may have
      // missed.
      const liveBefore = structured?.liveTurnId(sessionId);
      const frames = (await structured?.getTranscriptSnapshot(sessionId)) ?? [];
      return { liveBefore, frames };
    })();
    transcriptReads.set(sessionId, read);
    // Not a `finally` inside the read: a synchronous throw would run it before
    // the entry exists, and leave a rejected read cached for good.
    const forget = () => {
      if (transcriptReads.get(sessionId) === read) transcriptReads.delete(sessionId);
    };
    read.then(forget, forget);
    return read;
  }

  // Intercepted before the generic dispatchRpc registry — like sessions.list/
  // sessions.delete's own special-casing — because it needs `structured`
  // (StructuredAgentManager) in closure scope, which rpc/methods.ts's registry
  // doesn't have access to. Authorization is `runRpcRequest`'s, as for every
  // other request; no separate authz here.
  async function handleTranscriptSnapshotRequest(msg: RpcRequest): Promise<AbMessage> {
    const parsed = TranscriptSnapshotParams.safeParse(msg.params ?? {});
    if (!parsed.success) {
      return createMessage("response", {
        requestId: msg.requestId,
        ok: false,
        error: {
          code: "E_BAD_PARAMS",
          message: parsed.error.issues.map((i) => `${i.path.join(".") || "(root)"}: ${i.message}`).join("; "),
        },
      });
    }
    const { sessionId, limitTurns, beforeTurnId } = parsed.data;
    const shared = await readTranscript(sessionId);
    const page = pageTranscriptFrames(shared.frames, { limitTurns, beforeTurnId });
    if (!page.ok) {
      return createMessage("response", {
        requestId: msg.requestId,
        ok: false,
        error: { code: "E_STALE_CURSOR", message: `no turn ${beforeTurnId} in the current transcript` },
      });
    }
    const tool = agentKeyFor(sessionId);
    const lastUpdate = tool === undefined ? undefined : lastUpdateResults.get(tool);
    const update = {
      running: tool !== undefined && (updatingTools.get(tool) ?? 0) > 0,
      ...(lastUpdate ? { result: lastUpdate } : {}),
    };
    const paging = {
      hasEarlier: page.hasEarlier,
      ...(page.oldestTurnId === undefined ? {} : { oldestTurnId: page.oldestTurnId }),
    };
    // An earlier page carries none of the tail, so the tail's live turn and
    // open prompts do not belong on it.
    if (beforeTurnId !== undefined) {
      return createMessage("response", {
        requestId: msg.requestId,
        ok: true,
        result: { frames: page.frames, ...paging, update },
      });
    }
    // A turn that STARTS during the read is re-read after it: reporting idle
    // would close the turn the client just received.
    const activeTurnId = shared.liveBefore ?? structured?.liveTurnId(sessionId);
    // Read after the await: a prompt answered or raised during the read must be
    // reported as it now stands, since the client replaces its cards with this.
    const live = structured?.liveFrames(sessionId);
    return createMessage("response", {
      requestId: msg.requestId,
      ok: true,
      result: {
        frames: page.frames,
        ...paging,
        ...(activeTurnId === undefined ? {} : { activeTurnId }),
        ...(live === undefined ? {} : { live }),
        update,
      },
    });
  }

  /** The bus `attachTransport` last wired, which `state.snapshot` reads. Null
   *  until then, and an rpc stream that opens before it is left unanswered. */
  let rpcBus: MessageBus | null = null;

  /** Answers one `request`, from the project stream or from its own `rpc`
   *  stream. Null means send nothing: the asker lost its authorization while
   *  the handler ran, or the answer is past the `deadlineMs` the asker gave,
   *  so it has stopped waiting and the bytes would only crowd live traffic.
   *  Never rejects.
   *
   *  `ownStream` drops the client-generation half of the recheck. That
   *  generation is bumped whenever the asker's project stream closes, which
   *  the app does on purpose to recover a stalled stream; an `rpc` stream
   *  outlives that, so tying it to the generation would throw away exactly
   *  the heavy reads it exists to carry. The stream registry's `unbound`
   *  (peer session gone) and `mayDeliverTo` stand in for it there. */
  function runRpcRequest(msg: RpcRequest, source: InboundSource, peerId: string | undefined, ownStream = false): Promise<AbMessage | null> {
    return answerRpcRequest(msg, source, peerId, ownStream).catch((err) => {
      log.warn("Request %s failed before it was answered: %s", msg.method, err);
      return null;
    });
  }

  async function answerRpcRequest(msg: RpcRequest, source: InboundSource, peerId: string | undefined, ownStream: boolean): Promise<AbMessage | null> {
    const bus = rpcBus;
    if (!bus) return null;
    const client = clientKeyOf(source, peerId);
    const generation = clientGenerations.get(client) ?? 0;
    const stillAuthorized = () =>
      (ownStream || (clientGenerations.get(client) ?? 0) === generation) &&
      remoteFrameAllowed(source);
    if (!stillAuthorized()) {
      log.warn(
        "Dropping inbound %s: mobile access is disabled (project %s)",
        msg.type,
        project.id,
      );
      return null;
    }
    if (msg.method === "state.snapshot" && snapshotAsksFor(msg.params, ["agent:status"])) {
      // The snapshot is the app's PULL, and for a relay app it is the only
      // thing its per-checkout terminal tabs are ever built from:
      // `terminal:started` is not a replay type, and a stream attach runs
      // no `resyncState` — only a loopback owner connect does. Nothing
      // else republishes a checkout's status when a PTY spawns, so the
      // cache `dispatchRpc` is about to read can be arbitrarily old, and
      // replaying a terminal-less status DELETES the tabs the app has.
      // Recomputing here is what makes the answer no older than the pull.
      // Same failure, same fix, as the machine control plane's own
      // `state.snapshot` intercept (`host-server.ts`); an unchanged
      // payload is a cheap no-op, since the bus dedups on it. Skipped for
      // a pull that could not carry the status anyway — nothing there to
      // keep fresh.
      for (const runtime of checkoutRuntimes.values()) {
        if (runtime.disposed) continue;
        sendStatus(runtime);
      }
    }
    const deadlineMs = readRpcDeadlineMs(msg);
    const deadlineAt = deadlineMs === undefined ? undefined : Date.now() + deadlineMs;
    let res: AbMessage;
    try {
      res = msg.method === "session.transcriptSnapshot"
        ? await handleTranscriptSnapshotRequest(msg)
        : await dispatchRpc(bus, msg);
    } catch (err) {
      res = createMessage("response", {
        requestId: msg.requestId,
        ok: false,
        error: { code: "E_HANDLER", message: err instanceof Error ? err.message : String(err) },
      });
    }
    if (!stillAuthorized()) return null;
    if (deadlineAt !== undefined && Date.now() > deadlineAt) {
      log.debug("skipping %s answer past its deadline", msg.method);
      return null;
    }
    return res;
  }

  const rpcStreams: RpcStreamServer = {
    handle: (peerId, request) => runRpcRequest(request, "relay", peerId, true),
  };

  function attachTransport(bus: MessageBus) {
    rpcBus = bus;
    sendAb = (m) => bus.publish(m, "control");
    republishAb = (m) => bus.republish(m, "control");
    sendAbTo = (m, only) => bus.publishOnly(m, "control", only === "loopback" ? "loopback" : "relay", only === "loopback" || only === "relay" ? undefined : only);
    sendTerminalTo = (m, only, signal) => bus.deliverTo(m,
      PREVIEW_CHANNEL_MESSAGE_TYPES.has(m.type) ? "preview" : "control", only === "loopback" ? "loopback" : "relay", signal, only === "loopback" || only === "relay" ? undefined : only);
    sendPreviewAbTo = (m, only) => bus.publishOnly(m, "preview", only === "loopback" ? "loopback" : "relay", only === "loopback" || only === "relay" ? undefined : only);
    dropSessionReplay = (sessionId) => bus.dropSessionReplay(sessionId);
    dropCheckoutReplay = (checkoutId) => bus.dropCheckoutReplay(checkoutId);
    bus.setInboundHandler((msg, channel, source, peerId) => {
      const client = clientKeyOf(source, peerId);
      const generation = clientGenerations.get(client) ?? 0;
      // An RPC response belongs to the one asker who sent the request, never
      // to every device attached to this project — a loopback asker gets it
      // on the loopback queue alone, and a remote asker gets it addressed to
      // just its own peer. A relay-origin frame with no `peerId` cannot be
      // addressed, so it is dropped rather than broadcast to every sibling.
      const answerAsker = (res: AbMessage): void => {
        if (source === "loopback") bus.publishOnly(res, channel, "loopback");
        else if (peerId !== undefined) bus.publishOnly(res, channel, "relay", peerId);
        else log.warn("Dropping %s: relay asker has no peerId", res.type);
      };
      // Mobile-access gate: the single chokepoint through which both RPC
      // requests and plain Ab messages enter the core dispatch. Drops EVERY
      // inbound verb while the machine is not mobile-reachable, so an
      // account-trusted phone sees nothing. This sits at the VERB layer by
      // design (not the pairing/handshake layer): the phone connects and
      // completes the handshake, but the data plane is inert until the machine
      // switch is on. See remoteFrameAllowed() for the local-mode skip
      // rationale. The tunnel path is gated separately, in
      // `tunnelStreams.admit` (it carries no bus traffic at all — A3).
      //
      // Only RELAY-origin frames are gated. Loopback frames are the desktop
      // owner (trusted by the loopback socket + token); after promotion the
      // loopback session and the relay slot share this one handler, so without
      // the source check a promoted core would gate the desktop's own input on
      // the machine switch and silently drop the user's local typing.
      if (!remoteFrameAllowed(source)) {
        log.warn(
          "Dropping inbound %s: mobile access is disabled (project %s)",
          msg.type,
          project.id,
        );
        return;
      }
      // `file:upload-local` names a path on THIS machine — accepted only from
      // the desktop's own loopback socket, never a relay-origin frame. A
      // remote app uploads over its own `upload` stream (`uploadStreams.admit`
      // above) instead.
      if (source !== "loopback" && msg.type === "file:upload-local") {
        log.warn("Dropping inbound %s: it names a local path and is accepted only from loopback (project %s)", msg.type, project.id);
        return;
      }
      // Past every gate that could refuse this frame, so the client really is
      // one this core answers. Recorded HERE rather than in `handleAbMessage`
      // because the `request` arm below returns without reaching it: a client
      // whose traffic is only `state.snapshot` still receives every broadcast
      // `tree:update`, and the delta filter's roster must account for it (see
      // [attachedClients]).
      const clientKey = clientKeyOf(source, peerId);
      attachedClients.add(clientKey);
      noteClientSeen(clientKey);
      if (msg.type === "request") {
        void runRpcRequest(msg, source, peerId).then((res) => {
          if (res) answerAsker(res);
        }).catch((err) => log.warn("Could not answer %s: %s", msg.method, err));
        return;
      }
      // Explicit checkout IDs never fall back to main. The asynchronous store
      // lookup also covers a resumed managed session after an agent restart.
      if (CHECKOUT_VARIABLE_MESSAGE_TYPES.has(msg.type)) {
        const checkoutId = (msg as { checkoutId?: string }).checkoutId ?? "main";
        // A negotiated attachment already has a prepared checkout. Keeping its
        // claim and dependent input synchronous preserves project-stream order.
        const prepared = checkoutId === "main" ? mainRuntime : checkoutRuntimes.runtime(checkoutId);
        if (msg.type.startsWith("terminal:clipboard:") || (msg.type === "terminal:input" && prepared && !prepared.disposed)) {
          if (prepared && !prepared.disposed && sessions?.isCheckoutDeleting(checkoutId) !== true) {
            handleAbMessage({ ...msg, checkoutId } as AbMessage, client, peerId, generation);
          }
          return;
        }
        // A checkout-scoped verb cannot simply skip its prepare while the
        // checkout is being deleted: `runtimeFor` ends in `?? mainRuntime`, so a
        // skipped prepare answers the request out of MAIN's working tree —
        // reading, and for the write verbs editing, the wrong repository. It is
        // refused instead, per frame like the UNKNOWN_CHECKOUT arm below, and
        // logged: a silent refusal leaves a failed delete with no trace of what
        // held the directory. Loopback is NOT exempt — a desktop driving its own
        // machine is exactly what opened the watcher that broke the removal.
        const refuseDeleting = (): boolean => {
          if (sessions?.isCheckoutDeleting(checkoutId) !== true) return false;
          log.warn("Refusing %s for checkout %s: its delete is in flight (project %s)", msg.type, checkoutId, project.id);
          bus.publish(createMessage("control:result", {
            ok: false,
            verb: msg.type,
            error: { code: "CHECKOUT_DELETING", message: "This session's workspace is being deleted." },
            checkoutId,
          }), channel);
          return true;
        };
        if (refuseDeleting()) return;
        void checkoutRuntimes.resolve(checkoutId).then(async (checkout) => {
          if (!checkout) {
            log.warn("Rejecting %s for unknown checkout %s (project %s)", msg.type, checkoutId, project.id);
            bus.publish(createMessage("control:result", {
              ok: false,
              verb: msg.type,
              error: { code: "UNKNOWN_CHECKOUT", message: "The requested checkout is not available." },
              checkoutId,
            }), channel);
            return;
          }
          // Re-checked after the store lookup: a delete that started during that
          // await would otherwise have its checkout re-prepared right here.
          if (refuseDeleting()) return;
          if (checkoutId !== "main") await prepareCheckoutRuntime(checkout);
          handleAbMessage({ ...msg, checkoutId } as AbMessage, client, peerId, generation);
        }).catch((error) => log.warn("Checkout lookup failed for %s: %s", checkoutId, error));
        return;
      }
      handleAbMessage(msg, client, peerId, generation);
    });
  }

  return {
    attachTransport,
    async shutdown() {
      if (isShuttingDown) return 0;
      isShuttingDown = true;
      // First, so no outcome of the teardown below (every row about to stop) is read as the lead's.
      try { leadPlanner?.dispose(); } catch { /* shutdown continues */ }
      lead?.beginShutdown();

      // Stops the hub's own setInterval (see `TerminalFrameHub.dispose`) and
      // retires every connection's attachments; nothing else on this core's
      // shutdown path otherwise reaches that timer.
      for (const client of viewerConnections.keys()) dropViewerConnection(client);
      frameHub.dispose();
      apiServer?.stop();
      // Detach this project's consumer always; stop the coordinator only when
      // this core built it. A host-injected one is shared with every other
      // project on the machine, and stopping it here would kill the shared
      // retry timer for all of them over one project's teardown (an LRU
      // eviction, say) — its lifetime is the host's, stopped once at machine
      // shutdown. The fallback has no host to do that, so its 1 Hz timer would
      // otherwise outlive the core forever, pumping held frames through a
      // torn-down transport and writing them back into a directory the caller
      // has already removed. Mirrors the construction guard: whoever built it
      // stops it.
      sessionBus.setListener(project.id, null);
      if (!opts.sessionBus) sessionBus.stop();
      // Before teardownServices, which force-kills through `killAll()` and then
      // nulls `manager` — sequenced after it this could only ever see an empty
      // map, so no session was ever asked to exit on its own and the line below
      // reported 0 for a machine that had just killed a dozen agents.
      // Ahead of the kill: a fork whose handoff files are still being placed
      // would otherwise launch its agent once the kill had passed it by.
      await sessions?.close();
      const closed = manager ? await manager.killAllGracefully(5000) : 0;
      // Awaited: it ends in a `killChildTree` per running `command:run` child,
      // and those are spawned through a shell with no job around them — issuing
      // that kill and abandoning it leaves the real command holding a checkout
      // directory with nothing left to sweep it.
      await teardownServices();
      lead?.dispose();
      leadStateEmitter?.dispose();
      // After the timers are cleared, so nothing new can be scheduled behind
      // this — see [trackGitRefresh] for why an in-flight one has to be
      // waited out rather than abandoned, and [drainGitRefreshes] for why the
      // waiting stops here where it cannot at a checkout teardown.
      if (!(await drainGitRefreshes(SHUTDOWN_GIT_DRAIN_MS))) {
        log.warn("Shutdown proceeded with a git refresh still in flight");
      }

      log.info("Antgrid Agent stopped. %d terminal(s) closed.", closed);
      return closed;
    },
    relayUrl: relayBase,
    identity,
    projectId: project.id,
    projectName: project.name,
    abDir,
    pairedPhones,
    sessionBus,
    setSessionBusListener(fn: ((event: SessionBusEvent) => void) | null): void {
      busEventListener = fn;
    },
    injectBusLine,
    get lead() { return lead; },
    leadDeliveryEdges(released, opened) { lead?.deliveryEdges(released, opened); },
    leadDrain() { lead?.drainOutbox(); },
    leadKeepsWarm() { return lead?.keepsWarm() ?? false; },
    refreshSessionWork(): void {
      sessions?.refreshWorkStatus();
      statusShadow?.reconcile();
    },
    async refreshGitState(): Promise<void> {
      await refreshAndPublish(mainRuntime);
    },
    onHandshakeComplete,
    tunnelStreams,
    uploadStreams,
    rpcStreams,
    setPeerSessionProvider,
    setTerminalStreamHooks,
    connState,
    deleteSession(id: string, options?: DeleteSessionOptions): boolean | Promise<boolean> {
      if (!sessions) return false;
      const entry = sessions.get(id);
      if (entry) {
        // The control-plane delete is a person's act, so it meets the same table
        // the app's delete does; only the lead service's own cleanup skips it.
        const refusal = leadVerbRefusal(entry, "session:delete", undefined, leadGuardContext());
        if (refusal) throw new LeadRefusal(refusal.code, refusal.message);
      }
      return deleteRow(id, options);
    },
    startSession(id: string): boolean {
      // The bus wake path must never start a row the lead manages.
      const entry = sessions?.get(id);
      if (entry && leadVerbRefusal(entry, "bus:start", undefined, leadGuardContext())) return false;
      // Swallowed rather than surfaced: the caller (the session-bus wake path)
      // has already answered its own caller before this settles, matching
      // `runAgentUpdate`'s "one dead restart must not sink the rest" — a start
      // that fails leaves the notify held exactly as it would be for a session
      // whose real restart failed for any other reason.
      try {
        const result = sessions?.start(id);
        if (result instanceof Promise) result.catch(() => {});
      } catch { /* fire-and-forget */ }
      return true;
    },
    async createSessionForBus(spec) {
      if (!sessions) return { ok: false, code: "AGENT_NOT_READY" };
      try {
        const session = await createSessionFromSpec(sessions, spec.name, {
          tool: spec.tool, mode: spec.mode, isolation: spec.isolation, baseBranch: spec.baseBranch,
          withoutInheritedChatMode: true,
        });
        return { ok: true, session };
      } catch (err) {
        log.warn({ err: errorName(err), ...(err instanceof WorktreeError ? { code: err.code } : {}) }, "bus session.create failed");
        return { ok: false, code: "REQUEST_FAILED" };
      }
    },
    async startSessionForBus(sessionId, initialPrompt) {
      const s = sessions;
      if (!s) return { ok: false, code: "AGENT_NOT_READY" };
      const entry = s.get(sessionId);
      if (!entry) return { ok: false, code: "UNKNOWN_SESSION" };
      if (isLeadRow(entry) || leadOwned(entry)) return { ok: false, code: "SESSION_NOT_BUS_ELIGIBLE" };
      // Checked in the same synchronous step as the start below, so no edit can
      // land between the look and the launch: a person's bypass, custom-command
      // or ungated-chat-mode session is never woken by another machine. A chat
      // mode the agent does not list as gated counts as ungated.
      const chatMode = s.chatModeOf(sessionId);
      const ungatedChat = chatMode !== undefined
        && !agentSpec(entry.tool ?? "")?.chatPermissionModes?.some((m) => m.id === chatMode && m.gated);
      if (entry.approvalPolicy !== "default" || entry.command !== undefined || entry.args !== undefined || ungatedChat) {
        return { ok: false, code: "SESSION_NOT_BUS_ELIGIBLE" };
      }
      try {
        await s.start(sessionId, initialPrompt);
        return { ok: true };
      } catch (err) {
        log.warn({ err: errorName(err), ...(err instanceof WorktreeError ? { code: err.code } : {}) }, "bus session.start failed");
        return { ok: false, code: "REQUEST_FAILED" };
      }
    },
    async stopSessionForBus(sessionId) {
      const s = sessions;
      if (!s) return { ok: false, code: "AGENT_NOT_READY" };
      const entry = s.get(sessionId);
      if (!entry) return { ok: false, code: "UNKNOWN_SESSION" };
      if (isLeadRow(entry) || leadOwned(entry)) return { ok: false, code: "SESSION_NOT_BUS_ELIGIBLE" };
      try {
        await s.stop(sessionId);
        return { ok: true };
      } catch (err) {
        log.warn({ err: errorName(err) }, "bus session.stop failed");
        return { ok: false, code: "REQUEST_FAILED" };
      }
    },
    async prepareScheduledSession(spec, bind): Promise<PreparedScheduledSession> {
      if (!sessions) throw new Error("Project sessions are not ready");
      return sessions.prepareScheduledSession(spec, bind);
    },
    observeScheduledSessions(callback): () => void {
      scheduledObservers.add(callback);
      return () => { scheduledObservers.delete(callback); };
    },
    async stopScheduledSession(sessionId): Promise<void> {
      await sessions?.stopScheduledSession(sessionId);
    },
    async releaseScheduleCheckout(scheduleId, checkoutId): Promise<void> {
      if (sessions) await sessions.releaseScheduleCheckout(scheduleId, checkoutId);
      else await new CheckoutStore(abDir, project.id).releaseScheduleOwner(scheduleId, checkoutId);
    },
    listSessions(includeArchived: boolean): SessionEntry[] | null {
      return sessions ? sessions.list(includeArchived) : null;
    },
    listStartedWithoutMemory(): SessionEntry[] {
      return sessions?.listStartedWithoutMemory() ?? [];
    },
    isMainCheckoutSession(id: string): boolean {
      return sessions?.isMainCheckoutSession(id) ?? true;
    },
    noteClientGone(client: ClientKey): void {
      // The peer-disconnect half of keeping the subscribed union from
      // growing for the life of the core — a client that vanishes while
      // holding hundreds of expanded directories must not pin every
      // checkout's union at "everything" forever. `checkoutRuntimes` plus
      // `fileWatchers` (main's only entry, despite the plural name) is the
      // same pair `teardownServices` walks to stop every watcher.
      //
      // `"relay"` is swept WIDE, not as one key: it is the anonymous fallback
      // key, and its only producer is the transport's peer-offline hook —
      // which means no relay device is reachable at all. Per-device is not
      // enough on its own, because a ws close runs `RelayClient.cleanup`,
      // which leaves `this.sessions` standing and so fires
      // `notifyPeerSessionOffline` for nobody; without this arm a phone that
      // dropped with the socket would hold its directories in every union for
      // the life of the core.
      const gone: ClientKey[] = client === "relay"
        ? [...attachedClients].filter((c) => c !== "loopback")
        : [client];
      for (const key of gone) {
        clientGenerations.set(key, (clientGenerations.get(key) ?? 0) + 1);
        dropViewerConnection(key);
        attachedClients.delete(key);
        for (const runtime of checkoutRuntimes.values()) runtime.fileWatcher?.dropSubscription(key);
        for (const fw of fileWatchers.values()) fw.dropSubscription(key);
        // A departed device declares nothing. Leaving its "paused" behind would
        // hold the core paused for good once the last unpaused sibling leaves,
        // and holding its focus or lease would keep a checkout nobody can see
        // spending git — a reconnecting app re-declares all of them itself.
        // Per swept key, not just [client]: the "relay" sweep stands for every
        // device that went with the socket.
        forgetClientDeclarations(key);
      }
      forgetClientDeclarations(client);
      syncGitVisibility();
      // A dropped connection retires every attachment it held (see
      // `TerminalViewerConnection.close`) rather than leaving them to time out
      // one ack-timeout at a time, and a reconnect gets a fresh connection —
      // `viewerConnectionFor` rebuilds lazily on the next subscribe. Each
      // retirement releases its own mark through the `retired` hook; the
      // generation bump is for the subscribe still in flight, which has no
      // attachment to retire yet.
    },
    clientFocusPaused(client: ClientKey): boolean | undefined {
      return focusPausedByClient.get(client);
    },
    revokeClipboardAccess(): void {
      clipboardRouter.recheck();
      for (const [key, controller] of hostReads) {
        if (!key.startsWith("loopback\0")) { controller.abort(); hostReads.delete(key); }
      }
    },
  };
}
