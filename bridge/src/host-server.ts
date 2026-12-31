import type { RemoteHostConnection } from "./remote-host-connection";
import { randomBytes, randomUUID } from "node:crypto";
import { existsSync, mkdirSync, readFileSync, writeFileSync, rmSync } from "node:fs";
import { basename, join, resolve } from "node:path";
import { ProjectCore, type ProjectCoreDeps, type ProjectCoreRemoteDeps, type PromotionHandle } from "./project-core";
import { OAuthClient, startTokenMaintenance } from "./auth/oauth-client";
import { sendHeartbeat, registerBusKey, getSessionBusGrants, lowerSessionBusGrants, type SessionBusGrantsResult } from "./heartbeat";
import { ControlListener } from "./control-listener";
import type { ControlRequest, ControlResponse } from "./control-protocol";
import { hostFilePath, writeHostFile, removeHostFile } from "./host-discovery";
import { loadPairedPhones, type PairedPhonesStore } from "./paired-phones";
import { createDeviceStatsStore, type DeviceStatsStore } from "./device-stats";
import { loadRemoteAccessPolicy, type RemoteAccessPolicyStore } from "./remote-access-policy";
import { loadAgentReachPolicy, type AgentReachPolicyStore } from "./agent-reach-policy";
import { resolveAbDir } from "./antgrid-dir";
import { closeTerminalHistoryStore } from "./terminal-manager";
import { VERSION } from "./version";
import type { DeviceIdentity } from "./device";
import type { ProjectSummary, ConnectInfo, PairedPhoneSummary, KnownProject } from "./control-protocol";
import { logger, armLogLevel, currentLogLevel } from "./logger";
import { selfMachineLabel, selfMachineName } from "./machine-label";
const log = logger.child({ component: "host-server" });
import { NativeHostConnection, type NativeHostOptions } from "./peer/native-host-connection";
import { MessageBus, type Channel } from "./message-bus";
import { dispatchRpc } from "./rpc/methods";
import { snapshotAsksFor } from "./rpc/state-snapshot";
import { joinRelayWsPath } from "./relay-url";
import { AbMessageSchema, BusMessageBodySchema, createMessage, readIdempotencyKey } from "./protocol";
import { IdempotencyCache } from "./idempotency-cache";
import { armBodyCapture, armRemoteIngest } from "./netwatch";
import { armContextCapture, armPromptCapture, isContextCaptureArmed, isPromptCaptureArmed } from "./modelwatch";
import { mintUiTicket, TICKET_TTL_MS } from "./netwatch-ui-session";
import { detectAvailableTools, type DetectOptions } from "./tool-detector";
import { isChatCapableTool } from "./agent-runtime";
import { setMemoryLaunchGate } from "./agent-host";
import { buildAgentCatalog } from "./agent-catalog";
import type { AbMessage, ProjectAdvertEntry, RpcRequest, RpcResponse, SessionEntry } from "./protocol";
import { z } from "zod";
import { SessionManager } from "./session-manager";
import { LeadRefusal, UNREADABLE_LEAD_MARKER, isLeadRow, leadOwned } from "./lead/contracts";
import { leadEnabled } from "./lead/enabled";
import { loadLeadStore } from "./lead/store";
import { withTimeout } from "./with-timeout";
import { removeHandoff } from "./handoff/handoff-dir";
import { SessionBusSessionIndex } from "./session-bus/session-index";
import { SessionBusRepoKeys } from "./session-bus/repo-key";
import { SessionDirectory, directoryRowsFor, machineDirectoryRows } from "./session-bus/directory";
import { RemoteDirectoryCache } from "./session-bus/remote-directory";
import { BusRequests, tooLargeResponse } from "./session-bus/bus-requests";
import { CAPABILITY_CARD_METHOD, DirectoryRefresher } from "./session-bus/directory-refresh";
import {
  BUS_PARAMS,
  busRequestVerdict,
  busSessionRow,
  effectiveReachLevel,
  isBusMethod,
  type AgentReachLevel,
  type BusParamsMethod,
} from "./session-bus/request-policy";
import { BUS_MAX_PLAINTEXT_BYTES } from "antgrid-wire";
import { RequestRateLimiter } from "./session-bus/request-rate";
import { refusalSentence, type SessionBusErrorCode } from "./session-bus/errors";
import { SessionBusCoordinator } from "./session-bus/coordinator";
import { RelayBusTransport, type InboundVerdict, type VerifiedInbound } from "./session-bus/relay-transport";
import { openSeenStore } from "./session-bus/seen-store";
import { isLeadContext } from "./session-bus/address";
import { loadBusKey, type BusKeyPair } from "./session-bus/bus-key";
import { MachineDirectory } from "./session-bus/machine-directory";
import { removeSessionBusProject, removeSessionBusSession } from "./session-bus/store-fs";
import {
  BUS_INBOUND_WARM_TIMEOUT_MS,
  BUS_MESSAGE_TTL_MS,
  BUS_PERSIST_INTERVAL_MS,
  MAX_DIRECTORY_REPO_KEYS,
  MAX_MACHINE_CARD_ROWS,
  LOCAL_MACHINE_ID,
} from "./session-bus/constants";
import {
  loadPairBudgets,
  savePairBudgets,
  upsertPairBudget,
  clearHalt as clearPairHalt,
  pairEnds,
  type PairBudgetState,
} from "./session-bus/pair-budget";
import { isSafeProjectId } from "./project-id";
import { listLocalBranches, checkoutLocalBranch, checkBranchAgainstRemote } from "./git-branches";
import type { BranchRemoteStatus } from "./git-branches";
import {
  MAX_CAPABILITY_CARD_PROJECTS,
  readCapabilityCard,
  filterByRepoKeys,
  type CapabilityCardTarget,
} from "./capability-card";
import { resolveProject } from "./worktrees/project-resolver";
import { WorktreeError, WorktreeManager } from "./worktrees/worktree-manager";
import { CheckoutStore } from "./worktrees/checkout-store";
import { isManagedCheckoutKind } from "./worktrees/checkout-types";
export { WORKTREE_SESSIONS_SUPPORTED } from "./worktree-capability";
import { WORKTREE_SESSIONS_SUPPORTED } from "./worktree-capability";
import { SchedulerService, SchedulerLaunchError, type SchedulerAuthor, type SchedulerGuard } from "./scheduler/service";
import { ScheduleInputSchema, SchedulePatchSchema, isActiveRun, publicSchedule, type Schedule, type ScheduleInput, type SchedulePatch, type SchedulerRun } from "./scheduler/models";
import { SchedulerRefusal, type AgentCaller, type SchedulerAgentMethod } from "./scheduler/agent";
import { refreshInstalledHooks } from "antgrid-agents/assets";
import { agentSpec, schedulingModesForAgent } from "antgrid-agents/builtins";
import { baseSlotDeviceId } from "./relay-slot";
import { SchedulerRequestSchemas } from "./scheduler/requests";
import { SchedulerInvalidCronError, nextOccurrences, resolveRunAt, schedulerErrorCode } from "./scheduler/cron";
import { MemoryError } from "antgrid-memory";
import { HostMemory, memoryFailure, type SessionWithoutMemory } from "./memory";
import { CustomInstructionsError, customInstructionsFailure, runCustomInstructionsRequest } from "./custom-instructions";
import { GitScheduler } from "./git-scheduler";

const SessionsListParams = z.object({
  projectId: z.string(),
  includeArchived: z.boolean().optional(),
});

const SessionsDeleteParams = z.object({
  projectId: z.string(),
  sessionId: z.string().min(1),
  force: z.boolean().optional(),
  removeCheckout: z.boolean().optional(),
  deleteBranch: z.boolean().optional(),
});

const GitBranchesParams = z.object({
  projectId: z.string(),
});

const GitRemoteStateParams = z.object({
  projectId: z.string(),
  branch: z.string().min(1),
});

/** A remembered reply answering a retry: the retry correlates by its own
 *  requestId, and a fresh id keeps the replay distinct from the original frame. */
function restampResponse(stored: RpcResponse, requestId: string): RpcResponse {
  const { id: _id, timestamp: _timestamp, type: _type, ...payload } = stored;
  return createMessage("response", { ...payload, requestId });
}

/** `detail` is the raw git stderr behind an `unreachable` verdict — the only
 *  record of WHY the advisory went quiet (offline, auth, timeout). The app
 *  deliberately renders none of it, so this machine's log is where it has to
 *  land or it is lost. */
function logRemoteStateDetail(projectPath: string, status: BranchRemoteStatus): void {
  if (!status.detail) return;
  log.debug("git remote-state %s for %s#%s: %s", status.state, projectPath, status.branch, status.detail);
}

/** Omitted `projectIds` means the most recently active projects in this
 *  machine's catalog — the add-machine dialog fills one dropdown from all of
 *  them, so asking per project would be N round trips for one card. Both
 *  paths are held to the same bound: the catalog never shrinks, so "all of them"
 *  has to cost the same as an explicit list. */
const CapabilityCardParams = z.object({
  projectIds: z.array(z.string()).max(MAX_CAPABILITY_CARD_PROJECTS).optional(),
  /** Answer only about these repositories. Keys are `readRepoKey` output from
   *  BOTH machines, so nothing here is re-derived by a caller; the cached
   *  remote is what bounds the never-cached branch probe. A matching key and
   *  never an authorization input. */
  repoKeys: z.array(z.string().min(1).max(512)).max(MAX_DIRECTORY_REPO_KEYS).optional(),
  /** Session rows beside the repo half. Also narrows the target set to
   *  projects that hold an addressable session. */
  includeSessions: z.boolean().optional(),
});

const GitCheckoutParams = z.object({
  projectId: z.string(),
  branch: z.string().min(1),
  allowActiveSessions: z.boolean().optional(),
});

/** Desktop warm-core cap (mirrors the app's kWarmCapLocal). The host runs on a
 *  dev machine, so there is no mobile cap. */
export const kHostWarmCap = 10;

export interface HostServerOptions {
  desktopOwned?: boolean;
  /** Machine-level remote config (device auth + relay/license endpoints).
   *  Present whenever a device record exists; cores opened with mode "remote"
   *  use it. Absent → only local cores can be opened. */
  remote?: HostRemoteConfig;
  /** Override the warm-core cap (tests). Defaults to kHostWarmCap. */
  warmCap?: number;
  /** Test seam: builds the lazy machine OAuth runtime on the first remote open.
   *  Defaults to {@link buildRemoteRuntime} (real OAuth + token maintenance). */
  remoteRuntimeFactory?: (r: HostRemoteConfig, onMinted?: () => void) => Promise<RemoteRuntime>;
  /** Test seam: builds the single native machine host. Defaults to a
   *  real `new NativeHostConnection(opts)` — overridden in tests to observe native stream
   *  binding without live central or native endpoints. */
  remoteHostFactory?: (opts: NativeHostOptions) => RemoteHostConnection;
  /** Test seam: the fetch the session-bus grant verbs call web with. */
  fetchFn?: typeof fetch;
  /** Test seam: override the pushHeartbeat() cadence. Defaults to
   *  {@link HEARTBEAT_REFRESH_INTERVAL_MS} (60s). */
  heartbeatIntervalMs?: number;
  /** Test seam: the backoff between failed remote control plane starts.
   *  Defaults to {@link REMOTE_START_RETRY_MS}. */
  remoteStartRetryMs?: { baseMs: number; capMs: number };
  /** Invoked when a `host:shutdown` control verb arrives (the app is closing).
   *  The entrypoint wires this to its process-level graceful shutdown (which
   *  calls {@link HostServer.shutdown} then exits). Absent → the verb is a
   *  no-op beyond its OK response. */
  onShutdownRequested?: () => void;
  /** Build provenance of the app that spawned us, straight off the bootstrap
   *  payload. Written to host.json untouched; see BootstrapPayloadSchema. */
  ownerBuild?: string;
  /** Test seam: the environment the Lead flag is read from. Defaults to process.env. */
  env?: NodeJS.ProcessEnv;
}

export interface HostRemoteConfig {
  relayUrl: string;
  licenseApiUrl: string;
  identity: DeviceIdentity;
  auth: { clientId: string; clientSecret: string; deviceUuid: string; userId?: string; endpointSecret?: string };
  /** Called when OAuth detects the credential was revoked (host exits). */
  onAuthRevoked: () => void;
}

export interface RemoteRuntime {
  maint: { getToken: () => string; stop: () => void };
}

/** The real machine OAuth runtime: mint an initial token and keep it fresh.
 *  Swappable via {@link HostServerOptions.remoteRuntimeFactory} for tests. The
 *  returned `oauth` client is captured inside `maint`; the host never needs it
 *  directly. */
async function buildRemoteRuntime(r: HostRemoteConfig, onMinted?: () => void): Promise<RemoteRuntime> {
  const oauth = new OAuthClient({
    licenseApiUrl: r.licenseApiUrl,
    clientId: r.auth.clientId,
    clientSecret: r.auth.clientSecret,
    onAuthRevoked: r.onAuthRevoked,
  });
  const initial = await oauth.mint();
  // onMinted redials the central control socket after a LICENSE_EXPIRED stop (recoverable
  // by time); the initial mint deliberately doesn't fire it.
  const maint = startTokenMaintenance(oauth, initial, { onMinted });
  return { maint };
}

interface CatalogEntry {
  core: ProjectCore;
  path: string;
  mode: "local" | "remote";
  lastFocusedMs: number;
  // Set when an already-open LOCAL core has gained remote access (an
  // additive native project binding on its existing bus). Absence means not-yet-promoted;
  // presence makes a re-issued project:start idempotent.
  promotion?: PromotionHandle;
}

export interface OpenResult {
  running: boolean;
  connect: ConnectInfo | null;
}

// 60s mirrors the interval this device-heartbeat design already settled on for a
// no-reconnect-hook periodic POST (the original design predates account-trust
// admission replacing pair-request auto-approve; the interval choice stands).
const HEARTBEAT_REFRESH_INTERVAL_MS = 60_000;
const BUS_KEY_REGISTER_MIN_MS = 60_000;
// A host spawned offline (or whose first mint otherwise failed) has no other
// way back to remote reachability: every later caller of the remote start is
// itself reached THROUGH the remote control plane.
const REMOTE_START_RETRY_MS = { baseMs: 2_000, capMs: 60_000 };

/** A missing endpoint enrollment needs a sign-in, which no retry can supply. */
class RemoteEnrollmentRequiredError extends Error {}

/**
 * Ceiling on a capture window armed over this plane.
 *
 * A `setTimeout` delay past the runtime's 32-bit millisecond max fires
 * IMMEDIATELY rather than late, so an ambitious ttl would disarm the capture on
 * the spot while this reply says it is armed — the one failure a watcher has no
 * way to notice. The clamp sits far below that, because the window is also how
 * long the ring may hold payloads and the dead man's switch is worth nothing at
 * a length nobody outlives. An over-long request is served a shorter window
 * rather than refused: the watcher re-arms while it runs, so shortening costs
 * it nothing and refusing would cost it the capture.
 *
 * Bounds the remote arm too, where it matters MORE than it does here: a Dart
 * `Timer` does not misfire on a huge duration, it simply never fires, and the
 * phone has no UI, no env var and no verb of its own that can stop an upload —
 * the TTL is the only control the device has over its own capture.
 *
 * Bounds modelwatch's two arms as well, where the length decides more than it
 * does for either of the above: a lapse there does not merely stop admitting
 * text, it PURGES what the ring already holds (`forgetCapturedText`), because
 * that ring is sized to keep days rather than seconds. So the window is both
 * how long prompt text is taken AND how long any of it survives.
 */
const CAPTURE_MAX_TTL_MS = 3_600_000;

/**
 * The context arm's own ceiling, a twelfth of the one above.
 *
 * It is a separate number because what the two arms admit is not comparable.
 * `prompts` records the scaffold we wrote ourselves, a goal sentence, a count and
 * a digest; `context` records the transcript and PTY scrollback a decision prompt
 * is built around, which is whatever the user typed and whatever the agent read
 * back at them — a pasted key, an `.env` the agent opened, a password entered at
 * a prompt. Giving the dangerous half the harmless half's hour would make the
 * second switch modelwatch.ts insists on a naming difference and nothing more.
 *
 * Five minutes is what a watcher actually asks for (`CAPTURE_TTL_MS` in
 * cli/watch-transport.ts) and it costs a live run nothing, because the heartbeat
 * renews well inside it for as long as the run lasts. What it bounds is the run
 * that is no longer there: the window is also how long admitted text SURVIVES —
 * a lapse purges the ring (`forgetCapturedText`) — so it is the ceiling on how
 * long a transcript excerpt outlives the watcher that took it.
 */
const CONTEXT_CAPTURE_MAX_TTL_MS = 300_000;

/** Every arming verb on this plane goes through here, so a ceiling cannot be
 *  applied to one capture and forgotten on the next one added beside it. */
function clampCaptureTtl(ttlMs: number): number {
  return Math.min(ttlMs, CAPTURE_MAX_TTL_MS);
}

/** `dryRun` is taken off the agent's args before schema validation, so its type is checked here: a string "true"
 *  read as false would turn a preview into a real write. */
function assertDryRunFlag(dryRun: unknown): void {
  if (dryRun !== undefined && typeof dryRun !== "boolean") throw new SchedulerRefusal("INVALID_ARGUMENT", "dryRun: expected a boolean");
}

/**
 * Host-side, memory-first cache over `session-bus/pair-budget.ts`'s per-session
 * store: one row array per session, hydrated from disk on first touch
 * and kept in memory after that, written back throttled like
 * the other bus stores (`BUS_PERSIST_INTERVAL_MS`), because every send charges the budget and
 * a disk write per send would put the ceiling in the path of typing. Held at
 * the host level, beside `sessionIndex`/`repoKeys`/`sessionBus`, because the
 * ceiling it backs is per (sender, target) PAIR, machine-wide, not per project
 * core.
 *
 * A HALT is the one thing here that must not wait for a throttle window, in
 * either direction: {@link write} forces the write that sets one and
 * {@link clearHalt} the write that lifts one, so the state only a human may
 * change is never the state a crash decides.
 */
export class PairBudgetStore {
  private readonly bySession = new Map<string, PairBudgetState[]>();
  private readonly savedAtMs = new Map<string, number>();

  constructor(
    private readonly abDir: string,
    private readonly projectIdFor: (sessionId: string) => string | null,
    private readonly now: () => number = Date.now,
  ) {}

  /** Nothing is cached for a session the index cannot place yet. A `[]` cached
   *  on that path would answer "unbudgeted" for the life of the process, and
   *  the direction it fails in is no ceiling at all. */
  private load(sessionId: string): PairBudgetState[] {
    const cached = this.bySession.get(sessionId);
    if (cached) return cached;
    const projectId = this.projectIdFor(sessionId);
    if (!projectId) return [];
    const records = loadPairBudgets(this.abDir, projectId, sessionId, this.now());
    this.bySession.set(sessionId, records);
    return records;
  }

  /** [sessionId]'s rows, already pruned of expired notify timestamps
   *  (`loadPairBudgets`'s own contract). A copy: the caller is handed the
   *  budget to READ, and the backing array is what every later check answers
   *  from. */
  recordsFor(sessionId: string): readonly PairBudgetState[] {
    return [...this.load(sessionId)];
  }

  /** Record what one send spent. Forced to disk when it set a halt, throttled
   *  otherwise — losing a few notify timestamps to a crash costs a pair part of
   *  one hour's ceiling, where losing a halt costs the halt entirely. */
  write(sessionId: string, next: PairBudgetState): void {
    const records = upsertPairBudget(this.load(sessionId), next);
    this.bySession.set(sessionId, records);
    this.flush(sessionId, records, next.haltedAt !== null);
  }

  /**
   * Lift every halt [sessionId] is a SENDER in ("cleared only by a
   * human"). Reads the memory-first cache, never disk: the budget belongs to
   * the host, not to any one project's core, so a keystroke has to be able to
   * lift a halt on a session whose project is not currently warm — a
   * per-keystroke file read here would make the ceiling itself the thing that
   * stalls typing. Only an actual change reaches disk, and it is FORCED rather
   * than throttled — the same rule a route drop follows in
   * `SessionBusCoordinator.saveRoutesIfDue`.
   */
  clearHalt(sessionId: string): void {
    // The pair's other end holds its OWN mirror of the same record
    // (`pair-budget.ts`'s header), so lifting only this session's copy leaves a
    // peer still refusing every send on a pair a human has just cleared. Only a
    // peer THIS machine holds is reachable from here — `load` answers nothing
    // for a session it cannot place, which is what makes the remote end a
    // no-op rather than a special case; there, the same act by that session's
    // own human is what lifts it.
    for (const key of this.lift(sessionId)) {
      for (const end of pairEnds(key) ?? []) {
        if (end.sessionId !== sessionId) this.lift(end.sessionId, key);
      }
    }
  }

  /** Lift [sessionId]'s halts, or just the one on [onlyPairKey], and answer
   *  with the pairs actually lifted. */
  private lift(sessionId: string, onlyPairKey?: string): string[] {
    const records = this.load(sessionId);
    const lifted: string[] = [];
    const next = records.map((r) => {
      if (r.haltedAt === null) return r;
      if (onlyPairKey !== undefined && r.pairKey !== onlyPairKey) return r;
      lifted.push(r.pairKey);
      return clearPairHalt(r);
    });
    if (lifted.length === 0) return lifted;
    this.bySession.set(sessionId, next);
    this.flush(sessionId, next, true);
    return lifted;
  }

  private flush(sessionId: string, records: PairBudgetState[], force: boolean): void {
    const now = this.now();
    if (!force && now - (this.savedAtMs.get(sessionId) ?? 0) < BUS_PERSIST_INTERVAL_MS) return;
    const projectId = this.projectIdFor(sessionId);
    if (!projectId) return;
    this.savedAtMs.set(sessionId, now);
    try {
      savePairBudgets(this.abDir, projectId, sessionId, records);
    } catch (err) {
      log.warn("session bus: could not persist pair budget for %s: %s", sessionId, err);
    }
  }
}

export class HostServer {
  private readonly cores = new Map<string, CatalogEntry>();
  // In-flight open() promises keyed by projectId, so concurrent opens of the
  // same not-yet-open project share one core instead of each starting their own.
  private readonly opening = new Map<string, Promise<OpenResult>>();
  // Cold deletes in flight, keyed `projectId/sessionId`. A cold delete persists
  // its row LAST — deliberately, so a failed removal leaves something to retry
  // rather than a directory with no row — which means that for the whole of
  // `manager.remove` sessions.json still lists a session whose checkout is
  // being torn down. Two readers act on that stale row: a second delete for it,
  // and `open()`, whose fresh core would `start()` the session and re-prepare
  // the very checkout Git is removing. A warm core holds `SessionManager.deleting`
  // across exactly this window; with no core there is nowhere to put that, so
  // the host holds it instead.
  private readonly coldDeletes = new Map<string, Promise<unknown>>();
  // Successful keyed control-plane deletes, so a phone retrying one whose
  // answer was lost learns it succeeded instead of deleting again (or being
  // told WORKTREE_DELETE_IN_PROGRESS by its own first attempt). Host-level:
  // the cold path never reaches a core that could hold it.
  private readonly controlPlaneReplies = new IdempotencyCache<RpcResponse>();
  private nowCounter = 0; // monotonic stand-in for focus ordering
  private remoteRuntime: RemoteRuntime | null = null;
  // In-flight build of the machine OAuth runtime. Concurrent first-remote-opens
  // of distinct projects must share one mint, or each would start its own
  // token-maintenance timer and orphan all but the last (a leaked re-mint loop).
  private remoteRuntimePromise: Promise<RemoteRuntime> | null = null;
  private control: ControlListener | null = null;
  // The single machine-level phone registry (identity, label, push routing),
  // shared by every project core so they read one in-memory view. Carries no
  // authorization. Constructed once here; each core receives this exact instance
  // via startCore().
  private readonly pairedPhonesStore: PairedPhonesStore = loadPairedPhones(resolveAbDir());
  private readonly deviceStatsStore: DeviceStatsStore = createDeviceStatsStore();
  // The one authorization gate for remote phones: is this machine reachable
  // from mobile at all. Every project verb from a phone is checked against it.
  private readonly remoteAccessPolicy: RemoteAccessPolicyStore = loadRemoteAccessPolicy(resolveAbDir());
  // The second half of that gate, subordinate to it: whether a peer machine's
  // AGENT may see what runs here and reach into it. Read only after the switch
  // above says yes — see `agent-reach-policy.ts` for why the two are separate
  // questions.
  private readonly agentReachPolicy: AgentReachPolicyStore = loadAgentReachPolicy(resolveAbDir());
  private stopPhonesWatch: (() => void) | null = null;
  // projectId → {path, label} for every project this machine has opened. Since
  // the per-phone allowlist went away this is the ONLY per-project bound on what
  // a phone may name: `remoteAccessPolicy` says whether ANY project is
  // reachable, and membership here says WHICH ids exist — so every phone-facing
  // verb that takes a projectId must look it up (project:start, sessions.list,
  // sessions.delete) and the advert is derived from it. It still holds no trust
  // state of its own. Persisted to <abDir>/projects.json; if that file is lost,
  // worst case a stopped project isn't advertised until reopened.
  private readonly seenProjects: Map<string, SeenProject> = loadSeenProjects(seenProjectsPath());
  // Machine-wide sessionId -> owning project. `liveSessions` defers to
  // whichever core is warm right now, so an open project's own answer never
  // lags its own sessions.json flush; see
  // SessionBusSessionIndex's own doc for what that buys and what it costs.
  private readonly sessionIndex = new SessionBusSessionIndex({
    liveSessions: (projectId) => this.cores.get(projectId)?.core.listSessions(true) ?? null,
  });
  // The other half of the addressable-session lookup: the index says which
  // project holds a session, this says which projects are the same
  // repository. Refreshed on the same three edges as the index, for the
  // reason its `note` doc gives.
  private readonly repoKeys = new SessionBusRepoKeys();
  // The asking half of the remote directory: an in-memory mirror of the
  // capability cards this machine last asked the account's other machines for.
  // Machine-level like `sessionIndex`/`repoKeys` above, filled by
  // `directoryRefresher` over the bus and read by `sessionDirectory` below —
  // declared first so that construction can hand it over.
  private readonly remoteDirectory = new RemoteDirectoryCache();
  // The session directory, assembled from the two machine-level halves above.
  // The machine id is read live rather than captured: a core can be built before the
  // relay has one, and a row's address is only ever read after it is.
  private readonly sessionDirectory = new SessionDirectory({
    repoKeys: this.repoKeys,
    sessionIndex: this.sessionIndex,
    projectPath: (projectId) => this.cores.get(projectId)?.path ?? this.seenProjects.get(projectId)?.path,
    machineId: () => this.controlPlaneRegistrationId ?? null,
    remoteDirectory: this.remoteDirectory,
    centralOnline: () => this.controlPlaneRelay?.busLinkState?.() !== "offline",
    now: () => Date.now(),
  });
  /** Projects being opened right now to receive a bus delivery — see
   *  {@link warmProjectForBus}. Bounded by the number of projects on the
   *  machine and emptied as each open settles. */
  private readonly busWarming = new Map<string, Promise<boolean>>();
  // The verdicts this machine has given other machines' messages, so a resend is
  // re-acknowledged and never applied twice. Durable (bus.db) because the sender
  // resends across this machine's restarts too.
  private readonly busSeen = openSeenStore(resolveAbDir());
  private busTransport: RelayBusTransport | null = null;
  private busRequests: BusRequests | null = null;
  private directoryRefresher: DirectoryRefresher | null = null;
  // Machines the relay reports present right now, so a refresh asks those first.
  private readonly onlinePeers = new Set<string>();
  // Charged per sending machine before any request is answered, so one machine
  // cannot make this one spend git spawns faster than the bound.
  private readonly requestRate = new RequestRateLimiter();
  // Resolves when the session index hydrate attempt has finished, whether or not
  // it succeeded. A bus delivery that lands first must wait on it: a lookup miss
  // before then is timing, not an unknown session.
  private sessionIndexSettled: Promise<void> = Promise.resolve();
  // The host-side no-progress-halt store, machine-wide like
  // `sessionIndex`/`repoKeys` beside it — see PairBudgetStore's own doc.
  // `sessionIndex.lookup` is what lets it answer for a session whose project
  // is not currently warm.
  private readonly pairBudgetStore = new PairBudgetStore(
    resolveAbDir(),
    (sessionId) => this.sessionIndex.lookup(sessionId)?.projectId ?? null,
  );
  // The ONE session bus for this machine: every project core built
  // by `startCore` below is handed this exact instance rather than building
  // its own, so one outbox and one transport serve every project, and a
  // session created in project B is addressable the moment `self()` is asked
  // about it from project A's stream. `projectIdFor`/`self` both resolve
  // through `sessionIndex` rather than a captured project id, which is what
  // makes this the single seam a bare `buildAgentCore` caller has no host to
  // supply — see `BuildAgentCoreOptions.sessionBus`'s own doc.
  private readonly sessionBus: SessionBusCoordinator = new SessionBusCoordinator({
    abDir: resolveAbDir(),
    projectIdFor: (sessionId) => this.sessionIndex.lookup(sessionId)?.projectId ?? null,
    self: (sessionId) => {
      // A relay registration is the NETWORK address; LOCAL_MACHINE_ID is this
      // bridge's name for itself when it has none. The two sessions a purely
      // local exchange involves never leave this machine, so a host
      // launched local-only — or one whose control-plane mint threw — must
      // still be able to name itself for that exchange rather than refuse it
      // `AGENT_NOT_READY` over an address neither side needs. `addressable()`
      // below is left reading the real registration on purpose: it is what a
      // REMOTE caller's honesty depends on, and nothing here should make a
      // peer think this machine is reachable when it is not.
      const machineId = this.controlPlaneRegistrationId ?? LOCAL_MACHINE_ID;
      const entry = this.sessionIndex.lookup(sessionId);
      if (!entry) return null;
      // The project's REAL name (antgrid.yaml's `name:` when set) is only known
      // to its live core — `api.ts`'s per-project selfRef reads it the same
      // way. The index's own label is a folder-basename snapshot kept for a
      // project with no core warm right now (SessionIndexEntry's own doc), so
      // it is the fallback here, never the first answer: preferring it
      // unconditionally would show a stale label even while a live core knows
      // the current one.
      const projectLabel = this.cores.get(entry.projectId)?.core.projectName || entry.projectLabel;
      // Labels travel because the other machine cannot look them up, and
      // this one has to travel on a LOCAL exchange too: `deliverLocal` folds
      // through the same `handleInbound`, so a same-machine delivery renders
      // from this ref exactly as a cross-machine one does. Sourced through
      // `machine-label.ts` so it is the same string the heartbeat puts in the
      // account inventory, which is where the app reads a peer machine's name
      // from — anything computed separately here would make this machine render
      // under one name on a session card and another in a delivery wrapper.
      const machineLabel = selfMachineLabel();
      return {
        key: { machineId, projectId: entry.projectId, sessionId },
        ref: {
          machineId,
          projectId: entry.projectId,
          sessionId,
          ...(machineLabel === undefined ? {} : { machineLabel }),
          projectLabel,
          sessionName: entry.sessionName,
        },
      };
    },
    addressable: () => this.controlPlaneRegistrationId !== null,
    // Read live, never captured, for the same reason every other read of this
    // policy is: `mobile-access:set` has to take effect without restarting
    // anything.
    offMachineSendAllowed: () => this.remoteAccessPolicy.isEnabled(),
    // A target on THIS host is handed straight into the SAME fold the
    // remote path folds through (`handleInbound`) — no relay — so wrapping,
    // queueing and turn-boundary injection are byte-identical for both paths.
    // The coordinator confines this to a same-machine target; this only adds
    // "and a core for it is actually loaded here right now" — a session this
    // host merely KNOWS about (a cold project in the catalog) cannot be folded
    // into in process, and a false return here HOLDS the frame, so `flushHeld`
    // delivers it through this same decision once that project is warm again.
    //
    // Only the same-machine case reaches here. A frame from another machine
    // arrives through `handleBusInbound`, which awaits its own warm of the
    // target's project and does not depend on a project stream having admitted
    // anything.
    //
    // `handleInbound` can throw on a session-store write failure, so an uncaught
    // throw here would unwind through a fold that already committed and report
    // its delivery as failed. Caught and turned into `false`, which is what
    // makes the failure cost one retry rather than a wrongly-failed,
    // already-applied send.
    //
    // The receipt witnesses the history/thread store commit. Rendering is
    // downstream and cannot turn an already-applied frame into a retry.
    deliverLocal: (frame, to) => {
      const projectId = this.sessionIndex.lookup(to.sessionId)?.projectId ?? null;
      if (projectId === null) return false;
      if (!this.cores.has(projectId)) {
        // The index answers for a COLD project from its snapshot, so the target
        // resolves before the core exists — and a false return holds the frame
        // rather than dropping it, which is what makes warming and letting the
        // coordinator retry sound.
        this.warmForInboundBus(projectId);
        return false;
      }
      try {
        return this.sessionBus.handleInbound(frame) === "applied";
      } catch (err) {
        log.warn(
          "session bus: local delivery to %s failed: %s",
          to.sessionId,
          err instanceof Error ? err.message : String(err),
        );
        return false;
      }
    },
    // The one human signal that lifts a no-progress halt — delegated to
    // the host-wide store so it can answer for a session this host is not
    // currently holding warm; see PairBudgetStore.clearHalt.
    clearHalt: (sessionId) => this.pairBudgetStore.clearHalt(sessionId),
    // The one budget for the machine, for the same reason there is one
    // coordinator: a pair is (sender, target) across every project, so a store
    // per core would let the same two sessions spend a fresh ceiling by
    // exchanging on a different project's stream.
    pairBudget: this.pairBudgetStore,
    send: (frame, ctx) =>
      this.busTransport?.send({
        to: ctx.to.machineId,
        id: ctx.messageId,
        kind: "message",
        body: frame,
        sentAt: ctx.sentAt,
        expiresAt: ctx.sentAt + BUS_MESSAGE_TTL_MS,
        role: "agent",
      }) ?? { sent: false, reason: "no-transport" },
  });

  /** The same-machine wake: start a session this host holds, resolved the
   *  same way `deliverLocal` resolves a delivery target — `sessionIndex` names
   *  the owning project, and only a WARM core (`this.cores`) is asked. A cold
   *  project (known but not open) answers false rather than being brought up:
   *  bringing up an unrelated project over a notify is a bigger blast radius
   *  than this wake was scoped to cover, so that case still falls through to
   *  the ordinary `NOT_RUNNING` refusal. */
  private startLocalSession(sessionId: string): boolean {
    const projectId = this.sessionIndex.lookup(sessionId)?.projectId ?? null;
    const entry = projectId ? this.cores.get(projectId) : undefined;
    if (!entry) return false;
    return entry.core.startSession(sessionId) !== false;
  }

  /**
   * Bring up a cold project a bus frame was addressed into, so the frame has
   * somewhere to land.
   *
   * Bounded the way the scheduler's launch is (`prepare`, above): the id must
   * be well-formed, the path must come from this host's OWN catalog rather than
   * from anything on the wire, and the folder must still exist. Opened `local`
   * for the same reason the scheduler does — nothing is driving it, and a core
   * that later needs a native binding is promoted rather than reopened.
   *
   * Deliberately NOT the rule {@link startLocalSession} follows. Waking a
   * session is a wake of something already running; this delivers a message the
   * target's own machine accepted, and holding it against a project the user
   * has merely closed is how an exchange goes quiet with nothing to say why.
   *
   * One open in flight per project, because the coordinator retries on a timer
   * and would otherwise start a second before the first finishes. Null when
   * there is nothing to open.
   */
  private warmProjectForBus(projectId: string): Promise<boolean> | null {
    const inFlight = this.busWarming.get(projectId);
    if (inFlight) return inFlight;
    if (!isSafeProjectId(projectId)) return null;
    const seen = this.seenProjects.get(projectId);
    if (!seen || !existsSync(seen.path)) return null;
    const opening = this.open(projectId, seen.path, "local")
      .then(() => true)
      .catch((err) => {
        log.warn(
          "session bus: could not open project %s for a bus delivery: %s",
          projectId,
          err instanceof Error ? err.message : String(err),
        );
        return false;
      })
      .finally(() => this.busWarming.delete(projectId));
    this.busWarming.set(projectId, opening);
    return opening;
  }

  /** Fire-and-forget warm for a synchronous caller that has already answered
   *  "held". */
  private warmForInboundBus(projectId: string): void {
    void this.warmProjectForBus(projectId);
  }

  /** Warm a project and wait for it, but never longer than
   *  `BUS_INBOUND_WARM_TIMEOUT_MS`. The answer is advisory: the store write that
   *  follows is durable whether or not the core came up. */
  private async warmForBusInbound(projectId: string): Promise<boolean> {
    if (this.cores.has(projectId)) return true;
    const opening = this.warmProjectForBus(projectId);
    if (!opening) return false;
    return await withTimeout(opening, BUS_INBOUND_WARM_TIMEOUT_MS, false);
  }

  /**
   * Gate and apply one verified message from another machine's bridge.
   *
   * The transport has already proved who sent it and that it is fresh and not a
   * duplicate; this is everything that needs this machine's own state. A
   * refusal here is terminal and is stored and acknowledged as such, so the
   * order matters: nothing that can be a matter of timing may refuse. A miss in
   * the session index before startup hydrate has finished reads exactly like an
   * unknown session, so it defers (no ack, the sender keeps retrying) instead of
   * ending the exchange for mail addressed to a session this machine has.
   */
  private async handleBusInbound(v: VerifiedInbound): Promise<InboundVerdict> {
    const refused = (code: string): InboundVerdict => ({ outcome: "refused", code });
    if (!this.remoteAccessPolicy.isEnabled()) return refused("REMOTE_ACCESS_OFF");
    // A response that matches no waiter (a late one, or one for a request that
    // timed out) is still acknowledged so the sender stops resending it.
    if (v.header.kind === "response") {
      const correlationId = v.header.correlationId;
      if (correlationId) this.busRequests?.onResponse(v.from, correlationId, v.body);
      return { outcome: "applied" };
    }
    if (v.header.kind === "request") return this.dispatchBusRequest(v);
    const parsed = BusMessageBodySchema.safeParse(v.body);
    if (!parsed.success) return refused("MALFORMED");
    const body = parsed.data;
    const selfId = this.controlPlaneRegistrationId;
    if (selfId === null) return { outcome: "defer" };
    // The sealed header is what the sender signed; the body names the same two
    // machines or one of them is lying about who this is for.
    if (body.from.machineId !== v.from || body.to.machineId !== selfId) return refused("HEADER_MISMATCH");
    // A lead context is one this machine's own session opened, so what arrives on
    // it is an answer to that session and not an agent reaching in.
    if (!this.agentReachPolicy.isEnabled() && !isLeadContext(body.to.sessionId, body.contextId)) {
      return refused("NOT_ALLOWED_AGENT_REACH");
    }
    if (!this.sessionIndex.hydrated) {
      await withTimeout(this.sessionIndexSettled, BUS_INBOUND_WARM_TIMEOUT_MS, undefined);
      if (!this.sessionIndex.hydrated) return { outcome: "defer" };
    }
    const projectId = this.sessionIndex.lookup(body.to.sessionId)?.projectId ?? null;
    if (projectId === null) return refused("UNKNOWN_PEER");
    // A stale remote mirror row can still name a lead or worker; neither takes bus frames.
    if (this.sessionIndex.isLeadContained(body.to.sessionId)) return refused("UNKNOWN_PEER");
    if (!this.cores.has(projectId)) await this.warmForBusInbound(projectId);
    try {
      return this.sessionBus.handleInbound(body) === "applied" ? { outcome: "applied" } : refused("UNKNOWN_PEER");
    } catch (err) {
      log.warn("session bus: applying a delivery to %s failed: %s", body.to.sessionId, err instanceof Error ? err.message : String(err));
      return { outcome: "defer" };
    }
  }

  /**
   * A bus request from another machine. The only methods served are those in
   * `request-policy.ts`, and the answer goes back to the asker as a
   * sealed response and nowhere else — this never reaches
   * `dispatchControlPlaneInbound`, whose replies are addressed to a phone's
   * peer session, not to a machine.
   *
   * The answer, error or not, is returned for the transport to store beside the
   * verdict, so a resend of the same request is answered from that record and
   * the method does not run twice.
   */
  private async dispatchBusRequest(v: VerifiedInbound): Promise<InboundVerdict> {
    const parsed = AbMessageSchema.safeParse(v.body);
    const req = parsed.success && parsed.data.type === "request" ? parsed.data : null;
    if (req === null || !isBusMethod(req.method)) return { outcome: "refused", code: "METHOD_NOT_ALLOWED" };
    // Keyed on the signed header's id, which is what the transport records the
    // verdict under; the body's own requestId is the sender's claim.
    const answer = (res: AbMessage): InboundVerdict => {
      // Stored beside the verdict for replay, so an oversized answer is replaced
      // here as well: a stored copy cut to fit would not parse.
      let json = JSON.stringify(res);
      if (Buffer.byteLength(json) > BUS_MAX_PLAINTEXT_BYTES) {
        res = tooLargeResponse(res);
        json = JSON.stringify(res);
      }
      this.busRequests?.respond(v.from, v.id, res, v.header.expiresAt);
      return { outcome: "applied", response: json };
    };
    const failure = (code: SessionBusErrorCode): InboundVerdict =>
      answer(createMessage("response", { requestId: req.requestId, ok: false, error: { code, message: refusalSentence(code) } }));
    // Charged before anything else: even a refusal costs a sealed response.
    if (!this.requestRate.take(v.from)) return failure("REQUEST_RATE");
    // The requester's role is what the account's directory says about the
    // machine the transport authenticated, never anything the request claims.
    const role = this.machineDirectory?.machine(v.from)?.orchestrator === true ? "orchestrator" : "agent";
    // Every request, the session-less card included: asked over the bus, the
    // asker is another machine's agent, and the card names this machine's
    // projects, remotes and branches at the price of git spawns.
    const verdict = busRequestVerdict({ method: req.method, role, level: this.effectiveReachLevel() });
    if (verdict !== "allow") return failure(verdict.code);
    if (req.method === CAPABILITY_CARD_METHOD) return answer(await this.handleCapabilityCardRpc(req));

    const method = req.method as BusParamsMethod;
    const params = BUS_PARAMS[method].safeParse(req.params ?? {});
    if (!params.success) return failure("BAD_PARAMS");
    const { projectId } = params.data;
    const succeed = (result: unknown): InboundVerdict =>
      answer(createMessage("response", { requestId: req.requestId, ok: true, result }));

    // The catalog and the id's shape are all that bound which project a request
    // may name; the path always comes from this host's own catalog.
    const seen = isSafeProjectId(projectId) ? this.seenProjects.get(projectId) : undefined;
    if (!seen || !existsSync(seen.path)) return failure("UNKNOWN_PROJECT");

    if (method === "sessions.list") {
      const listed = await this.handleSessionsListRpc({ ...req, params: { projectId } });
      const rows = listed.type === "response" && listed.ok ? (listed.result as { sessions: SessionEntry[] }).sessions : null;
      // The lead and its workers are not bus targets, so a peer never learns their ids.
      return rows
        ? succeed({ sessions: rows.filter((r) => !isLeadRow(r) && !leadOwned(r)).map(busSessionRow) })
        : failure("REQUEST_FAILED");
    }

    // Opened `local`, never remote or promoted: nothing is driving the core, and
    // the phone-facing project start must not be reused for another machine.
    if (!this.cores.has(projectId)) {
      try {
        await this.open(projectId, seen.path, "local");
      } catch (err) {
        log.warn("session bus: could not open project %s for a request: %s", projectId, err instanceof Error ? err.message : String(err));
        return failure("REQUEST_FAILED");
      }
    }
    const core = this.cores.get(projectId)?.core;
    if (!core) return failure("REQUEST_FAILED");

    switch (method) {
      case "project.start":
        return succeed({ projectId, started: true });
      case "session.create": {
        const { projectId: _p, ...spec } = BUS_PARAMS["session.create"].parse(params.data);
        const created = await core.createSessionForBus(spec);
        return created.ok ? succeed({ session: busSessionRow(created.session) }) : failure(created.code);
      }
      case "session.start": {
        const p = BUS_PARAMS["session.start"].parse(params.data);
        const started = await core.startSessionForBus(p.sessionId, p.initialPrompt);
        return started.ok ? succeed({ sessionId: p.sessionId }) : failure(started.code);
      }
      case "session.stop": {
        const p = BUS_PARAMS["session.stop"].parse(params.data);
        const stopped = await core.stopSessionForBus(p.sessionId);
        return stopped.ok ? succeed({ sessionId: p.sessionId }) : failure(stopped.code);
      }
      default:
        return failure("METHOD_NOT_ALLOWED");
    }
  }

  /** Whether agents on the account's other machines may reach this one: the
   *  local switch alone. */
  private effectiveReachLevel(): AgentReachLevel {
    return effectiveReachLevel(this.agentReachPolicy.isEnabled());
  }

  /** The responder side of a replayed request: the transport found it already
   *  answered, so the stored response is sent again rather than re-run. */
  private replayBusResponse(from: string, requestId: string, response: string, expiresAt: number): void {
    let body: AbMessage;
    try {
      body = JSON.parse(response) as AbMessage;
    } catch {
      return;
    }
    this.busRequests?.respond(from, requestId, body, expiresAt);
  }

  // The host-owned NativeHostConnection uses the BARE deviceUuid for its central
  // control identity (no projectId), advertises the project catalog there, and accepts
  // mobile-access-gated project verbs over its native control stream. Opened when remote
  // config is present; each authorized app has its own native session (concurrent
  // devices are supported). null until startRemoteControlPlane().
  private controlPlaneRelay: RemoteHostConnection | null = null;
  // retained to prevent GC of the bus before shutdown
  private controlPlaneBus: MessageBus | null = null;
  // Owns the periodic pushHeartbeat() cadence (started once, in
  // startRemoteControlPlane; cleared in shutdown()). unref'd so it never keeps
  // the process alive on its own — mirrors owner-watchdog.ts's idiom.
  private heartbeatTimer: ReturnType<typeof setInterval> | null = null;
  // Null when the keychain pair is missing or inconsistent; the machine then
  // never registers a bus key and no peer can seal to it.
  private busKey: BusKeyPair | null = null;
  private machineDirectory: MachineDirectory | null = null;
  private stopBusKeyWatch: (() => void) | null = null;
  private lastGrants: { orchestrator: boolean } | null = null;
  private lastBusKeyRegisterAt = Number.NEGATIVE_INFINITY;
  private busKeyRegistering = false;
  private scheduler: SchedulerService | null = null;
  private schedulerError: string | undefined;
  private readonly schedulerObservers = new Map<string, () => void>();
  private readonly memory = new HostMemory(
    resolveAbDir,
    () => [...this.seenProjects].map(([id, seen]) => ({ project_id: id, label: projectLabel(seen) })),
    (projectId) => this.seenProjects.has(projectId),
    () => this.sessionsWithoutMemory(),
  );
  private releaseMemoryGate: (() => void) | undefined;
  /** Every warm core's background git — status reads and fetches — runs
   *  through this one budget, so a dozen warm projects cannot spawn a dozen
   *  concurrent `git status`es, and one repository is fetched once. */
  private readonly gitScheduler = new GitScheduler();

  private sessionsWithoutMemory(): SessionWithoutMemory[] {
    const rows: SessionWithoutMemory[] = [];
    // A cold project has no core, so nothing is running there and walking `cores` is complete.
    for (const [projectId, entry] of this.cores) {
      const seen = this.seenProjects.get(projectId);
      // The remote RPC must not disclose a project outside the catalog.
      if (!seen) continue;
      for (const s of entry.core.listStartedWithoutMemory()) {
        rows.push({
          project_id: projectId,
          project_label: projectLabel(seen),
          session_id: s.id,
          name: s.name,
          ...(s.workStatus ? { work_status: s.workStatus } : {}),
          agent_session_resumable: s.agentSessionResumable,
        });
      }
    }
    return rows;
  }
  // Whether an `invalid_client` verdict may kill the process. Disarmed for the
  // duration of the boot-time control-plane start only — see start().
  private fatalRevokeArmed = true;
  // A revoke verdict landed while disarmed: these credentials are dead for the
  // life of this process, so retrying the remote start would only re-mint them.
  private remoteStartRevoked = false;
  private remoteStartTimer: ReturnType<typeof setTimeout> | null = null;
  private remoteStartFailures = 0;
  private remoteStartAttempt: Promise<void> | null = null;
  private remoteStartInFlight: Promise<void> | null = null;
  private stopping = false;

  constructor(private readonly opts: HostServerOptions) {
    this.releaseMemoryGate = setMemoryLaunchGate(() => this.memory.launchEnabled());
    // Watch the backing file so an external edit (e.g. `antgrid phones remove`)
    // reloads the shared store before the callback runs — push targeting and
    // `phones:list` read the refreshed in-memory `phones` array live. On top of
    // the reload we re-advertise to the currently-connected control-plane phone,
    // since the removed row may be the peer we were advertising to.
    // The fs.watch handle MUST be closed in shutdown() (see stopPhonesWatch).
    this.stopPhonesWatch = this.pairedPhonesStore.watch(() => {
      this.readvertiseToControlPlane();
    });
    this.pruneMissingSeenProjects();
    // Fire-and-forget: nothing on this host blocks on the session index being
    // ready, and a lookup that lands before this resolves gets its own
    // distinguishable log line (SessionBusSessionIndex.lookup) rather than
    // reading as a real addressing miss. A relay delivery that lands first waits
    // on `sessionIndexSettled` instead of reading the miss as final.
    //
    // The one machine-wide `resume()` waits for it: `resume()` resolves
    // `projectIdFor` through this same index, and a `resume()` that ran first
    // would read every cold project's on-disk session as unaddressable (a
    // warned miss, per the index's own doc) instead of re-arming its held
    // retries. `.finally` rather than chaining off the resolved promise: a
    // hydrate that fails for one project must not also cost every other project
    // its resume, so resume runs once the attempt SETTLES, not only once it
    // succeeds.
    this.sessionIndexSettled = this.sessionIndex
      .hydrate(resolveAbDir(), [...this.seenProjects].map(([id, seen]) => ({ id, label: seen.label })))
      .catch((err) => log.warn({ err }, "host: session index hydrate failed"))
      .finally(() => {
        this.sessionBus.resume();
      });
    // Separately, and deliberately not in that chain: this one spawns git per
    // project, and nothing the bus resumes is waiting on a repo key.
    void this.repoKeys
      .hydrate([...this.seenProjects].map(([id, seen]) => ({ id, path: seen.path })))
      .then((changed) => { if (changed) this.readvertiseToControlPlane(); })
      .catch((err) => log.warn({ err }, "host: repo key hydrate failed"));
  }

  /** Self-heal the hint catalog at startup: drop any entry whose folder no
   *  longer exists on disk (deleted temp dirs, moved/renamed projects). Without
   *  this the append-only catalog accumulates dead entries forever — they
   *  resurface in `projects.json` on every flush and clutter a phone's picker.
   *  Conservative: only `existsSync(path) === false` is pruned, so a project on
   *  a temporarily-unmounted drive is re-added on its next open, not lost
   *  silently. Best-effort persist; a flush failure leaves the in-memory prune
   *  intact (the read path already tolerates a stale file). */
  private pruneMissingSeenProjects(): void {
    let removedAny = false;
    for (const [id, seen] of this.seenProjects) {
      if (!existsSync(seen.path)) {
        this.seenProjects.delete(id);
        removedAny = true;
      }
    }
    if (removedAny) this.flushSeen();
  }

  /** Push a fresh `agent:projects` to the connected control-plane phone, if any.
   *  No-op when the control plane isn't open or no phone is connected. Recomputes
   *  from the live catalog + machine switch, so a `mobile-access:set` or a
   *  catalog change immediately updates the phone's picker. */
  private readvertiseToControlPlane(): void {
    const client = this.controlPlaneRelay;
    const bus = this.controlPlaneBus;
    if (!client || !bus) return;
    // No established session → nobody to tell; the next handshake advertises.
    if (!client.hasEstablishedSession()) return;
    this.sendProjectsAdvertisement(bus);
    this.sendToolsAdvertisement(bus);
  }

  /** TEST SEAM: install a control-plane bus + a fake connected peer, then run
   *  the exact re-advertise the file-watch callback runs. Lets the
   *  policy/catalog-change → re-advertise path be verified without standing up a
   *  live remote transport (the test fixture admits no real native peer). */
  readvertiseForTest(bus: MessageBus): void {
    this.controlPlaneBus = bus;
    this.controlPlaneRelay = {
      hasEstablishedSession: () => true,
      close: async () => {},
      recheckAuthorization: () => {},
    } as unknown as RemoteHostConnection;
    this.readvertiseToControlPlane();
  }

  /** The single machine-level phone registry shared across all cores. */
  get pairedPhones(): PairedPhonesStore {
    return this.pairedPhonesStore;
  }

  /** Bind the loopback control plane and publish host.json. Returns the bound
   *  port + token (also written to host.json). */
  async startControlPlane(): Promise<{ port: number; token: string }> {
    const token = randomBytes(32).toString("base64url");
    const listener = new ControlListener({ token, handler: (req) => this.handleControl(req),
      onPeerResume: () => this.notePeerResume() });
    await listener.start();
    this.control = listener;
    writeHostFile(hostFilePath(), {
      version: 1,
      pid: process.pid,
      controlPort: listener.port,
      token,
      startedAt: new Date().toISOString(),
      agentVersion: VERSION,
      ...(this.opts.ownerBuild ? { ownerBuild: this.opts.ownerBuild } : {}),
    });
    log.info(`host control plane ready on 127.0.0.1:${listener.port}; host.json written`);
    refreshInstalledHooks(resolveAbDir());
    // Open the always-on remote control plane only when the machine has remote
    // config (device auth + relay endpoints). Local-only hosts have no relay.
    // Best-effort: a control-plane open failure (e.g. the OAuth mint throwing in
    // ensureRemoteRuntime while offline) must NOT crash an otherwise-healthy
    // host — the loopback plane is already up and local cores still work — so
    // it is retried in the background instead.
    if (this.opts.remote) await this.attemptRemoteControlPlane();
    this.startScheduler();
    void this.warmLeadProjects().catch(() => {});
    this.memory.warm();
    return { port: listener.port, token };
  }

  /** Opens every catalog project with Lead work to resume, so its workers come
   *  back and its pushes and advert flow without anyone opening it. Pushes need
   *  no project stream (see ProjectCoreDeps.leadPushRemote). */
  private async warmLeadProjects(): Promise<void> {
    if (!leadEnabled(this.opts.env)) return;
    // The scan reads every catalog project's store synchronously; yielding first
    // keeps it off the start-up path the app's first requests are on.
    await new Promise<void>((resolve) => setImmediate(resolve));
    const candidates: Array<[string, SeenProject]> = [];
    for (const [id, seen] of this.seenProjects) {
      if (!isSafeProjectId(id) || !existsSync(seen.path) || this.cores.has(id)) continue;
      const load = loadLeadStore(resolveAbDir(), id);
      if (load.kind !== "ok") continue;
      const { tasks, workers } = load.state;
      const resumable = tasks.some((t) => t.state === "working" && !t.hold
        && (t.handOver?.step === "waiting" || t.handOver?.step === "restarting"
          || workers.some((w) => w.taskId === t.id && w.wantRunning && !w.gone)));
      // A wake on a task with no agent to resume would otherwise never fire after a restart.
      const wakeDue = tasks.some((t) => t.state === "working" && t.closedAt === undefined && t.wake !== undefined);
      if (resumable || wakeDue) candidates.push([id, seen]);
    }
    // Serial: opening them together would start every project's agents at once.
    for (const [id, seen] of candidates) {
      try {
        await this.open(id, seen.path, "local");
        log.info("host: warmed %s for its lead's work", id);
      } catch (err) {
        log.warn("host: lead warm-up of %s failed: %s", id, err instanceof Error ? err.message : String(err));
      }
    }
  }

  /** One start of the remote control plane, rescheduled on failure.
   *
   *  Disarmed across the attempt because the catch below CANNOT catch an
   *  `invalid_client` verdict: index.ts's onAuthRevoked calls process.exit, so
   *  the host would die here — after host.json and the ready marker have
   *  already gone out — and the app's supervisor would respawn it straight back
   *  into the same dead credential pair. A rotated-away OAuth client is the
   *  common way to reach this, so the loop would be permanent. The credentials
   *  are re-supplied by a respawn (local_host_warmup.dart), not by anything
   *  this process can do, so exiting buys nothing here; a revoke detected
   *  LATER, by token maintenance of a runtime that came up, stays fatal. */
  private attemptRemoteControlPlane(): Promise<void> {
    if (this.remoteStartAttempt) return this.remoteStartAttempt;
    const attempt = (async () => {
      this.fatalRevokeArmed = false;
      try {
        await this.startRemoteControlPlane();
        this.remoteStartFailures = 0;
      } catch (err) {
        this.scheduleRemoteStartRetry(err);
      } finally {
        this.fatalRevokeArmed = true;
      }
    })();
    this.remoteStartAttempt = attempt.finally(() => { this.remoteStartAttempt = null; });
    return this.remoteStartAttempt;
  }

  private scheduleRemoteStartRetry(err: unknown): void {
    const message = err instanceof Error ? err.message : String(err);
    if (this.stopping || this.controlPlaneRelay) return;
    if (this.remoteStartRevoked || err instanceof RemoteEnrollmentRequiredError) {
      log.warn("host: remote control plane failed to start (not retrying until respawned): %s", message);
      return;
    }
    const { baseMs, capMs } = this.opts.remoteStartRetryMs ?? REMOTE_START_RETRY_MS;
    const delayMs = Math.min(capMs, baseMs * 2 ** Math.min(this.remoteStartFailures, 16));
    this.remoteStartFailures++;
    log.warn("host: remote control plane failed to start, retrying in %dms: %s", delayMs, message);
    if (this.remoteStartTimer) clearTimeout(this.remoteStartTimer);
    this.remoteStartTimer = setTimeout(() => {
      this.remoteStartTimer = null;
      void this.attemptRemoteControlPlane();
    }, delayMs);
    this.remoteStartTimer.unref?.();
  }

  notePeerResume(): void {
    try { this.scheduler?.resume(); } catch { this.schedulerError = "Scheduler storage is unavailable"; }
    // The app regaining focus is the likeliest moment the network is back, so
    // a pending remote start retry runs now rather than out its backoff.
    if (this.remoteStartTimer) {
      clearTimeout(this.remoteStartTimer);
      this.remoteStartTimer = null;
      void this.attemptRemoteControlPlane();
    }
    if (this.controlPlaneRelay) {
      void this.controlPlaneRelay.noteResume().catch((error) =>
        log.warn("host: peer authorization refresh after resume failed: %s", String(error)));
    }
  }

  /** Open the host-owned NativeHostConnection using the
   *  bare deviceUuid for central authentication and native enrollment. It owns
   *  native payload sessions and project/preview streams. Its machine-level
   *  bus advertises the project catalog and dispatches mobile-access-gated verbs. */
  private startRemoteControlPlane(): Promise<void> {
    if (this.controlPlaneRelay) return Promise.resolve();
    // Shared so a background retry and a project open never build two clients.
    return this.remoteStartInFlight ??= this.openRemoteControlPlane().finally(() => {
      this.remoteStartInFlight = null;
    });
  }

  private async openRemoteControlPlane(): Promise<void> {
    const r = this.requireRemoteConfig();
    // Minted before the enrollment check: the runtime alone carries the tier
    // claim and heartbeat, which a host without a native enrollment still needs.
    await this.ensureRemoteRuntime();
    // Nothing below awaits, so this one check keeps a start that outlived
    // shutdown from opening a client nobody will close.
    if (this.stopping) throw new Error("host is shutting down");
    if (!r.auth.userId || !r.auth.endpointSecret) {
      throw new RemoteEnrollmentRequiredError("Remote transport requires a secure endpoint enrollment; sign in again");
    }
    const rt = this.remoteRuntime!;
    const bus = new MessageBus();
    const abDir = resolveAbDir();

    const buildClient = this.opts.remoteHostFactory ??
      ((options: NativeHostOptions) => new NativeHostConnection(options));
    const identity = { ...r.identity, deviceId: r.auth.deviceUuid };
    const getLicenseToken = () => Promise.resolve(rt.maint.getToken());
    const client = buildClient({
      central: {
        url: joinRelayWsPath(r.relayUrl),
        identity,
        abDir,
        onAuthRevoked: () => this.requireRemoteConfig().onAuthRevoked(),
        getLicenseToken,
        pairedPhones: this.pairedPhonesStore,
        onAuthenticated: () => this.pushHeartbeat(),
      },
      native: {
      enrollment: {
        accountId: r.auth.userId,
        deviceId: r.auth.deviceUuid,
        enrollmentId: r.auth.clientId,
      },
      endpointSecret: r.auth.endpointSecret,
      licenseApiUrl: r.licenseApiUrl,
      remoteAccessEnabled: () => this.remoteAccessPolicy.isEnabled(),
      // A terminal-stream open has no `project:start` to catalogue a
      // project through, so it consults this machine's own catalog directly —
      // the same bound `isSafeProjectId` pairs with everywhere else.
      projectCataloged: (projectId) => this.seenProjects.has(projectId),
      // Bare deviceUuid: one central control identity and one native endpoint
      // per machine; project cores attach as host-local native streams.
      identity,
      // A terminal relay LICENSE verdict tells the user to
      // re-enroll (index.ts writes auth_revoked + exits). SUPERSEDED never does.
      getLicenseToken,
      pairedPhones: this.pairedPhonesStore,
      // The always-on control plane is the registration a phone's autoOpen dials,
      // so it MUST keep the account inventory's relay_url/machine_name fresh —
      // otherwise the only writers are incidental promotion/remote-core heartbeats,
      // and a machine whose LAN IP changed advertises a dead relay_url (the phone
      // then dials the wrong address → AGENT_OFFLINE). The central client
      // fires onAuthenticated on every (re)connect, so this re-publishes the
      // current relayUrl each time the control plane comes up.
      onHandshakeComplete: () => {
        this.sendProjectsAdvertisement(bus);
        void this.sendToolsAdvertisement(bus);
        this.readvertiseToControlPlane();
      },
      // Native peer admission can complete without a fresh central event. Re-advertise
      // after the peer is reachable so a catalog update that raced native reconnect
      // is not left stale. Central reconnect and presence never close an
      // otherwise healthy native session.
      // No peer-disconnect hook is wired on purpose. A transient native disconnect is
      // NOT a revocation, and multiple apps hold independent peer sessions on this
      // host, so demoting here would tear down project bindings that OTHER
      // still-connected phones are actively using. Promotions are torn down only
      // by turning mobile access off (mobile-access:set → demoteAllPromoted) and
      // core lifecycle (stop / evict / shutdown). The native peer lifecycle owns
      // its bounded queues and reconnects independently of central control.
      },
    });

    bus.setInboundHandler((msg, channel, _source, peerId) => {
      // Admission is "this peer completed the session hello", checked PER
      // PEER now that a pre-establishment frame is no longer stopped by a
      // decrypt failure — any lease-authorized endpoint can reach this
      // dispatch with no session at all (see the pre-establishment drop in
      // PeerSessionOwner.receiveSessionRecord). Authorization is still the
      // machine switch, applied per verb, and the asking session names
      // itself, which is what lets `project:start` answer from THAT device's
      // capabilities.
      if (!peerId || client.peerSession(peerId) == null) return;
      this.dispatchControlPlaneInbound(msg, channel, bus, peerId);
    });
    client.setBus(bus);

    this.controlPlaneRelay = client;
    this.controlPlaneBus = bus;
    client.connect();
    log.info("host: native remote connection opened (device=%s)", client.deviceId);

    if (!this.machineDirectory) {
      this.busKey = loadBusKey(identity.busX25519PublicKey, identity.busX25519PrivateKey);
      if (!this.busKey) {
        log.warn("no usable bus key; this machine cannot receive cross-machine bus messages");
      }
      const directory = new MachineDirectory({
        licenseApiUrl: r.licenseApiUrl,
        getToken: getLicenseToken,
        selfDeviceId: r.auth.deviceUuid,
      });
      this.machineDirectory = directory;
      this.stopBusKeyWatch = directory.onChange(() => {
        this.registerBusKeyIfStale();
        this.noteGrantTransitions();
      });
      directory.start();
    }

    // A fresh transport per control plane start: it holds the pacing state and
    // the pending inbound chain of one socket's lifetime, and the handler below
    // is registered on this client only.
    this.busTransport?.stop();
    this.busRequests?.stop();
    this.directoryRefresher?.stop();
    this.remoteDirectory.setUnservedListener(null);
    this.onlinePeers.clear();
    const transport = new RelayBusTransport({
      selfDeviceId: () => r.auth.deviceUuid,
      signSeed: () => identity.ed25519PrivateKey ?? null,
      busKey: () => this.busKey,
      directory: this.machineDirectory!,
      link: () => this.controlPlaneRelay,
      remoteAccessEnabled: () => this.remoteAccessPolicy.isEnabled(),
      seen: this.busSeen,
      onInbound: (v) => this.handleBusInbound(v),
      onOutcome: (id, to, outcome) => {
        this.sessionBus.onTransportOutcome(id, to, outcome);
        this.busRequests?.onTransportOutcome(id, to, outcome);
      },
      onReplayResponse: (from, requestId, response, expiresAt) => this.replayBusResponse(from, requestId, response, expiresAt),
    });
    this.busTransport = transport;
    const directory = this.machineDirectory!;
    this.busRequests = new BusRequests({
      transport,
      selfRole: () => (directory.selfOrchestrator() ? "orchestrator" : "agent"),
    });
    const refresher = new DirectoryRefresher({
      directory,
      requests: this.busRequests,
      cache: this.remoteDirectory,
      online: () => this.onlinePeers,
      remoteAccessEnabled: () => this.remoteAccessPolicy.isEnabled(),
    });
    this.directoryRefresher = refresher;
    this.remoteDirectory.setUnservedListener(() => void refresher.kick());
    refresher.start();
    client.setBusHandler?.({
      onFrame: (frame) => transport.handleFrame(frame),
      onPresence: (peerId, online) => {
        if (!online) {
          this.onlinePeers.delete(peerId);
          return;
        }
        this.onlinePeers.add(peerId);
        this.sessionBus.retryNow({ machineId: peerId });
        this.busRequests?.retryNow(peerId);
        this.machineDirectory?.kick();
        void refresher.kick(peerId);
      },
      onAuthenticated: () => {
        transport.onAuthenticated();
        this.sessionBus.retryNow();
      },
    });

    // pushHeartbeat() was previously event-triggered only (onAuthenticated +
    // mobile-access mutations), so a long-lived, stably-connected bridge never
    // re-published relayUrl/machineName — a LAN IP change or rename stuck
    // around indefinitely. Give it the actual cadence the design describes.
    if (!this.heartbeatTimer) {
      const intervalMs = this.opts.heartbeatIntervalMs ?? HEARTBEAT_REFRESH_INTERVAL_MS;
      this.heartbeatTimer = setInterval(() => this.pushHeartbeat(), intervalMs);
      this.heartbeatTimer.unref?.();
    }
  }

  /** Build the project advertisement for the connected phone: the machine's
   *  whole catalog (seen hints ∪ warm cores), each tagged with whether it's
   *  DIALABLE — or NOTHING at all while mobile access is off. Every
   *  account-trusted phone sees the same list; the machine switch is the only
   *  thing that varies, which is why this takes no phone identity.
   *
   *  `running` here means "has a host-local native project binding" (the core's
   *  {@link ProjectCore.isRelayRegistered}), NOT merely "warm/open on the host".
   *  A desktop-open project that was never promoted is warm but has NO native project
   *  binding — advertising it `running:true` made the app wait on a stream the host
   *  never bound. So a warm-but-unpromoted core reads
   *  `running:false` until project:start promotes it and the binding is ready. The
   *  visibility filter still includes warm cores, so the project is listed — it's
   *  just flagged not-yet-dialable. (The desktop hub advertises plain warmth via
   *  `knownProjectsForHub`, which is a different question; keep them distinct.) */
  buildProjectsAdvertisement(): ProjectAdvertEntry[] {
    if (!this.remoteAccessPolicy.isEnabled()) return [];
    const warm = new Set(this.cores.keys());
    return [...new Set([...this.seenProjects.keys(), ...warm])]
      .map((id) => {
        const seen = this.seenProjects.get(id);
        const entry = this.cores.get(id);
        const dialable = entry?.core.isRelayRegistered() ?? false;
        // Live work status + running-session count for warm cores only. Cold
        // projects omit both (their agent PTY isn't alive → nothing "working");
        // the app falls back to `running` for those, reading them as done/offline.
        const gitRemote = this.repoKeys.advertised(id);
        const lead = entry?.core.leadAdvert;
        return { projectId: id, label: seen?.label, path: seen?.path, running: dialable, status: entry?.core.workStatus, runningSessions: entry?.core.workRunningCount, sessionStatuses: entry?.core.sessionWorkStatuses, sessionAttention: entry?.core.sessionAttention, lastActiveAt: seen?.lastActiveAt, gitRemote, ...(lead ? { lead } : {}) };
      });
  }

  /** All registered phones for the desktop mobile-devices hub. Reads the shared
   *  store live, so a CLI `phones remove` between calls is reflected. */
  listPairedPhones(): PairedPhoneSummary[] {
    return this.pairedPhonesStore.list().map((p) => ({
      phonePubkey: p.phonePubkey,
      phoneDeviceId: p.phoneDeviceId,
      label: p.label,
      pairedAt: p.pairedAt,
      lastSeenAt: p.lastSeenAt,
      stats: this.deviceStatsStore.get(p.phonePubkey),
    }));
  }

  /** The machine's known projects (warm cores ∪ seen-catalog hints) — the same
   *  catalog a phone is shown while mobile access is on. */
  knownProjectsForHub(): KnownProject[] {
    const warm = new Set(this.cores.keys());
    const ids = new Set<string>([...this.seenProjects.keys(), ...warm]);
    return [...ids].map((id) => {
      const seen = this.seenProjects.get(id);
      return { projectId: id, label: seen?.label, path: seen?.path, running: warm.has(id), lastActiveAt: seen?.lastActiveAt };
    });
  }

  private sendProjectsAdvertisement(bus: MessageBus): void {
    bus.publish(
      createMessage("agent:projects", {
        projects: this.buildProjectsAdvertisement(),
        // Read live (never captured) — same rule as the remoteAccessEnabled()
        // dep below: a mobile-access:set must be reflected by the very
        // re-advertise it triggers.
        remoteAccessEnabled: this.remoteAccessPolicy.isEnabled(),
      }),
      "control",
    );
  }

  /** Machine-level installed-tool catalog for the control plane. Not per-project
   *  — tools are a property of the machine, not of any project.
   *  `chatCapable` is stamped here so the wire is authoritative over which
   *  tools support Chat mode; the app falls back to its persisted agent catalog
   *  (fed by the sibling `agents` descriptor) only when this machine's advert
   *  hasn't answered.
   *  Deliberately still the PATH probe (AGENTS ∩ PATH): the registry-wide facts
   *  ride the sibling `agents` descriptor (buildAgentCatalog), because an app
   *  predating it would read a widened `tools[]` as "all of these are installed"
   *  and offer agents this machine cannot run. */
  async buildToolsAdvertisement(opts: DetectOptions & { refresh?: boolean } = {}) {
    return (await detectAvailableTools(opts)).map((t) => ({ ...t, chatCapable: isChatCapableTool(t.tool) }));
  }

  private async sendToolsAdvertisement(bus: MessageBus, refresh = false): Promise<void> {
    bus.publish(
      createMessage("agent:tools", {
        tools: await this.buildToolsAdvertisement({ refresh }),
        agents: buildAgentCatalog(),
      }),
      "control",
    );
  }

  private startScheduler(): void {
    if (this.scheduler || this.schedulerError || !this.opts.desktopOwned) return;
    try {
      this.scheduler = new SchedulerService({
        abDir: resolveAbDir(), desktopOwned: true,
        supportedAgents: async () => (await this.buildToolsAdvertisement())
          .map((tool) => ({ agentId: tool.tool, modes: schedulingModesForAgent(tool.tool) }))
          .filter((agent) => agent.modes.length > 0),
        prepare: async (schedule, _run, bind) => {
          // Execution is no longer tied to a device or the remote-access switch, so the catalog is the only
          // thing bounding which project a stored schedule may launch.
          const seen = isSafeProjectId(schedule.projectId) ? this.seenProjects.get(schedule.projectId) : undefined;
          if (!seen || !existsSync(seen.path)) throw new SchedulerLaunchError("PROJECT_UNAVAILABLE");
          await this.open(schedule.projectId, seen.path, "local");
          const core = this.cores.get(schedule.projectId)!.core;
          if (!this.schedulerObservers.has(schedule.projectId)) {
            this.schedulerObservers.set(schedule.projectId, core.observeScheduledSessions((event) => {
              try { this.scheduler?.observe(event); } catch { this.schedulerError = "Scheduler storage is unavailable"; }
            }));
          }
          const prepared = await core.prepareScheduledSession({
            scheduleId: schedule.id, name: schedule.name, agentId: schedule.agentId,
            mode: schedule.mode, approvalPolicy: schedule.approvalPolicy, workspace: schedule.workspace,
            baseBranch: schedule.baseBranch, checkoutId: schedule.checkoutId, chatMode: schedule.chatMode,
          }, async (identity) => { bind(identity); });
          return { ...prepared, deliverPrompt: () => prepared.deliverPrompt(schedule.prompt) };
        },
        stop: async (run) => {
          if (run.sessionId) await this.cores.get(run.projectId)?.core.stopScheduledSession(run.sessionId);
        },
        resolveChatModeCarryOver: async (schedule) => {
          if (!isSafeProjectId(schedule.projectId)) return undefined;
          return (await SessionManager.readLastUsedChatConfig(resolveAbDir(), schedule.projectId, schedule.agentId))?.mode;
        },
        releaseWorkspace: async (schedule) => {
          const store = new CheckoutStore(resolveAbDir(), schedule.projectId);
          const state = await store.read();
          if (!state.healthy) throw new Error("Cannot release schedule workspace ownership while checkout metadata is unavailable");
          for (const checkout of state.records.filter((c) => c.scheduleOwnerId === schedule.id)) {
            const core = this.cores.get(schedule.projectId)?.core;
            if (core) await core.releaseScheduleCheckout(schedule.id, checkout.id);
            else await store.releaseScheduleOwner(schedule.id, checkout.id);
          }
        },
      });
      this.scheduler.start();
    } catch {
      this.schedulerError = "Scheduler storage is unavailable or another desktop host owns this state directory";
    }
  }

  private async schedulerProjects(): Promise<{ projectId: string; label: string; isGitRepository: boolean }[]> {
    const projects = [];
    for (const [projectId, seen] of this.seenProjects) {
      if (!isSafeProjectId(projectId) || !existsSync(seen.path)) continue;
      const resolved = await resolveProject(seen.path);
      projects.push({ projectId, label: projectLabel(seen), isGitRepository: resolved.isGitRepository });
    }
    return projects;
  }

  /** Rewrites a wall-clock `runAt` in a scheduler request to epoch ms, in the zone the schedule is read in. */
  private withResolvedRunAt(method: string, raw: unknown): unknown {
    if (!raw || typeof raw !== "object") return raw;
    const params = raw as Record<string, unknown>;
    const resolve = (value: unknown, timezone: unknown) =>
      typeof value === "string" || typeof value === "number" ? resolveRunAt(value, typeof timezone === "string" ? timezone : "") : value;
    switch (method) {
      case "scheduler.preview": return "runAt" in params ? { ...params, runAt: resolve(params.runAt, params.timezone) } : params;
      case "scheduler.create": {
        const schedule = params.schedule;
        return schedule && typeof schedule === "object" && "runAt" in schedule
          ? { ...params, schedule: { ...schedule, runAt: resolve((schedule as Record<string, unknown>).runAt, (schedule as Record<string, unknown>).timezone) } }
          : params;
      }
      case "scheduler.update": {
        const patch = params.patch;
        if (!patch || typeof patch !== "object" || !("runAt" in patch)) return params;
        const fields = patch as Record<string, unknown>;
        let timezone = fields.timezone;
        if (typeof timezone !== "string") {
          const stored = this.scheduler?.schedules().find((schedule) => schedule.id === params.id);
          if (this.scheduler && !stored) throw new SchedulerRefusal("SCHEDULE_NOT_FOUND", "Schedule no longer exists");
          timezone = stored?.timezone;
        }
        return { ...params, patch: { ...fields, runAt: resolve(fields.runAt, timezone) } };
      }
      default: return params;
    }
  }

  private schedulerUnavailable(): SchedulerRefusal {
    return new SchedulerRefusal("SCHEDULER_UNAVAILABLE",
      this.schedulerError ?? "Scheduling requires a desktop-owned host; upgrade and open the target desktop app");
  }

  async schedulerRequest(method: string, rawParams?: unknown, author: SchedulerAuthor = { kind: "device", deviceId: null }): Promise<unknown> {
    const schema = SchedulerRequestSchemas[method];
    if (!schema) throw new Error("Unknown scheduler operation; upgrade the target bridge");
    const params = schema.parse(this.withResolvedRunAt(method, rawParams ?? {})) as Record<string, unknown>;
    if (method === "scheduler.capabilities") {
      const capabilities = this.scheduler ? await this.scheduler.capabilities() : {
        supported: false, timezone: Intl.DateTimeFormat().resolvedOptions().timeZone, agents: [],
        error: this.schedulerError ?? "Scheduled execution requires the target desktop app to remain open",
      };
      return { ...capabilities, projects: await this.schedulerProjects() };
    }
    if (!this.scheduler) throw this.schedulerUnavailable();
    switch (method) {
      case "scheduler.list": {
        // An app that predates one-offs parses `cron` as required, so a single cron-less row in `schedules` would
        // blank its whole Scheduler screen; one-offs travel in their own key that it never reads.
        const scheduler = this.scheduler;
        const all = scheduler.schedules();
        return { schedules: all.filter((s) => s.runAt === undefined).map((s) => ({ ...publicSchedule(s), upcoming: scheduler.upcoming(s) })), oneOffSchedules: all.filter((s) => s.runAt !== undefined).map(publicSchedule),
          projects: await this.schedulerProjects() };
      }
      case "scheduler.runs": return { runs: this.scheduler.runs(params.scheduleId as string | undefined) };
      case "scheduler.preview":
        return { occurrences: "runAt" in params ? [params.runAt as number] : this.scheduler.preview(params.cron as string, params.timezone as string) };
      case "scheduler.create": {
        const input = ScheduleInputSchema.parse(params.schedule);
        await this.validateScheduleProject(input.projectId, input.workspace);
        return { schedule: publicSchedule(await this.scheduler.create(input, { author })) };
      }
      case "scheduler.update": {
        const patch = SchedulePatchSchema.parse(params.patch);
        const current = this.scheduler.schedules().find((schedule) => schedule.id === params.id);
        if (!current) throw new SchedulerRefusal("SCHEDULE_NOT_FOUND", "Schedule no longer exists");
        await this.validateScheduleProject(patch.projectId ?? current.projectId, patch.workspace ?? current.workspace);
        return { schedule: publicSchedule(await this.scheduler.update(current.id, patch, { author })) };
      }
      case "scheduler.delete": await this.scheduler.delete(params.id as string); return {};
      case "scheduler.runNow": return { run: await this.scheduler.runNow(params.id as string) };
      case "scheduler.stop": await this.scheduler.stop(params.id as string); return {};
      default: throw new Error("Unknown scheduler operation");
    }
  }

  private async validateScheduleProject(projectId: string, workspace: string): Promise<void> {
    const seen = this.seenProjects.get(projectId);
    if (!isSafeProjectId(projectId) || !seen || !existsSync(seen.path)) throw new Error("Project is unavailable; open it from the desktop first");
    const project = await resolveProject(seen.path);
    if (workspace === "worktree" && (!project.isGitRepository || !WORKTREE_SESSIONS_SUPPORTED)) {
      throw new SchedulerRefusal("WORKTREE_UNSUPPORTED", "This project does not support sessions with their own worktree; choose the shared workspace");
    }
  }

  // ---- Agent-facing scheduler -------------------------------------------------------------------------------
  // The core proves which session is calling; every rule about what that session may do lives here and in the
  // service's guard, so the MCP process and the loopback route stay transport.

  /** A schedule runs ungated when its policy is bypass, its agent's own default does not prompt before tools, or it is
   *  a chat schedule pinned to a permission mode that is not known to prompt. A mode the registry does not list
   *  (discovered at runtime, or unknown) counts as ungated, the same as an unknown agent does elsewhere. So does a chat
   *  schedule still awaiting its carry-over: its mode is not known until the startup pass writes it, and the pass may
   *  well write an ungated one onto an edit judged before then. */
  private scheduleApprovalLevel(schedule: Pick<Schedule, "approvalPolicy" | "agentId" | "mode" | "chatMode" | "chatModeCarryOver">): "gated" | "ungated" {
    const spec = agentSpec(schedule.agentId);
    if (schedule.approvalPolicy === "bypass" || spec?.defaultApprovalGated === false) return "ungated";
    if (schedule.mode === "chat" && schedule.chatModeCarryOver === true) return "ungated";
    if (schedule.mode === "chat" && schedule.chatMode !== undefined
      && !spec?.chatPermissionModes?.some((m) => m.id === schedule.chatMode && m.gated)) return "ungated";
    return "gated";
  }

  /** The approval ceiling and project fence, run by the service in the synchronous window around the write. */
  private agentSchedulerGuard(caller: AgentCaller): SchedulerGuard {
    return ({ op, patchKeys, original, next }) => {
      // Re-asserted here because an app edit can move a schedule between projects while this request is awaiting.
      if ((original && original.projectId !== caller.projectId) || next.projectId !== caller.projectId) {
        throw new SchedulerRefusal("SCHEDULE_NOT_FOUND", "No schedule with that id in this project");
      }
      if (caller.approvalLevel === "ungated") return;
      const ceiling = new SchedulerRefusal("APPROVAL_CEILING",
        "This session runs with approval prompts, so it cannot create, change or run a schedule that would run without them "
        + "(approvalPolicy bypass, an agent whose default does not prompt, or a chat permission mode that approves tools without asking). It can still pause or delete such a schedule.");
      if (original && this.scheduleApprovalLevel(original) === "ungated") {
        // Judged on the keys the caller named: an extra key that repeats a stored value is still an edit.
        if (op === "update" && patchKeys.length === 1 && patchKeys[0] === "enabled" && next.enabled === false) return;
        throw ceiling;
      }
      if (this.scheduleApprovalLevel(next) === "ungated") throw ceiling;
    };
  }

  private stripRun(run: SchedulerRun, sessionNames: Map<string, string>): Record<string, unknown> {
    // A scheduled run's runtimeGeneration is its session's hook run id, which the hook endpoints accept.
    const { runtimeGeneration: _generation, checkoutId: _checkout, ...rest } = run;
    const name = run.sessionId ? sessionNames.get(run.sessionId) : undefined;
    return { ...rest, ...(name ? { sessionName: name } : {}) };
  }

  private sessionNamesFor(projectId: string): Map<string, string> {
    const names = new Map<string, string>();
    for (const entry of this.cores.get(projectId)?.core.listSessions(true) ?? []) names.set(entry.id, entry.name);
    return names;
  }

  private scheduleEcho(scheduler: SchedulerService, schedule: Schedule): Record<string, unknown> {
    let occurrences: number[];
    let perDay: number | undefined;
    if (schedule.runAt !== undefined) occurrences = [schedule.runAt];
    else {
      const upcoming = scheduler.preview(schedule.cron!, schedule.timezone);
      occurrences = upcoming.slice(0, 3);
      const gap = Math.min(...upcoming.slice(1).map((at, i) => at - upcoming[i]!));
      if (gap < 3_600_000) {
        // Counted rather than derived from the gap, since a list such as "0,5 * * * *" is uneven.
        const first = upcoming[0]!;
        perDay = nextOccurrences(schedule.cron!, schedule.timezone, first - 1, 1500).filter((at) => at < first + 86_400_000).length;
      }
    }
    return { ...(schedule.workspace === "worktree" && schedule.baseBranch ? { resolvedBaseBranch: schedule.baseBranch } : {}),
      occurrences, machineTimezone: scheduler.timezone, ...(perDay !== undefined ? { perDay } : {}) };
  }

  async schedulerRequestForAgent(caller: AgentCaller, method: SchedulerAgentMethod, params: Record<string, unknown>): Promise<Record<string, unknown>> {
    try {
      return await this.runSchedulerForAgent(caller, method, params);
    } catch (error) {
      if (error instanceof z.ZodError) {
        const fields = error.issues.map((issue) => {
          const path = issue.path.filter((part) => part !== "schedule" && part !== "patch").join(".");
          return path ? `${path}: ${issue.message}` : issue.message;
        });
        throw new SchedulerRefusal("INVALID_ARGUMENT", [...new Set(fields)].join("; "));
      }
      if (error instanceof SchedulerInvalidCronError) throw new SchedulerRefusal("SCHEDULER_INVALID_CRON", error.message);
      throw error;
    }
  }

  private async runSchedulerForAgent(caller: AgentCaller, method: SchedulerAgentMethod, params: Record<string, unknown>): Promise<Record<string, unknown>> {
    const scheduler = this.scheduler;
    if (method === "list") {
      if (!scheduler) {
        return { header: { available: false, reason: this.schedulerError ?? "Scheduled execution requires the desktop app to remain open",
          timezone: Intl.DateTimeFormat().resolvedOptions().timeZone, agents: [] }, schedules: [] };
      }
      const capabilities = await scheduler.capabilities();
      let rows: Record<string, unknown>[] = [];
      try {
        const runs = scheduler.runs().filter((run) => run.projectId === caller.projectId);
        const names = this.sessionNamesFor(caller.projectId);
        rows = scheduler.schedules().filter((s) => s.projectId === caller.projectId).map((schedule) => {
          const active = runs.find((run) => run.scheduleId === schedule.id && isActiveRun(run));
          const fired = schedule.firedRunId ? runs.find((run) => run.id === schedule.firedRunId) : undefined;
          return { ...publicSchedule(schedule), ...(active ? { activeRun: this.stripRun(active, names) } : {}),
            ...(fired ? { firedRun: this.stripRun(fired, names) } : {}) };
        });
      } catch { /* A storage fault is already reported through the header; the list is simply empty. */ }
      const reason = capabilities.error ?? (capabilities.supported ? undefined : "Scheduled execution requires the desktop app to remain open");
      return { header: { available: capabilities.supported, ...(reason ? { reason } : {}), timezone: capabilities.timezone, agents: capabilities.agents },
        schedules: rows };
    }
    if (!scheduler) throw this.schedulerUnavailable();
    const mutation = method !== "runs";
    if (mutation) {
      const launched = caller.scheduled
        || scheduler.runs().some((run) => run.sessionId === caller.sessionId && run.projectId === caller.projectId);
      if (launched) {
        throw new SchedulerRefusal("SCHEDULED_SESSION_READ_ONLY",
          "This session was launched by a schedule, so it can list schedules and runs but not change them.");
      }
    }
    const notFound = () => new SchedulerRefusal("SCHEDULE_NOT_FOUND", "No schedule with that id in this project");
    // Before any service call: delete releases the workspace, so a foreign id must never get that far.
    const owned = (id: unknown, includeDeleted = false): Schedule => {
      const found = typeof id === "string"
        ? (includeDeleted ? scheduler.store.schedules(true) : scheduler.schedules()).find((s) => s.id === id) : undefined;
      if (!found || found.projectId !== caller.projectId) throw notFound();
      return found;
    };
    const author: SchedulerAuthor = { kind: "agent", sessionId: caller.sessionId, sessionName: caller.sessionName };
    const guard = this.agentSchedulerGuard(caller);
    const { runId: _runId, ...args } = params;

    switch (method) {
      case "runs": {
        const scheduleId = args.scheduleId === undefined ? undefined : owned(args.scheduleId, true).id;
        const all = scheduler.runs(scheduleId).filter((run) => run.projectId === caller.projectId);
        const names = this.sessionNamesFor(caller.projectId);
        return { runs: all.slice(0, 20).map((run) => this.stripRun(run, names)), more: Math.max(0, all.length - 20) };
      }
      case "delete": {
        const schedule = owned(args.id);
        await scheduler.delete(schedule.id);
        return { deleted: schedule.id };
      }
      case "runNow": {
        const schedule = owned(args.id);
        const run = await scheduler.runNow(schedule.id, { guard });
        return { run: this.stripRun(run, this.sessionNamesFor(caller.projectId)) };
      }
      case "create": {
        const { dryRun, ...fields } = args;
        assertDryRunFlag(dryRun);
        if (fields.projectId !== undefined && fields.projectId !== caller.projectId) {
          throw new SchedulerRefusal("INVALID_ARGUMENT", "projectId: schedules are always created in the calling session's project");
        }
        const capabilities = await scheduler.capabilities();
        const agentId = (fields.agentId as string | undefined) ?? caller.agentId;
        const mode = (fields.mode as "terminal" | "chat" | undefined) ?? caller.mode;
        const schedulable = capabilities.agents.map((agent) => `${agent.agentId} (${agent.modes.join(", ")})`).join("; ") || "none";
        // Never substituted: running a different agent than the caller's would be a silent change of authority.
        if (agentId === undefined) {
          throw new SchedulerRefusal("AGENT_NOT_SCHEDULABLE", `This session does not run a registry agent, so name one. Schedulable: ${schedulable}`);
        }
        if (!capabilities.agents.some((agent) => agent.agentId === agentId && agent.modes.includes(mode))) {
          throw new SchedulerRefusal("AGENT_NOT_SCHEDULABLE", `${agentId} in ${mode} mode cannot be scheduled. Schedulable: ${schedulable}`);
        }
        const seen = this.seenProjects.get(caller.projectId);
        if (!isSafeProjectId(caller.projectId) || !seen || !existsSync(seen.path)) throw new Error("Project is unavailable; open it from the desktop first");
        const project = await resolveProject(seen.path);
        const workspace = (fields.workspace as "shared" | "worktree" | undefined)
          ?? (project.isGitRepository && WORKTREE_SESSIONS_SUPPORTED ? "worktree" : "shared");
        await this.validateScheduleProject(caller.projectId, workspace);
        let baseBranch = fields.baseBranch;
        if (workspace === "worktree" && baseBranch === undefined) {
          baseBranch = (await listLocalBranches(project.repoPath)).current ?? undefined;
          if (baseBranch === undefined) {
            throw new SchedulerRefusal("INVALID_ARGUMENT",
              "baseBranch: the project's main checkout is on a detached HEAD, so there is no branch to start the worktree from; pass baseBranch");
          }
        }
        const schedule = { ...fields, projectId: caller.projectId, agentId, mode, workspace, approvalPolicy: fields.approvalPolicy ?? "default",
          timezone: fields.timezone ?? capabilities.timezone, catchUp: fields.catchUp ?? "latest", enabled: fields.enabled ?? true,
          ...(baseBranch !== undefined ? { baseBranch } : {}) };
        const checked = SchedulerRequestSchemas["scheduler.create"]!.parse(this.withResolvedRunAt("scheduler.create", { schedule })) as { schedule: ScheduleInput };
        const created = await scheduler.create(checked.schedule, { author, guard, dryRun: dryRun === true, rejectDuplicateName: true });
        return { schedule: publicSchedule(created), echo: this.scheduleEcho(scheduler, created), saved: dryRun !== true };
      }
      case "update": {
        const { id, dryRun, ...patch } = args;
        assertDryRunFlag(dryRun);
        if ("projectId" in patch) throw new SchedulerRefusal("INVALID_ARGUMENT", "projectId: a schedule cannot move to another project");
        const current = owned(id);
        const checked = SchedulerRequestSchemas["scheduler.update"]!.parse(this.withResolvedRunAt("scheduler.update", { id: current.id, patch })) as { patch: SchedulePatch };
        await this.validateScheduleProject(current.projectId, checked.patch.workspace ?? current.workspace);
        const updated = await scheduler.update(current.id, checked.patch, { author, guard, dryRun: dryRun === true, rejectDuplicateName: true });
        return { schedule: publicSchedule(updated), echo: this.scheduleEcho(scheduler, updated), saved: dryRun !== true };
      }
      default: throw new Error("Unknown scheduler operation");
    }
  }

  async handleSchedulerRpc(req: RpcRequest, peerId?: string): Promise<AbMessage> {
    try {
      if (!peerId || !this.controlPlaneRelay?.peerSession(peerId)) throw new Error("An authenticated native machine session is required");
      if (!this.remoteAccessPolicy.isEnabled()) throw new Error("Remote access is disabled on this machine");
      const deviceId = baseSlotDeviceId(peerId);
      if (!await this.controlPlaneRelay.authorizeDevice?.(deviceId)) throw new Error("Device account authorization is unavailable");
      if (!this.remoteAccessPolicy.isEnabled()) throw new Error("Remote access is disabled on this machine");
      return createMessage("response", { requestId: req.requestId, ok: true, result: await this.schedulerRequest(req.method, req.params, { kind: "device", deviceId }) });
    } catch (error) {
      return createMessage("response", { requestId: req.requestId, ok: false,
        error: { code: schedulerErrorCode(error), message: error instanceof Error ? error.message : "Scheduler request failed" } });
    }
  }

  /** The gate on a phone's read or change of this machine's own stores. Returns
   *  the synchronous half, to be run again at the moment of use: the lease or
   *  the remote-access switch can change while the account check is pending. */
  private async authorizeNativeApp(peerId: string | undefined, refuse: (message: string) => Error): Promise<() => void> {
    const validate = () => {
      if (!peerId || !this.controlPlaneRelay?.isPeerAuthorized?.(peerId) || !this.remoteAccessPolicy.isEnabled()) {
        throw refuse("An authorized native machine connection with remote access enabled is required.");
      }
    };
    validate();
    if (!await this.controlPlaneRelay!.authorizeDevice?.(baseSlotDeviceId(peerId!))) {
      throw refuse("Device account authorization is unavailable.");
    }
    return validate;
  }

  async handleCustomInstructionsRpc(req: RpcRequest, peerId?: string): Promise<AbMessage> {
    try {
      const validate = await this.authorizeNativeApp(peerId, (message) => new CustomInstructionsError("FORBIDDEN", message));
      validate();
      const result = runCustomInstructionsRequest(resolveAbDir(), req.params);
      return createMessage("response", { requestId: req.requestId, ok: true, result });
    } catch (error) {
      return createMessage("response", { requestId: req.requestId, ok: false, error: customInstructionsFailure(error) });
    }
  }

  async handleMemoryRpc(req: RpcRequest, peerId?: string): Promise<AbMessage> {
    try {
      const validate = await this.authorizeNativeApp(peerId, (message) => new MemoryError("FORBIDDEN", message));
      const result = await this.memory.execute(() => { validate(); return { actor: "app" }; }, req.params);
      return createMessage("response", { requestId: req.requestId, ok: true, result });
    } catch (error) {
      return createMessage("response", { requestId: req.requestId, ok: false, error: memoryFailure(error) });
    }
  }

  /** Answer one control-plane RPC to the app session that ASKED, rather than to
   *  every established session on this machine.
   *
   *  `bus.publish` fans a response out to the desktop and the phone alike, and a
   *  client tells its own answer from a sibling's only by `requestId` — fine for
   *  a verb whose answer every session would have asked for anyway, wrong for
   *  any answer assembled from ONE asker's params. The session-bearing
   *  capability card is the loudest case — this machine's session titles and
   *  work status — but the quieter reason covers the rest: a client correlates a response by
   *  `requestId` alone, and those are per-transport counters that two devices
   *  attached to this bridge both start at zero, so a fanned answer can complete
   *  a DIFFERENT device's pending request with a payload it never asked for.
   *
   *  Falls back to the bus ONLY when the asker cannot be named — a loopback
   *  frame carries no peerId — so an answer is never lost to targeting. A named
   *  asker whose session has gone resolves to no recipient and the frame is
   *  dropped, which is correct: the asker it was assembled for left. Testing
   *  liveness first and falling back to the bus would broadcast exactly the
   *  answer that lost its reader. */
  private answerAsker(res: AbMessage, channel: Channel, bus: MessageBus, peerId?: string): void {
    if (peerId === undefined) {
      bus.publish(res, channel);
      return;
    }
    this.controlPlaneRelay?.sendOnChannel(res, channel, { kind: "peer", peerId });
  }

  /** Route one inbound control-plane frame from the paired phone: either the
   *  welcome-replay `state.snapshot` RPC or a project verb. Extracted from the
   *  bus inbound handler so the request/verb split is unit-testable without a
   *  native machine-control stream. `channel` is the bus channel the frame arrived
   *  on (always "control" here), echoed back on the RPC response. */
  dispatchControlPlaneInbound(
    msg: AbMessage,
    channel: Channel,
    bus: MessageBus,
    peerId?: string,
  ): void {
    // The app's RelayTransport.connect() fires a `state.snapshot` request to
    // seed its replay cache with the durable frames (agent:projects /
    // agent:tools) the control plane published at handshake. The control-plane
    // bus must answer it exactly like the data-plane bus (see agent-core.ts) or
    // the request times out (10s) and the phone's FIRST picker render shows no
    // tools/projects until an unrelated re-advertise. It exposes no authority
    // the handshake adverts didn't already grant this paired phone.
    if (msg.type === "request") {
      if (msg.method === "memory.request") {
        void this.handleMemoryRpc(msg, peerId)
          .then((res) => this.answerAsker(res, channel, bus, peerId));
        return;
      }
      if (msg.method === "customInstructions.request") {
        void this.handleCustomInstructionsRpc(msg, peerId)
          .then((res) => this.answerAsker(res, channel, bus, peerId));
        return;
      }
      if (msg.method.startsWith("scheduler.")) {
        void this.handleSchedulerRpc(msg, peerId)
          .then((res) => this.answerAsker(res, channel, bus, peerId));
        return;
      }
      // RECOMPUTE the adverts fresh before answering — the snapshot is the
      // phone's pull, and it fires only once the phone is fully connected,
      // which is STRICTLY later than the handshake push. If that push ran
      // before the catalog was ready it cached an empty `agent:projects`, and
      // replay alone would faithfully echo the empty frame forever (the bus's
      // payload-dedup also suppresses an identical re-push). Re-publishing here
      // updates the replay cache that dispatchRpc then reads; an unchanged
      // payload is still a cheap no-op.
      if (msg.method === "state.snapshot" && snapshotAsksFor(msg.params, ["agent:projects", "agent:tools"])) {
        this.sendProjectsAdvertisement(bus);
        // A failed scan still answers, with whatever tools advert the cache
        // holds. Left unanswered, the phone keeps checking until the pull's
        // own deadline (70 s); answered without tools, it can offer Retry.
        void this.sendToolsAdvertisement(bus, true)
          .catch((err) => log.warn("state.snapshot discovery failed: %s", err))
          .then(() => dispatchRpc(bus, msg))
          .then((res) => this.answerAsker(res, channel, bus, peerId))
          .catch((err) => log.warn("state.snapshot answer failed: %s", err));
        return;
      }
      if (msg.method === "sessions.list") {
        // Gated, core-free session peek — handled HERE (not in the generic
        // dispatchRpc) because authz needs the host's mobile-access policy and
        // seen-catalog, which dispatchRpc's (bus, params) signature can't see.
        // Async: the handler reads sessions.json off the event loop (see
        // SessionManager.readPersisted), so answer on resolve.
        void this.handleSessionsListRpc(msg)
          .then((res) => this.answerAsker(res, channel, bus, peerId))
          .catch((err) => log.warn("sessions.list handler threw: %s", err));
        return;
      }
      if (msg.method === "sessions.delete") {
        void this.handleSessionsDeleteRpc(msg, peerId)
          .then((res) => this.answerAsker(res, channel, bus, peerId))
          .catch((err) => log.warn("sessions.delete handler threw: %s", err));
        return;
      }
      if (msg.method === "git.branches") {
        void this.handleGitBranchesRpc(msg)
          .then((res) => this.answerAsker(res, channel, bus, peerId))
          .catch((err) => log.warn("git.branches handler threw: %s", err));
        return;
      }
      if (msg.method === "git.remote-state") {
        void this.handleGitRemoteStateRpc(msg)
          .then((res) => this.answerAsker(res, channel, bus, peerId))
          .catch((err) => log.warn("git.remote-state handler threw: %s", err));
        return;
      }
      if (msg.method === "machine.capability-card") {
        void this.handleCapabilityCardRpc(msg)
          .then((res) => this.answerAsker(res, channel, bus, peerId))
          .catch((err) => log.warn("machine.capability-card handler threw: %s", err));
        return;
      }
      if (msg.method === "git.checkout") {
        void this.handleGitCheckoutRpc(msg)
          .then((res) => this.answerAsker(res, channel, bus, peerId))
          .catch((err) => log.warn("git.checkout handler threw: %s", err));
        return;
      }
      void dispatchRpc(bus, msg).then((res) => this.answerAsker(res, channel, bus, peerId));
      return;
    }
    // Dispatch the verb (Task 4.4) and feed its FAILURE back to the phone as a
    // control:result so a rejected start (NOT_ALLOWED/UNKNOWN_PROJECT/OPEN_FAILED)
    // isn't silently dropped. Success re-advertises agent:projects inside the
    // handler, so we only publish on !ok. `.catch` guards an unexpected throw.
    void this.handleControlPlaneVerb(msg, bus, peerId)
      .then((res) => {
        if (!res.ok) {
          // projectId lets the phone fail the exact pending project open
          // (MachineSession keys its pending project open by projectId)
          // instead of guessing.
          const projectId = "projectId" in msg && typeof msg.projectId === "string" ? msg.projectId : undefined;
          bus.publish(
            createMessage("control:result", { ok: false, verb: msg.type, projectId, error: res.error }),
            "control",
          );
        }
      })
      .catch((err) => log.warn("control-plane verb handler threw: %s", err));
  }

  /** Handle a desktop mobile-devices-hub verb over the loopback control plane.
   *  The bridge is the single writer of paired-phones.json — the app NEVER
   *  writes it directly.
   *
   *  `phones:unpair` drops the phone's identity/push row and re-advertises. It
   *  is NOT a revocation: admission is the account inventory, so the next
   *  client-hello from that device recreates the row. Revoking a device means
   *  signing it out of the account, or turning this machine's mobile access
   *  off for every phone. */
  async handlePhonesVerb(req: ControlRequest): Promise<ControlResponse> {
    switch (req.type) {
      case "phones:list":
        return { id: req.id, ok: true, type: "phones:list", phones: this.listPairedPhones(), knownProjects: this.knownProjectsForHub() };
      case "phones:unpair": {
        this.pairedPhonesStore.remove(req.phonePubkey);
        this.readvertiseToControlPlane();
        return { id: req.id, ok: true, type: "phones:unpair" };
      }
      default:
        return { id: req.id, ok: false, error: { code: "UNKNOWN_VERB", message: `not a phones verb: ${(req as ControlRequest).type}` } };
    }
  }

  /** Handle the machine mobile-access switch over the loopback control plane.
   *  The bridge is the single writer of mobile-access-policy.json, and this
   *  verb is its only mutation path (the store has no fs watcher).
   *
   *  Turning it OFF is machine-wide and immediate: every promoted native project binding is
   *  torn down, so no project is left dialable. The central control socket stays
   *  registered — this switch is authorization, not presence — but the catalog
   *  goes empty and every project verb is rejected. */
  async handleRemoteAccessVerb(req: ControlRequest): Promise<ControlResponse> {
    switch (req.type) {
      case "mobile-access:get":
        return { id: req.id, ok: true, type: "mobile-access:get", enabled: this.remoteAccessPolicy.isEnabled() };
      case "mobile-access:set": {
        const changed = this.remoteAccessPolicy.setEnabled(req.enabled);
        if (changed && !req.enabled) {
          for (const entry of this.cores.values()) entry.core.revokeClipboardAccess();
          this.controlPlaneRelay?.recheckAuthorization();
          // The mirror deliberately SURVIVES this: it holds what peers
          // offered about themselves, and turning this machine's own door
          // shut is not a reason to forget who is out there — a session here
          // may still open an exchange, and OPENING one is the half no thread
          // row can stand in for (`session-bus/api.ts`), so
          // dropping the rows would leave it refused `PEER_UNREACHABLE` for
          // peers that are answering perfectly.
          this.demoteAllPromoted();
        }
        if (changed) {
          // The advert derives from the switch, and `Device.mobileAccessEnabled`
          // in the account inventory must not lag until the next reconnect.
          this.readvertiseToControlPlane();
          this.pushHeartbeat();
        }
        return { id: req.id, ok: true, type: "mobile-access:set", enabled: this.remoteAccessPolicy.isEnabled() };
      }
      default:
        return { id: req.id, ok: false, error: { code: "UNKNOWN_VERB", message: `not a mobile-access verb: ${(req as ControlRequest).type}` } };
    }
  }

  /** The subordinate half of the agent-reach gate (`agent-reach-policy.ts`):
   *  whether an agent on another of this account's machines may see what runs
   *  here and reach into it.
   *
   *  INBOUND ONLY, and deliberately not symmetric. Turning it off does not empty
   *  this machine's mirror of its peers and does not stop an agent here opening
   *  an exchange with one: what a peer discloses is that peer's user's decision,
   *  answered by that machine's own copy of this bit. An answer arriving on a
   *  context this machine LEADS is not an interruption — something here asked
   *  for it — so it is not what this gate refuses.
   *
   *  Nothing is clawed back either. What peers already mirrored about this
   *  machine expires on their own TTL; nothing here can reach in to clear it,
   *  and nothing pretends to. */
  async handleAgentReachVerb(req: ControlRequest): Promise<ControlResponse> {
    switch (req.type) {
      case "agent-reach:get":
        return { id: req.id, ok: true, type: "agent-reach:get", enabled: this.agentReachPolicy.isEnabled(), level: this.effectiveReachLevel() };
      case "agent-reach:set": {
        this.agentReachPolicy.setEnabled(req.enabled);
        return { id: req.id, ok: true, type: "agent-reach:set", enabled: this.agentReachPolicy.isEnabled(), level: this.effectiveReachLevel() };
      }
      default:
        return { id: req.id, ok: false, error: { code: "UNKNOWN_VERB", message: `not an agent-reach verb: ${(req as ControlRequest).type}` } };
    }
  }

  /** Reads and lowers this machine's orchestrator grant on web.
   *  There is no raise: that needs the owner's account session, and a credential
   *  that lives on this machine must not be able to elevate it. A lower asks the
   *  directory to refresh so the change takes effect without waiting out the
   *  cadence. */
  async handleBusGrantsVerb(req: ControlRequest): Promise<ControlResponse> {
    if (req.type !== "bus-grants:get" && req.type !== "bus-grants:lower") {
      return { id: req.id, ok: false, error: { code: "UNKNOWN_VERB", message: `not a bus-grants verb: ${(req as ControlRequest).type}` } };
    }
    const r = this.remoteConfig();
    if (!r) return { id: req.id, ok: false, error: { code: "NOT_SIGNED_IN", message: "this machine is not signed in to an account" } };
    let rt: RemoteRuntime;
    try {
      rt = await this.ensureRemoteRuntime();
    } catch {
      return { id: req.id, ok: false, error: { code: "WEB_UNREACHABLE", message: "could not reach the account service (WEB_UNREACHABLE)" } };
    }
    const base = { licenseApiUrl: r.licenseApiUrl, getToken: rt.maint.getToken, ...(this.opts.fetchFn ? { fetchFn: this.opts.fetchFn } : {}) };
    let result: SessionBusGrantsResult;
    if (req.type === "bus-grants:get") {
      result = await getSessionBusGrants(base);
    } else {
      result = await lowerSessionBusGrants({ ...base, patch: { orchestrator: false } });
    }
    if (!result.ok) {
      // The code rides in the message too: the CLI prints only the message, and
      // a 403, a 429 and an outage call for different next steps.
      if (result.status === null) {
        return { id: req.id, ok: false, error: { code: "WEB_UNREACHABLE", message: "could not reach the account service (WEB_UNREACHABLE)" } };
      }
      const code = `WEB_${result.status}`;
      return { id: req.id, ok: false, error: { code, message: `the account service refused the request (${code})` } };
    }
    if (req.type === "bus-grants:lower") this.machineDirectory?.kick();
    return {
      id: req.id, ok: true, type: req.type, grants: result.grants,
      reachEnabled: this.agentReachPolicy.isEnabled(), level: this.effectiveReachLevel(),
    };
  }

  /** One warn when the grant goes from off to on. Raising
   *  happens in the app under the owner's account session, so this is the trace
   *  that a machine was elevated. */
  private noteGrantTransitions(): void {
    const self = this.machineDirectory?.current()?.self;
    if (!self) return;
    if (this.lastGrants) {
      if (!this.lastGrants.orchestrator && self.orchestrator) log.warn({ grant: "orchestrator" }, "session bus grant raised");
    }
    this.lastGrants = { orchestrator: self.orchestrator };
  }

  /** Answer the drawer's `sessions.list` control-plane RPC: a gated, core-free
   *  session-list peek. Reads the persisted sessions.json directly — no
   *  project:start, no native payload connection, no side effect of running a stopped
   *  project's startup terminals. Returns a `response` envelope mirroring
   *  dispatchRpc's shape so the app correlates by requestId unchanged. */
  async handleSessionsListRpc(req: RpcRequest): Promise<AbMessage> {
    const parsed = SessionsListParams.safeParse(req.params ?? {});
    if (!parsed.success) {
      return createMessage("response", {
        requestId: req.requestId, ok: false,
        error: { code: "E_BAD_PARAMS", message: parsed.error.issues.map((i) => i.message).join("; ") },
      });
    }
    const { projectId, includeArchived } = parsed.data;
    // SECURITY: reject path separators / dot dirs / hidden names so projectId
    // can never escape or target a dotfile under agents/. Shape only — the
    // catalog lookup below is what confines it to a real project.
    if (!isSafeProjectId(projectId)) {
      return createMessage("response", {
        requestId: req.requestId, ok: false,
        error: { code: "E_BAD_PARAMS", message: "invalid projectId" },
      });
    }
    // SECURITY: same gate as project:start — with mobile access off a phone
    // sees nothing of this machine.
    if (!this.remoteAccessPolicy.isEnabled()) {
      return createMessage("response", {
        requestId: req.requestId, ok: false,
        error: { code: "NOT_ALLOWED", message: "mobile access is disabled on this machine" },
      });
    }
    // SECURITY: the machine switch is machine-wide, so the seen catalog is the
    // ONLY thing bounding WHICH project this reads. Without it any
    // separator-free id would be accepted and `agents/<anything>/sessions.json`
    // read off disk.
    if (!this.seenProjects.has(projectId)) {
      return createMessage("response", {
        requestId: req.requestId, ok: false,
        error: { code: "UNKNOWN_PROJECT", message: "no such project on this machine" },
      });
    }
    // A WARM core (open/promoted) owns the live PTY/chat state — delegate so the
    // peek reports true per-session `running`; a stopped project has no warm core
    // and its disk file is authoritative (every session genuinely not-running).
    // listSessions returns null when the core hasn't finished initializing yet
    // (pre-handshake), in which case fall back to disk exactly as for a cold core.
    // Mirrors handleSessionsDeleteRpc's warm-core-vs-disk routing.
    const entry = this.cores.get(projectId);
    const liveSessions = entry?.core.listSessions(includeArchived ?? false);
    const sessions = liveSessions ?? await SessionManager.readPersisted(resolveAbDir(), projectId, includeArchived);
    return createMessage("response", { requestId: req.requestId, ok: true, result: { sessions } });
  }

  /** Answer the Recent tab's `sessions.delete` control-plane RPC: gated session
   *  delete. A WARM core (promoted/open) is delegated to its live
   *  SessionManager so in-memory state and sessions.json stay consistent; a
   *  STOPPED project is mutated on disk via SessionManager.deletePersisted. Never
   *  warms a stopped core just to delete.
   *
   *  With an `idempotencyKey`, a success is remembered and a retry is answered
   *  from it (re-stamped with the retry's requestId) instead of deleting again.
   *  The gates run first on every attempt, so a replay never outlives the
   *  machine switch or the catalog entry that allowed the original. */
  async handleSessionsDeleteRpc(req: RpcRequest, peerId?: string): Promise<RpcResponse> {
    const gate = this.gateSessionsDelete(req);
    if (!gate.ok) return gate.refusal;
    const key = readIdempotencyKey(req);
    if (key === undefined) return this.runSessionsDelete(req, gate.params);

    // Every param that changes what gets deleted is in the key: a retry that
    // escalates the confirm ladder (force, deleteBranch) is a different action
    // and must run, not be answered with the rung below's reply.
    const { projectId, sessionId, force, removeCheckout, deleteBranch } = gate.params;
    // The caller is in it too: another device that happens to pick the same
    // key must not be answered from this one's reply.
    const cacheKey = [peerId ?? "", projectId, sessionId, force === true, removeCheckout === true, deleteBranch === true, key].join("\0");
    const claim = this.controlPlaneReplies.claim(cacheKey);
    if (claim.state === "done") return restampResponse(claim.reply, req.requestId);
    if (claim.state === "inflight") {
      const reply = await claim.reply;
      // The leader cached nothing (it was refused or failed), so this attempt
      // is its own action: gated and claimed afresh.
      if (!reply) return this.handleSessionsDeleteRpc(req, peerId);
      // The wait can span a switch flip or a forgotten project; a joiner is a
      // replay too and must be refused exactly as a done hit would be.
      const regate = this.gateSessionsDelete(req);
      return regate.ok ? restampResponse(reply, req.requestId) : regate.refusal;
    }
    try {
      const res = await this.runSessionsDelete(req, gate.params);
      // Only a success is cached. A refusal (WORKTREE_DIRTY, ...) or a failure
      // must reach the retry fresh, or the confirm ladder and a transient
      // DELETE_FAILED would be replayed for ten minutes.
      if (res.ok) claim.settle(res);
      return res;
    } finally {
      // A no-op after settle; frees the key if the run was refused or threw.
      claim.release();
    }
  }

  private gateSessionsDelete(
    req: RpcRequest,
  ): { ok: true; params: z.infer<typeof SessionsDeleteParams> } | { ok: false; refusal: RpcResponse } {
    const refuse = (code: string, message: string) =>
      ({ ok: false, refusal: createMessage("response", { requestId: req.requestId, ok: false, error: { code, message } }) }) as const;
    const parsed = SessionsDeleteParams.safeParse(req.params ?? {});
    if (!parsed.success) return refuse("E_BAD_PARAMS", parsed.error.issues.map((i) => i.message).join("; "));
    const { projectId } = parsed.data;
    // SECURITY: shape check only (no separators / dot dirs / hidden names) —
    // the catalog lookup below is what confines it to a real project.
    if (!isSafeProjectId(projectId)) return refuse("E_BAD_PARAMS", "invalid projectId");
    if (!this.remoteAccessPolicy.isEnabled()) return refuse("NOT_ALLOWED", "mobile access is disabled on this machine");
    // SECURITY: load-bearing, and more so here than on the read path — this verb
    // DELETES. The machine switch says whether any project is reachable; only
    // the seen catalog says which ids exist, so without this an unknown
    // separator-free id would mutate `agents/<anything>/sessions.json`.
    if (!this.seenProjects.has(projectId)) return refuse("UNKNOWN_PROJECT", "no such project on this machine");
    return { ok: true, params: parsed.data };
  }

  /** The delete itself; callers must have passed `gateSessionsDelete`. */
  private async runSessionsDelete(
    req: RpcRequest,
    { projectId, sessionId, force, removeCheckout, deleteBranch }: z.infer<typeof SessionsDeleteParams>,
  ): Promise<RpcResponse> {
    const entry = this.cores.get(projectId);
    let deleted: boolean;
    // BOTH branches sit inside the try: an isolated session refuses deletion
    // (WORKTREE_DIRTY/WORKTREE_UNPUSHED) exactly as readily when its project is
    // warm, and the caller at the `sessions.delete` dispatch only logs a
    // rejected promise — it publishes no frame — so a throw escaping here is a
    // phone RPC that never answers at all rather than one that says why.
    try {
      if (entry) {
        // Warm core owns sessions.json — delegate so the live state + disk + any
        // connected peers stay in sync (kills the PTY, emits session:updated).
        deleted = await entry.core.deleteSession(sessionId, { force, removeCheckout, deleteBranch });
      } else {
        deleted = await this.deleteColdSession(projectId, sessionId, { force, removeCheckout, deleteBranch });
      }
    } catch (error) {
      if (error instanceof WorktreeError || error instanceof LeadRefusal) {
        return createMessage("response", {
          requestId: req.requestId, ok: false,
          error: { code: error.code, message: error.message },
        });
      }
      // Anything else is unexpected, and the generic reply below carries none of
      // it — this is the only trace a support bundle will have of what actually
      // failed (an EPERM/EBUSY sessions.json write, a corrupt entry).
      log.warn("sessions.delete failed for %s/%s: %s", projectId, sessionId, error instanceof Error ? (error.stack ?? error.message) : String(error));
      return createMessage("response", {
        requestId: req.requestId, ok: false,
        error: { code: "DELETE_FAILED", message: "Could not delete this session." },
      });
    }
    return createMessage("response", { requestId: req.requestId, ok: true, result: { deleted } });
  }

  /** The Capability Card: OS plus one repo entry per project. It reads
   *  the seen-projects catalog rather than a warm core, so it answers for COLD
   *  projects — which is what "the card exists before any agent runs" means. An
   *  id the catalog does not hold is OMITTED from `projects` rather than failing
   *  the request: the dialog asks about a catalog it was advertised, and one
   *  stale id must not blank the card for every other project.
   *
   *  `includeSessions` widens the answer with the session half of the
   *  directory: `sessions` (possibly `[]`)
   *  is present iff it was asked AND honoured — that presence is the only
   *  signal a caller has that it is talking to a bridge old enough not to
   *  know the flag, so an unasked card must never carry the key. */
  async handleCapabilityCardRpc(req: RpcRequest): Promise<AbMessage> {
    const parsed = CapabilityCardParams.safeParse(req.params ?? {});
    if (!parsed.success) {
      return createMessage("response", {
        requestId: req.requestId,
        ok: false,
        error: { code: "E_BAD_PARAMS", message: parsed.error.issues.map((i) => i.message).join("; ") },
      });
    }
    const { projectIds, repoKeys, includeSessions } = parsed.data;
    if (projectIds?.some((id) => !isSafeProjectId(id))) {
      return createMessage("response", {
        requestId: req.requestId,
        ok: false,
        error: { code: "E_BAD_PARAMS", message: "invalid projectId" },
      });
    }
    if (!this.remoteAccessPolicy.isEnabled()) {
      return createMessage("response", {
        requestId: req.requestId,
        ok: false,
        error: { code: "NOT_ALLOWED", message: "mobile access is disabled on this machine" },
      });
    }
    // The disclosure half of the agent-reach gate. Only the SESSION-bearing
    // card is gated: the repo/OS half answers a device the user is holding,
    // where remote access is
    // the whole question, while `sessions` is this machine's own titles and work
    // status assembled for another machine's AGENT.
    //
    // Refused rather than answered without the key. Omitting `sessions` is
    // already how a bridge too old to know the flag degrades, and reusing it
    // here would tell the asker "that machine cannot say" when the truth is
    // "that machine will not".
    //
    // Its OWN code, not the plain NOT_ALLOWED the remote-access gate above
    // returns: both refusals travel to an agent as one line of prose naming a
    // switch, and a machine whose remote access is on has nothing to fix where
    // that line would send them. An app too old to know this code buckets it
    // with the other refusals it cannot read, which is a weaker answer than
    // this one and never a wrong one.
    if (includeSessions && !this.agentReachPolicy.isEnabled()) {
      return createMessage("response", {
        requestId: req.requestId,
        ok: false,
        error: { code: "NOT_ALLOWED_AGENT_REACH", message: "agent reach is disabled on this machine" },
      });
    }
    const targets: CapabilityCardTarget[] = [];
    for (const projectId of projectIds ?? this.recentSeenProjectIds()) {
      const seen = this.seenProjects.get(projectId);
      if (!seen?.path) continue;
      targets.push({ projectId, path: seen.path, label: seen.label });
    }
    if (!includeSessions) {
      const scoped = repoKeys === undefined ? targets : await filterByRepoKeys(targets, repoKeys);
      return createMessage("response", {
        requestId: req.requestId,
        ok: true,
        result: await readCapabilityCard(scoped),
      });
    }
    // Session-bearing first: it is a synchronous read of memory already held,
    // where the repo-key filter can spawn git — so the probe budget is only
    // ever spent on a project this response could still carry a row for.
    const bearing = targets.filter((t) => directoryRowsFor(this.sessionIndex, t.projectId).length > 0);
    const keyed = repoKeys === undefined ? bearing : await filterByRepoKeys(bearing, repoKeys);
    const card = await readCapabilityCard(keyed);
    // `branch`/`repoKey` ride the same probe the card just paid for — a
    // session row costs no git spawn of its own.
    const { rows, truncated } = machineDirectoryRows(
      this.sessionIndex,
      keyed.map((t) => ({
        projectId: t.projectId,
        repoKey: card.projects[t.projectId]?.remote ?? null,
        branch: card.projects[t.projectId]?.branch ?? null,
      })),
      MAX_MACHINE_CARD_ROWS,
    );
    return createMessage("response", {
      requestId: req.requestId,
      ok: true,
      result: { ...card, sessions: rows, sessionsTruncated: truncated },
    });
  }

  async handleGitBranchesRpc(req: RpcRequest): Promise<AbMessage> {
    const parsed = GitBranchesParams.safeParse(req.params ?? {});
    if (!parsed.success) {
      return createMessage("response", {
        requestId: req.requestId,
        ok: false,
        error: { code: "E_BAD_PARAMS", message: parsed.error.issues.map((i) => i.message).join("; ") },
      });
    }
    const { projectId } = parsed.data;
    if (!isSafeProjectId(projectId)) {
      return createMessage("response", {
        requestId: req.requestId,
        ok: false,
        error: { code: "E_BAD_PARAMS", message: "invalid projectId" },
      });
    }
    if (!this.remoteAccessPolicy.isEnabled()) {
      return createMessage("response", {
        requestId: req.requestId,
        ok: false,
        error: { code: "NOT_ALLOWED", message: "mobile access is disabled on this machine" },
      });
    }
    const seen = this.seenProjects.get(projectId);
    if (!seen || !seen.path) {
      return createMessage("response", {
        requestId: req.requestId,
        ok: false,
        error: { code: "UNKNOWN_PROJECT", message: "no such project on this machine" },
      });
    }
    try {
      const catalog = await listLocalBranches(seen.path);
      return createMessage("response", {
        requestId: req.requestId,
        ok: true,
        result: {
          isRepository: catalog.isRepository,
          current: catalog.current,
          branches: catalog.branches,
          worktreeSessionsSupported: catalog.isRepository && WORKTREE_SESSIONS_SUPPORTED,
        },
      });
    } catch (err: any) {
      return createMessage("response", {
        requestId: req.requestId,
        ok: false,
        error: { code: err.code || "UNKNOWN_ERROR", message: err.message || String(err) },
      });
    }
  }

  /** Reaches the network (`ls-remote`), unlike every other git RPC here. Bounded
   *  and non-prompting inside checkBranchAgainstRemote; advisory only, so a
   *  failure resolves to an `unreachable` status rather than an error. */
  async handleGitRemoteStateRpc(req: RpcRequest): Promise<AbMessage> {
    const parsed = GitRemoteStateParams.safeParse(req.params ?? {});
    if (!parsed.success) {
      return createMessage("response", {
        requestId: req.requestId,
        ok: false,
        error: { code: "E_BAD_PARAMS", message: parsed.error.issues.map((i) => i.message).join("; ") },
      });
    }
    const { projectId, branch } = parsed.data;
    if (!isSafeProjectId(projectId)) {
      return createMessage("response", {
        requestId: req.requestId,
        ok: false,
        error: { code: "E_BAD_PARAMS", message: "invalid projectId" },
      });
    }
    if (!this.remoteAccessPolicy.isEnabled()) {
      return createMessage("response", {
        requestId: req.requestId,
        ok: false,
        error: { code: "NOT_ALLOWED", message: "mobile access is disabled on this machine" },
      });
    }
    const seen = this.seenProjects.get(projectId);
    if (!seen || !seen.path) {
      return createMessage("response", {
        requestId: req.requestId,
        ok: false,
        error: { code: "UNKNOWN_PROJECT", message: "no such project on this machine" },
      });
    }
    try {
      const status = await checkBranchAgainstRemote(seen.path, branch);
      logRemoteStateDetail(seen.path, status);
      return createMessage("response", { requestId: req.requestId, ok: true, result: status });
    } catch (err: any) {
      return createMessage("response", {
        requestId: req.requestId,
        ok: false,
        error: { code: err.code || "UNKNOWN_ERROR", message: err.message || String(err) },
      });
    }
  }

  async handleGitCheckoutRpc(req: RpcRequest): Promise<AbMessage> {
    const parsed = GitCheckoutParams.safeParse(req.params ?? {});
    if (!parsed.success) {
      return createMessage("response", {
        requestId: req.requestId,
        ok: false,
        error: { code: "E_BAD_PARAMS", message: parsed.error.issues.map((i) => i.message).join("; ") },
      });
    }
    const { projectId, branch, allowActiveSessions } = parsed.data;
    if (!isSafeProjectId(projectId)) {
      return createMessage("response", {
        requestId: req.requestId,
        ok: false,
        error: { code: "E_BAD_PARAMS", message: "invalid projectId" },
      });
    }
    if (!this.remoteAccessPolicy.isEnabled()) {
      return createMessage("response", {
        requestId: req.requestId,
        ok: false,
        error: { code: "NOT_ALLOWED", message: "mobile access is disabled on this machine" },
      });
    }
    const seen = this.seenProjects.get(projectId);
    if (!seen || !seen.path) {
      return createMessage("response", {
        requestId: req.requestId,
        ok: false,
        error: { code: "UNKNOWN_PROJECT", message: "no such project on this machine" },
      });
    }
    try {
      const catalog = await listLocalBranches(seen.path);
      if (!catalog.isRepository) {
        return createMessage("response", {
          requestId: req.requestId,
          ok: false,
          error: { code: "NOT_GIT_REPOSITORY", message: "Not a Git repository" },
        });
      }
      if (!catalog.branches.includes(branch)) {
        return createMessage("response", {
          requestId: req.requestId,
          ok: false,
          error: { code: "UNKNOWN_BRANCH", message: `Branch '${branch}' does not exist` },
        });
      }

      if (catalog.current !== branch) {
        const entry = this.cores.get(projectId);
        const statuses = entry?.core.mainSessionWorkStatuses ?? {};
        const hasActive = Object.values(statuses).some(
          (status) => status === "working" || status === "attention",
        );
        if (hasActive && allowActiveSessions !== true) {
          return createMessage("response", {
            requestId: req.requestId,
            ok: false,
            error: {
              code: "ACTIVE_SESSIONS",
              message: `One or more sessions in this folder are working or need you. Switching to "${branch}" changes the working tree for all of them.`,
            },
          });
        }
      }

      const res = await checkoutLocalBranch(seen.path, branch);
      await this.refreshWarmGitState(projectId, seen.path);
      return createMessage("response", {
        requestId: req.requestId,
        ok: true,
        result: { current: res.current },
      });
    } catch (err: any) {
      return createMessage("response", {
        requestId: req.requestId,
        ok: false,
        error: { code: err.code || "CHECKOUT_FAILED", message: err.message || String(err) },
      });
    }
  }

  /** Dispatch a control-plane verb from the connected account-trusted
   *  phone. Returns a structured result; callers on the bus path discard it
   *  (void). */
  async handleControlPlaneVerb(
    verb: AbMessage,
    bus: MessageBus,
    peerId?: string,
  ): Promise<{ ok: true } | { ok: false; error: { code: string; message: string } }> {
    if (verb.type === "project:start") {
      // SECURITY: checked BEFORE open() — open() runs the project's `terminals:`
      // startup commands, so a rejected start must create NO core.
      if (!this.remoteAccessPolicy.isEnabled()) {
        return { ok: false, error: { code: "NOT_ALLOWED", message: "mobile access is disabled on this machine" } };
      }
      // SECURITY: the path comes from the host's OWN catalog, never from the
      // phone's message (the message has no path field). This lookup is also the
      // only per-project bound on what a phone may name — an id with no path on
      // record is rejected, never opened with a guessed path.
      const seen = this.seenProjects.get(verb.projectId);
      if (!seen) return { ok: false, error: { code: "UNKNOWN_PROJECT", message: "no path on record; open from desktop first" } };
      const entry = this.cores.get(verb.projectId);
      // An already-open LOCAL core (desktop attached over loopback) gets PROMOTED:
      // an additive native project binding is wired onto its EXISTING bus — no close+reopen,
      // the live local session is undisturbed. ensureRemoteRuntime FIRST because a
      // local-opened core never built the machine runtime, and remoteDepsFor()
      // throws when remoteRuntime is null. Wrapped like the open() path so a mint
      // failure becomes a structured error, never an unhandled rejection.
      const projectId = verb.projectId;
      if (entry && entry.mode === "local" && !entry.promotion) {
        let handle: PromotionHandle;
        try {
          await this.ensureRemoteRuntime();
          if (!this.controlPlaneRelay) await this.startRemoteControlPlane();
          handle = entry.core.promote(this.remoteDepsFor(projectId));
        } catch (err) {
          return { ok: false, error: { code: "OPEN_FAILED", message: (err as Error)?.message ?? String(err) } };
        }
        entry.promotion = handle;
        this.reportFirstRegister(handle.firstRegister, projectId, bus);
        return { ok: true };
      } else if (!entry) {
        // Not open at all → fresh remote open. open() can throw (runtime mint
        // failure, requireRemoteConfig, core.start spawn/config error); return a
        // structured error instead of letting it reject into the void caller.
        try {
          await this.open(projectId, seen.path, "remote");
        } catch (err) {
          return { ok: false, error: { code: "OPEN_FAILED", message: (err as Error)?.message ?? String(err) } };
        }
        const coreRef = this.cores.get(projectId)?.core;
        const firstRegister = coreRef?.whenRelayRegistered();
        if (firstRegister) {
          this.reportFirstRegister(firstRegister, projectId, bus);
          return { ok: true };
        }
      }
      // else: already remote OR already promoted → idempotent. The phone's
      // project:start IS the "may I open this project's stream?" question, and
      // the re-advert alone can't answer it — the bus's payload dedup legally
      // suppresses a byte-identical re-advert to a reconnecting phone.
      // stream-ready is dedup-immune (not in REPLAY_TYPES), so publish it
      // whenever the slot is actually relay-admitted (same dialable gate as the
      // advert) — it is the ready notice hazard-J gates the app's project-stream
      // open on, not a binding handoff.
      if (this.cores.get(projectId)?.core.isRelayRegistered()) {
        bus.publish(createMessage("stream-ready", { projectId }), "control");
      }
      // Re-advertise so the phone re-reads the current dialable state
      // (running:true only if the slot is actually relay-admitted —
      // buildProjectsAdvertisement gates on that, so a promoted-but-not-yet-
      // registered core still reads not-running here).
      this.sendProjectsAdvertisement(bus);
      return { ok: true };
    }
    return { ok: false, error: { code: "UNKNOWN_VERB", message: `unsupported control-plane verb: ${verb.type}` } };
  }

  /** Advertise a host-local project binding once it is ready. */
  private reportFirstRegister(
    firstRegister: Promise<void>,
    projectId: string,
    bus: MessageBus,
  ): void {
    void firstRegister
      .then(() => {
        bus.publish(createMessage("stream-ready", { projectId }), "control");
        this.sendProjectsAdvertisement(bus);
      })
      .catch((e) => log.warn("reportFirstRegister threw for %s: %s", projectId, e));
  }

  /** True once an already-open core has gained an additive native project
   *  binding. Diagnostic/test seam for the promote path. */
  isPromoted(id: string): boolean {
    return !!this.cores.get(id)?.promotion;
  }

  /** Tear down every promoted native project binding and return each core
   *  to loopback-only. Called when `mobile-access:set` turns the machine off:
   *  the switch is machine-wide, so no project may be left dialable. NOT wired
   *  to phone disconnect, which must not demote (a transient drop is not a
   *  revocation). Idempotent: safe to call when no core is promoted. The core
   *  itself — and its live loopback session — is left ENTIRELY untouched; only
   *  the additive native binding is stopped. Public so tests can invoke it directly
   *  without standing up a real native peer connection. */
  demoteAllPromoted(): void {
    for (const [projectId, entry] of this.cores) {
      if (!entry.promotion) continue;
      try {
        entry.promotion.stop();
      } catch (e) {
        // PromotionHandle.stop() isolates each teardown sub-step internally; an
        // unexpected throw escaping those inner catches must be reported, never
        // dropped silently. The binding is still cleared below.
        log.warn("Failed to demote promoted core %s: %s", projectId, e instanceof Error ? e.message : String(e));
      }
      entry.promotion = undefined;
    }
  }

  /** Test/diagnostic seam: the native host connection's device id (bare deviceUuid),
   *  or null if the control plane was not started. */
  get controlPlaneRegistrationId(): string | null {
    return this.controlPlaneRelay?.deviceId ?? null;
  }

  private async handleControl(req: ControlRequest): Promise<ControlResponse> {
    switch (req.type) {
      case "memory:request": {
        try {
          return { id: req.id, ok: true, type: req.type, result: await this.memory.execute(() => ({ actor: "app" }), req.request) };
        } catch (error) {
          return { id: req.id, ok: false, error: memoryFailure(error) };
        }
      }
      case "custom-instructions:request": {
        try {
          return { id: req.id, ok: true, type: req.type, result: runCustomInstructionsRequest(resolveAbDir(), req.request) };
        } catch (error) {
          return { id: req.id, ok: false, error: customInstructionsFailure(error) };
        }
      }
      case "scheduler:request": {
        try {
          return { id: req.id, ok: true, type: req.type, result: await this.schedulerRequest(req.method, req.params) };
        } catch (error) {
          return { id: req.id, ok: false, error: { code: schedulerErrorCode(error), message: error instanceof Error ? error.message : "Scheduler request failed" } };
        }
      }
      case "project:list":
        return { id: req.id, ok: true, type: "project:list", projects: this.list() };
      case "project:resolve": {
        const project = await resolveProject(req.folder);
        return {
          id: req.id,
          ok: true,
          type: "project:resolve",
          ...project,
          label: basename(project.repoPath),
        };
      }
      case "tools:list":
        return {
          id: req.id,
          ok: true,
          type: "tools:list",
          // Same builders as the remote `agent:tools` advert: the loopback and
          // relay pickers must describe a tool identically, and a second copy
          // of the entry shape is how they drift.
          tools: await this.buildToolsAdvertisement({ refresh: true }),
          agents: buildAgentCatalog(),
        };
      case "project:open": {
        try {
          const r = await this.open(req.projectId, req.projectPath, req.mode);
          return { id: req.id, ok: true, type: "project:open", running: r.running, connect: r.connect };
        } catch (err) {
          const e = err as Error & { code?: string };
          if (e.code === "PROJECT_ID_MISMATCH") {
            return { id: req.id, ok: false, error: { code: e.code, message: e.message } };
          }
          throw err;
        }
      }
      case "project:start": {
        // Re-advertises an already-open core. `connect` is the loopback
        // port+token for all modes — every core binds a listener regardless of
        // whether it also holds a native project binding. Starting a known-but-stopped
        // project by id (no path) needs a persisted catalog and is deferred to
        // the app-launcher unit.
        const existing = this.get(req.projectId);
        if (!existing) {
          return { id: req.id, ok: false, error: { code: "NOT_OPEN", message: `project ${req.projectId} is not open; use project:open with a path` } };
        }
        return { id: req.id, ok: true, type: "project:start", running: existing.running, connect: existing.connect };
      }
      case "project:sessions": {
        // Same shape guard as the gated remote sessions.list peek
        // (handleSessionsListRpc): a bad id would otherwise read
        // `agents/<anything>/sessions.json` off disk via readPersisted below.
        // No seen-catalog/mobile-access gate here — the loopback bearer token
        // already proves this caller IS this machine.
        if (!isSafeProjectId(req.projectId)) {
          return { id: req.id, ok: false, error: { code: "E_BAD_PARAMS", message: "invalid projectId" } };
        }
        // Warm core reports true live per-session `running`; a cold project's
        // disk file is authoritative otherwise. Mirrors handleSessionsListRpc's
        // routing.
        const entry = this.cores.get(req.projectId);
        const liveSessions = entry?.core.listSessions(req.includeArchived ?? false);
        const sessions = liveSessions ?? await SessionManager.readPersisted(resolveAbDir(), req.projectId, req.includeArchived ?? false);
        return { id: req.id, ok: true, type: "project:sessions", sessions };
      }
      case "project:stop":
        await this.stop(req.projectId);
        return { id: req.id, ok: true, type: "project:stop" };
      case "project:forget":
        await this.forget(req.projectId);
        return { id: req.id, ok: true, type: "project:forget" };
      case "host:shutdown":
        // Defer the actual teardown so THIS request's OK response flushes before
        // shutdown() tears the control listener down underneath it. The handler
        // (wired by the entrypoint) calls shutdown() + exits the process.
        setTimeout(() => this.opts.onShutdownRequested?.(), 0);
        return { id: req.id, ok: true, type: "host:shutdown" };
      case "phones:list":
      case "phones:unpair":
        return this.handlePhonesVerb(req);
      case "mobile-access:get":
      case "mobile-access:set":
        return this.handleRemoteAccessVerb(req);
      case "agent-reach:get":
      case "agent-reach:set":
        return this.handleAgentReachVerb(req);
      case "bus-grants:get":
      case "bus-grants:lower":
        return this.handleBusGrantsVerb(req);
      case "machine:capability-card": {
        try {
          const card = await readCapabilityCard(
            req.projects.map((p) => ({ projectId: p.projectId, path: p.projectPath, label: p.label })),
          );
          return { id: req.id, ok: true, type: "machine:capability-card", os: card.os, projects: card.projects };
        } catch (err: any) {
          return {
            id: req.id,
            ok: false,
            error: { code: err.code || "UNKNOWN_ERROR", message: err.message || String(err) },
          };
        }
      }
      case "git:branches": {
        try {
          const catalog = await listLocalBranches(req.projectPath);
          return {
            id: req.id,
            ok: true,
            type: "git:branches",
            isRepository: catalog.isRepository,
            current: catalog.current,
            branches: catalog.branches,
            worktreeSessionsSupported: catalog.isRepository && WORKTREE_SESSIONS_SUPPORTED,
          };
        } catch (err: any) {
          return {
            id: req.id,
            ok: false,
            error: { code: err.code || "UNKNOWN_ERROR", message: err.message || String(err) },
          };
        }
      }
      case "git:remote-state": {
        try {
          const status = await checkBranchAgainstRemote(req.projectPath, req.branch);
          logRemoteStateDetail(req.projectPath, status);
          return { id: req.id, ok: true, type: "git:remote-state", status };
        } catch (err: any) {
          return {
            id: req.id,
            ok: false,
            error: { code: err.code || "UNKNOWN_ERROR", message: err.message || String(err) },
          };
        }
      }
      case "git:checkout": {
        try {
          const catalog = await listLocalBranches(req.projectPath);
          if (!catalog.isRepository) {
            return { id: req.id, ok: false, error: { code: "NOT_GIT_REPOSITORY", message: "Not a Git repository" } };
          }
          if (!catalog.branches.includes(req.branch)) {
            return { id: req.id, ok: false, error: { code: "UNKNOWN_BRANCH", message: `Branch '${req.branch}' does not exist` } };
          }

          if (catalog.current !== req.branch) {
            const entry = this.cores.get(req.projectId);
            const statuses = entry?.core.mainSessionWorkStatuses ?? {};
            const hasActive = Object.values(statuses).some(
              (status) => status === "working" || status === "attention",
            );
            if (hasActive && req.allowActiveSessions !== true) {
              return {
                id: req.id,
                ok: false,
                error: {
                  code: "ACTIVE_SESSIONS",
                  message: `One or more sessions in this folder are working or need you. Switching to "${req.branch}" changes the working tree for all of them.`,
                },
              };
            }
          }

          const res = await checkoutLocalBranch(req.projectPath, req.branch);
          await this.refreshWarmGitState(req.projectId, req.projectPath);
          return { id: req.id, ok: true, type: "git:checkout", current: res.current };
        } catch (err: any) {
          return {
            id: req.id,
            ok: false,
            error: { code: err.code || "CHECKOUT_FAILED", message: err.message || String(err) },
          };
        }
      }
      case "checkout:path":
        return this.handleCheckoutPath(req);
      case "netwatch:remote": {
        // No control plane = no app to ask, and answering `ok` would leave the
        // watcher waiting for a half that can never arrive.
        const relay = this.controlPlaneRelay;
        if (!relay || !relay.hasEstablishedSession()) {
          return { id: req.id, ok: false, error: { code: "NO_APP_CONNECTED", message: "no app has an established session with this machine" } };
        }
        // The app refuses a TTL-less arm outright (nothing on the device can
        // stop a capture, so an arm nothing lapses is the one thing it will not
        // honour). Enforce it here rather than answering `ok` for a request the
        // app will silently discard — this reply is all the caller ever gets.
        if (req.enabled && typeof req.ttlMs !== "number") {
          return { id: req.id, ok: false, error: { code: "TTL_REQUIRED", message: "arming a remote capture requires ttlMs" } };
        }
        const ttlMs = req.enabled ? clampCaptureTtl(req.ttlMs as number) : req.ttlMs;
        // Open this machine's door to the app's batches for the same window the
        // app is being told to record for, and only for it — an unarmed bridge
        // ignores `netwatch:events` outright. The grace outlives the app's own
        // lapse so a batch already in flight when the window closes is still the
        // capture the watcher asked for rather than an unsolicited write.
        armRemoteIngest(req.enabled, (ttlMs ?? 0) + 30_000);
        relay.send(createMessage("netwatch:configure", { enabled: req.enabled, ttlMs }));
        return { id: req.id, ok: true, type: "netwatch:remote", enabled: req.enabled, ttlMs };
      }
      case "netwatch:local": {
        // Bridge-local in the strongest sense: it arms a module flag in THIS
        // process and sends nothing, which is why it carries no wire message
        // type and why CHECKOUT_VARIABLE_MESSAGE_TYPES has no entry for it —
        // there is no working tree anywhere in its reach. Its only door is this
        // listener, bound to 127.0.0.1 behind the host.json bearer, the same
        // boundary the /netwatch stream sits behind; a phone speaks AbMessage
        // verbs over the relay and cannot name a ControlRequest at all.
        if (!req.bodies) {
          armBodyCapture(false, 0);
          return { id: req.id, ok: true, type: "netwatch:local", bodies: false, ttlMs: 0 };
        }
        // The same refusal netwatch:remote makes of the app, for the same
        // reason applied to ourselves: the TTL is the dead man's switch, so an
        // arm without one is the single request that cannot be honoured — a
        // watcher killed with SIGKILL sends no disarm, and this host would then
        // record payloads for the rest of its life with nothing able to stop
        // it. Answered here rather than left to armBodyCapture's own refusal,
        // which is silent and would read to the caller as an armed capture.
        if (typeof req.ttlMs !== "number" || req.ttlMs <= 0) {
          return { id: req.id, ok: false, error: { code: "TTL_REQUIRED", message: "arming body capture requires a positive ttlMs" } };
        }
        const ttlMs = clampCaptureTtl(req.ttlMs);
        armBodyCapture(true, ttlMs);
        return { id: req.id, ok: true, type: "netwatch:local", bodies: true, ttlMs };
      }
      case "netwatch:ui": {
        // The viewer is served by the same listener answering this request, so
        // its port is the one the caller is already talking to — never a
        // published or configured one that could drift from it.
        const control = this.control;
        if (!control) {
          return { id: req.id, ok: false, error: { code: "NO_CONTROL_PLANE", message: "the loopback control plane is not bound" } };
        }
        return {
          id: req.id,
          ok: true,
          type: "netwatch:ui",
          url: `http://127.0.0.1:${control.port}/netwatch/ui#t=${mintUiTicket()}`,
          expiresInMs: TICKET_TTL_MS,
        };
      }
      case "modelwatch:arm": {
        // Bridge-local in netwatch:local's strongest sense: it arms two module
        // flags in THIS process and sends nothing, which is why it carries no
        // wire message type and why CHECKOUT_VARIABLE_MESSAGE_TYPES has no
        // entry for it — there is no working tree anywhere in its reach. Its
        // only door is the loopback control listener, bound to 127.0.0.1 behind
        // the host.json bearer; a phone speaks AbMessage verbs over the relay
        // and cannot name a ControlRequest at all. That is not incidental to
        // this feature: it is what keeps a prompt on the machine that ran it.
        if (!req.enabled) {
          for (const arm of req.arms) {
            if (arm === "prompts") armPromptCapture(false, 0);
            else armContextCapture(false, 0);
          }
          return { id: req.id, ok: true, type: "modelwatch:arm", prompts: isPromptCaptureArmed(), context: isContextCaptureArmed(), ttlMs: 0 };
        }
        // The same refusal netwatch:local makes of itself, for the same reason:
        // the TTL is the dead man's switch, so an arm without one is the single
        // request that cannot be honoured — a watcher killed with SIGKILL sends
        // no disarm. Answered here rather than left to armPromptCapture's own
        // refusal, which is silent and would read to the caller as an armed
        // capture.
        if (typeof req.ttlMs !== "number" || req.ttlMs <= 0) {
          return { id: req.id, ok: false, error: { code: "TTL_REQUIRED", message: "arming prompt capture requires a positive ttlMs" } };
        }
        // Clamped per arm, never once for both: the context arm is the dangerous
        // one and carries its own, shorter ceiling.
        let shortest = Infinity;
        for (const arm of req.arms) {
          const ttl = arm === "prompts"
            ? clampCaptureTtl(req.ttlMs)
            : Math.min(clampCaptureTtl(req.ttlMs), CONTEXT_CAPTURE_MAX_TTL_MS);
          if (arm === "prompts") armPromptCapture(true, ttl);
          else armContextCapture(true, ttl);
          shortest = Math.min(shortest, ttl);
        }
        // Re-read rather than echoed: an arm this request did not name is
        // reported as it actually stands, which is the only way a caller that
        // armed `context` alone learns it will still get no text.
        return { id: req.id, ok: true, type: "modelwatch:arm", prompts: isPromptCaptureArmed(), context: isContextCaptureArmed(), ttlMs: shortest };
      }
      case "modelwatch:ui": {
        // The same document netwatch:ui serves, for the reason given on the
        // verb, and the same port rule: the viewer is served by the listener
        // answering this request, so its port is the one the caller is already
        // talking to — never a published or configured one that could drift.
        const control = this.control;
        if (!control) {
          return { id: req.id, ok: false, error: { code: "NO_CONTROL_PLANE", message: "the loopback control plane is not bound" } };
        }
        return {
          id: req.id,
          ok: true,
          type: "modelwatch:ui",
          url: `http://127.0.0.1:${control.port}/netwatch/ui#t=${mintUiTicket()}`,
          expiresInMs: TICKET_TTL_MS,
        };
      }
      case "log:level": {
        // An EXPLICIT zero is how a caller says "stop early"; the level beside
        // it is ignored, because what a disarm restores is the level this
        // process was configured with. Admitted here rather than refused for
        // the same reason netwatch:local admits it: a caller spelling "off"
        // must not be rejected over a field it was not arming with.
        if (req.ttlMs === 0) {
          armLogLevel(req.level, 0);
          return { id: req.id, ok: true, type: "log:level", level: currentLogLevel(), ttlMs: 0 };
        }
        // The same refusal netwatch:local makes of itself, for the same reason
        // applied to verbosity: the TTL is the dead man's switch, so an arm
        // without one is the single request that cannot be honoured — a CLI
        // killed with SIGKILL sends no disarm, and this host would then write a
        // debug line per delivery and per turn close for the rest of its life
        // with nothing able to stop it. Answered here rather than left to
        // armLogLevel's own refusal, which is silent and would read to the
        // caller as a raised level.
        if (req.ttlMs === undefined) {
          return { id: req.id, ok: false, error: { code: "TTL_REQUIRED", message: "raising the log level requires a positive ttlMs" } };
        }
        const ttlMs = clampCaptureTtl(req.ttlMs);
        armLogLevel(req.level, ttlMs);
        return { id: req.id, ok: true, type: "log:level", level: currentLogLevel(), ttlMs };
      }
    }
  }

  /** Resolve a checkout to the absolute path the desktop can hand to the OS
   *  (file manager, editor URL scheme). The path is not derived from anything
   *  the caller sent: `main` comes from the host's own catalog and everything
   *  else from checkouts.json, so a caller can only ever name a checkout, never
   *  describe one. Reads the store directly rather than a warm core, so the
   *  action works on a project that has never been opened this run. */
  private async handleCheckoutPath(
    req: Extract<ControlRequest, { type: "checkout:path" }>,
  ): Promise<ControlResponse> {
    if (!isSafeProjectId(req.projectId)) {
      return { id: req.id, ok: false, error: { code: "INVALID_PROJECT", message: "invalid project id" } };
    }
    const seen = this.seenProjects.get(req.projectId);
    if (!seen) {
      return { id: req.id, ok: false, error: { code: "UNKNOWN_PROJECT", message: "no path on record for this project" } };
    }
    let path: string;
    if (req.checkoutId === "main") {
      path = seen.path;
    } else {
      const record = await new CheckoutStore(resolveAbDir(), req.projectId).get(req.checkoutId);
      if (!record) {
        return { id: req.id, ok: false, error: { code: "UNKNOWN_CHECKOUT", message: "no such checkout for this project" } };
      }
      path = record.path;
    }
    if (!existsSync(path)) {
      return { id: req.id, ok: false, error: { code: "CHECKOUT_MISSING", message: "the working directory no longer exists" } };
    }
    return { id: req.id, ok: true, type: "checkout:path", path };
  }

  private async refreshWarmGitState(projectId: string, projectPath: string): Promise<void> {
    const entry = this.cores.get(projectId);
    if (!entry) return;
    const entryPath = resolve(entry.path);
    const checkoutPath = resolve(projectPath);
    const samePath = process.platform === "win32"
      ? entryPath.toLowerCase() === checkoutPath.toLowerCase()
      : entryPath === checkoutPath;
    if (!samePath) return;
    try {
      await entry.core.refreshGitState();
    } catch (err) {
      // Checkout already succeeded; a failed UI refresh must not report the
      // branch operation itself as failed. The core's poll will retry later.
      log.warn(
        "Failed to refresh Git state for %s after checkout: %s",
        projectId,
        err instanceof Error ? err.message : String(err),
      );
    }
  }

  /** Idempotent: returns the existing running core if already open, and
   *  coalesces concurrent opens of the same not-yet-open project. */
  async open(projectId: string, projectPath: string, mode: "local" | "remote"): Promise<OpenResult> {
    const resolved = await resolveProject(projectPath);
    // Before any core is built: a cold delete leaves its row in sessions.json
    // until Git confirms the removal, and a core started off that row would
    // `start()` the session straight back into the checkout being removed.
    // Above the warm-core check so ONE check covers both awaits.
    await this.awaitColdDeletes(projectId);
    // AFTER those awaits, not before: each is a suspension point (a git spawn,
    // a whole worktree removal), and a caller that started before this one may
    // have finished its entire core startup — and cleared `opening` — while we
    // were parked. Checking `cores` only on the way in would send that late
    // caller on to start a second core.
    const existing = this.cores.get(projectId);
    if (existing) {
      existing.lastFocusedMs = this.tick();
      this.touchSeenProject(projectId);
      return this.resultFor(existing);
    }
    // The host is authoritative for project identity: resolveProject, not the
    // caller, decides which folders are one project (a managed checkout folds
    // onto its primary; a linked worktree the user made does not). A caller
    // naming a folder under its own path hash would otherwise get a second
    // core over the same managed checkout, with its own session store and its
    // own idea of which checkout is main.
    // Checked below the warm-core branch so an already-running legacy alias
    // (validated when it was created) keeps working until migration imports it.
    if (resolved.projectId !== projectId) {
      throw Object.assign(
        new Error(`project ${projectPath} resolves to ${resolved.projectId}, not ${projectId}`),
        { code: "PROJECT_ID_MISMATCH", resolvedProjectId: resolved.projectId },
      );
    }
    projectPath = resolved.repoPath;
    // A core isn't in `cores` until startCore() finishes, so two concurrent
    // opens would both miss the check above and each start a core — the second
    // cores.set would overwrite (and orphan) the first. Share the in-flight
    // promise instead so the second caller gets the same core.
    const inflight = this.opening.get(projectId);
    if (inflight) return inflight;
    const promise = this.startCore(projectId, projectPath, mode);
    this.opening.set(projectId, promise);
    try {
      return await promise;
    } finally {
      this.opening.delete(projectId);
    }
  }

  private async startCore(projectId: string, projectPath: string, mode: "local" | "remote"): Promise<OpenResult> {
    let remote: ProjectCoreRemoteDeps | undefined;
    let relayUrl: string | undefined;
    if (mode === "remote") {
      await this.ensureRemoteRuntime();
      // A remote core attaches to the host-owned native connection;
      // startControlPlane opens it only when launched with remote config.
      if (!this.controlPlaneRelay) await this.startRemoteControlPlane();
      remote = this.remoteDepsFor(projectId);
      // The core can't derive this itself — only a standalone agent with an
      // explicit antgrid.yaml `relayUrl:` has one in config, so a host-spawned
      // core would otherwise banner itself as having no relay coordinate.
      relayUrl = this.requireRemoteConfig().relayUrl;
    }
    // Re-checked per request: the catalog entry can be dropped while the core lives.
    const admitted = () => {
      if (!isSafeProjectId(projectId) || !this.seenProjects.has(projectId)) throw new MemoryError("FORBIDDEN", "Project is no longer admitted on this host.");
    };
    const core = new ProjectCore({
      folder: projectPath,
      mode,
      identity: this.identityFor(mode),
      ...(relayUrl ? { relayUrl } : {}),
      pairedPhones: this.pairedPhonesStore,
      deviceStats: this.deviceStatsStore,
      // Read live, not captured: a `mobile-access:set` must take effect on every
      // already-warm core's gate without restarting it.
      remoteAccessEnabled: () => this.remoteAccessPolicy.isEnabled(),
      // The Lead's pushes need the machine connection but no project stream, so
      // a core nobody has promoted still reaches the phone.
      leadPushRemote: () => (this.controlPlaneRelay ? this.remoteDepsFor(projectId) : null),
      // Read live and given to every mode: the control plane can come up long
      // after a local core warmed, and the session bus asks for this the moment
      // a machine is added to one of its sessions — which is a local core's
      // business as often as a remote one's.
      machineDeviceId: () => this.controlPlaneRegistrationId,
      // Read live: the requests object is rebuilt on every control plane start,
      // and a core opened before it exists must still reach the current one.
      busRequest: (i) => this.busRequests
        ? this.busRequests.request(i)
        : Promise.resolve({ ok: false, code: "PEER_UNREACHABLE" }),
      // One coordinator for every project this host has open — see the field's
      // own doc for why the route table and `self()` are keyed off the shared
      // session index rather than this core's own id.
      sessionBus: this.sessionBus,
      sessionDirectory: this.sessionDirectory,
      gitScheduler: this.gitScheduler,
      // The same-machine wake: resolves the OWNING core exactly as
      // `deliverLocal` does, so it only ever starts a session this host
      // already holds warm — a cold project is not brought up over a notify.
      startSession: (sessionId) => this.startLocalSession(sessionId),
      // Binds the catalog key rather than the core's computed id: schedules are stored under the key.
      schedulerForAgent: (identity, method, params) => this.schedulerRequestForAgent({ ...identity, projectId }, method, params),
      memoryForAgent: (caller, request) => this.memory.execute(() => {
        admitted();
        return { ...caller(), actor: "agent", project_id: projectId };
      }, request, 1),
      memoryForApp: (request, validate, peerId) => this.memory.execute(() => {
        validate();
        if (peerId && !this.controlPlaneRelay?.isPeerAuthorized?.(peerId)) throw new MemoryError("FORBIDDEN", "Native memory authorization has expired.");
        admitted();
        return { actor: "app", project_id: projectId };
      }, request),
      ...(mode === "remote" ? { remote } : {}),
    });
    await core.start();
    const entry: CatalogEntry = { core, path: projectPath, mode, lastFocusedMs: this.tick() };
    this.cores.set(projectId, entry);
    // Keyed by the core's OWN id, never the `projectId` parameter: the two
    // agree here (the PROJECT_ID_MISMATCH check above already enforced it for
    // this call), but the warm-core early return in open() grandfathers a
    // legacy alias that skips that check, and this index must never learn a
    // project under an id no route or store path will ever match. This is the
    // start-time half only: what a session created LATER in this core needs is
    // the cold-edge refresh in noteColdSnapshot().
    this.sessionIndex.noteProject(core.projectId, basename(projectPath), core.listSessions(true));
    this.noteRepoKey(core.projectId, projectPath);
    // Re-advertise on a real work-status transition so the phone's Recent/sidebar
    // track activity (working/attention/error/done) without warming this core
    // themselves. Deduped inside the core, so this fires on transitions only.
    core.onWorkStatusChange(() => this.readvertiseToControlPlane());
    // A rename/create/archive/delete moves none of workStatus/runningCount, so
    // it needs its own signal: bump the seen-project stamp the advert already
    // carries as `lastActiveAt`, so a cold peeker (this project's drawer row
    // collapsed on another device) has something to notice and re-peek on —
    // see app_shell.dart's _onControlPlaneState.
    core.onSessionsChange(() => {
      this.touchSeenProject(projectId);
      this.readvertiseToControlPlane();
    });
    // Record in the non-authoritative hint catalog so a later stop()/evict still
    // lets us advertise this project as known-but-stopped. NOT removed on stop.
    // The in-memory .set() is what matters for runtime; the flush is a non-secret
    // best-effort persist whose failure must NEVER break opening a project (the
    // read path already "never throws into the caller" — extend that to writes).
    this.seenProjects.set(projectId, { path: projectPath, label: basename(projectPath), lastActiveAt: new Date().toISOString() });
    this.flushSeen();
    // Push the newly-warm project to the connected phone NOW — without this,
    // a project opened from the desktop reaches the phone only when its first
    // work-status transition happens to re-advertise (i.e. late or never).
    this.readvertiseToControlPlane();
    log.info(`host: opened project ${projectId} (mode=${mode}, ${this.cores.size} core(s) warm)`);
    await this.evictIfNeeded(projectId);
    // An open that no phone asked for (host restart re-opening a project, a
    // desktop-side open) changes the catalog with nothing else to announce it —
    // handleControlPlaneVerb only re-advertises for a phone's own project:start.
    // A restart in particular opens projects AFTER the handshake advert has
    // already gone out, so without this the phone's catalog is a snapshot of a
    // host that had nothing open. Payload-equal adverts are deduped by the bus.
    this.readvertiseToControlPlane();
    return this.resultFor(entry);
  }

  /** Build the machine OAuth runtime once, on the first remote open. Coalesces
   *  concurrent first-opens onto a single in-flight mint (the `await oauth.mint()`
   *  yields before `remoteRuntime` is set, so a plain re-check would race). */
  private ensureRemoteRuntime(): Promise<RemoteRuntime> {
    if (this.remoteRuntime) return Promise.resolve(this.remoteRuntime);
    if (this.remoteRuntimePromise) return this.remoteRuntimePromise;
    const r = this.requireRemoteConfig();
    // OAuthClient captures the callback once, at build time, so route it
    // through a closure that reads the arming flag live — that is what lets
    // start() disarm the boot window without rebuilding the runtime.
    const cfg: HostRemoteConfig = {
      ...r,
      onAuthRevoked: () => {
        if (this.fatalRevokeArmed) {
          r.onAuthRevoked();
          return;
        }
        this.remoteStartRevoked = true;
        log.warn("host: credentials rejected at boot; serving loopback only until respawned");
      },
    };
    const build = this.opts.remoteRuntimeFactory ?? buildRemoteRuntime;
    // Late binding: the native host connection is constructed AFTER the runtime (its
    // token maintenance) in startRemoteControlPlane/startCore, so this closure
    // reads controlPlaneRelay lazily at each re-mint. A LICENSE_EXPIRED stop keeps
    // maintenance re-minting; the first fresh mint redials the stopped socket. The
    // `?.` no-ops before the client exists and after a real revoke.
    const onMinted = () => this.controlPlaneRelay?.redialWithFreshToken();
    const promise = (async () => {
      this.remoteRuntime = await build(cfg, onMinted);
      // shutdown() already stopped whatever runtime existed when it ran.
      if (this.stopping) this.remoteRuntime.maint.stop();
      return this.remoteRuntime;
    })();
    // Hold the in-flight promise so concurrent callers share it; clear it on
    // failure so a later open() can retry the mint.
    this.remoteRuntimePromise = promise;
    promise.catch(() => { this.remoteRuntimePromise = null; });
    return promise;
  }

  /** The machine remote config, or throw — a remote open is illegal without it.
   *  Single chokepoint so the "requires machine remote config" invariant and
   *  message live in one place. */
  private requireRemoteConfig(): HostRemoteConfig {
    const r = this.remoteConfig();
    if (!r) throw new Error("HostServer: remote mode requires machine remote config");
    return r;
  }

  /** The machine remote config, or null. */
  private remoteConfig(): HostRemoteConfig | null {
    return this.opts.remote ?? null;
  }

  /** Push the machine's current mobile-access state (relayUrl, machineName, and
   *  the machine switch) to the account inventory. Called both on relay
   *  (re)authentication and immediately after a `mobile-access:set`, so
   *  `Device.mobileAccessEnabled` in the web DB reflects the actual policy
   *  rather than lagging until the next reconnect — the two are now the same
   *  boolean, not a projection. No-op without remote config or before the OAuth
   *  runtime exists — every real caller has already gone through
   *  startRemoteControlPlane/ensureRemoteRuntime by the time this can fire. */
  private pushHeartbeat(): void {
    const r = this.remoteConfig();
    if (!r || !this.remoteRuntime) return;
    const rt = this.remoteRuntime;
    this.registerBusKeyIfStale();
    void sendHeartbeat({
      licenseApiUrl: r.licenseApiUrl,
      getToken: rt.maint.getToken,
      deviceUuid: r.auth.deviceUuid,
      mobileAccessEnabled: this.remoteAccessPolicy.isEnabled(),
      relayUrl: r.relayUrl,
      machineName: selfMachineName(),
    }).then((ok) => {
      if (!ok) log.warn("heartbeat POST failed (non-2xx or network error)", { deviceUuid: r.auth.deviceUuid });
    });
  }

  /** Publishes the bus key when the directory's view of this machine lacks it
   *  or holds another. Throttled because a rejected registration would
   *  otherwise repeat on every directory refresh and heartbeat. */
  private registerBusKeyIfStale(): void {
    const r = this.remoteConfig();
    const directory = this.machineDirectory;
    const key = this.busKey;
    if (!r || !this.remoteRuntime || !directory || !key) return;
    if (directory.current()?.self.busPublicKey === key.publicKey) return;
    if (this.busKeyRegistering) return;
    const now = Date.now();
    if (now - this.lastBusKeyRegisterAt < BUS_KEY_REGISTER_MIN_MS) return;
    this.lastBusKeyRegisterAt = now;
    this.busKeyRegistering = true;
    const rt = this.remoteRuntime;
    void registerBusKey({
      licenseApiUrl: r.licenseApiUrl,
      getToken: rt.maint.getToken,
      busPublicKey: key.publicKey,
    })
      .then((ok) => {
        if (ok) directory.kick();
        else log.warn("bus key registration failed", { deviceUuid: r.auth.deviceUuid });
      })
      .finally(() => {
        this.busKeyRegistering = false;
      });
  }

  /** Test seam: the machine directory client, null until the control plane starts. */
  get busMachineDirectory(): MachineDirectory | null {
    return this.machineDirectory;
  }

  get(projectId: string): OpenResult | null {
    const entry = this.cores.get(projectId);
    return entry ? this.resultFor(entry) : null;
  }

  list(): ProjectSummary[] {
    return [...this.cores.entries()].map(([projectId, e]) => {
      const lead = e.core.leadAdvert;
      return {
        projectId, path: e.path, running: true, mode: e.mode,
        workStatus: e.core.workStatus,
        sessionStatuses: e.core.sessionWorkStatuses,
        sessionAttention: e.core.sessionAttention,
        lastActiveAt: this.seenProjects.get(projectId)?.lastActiveAt,
        gitRemote: this.repoKeys.advertised(projectId),
        ...(lead ? { lead } : {}),
      };
    });
  }

  /** Take the session-index fallback snapshot for a core about to leave the
   *  warm map. The index answers a warm project live and a cold one from this
   *  snapshot, so a session created since the core started exists ONLY in the
   *  live answer until this runs — skip it and every such session becomes
   *  unaddressable the moment the project is stopped or evicted, which is the
   *  unreachability keeping the rows across an eviction exists to prevent.
   *  Must run BEFORE `core.shutdown()`, which is what takes the live answer
   *  away. Keyed by the core's own id for the same reason startCore is. */
  private noteColdSnapshot(entry: CatalogEntry): void {
    const id = entry.core.projectId;
    if (!id) return;
    this.sessionIndex.noteProject(id, basename(entry.path), entry.core.listSessions(true));
    this.noteRepoKey(id, entry.path);
  }

  /** Refresh one project's repo key, re-advertising if it moved: the advert
   *  carries it as `gitRemote`, and the advert a core start triggers goes out
   *  before the git probe answers. */
  private noteRepoKey(projectId: string, projectPath: string): void {
    void this.repoKeys
      .note(projectId, projectPath)
      .then((changed) => { if (changed) this.readvertiseToControlPlane(); })
      .catch((err) => log.warn({ err, projectId }, "host: repo key refresh failed"));
  }

  async stop(projectId: string): Promise<void> {
    this.scheduler?.interruptProject(projectId, "Project stopped by user");
    this.schedulerObservers.get(projectId)?.();
    this.schedulerObservers.delete(projectId);
    const entry = this.cores.get(projectId);
    if (!entry) return;
    this.noteColdSnapshot(entry);
    this.cores.delete(projectId);
    // A promoted local core holds a native project binding separate from its loopback session
    // (core.shutdown only closes the primary binding, which a local core
    // never set). Stop the promoted binding explicitly so it cannot outlive teardown.
    try { entry.promotion?.stop(); } catch (e) { log.warn("Failed to stop promotion for %s: %s", projectId, e instanceof Error ? e.message : String(e)); }
    await entry.core.shutdown();
  }

  /** Erase every machine-side trace of a project so reopening the same folder
   *  starts clean. The app calls this on project delete: `sessions.json` is the
   *  AUTHORITATIVE session list (the app merely caches it), so without this a
   *  removed project's sessions reload on the next open. Each step is
   *  best-effort — a failure in one must never strand the others:
   *    1. stop a warm core (kills its PTYs + any native project binding),
   *    2. reclaim the project's managed worktrees,
   *    3. delete the on-disk store dir (`agents/<id>/`, holding sessions.json),
   *    4. drop what the project owns that step 3's disk delete cannot reach:
   *       its session index rows, any session-bus state the shared coordinator
   *       still holds IN MEMORY — a session loaded before this call pins its
   *       owning project at load time and does not notice the delete — and
   *       every session-bus ROW it owns, which live in one MACHINE-level
   *       database outside `agents/<id>/` and would otherwise outlive every
   *       other trace of the project,
   *    5. drop the seen-catalog hint (also clears the stale projects.json entry).
   *  Step 2's position is the invariant, not a preference: it reads
   *  `agents/<id>/checkouts.json`, which step 3 deletes, and it resolves the
   *  repository from `seenProjects`, which step 5 drops — so anywhere later it
   *  would leak the worktrees with nothing left able to name them.
   *  Deliberately does NOT touch the machine's mobile-access switch: that is
   *  machine-wide policy, and deleting one project must not turn the machine
   *  off (or on) for every other.
   *  Idempotent: forgetting an unknown/already-forgotten id is a no-op. */
  async forget(projectId: string): Promise<void> {
    const checkouts = await new CheckoutStore(resolveAbDir(), projectId).read();
    if (!checkouts.healthy || checkouts.records.some((checkout) => checkout.scheduleOwnerId)) {
      throw new Error("Delete this project's schedules before forgetting its schedule-owned workspaces");
    }
    if (this.scheduler?.hasActiveProject(projectId)) {
      throw new Error("Stop this project's scheduled runs before forgetting it");
    }
    await this.stop(projectId);
    await this.reclaimManagedCheckouts(projectId);
    // Before the store dies: sessions.json is the only record of which checkouts
    // hold handoff files.
    await SessionManager.removePersistedHandoffs(resolveAbDir(), projectId).catch((e) => {
      log.warn("host: forget(%s) could not remove handoff files: %s", projectId, e instanceof Error ? e.message : String(e));
    });
    this.deleteProjectStores(projectId);
    this.sessionIndex.forgetProject(projectId);
    this.repoKeys.forgetProject(projectId);
    // The coordinator's in-memory session states are the other half of the
    // same leak: a session loaded before this forget() (a live exchange, or a
    // boot-time resume()) is still cached with its `projectId` pinned to this
    // project, and a held-message retry after step 3 deleted the directory
    // would otherwise recreate it under that pinned id. Called after the index
    // drop above on purpose — see forgetProjectStates's own doc on why it must
    // not re-derive ownership through `projectIdFor`.
    this.sessionBus.forgetProjectStates(projectId);
    // Last of the bus reclaims, and after the in-memory drops above on
    // purpose: this is the durable one, and a session state still
    // cached here could otherwise write its rows straight back behind it. What
    // step 3 deleted was `agents/<projectId>/`, which holds only the artifact
    // bytes now — every record the project owned is a row in the machine-level
    // database, filed under an id nothing left on this machine could name.
    removeSessionBusProject(resolveAbDir(), projectId);
    if (this.seenProjects.delete(projectId)) this.flushSeen();
    // Unconditional: the advert IS the seen catalog now, so a forgotten project
    // must vanish from a live phone's picker without waiting for a reconnect
    // (the advertisement is otherwise only re-sent on handshake).
    this.readvertiseToControlPlane();
  }

  /** Force-remove every managed worktree of a project being forgotten, before
   *  the metadata naming them dies with `agents/<id>/`. Uncommitted edits inside
   *  one are destroyed, deliberately: forget() already deletes sessions.json
   *  unconditionally, so a refusal would only produce a half-forgotten project
   *  plus a worktree nothing can ever reach. The `antgrid/*` branches survive,
   *  which bounds the loss to work the user never committed. */
  private async reclaimManagedCheckouts(projectId: string): Promise<void> {
    try {
      const manager = new WorktreeManager({
        abDir: resolveAbDir(),
        resolveRepoPath: async (id) => this.seenProjects.get(id)?.path,
      });
      const { reclaimed, stranded, root } = await manager.reclaimForgottenProject(projectId);
      if (stranded > 0) {
        log.warn("host: forget(%s) left %d managed worktree(s) in %s that Git would not release; the metadata naming them is gone", projectId, stranded, root);
      } else if (reclaimed > 0) {
        log.info("host: forget(%s) reclaimed %d managed worktree(s)", projectId, reclaimed);
      }
    } catch (e) {
      log.warn("host: forget(%s) could not reclaim managed worktrees: %s", projectId, e instanceof Error ? e.message : String(e));
    }
  }

  /** Delete a project's on-disk per-project dirs (best-effort). Two locations,
   *  both keyed by projectId under the `~/.antgrid` root. Directories only:
   *  what the session bus keeps is rows, and `removeSessionBusProject` in
   *  `forget()` is what reclaims those.
   *    - `agents/<id>/`   — SessionManager's `sessions.json` (the authoritative
   *      session list) and the session bus's artifact BYTES; MUST mirror
   *      `join(storeDir, "agents", projectId)`.
   *    - `projects/<id>/` — legacy ephemeral-pubkey dir. No longer written (the
   *      pubkey is in-memory only), but older bridges left these behind; clean
   *      them so a forgotten project leaves nothing on disk. */
  private deleteProjectStores(projectId: string): void {
    const abDir = resolveAbDir();
    for (const dir of [join(abDir, "agents", projectId), join(abDir, "projects", projectId)]) {
      try {
        rmSync(dir, { recursive: true, force: true });
      } catch (e) {
        log.warn("host: failed to delete %s: %s", dir, e instanceof Error ? e.message : String(e));
      }
    }
  }

  async shutdown(reason?: string): Promise<void> {
    this.stopping = true;
    if (this.remoteStartTimer) {
      clearTimeout(this.remoteStartTimer);
      this.remoteStartTimer = null;
    }
    await this.scheduler?.close();
    this.scheduler = null;
    for (const unsubscribe of this.schedulerObservers.values()) unsubscribe();
    this.schedulerObservers.clear();
    // Persist the hint catalog up front so memory↔disk agree on a clean exit
    // (and so it survives even if a force-kill backstop fires before the slower
    // core teardown below finishes).
    this.flushSeen();
    if (this.heartbeatTimer) {
      clearInterval(this.heartbeatTimer);
      this.heartbeatTimer = null;
    }
    this.stopBusKeyWatch?.();
    this.stopBusKeyWatch = null;
    this.machineDirectory?.stop();
    this.machineDirectory = null;
    this.remoteDirectory.setUnservedListener(null);
    this.directoryRefresher?.stop();
    this.directoryRefresher = null;
    this.busRequests?.stop();
    this.busRequests = null;
    this.busTransport?.stop();
    this.busTransport = null;
    await this.controlPlaneRelay?.close();
    this.controlPlaneRelay = null;
    this.controlPlaneBus = null;
    this.remoteRuntime?.maint.stop();
    // The one machine-wide coordinator's retry timer. Stopped here, once, at
    // process exit — never inside a project core's own `shutdown()`, which
    // runs on a routine LRU eviction too and must not silence retries for
    // every OTHER project still warm on this machine.
    this.sessionBus.stop();
    this.gitScheduler.dispose();
    // Always close the paired-phones fs.watch handle, even if the control plane
    // was never started, so tests don't leak handles (Windows EBUSY).
    this.stopPhonesWatch?.();
    this.stopPhonesWatch = null;
    // Persist admissions coalesced since the last touch flush, so `last seen`
    // reflects the end of the session rather than the last whole minute of it.
    this.pairedPhonesStore.close();
    await this.control?.stop();
    if (this.control) removeHostFile(hostFilePath());
    this.control = null;
    const entries = [...this.cores.values()];
    this.cores.clear();
    for (const e of entries) { try { e.promotion?.stop(); } catch (err) { log.warn("Failed to stop promotion for %s during shutdown: %s", e.core.projectId, err instanceof Error ? err.message : String(err)); } }
    await Promise.all(entries.map((e) => e.core.shutdown(reason).catch(() => {})));
    this.releaseMemoryGate?.();
    this.memory.close();
    // Every core's `TerminalManager` shares this ONE store; close it only
    // once every core has stopped using it, which the await above guarantees.
    closeTerminalHistoryStore();
  }

  // --- internals ---

  private resultFor(entry: CatalogEntry): OpenResult {
    return { running: true, connect: entry.core.localConnectInfo };
  }

  private identityFor(mode: "local" | "remote"): DeviceIdentity {
    if (mode === "remote") return this.requireRemoteConfig().identity;
    // Local identity is ephemeral and unused for trust (loopback + token is the
    // boundary). One fresh identity per local core preserves today's behavior.
    return { deviceId: randomUUID(), deviceName: "local", createdAt: new Date().toISOString() };
  }

  /** Stream-attach surface for a project core: it attaches its bus to the ONE
   *  native host connection rather than owning a peer connection. `projectId`
   *  is carried in `opts` (the project stream open frame names it, not a
   *  host-allocated id), so the wrapper needs no per-project bookkeeping of its
   *  own — it passes straight through to `ProjectStreamRegistry.attach`. */
  private remoteDepsFor(projectId: string): ProjectCoreRemoteDeps {
    const client = this.controlPlaneRelay;
    if (!client) throw new Error("HostServer: native remote connection not started (call startRemoteControlPlane first)");
    return {
      attachStream: (bus, opts) => client.attachStream(bus, opts),
      establishedPeers: () => client.establishedPeers(),
      peerSession: (peerId) => client.peerSession(peerId),
      // client.deviceId, NOT the one from identityFor(): a local core is handed a fresh
      // randomUUID(), which addresses no machine the phone knows.
      machineDeviceId: () => client.deviceId,
      sendPushDeliver: (m) => client.sendPushDeliver(m),
      accountDisowns: (deviceId, ed25519Pub) => client.accountDisowns(deviceId, ed25519Pub),
    };
  }

  /** Cold deletion still owns the same safe worktree lifecycle as a warm core.
   * The repository path is resolved exclusively from this host's seen catalog. */
  private async deleteColdSession(
    projectId: string,
    sessionId: string,
    options: { force?: boolean; removeCheckout?: boolean; deleteBranch?: boolean },
  ): Promise<boolean> {
    const key = `${projectId}/${sessionId}`;
    if (this.coldDeletes.has(key)) {
      throw new WorktreeError("WORKTREE_DELETE_IN_PROGRESS", "This session is already being deleted.");
    }
    // Registered synchronously: the call below runs its body only up to its
    // first await before handing back a promise, and nothing else can be
    // scheduled in that window — so a second caller cannot slip past the check
    // above the way the warm path's first attempt at this could.
    const run = this.runColdDelete(projectId, sessionId, options);
    this.coldDeletes.set(key, run.catch(() => {}));
    try {
      return await run;
    } finally {
      this.coldDeletes.delete(key);
    }
  }

  /** Settle every cold delete in flight for [projectId]. Failures are waited
   *  out, not rethrown: the caller is opening a project, and a delete that
   *  failed has already put its own error in front of whoever asked for it. */
  private async awaitColdDeletes(projectId: string): Promise<void> {
    const prefix = `${projectId}/`;
    const pending = [...this.coldDeletes]
      .filter(([key]) => key.startsWith(prefix))
      .map(([, promise]) => promise);
    if (pending.length > 0) await Promise.allSettled(pending);
  }

  private async runColdDelete(
    projectId: string,
    sessionId: string,
    options: { force?: boolean; removeCheckout?: boolean; deleteBranch?: boolean },
  ): Promise<boolean> {
    // An open already in flight means this project is BECOMING warm, and the
    // core it builds will `start()` sessions off the very row about to be
    // removed. Hand the delete to it: `SessionManager.deleting` covers the
    // window from the other side, and it covers it better — it also refuses the
    // checkout-variable verbs. No cycle with `open()`'s own wait on this map:
    // that wait completes before `opening` is ever set.
    const opening = this.opening.get(projectId);
    if (opening) {
      await opening.catch(() => {});
      const warm = this.cores.get(projectId);
      if (warm) return warm.core.deleteSession(sessionId, options);
    }
    const persisted = await SessionManager.readPersisted(resolveAbDir(), projectId, true);
    const session = persisted.find((entry) => entry.id === sessionId);
    if (!session) return false;
    this.refuseColdLeadDelete(projectId, session);
    if (!isManagedCheckoutKind(session.checkoutKind)) {
      return this.deleteColdSessionBusThenRow(projectId, sessionId);
    }
    // A forked "current workspace" session shares its checkout with siblings, so
    // removing the worktree here would delete THEIR working tree — with the
    // dirty/unpushed preflight having only ever looked at the shared tree, and
    // `force` from a dialog that described this row's changes. Detach instead,
    // mirroring SessionManager.deleteAttachedMemberLocked. `CheckoutRecord`'s
    // singular `sessionId` is informational (nothing reads it), so the row can
    // simply go.
    const members = persisted.filter((entry) => entry.checkoutId === session.checkoutId);
    const checkoutStore = new CheckoutStore(resolveAbDir(), projectId);
    const checkoutState = await checkoutStore.read();
    if (!checkoutState.healthy) throw new Error("Checkout storage could not be read completely");
    const checkout = checkoutState.records.find((record) => record.id === session.checkoutId);
    if (members.length > 1 || checkout?.scheduleOwnerId) {
      await checkoutStore.update(session.checkoutId, (record) => record.sessionId === sessionId
        ? { ...record, sessionId: members.find((member) => member.id !== sessionId)?.id ?? null }
        : record);
      return this.deleteColdSessionBusThenRow(projectId, sessionId);
    }
    if (options.removeCheckout === false) {
      throw new WorktreeError("WORKTREE_CONFLICT", "A session with its own worktree must remove that worktree when deleted.");
    }
    const manager = new WorktreeManager({
      abDir: resolveAbDir(),
      resolveRepoPath: async (id) => this.seenProjects.get(id)?.path,
    });
    // Nothing left to reclaim: the checkout row was reconciled away, or died
    // with a forgotten project's store. The cold path must not be able to
    // refuse a session the warm path deletes — the drawer's delete reaches
    // whichever one is live.
    if (!await manager.recordFor(projectId, session.checkoutId)) {
      return this.deleteColdSessionBusThenRow(projectId, sessionId);
    }
    // The manager repeats the dirty/unpushed preflight and only removes metadata
    // after Git confirms removal. Persist the session row last.
    await manager.remove({
      checkoutId: session.checkoutId,
      force: options.force === true,
      deleteBranch: options.deleteBranch === true,
    });
    return this.deleteColdSessionBusThenRow(projectId, sessionId);
  }

  /** A warm core refuses these deletes in its session manager; a cold row has
   *  no manager, so the same rule is applied here, whatever the lead flag says:
   *  a row left by an earlier run must stay as contained as a live one.
   *  The persisted row already carries the lead fields through the fail-closed
   *  parsers (a damaged field reads as a marker, never as absent). */
  private refuseColdLeadDelete(projectId: string, session: Pick<SessionEntry, "role" | "leadTaskId" | "leadHandedOver">): void {
    const { role, leadTaskId, leadHandedOver } = session;
    if (isLeadRow({ role })) {
      throw new LeadRefusal("LEAD_ROW_LOCKED", "The orchestrator's row cannot be deleted from here.");
    }
    if (!leadOwned({ leadTaskId })) return;
    // With the Lead off nobody would ever give it back, and it is the user's own session.
    if (leadHandedOver && !leadEnabled(this.opts.env)) return;
    const load = loadLeadStore(resolveAbDir(), projectId);
    const task = load.kind === "ok" && leadTaskId !== UNREADABLE_LEAD_MARKER
      ? load.state.tasks.find((t) => t.id === leadTaskId)
      : undefined;
    if (!task || task.closedAt === undefined) {
      throw new LeadRefusal("LEAD_WORKER_GATED", "This worker belongs to a task that is not closed yet.");
    }
  }

  /** The bus half of a cold-deleted session — no core ever holds a handle on
   *  this project, so nothing else ever sweeps it. Runs BEFORE
   *  `SessionManager.deletePersisted`, which persists the row's removal LAST on
   *  purpose (a failed removal leaves something to retry): sweeping first means
   *  a crash between the two still leaves the row in place to retry against,
   *  where sweeping after would let a persisted row-removal outlive the only
   *  thing that would ever revisit these bytes. Mirrors `forget()`'s own
   *  `reclaimManagedCheckouts` running before `deleteProjectStores`, "before the
   *  metadata naming them dies". Idempotent: `removeSessionBusSession` is a
   *  force-remove, so a retried delete sweeps a no-op.
   *
   *  The session index is dropped here and NOT left to `noteProject`: this
   *  path runs only for a project with no warm core, so none of that method's
   *  three edges is coming, and a stale row means `self()` still answers for
   *  the deleted session — the peer's next retry then applies and writes the
   *  message log back, re-creating the directory just removed, with no session
   *  row left anywhere able to name it for a second reclaim.
   *
   *  One piece of bus state is knowingly left behind: this project's persisted
   *  `deliveries.json` lines for the session. That file is owned by a warm
   *  `ProjectCore` (`forgetBusLines`), which is exactly what this path does
   *  not have, and writing it from here would put a second writer on it. The
   *  lines are undeliverable and hold a slot against `MAX_QUEUED_LINES` until
   *  the project next warms — a bounded, per-project residue, unlike the
   *  machine-wide hydration the two sweeps above prevent. */
  private async deleteColdSessionBusThenRow(projectId: string, sessionId: string): Promise<boolean> {
    this.sessionBus.forget(sessionId);
    this.sessionIndex.forgetSession(projectId, sessionId);
    try {
      removeSessionBusSession(resolveAbDir(), projectId, sessionId);
    } catch (err) {
      log.warn("could not remove the session-bus store for %s: %s", sessionId, err);
    }
    const removed = await SessionManager.deletePersistedRow(resolveAbDir(), projectId, sessionId);
    // After the row, like the worktree: a failed row removal leaves the files
    // for the retry that still has something to name them by.
    if (removed) await removeHandoff(join(resolveAbDir(), "agents", projectId), removed.forkHandoff?.root, sessionId);
    return removed !== undefined;
  }

  private async evictIfNeeded(justOpened: string): Promise<void> {
    const cap = this.opts.warmCap ?? kHostWarmCap;
    let evictedAny = false;
    while (this.cores.size > cap) {
      const victim = this.selectEvictionVictim(justOpened);
      if (!victim) break;
      const entry = this.cores.get(victim);
      this.schedulerObservers.get(victim)?.();
      this.schedulerObservers.delete(victim);
      if (entry) this.noteColdSnapshot(entry);
      this.cores.delete(victim);
      try { entry?.promotion?.stop(); } catch (e) { log.warn("Failed to stop promotion for evicted core %s: %s", victim, e instanceof Error ? e.message : String(e)); }
      log.info(`host: evicting LRU core ${victim} (cap ${cap})`);
      // Await teardown so eviction is observable (discovery file removed) before
      // open() returns. open() already awaits core.start(), so this is consistent.
      await entry?.core.shutdown("evicted").catch(() => {});
      evictedAny = true;
    }
    // A phone's picker shows running:true for native-bound warm cores; an evicted
    // core must flip back to running:false there. Its native binding closes with the core,
    // but the control-plane advertisement is the picker-facing signal. The
    // app-side warm cap (kWarmCapRelay) can exceed this
    // host cap, so without this re-advertise the app may still believe an evicted
    // project is warm.
    if (evictedAny) this.readvertiseToControlPlane();
  }

  /** Least-recently-focused core, never the just-opened one. */
  private selectEvictionVictim(protect: string): string | null {
    let victim: string | null = null;
    let oldest = Infinity;
    for (const [id, e] of this.cores) {
      if (id === protect) continue;
      if (this.scheduler?.hasActiveProject(id)) continue;
      if (e.core.leadKeepsWarm) continue;
      if (e.lastFocusedMs < oldest) { oldest = e.lastFocusedMs; victim = id; }
    }
    return victim;
  }

  private tick(): number { return ++this.nowCounter; }

  /** The catalog ids one whole-machine card answers for: most recently active
   *  first, capped. `seenProjects` is insertion-ordered and only ever grows (a
   *  prune drops an id only once its path is gone), so taking it raw would spend
   *  a bounded probe budget on the projects touched longest ago — and would
   *  spend one probe per project the install has ever opened. */
  private recentSeenProjectIds(): string[] {
    return [...this.seenProjects.entries()]
      .sort((a, b) => (b[1].lastActiveAt ?? "").localeCompare(a[1].lastActiveAt ?? ""))
      .slice(0, MAX_CAPABILITY_CARD_PROJECTS)
      .map(([id]) => id);
  }

  /** Stamp `lastActiveAt` for an already-seen project and persist. Called by
   *  BOTH the warm-reopen branch of open() and (via the set+flush in) startCore,
   *  so projects.json never goes stale after a restart — the warm path used to
   *  mutate memory only, losing the most-recent-use stamp on the next launch. */
  private touchSeenProject(projectId: string): void {
    const seen = this.seenProjects.get(projectId);
    if (!seen) return;
    seen.lastActiveAt = new Date().toISOString();
    this.flushSeen();
  }

  /** Best-effort persist of the non-authoritative seen-projects hint catalog. A
   *  write failure must NEVER break opening/focusing a project — it's a non-secret
   *  cache the read path already tolerates losing. */
  private flushSeen(): void {
    try { flushSeenProjects(seenProjectsPath(), this.seenProjects); }
    catch (e) { log.warn("host: failed to persist projects.json (hint only): %s", e); }
  }
}

// --- seen-projects hint catalog (NON-AUTHORITATIVE) ---
// A tiny {version,projects} read/write mirroring paired-phones.ts's helpers.
// projects.json is non-secret (no chmod 0600); corrupt/missing → empty Map,
// never throws.

/** One entry in the non-authoritative known-projects hint catalog. */
export interface SeenProject {
  path: string;
  label?: string;
  lastActiveAt?: string;
}

interface SeenProjectsFileShape {
  version: 1;
  projects: Record<string, SeenProject>;
}

function projectLabel(seen: SeenProject): string { return seen.label ?? basename(seen.path); }

function seenProjectsPath(): string {
  return join(resolveAbDir(), "agents", "projects.json");
}

export function loadSeenProjects(path: string): Map<string, SeenProject> {
  if (!existsSync(path)) return new Map();
  try {
    const parsed = JSON.parse(readFileSync(path, "utf8")) as SeenProjectsFileShape;
    if (parsed.version !== 1 || typeof parsed.projects !== "object" || parsed.projects === null) {
      return new Map();
    }
    return new Map(Object.entries(parsed.projects));
  } catch {
    return new Map();
  }
}

export function flushSeenProjects(path: string, map: Map<string, SeenProject>): void {
  const dir = join(path, "..");
  if (!existsSync(dir)) mkdirSync(dir, { recursive: true });
  const data: SeenProjectsFileShape = { version: 1, projects: Object.fromEntries(map) };
  writeFileSync(path, JSON.stringify(data, null, 2));
}
