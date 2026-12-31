import { memoryLaunchEnabled } from "./agent-host";
import { existsSync, readFileSync } from "node:fs";
import { readFile } from "node:fs/promises";
import { isAbsolute, join, relative, resolve, sep } from "node:path";
import { z } from "zod";
import { logger } from "./logger";
const log = logger.child({ component: "session-manager" });
import {
  resolveAgent,
  suppressesOscNotifications,
  suppressesOscTitle,
} from "./agent-runtime";
import { injectsHookAliveProbe } from "./agent-runtime";
import { agentSpec } from "./agent-runtime";
import { DEFAULT_CHAT_AGENT } from "antgrid-agents/defaults";
import { alertChannelEnv } from "./agents/project-hook-alerts";
import { resolveApprovalPolicy } from "./agent-runtime";
// Aliased: this module declares its own, unrelated `AgentSpec` (the launch
// triple) right below.
import type { AgentSpec as RegistryAgentSpec } from "antgrid-agents/contracts";
import type { ApprovalPolicy, TerminalObservationAvailability } from "antgrid-agents/contracts";
import { schedulingModesForAgent } from "antgrid-agents/builtins";
import { NO_OBSERVATION } from "antgrid-agents/launch-inject";
import { stripAnsi } from "./ansi";
import { agentSessionGone, resumeArgv, sessionResumable } from "./agent-resume";
import { isChatCapableTool } from "./agent-runtime";
import type { PreparedTerminalLaunch } from "antgrid-agents/terminal-launch";
import { agentRuntime, prepareTerminalLaunch } from "./agent-runtime";
import type { AgentRuntime } from "antgrid-agents/runtime";
import { createAgentRunScope, TerminalAgentEventSchema, type TerminalAgentEvent } from "antgrid-agents/contracts";
import { TITLE_RANKS, titleRankValue, type TitleRank } from "./session-namer";
import type { WorkStatus } from "./protocol";
import type { TerminalManager } from "./terminal-manager";
import { AGENT_GRACE_MS, terminalInvocationHost } from "./terminal-session";
import { windowsShellLimit } from "./terminal-invocation";
import type { AbMessage, SessionEntry } from "./protocol";
import {
  CHECKOUT_KINDS,
  CHECKOUT_STATES,
  DURABLE_SETUP_STATES,
  isManagedCheckoutKind,
  type CheckoutKind,
  type CheckoutRecord,
  type CheckoutSetupProgress,
  type CheckoutState,
  type DurableSetupState,
  type SetupState,
} from "./worktrees/checkout-types";
import { CheckoutStore } from "./worktrees/checkout-store";
import { isInWorktreeRoot, WorktreeError, type WorktreeManager } from "./worktrees/worktree-manager";
import { logWorktreeEvent, worktreeErrorCode } from "./worktrees/worktree-log";
import { createKeyedLock } from "./keyed-lock";
import { atomicWriteFile } from "./discovery";
import { runGit } from "./worktrees/project-resolver";
import {
  EXCERPT_FILE, materializeHandoff, readPlacedHandoff, readPredecessorTask, removeHandoff, stageHandoff, stageLegacyText, sweepHandoffs,
} from "./handoff/handoff-dir";
import { handoffPrompt } from "./handoff/handoff-prompt";
import { renderLeadHandoffPrompt } from "./lead/templates";
import {
  isLeadRow, LEAD_WORKER_TOOLS, leadOwned, LeadRefusal, PersistedLeadRoleSchema, PersistedLeadTaskIdSchema, type LeadErrorCode,
} from "./lead/contracts";

export interface AgentSpec {
  command: string;
  name: string;
  args?: string[];
  workingDir?: string;
}

export interface SessionLaunchSpec {
  tool?: string;
  command?: string;
  args?: string;
  // 'chat' routes session:start to the structured driver instead of a PTY.
  mode?: "terminal" | "chat";
  approvalPolicy?: ApprovalPolicy;
  /** Shared is the historical default. Worktree is host-gated and never accepts
   * a path from the caller. */
  isolation?: "shared" | "worktree";
  /** An explicitly selected local branch to use as a base for a worktree. */
  baseBranch?: string;
  /** Host-internal ownership; never accepted by the session message schema. */
  scheduleOwnerId?: string;
  /** Host-internal: the permission mode a scheduled chat run starts in. */
  scheduledChatMode?: string;
  /** Host-internal: start from the backend's default permission mode rather
   *  than the last-used one, for a session another machine asked for. */
  withoutInheritedChatMode?: boolean;
  /** Host-internal: this row is the project's lead. Never accepted by the session message schema. */
  leadRole?: "lead";
  /** Host-internal: this row is a worker the lead started for a task. Never
   *  accepted by the session message schema. `checkoutId` reuses the task's
   *  existing copy instead of cutting a new one. With no `branch` the worker
   *  runs in the project folder itself (shared isolation); a branch always
   *  needs its own worktree. */
  leadWorker?: { taskId: string; branch?: string; checkoutId?: string };
}

export interface ScheduledSessionSpec {
  scheduleId: string;
  name: string;
  agentId: string;
  mode: "terminal" | "chat";
  approvalPolicy: ApprovalPolicy;
  workspace: "shared" | "worktree";
  baseBranch?: string;
  checkoutId?: string;
  /** The chat config `mode` id; absent means the backend default. Ignored for terminal runs. */
  chatMode?: string;
}

export interface ScheduledSessionIdentity {
  sessionId: string;
  runtimeGeneration: string;
  checkoutId: string;
}

export interface PreparedScheduledSession extends ScheduledSessionIdentity {
  deliverPrompt(prompt: string): Promise<void>;
}

export interface ScheduledSessionObservation extends ScheduledSessionIdentity {
  status: "running" | "needs-input" | "completed" | "failed" | "interrupted";
  reason?: string;
}

/** A Windows command line cannot carry a NUL or exceed its length limit, and
 * cmd.exe cannot carry a newline, so an opening prompt that would trip one of
 * those is typed into the terminal instead of passed in argv.
 * Left alone when dropping the prompt would not cure it, so the spawn still fails loudly. */
function typeUncarriablePrompt(launch: PreparedTerminalLaunch, toolName: string): PreparedTerminalLaunch {
  const count = launch.promptArgCount;
  if (process.platform !== "win32" || launch.promptDelivery !== "included" || !count) return launch;
  const host = terminalInvocationHost({ ...process.env, ...launch.env });
  const reason = windowsShellLimit({ command: launch.command, args: launch.args, invocationKind: launch.invocationKind }, host);
  if (!reason) return launch;
  const args = launch.args.slice(0, launch.args.length - count);
  if (windowsShellLimit({ command: launch.command, args, invocationKind: launch.invocationKind }, host)) return launch;
  log.info({ reason, agent: toolName }, "opening prompt will be typed into the terminal because the Windows command line cannot carry it");
  return { ...launch, args, promptArgCount: undefined, promptDelivery: "buffered" };
}

function bypassReach(risk: "bypasses-approvals" | "bypasses-approvals-and-sandbox" | undefined): number {
  return risk === "bypasses-approvals-and-sandbox" ? 2 : risk === "bypasses-approvals" ? 1 : 0;
}

function scheduledLaunchError(code: string, message: string): Error & { code: string } {
  return Object.assign(new Error(message), { code });
}

export type ForkWorkspace = "copy" | "current";

export interface DeleteSessionOptions {
  force?: boolean;
  /** A session's sole ownership requires reclaiming its managed checkout. */
  removeCheckout?: boolean;
  /** Explicit opt-in; managed branches are preserved by default. */
  deleteBranch?: boolean;
}

export interface SessionManagerOpts {
  agentRuntime?: AgentRuntime;
  onAgentEvent?: (sessionId: string, event: TerminalAgentEvent) => void;
  onScheduledObservation?: (observation: ScheduledSessionObservation) => void;
  projectId: string;
  storeDir: string;                  // ~/.antgrid root
  /**
   * Absolute project directory. Used as the cwd fallback for sessions whose
   * `agent.workingDir` is unset — without this, `terminal-session.ts` would
   * fall through to `process.cwd()`, which is the agent process's cwd and
   * not necessarily the project folder.
   */
  projectPath: string;
  terminalManager: TerminalManager;
  agentSpec: AgentSpec;
  sendMessage: (msg: unknown) => void;
  /** This session's status in the owning core's work reduction, stamped onto
   *  each `session:updated` entry. Injected rather than folded here so there is
   *  exactly one per-session reduction; absent for a bare core with no owner,
   *  which then advertises no status at all. */
  sessionWorkStatusFor?: (sessionId: string) => WorkStatus | undefined;
  /** Locally supplied adapter configuration, keyed by registry identity. */
  adapterOptions?: Record<string, Record<string, unknown>>;
  /** Override for how long setMode waits on the old runtime's teardown. Unset in
   *  production → TEARDOWN_TIMEOUT_MS; tests inject a short one to exercise the
   *  timeout path without stalling. */
  teardownTimeoutMs?: number;
  /** Called by start()/stop() for a mode:'chat' session instead of the PTY path.
   *  Injected by agent-core to drive the StructuredAgentManager. */
  onStartChat?: (opts: { sessionId: string; tool: string; resumeId?: string; config?: Record<string, string>; initialPrompt?: string; approvalPolicy: ApprovalPolicy }) => void | Promise<void>;
  /** May return the teardown promise. The structured driver's dispose is what
   *  releases the agent's own process lock (codex's ~/.codex sqlite), so a
   *  caller that restarts this slot on another runtime must be able to await
   *  it — a void-returning implementation stays valid. */
  onStopChat?: (sessionId: string) => void | Promise<void>;
  /** Consulted at the top of start(), so it also covers internal starts
   *  (memory restart, update restart) that never pass the message handler. */
  startGuard?: (entry: PersistedEntry) => { code: string; message: string } | null;
  /** False until every checkout-variable workspace service is routed. */
  worktreeSessionsSupported?: boolean;
  /** Resolved lazily, never at construction: answering it costs a `git` spawn,
   *  and it is only ever consulted when an isolated session is created. Absent
   *  means "not a repository", so a caller that cannot answer fails closed. */
  isGitRepository?: () => Promise<boolean>;
  worktreeManager?: WorktreeManager;
  /** Construct the checkout-scoped runtime before a session can commit.
   *  `deferServices` still starts watchers, port detection and tunnels but
   *  holds the `services` block: auto-starting `bun run dev` against a worktree
   *  whose `node_modules` has not been provisioned yet is a guaranteed failure
   *  the user then has to read past. `startDeferredServices` releases them. */
  prepareCheckoutRuntime?: (checkout: CheckoutRecord, opts?: { deferServices?: boolean }) => Promise<void>;
  /** Release the `services` a `deferServices` preparation held back. */
  startDeferredServices?: (checkoutId: string) => Promise<void>;
  /** Kick off `worktree.setup` for a freshly cut managed checkout. Returns void
   *  rather than a promise on purpose: createWorktree must have replied and
   *  announced before this runs, and must never wait on it. Coarse transitions
   *  come back through `onProgress`; the live transcript is the setup
   *  terminal's own output. */
  runCheckoutSetup?: (
    checkout: CheckoutRecord,
    sessionId: string,
    onProgress: (progress: CheckoutSetupProgress) => void,
  ) => void;
  /** Kill a running setup's process tree and await it. Awaited before a managed
   *  checkout is removed: on Windows a live `bun install` holding the worktree
   *  as its cwd makes `git worktree remove` fail. */
  cancelCheckoutSetup?: (checkoutId: string) => Promise<void>;
  /** What this checkout's own antgrid.yaml asks of a provisioning run.
   *
   *  `declares` is whether there is a `worktree.setup` block AT ALL. It keeps
   *  "died mid-run" apart from "never had a run": every checkout cut before
   *  this feature shipped carries no marker either, and reporting those as
   *  `interrupted` puts a "Setup didn't finish" banner on every isolated session
   *  the user already had. It also gates the `services:` deferral.
   *
   *  `startAgent` is whether the agent waits for the run (see the config
   *  schema). Deliberately a SEPARATE axis from the deferral: `services:` stay
   *  held either way, because `bun run dev` against an empty `node_modules`
   *  fails with nobody watching, unlike an agent.
   *
   *  Unanswerable (an unreadable config) fails closed on BOTH: the doubt gets
   *  the banner, and it does not get to say the agent may skip the wait. */
  checkoutSetupPolicy?: (checkout: CheckoutRecord) => {
    declares: boolean;
    startAgent: "afterSetup" | "immediate";
  };
  /** Re-push the checkout's workspace state AFTER the session is announced.
   *  `prepareCheckoutRuntime` emits it too, but nothing replays a push frame
   *  and at that point no app knows the checkout exists — so its subscriber
   *  does not exist either, and the state (project name, git branch, commands)
   *  is lost until an unrelated event happens to re-emit. A terminal session
   *  hides that behind its own traffic; a chat session never does. */
  announceCheckoutRuntime?: (checkoutId: string) => void;
  teardownCheckoutRuntime?: (checkoutId: string) => Promise<void>;
  /** Resolves persisted IDs on every start; explicit unknown IDs never main-fallback. */
  resolveCheckout?: (checkoutId: string) => Promise<CheckoutRecord | undefined>;
  /** Reads checkout-local configuration after runtime preparation. */
  resolveAgentSpec?: (checkoutId: string) => Promise<AgentSpec>;
  /** The same configuration without waiting; undefined until the checkout's runtime was prepared. */
  knownAgentSpec?: (checkoutId: string) => AgentSpec | undefined;
}

export interface PersistedForkHandoff {
  state: "staged" | "materialized";
  sourceTool: string;
  root?: string;
}

export interface PersistedEntry {
  id: string;
  name: string;
  createdAt: number;
  lastUsedAt: number;
  lastUserAt?: number;
  archived: boolean;
  tool?: string;
  command?: string;
  args?: string;
  // PTY (terminal) vs structured-driver (chat) session. Fixed at creation —
  // the two use different backends, so there is no post-hoc switch.
  mode: "terminal" | "chat";
  approvalPolicy: ApprovalPolicy;
  // True once the user has named this session (manual rename or explicit
  // create-time name). Auto-naming from the agent title is suppressed forever
  // after — manual always wins. Backfilled from the name pattern on load.
  manuallyRenamed: boolean;
  // Which signal produced the current `name`, absent for a default name or one
  // derived from the terminal's OSC chrome. Durable because SessionNamer's copy
  // of the same precedence dies with the PTY: without it every restart lets the
  // per-turn first-message read rename the session back to its opening prompt,
  // and lets the naming gate spend another model spawn re-titling a session that
  // already has a real title. Released when a NEW conversation takes the slot —
  // see noteConversationStart and setAgentSession.
  autoTitleRank?: TitleRank;
  // Last-active agent-native conversation id for this slot (the agent's own
  // id-space, distinct from `id`). Persisted-only — never sent on the wire.
  // Overwrite-latest: whatever the agent last reported is "where you left off",
  // resumed on the next start(). See agent-resume.ts.
  agentSessionId?: string;
  // The agent's transcript/session file path when its hook supplied one
  // (claude). Used for local availability hints. Codex/
  // opencode don't post a path.
  agentTranscriptPath?: string;
  // Session-scoped structured-driver selections keyed by the wire config key the
  // app sent via agent:set-config (`model` | `effort` | `mode`), overwrite-latest
  // per key. Persisted-only — never on the wire (SessionEntry). Replayed through
  // driver.setConfig() on start so a restart restores the last-picked
  // model/mode/effort instead of reverting to the backend default.
  config?: Record<string, string>;
  checkoutId: string;
  checkoutKind: CheckoutKind;
  checkoutBranch?: string | null;
  checkoutState: CheckoutState;
  /** Persisted by older builds; read only so such a row can still be staged as a handoff file, then deleted. */
  forkTranscript?: string;
  /** Captured provider identity; never resolved again from the mutable source row. */
  forkSourceSessionId?: string;
  forkNativeMigrationError?: boolean;
  /** Raw-transcript files for a fork: staged beside sessions.json until the
   *  first launch, then placed in the checkout (`root` is the directory holding
   *  `.antgrid/handoff/`). Kept for the session's life so every delete path can
   *  find them without resolving the checkout again. */
  forkHandoff?: PersistedForkHandoff;
  /** Committed before dispatch: a restart must not repeat an uncertain native fork. */
  forkNativeAttempted?: boolean;
  conversationStart?: "fresh" | "resume" | "fork";
  /** The session `fork()` copied this one from. Provenance, not a link: the
   *  source may be renamed, archived or deleted, and nothing resolves it back.
   *  It is what still answers "forked from what" once the derived name below
   *  has been renamed away on either side. */
  forkedFromSessionId?: string;
  /** The schedule whose run created this session. Set before the first flush and
   *  never cleared, not even when the schedule is deleted: the scheduler's
   *  read-only rule for agent callers keys on it, and a continued session is
   *  still one a schedule launched. A fork starts without it. A value that
   *  parses as malformed is kept as a non-empty marker, so damage reads as
   *  "scheduled" rather than quietly lifting the restriction. */
  launchedByScheduleId?: string;
  /** Set on the lead's own row. A damaged value is kept as "unreadable" so the
   *  row stays contained instead of reading as an ordinary one. */
  role?: "lead" | "unreadable";
  /** Set on a row the lead started for a task; damage is kept as "unreadable". */
  leadTaskId?: string;
  /** With `leadTaskId`: the user's own session, handed over to the lead. */
  leadHandedOver?: true;
}

/** On-disk shape written by `flush()`; validated on read by PersistedFileSchema. */
interface FileShape {
  version: 1;
  sessions: PersistedEntry[];
}

const UNREADABLE_SCHEDULE_MARKER = "unreadable";

// One malformed row must not drop the rest: id/name are the only hard
// requirements; bad scalar fields fall back rather than failing the row. A
// non-bool legacy `archived` (older builds wrote truthy) is coerced, not
// rejected. `.catch(undefined)` turns a wrong-typed timestamp/string into a
// missing value the transform then defaults.
const PersistedEntrySchema = z
  .object({
    id: z.string().min(1),
    name: z.string().min(1),
    createdAt: z.number().finite().optional().catch(undefined),
    lastUsedAt: z.number().finite().optional().catch(undefined),
    lastUserAt: z.number().finite().optional().catch(undefined),
    archived: z.unknown().transform((v) => Boolean(v)),
    tool: z.string().optional().catch(undefined),
    command: z.string().optional().catch(undefined),
    args: z.string().optional().catch(undefined),
    mode: z.enum(["terminal", "chat"]).optional().catch(undefined),
    approvalPolicy: z.enum(["default", "bypass"]).optional().catch(undefined),
    manuallyRenamed: z.boolean().optional().catch(undefined),
    autoTitleRank: z.enum(TITLE_RANKS).optional().catch(undefined),
    agentSessionId: z.string().optional().catch(undefined),
    agentTranscriptPath: z.string().optional().catch(undefined),
    config: z.record(z.string(), z.string()).optional().catch(undefined),
    checkoutId: z.string().optional().catch(undefined),
    checkoutKind: z.enum(CHECKOUT_KINDS).optional().catch(undefined),
    checkoutBranch: z.string().nullable().optional().catch(undefined),
    checkoutState: z.enum(CHECKOUT_STATES).optional().catch(undefined),
    forkTranscript: z.string().optional().catch(undefined),
    forkNativeArgs: z.array(z.string()).optional().catch(undefined),
    forkSourceSessionId: z.string().min(1).optional().catch(undefined),
    forkNativeMigrationError: z.boolean().optional().catch(undefined),
    forkNativeAttempted: z.boolean().optional().catch(undefined),
    // Each field degrades alone: a damaged `state` re-materializes (which is
    // idempotent) rather than losing the marker and with it the files' owner.
    forkHandoff: z.object({
      state: z.enum(["staged", "materialized"]).catch("staged"),
      sourceTool: z.string().catch(""),
      root: z.string().optional().catch(undefined),
    }).optional().catch(undefined),
    conversationStart: z.enum(["fresh", "resume", "fork"]).optional().catch(undefined),
    forkedFromSessionId: z.string().optional().catch(undefined),
    // Deliberately no `.catch(undefined)`: that would turn a damaged marker into
    // "not scheduled". The transform below decides what a bad value means.
    launchedByScheduleId: z.unknown().optional(),
    role: PersistedLeadRoleSchema,
    leadTaskId: PersistedLeadTaskIdSchema,
    // No `.catch`, as above: a damaged mark must not make the user's session
    // look like one the lead made and may delete.
    leadHandedOver: z.unknown().optional(),
  })
  .transform((s): PersistedEntry => {
    const createdAt = s.createdAt ?? Date.now();
    const legacySource = s.forkNativeArgs?.length && s.tool
      ? agentSpec(s.tool)?.fork.decodeLegacyArgs?.(s.forkNativeArgs) : undefined;
    return {
      id: s.id,
      name: s.name,
      createdAt,
      lastUsedAt: s.lastUsedAt ?? createdAt,
      lastUserAt: s.lastUserAt ?? s.lastUsedAt ?? createdAt,
      archived: s.archived,
      tool: s.tool,
      command: s.command,
      args: s.args,
      // Files written before this feature lack mode → 'terminal' (PTY), the
      // only backend those builds had.
      mode: s.mode ?? "terminal",
      approvalPolicy: s.approvalPolicy ?? "default",
      // Backfill: files written before this feature lack the flag. A name that
      // isn't a default "Session N" was user-chosen → treat as manual so
      // live-follow never clobbers it. Default names start following.
      manuallyRenamed: s.manuallyRenamed ?? !isDefaultSessionName(s.name),
      // Deliberately NOT backfilled from the name: a file written before this
      // field existed cannot say whether its name was generated or read off the
      // opening prompt, and guessing "generated" would freeze every one of them
      // against ever being named properly. Absent means "behave as before" —
      // the rank starts describing the name from the next title that lands.
      autoTitleRank: s.autoTitleRank,
      agentSessionId: s.agentSessionId,
      agentTranscriptPath: s.agentTranscriptPath,
      config: s.config,
      checkoutId: s.checkoutId ?? "main",
      // Resolved together: a row whose checkoutId was lost (truncated write,
      // hand edit) but whose kind survived would otherwise claim to be a
      // managed worktree living in the primary tree, and the delete path would
      // route it to deleteManaged with `main` as the checkout to reclaim.
      checkoutKind: s.checkoutId ? (s.checkoutKind ?? "main") : "main",
      checkoutBranch: s.checkoutBranch,
      checkoutState: s.checkoutState ?? "ready",
      forkTranscript: s.forkTranscript,
      forkSourceSessionId: s.forkSourceSessionId ?? legacySource,
      forkNativeMigrationError: s.forkNativeMigrationError || (!!s.forkNativeArgs?.length && !legacySource && !s.forkSourceSessionId) || undefined,
      forkNativeAttempted: s.forkNativeAttempted,
      forkHandoff: s.forkHandoff && { ...s.forkHandoff, sourceTool: s.forkHandoff.sourceTool || s.tool || "" },
      conversationStart: s.conversationStart ?? (s.agentSessionId ? "resume" : "fresh"),
      forkedFromSessionId: s.forkedFromSessionId,
      launchedByScheduleId: s.launchedByScheduleId === undefined ? undefined
        : typeof s.launchedByScheduleId === "string" && s.launchedByScheduleId.length > 0
          ? s.launchedByScheduleId : UNREADABLE_SCHEDULE_MARKER,
      role: s.role,
      leadTaskId: s.leadTaskId,
      leadHandedOver: s.leadTaskId !== undefined && s.leadHandedOver !== undefined ? true : undefined,
    };
  });

const PersistedFileSchema = z.object({
  version: z.literal(1),
  sessions: z.array(z.unknown()),
});

/** Validate sessions.json content into raw persisted entries (Zod, no I/O).
 *  Shared by the instance `load()` and the static `readPersisted()` peek so the
 *  two never drift. A malformed row is skipped; a missing/corrupt/wrong-version
 *  file yields []. Never throws. */
function parsePersistedContent(raw: string | null): PersistedEntry[] {
  return parsePersistedDetailed(raw).entries;
}

/** `complete` is false whenever anything was dropped or unreadable, so a caller
 *  that deletes what the rows do not name can tell "no rows" from "rows we could
 *  not read". */
function parsePersistedDetailed(raw: string | null): { entries: PersistedEntry[]; complete: boolean } {
  if (raw === null) return { entries: [], complete: true };
  try {
    const file = PersistedFileSchema.safeParse(JSON.parse(raw));
    if (!file.success) return { entries: [], complete: false };
    const out: PersistedEntry[] = [];
    let complete = true;
    for (const s of file.data.sessions) {
      const entry = PersistedEntrySchema.safeParse(s);
      if (entry.success) out.push(entry.data);
      else complete = false;
    }
    return { entries: out, complete };
  } catch (err) {
    log.warn("sessions.json unreadable, treating as empty: %s", err);
    return { entries: [], complete: false };
  }
}

/**
 * The config a brand-new chat session for `tool` should start from: that of the most recently used, non-archived
 * chat session of the same tool that carries one. One function for the live manager and the schedule carry-over, so
 * the two cannot disagree about which session "last used" means.
 *
 * `skipScheduled` leaves out sessions a schedule launched: a run starts in its schedule's own mode and gets
 * `lastUsedAt = now`, so counting it would hand that mode to the user's next chat. The carry-over keeps them, because
 * a pre-`chatMode` scheduled session carries the very mode its schedule was inheriting.
 */
export function lastUsedChatConfig(
  entries: Iterable<Pick<PersistedEntry, "archived" | "mode" | "tool" | "config" | "lastUsedAt" | "launchedByScheduleId">>,
  tool: string,
  options: { skipScheduled?: boolean } = {},
): Record<string, string> | undefined {
  let best: Pick<PersistedEntry, "config" | "lastUsedAt"> | undefined;
  for (const e of entries) {
    if (e.archived || e.mode !== "chat" || e.tool !== tool) continue;
    if (options.skipScheduled && e.launchedByScheduleId !== undefined) continue;
    if (!e.config || Object.keys(e.config).length === 0) continue;
    if (!best || e.lastUsedAt > best.lastUsedAt) best = e;
  }
  return best?.config ? { ...best.config } : undefined;
}

/** The ONE publish primitive for sessions.json — every writer in this file goes
 *  through it, so there is a single scratch-name and rename-retry policy for the
 *  file. tmp + rename means a crash mid-write can never truncate it (which
 *  load()/readPersisted would then read as empty and silently drop every
 *  session).
 *
 *  It must never suspend, and that — not the lock — is what makes it safe. An
 *  await between writing the scratch file and renaming it is a window another
 *  writer lands in: the two would rename past each other and publish a blend.
 *  Being synchronous, it occupies one turn and nothing can interleave with it.
 *
 *  Do NOT make it take `withSessionsFile` itself. flushNow() reaches it off the
 *  lock on purpose (see there), so the lock is not an invariant it could restore
 *  — and createKeyedLock is not reentrant, so acquiring the key its two awaited
 *  callers already hold would hang every isolated-session create and every cold
 *  delete, permanently and with no error. */
function writePersistedAtomic(path: string, sessions: PersistedEntry[]): void {
  const file: FileShape = { version: 1, sessions };
  atomicWriteFile(path, JSON.stringify(file, null, 2), { fileMode: 0o600 });
}

/** Serializes the sessions.json writers that SUSPEND, keyed on the absolute file
 *  path — deletePersisted's read-modify-write, and the debounced flush queued
 *  behind it. It is deliberately not "every publish": flushNow() writes off the
 *  lock (see there), which is safe only because writePersistedAtomic occupies a
 *  single turn.
 *
 *  Module-level rather than per-instance because the static deletePersisted has
 *  no instance, and host-server can briefly hold two SessionManagers for one
 *  project across an evict/reopen. Nothing slow may ever be held under it —
 *  flushNowOrThrow sits on the isolated-create path the app waits on — and
 *  nothing may acquire withCheckoutMembership from inside it, since that lock is
 *  already held across flushNowOrThrow in the other order. */
const withSessionsFile = createKeyedLock();

/** True for an unedited default slot name ("Session 3") — one the user never
 *  named. Gates the auto-name backfill (a non-default name was user-chosen) and
 *  the OSC placeholder guard (the "Antigravity" fallback may only label a
 *  still-default slot, never overwrite a resolved name). */
export function isDefaultSessionName(name: string): boolean {
  return /^Session \d+$/.test(name);
}

const FLUSH_DEBOUNCE_MS = 200;
/** An exit later than this after a resume launch is the agent running, not an
 *  agent refusing to start. */
const RESUME_REFUSAL_WINDOW_MS = 30_000;
/** close()'s wait for handoff placements, kept inside the seconds a supervisor
 *  gives a shutting-down host. A placement is one rename, or a copy across
 *  volumes. */
const CLOSE_PLACEMENT_WAIT_MS = 3_000;
const PLACEMENT_LAUNCH_CANCELLED = "The launch was cancelled while the handoff files were being placed.";
// Upper bound on how long a mode flip or restart waits for the OLD runtime to be really
// gone. A wedged PTY or a driver whose dispose never settles must fail the flip
// rather than hang it forever.
const TEARDOWN_TIMEOUT_MS = 15_000;

/** Leading text of `session:result.error` when a mode flip aborted because the
 *  old runtime never tore down. This is the ONLY setMode failure that leaves
 *  the session stopped, so the app branches its copy on it rather than telling
 *  every failure to go restart something — keep in lockstep with
 *  `kTeardownTimeoutError` in app/lib/widgets/session_mode_control.dart. */
export const TEARDOWN_TIMEOUT_ERROR = "timed out tearing down session";

/** Leading text of `session:result.error` when a mode flip tore the old runtime
 *  down but could not bring the new one up. Like {@link TEARDOWN_TIMEOUT_ERROR}
 *  it leaves the session STOPPED — the app must not tell the user it is
 *  untouched — but the shutdown itself worked, so it gets its own copy. Keep in
 *  lockstep with `kRestartFailedError` in
 *  app/lib/widgets/session_mode_control.dart. */
export const RESTART_FAILED_ERROR = "failed to restart session after mode switch";

/** A session verb failure whose `code` reaches the app as `session:result.errorCode`.
 *  `TEARDOWN_TIMEOUT` and `RESTART_FAILED` leave the session stopped; the
 *  refusals are raised before anything was stopped. */
export class SessionVerbError extends Error {
  constructor(readonly code: "MEMORY_OFF" | "SCHEDULED_RUN" | "TEARDOWN_TIMEOUT" | "RESTART_FAILED", message: string) {
    super(message);
  }
}
// Live activity (keystrokes, notification bursts) fires many times a second;
// coalesce the session:updated emit so the drawer re-sort doesn't thrash.
const ACTIVITY_EMIT_DEBOUNCE_MS = 750;

/** A session's `worktree.setup` run. Runtime-only, deliberately absent from
 *  PersistedEntry: only the OUTCOME reaches disk (checkouts.json), so a bridge
 *  that dies mid-run comes back reporting `interrupted` rather than a run that
 *  nothing on this launch is alive to finish. */
interface SetupRuntime {
  /** Tells this run apart from the one a `rerun` replaced, and from the dying
   *  report of a run a cancel already killed: neither may overwrite the state
   *  the user has since been shown. Zero for a state recovered from disk, which
   *  has no runner behind it at all. */
  runId: number;
  state: SetupState;
  stepIndex: number;
  stepCount: number;
  stepName?: string;
  /** Every step's name, in plan order, for the app's ledger. Retained like
   *  `terminalId` rather than overwritten: a recovered state has none and a
   *  report that omits them must not blank a ledger already on screen. */
  stepNames?: string[];
  terminalId?: string;
  exitCode?: number;
  message?: string;
  startedAt: number;
  finishedAt?: number;
  /** A start held behind this run. Never persisted — `initialPrompt` is
   *  one-shot launch state everywhere else too, and a bridge restart
   *  legitimately drops it (the session then sits stopped with a Start
   *  affordance). */
  pendingStart?: { initialPrompt?: string };
  /** The prompt the last queued start carried, kept after that start fired so a
   *  rerun can re-arm it. Under `onFailure: warn` every exit from `running`
   *  fires the queue, so a failed run has already spent its prompt on a tree
   *  the agent could not build in — carrying it forward is what makes
   *  re-run-setup → restart-agent not a retype. */
  lastQueuedPrompt?: string;
  /** Starts no longer queue behind this run. Separate from `state` because a
   *  skipped run KEEPS RUNNING and keeps reporting — releasing the gate is the
   *  whole of what Skip does. */
  gateReleased: boolean;
  /** This run's checkout was prepared with `deferServices`, so its `services:`
   *  block is this run's to release when it ends. A rerun never holds them:
   *  the first run already let them go. */
  holdsServices: boolean;
}

export class SessionManager {
  private entries = new Map<string, PersistedEntry>();
  /** Serializes attach, promotion and member removal for one checkout. */
  private readonly withCheckoutMembership = createKeyedLock();
  private readonly withSchedulePreparation = createKeyedLock();
  private observers = new Set<() => void>();
  private flushTimer: ReturnType<typeof setTimeout> | null = null;
  /** A debounced flush whose timer has fired but whose write is still queued on
   *  `withSessionsFile`. Without it flushNow() reads a null flushTimer as "clean"
   *  and skips the final write on exactly the shutdown it exists to cover. */
  private flushQueued = false;
  private activityEmitTimer: ReturnType<typeof setTimeout> | null = null;
  private readonly dir: string;
  private readonly path: string;
  private readonly tm: TerminalManager;
  private readonly projectPath: string;
  private agentSpec: AgentSpec;
  // Running state for chat sessions, which have no PTY to query for `has(id)`.
  // Set in start()'s chat branch; cleared by stop(), by a failed start, and by
  // chatExited() when the driver reports that its process ended. The PTY-less
  // analogue of `tm.has(id)`.
  private runningChat = new Set<string>();
  private terminalPreparing = new Map<string, Promise<void>>();
  private terminalRunIds = new Map<string, string>();
  /** The agent each live run was LAUNCHED as. A checkout's antgrid.yaml can be
   *  edited under a running session (an isolated checkout's reload re-prepares
   *  its runtime without restarting anything), so the file as it reads now is
   *  not evidence of what is running. Set and cleared with `terminalRunIds`. */
  private terminalRunAgents = new Map<string, string>();
  /** Live runs whose launch left the Memory server out because Memory was off.
   *  A terminal run is marked at spawn, a chat run when its driver computes the
   *  augmentation (`noteChatRunMemory`). Cleared with the run (`unbindRun`),
   *  never persisted. */
  private runsWithoutMemory = new Set<string>();
  private readonly scheduledLaunches = new Map<string, { runtimeGeneration: string; launched: boolean; cancelled: boolean; terminal: boolean }>();
  private readonly scheduleOwnedCheckouts = new Set<string>();
  private readonly setupSettlements = new Map<string, Promise<void>>();
  private hookSessionIds = new Set<string>();

  hookRunId(id: string): string | undefined { return this.terminalRunIds.get(id); }

  /** Whether a schedule's run created this session. Read off the persisted
   *  marker alone, so it holds after a restart and after the schedule is gone. */
  launchedBySchedule(id: string): boolean {
    return this.entries.get(id)?.launchedByScheduleId !== undefined;
  }

  /**
   * Whether `runId` is the live run of the live session `id`, answered with no
   * side effect. `acceptsHookRun` cannot stand in: it says yes to an id with no
   * entry, and the api-server wrapper around it treats a missing run id as a
   * lost hook channel and fails the session's observation.
   */
  isLiveRun(id: string, runId: string): boolean {
    const entry = this.entries.get(id);
    if (!entry || entry.archived) return false;
    const active = this.terminalRunIds.get(id);
    // `undefined === undefined` would otherwise bind a stopped session to an
    // empty run id.
    return active !== undefined && active === runId;
  }

  /** The agent `runId` was launched as, when it is the live run of `id`. */
  liveRunAgent(id: string, runId: string): string | undefined {
    return this.isLiveRun(id, runId) ? this.terminalRunAgents.get(id) : undefined;
  }

  private bindRun(id: string, runId: string, agent: string): void {
    this.terminalRunIds.set(id, runId);
    this.terminalRunAgents.set(id, agent);
  }

  /**
   * Records whether a chat run's augmentation withheld Memory. Chat computes it
   * inside the driver, after `start` has already notified, so this notifies
   * itself when the mark moves. A run that was unbound or replaced while its
   * driver was starting is ignored rather than marking its successor.
   */
  noteChatRunMemory(id: string, runId: string, withheld: boolean): void {
    if (!this.isLiveRun(id, runId) || this.entries.get(id)?.mode !== "chat") return;
    if (this.markRunMemory(id, withheld)) this.notifyObservers();
  }

  /** Returns whether the mark moved. */
  private markRunMemory(id: string, withheld: boolean): boolean {
    if (withheld === this.runsWithoutMemory.has(id)) return false;
    if (withheld) this.runsWithoutMemory.add(id);
    else this.runsWithoutMemory.delete(id);
    return true;
  }

  private unbindRun(id: string): void {
    this.terminalRunIds.delete(id);
    this.terminalRunAgents.delete(id);
    this.runsWithoutMemory.delete(id);
  }

  acceptsHookRun(id: string, runId?: string): boolean {
    if (!this.entries.has(id)) return !this.hookSessionIds.has(id);
    const active = this.terminalRunIds.get(id);
    return active !== undefined && active === runId;
  }

  private terminalControllers = new Map<string, AbortController>();
  private terminalCleanup = new Map<string, Promise<void>>();
  private terminalDisposers = new Map<string, () => void | Promise<void>>();
  /** What the LAUNCH declared this terminal could observe — never overwritten,
   *  since its injection outcome cannot be derived again. What it can observe
   *  RIGHT NOW is this plus {@link blindedTerminals}, never a second copy. */
  private terminalObservations = new Map<string, TerminalObservationAvailability>();
  /** Terminals whose injected hooks have been written off
   *  ({@link invalidateHookObservation}) and not yet vindicated by a ping. */
  private blindedTerminals = new Set<string>();

  terminalObservation(id: string): TerminalObservationAvailability | undefined {
    if (this.blindedTerminals.has(id)) return NO_OBSERVATION;
    return this.terminalObservations.get(id);
  }

  invalidateHookObservation(id: string, reason = "Agent integration needs to restart"): void {
    if (!this.entries.has(id)) return;
    this.blindedTerminals.add(id);
    this.observeScheduledSession(id, this.hookRunId(id), "failed", "Agent lifecycle monitoring was lost; repair the integration before running the schedule again");
    this.changed();
  }

  /** The hooks pinged after {@link invalidateHookObservation} wrote them off, so
   *  put the launch's observation back — nothing else reconsiders one, and the
   *  mark is otherwise permanent. */
  restoreHookObservation(id: string): void {
    // A launch that declared nothing has nothing to put back.
    if (!this.terminalObservations.has(id) || !this.entries.has(id)) return;
    if (!this.blindedTerminals.delete(id)) return;
    this.changed();
  }

  private releaseTerminalPreparation(id: string): Promise<void> | undefined {
    this.terminalControllers.get(id)?.abort();
    this.terminalControllers.delete(id);
    this.terminalObservations.delete(id);
    this.blindedTerminals.delete(id);
    this.unbindRun(id);
    const dispose = this.terminalDisposers.get(id);
    this.terminalDisposers.delete(id);
    if (!dispose) return this.terminalCleanup.get(id);
    const cleanup = Promise.resolve().then(dispose).then(() => {
      if (this.terminalCleanup.get(id) === cleanup) this.terminalCleanup.delete(id);
    });
    this.terminalCleanup.set(id, cleanup);
    void cleanup.catch((error) => log.warn("terminal preparation cleanup failed: %s", error));
    return cleanup;
  }

  /**
   * Sessions whose PTY has been ASKED to exit and has not gone yet.
   *
   * The ask is worth seconds, and for those seconds `tm.has(id)` still answers
   * true — the session is genuinely alive. Reading that as "running" leaves a
   * Stop rendering a live row, and makes the Start the user presses next hit
   * `startNow`'s already-running guard and be answered `ok: true` having done
   * nothing. Keyed on the session's own tree-kill promise, so the row clears
   * itself whichever way the teardown ends.
   */
  private stopping = new Map<string, Promise<void>>();
  // Callbacks waiting for a session's PTY to actually be gone, keyed by session
  // id and fired from noteExited(). See awaitTerminalExit().
  private terminalExitWaiters = new Map<string, Set<(exited: boolean) => void>>();
  /** Sessions mid-`setMode` or `restartForMemory`, counted rather than flagged. The exit-driven
   *  teardown reads this to tell a runtime swap apart from a session that is
   *  actually going away, and nothing serializes the verb — two clients can have
   *  flips in flight on one session at once, so the first one to finish must not
   *  clear the protection the second is still relying on. */
  private flipping = new Map<string, number>();
  /** Sessions whose managed delete is in flight, mapped to the checkout being
   *  removed. Transient and in-memory: it never reaches `toPersisted`, so a
   *  bridge that dies mid-delete comes back with an ordinary, deletable row
   *  rather than one permanently pending. It is the single source for BOTH the
   *  `deleting` wire flag and `isCheckoutDeleting` — one set, one lifetime, so
   *  the flag an app saw and the refusal it then gets can never disagree.
   *  Populated only by `deleteManaged`; any future checkout-removal path outside
   *  this class must flag itself here or it goes unguarded. A `null` value is a
   *  delete that reclaims NO checkout (detaching one member of a shared
   *  workspace) — the row still reports `deleting`, but `isCheckoutDeleting`
   *  must not refuse the siblings that keep working in that directory. */
  private readonly deleting = new Map<string, string | null>();
  // Memoized sessionResumable() answers, keyed by session id and tagged with the
  // agentSessionId they were computed for. toWire() runs per entry on every
  // changed() emit and the real check does existsSync + a bun:sqlite query, so
  // it must never reach that path. Invalidated whenever setAgentSession writes
  // something new; a `false` from a not-yet-written transcript is never stored
  // (see agentSessionResumable), which costs only an existsSync. Launches let the provider validate the saved identity, save
  // for the one verdict agentSessionGone acts on: a positive disown.
  private resumableCache = new Map<string, { agentSessionId: string; resumable: boolean }>();
  /** The latest terminal launch that was handed a saved conversation, until it
   *  exits. Lets noteResumeOutcome tell "the agent refused my resume" from any
   *  other exit. In memory: the run it describes dies with the bridge. */
  private readonly resumeLaunches = new Map<string, { runId: string; at: number }>();
  /** Sessions launched to CONTINUE their previous conversation, until the agent
   *  reports the identity it continued under. Per-run and therefore in memory:
   *  a launch always precedes the report, and a bridge that died between them
   *  killed the run too. See noteConversationStart. */
  private readonly awaitingResumedIdentity = new Set<string>();
  /** Live and recovered `worktree.setup` state, keyed by session id. Runtime
   *  only — it reaches the wire through toWire and never sessions.json, which
   *  is also why every mutation here emits with notifyObservers() rather than
   *  changed(). */
  private readonly setups = new Map<string, SetupRuntime>();
  private nextSetupRunId = 1;
  /** Forks whose snapshot is being written or whose row is not yet committed;
   *  the startup sweep must not take a dir a live fork is about to claim. */
  private readonly stagingInFlight = new Set<string>();
  /** The one placement of a session's staged handoff into its checkout. Two
   *  starts (the app's start right after a fork, and the shell's auto-start)
   *  share it, and a delete waits on it so it cannot race a half-done copy. */
  private readonly materializing = new Map<string, Promise<void>>();
  /** Managed deletes from the moment they are asked for. `deleting` is marked
   *  only past the preflight, so a placement that finishes during it would
   *  otherwise launch an agent into the worktree the delete is about to remove. */
  private readonly requestedDeletes = new Map<string, Promise<boolean>>();
  private readonly handoffCleanups = new Set<Promise<void>>();
  /** Bumped by every stop(). A fork launches only once its handoff files are
   *  placed, and a stop that lands while they are moving must win over that
   *  launch, as it does over one still preparing. */
  private readonly stopEpochs = new Map<string, number>();
  /** Set by close(): nothing launches once the project's sessions are torn down. */
  private closed = false;
  private loadedCompletely = true;

  constructor(private opts: SessionManagerOpts) {
    this.dir = join(opts.storeDir, "agents", opts.projectId);
    this.path = join(this.dir, "sessions.json");
    this.tm = opts.terminalManager;
    this.projectPath = opts.projectPath;
    this.agentSpec = opts.agentSpec;
    this.load();
    // A sessions.json that could not be read in full names no reliable set of
    // rows, and the sweep deletes whatever the rows do not name.
    if (this.loadedCompletely) {
      void this.sweepHandoffFiles().catch((err) => log.warn("handoff sweep failed: %s", err));
    }
    void this.recoverSetupStates().catch((err) => {
      log.warn("recovering checkout setup states failed: %s", err);
    });
  }

  /**
   * Replace the spec used for future `start()` calls. antgrid.yaml can change at
   * runtime (configController.watch); the new spec applies to sessions started
   * after this call. Already-running PTYs keep their original spec — the user
   * must stop+start to pick up a new command (matches `agentRestartRequired`
   * handling in index.ts).
   */
  setAgentSpec(spec: AgentSpec): void {
    this.agentSpec = spec;
  }

  // --- API ---

  list(includeArchived = false): SessionEntry[] {
    const out: SessionEntry[] = [];
    for (const e of this.entries.values()) {
      if (!includeArchived && e.archived) continue;
      out.push(this.toWire(e));
    }
    out.sort((a, b) => b.lastUsedAt - a.lastUsedAt);
    return out;
  }

  /** Whether a delete is currently tearing this checkout down. The ONLY read
   *  path for agent-core's dispatch guard: a checkout-variable verb answered
   *  while its worktree is being removed either races the removal for the
   *  directory (a sharing violation on Windows) or — worse — gets served from
   *  main's tree by `runtimeFor`'s fallback. `main` can never be flagged: only
   *  managed checkouts are deletable. */
  isCheckoutDeleting(checkoutId: string): boolean {
    // Asserted, not assumed: a row that answers `main` here would refuse every
    // checkout-variable verb in the project — file reads, git, keystrokes —
    // loopback included, for as long as the delete ran.
    if (checkoutId === "main") return false;
    if (this.deleting.size === 0) return false;
    for (const id of this.deleting.values()) {
      if (id === checkoutId) return true;
    }
    return false;
  }

  /** Whether a work-status key belongs to the main checkout — i.e. whether a
   *  main-checkout branch switch can disturb it. An unknown key is main: the
   *  work reduction also files config `terminals:` slots and a project-wide
   *  fallback key, both of which live in the primary working tree. */
  isMainCheckoutSession(id: string): boolean {
    const entry = this.entries.get(id);
    return !entry || entry.checkoutId === "main";
  }

  /** Read a project's persisted session list from disk WITHOUT a live core —
   *  the drawer's control-plane peek. Async (`fs/promises`) because the only
   *  caller is the control-plane RPC handler on the WS event loop; a sync read
   *  on a slow/networked home dir would stall every other frame on that socket.
   *  `running` is always false: the file carries no runtime PTY state (a warm
   *  core's live `list()` is authoritative for that, fetched on focus). Durable
   *  fields, though, MUST be carried through — `agentSessionId` in particular:
   *  the peek is the only session source a second device has before focus, and
   *  the app gates chat-transcript hydration on it, so dropping it renders an
   *  empty transcript for a session started on another device. Path mirrors the
   *  instance writer: `join(storeDir, "agents", projectId, "sessions.json")`. */
  static async readPersisted(
    storeDir: string,
    projectId: string,
    includeArchived = false,
  ): Promise<SessionEntry[]> {
    const path = join(storeDir, "agents", projectId, "sessions.json");
    let raw: string | null = null;
    try {
      raw = await readFile(path, "utf8");
    } catch {
      return []; // missing or unreadable → empty peek
    }
    const out: SessionEntry[] = [];
    for (const e of parsePersistedContent(raw)) {
      if (!includeArchived && e.archived) continue;
      out.push({
        id: e.id, name: e.name, createdAt: e.createdAt, lastUsedAt: e.lastUsedAt,
        lastUserAt: e.lastUserAt,
        archived: e.archived, running: false,
        // A cold row must stay as contained as a live one: dropping these made
        // every bus filter and the drawer read a lead or its worker as ordinary.
        ...(e.role ? { role: e.role } : {}),
        ...(e.leadTaskId ? { leadTaskId: e.leadTaskId } : {}),
        ...(e.leadHandedOver ? { leadHandedOver: true as const } : {}),
        // Like `running` above: the flag is in-memory on the warm core that owns
        // the delete, and this peek has no core to ask.
        deleting: false,
        tool: e.tool, command: e.command, args: e.args, mode: e.mode,
        approvalPolicy: e.approvalPolicy,
        // Pessimistic, unlike `agentSessionResumable` below: hiding a control
        // the live list then shows is recoverable; offering Fork on a cold peek
        // that cannot resolve the checkout's agent spec is a menu item that can
        // only fail.
        forkSupported: false,
        handoffSupported: false,
        sharedWorkspace: false,
        workspaceMemberCount: 1,
        // Optimistic, like `running: false` above: the peek has no live core,
        // and the real check needs the agent-store overrides only an instance
        // holds. A wrong `true` shows a control the live list then hides; a
        // wrong `false` hides one that should be there.
        agentSessionResumable: true,
        agentSessionId: e.agentSessionId,
        checkoutId: e.checkoutId,
        checkoutKind: e.checkoutKind,
        checkoutBranch: e.checkoutBranch,
        checkoutState: e.checkoutState,
      });
    }
    out.sort((a, b) => b.lastUsedAt - a.lastUsedAt);
    return out;
  }

  /** `lastUsedChatConfig` over a project's sessions.json with no live core. `readPersisted` cannot serve this: its wire
   *  rows drop `config`. A missing or unreadable file reads as no config, the same as `load()` treats it. */
  static async readLastUsedChatConfig(storeDir: string, projectId: string, tool: string): Promise<Record<string, string> | undefined> {
    let raw: string | null = null;
    try { raw = await readFile(join(storeDir, "agents", projectId, "sessions.json"), "utf8"); }
    catch { return undefined; }
    return lastUsedChatConfig(parsePersistedContent(raw), tool);
  }

  /** Delete a session row from a project's persisted sessions.json WITHOUT a
   *  live core — the control-plane counterpart to readPersisted. Used only when
   *  no warm core owns the file (host-server routes warm cores to the live
   *  SessionManager so in-memory state never desyncs). Returns true if a row was
   *  removed. Path mirrors readPersisted. */
  static async deletePersisted(
    storeDir: string,
    projectId: string,
    sessionId: string,
  ): Promise<boolean> {
    return (await SessionManager.deletePersistedRow(storeDir, projectId, sessionId)) !== undefined;
  }

  /** `deletePersisted`, answering with what it removed so a caller can reclaim
   *  what the row owned outside sessions.json. */
  static async deletePersistedRow(
    storeDir: string,
    projectId: string,
    sessionId: string,
  ): Promise<{ id: string; forkHandoff?: PersistedForkHandoff } | undefined> {
    const path = join(storeDir, "agents", projectId, "sessions.json");
    // The read and the write are one transaction: two deletes on the same cold
    // project overlap otherwise, and the second republishes the set it read
    // before the first landed — resurrecting a row the user already removed.
    return withSessionsFile(path, async () => {
      let raw: string | null = null;
      try {
        raw = await readFile(path, "utf8");
      } catch {
        return undefined; // missing/unreadable → nothing to delete
      }
      const entries = parsePersistedContent(raw);
      const removed = entries.find((e) => e.id === sessionId);
      if (!removed) return undefined; // id not present
      writePersistedAtomic(path, entries.filter((e) => e.id !== sessionId));
      return removed;
    });
  }

  /** Removes every handoff file a project's rows own, for a project being
   *  forgotten: the staging dirs die with the store, but the copies in the
   *  checkouts do not, and nothing can name them once sessions.json is gone. */
  static async removePersistedHandoffs(storeDir: string, projectId: string): Promise<void> {
    let raw: string | null = null;
    try { raw = await readFile(join(storeDir, "agents", projectId, "sessions.json"), "utf8"); }
    catch { return; }
    for (const row of parsePersistedContent(raw)) {
      if (row.forkHandoff) await removeHandoff(undefined, row.forkHandoff.root, row.id);
    }
  }

  get(id: string): SessionEntry | undefined {
    const e = this.entries.get(id);
    return e ? this.toWire(e) : undefined;
  }

  /** The persisted chat permission mode, which the wire entry does not carry. */
  chatModeOf(id: string): string | undefined {
    return this.entries.get(id)?.config?.mode;
  }

  /**
   * The config a brand-new chat session for `tool` should start from: the
   * selection of the most-recently-used, non-archived chat session of the same
   * tool that carries one, among those no schedule launched. This makes "default for a new session" == "what I last
   * used for this tool" without a separate preferences store. Returns a fresh
   * copy (callers persist it as the new entry's own config).
   */
  private lastUsedConfigForTool(tool: string): Record<string, string> | undefined {
    return lastUsedChatConfig(this.entries.values(), tool, { skipScheduled: true });
  }

  create(name?: string, spec?: SessionLaunchSpec & { isolation?: "shared" }): SessionEntry;
  create(name: string | undefined, spec: SessionLaunchSpec & { isolation: "worktree" }): Promise<SessionEntry>;
  create(name?: string, spec?: SessionLaunchSpec): SessionEntry | Promise<SessionEntry>;
  create(name?: string, spec?: SessionLaunchSpec): SessionEntry | Promise<SessionEntry> {
    if (spec?.baseBranch && spec.isolation !== "worktree") {
      throw new Error("baseBranch is only valid for a session with its own worktree");
    }
    if (spec?.leadWorker?.checkoutId) return this.createInLeadCheckout(name, spec);
    if (spec?.isolation === "worktree") return this.createWorktree(name, spec);
    if (spec?.leadWorker?.branch !== undefined) throw new Error("An orchestrator's worker on a branch needs its own worktree.");
    const entry = this.buildEntry(name, spec);
    this.entries.set(entry.id, entry);
    this.changed();
    // lead.json names this row as soon as the service records it, so a crash
    // inside the debounce window would leave a Lead the restart cannot find.
    if (spec?.leadRole) this.flush();
    return this.toWire(entry);
  }

  async prepareScheduledSession(
    spec: ScheduledSessionSpec,
    bind: (identity: ScheduledSessionIdentity) => Promise<void>,
  ): Promise<PreparedScheduledSession> {
    return this.withSchedulePreparation(spec.scheduleId, () => this.prepareScheduledSessionLocked(spec, bind));
  }

  private async prepareScheduledSessionLocked(
    spec: ScheduledSessionSpec,
    bind: (identity: ScheduledSessionIdentity) => Promise<void>,
  ): Promise<PreparedScheduledSession> {
    if (!schedulingModesForAgent(spec.agentId).includes(spec.mode)) {
      throw new Error("This agent and mode cannot deliver and observe scheduled prompts.");
    }
    (this.opts.agentRuntime ?? agentRuntime).resolveApprovalPolicy(spec.agentId, spec.mode, spec.approvalPolicy);
    const launchSpec: SessionLaunchSpec = {
      tool: spec.agentId, mode: spec.mode, approvalPolicy: spec.approvalPolicy,
      isolation: spec.workspace, baseBranch: spec.baseBranch, scheduleOwnerId: spec.scheduleId,
      scheduledChatMode: spec.chatMode,
    };
    const entry = this.buildEntry(spec.name, launchSpec);
    entry.launchedByScheduleId = spec.scheduleId;
    const reserved = { runtimeGeneration: crypto.randomUUID(), launched: false, cancelled: false, terminal: false };
    this.scheduledLaunches.set(entry.id, reserved);
    try {
      if (spec.workspace === "worktree") {
        const state = await this.checkoutStore().read();
        if (!state.healthy) throw scheduledLaunchError("CHECKOUT_STORE_UNAVAILABLE", "Checkout storage could not be read completely");
        const checkout = spec.checkoutId
          ? state.records.find((record) => record.id === spec.checkoutId)
          : state.records.find((record) => record.scheduleOwnerId === spec.scheduleId);
        if (spec.checkoutId && !checkout) throw new WorktreeError("WORKTREE_MISSING", "The schedule workspace is missing. Restore it or create a new schedule.");
        if (checkout) {
          await this.withCheckoutMembership(checkout.id, async () => {
            if (checkout.scheduleOwnerId !== spec.scheduleId || !checkout.managed) {
              throw new WorktreeError("WORKTREE_CONFLICT", "This workspace does not belong to the schedule.");
            }
            if (!existsSync(checkout.path)) throw new WorktreeError("WORKTREE_MISSING", "The schedule workspace is missing. Restore it or create a new schedule.");
            if (this.isCheckoutDeleting(checkout.id)) throw new WorktreeError("WORKTREE_DELETE_IN_PROGRESS", "The schedule workspace is being deleted.");
            await this.opts.prepareCheckoutRuntime?.(checkout);
            const declares = this.opts.checkoutSetupPolicy?.(checkout)?.declares;
            if (declares && checkout.setupState !== "done" && checkout.setupState !== "skipped") {
              throw scheduledLaunchError("SETUP_FAILED", "Schedule workspace setup did not finish. Review its setup log before running again.");
            }
            const checkoutSpec = await this.opts.resolveAgentSpec?.(checkout.id) ?? this.agentSpec;
            this.assertSafeWorkingDir(checkout.path, checkoutSpec.workingDir);
            entry.checkoutId = checkout.id;
            entry.checkoutKind = checkout.kind;
            entry.checkoutBranch = checkout.branch;
            this.scheduleOwnedCheckouts.add(checkout.id);
            this.entries.set(entry.id, entry);
            await this.flushNowOrThrow();
            this.notifyObservers();
            this.reannounceCheckout(checkout.id);
          });
        } else {
          await this.createWorktree(spec.name, launchSpec, entry);
          this.scheduleOwnedCheckouts.add(entry.checkoutId);
        }
      } else {
        if (spec.checkoutId && spec.checkoutId !== "main") throw new Error("A shared schedule cannot use a session's own worktree.");
        this.entries.set(entry.id, entry);
        await this.flushNowOrThrow();
        this.notifyObservers();
      }
      const identity: ScheduledSessionIdentity = {
        sessionId: entry.id, checkoutId: entry.checkoutId, runtimeGeneration: reserved.runtimeGeneration,
      };
      await bind(identity);
      await this.waitForScheduledSetup(entry.id);
      let delivered = false;
      return { ...identity, deliverPrompt: async (prompt) => {
        if (delivered) throw new Error("The scheduled prompt was already dispatched.");
        delivered = true;
        if (!prompt.trim()) throw new Error("A scheduled prompt cannot be empty.");
        if (reserved.cancelled || this.entries.get(entry.id) !== entry) throw new Error("Scheduled launch cancelled.");
        try {
          reserved.launched = true;
          await this.start(entry.id, prompt);
          if (reserved.cancelled) throw new Error("Scheduled launch cancelled.");
          this.observeScheduledSession(entry.id, reserved.runtimeGeneration, "running");
        } catch (error) {
          reserved.terminal = true;
          reserved.cancelled = true;
          throw error;
        }
      } };
    } catch (error) {
      reserved.cancelled = true;
      reserved.terminal = true;
      const setup = this.setups.get(entry.id);
      if (this.entries.has(entry.id) && setup?.state === "running") {
        await this.cancelScheduledSetup(entry, setup);
      } else {
        await this.setupSettlements.get(entry.id);
      }
      this.scheduledLaunches.delete(entry.id);
      throw error;
    }
  }

  private async waitForScheduledSetup(sessionId: string): Promise<void> {
    if (this.scheduledLaunches.get(sessionId)?.cancelled) throw new Error("Scheduled launch cancelled.");
    if (this.setups.get(sessionId)?.state === "running") {
      await new Promise<void>((resolve, reject) => {
        const inspect = () => {
          if (this.scheduledLaunches.get(sessionId)?.cancelled || !this.entries.has(sessionId)) {
            unsubscribe(); reject(new Error("Scheduled launch cancelled."));
          } else if (this.setups.get(sessionId)?.state !== "running") {
            unsubscribe(); resolve();
          }
        };
        const unsubscribe = this.onChange(inspect);
        inspect();
      });
    }
    await this.setupSettlements.get(sessionId);
    if (this.scheduledLaunches.get(sessionId)?.cancelled) throw new Error("Scheduled launch cancelled.");
    const setup = this.setups.get(sessionId);
    if (setup && setup.state !== "done" && setup.state !== "skipped") {
      throw scheduledLaunchError("SETUP_FAILED", "Schedule workspace setup did not finish. Review its setup log before running again.");
    }
    const entry = this.entries.get(sessionId);
    if (setup && entry?.checkoutId !== "main") {
      const checkout = entry && await this.checkoutStore().get(entry.checkoutId);
      if (!checkout || checkout.setupState !== "done" && checkout.setupState !== "skipped") {
        throw scheduledLaunchError("CHECKOUT_STORE_UNAVAILABLE", "The schedule workspace setup outcome could not be stored. Repair checkout storage before running again.");
      }
    }
  }

  observeScheduledSession(
    sessionId: string, runtimeGeneration: string | undefined,
    status: ScheduledSessionObservation["status"], reason?: string,
  ): void {
    const run = this.scheduledLaunches.get(sessionId);
    const entry = this.entries.get(sessionId);
    if (!run || !entry || run.terminal || runtimeGeneration !== run.runtimeGeneration) return;
    if (status === "completed" || status === "failed" || status === "interrupted") run.terminal = true;
    this.opts.onScheduledObservation?.({ sessionId, checkoutId: entry.checkoutId, runtimeGeneration: run.runtimeGeneration, status, reason });
  }

  async stopScheduledSession(sessionId: string): Promise<void> {
    const run = this.scheduledLaunches.get(sessionId);
    if (!run || run.terminal) return;
    run.cancelled = true;
    this.observeScheduledSession(sessionId, run.runtimeGeneration, "interrupted", "Stopped by user");
    this.notifyObservers();
    const entry = this.entries.get(sessionId);
    const setup = this.setups.get(sessionId);
    if (entry && setup?.state === "running") await this.cancelScheduledSetup(entry, setup);
    await this.stopAndAwait(sessionId);
  }

  async releaseScheduleCheckout(scheduleId: string, checkoutId: string): Promise<void> {
    if (checkoutId === "main") return;
    await this.withCheckoutMembership(checkoutId, async () => {
      await this.checkoutStore().releaseScheduleOwner(scheduleId, checkoutId);
      if (!(await this.checkoutStore().get(checkoutId))?.scheduleOwnerId) this.scheduleOwnedCheckouts.delete(checkoutId);
      this.notifyObservers();
    });
  }

  /** Create a fresh registry-agent conversation from bridge-owned context. */
  fork(sourceSessionId: string, workspace: ForkWorkspace, targetTool?: string): Promise<SessionEntry> {
    return this.forkStaged(sourceSessionId, workspace, targetTool, false);
  }

  /** A new Lead row of `targetTool` that opens on the Lead `sourceSessionId`'s
   *  conversation as a file handoff. The source row is left as it is: the Lead
   *  service retires it once its own store names the new row. */
  forkLead(sourceSessionId: string, targetTool: string): Promise<SessionEntry> {
    return this.forkStaged(sourceSessionId, "current", targetTool, true);
  }

  private async forkStaged(sourceSessionId: string, workspace: ForkWorkspace, targetTool: string | undefined, asLead: boolean): Promise<SessionEntry> {
    const staged: { id?: string } = {};
    try {
      return await this.forkCore(sourceSessionId, workspace, staged, targetTool, asLead);
    } catch (error) {
      // A fork that refuses must leave nothing behind, and the staging dir is
      // the one durable thing it may already have written.
      if (staged.id) await removeHandoff(this.dir, undefined, staged.id);
      throw error;
    } finally {
      if (staged.id) this.stagingInFlight.delete(staged.id);
    }
  }

  private async forkCore(sourceSessionId: string, workspace: ForkWorkspace, staged: { id?: string }, targetTool: string | undefined, asLead: boolean): Promise<SessionEntry> {
    const source = this.entries.get(sourceSessionId);
    if (!source) throw new Error(`session not found: ${sourceSessionId}`);
    if (source.command) throw new Error("Custom-command sessions cannot be forked.");
    if (asLead && source.role !== "lead") throw new Error("Only an orchestrator session can hand its conversation to a new orchestrator.");
    const capturedSourceId = source.agentSessionId;
    const sourcePath = await this.checkoutPathForFork(source);
    const sourceAgentSpec = source.checkoutId === "main"
      ? this.agentSpec
      : await this.opts.resolveAgentSpec?.(source.checkoutId) ?? this.agentSpec;
    const tool = source.tool ?? sourceAgentSpec.name;
    const adapter = (this.opts.agentRuntime ?? agentRuntime).get(tool);
    if (!adapter) throw new Error("This session's agent does not support transcript forks.");
    const runtime = this.opts.agentRuntime ?? agentRuntime;
    const target = targetTool ?? tool;
    // Before any staging, so an unknown key leaves nothing durable.
    if (!runtime.get(target)) throw new Error(`Antgrid does not know the agent ${target}.`);
    // A native fork resumes the source agent's own store, which no other agent can read.
    const nativeSource = !asLead && target === tool && source.mode === "terminal" && capturedSourceId && adapter.fork.kind === "native-fork"
      && (workspace === "current" || !adapter.fork.nativeForkKeepsWorkspace)
      ? capturedSourceId : undefined;
    // A Lead exists only as a chat session; the Lead service checks the tool can lead before asking.
    if (asLead && !runtime.isChatCapable(target)) throw new Error(`${target} has no chat mode, so it cannot be the orchestrator.`);
    // A chat conversation cannot continue in an agent with no chat surface.
    const mode = asLead || (source.mode === "chat" && runtime.isChatCapable(target)) ? "chat" : "terminal";
    let approvalPolicy: ApprovalPolicy = asLead ? "default" : source.approvalPolicy;
    try {
      runtime.resolveApprovalPolicy(target, mode, approvalPolicy);
      // A target whose bypass also drops the sandbox is wider than a source
      // that only skipped approvals, and the fork dialog never asks about it.
      if (approvalPolicy === "bypass"
        && bypassReach(runtime.get(target)?.approvalPolicies.bypass?.risk) > bypassReach(adapter.approvalPolicies.bypass?.risk)) {
        approvalPolicy = "default";
      }
    } catch {
      // The target lacks the source's policy; its default is never looser.
      approvalPolicy = "default";
    }
    // Never inherit raw command/args. A fork launches the registry default.
    // A Lead keeps the name the Lead service gives every Lead row.
    const entry = asLead
      ? this.buildEntry("Orchestrator", { tool: target, mode, approvalPolicy, leadRole: "lead" })
      : this.buildEntry(undefined, { tool: target, mode, approvalPolicy });
    // Named after its source rather than left as the next "Session N": what a
    // fork is FOR is that it came from somewhere, and the drawer row is where
    // the user reads that. Assigned instead of passed to buildEntry so
    // `manuallyRenamed` stays false — a derived name is not a name the user
    // chose, and the agent's own conversation title must still win over it.
    // Taken at the commit, with no await before the row lands: staging can run
    // for a minute, and two forks of one source staged together would
    // otherwise both claim "<name> fork".
    const nameFork = () => { if (!asLead) entry.name = this.forkName(source.name); };
    entry.forkedFromSessionId = source.id;
    entry.conversationStart = "fork";
    entry.forkSourceSessionId = nativeSource;
    if (!nativeSource) {
      // Before the row or any worktree exists, so a refusal here leaves nothing
      // durable.
      staged.id = entry.id;
      this.stagingInFlight.add(entry.id);
      const scrollback = this.tm.getScrollback(source.id)?.text;
      // A source that was itself handed off opens with Antgrid's prompt, so its
      // own transcript no longer holds the task; its handoff recorded it. A
      // native fork carries its source's conversation, that prompt included, so
      // the handoff can sit further up the chain.
      const ancestor = this.handoffAncestor(source);
      const ancestorPath = ancestor === source ? sourcePath
        : ancestor && await this.checkoutPathForFork(ancestor).catch(() => undefined);
      const inheritedTask = ancestor?.forkHandoff && ancestorPath
        ? await readPredecessorTask({ sessionsDir: this.dir, sourceId: ancestor.id, forkHandoff: ancestor.forkHandoff, checkoutPath: ancestorPath })
        : undefined;
      await stageHandoff({
        sessionsDir: this.dir,
        projectId: this.opts.projectId,
        newSessionId: entry.id,
        source: { id: source.id, name: source.name, tool, agentSessionId: capturedSourceId },
        adapter,
        snapshotOpts: {
          ...this.opts.adapterOptions?.[tool],
          maxMsgs: 500,
          projectPath: sourcePath,
          agentSessionId: capturedSourceId,
          transcriptPath: source.agentTranscriptPath,
          sourceCwd: sourceAgentSpec.workingDir ? resolve(sourcePath, sourceAgentSpec.workingDir) : sourcePath,
          sourceCreatedAt: source.createdAt,
        },
        // Stripped here, at the single point every adapter's scrollback fallback
        // draws from: `getScrollback` is raw PTY output, and a TUI's tail is
        // mostly CSI/OSC redraw that would read as keys once it is a prompt.
        scrollback: scrollback ? stripAnsi(scrollback) : undefined,
        targetTool: target,
        inheritedTask,
      });
      entry.forkHandoff = { state: "staged", sourceTool: tool };
    }
    if (workspace === "current") {
      return this.withCheckoutMembership(source.checkoutId, async () => {
        // Re-read under the membership lock: a concurrent delete may have
        // promoted or removed the source while transcript capture was pending.
        const liveSource = this.entries.get(sourceSessionId);
        if (!liveSource) throw new Error(`session not found: ${sourceSessionId}`);
        entry.checkoutId = liveSource.checkoutId;
        entry.checkoutKind = liveSource.checkoutKind;
        entry.checkoutBranch = liveSource.checkoutBranch;
        entry.checkoutState = liveSource.checkoutState;
        nameFork();
        this.entries.set(entry.id, entry);
        try {
          await this.flushNowOrThrow();
        } catch (error) {
          this.entries.delete(entry.id);
          throw error;
        }
        this.notifyObservers();
        if (entry.checkoutId !== "main") this.reannounceCheckout(entry.checkoutId);
        return this.toWire(entry);
      });
    }

    return this.createWorktree(
      undefined,
      { tool: target, mode, approvalPolicy, isolation: "worktree" },
      entry,
      // A thunk, not a value: an argument expression is evaluated before the
      // call, so resolving HEAD eagerly here would answer "no committed HEAD"
      // for a non-Git project that createWorktree's own preflight names
      // correctly as NOT_GIT_REPOSITORY.
      () => this.committedHead(sourcePath),
      nameFork,
    );
  }

  /** The nearest session up `source`'s fork chain whose conversation opened
   *  with a handoff. Only native forks are walked through: a fork row with no
   *  handoff and no saved transcript continued its source's own conversation. */
  private handoffAncestor(source: PersistedEntry): PersistedEntry | undefined {
    const seen = new Set<string>();
    for (let row: PersistedEntry | undefined = source; row && !seen.has(row.id); ) {
      if (row.forkHandoff) return row;
      if (row.forkTranscript || !row.forkedFromSessionId) return undefined;
      seen.add(row.id);
      row = this.entries.get(row.forkedFromSessionId);
    }
    return undefined;
  }

  private buildEntry(name: string | undefined, spec: SessionLaunchSpec | undefined): PersistedEntry {
    if (spec?.leadRole && spec.leadWorker) throw new Error("A session cannot be both the orchestrator and one of its workers.");
    let finalName: string;
    if (name === undefined) {
      finalName = this.nextDefaultName();
    } else {
      const trimmed = name.trim();
      if (!trimmed) throw new Error("name cannot be empty");
      finalName = trimmed;
    }
    // Validate the tool key up front so an unknown agent (e.g. a newer app
    // sending a key an older agent doesn't know) is rejected at the source as a
    // session:result error, rather than persisting an entry that fails every
    // start() forever (and re-fails on each reconnect once it's on disk).
    if (spec?.tool && !(this.opts.agentRuntime ?? agentRuntime).get(spec.tool)) throw new Error(`unknown agent: ${spec.tool}`);
    const mode = spec?.mode ?? "terminal";
    const approvalPolicy = spec?.approvalPolicy ?? "default";
    if (approvalPolicy === "bypass") {
      if (spec?.command) throw new Error("Custom-command sessions do not support bypass approval policy");
      (this.opts.agentRuntime ?? agentRuntime).resolveApprovalPolicy(spec?.tool ?? this.agentSpec.name, mode, approvalPolicy);
    }
    const id = crypto.randomUUID();
    const now = Date.now();
    const entry: PersistedEntry = {
      id,
      name: finalName,
      createdAt: now,
      lastUsedAt: now,
      lastUserAt: now,
      archived: false,
      tool: spec?.tool,
      command: spec?.command,
      args: spec?.args,
      mode,
      approvalPolicy,
      manuallyRenamed: name !== undefined,
      checkoutId: "main",
      checkoutKind: "main",
      checkoutState: "ready",
      conversationStart: "fresh",
      ...(spec?.leadRole ? { role: spec.leadRole } : {}),
      ...(spec?.leadWorker ? { leadTaskId: spec.leadWorker.taskId } : {}),
    };
    // A new chat session inherits the last-used selection for its tool so it
    // opens on the model/mode/effort the user actually works with, not the
    // backend default. Terminal sessions and tool-less entries get nothing.
    if (entry.mode === "chat" && entry.tool) {
      const inherited = this.lastUsedConfigForTool(entry.tool);
      // A schedule's permission mode is its own explicit setting. The last-used `mode` is whatever the user picked in
      // an unrelated chat (auto, acceptEdits), and replaying it would loosen a gated schedule's runs, or hand another
      // machine's prompt a session that never asks before running tools.
      if (inherited && (spec?.scheduleOwnerId || spec?.withoutInheritedChatMode || spec?.leadRole || spec?.leadWorker)) delete inherited.mode;
      // A lead worker persists no chat mode: its mode comes from the Lead's profile each time its driver
      // starts, and a persisted one would be replayed through setConfig and pull it back to another mode.
      const config = spec?.scheduleOwnerId && spec.scheduledChatMode ? { ...inherited, mode: spec.scheduledChatMode }
        : inherited;
      if (config && Object.keys(config).length > 0) entry.config = config;
    }
    return entry;
  }

  private async checkoutPathForFork(source: PersistedEntry): Promise<string> {
    if (source.checkoutId === "main") return this.projectPath;
    const checkout = await this.opts.resolveCheckout?.(source.checkoutId);
    if (!checkout || !existsSync(checkout.path)) {
      throw new WorktreeError("WORKTREE_MISSING", "The source worktree is no longer available.");
    }
    return checkout.path;
  }

  /** The source checkout's HEAD, as an object id `git worktree add` can use.
   *  Through `runGit` like every other git call on this path: a synchronous
   *  spawn here blocks the one loop that is also forwarding every PTY and relay
   *  frame on the machine, for as long as process creation takes. Only the
   *  shape is checked — `resolveBase` re-verifies the value against the
   *  repository before it becomes a Git argument. */
  private async committedHead(path: string): Promise<string> {
    const head = await runGit(["rev-parse", "--verify", "HEAD"], path);
    // Any hex object id: a repository created with `--object-format=sha256`
    // answers 64 characters, and rejecting it would make its forks impossible.
    if (head.exitCode === 0 && /^[0-9a-f]{40}(?:[0-9a-f]{24})?$/i.test(head.stdout.trim())) {
      return head.stdout.trim();
    }
    throw new WorktreeError("WORKTREE_CONFLICT", "The source checkout has no committed HEAD to copy.");
  }

  /**
   * Isolated creation deliberately has no visible session until all host-owned
   * state is usable and durable. The old synchronous shared API remains intact
   * for compatibility with pre-worktree callers; the wire handler always awaits
   * either result.
   */
  private async createWorktree(
    name: string | undefined,
    spec: SessionLaunchSpec,
    preparedEntry?: PersistedEntry,
    resolveBaseCommit?: () => Promise<string>,
    /** Runs on the commit's own tick, just before the row lands. */
    beforeCommit?: () => void,
  ): Promise<SessionEntry> {
    if (!this.opts.worktreeSessionsSupported || !this.opts.worktreeManager) {
      throw new WorktreeError("WORKTREE_UNSUPPORTED", "This bridge cannot create sessions with their own worktree yet.");
    }
    if (!await this.opts.isGitRepository?.()) {
      throw new WorktreeError("NOT_GIT_REPOSITORY", "This project is not a Git repository.");
    }
    const baseCommit = await resolveBaseCommit?.();
    const entry = preparedEntry ?? this.buildEntry(name, spec);
    let checkout: CheckoutRecord | undefined;
    let runtimePrepared = false;
    try {
      checkout = await this.opts.worktreeManager.prepareForSession({
        projectId: this.opts.projectId,
        repoPath: this.projectPath,
        sessionId: entry.id,
        scheduleOwnerId: spec.scheduleOwnerId,
        leadOwnerTaskId: spec.leadWorker?.taskId,
        branch: spec.leadWorker?.branch,
        sessionName: undefined, // new session won't have a name
        baseBranch: spec.baseBranch,
        baseCommit,
      });
      // Services are held back until setup finishes: auto-starting `bun run dev`
      // against a worktree whose `node_modules` has not been provisioned yet is
      // a guaranteed failure the user then has to read past. Watchers, port
      // detection and tunnels still come up now.
      // Asked of the CHECKOUT, not the project: the worktree is cut from a
      // commit, so the block that governs this session is the one on its own
      // branch. A checkout that declares none must take neither half of the
      // lifecycle — deferring services for a run that will never release them
      // strands the dev server, and stamping the `done` such a run reports
      // banners "Workspace ready" on a project that never opted in, on this
      // launch and (through recoverSetupStates) on every launch after it.
      const policy = this.opts.checkoutSetupPolicy?.(checkout);
      const declaresSetup = !!this.opts.runCheckoutSetup && policy?.declares !== false;
      await this.opts.prepareCheckoutRuntime?.(checkout, { deferServices: declaresSetup });
      runtimePrepared = true;
      const checkoutSpec = await this.opts.resolveAgentSpec?.(checkout.id) ?? this.agentSpec;
      this.assertSafeWorkingDir(checkout.path, checkoutSpec.workingDir);
      entry.checkoutId = checkout.id;
      entry.checkoutKind = checkout.kind;
      // Provenance, not state: the branch Antgrid CREATED for this session. The
      // agent and the user are free to switch the checkout afterwards, and
      // nothing refreshes this — the live branch is a Git read against the
      // checkout path (`cachedGitBranch`), which is what the UI renders.
      entry.checkoutBranch = checkout.branch;
      entry.checkoutState = "ready";
      if (checkout.scheduleOwnerId) this.scheduleOwnedCheckouts.add(checkout.id);
      // Seeded before the commit so the entry the create reply carries already
      // says `running` — the app must never see an isolated session that looks
      // provisioned for the frame before the first progress lands.
      const setup = declaresSetup
        ? this.beginSetup(entry.id, true, undefined, policy?.startAgent)
        : undefined;
      beforeCommit?.();
      this.entries.set(entry.id, entry);
      await this.flushNowOrThrow();
      this.notifyObservers();
      // Strictly after the announce: the app builds this checkout's service
      // bundle from the session list, so anything pushed earlier lands with no
      // subscriber. Never fatal — the session itself is already committed.
      this.reannounceCheckout(checkout.id);
      // Last, and never awaited: the create reply is what the app is waiting on
      // (15 s), and a setup run takes minutes. The sub-millisecond gap after the
      // announce is deliberate — a runner frame sent before it has no subscriber.
      if (setup) {
        this.opts.runCheckoutSetup?.(checkout, entry.id,
          (progress) => this.onSetupProgress(entry.id, setup.runId, progress));
      }
      return this.toWire(entry);
    } catch (error) {
      this.entries.delete(entry.id);
      this.setups.delete(entry.id);
      if (runtimePrepared && checkout) {
        try { await this.opts.teardownCheckoutRuntime?.(checkout.id); } catch (cleanupError) {
          throw new AggregateError([error, cleanupError], "Checkout creation failed and its runtime could not be stopped; the checkout was retained.");
        }
      }
      if (checkout) {
        try { await this.opts.worktreeManager.rollbackPrepared(checkout); } catch { /* preserve original error */ }
      }
      throw error;
    }
  }

  /** A lead worker that continues in its task's existing copy (a replacement for
   *  an exited one). The record must be the managed copy of this same task:
   *  otherwise one task could attach to, and later write into, another's work. */
  private async createInLeadCheckout(name: string | undefined, spec: SessionLaunchSpec): Promise<SessionEntry> {
    const lead = spec.leadWorker!;
    const checkoutId = lead.checkoutId!;
    const entry = this.buildEntry(name, spec);
    return this.withCheckoutMembership(checkoutId, async () => {
      const state = await this.checkoutStore().read();
      if (!state.healthy) throw new Error("Checkout storage could not be read completely");
      const checkout = state.records.find((record) => record.id === checkoutId);
      if (!checkout) throw new WorktreeError("WORKTREE_MISSING", "This copy is no longer available.");
      if (!checkout.managed || checkout.leadOwnerTaskId !== lead.taskId) {
        throw new WorktreeError("WORKTREE_CONFLICT", "This copy belongs to another task.");
      }
      if (!existsSync(checkout.path)) throw new WorktreeError("WORKTREE_MISSING", "This copy is no longer available.");
      if (this.isCheckoutDeleting(checkout.id)) throw new WorktreeError("WORKTREE_DELETE_IN_PROGRESS", "This copy is being deleted.");
      await this.opts.prepareCheckoutRuntime?.(checkout);
      const checkoutSpec = await this.opts.resolveAgentSpec?.(checkout.id) ?? this.agentSpec;
      this.assertSafeWorkingDir(checkout.path, checkoutSpec.workingDir);
      entry.checkoutId = checkout.id;
      entry.checkoutKind = checkout.kind;
      entry.checkoutBranch = checkout.branch;
      this.entries.set(entry.id, entry);
      try {
        await this.flushNowOrThrow();
      } catch (error) {
        this.entries.delete(entry.id);
        throw error;
      }
      this.notifyObservers();
      this.reannounceCheckout(checkout.id);
      return this.toWire(entry);
    });
  }

  rename(id: string, name: string): void {
    const entry = this.entries.get(id);
    if (!entry) throw new Error(`session not found: ${id}`);
    const trimmed = name.trim();
    if (!trimmed) throw new Error("name cannot be empty");
    entry.name = trimmed;
    entry.manuallyRenamed = true;
    // The name is the user's now, so it no longer describes any signal. Kept
    // honest rather than load-bearing: manuallyRenamed already refuses every
    // auto-name, and a rank left behind would outlive the title it described.
    entry.autoTitleRank = undefined;
    this.changed();
  }

  /**
   * Apply an auto-derived name from the running agent's conversation title.
   * The manual-wins check is HERE (apply time), not at the signal source, so a
   * debounced/in-flight auto-update is dropped the instant the user renames.
   * No-ops for non-session ids (service PTYs) and unchanged names so callers
   * can fire it freely without spamming session:updated.
   */
  /**
   * Whether an auto-name would still land on this id. Same predicate
   * applyAutoName enforces, exposed so a caller can skip EXPENSIVE work whose
   * only output is an auto-name — generating a title costs a model spawn, and
   * a user who renamed the session would never see it.
   */
  isAutoNameable(id: string): boolean {
    const entry = this.entries.get(id);
    return !!entry && !entry.manuallyRenamed;
  }

  /**
   * Whether this slot already holds a name no model call should try to improve
   * on. The DURABLE twin of SessionNamer.hasFinalTitle, which holds nothing once
   * the PTY has exited — so this is the only thing that still knows, after a
   * restart, that the name on the row was generated rather than defaulted.
   */
  hasFinalAutoTitle(id: string): boolean {
    const entry = this.entries.get(id);
    return titleRankValue(entry?.autoTitleRank) >= titleRankValue("self");
  }

  applyAutoName(id: string, name: string, rank?: TitleRank): void {
    const entry = this.entries.get(id);
    if (!entry || entry.manuallyRenamed) return;
    // Precedence, restated here because SessionNamer's copy only spans one run:
    // the first-message read repeats the SAME opening prompt every turn and the
    // OSC signal is terminal chrome, so after a restart either would rename a
    // session we had already titled back to something worse.
    if (titleRankValue(rank) < titleRankValue(entry.autoTitleRank)) return;
    const trimmed = name.trim();
    if (!trimmed) return;
    // The rank travels with the name it describes, so an unchanged name still
    // writes when the signal behind it strengthened.
    if (trimmed === entry.name && rank === entry.autoTitleRank) return;
    entry.name = trimmed;
    entry.autoTitleRank = rank;
    this.changed();
  }

  /**
   * Record whether this launch continues the slot's previous conversation, and
   * release the generated title when it does not.
   *
   * A continuation cannot be recognized from the agent's session id afterwards:
   * measured on Claude Code, `--resume` copies the transcript into a new file
   * and appends under a FRESH id, so the same thread comes back wearing a
   * different name. Only the launch knows, which is why it is recorded here and
   * consumed by the first report in setAgentSession.
   */
  private noteConversationStart(entry: PersistedEntry, resumed: boolean): void {
    if (resumed) {
      this.awaitingResumedIdentity.add(entry.id);
      return;
    }
    this.awaitingResumedIdentity.delete(entry.id);
    entry.autoTitleRank = undefined;
  }

  /**
   * Record the agent's last-active native conversation id for a slot
   * (overwrite-latest). Called from the /session-title pipeline every turn.
   * No-ops for unknown ids (service PTYs) so callers can fire it freely.
   * `id` is the slot id (== the hook's terminalId == the spawned PTY id).
   *
   * Returns whether the slot now holds this id. A caller that acts on the id it
   * just posted must gate on that: the refusal below is silent otherwise, and
   * every such caller would go on treating a disowned thread as the slot's own.
   */
  setAgentSession(id: string, agentSessionId: string, agentTranscriptPath?: string): boolean {
    const entry = this.entries.get(id);
    if (!entry) return false;
    // An agent reports the thread that fired the turn, which is not always the
    // thread the user is in: codex's TUI runs helper threads of its own inside
    // the same process (the "catch-up" blurb it writes when you reopen a
    // session is one), and they are ephemeral — no rollout, no row in the
    // thread store, nothing `codex resume` can ever find. Letting one land here
    // replaces a real conversation with an id that bricks every later launch,
    // and because it arrives at turn END it is usually the LAST thing reported
    // before the PTY closes, so it is the one that sticks.
    //
    // Scoped to a report that would DISPLACE an id already held — the whole of
    // that case and none of its cost. A FIRST report has nothing to overwrite
    // and is the only chance codex gives us to learn a thread at all (its
    // `/session-title` post fires on after-agent alone), so refusing one a
    // just-created thread has not reached the store yet would leave that
    // session with no identity for good. A re-report of the id already stored
    // is what every turn sends, and this check is a readdir plus a synchronous
    // sqlite open — the work `resumableCache` exists to keep off such a path.
    //
    // Only a positive "I do not hold this" refuses; a store that cannot answer
    // still reports freely, and the next turn re-reports the live thread
    // regardless, so a false refusal costs one update rather than an identity.
    const displaces = entry.agentSessionId !== undefined && entry.agentSessionId !== agentSessionId;
    // The user's own conversation did not come back. Its id is kept, and the
    // claim stays armed so a later report of the dying run is refused too.
    if (displaces && entry.leadHandedOver && this.awaitingResumedIdentity.has(id)) {
      log.warn(`session ${id}: resumed ${entry.agentSessionId} but the agent reported ${agentSessionId}; stopping it`);
      void Promise.resolve(this.stop(id)).catch((err) => log.warn("stopping a session in the wrong conversation failed: %s", err));
      return false;
    }
    const reportingTool = displaces ? this.resumeToolFor(entry) : undefined;
    if (reportingTool && agentSessionGone({
      tool: reportingTool,
      agentSessionId,
      adapterOptions: this.opts.adapterOptions,
    }, (this.opts.agentRuntime ?? agentRuntime).get)) {
      log.warn(
        `session ${id}: ${reportingTool} disowns reported conversation ${agentSessionId}; keeping ${entry.agentSessionId}`,
      );
      return false;
    }
    // A conversation change releases the slot's title — the name describes what
    // was being worked on, not the slot. Ordered BEFORE the unchanged early-out
    // below so a resume that comes back under the SAME id still consumes the
    // claim; left armed, the `/clear` after it would read as that resume.
    if (!this.awaitingResumedIdentity.delete(id)
        && entry.agentSessionId !== undefined
        && entry.agentSessionId !== agentSessionId) {
      entry.autoTitleRank = undefined;
    }
    // Keep a previously captured path if this report omits one for the SAME
    // session — an agent's SessionStart can fire before the transcript path is
    // known, then a later turn-end report supplies it (antigravity's
    // PreInvocation behaves the same way). A new session id resets it.
    const nextPath =
      agentSessionId === entry.agentSessionId
        ? (agentTranscriptPath ?? entry.agentTranscriptPath)
        : agentTranscriptPath;
    if (entry.agentSessionId === agentSessionId && entry.agentTranscriptPath === nextPath) {
      return true; // unchanged — avoid a redundant flush/emit
    }
    if (this.awaitingNativeForkIdentity(entry) && agentSessionId === entry.forkSourceSessionId) return false;
    entry.agentSessionId = agentSessionId;
    entry.agentTranscriptPath = nextPath;
    this.resumableCache.delete(id);
    // A native fork command starts its new conversation as the PTY launches.
    // Keep its one-shot argv until the provider reports that new identity; a
    // successful OS spawn alone cannot distinguish an invalid source id from a
    // real provider fork.
    if (this.awaitingNativeForkIdentity(entry)) this.completeForkLaunch(entry);
    this.changed();
    return true;
  }

  /** Transcript lookup for the interrupt confirmer. agentTranscriptPath is deliberately ABSENT from
   *  toWire()/SessionEntry (persisted-only, never on the wire) — do NOT expose
   *  it by adding it to toWire; this getter is the sanctioned read path. */
  getAgentTranscriptPath(id: string): string | undefined {
    return this.entries.get(id)?.agentTranscriptPath;
  }

  /**
   * Backstop for {@link setAgentSession}: records [path] for [id] only if
   * nothing is recorded yet. setAgentSession withholds the path when it
   * refuses the accompanying agent-session id (an ephemeral helper thread —
   * see its own doc), but a transcript-interrupt confirmation only needs a
   * file to read, not a matched conversation identity, so a hook post that
   * carries a path is worth keeping even then. Never overwrites: once
   * setAgentSession has recorded a real one, that identity-checked report is
   * authoritative.
   */
  noteTranscriptPath(id: string, path: string): void {
    const entry = this.entries.get(id);
    if (!entry || entry.agentTranscriptPath) return;
    entry.agentTranscriptPath = path;
    this.changed();
  }

  /**
   * The slot id whose last-active agent conversation is `conversationId`, or
   * undefined. Used by the antigravity rename watcher to route a live `/rename`
   * (keyed by agy's conversationId) back to the owning session for auto-naming.
   */
  findSlotByAgentSession(conversationId: string): string | undefined {
    for (const e of this.entries.values()) {
      if (e.agentSessionId === conversationId) return e.id;
    }
    return undefined;
  }

  /**
   * Persist a structured-driver selection (model/effort/mode) for a chat slot,
   * overwrite-latest per key. The sibling of setAgentSession: persisted-only,
   * replayed through driver.setConfig() on the next start() so the selection
   * survives a stop→start. The driver's live capabilities echo already told the
   * app the current value, so no extra wire emit is needed here. No-ops for
   * unknown ids (service PTYs / stale slots) and unchanged values.
   */
  setSessionConfig(id: string, key: string, value: string): void {
    const entry = this.entries.get(id);
    if (!entry) return;
    // The lead's worker mode decides while it is handed over; the user's own pick has to be there when it comes back.
    if (entry.leadHandedOver && key === "mode") return;
    if (entry.config?.[key] === value) return; // unchanged — avoid a redundant flush
    entry.config = { ...entry.config, [key]: value };
    this.changed();
  }

  archive(id: string): void {
    const entry = this.entries.get(id);
    if (!entry) throw new Error(`session not found: ${id}`);
    void Promise.resolve(this.stop(id)).catch((error) => log.warn("archived session cleanup failed: %s", error));
    // The kill above cannot reach a start that has not happened yet: a session
    // archived while its checkout is still provisioning would otherwise launch
    // its agent the moment setup settled. The prompt stays in
    // `lastQueuedPrompt`, so unarchive then rerun still re-arms it.
    const queued = this.setups.get(id);
    if (queued) queued.pendingStart = undefined;
    entry.archived = true;
    this.changed();
  }

  unarchive(id: string): void {
    const entry = this.entries.get(id);
    if (!entry) throw new Error(`session not found: ${id}`);
    entry.archived = false;
    this.changed();
  }

  /** Remove a session. Managed checkout removal is asynchronous because Git
   * must verify the worktree disappeared before the durable session binding can
   * be forgotten. Shared deletion preserves its historical synchronous API. */
  delete(id: string, options: DeleteSessionOptions = {}): boolean | Promise<boolean> {
    const entry = this.entries.get(id);
    if (!entry) return false;
    if (isManagedCheckoutKind(entry.checkoutKind)) {
      // Refused BEFORE the lock, never queued behind it: a second delete is an
      // immediate answer the caller is owed, and serializing it would leave the
      // app waiting out the whole first teardown for a refusal.
      // Rejected, not thrown: this arm's contract is a promise, and a sync
      // throw would escape every caller that only awaits the result.
      if (this.deleting.has(id)) {
        return Promise.reject(new WorktreeError(
          "WORKTREE_DELETE_IN_PROGRESS", "This session is already being deleted."));
      }
      // BOTH arms under the membership key, and the count read inside it. The
      // count is what picks between detaching a member and `git worktree
      // remove`, so reading it outside lets a concurrent fork attach to the
      // checkout this call is about to destroy — and lets two member deletes
      // both see a survivor that the first one then removes.
      const deletion = this.withCheckoutMembership(entry.checkoutId, async () => {
        if (!this.entries.has(entry.id)) return false;
        const state = await this.checkoutStore().read();
        if (!state.healthy) throw new Error("Checkout storage could not be read completely");
        const checkout = state.records.find((record) => record.id === entry.checkoutId);
        // A lead worker's copy outlives its row (a replacement reuses it); only the
        // lead's own cleanup passes removeCheckout to take it down.
        const keepsCopy = !!checkout?.leadOwnerTaskId && options.removeCheckout !== true;
        return this.membersForCheckout(entry.checkoutId).length > 1 || !!checkout?.scheduleOwnerId || keepsCopy
          ? this.deleteAttachedMemberLocked(entry)
          : this.deleteManaged(entry, options);
      });
      this.requestedDeletes.set(id, deletion);
      const settled = () => {
        if (this.requestedDeletes.get(id) === deletion) this.requestedDeletes.delete(id);
      };
      deletion.then(settled, settled);
      return deletion;
    }
    void Promise.resolve(this.stop(id)).catch((error) => log.warn("deleted session cleanup failed: %s", error));
    this.dropSession(id);
    this.changed();
    return true;
  }

  /** Everything a delete must release for one session, the TerminalManager's
   *  own memory of its PTY included. That last part is what nothing did: a
   *  session terminal is namespaced by nothing, so its whole attribution is the
   *  owner row agent-core writes, and `forget` is the only signal that releases
   *  it. Left in `stoppedTerminals` with its entry gone, the corpse resolves
   *  through `terminalOwner`'s "main" default and is advertised in the primary
   *  workspace as a stopped agent tab, for the life of the process, with
   *  nothing on any surface able to close it. Safe to call before the PTY's
   *  exit lands: `forget` tombstones a still-live terminal so the exit cannot
   *  re-create the rows it just dropped. */
  private dropSession(id: string): void {
    const dropped = this.entries.get(id);
    if (dropped?.forkHandoff || this.materializing.has(id)) this.releaseHandoff(dropped, id);
    this.hookSessionIds.add(id);
    this.tm.forget(id);
    this.entries.delete(id);
    this.resumeLaunches.delete(id);
    this.scheduledLaunches.delete(id);
    this.setupSettlements.delete(id);
    this.resumableCache.delete(id);
    this.awaitingResumedIdentity.delete(id);
    this.setups.delete(id);
    this.stopEpochs.delete(id);
  }

  /** Reclaims a dropped session's handoff files in the background: a delete must
   *  never wait on, or fail because of, leftover files. It does wait for a
   *  placement already under way, or that copy would land after the cleanup. */
  private releaseHandoff(entry: PersistedEntry | undefined, id: string): void {
    const placing = this.materializing.get(id);
    const cleanup: Promise<void> = (async () => {
      await placing?.catch(() => {});
      await removeHandoff(this.dir, entry?.forkHandoff?.root, id);
    })().catch((error) => log.warn("handoff cleanup failed: %s", error))
      .finally(() => this.handoffCleanups.delete(cleanup));
    this.handoffCleanups.add(cleanup);
  }

  /** A delete waits out a placement already under way: that copy would
   *  otherwise finish inside a checkout being removed, and the start that follows
   *  it would spawn an agent there. Callers guard on `materializing.has` rather
   *  than awaiting unconditionally: even an empty await yields a turn, and an
   *  exit delivered in that turn lands before `stopAndAwait` is listening. */
  private async settlePlacement(id: string): Promise<void> {
    await this.materializing.get(id)?.catch(() => {});
  }

  /** Resolves once every handoff cleanup a delete has started has finished. */
  async settleHandoffCleanup(): Promise<void> {
    while (this.handoffCleanups.size > 0) await Promise.all([...this.handoffCleanups]);
  }

  /** Called before a shutdown kills the sessions. Refuses further fork launches
   *  and waits, bounded, for the handoff placements already under way: one that
   *  settled later would launch its agent after the kill, and would record where
   *  its files went only after a forgotten project's sessions.json had been read
   *  to find them. */
  async close(timeoutMs = CLOSE_PLACEMENT_WAIT_MS): Promise<void> {
    this.closed = true;
    if (this.materializing.size === 0) return;
    let timer: ReturnType<typeof setTimeout> | undefined;
    await Promise.race([
      Promise.allSettled([...this.materializing.values()]),
      new Promise<void>((settle) => { timer = setTimeout(settle, timeoutMs); }),
    ]);
    clearTimeout(timer);
  }

  /** Flag a session's delete as in flight and announce it. Emits without
   *  persisting — `deleting` is runtime state that must never dirty
   *  sessions.json — which is also why this is not `changed()`. */
  private markDeleting(entry: PersistedEntry, checkoutId: string | null = entry.checkoutId): void {
    this.deleting.set(entry.id, checkoutId);
    this.notifyObservers();
  }

  /** Drop the flag, reporting whether it was actually set so the caller can
   *  decide whether an emit is owed. Never emits itself: the success path rides
   *  the emit that already follows the flush, while the failure paths need the
   *  clear to land BEFORE they do anything else. */
  private clearDeleting(sessionId: string): boolean {
    return this.deleting.delete(sessionId);
  }

  private async deleteManaged(entry: PersistedEntry, options: DeleteSessionOptions): Promise<boolean> {
    if (options.removeCheckout === false) {
      throw new WorktreeError("WORKTREE_CONFLICT", "A session with its own worktree cannot be deleted without removing that worktree.");
    }
    // The flag has to cover exactly one operation. Two deletes racing on one
    // session would have the first to finish clear it — re-opening the dispatch
    // guard while the second is still tearing the directory down.
    if (this.deleting.has(entry.id)) {
      throw new WorktreeError("WORKTREE_DELETE_IN_PROGRESS", "This session is already being deleted.");
    }
    const manager = this.opts.worktreeManager;
    if (!manager) throw new WorktreeError("WORKTREE_MISSING", "The worktree manager is unavailable.");
    if (!await manager.recordFor(this.opts.projectId, entry.checkoutId)) {
      // The checkout metadata is gone (reconciled away, or lost with a forgotten
      // project's store), so there is nothing left to reclaim and the session
      // row is the only trace. Refusing here — which `inspect`'s
      // WORKTREE_MISSING would — makes that row permanently undeletable.
      this.markDeleting(entry);
      try {
        if (this.materializing.has(entry.id)) await this.settlePlacement(entry.id);
        if (!await this.stopAndAwait(entry.id)) throw new Error("The session runtime could not be stopped; deletion was refused.");
        await this.cancelSetupForDelete(entry);
        // Still torn down even though there is no worktree left to unlock: the
        // checkout's `services:` PTYs, watcher and port detector outlive it, and
        // once this row is gone nothing on the machine can name that checkoutId
        // again. A no-op when no runtime was ever prepared.
        await this.opts.teardownCheckoutRuntime?.(entry.checkoutId);
      } catch (error) {
        if (this.clearDeleting(entry.id)) this.notifyObservers();
        // The session survived its delete, so the setup this flow cancelled is
        // still holding its `services:` back with nothing else able to release
        // them — same reason as the sibling catch on the main delete path.
        await this.releaseSetupHold(entry);
        throw error;
      }
      this.dropSession(entry.id);
      this.clearDeleting(entry.id);
      // In a finally: the row is already gone from memory and the flag already
      // cleared, so a flush that throws must not leave the app holding the
      // `deleting: true` push as its newest view of a session the bridge has
      // forgotten — that row is inert on every surface with nothing left to
      // clear it.
      try {
        await this.flushNowOrThrow();
      } finally {
        this.notifyObservers();
      }
      return true;
    }
    // First preflight gives the UI a non-destructive refusal. Kept in lockstep
    // with WorktreeManager.removeNow's own guard, which repeats it under the
    // project lock — the split codes must match or the dialog copy is wrong.
    const state = await manager.inspect(entry.checkoutId);
    if (state.dirty && !options.force) {
      throw new WorktreeError("WORKTREE_DIRTY", "This session's worktree has uncommitted changes.");
    }
    if (state.unpushedCommits && !options.force) {
      throw new WorktreeError("WORKTREE_UNPUSHED", "This session's worktree branch has unpushed commits.");
    }
    // Re-checked, not just checked on entry: the preflight above awaits two Git
    // calls, and a second delete for the same session can arrive and mark
    // during them. Nothing may await between here and markDeleting.
    if (this.deleting.has(entry.id)) {
      throw new WorktreeError("WORKTREE_DELETE_IN_PROGRESS", "This session is already being deleted.");
    }
    // Flagged only past the preflight: those two refusals destroy nothing and
    // the user can still answer them, so the row must not blink through a
    // pending state on the way to a dialog.
    this.markDeleting(entry);
    try {
      // Cancelled, never refused: a user deleting a session does not want to be
      // told to wait out a `bun install`. Placed past the two preflight
      // refusals, which destroy nothing and are still answerable — but before
      // everything that does, because a live setup process holding the checkout
      // as its cwd is what makes `git worktree remove` fail on Windows.
      if (this.materializing.has(entry.id)) await this.settlePlacement(entry.id);
      await this.cancelSetupForDelete(entry);
      if (!await this.stopAndAwait(entry.id)) {
        throw new WorktreeError("WORKTREE_DELETE_FAILED", "The session did not stop before its worktree could be removed.");
      }
      // BEFORE the removal, not after: the checkout's runtime holds the very
      // directory Git is about to delete — auto-started `services:` PTYs run with
      // their cwd inside it, and the file watcher keeps handles open. On Windows
      // that turns `git worktree remove` into a sharing violation and the session
      // becomes permanently undeletable. The runtime is rebuilt if Git refuses.
      await this.opts.teardownCheckoutRuntime?.(entry.checkoutId);
      try {
        // WorktreeManager repeats its Git-backed dirty/lock and registration checks
        // immediately before removal, closing the race after the preflight.
        await manager.remove({
          checkoutId: entry.checkoutId,
          force: options.force ?? false,
          deleteBranch: options.deleteBranch ?? false,
        });
      } catch (error) {
        // Cleared before the rebuild, never in a `finally` after it: from here on
        // the checkout is being RESTORED, and everything the rebuilt runtime
        // serves would be refused by a guard that still reads it as dying.
        if (this.clearDeleting(entry.id)) this.notifyObservers();
        const checkout = await this.opts.resolveCheckout?.(entry.checkoutId).catch(() => undefined);
        if (checkout) {
          try { await this.opts.prepareCheckoutRuntime?.(checkout); } catch { /* preserve original error */ }
        }
        throw error;
      }
    } catch (error) {
      if (this.clearDeleting(entry.id)) this.notifyObservers();
      // The session survived its delete, so the setup this flow cancelled is
      // still holding its `services:` back with nothing else able to release
      // them: `settleSetup` is gated on a `running` state the cancel moved, and
      // a rerun mints a run that holds nothing.
      await this.releaseSetupHold(entry);
      throw error;
    }
    this.dropSession(entry.id);
    this.clearDeleting(entry.id);
    // See the sibling tail above: the emit is owed even when the flush fails.
    try {
      await this.flushNowOrThrow();
    } finally {
      this.notifyObservers();
    }
    return true;
  }

  /** Deliberately inert. `session:focus` DOES have a reader — the work-status
   *  read state, which agent-core routes straight to the owning ProjectCore —
   *  but nothing here may move: bumping `lastUsedAt` on a look would make the
   *  drawer's ACTIVITY ordering re-sort itself under the user's cursor every
   *  time they switched sessions. The user-recency bump lives in
   *  {@link markUserActivity}, which agent-core calls only for an explicit open. */
  focus(_id: string): void {}

  /** The user acted on [id] (explicit open, prompt, answer, submitted line).
   *  Bumps `lastUserAt` only; `lastUsedAt` stays agent-activity ordering.
   *  Coalesced like {@link touch}. No-ops for ids that are not sessions. */
  markUserActivity(id: string): void {
    const entry = this.entries.get(id);
    if (!entry) return;
    entry.lastUserAt = Date.now();
    this.scheduleActivityEmit();
  }

  /**
   * Record live activity for a session — a terminal notification (osc9/
   * osc777) or user keystrokes — by bumping `lastUsedAt`, so a session that is
   * working or being typed into floats to the top of the drawer even when it
   * isn't the focused one. No-ops for terminal ids that aren't sessions
   * (service PTYs), so callers can fire it unconditionally.
   *
   * Unlike focus(), both the session:updated emit and the disk flush are
   * coalesced onto the activity window (see scheduleActivityEmit): activity
   * fires many times a second, and emitting a full re-sorted list — or
   * rewriting sessions.json — per keystroke would spam the wire and the disk.
   * Persisting once per window is plenty: lastUsedAt is recency ordering, not
   * durable state, so losing the last sub-window bump on a crash is harmless.
   */
  touch(id: string): void {
    const entry = this.entries.get(id);
    if (!entry) return;
    entry.lastUsedAt = Date.now();
    this.scheduleActivityEmit();
  }

  /**
   * The owning core's work reduction moved a session — re-emit the list so the
   * `workStatus` stamped on each entry stays current. Work status changes far
   * more often than the list does, and nothing else would re-advertise it.
   *
   * Emits without persisting: the reduction is runtime state, so it re-advertises
   * the list but must not dirty sessions.json.
   *
   * Terminates because the reduction is same-object-on-no-change: the
   * `session:updated` this emits folds back through `foldSessions`, which
   * returns the SAME state when the session set is unchanged, so `commitWork`
   * never fires this again. Keep that discipline or this becomes a loop.
   */
  refreshWorkStatus(): void {
    // Deferred: the caller is the owning core's bus subscriber, and emitting a
    // session:updated from inside the publish that triggered it would nest one
    // frame's fan-out in another's.
    queueMicrotask(() => this.notifyObservers());
  }

  /**
   * The identity to hand THIS launch, or undefined when the agent positively
   * disowns it. Shared by the per-session-tool and the default-spec (copilot)
   * launch paths, and by the chat path below.
   *
   * Deliberately does not clear `entry.agentSessionId`: an id the store cannot
   * vouch for today may be one unarchive away, and erasing it in place is what
   * used to cost users a live conversation. But handing a CLI an id it has
   * already disowned is not "letting the provider decide" either — `codex
   * resume <unknown>` prints "Resuming session…", exits 1 about two seconds in,
   * and the app is left holding a session that never loads. Skip the resume for
   * this launch, keep the id, re-ask next time.
   */
  private launchResumeId(tool: string, entry: PersistedEntry): string | undefined {
    const resumeId = entry.agentSessionId;
    if (!resumeId) return undefined;
    return agentSessionGone({
      tool,
      agentSessionId: resumeId,
      adapterOptions: this.opts.adapterOptions,
    }, (this.opts.agentRuntime ?? agentRuntime).get) ? undefined : resumeId;
  }

  /** The agent a row runs. Without its own `tool`, a chat runs the default chat agent and a terminal follows the config
   *  of its checkout, which can name another agent than the project's. */
  private agentNameOf(entry: PersistedEntry): string {
    if (entry.tool) return entry.tool;
    if (entry.mode === "chat") return DEFAULT_CHAT_AGENT;
    const own = entry.checkoutId === "main" ? undefined : this.opts.knownAgentSpec?.(entry.checkoutId);
    return (own ?? this.agentSpec).name;
  }

  /** Whether a chat in `folder` finds this row's conversation, asking the agent's own store. An answer of "cannot tell" counts as yes. */
  private continuesIn(tool: string, entry: PersistedEntry, folder: string): boolean {
    if (!entry.agentSessionId) return false;
    return (this.opts.agentRuntime ?? agentRuntime).get(tool)?.resumable?.({
      ...this.opts.adapterOptions?.[tool],
      agentSessionId: entry.agentSessionId,
      transcriptPath: entry.agentTranscriptPath,
      cwd: folder,
    }) !== false;
  }

  start(id: string, initialPrompt?: string): void | Promise<void> {
    const entry = this.entries.get(id);
    const refusal = entry && this.opts.startGuard?.(entry);
    if (refusal) throw new LeadRefusal(refusal.code as LeadErrorCode, refusal.message);
    const scheduled = this.scheduledLaunches.get(id);
    if (scheduled && !scheduled.launched && !scheduled.terminal) {
      return Promise.reject(new Error("The schedule is still preparing this session."));
    }
    // The second door into a dying checkout's runtime: startCheckout would
    // re-prepare it and spawn a PTY cwd'd inside the directory the delete is
    // about to remove.
    if (entry && this.deleting.has(entry.id)) {
      return Promise.reject(new WorktreeError(
        "WORKTREE_DELETE_IN_PROGRESS",
        "This session is being deleted.",
      ));
    }
    // Queued, not refused: the workspace this agent would launch into is still
    // being provisioned. The reply stays `ok` because the entry it carries says
    // `pendingStart`, which is how the app tells "queued" from "started" — and
    // the queue lives here rather than in the app so a user who locks their
    // phone comes back to a running agent. Skip, cancel and completion all
    // release the gate and fire this.
    //
    // Never for a session that is ALREADY running: such a start is the
    // reconnect re-announce path (see startNow / reannounceCheckout), and
    // queuing it would hold that app's checkout view until the run ends
    // instead of re-pushing the state it is waiting for.
    const gate = entry && !this.isRunning(entry) ? this.setupGate(entry.id) : undefined;
    if (gate) {
      // A prompt already queued survives a start that carries none: every
      // ungated auto-start path (a row tap, the workspace bootstrap) sends a
      // bare `session:start`, and letting one overwrite the create flow's
      // prompt loses the only copy the user typed.
      gate.pendingStart = { initialPrompt: initialPrompt ?? gate.pendingStart?.initialPrompt };
      this.notifyObservers();
      return;
    }
    if (!entry || entry.checkoutId === "main") return this.startNow(id, initialPrompt);
    return this.startCheckout(id, initialPrompt, entry.checkoutId);
  }

  /** The two unusable-checkout states are what the app's two badge treatments
   *  are for, so every path that discovers one must stamp it: `missing` is not
   *  recoverable in place, `failed` is a config/environment fault the user can
   *  repair and retry. */
  private markCheckoutState(sessionId: string, state: CheckoutState): void {
    const entry = this.entries.get(sessionId);
    if (!entry || entry.checkoutState === state) return;
    entry.checkoutState = state;
    this.changed();
  }

  private async startCheckout(id: string, initialPrompt: string | undefined, checkoutId: string): Promise<void> {
    const handedOver = this.entries.get(id)?.leadHandedOver;
    const stopEpoch = this.stopEpochs.get(id);
    let checkout: CheckoutRecord | undefined;
    try {
      checkout = await this.opts.resolveCheckout?.(checkoutId);
    } catch (error) {
      // The record is there; building its runtime is what failed. Repairable,
      // so it is `failed` rather than `missing`.
      this.markCheckoutState(id, "failed");
      logWorktreeEvent("worktree_resume_failed", {
        projectId: this.opts.projectId, checkoutId, sessionId: id,
        errorCode: worktreeErrorCode(error),
      });
      throw error;
    }
    if (!checkout || checkout.id !== checkoutId || !checkout.path) {
      this.markCheckoutState(id, "missing");
      logWorktreeEvent("worktree_resume_missing", {
        projectId: this.opts.projectId, checkoutId, sessionId: id,
      });
      throw new WorktreeError("WORKTREE_MISSING", "This session's worktree is no longer available.");
    }
    if (!existsSync(checkout.path)) {
      // The record is durable metadata and says nothing about the disk. Without
      // this stat a hand-deleted worktree spawns a PTY whose cwd does not exist
      // while the badge keeps claiming `ready`.
      this.markCheckoutState(id, "missing");
      logWorktreeEvent("worktree_resume_missing", {
        projectId: this.opts.projectId, checkoutId, sessionId: id,
      });
      throw new WorktreeError("WORKTREE_MISSING", "This session's worktree is no longer available.");
    }
    const spec = await this.opts.resolveAgentSpec?.(checkoutId) ?? this.agentSpec;
    try {
      this.assertSafeWorkingDir(checkout.path, spec.workingDir);
    } catch (error) {
      // The checkout is there but unusable — antgrid.yaml moved agent.workingDir
      // outside it since creation. Distinct from "missing" for triage.
      this.markCheckoutState(id, "failed");
      logWorktreeEvent("worktree_resume_conflict", {
        projectId: this.opts.projectId, checkoutId, sessionId: id,
        errorCode: worktreeErrorCode(error),
      });
      throw error;
    }
    this.markCheckoutState(id, "ready");
    // Giving a session back stops it first, but during the lookups there was
    // nothing running for that stop to end.
    if (handedOver && this.stopEpochs.get(id) !== stopEpoch) {
      throw new Error(`session was stopped while it was starting: ${id}`);
    }
    await this.startNow(id, initialPrompt, checkout.path, spec);
  }

  /** Re-push a live isolated checkout's runtime state.
   *
   *  A start on an ALREADY-running session means the caller has no state for it
   *  — a reconnected app whose per-checkout view was built after the
   *  connect-time replay had already gone by. Returning silently left it
   *  waiting for a frame nobody would send again. `main` needs none of this:
   *  its view exists before the first frame. */
  private reannounceCheckout(checkoutId: string): void {
    if (checkoutId === "main") return;
    try {
      this.opts.announceCheckoutRuntime?.(checkoutId);
    } catch (err) {
      // Best-effort: a re-push must never fail the start. Logged rather than
      // swallowed — MessageBus deliberately propagates a throwing deliver() so
      // a subscriber bug stays visible, and a silent catch here is exactly the
      // "waiting for agent with no diagnostic" this re-push exists to end.
      log.warn(`re-announce for checkout ${checkoutId} failed: ${err}`);
    }
  }

  // --- worktree.setup ---

  /**
   * Answer the user's `session:setup` verb.
   *
   * Only two things refuse: an unknown session, and a rerun of a run that is
   * still going (a second runner would fight the first for the checkout).
   * Everything else is a no-op rather than an error — the app can only send
   * these from a view that may be a frame behind the state it is acting on, and
   * a cancel that lands just after the run finished asked for the state it
   * already has.
   */
  async applySetupAction(id: string, action: "skip" | "cancel" | "rerun"): Promise<void> {
    const entry = this.entries.get(id);
    if (!entry) throw new Error(`session not found: ${id}`);
    const setup = this.setups.get(id);
    if (action === "rerun") return this.rerunSetup(entry, setup);
    if (!setup || setup.state !== "running") return;
    if (action === "skip") {
      // The run itself is untouched: the banner keeps reporting it, and the
      // services it holds back are still its to release when it ends. Skip
      // answers "I know the deps are cached", not "stop".
      setup.gateReleased = true;
      this.notifyObservers();
      this.firePendingStart(id);
      return;
    }
    await this.cancelSetupRun(entry, setup);
  }

  /** This session's run while it is still holding starts back, else undefined. */
  private setupGate(sessionId: string): SetupRuntime | undefined {
    const setup = this.setups.get(sessionId);
    return setup?.state === "running" && !setup.gateReleased ? setup : undefined;
  }

  /** Register a fresh run's state. The runner is started separately and
   *  strictly later; `terminalId` stays unset until the runner reports the PTY
   *  it actually spawned, so the app never offers a log it cannot replay. */
  private beginSetup(
    sessionId: string,
    holdsServices: boolean,
    pendingStart?: { initialPrompt?: string },
    startAgent: "afterSetup" | "immediate" = "afterSetup",
  ): SetupRuntime {
    const setup: SetupRuntime = {
      runId: this.nextSetupRunId++,
      state: "running",
      stepIndex: 0,
      stepCount: 0,
      startedAt: Date.now(),
      pendingStart,
      // Survives across reruns so a second one can still re-arm the start.
      lastQueuedPrompt: pendingStart?.initialPrompt ?? this.setups.get(sessionId)?.lastQueuedPrompt,
      // Born open under `immediate`, which is the whole of that policy: an open
      // gate is one `setupGate` declines to report, so `start()` falls straight
      // through to the spawn with no branch of its own. Everything downstream
      // still works because it is the same state a Skip produces — the run
      // keeps reporting. It releases nothing by itself, though: a caller that
      // ALSO queues a start (only `rerunSetup` does) owes it a
      // `firePendingStart`, since an open gate is exactly what stops the
      // settle from firing one.
      gateReleased: startAgent === "immediate",
      holdsServices,
    };
    this.setups.set(sessionId, setup);
    return setup;
  }

  /** A coarse transition from the setup runner: step boundaries and terminal
   *  states only. Emitted through the IMMEDIATE notifyObservers path, never the
   *  debounced activity emit — the banner reads "step 2 of 4" from this, and a
   *  750 ms coalesce leaves it a step behind. Live output never comes this way;
   *  it rides the setup terminal's own `terminal:output`. */
  private onSetupProgress(sessionId: string, runId: number, progress: CheckoutSetupProgress): void {
    const entry = this.entries.get(sessionId);
    const setup = this.setups.get(sessionId);
    // The session was deleted, a rerun replaced this run, or a cancel already
    // settled it: a killed process's dying report must not reopen a state the
    // user has been shown, nor land on its own successor.
    if (!entry || !setup || setup.runId !== runId || setup.state !== "running") return;
    setup.state = progress.state;
    setup.stepIndex = progress.stepIndex;
    setup.stepCount = progress.stepCount;
    setup.stepName = progress.stepName;
    setup.exitCode = progress.exitCode;
    setup.message = progress.message;
    if (progress.stepNames !== undefined) setup.stepNames = progress.stepNames;
    // Kept when a later report omits it: the transcript stays reachable after
    // the run ends, which is the point of the expandable log.
    if (progress.terminalId !== undefined) setup.terminalId = progress.terminalId;
    if (progress.state === "running") {
      this.notifyObservers();
      return;
    }
    setup.finishedAt = Date.now();
    setup.gateReleased = true;
    // Before the tail, not after: the badge and banner must settle on the same
    // tick the run ended, while the disk write behind them takes as long as it
    // takes.
    this.notifyObservers();
    const settlement = this.settleSetup(entry, setup).catch((err) => {
      log.warn(`settling setup for session ${entry.id} failed: ${err}`);
    });
    this.setupSettlements.set(entry.id, settlement);
  }

  /** The tail of a finished run: release the services it held back, fire the
   *  start queued behind it, then stamp the durable marker. In that order — the
   *  queued agent should find its dev server already coming up, and the disk
   *  write is the only part nothing is waiting on. */
  private async settleSetup(entry: PersistedEntry, setup: SetupRuntime): Promise<void> {
    if (setup.holdsServices) {
      setup.holdsServices = false;
      try {
        await this.opts.startDeferredServices?.(entry.checkoutId);
      } catch (err) {
        log.warn(`deferred services for checkout ${entry.checkoutId} failed to start: ${err}`);
      }
    }
    // Everything below belongs to THIS run. `cancelSetupRun` settles only
    // after awaiting a kill, and a `rerun` arriving during that wait mints a
    // new run whose deliberate marker clear this stamp would overwrite —
    // leaving a durable outcome recorded over a run that is still going.
    if (this.setups.get(entry.id) !== setup) return;
    this.firePendingStart(entry.id);
    await this.stampSetupMarker(entry.checkoutId, setup);
  }

  /** Launch the start held behind a run. The gate must already be open — start()
   *  re-enters it and would queue the start straight back. */
  private firePendingStart(sessionId: string): void {
    const setup = this.setups.get(sessionId);
    const pending = setup?.pendingStart;
    if (!setup || !pending) return;
    setup.pendingStart = undefined;
    // Only overwritten by a prompt that exists: `lastQueuedPrompt` is what a
    // rerun re-arms from, and a promptless start must not empty it.
    if (pending.initialPrompt !== undefined) setup.lastQueuedPrompt = pending.initialPrompt;
    this.notifyObservers();
    // There is no requestId left to fail: the app was told `ok` the moment the
    // start was queued, so a spawn that throws corrects itself through the
    // entry's `running` rather than through a reply.
    const failed = (err: unknown): void => log.warn(`queued start for session ${sessionId} failed: ${err}`);
    try {
      const started = this.start(sessionId, pending.initialPrompt);
      if (started) started.catch(failed);
    } catch (err) {
      failed(err);
    }
  }

  private cancelScheduledSetup(entry: PersistedEntry, setup: SetupRuntime): Promise<void> {
    const settlement = this.cancelSetupRun(entry, setup, "failed");
    this.setupSettlements.set(entry.id, settlement);
    return settlement;
  }

  /** Schedule cancellation retains partial provisioning, which needs explicit repair. */
  private async cancelSetupRun(entry: PersistedEntry, setup: SetupRuntime, outcome: "skipped" | "failed" = "skipped"): Promise<void> {
    const scheduled = this.scheduledLaunches.get(entry.id);
    if (scheduled && !scheduled.launched && !scheduled.terminal) {
      scheduled.cancelled = true;
      this.observeScheduledSession(entry.id, scheduled.runtimeGeneration, "interrupted", "Workspace setup was cancelled");
    }
    // Marked BEFORE the kill, and rather than from the killed run's own dying
    // report — that one says `failed`, and a cancel the user asked for is not a
    // failure. The ordering is what keeps it: the runner reports back from
    // inside `killSetupTree`, and a state still reading `running` would let
    // `onSetupProgress` settle the run as failed and run this tail twice.
    setup.state = outcome;
    setup.exitCode = undefined;
    setup.message = outcome === "failed" ? "Schedule preparation was interrupted. Rerun workspace setup before scheduling again." : undefined;
    setup.finishedAt = Date.now();
    setup.gateReleased = true;
    this.notifyObservers();
    await this.killSetupTree(entry.checkoutId);
    // Strictly after the kill: a still-live `bun install` holds the checkout as
    // its cwd, and the services released below start inside it.
    await this.settleSetup(entry, setup);
  }

  /** Kill a live run because the session is going away. Quiet on purpose: no
   *  durable marker (the checkout is being reclaimed), no deferred services
   *  (there will be no runtime to serve them) and no queued start (there will be
   *  no session to start). */
  private async cancelSetupForDelete(entry: PersistedEntry): Promise<void> {
    const setup = this.setups.get(entry.id);
    if (!setup || setup.state !== "running") return;
    // Settled without an emit — the delete flow's own emits cover it. Settled
    // BEFORE the kill, because the runner reports back from inside it: a state
    // still reading `running` sends the killed run's dying report straight
    // through `onSetupProgress` into `settleSetup`, which starts the checkout's
    // `services:` inside a worktree `git worktree remove` is about to take and
    // stamps a durable marker for a checkout being reclaimed.
    setup.state = "skipped";
    setup.finishedAt = Date.now();
    setup.gateReleased = true;
    // Dropped rather than fired: there is no session to start. It must not
    // SURVIVE either — a delete Git refuses leaves this row alive, and an entry
    // still reporting `pendingStart` is one the app's bootstrap never
    // auto-starts again. The prompt stays in `lastQueuedPrompt` for a rerun.
    setup.pendingStart = undefined;
    await this.killSetupTree(entry.checkoutId);
  }

  /** Hand back the `services:` a settled run is still holding. `settleSetup` is
   *  the usual releaser; this is for the run that never reaches it — cancelled
   *  for a delete Git then refused, which leaves the session, its runtime and
   *  its deferral alive with nothing left able to clear them. */
  private async releaseSetupHold(entry: PersistedEntry): Promise<void> {
    const setup = this.setups.get(entry.id);
    if (!setup?.holdsServices) return;
    setup.holdsServices = false;
    try {
      await this.opts.startDeferredServices?.(entry.checkoutId);
    } catch (err) {
      log.warn(`deferred services for checkout ${entry.checkoutId} failed to start: ${err}`);
    }
  }

  /** Awaited, never fatal: until the kill has walked the tree a `bun install`
   *  still holds the checkout as its cwd, which is what makes `git worktree
   *  remove` fail on Windows. A cancel that could not land must not become a
   *  refusal — the caller is either deleting the session or has already been
   *  told the run is over. */
  private async killSetupTree(checkoutId: string): Promise<void> {
    try {
      await this.opts.cancelCheckoutSetup?.(checkoutId);
    } catch (err) {
      log.warn(`cancelling setup for checkout ${checkoutId} failed: ${err}`);
    }
  }

  /** Start a fresh run against the current config, resetting the transcript. */
  private async rerunSetup(entry: PersistedEntry, previous: SetupRuntime | undefined): Promise<void> {
    if (previous?.state === "running") throw new Error("workspace setup is already running");
    if (!isManagedCheckoutKind(entry.checkoutKind)) {
      throw new Error(`session has no managed workspace to set up: ${entry.id}`);
    }
    if (this.deleting.has(entry.id)) {
      throw new WorktreeError("WORKTREE_DELETE_IN_PROGRESS", "This session is being deleted.");
    }
    const run = this.opts.runCheckoutSetup;
    if (!run) throw new Error("this bridge cannot run workspace setup");
    // `resolveCheckout`, not the manager's bare `recordFor`: it is the wrapper
    // that warms the checkout runtime, and without a warm one
    // `registerSetupTerminal` no-ops — the transcript then routes to main and
    // its retained scrollback outlives every sweep able to release it. A rerun
    // off a recovered `interrupted` state is exactly that cold case.
    const checkout = await this.opts.resolveCheckout?.(entry.checkoutId)
      ?? await this.opts.worktreeManager?.recordFor(this.opts.projectId, entry.checkoutId);
    if (!checkout) throw new WorktreeError("WORKTREE_MISSING", "This session's worktree is no longer available.");
    // The record outliving the directory is the case that matters: a worktree
    // removed out of band leaves `resolveSetup` unable to find the checkout's
    // own antgrid.yaml, and a run with no steps reports `done` — stamping a
    // durable success over a checkout that has no files in it at all.
    if (!existsSync(checkout.path)) {
      throw new WorktreeError("WORKTREE_MISSING", "This session's worktree is no longer available.");
    }
    // Cleared BEFORE the run rather than overwritten after it: a bridge that
    // dies mid-rerun must come back `interrupted`, and the previous run's `done`
    // would claim otherwise.
    await this.stampSetupMarker(entry.checkoutId, undefined);
    // The prompt carries over so re-run-setup → restart-agent does not make the
    // user retype it. The gate does not: a fresh run gates afresh, and the
    // release the user gave the previous one said nothing about this one. An
    // agent already launched keeps running — the gate only holds new starts.
    // Only when the agent is stopped: a live agent already received this prompt,
    // and re-arming would deliver it twice.
    const requeue = previous?.lastQueuedPrompt !== undefined && !this.isRunning(entry)
      ? { initialPrompt: previous.lastQueuedPrompt }
      : undefined;
    // Re-read rather than remembered from create: a rerun is exactly when the
    // config has changed since, and the answer this run owes is the one on the
    // checkout's branch NOW.
    const setup = this.beginSetup(
      entry.id, false, requeue, this.opts.checkoutSetupPolicy?.(checkout)?.startAgent,
    );
    this.notifyObservers();
    // A gate born open holds nothing back, so a start queued behind it has
    // nobody to fire it: `firePendingStart` runs only when a run SETTLES, which
    // under `immediate` is the entire wait that policy exists to remove. Create
    // never meets this — it queues no start of its own — and a rerun does,
    // because it re-arms the prompt the previous run spent.
    if (setup.gateReleased && setup.pendingStart) this.firePendingStart(entry.id);
    run(checkout, entry.id, (progress) => this.onSetupProgress(entry.id, setup.runId, progress));
  }

  /** Record how a run ENDED, in the project's checkouts.json. `running` can
   *  never be written and neither can `interrupted`, which is only ever derived
   *  from a marker's absence: a bridge that dies mid-run must come back
   *  interrupted rather than permanently preparing. Passing no outcome clears
   *  the marker, which is how a rerun says the last one no longer describes this
   *  checkout. */
  private async stampSetupMarker(
    checkoutId: string,
    outcome?: { state: SetupState; finishedAt?: number; exitCode?: number },
  ): Promise<void> {
    const durable: DurableSetupState | undefined = DURABLE_SETUP_STATES.find((state) => state === outcome?.state);
    if (outcome && !durable) return;
    try {
      // update(), never get()-then-put(): the row may be reclaimed while the run
      // is finishing, and a read-modify-write spanning two lock acquisitions
      // would resurrect a checkout whose directory Git has already removed.
      await this.checkoutStore().update(checkoutId, (record) => ({
        ...record,
        setupState: durable,
        setupFinishedAt: durable ? (outcome?.finishedAt ?? Date.now()) : undefined,
        setupExitCode: durable ? outcome?.exitCode : undefined,
      }));
    } catch (err) {
      log.warn(`could not record the setup outcome for checkout ${checkoutId}: ${err}`);
    }
  }

  /** Report where setup left off for the managed checkouts this bridge just
   *  inherited. A marker is the outcome of a finished run; its absence means the
   *  bridge died mid-run, which is `interrupted`. Deliberately NOT an automatic
   *  rerun: a setup step can be expensive or destructive and the user did not
   *  ask for one on this launch.
   *
   *  Fire-and-forget off the constructor — the read is async and the session
   *  list is usable without it, so it lands as one extra session:updated instead
   *  of blocking every project's load. */
  private async recoverSetupStates(): Promise<void> {
    const managed = Array.from(this.entries.values())
      .filter((entry) => isManagedCheckoutKind(entry.checkoutKind));
    if (managed.length === 0) return;
    let records: CheckoutRecord[];
    try {
      records = await this.checkoutStore().list();
    } catch (err) {
      log.warn("checkout setup markers unreadable: %s", err);
      return;
    }
    for (const record of records) {
      if (record.scheduleOwnerId) this.scheduleOwnedCheckouts.add(record.id);
    }
    const byCheckout = new Map(records.map((record) => [record.id, record]));
    let recovered = false;
    for (const entry of managed) {
      // A run started while this read was in flight owns the slot.
      if (this.setups.has(entry.id)) continue;
      const record = byCheckout.get(entry.checkoutId);
      // No marker AND nothing to have run: this checkout predates the project's
      // setup block (or the feature itself), so there was never a run to
      // interrupt. Reporting one would banner every isolated session that
      // existed before the upgrade.
      // No record at all is the same answer: an unreadable or truncated
      // checkouts.json must not banner every isolated session in the project as
      // `interrupted`, with a "Run setup" button `rerunSetup` can only answer
      // with WORKTREE_MISSING.
      if (!record) continue;
      // `declares` only: a recovered state has no runner to wait for, so this
      // path has no gate to seed and `startAgent` says nothing about it.
      if (!record.setupState && this.opts.checkoutSetupPolicy?.(record)?.declares === false) continue;
      // `done` is deliberately NOT re-seeded. A finished run offers no action,
      // and `startedAt` can only fall back to the session's creation time — so
      // a recovered success re-announces "Workspace ready" for every isolated
      // session on every launch, with only an in-memory dismissal against it.
      // Absent state is the correct report for a checkout already provisioned.
      if (record.setupState === "done") continue;
      this.setups.set(entry.id, {
        // No runner behind a recovered state, so no report may ever land on it.
        runId: 0,
        state: record.setupState ?? "interrupted",
        // The step counts died with the run; only its outcome was durable.
        stepIndex: 0,
        stepCount: 0,
        exitCode: record.setupExitCode,
        // No terminal either: the transcript died with the PTY that wrote it,
        // so the app must not offer a log it cannot replay.
        startedAt: entry.createdAt,
        finishedAt: record.setupFinishedAt,
        gateReleased: true,
        holdsServices: false,
      });
      recovered = true;
    }
    if (recovered) this.notifyObservers();
  }

  /** The project's durable checkout metadata. Minted per call rather than held:
   *  CheckoutStore serializes its read-modify-write against every other holder
   *  of the same path through a static, path-keyed lock, so a cached instance
   *  would buy nothing and would only race WorktreeManager's own. `storeDir` is
   *  the ~/.antgrid root the manager derives its store from too. */
  private checkoutStore(): CheckoutStore {
    return new CheckoutStore(this.opts.storeDir, this.opts.projectId);
  }

  /** Managed worktrees and launch cwds below the project hold their own handoff
   *  copies; a failed removal there is only ever retried if the sweep looks. */
  private async sweepHandoffFiles(): Promise<void> {
    let extraRoots: string[] = [];
    try {
      extraRoots = (await this.checkoutStore().list()).map((record) => record.path);
    } catch (err) {
      log.warn("checkout list unreadable for the handoff sweep: %s", err);
    }
    await sweepHandoffs({
      sessionsDir: this.dir,
      projectPath: this.projectPath,
      projectId: this.opts.projectId,
      rows: this.entries,
      inFlight: this.stagingInFlight,
      extraRoots,
      workingDir: this.agentSpec.workingDir,
    });
  }

  private startNow(id: string, initialPrompt?: string, checkoutPath = this.projectPath, sessionAgentSpec = this.agentSpec): void | Promise<void> {
    const entry = this.entries.get(id);
    if (!entry) throw new Error(`session not found: ${id}`);
    if (entry.archived) throw new Error(`cannot start archived session: ${id}`);
    const cleanup = this.terminalCleanup.get(id);
    if (cleanup) return cleanup.then(() => this.startNow(id, initialPrompt, checkoutPath, sessionAgentSpec));
    if (entry.conversationStart === "fork" && !entry.forkNativeMigrationError
      && !entry.forkHandoff && !entry.forkTranscript && !entry.forkSourceSessionId) {
      throw new Error("This fork lost its saved context. Create a new fork from its source.");
    }
    // Ahead of every already-running guard below, which all assume the
    // checkout already holds what the opening prompt points at. A fork saved as
    // text before file handoffs existed is staged here, from that text.
    if (entry.forkHandoff?.state === "staged" || (!entry.forkHandoff && entry.forkTranscript)) {
      // A delete that began while the checkout was resolving must not get files
      // placed into a workspace it is about to remove.
      if (this.deleting.has(id)) return;
      if (this.closed) throw new Error(PLACEMENT_LAUNCH_CANCELLED);
      const stopEpoch = this.stopEpochs.get(id);
      const launchCwd = sessionAgentSpec.workingDir ? resolve(checkoutPath, sessionAgentSpec.workingDir) : checkoutPath;
      return this.placeForkHandoff(entry, checkoutPath, launchCwd, sessionAgentSpec.name).then(async () => {
        // A delete asked for while the files were moving decides first; one its
        // preflight refuses leaves the session to launch as normal.
        await this.requestedDeletes.get(id)?.catch(() => {});
        // Deleted while the files were moving: nothing is left to start.
        if (this.entries.get(id) !== entry || this.deleting.has(id)) return;
        // Stopped, or torn down, while they were moving: the placement stands
        // and a later start launches from it, but this one does not.
        if (this.closed || this.stopEpochs.get(id) !== stopEpoch) throw new Error(PLACEMENT_LAUNCH_CANCELLED);
        return this.startNow(id, initialPrompt, checkoutPath, sessionAgentSpec);
      });
    }
    const chatTool = entry.tool ?? DEFAULT_CHAT_AGENT;
    if (entry.leadHandedOver && (entry.mode !== "chat" || !this.continuesIn(chatTool, entry, checkoutPath))) {
      throw new Error(`a handed-over session starts only as a chat that continues its conversation: ${id}`);
    }
    if (entry.mode === "chat") {
      // Chat sessions have no PTY. Delegate to the structured manager; the
      // persisted agentSessionId (claude session / codex threadId / opencode
      // sessionID) resumes the prior conversation. Tool defaults to codex — chat is offered
      // only for chat-capable tools, gated app-side and re-checked in startChat.
      const chatAlreadyRunning = this.runningChat.has(id);
      (this.opts.agentRuntime ?? agentRuntime).resolveApprovalPolicy(chatTool, "chat", entry.approvalPolicy);
      this.runningChat.add(id);
      if (!chatAlreadyRunning) {
        const scheduled = this.scheduledLaunches.get(id);
        this.bindRun(id, scheduled && !scheduled.terminal ? scheduled.runtimeGeneration : crypto.randomUUID(), chatTool);
      }
      const runId = this.terminalRunIds.get(id);
      const resumeId = entry.conversationStart === "fork" ? undefined : this.launchResumeId(chatTool, entry);
      this.noteConversationStart(entry, resumeId !== undefined);
      const config = entry.config && { ...entry.config };
      // The driver replays a saved mode over the one the lead's worker runs in.
      if (entry.leadHandedOver) delete config?.mode;
      const startup = (async () => { await this.opts.onStartChat?.({
        sessionId: id,
        tool: chatTool,
        resumeId,
        config,
        initialPrompt: this.forkInitialPrompt(entry, initialPrompt),
        approvalPolicy: entry.approvalPolicy,
      }); })().then(() => {
        if (!this.acceptsHookRun(id, runId)) return;
        this.completeForkLaunch(entry);
        // The cleared handoff has to reach disk, or a restart replays the old transcript.
        this.changed();
      }).catch((error) => {
        if (!this.acceptsHookRun(id, runId)) return;
        this.runningChat.delete(id);
        this.unbindRun(id);
        this.invalidateHookObservation(id, "Agent failed to start");
        throw error;
      });
      entry.lastUsedAt = Date.now();
      this.changed();
      if (chatAlreadyRunning) this.reannounceCheckout(entry.checkoutId);
      return startup;
    }
    if (this.tm.has(id) && !this.stopping.has(id)) {
      log.warn(`session ${id} already running`);
      this.reannounceCheckout(entry.checkoutId);
      return;
    }
    // A start inside the grace window is a real restart, not a re-announce: the
    // user pressed Stop and then Start. `TerminalManager.spawn` kills the
    // still-dying PTY on this id before taking the slot — it has already had
    // its chance to leave on its own — and its later exit cannot evict the
    // replacement (see the same-id gate in the manager's exit handler). That
    // kill is a no-op once the grace's own sweep has run (`TerminalSession`
    // refuses to walk a tree twice, since the leader's pid is free by then and
    // a reissued one belongs to a stranger), so what bounds the overlap is the
    // sweep having happened, not this call re-issuing it.
    this.stopping.delete(id);

    if (entry.forkNativeMigrationError) throw new Error("The saved native fork cannot be migrated safely. Create a new fork from its source.");
    if (this.awaitingNativeForkIdentity(entry) && entry.forkNativeAttempted) {
      throw new Error("The previous native fork outcome is unknown. Create a new fork or recover its provider conversation before retrying.");
    }
    const tool = entry.tool ?? sessionAgentSpec.name;
    const launchPrompt = this.forkInitialPrompt(entry, initialPrompt) ?? "";
    const resumeId = entry.conversationStart === "fork" ? undefined : this.launchResumeId(tool, entry);
    const pending = this.terminalPreparing.get(id);
    if (pending) {
      if (!this.terminalControllers.has(id)) return pending.catch(() => {}).then(() => this.startNow(id, initialPrompt, checkoutPath, sessionAgentSpec));
      return pending;
    }
    const launchCheckoutId = entry.checkoutId;
    const controller = new AbortController();
    this.terminalControllers.set(id, controller);
    const scheduled = this.scheduledLaunches.get(id);
    const runId = scheduled && !scheduled.terminal ? scheduled.runtimeGeneration : crypto.randomUUID();
    this.bindRun(id, runId, tool);
    const scope = createAgentRunScope<TerminalAgentEvent>({
      runId,
      isCurrent: () => this.terminalRunIds.get(id) === runId,
      emit: (event) => {
        const parsed = TerminalAgentEventSchema.parse(event);
        if (parsed.type === "session-identity") this.setAgentSession(id, parsed.nativeId, parsed.transcriptPath);
        if (parsed.type === "turn-start") this.observeScheduledSession(id, runId, "running");
        if (parsed.type === "notification") {
          const state = parsed.notificationType === "task_complete" ? "completed"
            : parsed.notificationType === "error" ? "failed"
            : parsed.notificationType === "permission_request" || parsed.notificationType === "awaiting_input" ? "needs-input" : undefined;
          if (state) this.observeScheduledSession(id, runId, state, state === "failed" ? "Agent reported a turn failure" : undefined);
        }
        if (parsed.type === "handler") {
          const state = parsed.event === "turn_end" ? "completed"
            : parsed.event === "turn_failed" ? "failed"
            : parsed.event === "awaiting_input" || parsed.event === "limit_hit" ? "needs-input" : "running";
          this.observeScheduledSession(id, runId, state, state === "failed" ? "Agent reported a turn failure" : undefined);
        }
        this.opts.onAgentEvent?.(id, parsed);
      },
    });
    controller.signal.addEventListener("abort", () => scope.cancel(), { once: true });
    this.terminalDisposers.set(id, () => scope.dispose());
    this.changed();
    const request = {
      tool: entry.tool,
      customCommand: entry.command,
      configured: Object.freeze({ ...sessionAgentSpec, args: sessionAgentSpec.args ? Object.freeze([...sessionAgentSpec.args]) : undefined }),
      rawArgs: entry.args,
      conversation: entry.forkSourceSessionId
        ? { kind: "fork" as const, sourceSessionId: entry.forkSourceSessionId }
        : resumeId ? { kind: "resume" as const, sessionId: resumeId } : { kind: "fresh" as const },
      initialPrompt: launchPrompt,
      promptKind: entry.forkHandoff && entry.conversationStart === "fork" ? "fork-handoff" as const : "initial" as const,
      approvalPolicy: entry.approvalPolicy,
      storeDir: this.opts.storeDir,
      adapterOptions: this.opts.adapterOptions?.[tool],
      cwd: sessionAgentSpec.workingDir ? resolve(checkoutPath, sessionAgentSpec.workingDir) : checkoutPath,
      managedCopy: isManagedCheckoutKind(entry.checkoutKind) && checkoutPath !== this.projectPath
        && isInWorktreeRoot(this.opts.storeDir, checkoutPath)
        ? { path: checkoutPath, projectPath: this.projectPath } : undefined,
      signal: controller.signal,
      scope,
    };
    Object.freeze(request.conversation);
    Object.freeze(request);
    const ownLaunch = (launch: PreparedTerminalLaunch) => {
      if (launch.dispose) scope.registerCleanup(launch.dispose);
      return launch;
    };
    const dispatch = (prepared: PreparedTerminalLaunch): void | Promise<void> => {
      // Replaced up front so the delivery, readiness and scheduled checks below all see the typed-prompt launch.
      const launch = typeUncarriablePrompt(prepared, tool);
      if (launch.promptDelivery === "adapter" && !launch.deliverPrompt) throw new Error("Adapter prompt delivery requires a delivery operation");
      if (controller.signal.aborted || this.entries.get(id) !== entry || entry.archived || entry.mode !== "terminal" || entry.checkoutId !== launchCheckoutId) {
        const cleanup = this.releaseTerminalPreparation(id);
        const cancelled = () => { throw new Error("Terminal launch cancelled during preparation."); };
        if (cleanup) return cleanup.then(cancelled);
        cancelled();
      }
      if (launch.promptDelivery === "unsupported" && launchPrompt.trim()) {
        const cleanup = this.releaseTerminalPreparation(id);
        const refused = () => { throw new Error("This agent cannot accept an opening prompt through its terminal invocation. Start without a prompt, then submit it after the terminal opens."); };
        if (cleanup) return cleanup.then(refused);
        refused();
      }
      if (scheduled && !scheduled.terminal && launch.observation?.turnEnd !== true) {
        this.releaseTerminalPreparation(id);
        throw scheduledLaunchError("AGENT_COMPLETION_UNAVAILABLE", "Agent completion monitoring could not be installed. Repair the agent integration before scheduling it.");
      }
      if (this.awaitingNativeForkIdentity(entry)) {
        entry.forkNativeAttempted = true;
        try {
          // No await separates the durable marker from dispatch, just as flushNow's publication never suspends.
          writePersistedAtomic(this.path, Array.from(this.entries.values()));
        } catch (error) {
          entry.forkNativeAttempted = undefined;
          this.releaseTerminalPreparation(id);
          throw error;
        }
      }
      if (launch.createNativeFork) {
        if (!this.awaitingNativeForkIdentity(entry)) throw new Error("Native fork preparation requires a pending fork.");
        return scope.track(launch.createNativeFork()).then(({ nativeId, launch: resumedLaunch }) => {
          ownLaunch(resumedLaunch);
          if (controller.signal.aborted || this.entries.get(id) !== entry) throw new Error("Terminal launch cancelled during native fork.");
          if (!nativeId || nativeId === entry.forkSourceSessionId || resumedLaunch.createNativeFork || !resumedLaunch.resumed) {
            throw new Error("The provider did not return an independent resumable fork.");
          }
          if (!this.setAgentSession(id, nativeId)) throw new Error("The provider fork identity could not be saved.");
          // A PTY failure must retry the known fork, never clone its source again.
          writePersistedAtomic(this.path, Array.from(this.entries.values()));
          return dispatch(resumedLaunch);
        });
      }
      this.noteConversationStart(entry, launch.resumed);
      if (launch.resumed) this.resumeLaunches.set(id, { runId, at: Date.now() });
      else this.resumeLaunches.delete(id);
      const notificationsInjected = launch.observation ?? launch.notificationsInjected;
      // A fresh launch is not bound by the last one's verdict.
      this.blindedTerminals.delete(id);
      if (launch.observation) this.terminalObservations.set(id, launch.observation);
      const runtimeSpec = (this.opts.agentRuntime ?? agentRuntime).get(entry.tool ?? sessionAgentSpec.name);
      this.markRunMemory(id, launch.memoryWithheld === true);
      try {
        // Geometry is left to TerminalManager, which spawns at whatever size the
        // pane's driver last reported (80x24 only for the first terminal of a
        // fresh host). The app's `terminal:resize` still corrects it once the
        // viewed terminal's cell metrics settle. Do NOT defer the spawn until that
        // resize arrives: the tab never mounts without a PTY, so the resize never
        // fires, so the PTY never spawns — an earlier revision deadlocked exactly
        // there.
        this.tm.spawn({
          terminalId: id,
          name: entry.name,
          command: launch.command,
          invocationKind: launch.invocationKind,
          args: launch.args,
          cwd: request.cwd,
          type: "agent",
          env: { ...launch.env, ...alertChannelEnv(id, launch.observation), ANTGRID_RUN_ID: runId },
          // Spec intent AND this spawn's injection outcome, both decided in
          // known-agents.ts: notificationsInjected===false means the plugin channel
          // this spawn depends on (e.g. cursor-agent's hooks.json) failed to write,
          // so the OSC scanner stays live rather than silently muting the session.
          suppressOscNotifications: suppressesOscNotifications(
            entry.tool ?? sessionAgentSpec.name,
            notificationsInjected,
          ),
          suppressOscTitle: suppressesOscTitle(
            entry.tool ?? sessionAgentSpec.name,
            notificationsInjected,
          ),
          hookAliveProbeAgent: (launch.observation?.hookAlive ?? injectsHookAliveProbe(entry.tool ?? sessionAgentSpec.name))
            ? entry.tool ?? sessionAgentSpec.name
            : undefined,
          gracefulAsk: runtimeSpec?.gracefulExit,
          startupPrompts: runtimeSpec?.startupPrompts,
          submitGapMs: runtimeSpec?.submitGapMs?.[process.platform],
        });
        const deliver = async () => {
          const terminal = {
            write: (data: string) => { if (!scope.signal.aborted && this.acceptsHookRun(id, runId)) this.tm.write(id, data); },
            submit: (text: string) => { if (!scope.signal.aborted && this.acceptsHookRun(id, runId)) this.tm.submit(id, text); },
          };
          await launch.attach?.(terminal, scope);
          if (scope.signal.aborted || !this.acceptsHookRun(id, runId)) return;
          if (launch.promptDelivery === "adapter" && launchPrompt.trim()) await launch.deliverPrompt!(launchPrompt, scope);
          else if (launch.promptDelivery === "buffered") terminal.submit(launchPrompt);
        };
        const readiness = launch.attach || launch.deliverPrompt ? scope.track(deliver()) : undefined;
        if (!readiness && launch.promptDelivery === "buffered") this.tm.submit(id, launchPrompt);
        entry.lastUsedAt = Date.now();
        if (!readiness && !this.awaitingNativeForkIdentity(entry)) this.completeForkLaunch(entry);
        this.changed();
        if (readiness) return readiness.then(() => {
          if (scope.signal.aborted || !this.acceptsHookRun(id, runId)) return;
          if (!this.awaitingNativeForkIdentity(entry)) this.completeForkLaunch(entry);
          this.changed();
        }).catch(async (error) => {
          this.stopTerminal(id);
          await this.releaseTerminalPreparation(id);
          throw error;
        });
      } catch (error) {
        this.releaseTerminalPreparation(id);
        throw error;
      }
    };
    try {
      const prepared = (this.opts.agentRuntime ?? agentRuntime).prepareTerminal(request);
      if (prepared instanceof Promise) {
        const pending = scope.track(prepared.then(ownLaunch)).then(dispatch).catch(async (error) => {
          await this.releaseTerminalPreparation(id);
          throw error;
        }).finally(() => {
          if (this.terminalPreparing.get(id) !== pending) return;
          this.terminalPreparing.delete(id);
          // toWire withholds startedWithoutMemory until preparation settles. Nothing
          // persisted changed, so this skips the flush changed() would add.
          if (this.runsWithoutMemory.has(id)) this.notifyObservers();
        });
        this.terminalPreparing.set(id, pending);
        return pending;
      }
      return dispatch(ownLaunch(prepared));
    } catch (error) {
      this.releaseTerminalPreparation(id);
      throw error;
    }
  }

  /** Sessions sharing one MANAGED checkout. `main` is not a shared workspace —
   *  every ordinary session carries `checkoutId: "main"`, so counting it would
   *  report every project with two plain sessions as shared, exactly the trap
   *  `isCheckoutDeleting` asserts against. */
  private membersForCheckout(checkoutId: string): PersistedEntry[] {
    if (checkoutId === "main") return [];
    return Array.from(this.entries.values()).filter((entry) => entry.checkoutId === checkoutId);
  }

  /** `membersForCheckout(...).length` without the array. `toWire` runs once per
   *  entry on a list that is rebuilt on every observer emit, so materializing a
   *  copy of the session map per row makes that emit O(n²). */
  private countMembersForCheckout(checkoutId: string): number {
    if (checkoutId === "main") return 0;
    let count = 0;
    for (const entry of this.entries.values()) {
      if (entry.checkoutId === checkoutId) count++;
    }
    return count;
  }

  /** Delete one attached member without reclaiming the checkout it shares.
   *  Caller holds `withCheckoutMembership` for this checkout. */
  private async deleteAttachedMemberLocked(entry: PersistedEntry): Promise<boolean> {
    if (this.deleting.has(entry.id)) {
      throw new WorktreeError("WORKTREE_DELETE_IN_PROGRESS", "This session is already being deleted.");
    }
    // `null`, not the checkout id: this delete reclaims NOTHING, and flagging
    // the checkout would make agent-core refuse every checkout-variable verb —
    // keystrokes, file reads, git — for the SIBLINGS that keep working in it,
    // under a message saying their workspace is being deleted.
    this.markDeleting(entry, null);
    try {
      if (this.materializing.has(entry.id)) await this.settlePlacement(entry.id);
      // Checked, as deleteManaged does: dropSession() tombstones the terminal,
      // so forgetting a member whose agent never died leaves that process alive
      // inside the shared worktree with no row and nothing able to kill it.
      if (!await this.stopAndAwait(entry.id)) {
        throw new WorktreeError("WORKTREE_DELETE_FAILED", "The session did not stop before it could be detached.");
      }
      const survivors = this.membersForCheckout(entry.checkoutId)
        .filter((candidate) => candidate.id !== entry.id)
        // A visible member first: handing the workspace to an archived row
        // strands the worktree and its branch behind a session the default
        // list never shows.
        .sort((a, b) =>
          Number(a.archived) - Number(b.archived)
          || b.lastUsedAt - a.lastUsedAt || b.createdAt - a.createdAt || a.id.localeCompare(b.id));
      const successor = survivors[0];
      const retained = await this.checkoutStore().get(entry.checkoutId);
      if (!successor && !retained?.scheduleOwnerId && !retained?.leadOwnerTaskId) {
        throw new Error("No checkout member remains to own this workspace.");
      }
      await this.checkoutStore().update(entry.checkoutId, (record) =>
        record.sessionId === entry.id ? { ...record, sessionId: successor?.id ?? null } : record,
      );
      this.dropSession(entry.id);
      this.clearDeleting(entry.id);
      // Emit owed even when the flush fails: the flag is already cleared, so the
      // catch below can no longer emit and the app's last view of this row would
      // stay `deleting: true` forever.
      try {
        await this.flushNowOrThrow();
      } finally {
        this.notifyObservers();
      }
      return true;
    } catch (error) {
      if (this.clearDeleting(entry.id)) this.notifyObservers();
      throw error;
    }
  }

  private placeForkHandoff(entry: PersistedEntry, checkoutPath: string, launchCwd: string, defaultTool: string): Promise<void> {
    const existing = this.materializing.get(entry.id);
    if (existing) return existing;
    const placement = (async () => {
      try {
        if (!entry.forkHandoff && entry.forkTranscript) await this.stageLegacyFork(entry, defaultTool);
        const placed = await materializeHandoff(this.dir, checkoutPath, launchCwd, entry.id);
        if (this.entries.get(entry.id) !== entry) {
          await removeHandoff(this.dir, placed.root, entry.id);
          return;
        }
        const staged = entry.forkHandoff;
        entry.forkHandoff = { sourceTool: staged?.sourceTool ?? entry.tool ?? "", state: "materialized", root: placed.root };
        try {
          await this.flushNowOrThrow();
        } catch (error) {
          // Not durable: leave it staged so a retry places it again, but keep
          // where the files are so a delete before that retry can find them.
          entry.forkHandoff = staged && { ...staged, root: placed.root };
          throw error;
        }
      } catch (error) {
        const root = (error as { handoffRoot?: string }).handoffRoot;
        if (root && entry.forkHandoff?.state === "staged" && !entry.forkHandoff.root) {
          entry.forkHandoff = { ...entry.forkHandoff, root };
        }
        throw new Error(`Could not place the handoff files in the workspace: ${error instanceof Error ? error.message : String(error)}`);
      } finally {
        this.materializing.delete(entry.id);
      }
    })();
    this.materializing.set(entry.id, placement);
    return placement;
  }

  /** Stages the saved text of a fork created before file handoffs existed. Only
   *  that text: the source has moved on since and is never read again. */
  private async stageLegacyFork(entry: PersistedEntry, defaultTool: string): Promise<void> {
    const sourceTool = entry.tool ?? defaultTool;
    this.stagingInFlight.add(entry.id);
    try {
      await stageLegacyText({
        sessionsDir: this.dir,
        projectId: this.opts.projectId,
        newSessionId: entry.id,
        text: entry.forkTranscript!,
        sourceTool,
        sourceLabel: (this.opts.agentRuntime ?? agentRuntime).get(sourceTool)?.label ?? sourceTool,
        sourceSessionId: entry.forkedFromSessionId,
      });
    } finally {
      this.stagingInFlight.delete(entry.id);
    }
    entry.forkHandoff = { state: "staged", sourceTool };
  }

  /** Returns [initialPrompt] UNCHANGED for a non-fork start — `undefined` must
   *  stay `undefined`, not collapse to `""`: it is what every existing caller
   *  passes to `onStartChat` for "no opening prompt". */
  private forkInitialPrompt(entry: PersistedEntry, initialPrompt?: string): string | undefined {
    if (!entry.forkHandoff || entry.conversationStart !== "fork") return initialPrompt;
    const placed = entry.forkHandoff.state === "materialized" && entry.forkHandoff.root
      ? readPlacedHandoff(entry.forkHandoff.root, entry.id)
      : undefined;
    if (!placed) throw new Error("This fork's handoff files are missing. Create a new fork from its source.");
    const sourceTool = entry.forkHandoff.sourceTool;
    // The role is persisted, so a Lead that first starts after a bridge restart still opens as a Lead.
    return (entry.role === "lead" ? renderLeadHandoffPrompt : handoffPrompt)({
      sourceLabel: (this.opts.agentRuntime ?? agentRuntime).get(sourceTool)?.label ?? sourceTool,
      excerptPath: join(placed.dir, EXCERPT_FILE),
      rawPath: join(placed.dir, placed.primary),
      extra: initialPrompt,
    });
  }

  private completeForkLaunch(entry: PersistedEntry): void {
    if (entry.conversationStart !== "fork") return;
    // The handoff survives a bridge restart between create and launch, but no
    // longer than the first successful spawn. A later stop/start is a normal
    // fresh conversation and must not replay the old transcript.
    entry.forkTranscript = undefined;
    entry.forkSourceSessionId = undefined;
    entry.forkNativeMigrationError = undefined;
    entry.forkNativeAttempted = undefined;
    entry.conversationStart = "fresh";
  }

  private awaitingNativeForkIdentity(entry: PersistedEntry): boolean {
    return entry.conversationStart === "fork" && entry.forkSourceSessionId !== undefined;
  }

  /** Initiates teardown; it is NOT complete when this returns. The chat branch
   *  hands back the driver's teardown promise so a caller that restarts this
   *  slot on another runtime can wait it out (see stopAndAwait); every existing
   *  caller ignores it, exactly as before. */
  stop(id: string): void | Promise<void> {
    this.stopEpochs.set(id, (this.stopEpochs.get(id) ?? 0) + 1);
    const scheduled = this.scheduledLaunches.get(id);
    if (scheduled && !scheduled.terminal) {
      scheduled.cancelled = true;
      this.observeScheduledSession(id, scheduled.runtimeGeneration, "interrupted", "Agent session was stopped");
      this.notifyObservers();
    }
    const preparationCleanup = this.releaseTerminalPreparation(id);
    const preparation = this.terminalPreparing.get(id);
    const preparationStopped = preparation
      ? preparation.catch(() => {}).then(() => this.terminalCleanup.get(id)) : preparationCleanup;
    const entry = this.entries.get(id);
    // Cleared for the same reason archive() clears it: the kill below cannot
    // reach a start that has not happened yet, so a session stopped while its
    // checkout is still provisioning would launch its agent anyway the moment
    // setup settled. The prompt stays in `lastQueuedPrompt` for a rerun.
    const queued = this.setups.get(id);
    const unqueued = queued?.pendingStart !== undefined;
    if (queued) queued.pendingStart = undefined;
    if (entry?.mode === "chat") {
      this.runningChat.delete(id);
      const torndown = this.opts.onStopChat?.(id);
      this.changed();
      return torndown;
    }
    if (!this.tm.has(id)) {
      if (unqueued) this.changed();
      return preparationStopped;
    }
    this.stopTerminal(id);
    this.changed();
    return preparationStopped;
  }

  /**
   * A chat driver reports that its process ended on its own. Only the live run
   * of a running chat row counts: a replaced run's late exit must not stop the
   * run that superseded it. Goes through stop() so the row, the run binding and
   * the driver are released exactly as for a requested stop.
   */
  chatExited(id: string, runId: string | undefined): boolean {
    if (runId === undefined || this.entries.get(id)?.mode !== "chat"
      || !this.runningChat.has(id) || !this.isLiveRun(id, runId)) return false;
    void Promise.resolve(this.stop(id)).catch((err) => log.warn("chat exit cleanup failed: %s", err));
    return true;
  }

  /**
   * Switch a session between the PTY and the structured-driver runtime,
   * restarting it in place when it was running. The agent-native conversation
   * carries over: both runtimes read and write the same `agentSessionId`.
   *
   * Async because `stop()` only INITIATES teardown, and the old runtime's
   * completion callbacks are keyed by session id — start the new runtime inline
   * and the dead one's teardown lands on it (the namer's forget on the PTY side,
   * the agent's own process lock on the driver side).
   */
  async setMode(id: string, mode: "terminal" | "chat"): Promise<void> {
    const entry = this.entries.get(id);
    if (!entry) throw new Error(`session not found: ${id}`);
    if (entry.archived) throw new Error(`cannot switch archived session: ${id}`);
    if (entry.leadHandedOver) throw new Error(`cannot switch a session the orchestrator works on: ${id}`);
    if (entry.mode === mode) return;
    if (this.awaitingNativeForkIdentity(entry) || entry.forkNativeMigrationError) {
      throw new Error("Complete or recover this native fork before changing its mode.");
    }
    if (mode === "chat" && !(this.opts.agentRuntime ?? agentRuntime).isChatCapable(entry.tool ?? this.agentSpec.name)) {
      throw new Error(`tool has no chat driver: ${entry.tool}`);
    }
    (this.opts.agentRuntime ?? agentRuntime).resolveApprovalPolicy(entry.tool ?? this.agentSpec.name, mode, entry.approvalPolicy);
    // Read with the OLD mode — the same expression toWire uses.
    const wasRunning = entry.mode === "chat" ? this.runningChat.has(id) : this.tm.has(id) || this.terminalPreparing.has(id);
    // Held across the teardown only: the exit-driven teardown fires
    // inside the await below, and this is what tells it the session outlives
    // the runtime it is losing.
    return this.whileFlipping(id, () => this.setModeInner(id, mode, entry, wasRunning));
  }

  private async whileFlipping<T>(id: string, swap: () => Promise<T>): Promise<T> {
    this.flipping.set(id, (this.flipping.get(id) ?? 0) + 1);
    try {
      return await swap();
    } finally {
      const left = (this.flipping.get(id) ?? 1) - 1;
      if (left > 0) this.flipping.set(id, left);
      else {
        this.flipping.delete(id);
        // Nothing else emits here, and a hand over may be waiting for the swap to end.
        this.notifyObservers();
      }
    }
  }

  /** True while this session is swapping runtimes, i.e. the teardown now in
   *  flight is a mode flip or restart and not the session going away. */
  isFlipping(id: string): boolean {
    return this.flipping.has(id);
  }

  /**
   * Why this session of the user's cannot be continued by the lead as a chat in
   * `folder`, or null. Synchronous, so the check and the mark can share a block.
   * `ownFlips` is how many of the swaps in flight are the caller's own.
   */
  handOverRefusal(id: string, folder: string, ownFlips = 0): LeadRefusal | null {
    const entry = this.entries.get(id);
    if (!entry || entry.archived) return new LeadRefusal("HAND_OVER_NO_SESSION", "There is no such session in this project.");
    if (isLeadRow(entry) || leadOwned(entry)) {
      return new LeadRefusal("HAND_OVER_TAKEN", "The orchestrator already works on this session.");
    }
    if (this.closed || this.deleting.has(id) || this.requestedDeletes.has(id) || this.terminalPreparing.has(id)
      || this.setupGate(id) || this.activeScheduledRun(id) || entry.conversationStart === "fork" || entry.forkNativeMigrationError
      || (this.flipping.get(id) ?? 0) > ownFlips) {
      return new LeadRefusal(
        "HAND_OVER_SESSION_BUSY",
        "This session is starting, switching, being set up or deleted, or in a scheduled run. Try again when that is done.",
      );
    }
    const runtime = this.opts.agentRuntime ?? agentRuntime;
    const tool = this.agentNameOf(entry);
    let capable = !entry.command && LEAD_WORKER_TOOLS.includes(tool) && runtime.isChatCapable(tool);
    try {
      runtime.resolveApprovalPolicy(tool, "chat", entry.approvalPolicy);
    } catch {
      capable = false;
    }
    if (!capable) return new LeadRefusal("TOOL_NOT_WORKER_CAPABLE", "The orchestrator cannot work with this session's agent.");
    if (!this.continuesIn(tool, entry, folder)) {
      return new LeadRefusal("HAND_OVER_NO_CONVERSATION", "This session's conversation could not be found, so it cannot be continued.");
    }
    return null;
  }

  /**
   * Restart the user's session as a chat that works for the lead. `record`
   * stores the worker: after the stop, so a stop that never lands leaves nothing
   * recorded, and before the mark, so a marked row always has a worker.
   */
  async handOverToLead(id: string, taskId: string, folder: string, record: () => Promise<void>): Promise<void> {
    const requireFree = (ownFlips: number): void => {
      const refusal = this.handOverRefusal(id, folder, ownFlips);
      if (refusal) throw refusal;
    };
    requireFree(0);
    const entry = this.entries.get(id)!;
    await this.whileFlipping(id, async () => {
      const requireStopped = (): void => {
        requireFree(1);
        if (this.isRunning(entry)) throw new LeadRefusal("HAND_OVER_SESSION_BUSY", "This session was started again while it was being handed over.");
      };
      if (!(await this.stopForLead(id))) throw new LeadRefusal("HAND_OVER_FAILED", "The session did not stop, so it was not handed over.");
      requireStopped();
      await record();
      requireStopped();
      // Before the mode: a chat does not follow the configured agent, and the conversation is that agent's.
      entry.tool = this.agentNameOf(entry);
      entry.mode = "chat";
      entry.leadTaskId = taskId;
      entry.leadHandedOver = true;
      this.flush();
      this.changed();

      const marked = (): boolean => this.entries.get(id) === entry && entry.leadHandedOver === true && entry.leadTaskId === taskId;
      let cause: unknown = "it was stopped meanwhile";
      try {
        await this.start(id);
        // A chat start whose run was stopped meanwhile resolves like one that worked.
        if (marked() && this.isRunning(entry)) return;
      } catch (err) {
        cause = err;
      }
      if (marked()) await this.releaseFromLead(id, { restart: false });
      // The user reads the refusal, and a driver's own error can carry anything it printed.
      log.warn(`session ${id}: restart for the orchestrator failed: ${cause}`);
      throw new LeadRefusal("HAND_OVER_FAILED", "The session could not be restarted for the orchestrator.");
    });
  }

  /** Give a handed-over session back to the user. The marks go even when the
   *  stop fails: a session left marked with nobody managing it is worse than a
   *  late exit. */
  async releaseFromLead(id: string, { restart }: { restart: boolean }): Promise<void> {
    const entry = this.entries.get(id);
    if (!entry?.leadHandedOver) return;
    await this.whileFlipping(id, async () => {
      const stopped = await this.stopForLead(id);
      this.clearHandOver(entry);
      this.flush();
      this.changed();
      if (!restart || !stopped || entry.archived || this.launchResumeId(entry.tool ?? DEFAULT_CHAT_AGENT, entry) === undefined) return;
      try {
        await this.start(id);
      } catch (err) {
        log.warn(`session ${id}: restart after it was given back failed: ${err}`);
      }
    });
  }

  /** For a project whose lead is off: nothing else would ever give these back.
   *  Only before anything runs, since it stops nothing. */
  releaseAllFromLead(): void {
    const handedOver = Array.from(this.entries.values()).filter((e) => e.leadHandedOver);
    if (handedOver.length === 0) return;
    for (const entry of handedOver) this.clearHandOver(entry);
    this.flush();
    this.changed();
  }

  private clearHandOver(entry: PersistedEntry): void {
    entry.leadTaskId = undefined;
    entry.leadHandedOver = undefined;
  }

  private async stopForLead(id: string): Promise<boolean> {
    let cause: unknown = "timed out";
    try {
      if (await this.stopAndAwait(id)) return true;
    } catch (err) {
      cause = err;
    }
    log.warn(`session ${id}: stop for the orchestrator failed: ${cause}`);
    return false;
  }

  /**
   * Restart a running session so its agent is launched with the Memory
   * server it was started without. Returns whether it restarted: a session that
   * no longer needs it (stopped, preparing, already has Memory, not eligible) is
   * a no-op rather than an interruption, since the caller's list can be stale.
   * Resume is free through `launchResumeId`, which falls back to a fresh
   * conversation when the transcript is gone.
   */
  async restartForMemory(id: string): Promise<boolean> {
    const entry = this.entries.get(id);
    if (!entry) throw new Error(`session not found: ${id}`);
    if (entry.archived) throw new Error(`cannot restart archived session: ${id}`);
    if (this.awaitingNativeForkIdentity(entry) || entry.forkNativeMigrationError) {
      throw new Error("Complete or recover this native fork before restarting it.");
    }
    if (!this.launchedWithoutMemory(entry)) return false;
    if (!memoryLaunchEnabled()) {
      throw new SessionVerbError("MEMORY_OFF", "Memory is off, so restarting would not add it.");
    }
    // stop() would mark the schedule's run interrupted.
    if (this.activeScheduledRun(id)) {
      throw new SessionVerbError("SCHEDULED_RUN", "A scheduled run is in progress on this session.");
    }
    // Held across the teardown for the same reason as in setMode.
    await this.whileFlipping(id, async () => {
      if (!(await this.stopAndAwait(id))) throw new SessionVerbError("TEARDOWN_TIMEOUT", `${TEARDOWN_TIMEOUT_ERROR}: ${id}`);
      try {
        await this.start(id);
      } catch (err) {
        throw new SessionVerbError("RESTART_FAILED", `failed to restart session: ${id}: ${err}`);
      }
    });
    return true;
  }

  /** Not while preparing: a spawned run whose readiness is still pending would
   *  be flagged and then refused by restartForMemory as a no-op. */
  private launchedWithoutMemory(e: PersistedEntry): boolean {
    return this.isRunning(e) && !this.terminalPreparing.has(e.id) && this.runsWithoutMemory.has(e.id);
  }

  /** A scheduled run in progress is excluded: restartForMemory would refuse it. */
  private startedWithoutMemory(e: PersistedEntry): boolean {
    return this.launchedWithoutMemory(e) && !this.activeScheduledRun(e.id);
  }

  /** The sessions toWire flags `startedWithoutMemory`, without building every
   *  session's wire form. Ordered like {@link list}. */
  listStartedWithoutMemory(): SessionEntry[] {
    const out: SessionEntry[] = [];
    for (const id of this.runsWithoutMemory) {
      const e = this.entries.get(id);
      if (e && !e.archived && this.startedWithoutMemory(e)) out.push(this.toWire(e));
    }
    out.sort((a, b) => b.lastUsedAt - a.lastUsedAt);
    return out;
  }

  private activeScheduledRun(id: string): boolean {
    const scheduled = this.scheduledLaunches.get(id);
    return !!scheduled && !scheduled.terminal;
  }

  private async setModeInner(
    id: string,
    mode: "terminal" | "chat",
    entry: PersistedEntry,
    wasRunning: boolean,
  ): Promise<void> {
    if (wasRunning && !(await this.stopAndAwait(id))) {
      // Teardown never landed. Leave `mode` untouched: the session is now
      // stopped in its original mode, which is exactly the post-session:stop
      // state, and the caller can retry.
      throw new SessionVerbError("TEARDOWN_TIMEOUT", `${TEARDOWN_TIMEOUT_ERROR}: ${id}`);
    }
    // Strictly between the stop and the start: both branch on entry.mode, so a
    // flip before the stop tears down the wrong runtime (orphaning a live PTY)
    // and a flip after the start would have started the wrong one.
    const previous = entry.mode;
    entry.mode = mode;
    this.changed();
    if (!wasRunning) return;
    try {
      await this.start(id); // never an initialPrompt — this is a restart
    } catch (err) {
      // A spawn that threw leaves no runtime, so an entry left describing the
      // target mode would contradict the ok:false the caller is about to get.
      entry.mode = previous;
      this.changed();
      // Tagged, not rethrown bare: the old runtime is already gone, so this is
      // one of the two refusals that leaves the session STOPPED. Untagged it
      // reads to the app as an ordinary refusal ("nothing changed"), which
      // would leave the user with a dead session and no reason to restart it.
      throw new SessionVerbError("RESTART_FAILED", `${RESTART_FAILED_ERROR}: ${id}: ${err}`);
    }
  }

  /** Stop the session and resolve once the runtime it was on is really gone.
   *  The completion signal differs per runtime: a PTY reports through its exit
   *  handler, a driver through the promise its dispose returns. */
  private stopAndAwait(id: string): Promise<boolean> {
    const timeoutMs = this.opts.teardownTimeoutMs ?? TEARDOWN_TIMEOUT_MS;
    const wasChat = this.entries.get(id)?.mode === "chat";
    const torndown = this.stop(id);
    if (!wasChat) {
      // Both signals, not just the exit. `taskkill /T` runs off the event loop
      // now, so the leader can die — and its exit be delivered — while the kill
      // is still walking the rest of the tree; back when the kill was
      // synchronous the exit could not be observed until the tree was gone.
      // `deleteManaged` sweeps the checkout directory the moment this resolves,
      // and one surviving grandchild is a Windows sharing violation.
      // Read before the await: the exit handler drops the session from the map.
      const treeKilled = this.tm.treeKilled(id);
      return this.awaitTerminalExit(id, timeoutMs).then(async (exited) => {
        await treeKilled;
        await torndown;
        return exited;
      });
    }
    // No chat bridge wired (or nothing to dispose): there is no later signal.
    if (!torndown) return Promise.resolve(true);
    return new Promise<boolean>((resolve, reject) => {
      const timer = setTimeout(() => resolve(false), timeoutMs);
      torndown.then(
        () => { clearTimeout(timer); resolve(true); },
        (err) => { clearTimeout(timer); reject(err); },
      );
    });
  }

  /**
   * Resolve once this session's PTY is really gone, or false if it hasn't gone
   * within `timeoutMs`.
   *
   * `TerminalManager.kill()` is fire-and-forget — it signals the process and
   * leaves removal to the exit handler, which lands on `noteExited()` some time
   * later along with the exit-driven teardown in agent-core (namer forget). A caller that starts another runtime on this slot must let
   * that teardown land first, or it arrives on the runtime that just started.
   *
   * The wait is bounded because a wedged PTY must not hang its caller forever;
   * false means the caller's own state is still whatever a plain stop() left.
   */
  awaitTerminalExit(id: string, timeoutMs: number): Promise<boolean> {
    // No live PTY: the exit that would resolve a waiter has already happened
    // (terminal-manager drops the session in the same handler that calls
    // noteExited), so there is nothing left to wait for.
    if (!this.tm.has(id)) return Promise.resolve(true);
    return new Promise<boolean>((resolve) => {
      let timer: ReturnType<typeof setTimeout> | undefined;
      const settle = (exited: boolean): void => {
        clearTimeout(timer);
        const waiters = this.terminalExitWaiters.get(id);
        if (waiters) {
          waiters.delete(settle);
          if (waiters.size === 0) this.terminalExitWaiters.delete(id);
        }
        resolve(exited);
      };
      let waiters = this.terminalExitWaiters.get(id);
      if (!waiters) {
        waiters = new Set();
        this.terminalExitWaiters.set(id, waiters);
      }
      waiters.add(settle);
      timer = setTimeout(() => settle(false), timeoutMs);
    });
  }

  /** Called when the underlying PTY exits (regardless of stop() vs crash). */
  noteExited(id: string, runId?: string): void {
    this.observeScheduledSession(id, runId, "interrupted", "Agent session exited before its turn completed");
    // A same-slot spawn reports the old exit after replacement preparation.
    if (runId === undefined || this.terminalRunIds.get(id) === runId) {
      this.releaseTerminalPreparation(id);
    }
    const waiters = this.terminalExitWaiters.get(id);
    if (waiters) {
      // Drop the set before firing so a waiter's own cleanup can't mutate what
      // we're iterating, and a re-registration lands in a fresh set.
      this.terminalExitWaiters.delete(id);
      for (const settle of waiters) settle(true);
    }
    if (!this.entries.has(id)) return;
    this.changed();
  }

  /**
   * Recover a resume the agent refused. An agent can report a session id before
   * any conversation exists behind it, and the next launch's resume then exits
   * at once. The CLI's own refusal (the spec's `isResumeRefusal`) is a positive
   * verdict, unlike a missing transcript file, which the resume tests pin as
   * inconclusive — so only it releases the id, and the session starts a fresh
   * conversation in place.
   *
   * One attempt per launch: the retry launches fresh, registers no resume, and
   * so cannot loop. An exit the user asked for, or one outside the startup
   * window, is never taken for a refusal.
   */
  noteResumeOutcome(id: string, runId: string | undefined, readOutputTail: (() => string) | undefined): void {
    const launch = this.resumeLaunches.get(id);
    if (!launch || launch.runId !== runId) return;
    this.resumeLaunches.delete(id);
    const entry = this.entries.get(id);
    if (!entry || !readOutputTail || this.stopping.has(id) || this.deleting.has(id) || this.closed) return;
    if (Date.now() - launch.at > RESUME_REFUSAL_WINDOW_MS) return;
    const tool = this.resumeToolFor(entry);
    const isRefusal = tool ? (this.opts.agentRuntime ?? agentRuntime).get(tool)?.isResumeRefusal : undefined;
    if (!isRefusal?.(stripAnsi(readOutputTail()))) return;
    log.warn(`session ${id}: ${entry.tool ?? "agent"} has no conversation ${entry.agentSessionId}; starting a fresh one`);
    entry.agentSessionId = undefined;
    entry.agentTranscriptPath = undefined;
    this.resumableCache.delete(id);
    this.changed();
    // Deferred past the rest of the exit's synchronous teardown, which a
    // same-tick start would race. The id is already released, so a skipped
    // start must say so or the session is stranded with nothing saying why.
    void Promise.resolve().then(() => {
      if (this.closed || this.entries.get(id) !== entry || this.tm.has(id)) {
        log.warn(`session ${id}: not restarting after a refused resume`);
        return;
      }
      return this.start(id);
    }).catch((error) => log.warn(`session ${id}: fresh start after a refused resume failed: ${error}`));
  }

  onChange(fn: () => void): () => void {
    this.observers.add(fn);
    return () => { this.observers.delete(fn); };
  }

  flushNow(): void {
    // Either timer being armed, or a fired timer's write still queued on the
    // lock, means a write is pending. Disarm both (a stray
    // timer must not outlive teardown and keep the event loop alive) and do a
    // single final write so the last activity bump survives. The activity
    // timer's wire emit is intentionally dropped — peers re-read persisted
    // lastUsedAt on reconnect.
    //
    // Stays synchronous and off withSessionsFile: teardownServices calls this
    // without awaiting it, so the write has to land on this tick or the last
    // bump is lost on every clean shutdown. Safe without the lock only because
    // the publish itself never suspends — nothing can be half-done to interleave
    // with.
    const dirty = this.flushTimer !== null || this.activityEmitTimer !== null || this.flushQueued;
    if (this.flushTimer) {
      clearTimeout(this.flushTimer);
      this.flushTimer = null;
    }
    if (this.activityEmitTimer) {
      clearTimeout(this.activityEmitTimer);
      this.activityEmitTimer = null;
    }
    if (dirty) this.flush();
  }

  /** Transaction commit for an isolated creation. Unlike flushNow(), this never
   * swallows an I/O error and it writes even when no debounce timer was armed. */
  private async flushNowOrThrow(): Promise<void> {
    if (this.flushTimer) {
      clearTimeout(this.flushTimer);
      this.flushTimer = null;
    }
    if (this.activityEmitTimer) {
      clearTimeout(this.activityEmitTimer);
      this.activityEmitTimer = null;
    }
    await withSessionsFile(this.path, async () => {
      writePersistedAtomic(this.path, Array.from(this.entries.values()));
    });
  }

  /** Absolute paths, and relative paths that escape the checkout, would make a
   * session advertised as isolated execute in the shared repository. */
  private assertSafeWorkingDir(checkoutPath: string, workingDir?: string): void {
    if (!workingDir) return;
    if (isAbsolute(workingDir)) {
      throw new WorktreeError("WORKTREE_WORKING_DIR_UNSAFE", "agent.workingDir must be relative to the session's worktree.");
    }
    const target = resolve(checkoutPath, workingDir);
    const rel = relative(checkoutPath, target);
    if (rel === ".." || rel.startsWith(`..${sep}`) || isAbsolute(rel)) {
      throw new WorktreeError("WORKTREE_WORKING_DIR_UNSAFE", "agent.workingDir escapes the session's worktree.");
    }
  }

  // --- internals ---

  // `agentTranscriptPath` is deliberately withheld: it's a local filesystem path
  // no client consumes. `agentSessionId` IS carried — the app gates chat
  // transcript hydration on it (see the app's hydrateAttachedChatIfNeeded), so
  // withholding it leaves a session started on another device rendering empty.
  private toWire(e: PersistedEntry): SessionEntry {
    const memberCount = this.countMembersForCheckout(e.checkoutId);
    const forkSupported = !e.command && !!(this.opts.agentRuntime ?? agentRuntime).get(this.agentNameOf(e));
    return {
      id: e.id,
      name: e.name,
      createdAt: e.createdAt,
      lastUsedAt: e.lastUsedAt,
      lastUserAt: e.lastUserAt,
      archived: e.archived,
      running: this.isRunning(e),
      deleting: this.deleting.has(e.id),
      ...(e.role ? { role: e.role } : {}),
      ...(e.leadTaskId ? { leadTaskId: e.leadTaskId } : {}),
      ...(e.leadHandedOver ? { leadHandedOver: true as const } : {}),
      ...(this.startedWithoutMemory(e) ? { startedWithoutMemory: true } : {}),
      tool: e.tool,
      command: e.command,
      forkSupported,
      handoffSupported: forkSupported,
      ...(forkSupported ? { agentKey: this.agentNameOf(e) } : {}),
      forkedFromSessionId: e.forkedFromSessionId,
      args: e.args,
      mode: e.mode,
      approvalPolicy: e.approvalPolicy,
      agentSessionResumable: this.agentSessionResumable(e),
      // Read from the owning core's reduction (work-status.ts), never folded
      // here: one per-session reduction, not two that can disagree. Undefined
      // for a session that isn't running — the reduction only files a status for
      // live sessions — which reaches the app as "the bridge didn't say", and is
      // right: a mode flip does not restart a stopped session, so there is
      // nothing to warn about.
      workStatus: this.opts.sessionWorkStatusFor?.(e.id),
      agentSessionId: e.agentSessionId,
      checkoutId: e.checkoutId,
      checkoutKind: e.checkoutKind,
      checkoutBranch: e.checkoutBranch,
      checkoutState: e.checkoutState,
      sharedWorkspace: memberCount > 1 || this.scheduleOwnedCheckouts.has(e.checkoutId),
      // Floored at 1: `main` counts no members, and the wire schema requires a
      // positive integer.
      workspaceMemberCount: Math.max(memberCount, 1),
      setup: this.setupWire(e.id),
    };
  }

  /** The wire view of a session's `worktree.setup` run, absent for a session
   *  that has none. `pendingStart` is derived rather than carried: the queue
   *  itself lives in memory here, and the entry only reports that it exists. */
  private setupWire(sessionId: string): SessionEntry["setup"] {
    const setup = this.setups.get(sessionId);
    if (!setup) return undefined;
    return {
      state: setup.state,
      stepIndex: setup.stepIndex,
      stepCount: setup.stepCount,
      stepName: setup.stepName,
      stepNames: setup.stepNames,
      terminalId: setup.terminalId,
      exitCode: setup.exitCode,
      message: setup.message,
      pendingStart: setup.pendingStart !== undefined,
      startedAt: setup.startedAt,
      finishedAt: setup.finishedAt,
    };
  }

  /** Whether this slot's runtime is live — a PTY for terminal mode, the driver
   *  bookkeeping for chat, since a chat session has no PTY to ask. A PTY that
   *  has been asked to leave is already on its way out: see `stopping`. */
  private isRunning(e: PersistedEntry): boolean {
    return e.mode === "chat"
      ? this.runningChat.has(e.id)
      : this.tm.has(e.id) && !this.stopping.has(e.id);
  }

  /** Ask this session's PTY to exit, then sweep it. Every per-session teardown
   *  goes through here so the budget is stated once, and so the row stops
   *  claiming to be running the moment the ask goes out. */
  private stopTerminal(id: string): void {
    this.releaseTerminalPreparation(id);
    this.tm.kill(id, AGENT_GRACE_MS);
    // Read here and nowhere later: the exit handler drops the session from the
    // manager's map, so an `await` between these two lines would hand back the
    // already-resolved placeholder and make every tree wait vacuous.
    const settled = this.tm.treeKilled(id);
    this.stopping.set(id, settled);
    const clear = (): void => {
      if (this.stopping.get(id) !== settled) return;
      this.stopping.delete(id);
      // Nothing else emits when a tree finally goes, and the row has been
      // reporting this teardown since the ask.
      if (this.entries.has(id)) this.notifyObservers();
    };
    void settled.then(clear, clear);
  }

  /**
   * The tool whose resume argv a start() of this entry would actually use, or
   * undefined when this entry never resumes. Mirrors start()'s three branches:
   * a per-session tool resumes, a custom command line never does (the user owns
   * the whole line), and the antgrid.yaml default spec only gets resume wiring
   * for the agents whose augmenter needs it.
   */
  private resumeToolFor(e: PersistedEntry): string | undefined {
    if (e.tool) return e.tool;
    if (e.command) return undefined;
    const name = this.agentSpec.name;
    return (this.opts.agentRuntime ?? agentRuntime).get(name)?.augmentsDefaultSpec ? name : undefined;
  }

  /**
   * Whether this session's agent-native conversation could still be resumed —
   * the ONLY question this answers. Chat capability is deliberately excluded so
   * "this agent has no chat driver" and "this conversation is gone" reach the
   * app as two separable facts; see the field's comment in protocol.ts.
   *
   * An unset agentSessionId is true: nothing has been captured yet, so nothing
   * can be lost. The resume-argv clause is unreachable today (every chat-capable
   * agent resumes) and is kept as a fail-closed assertion for the first driver
   * added to an agent that cannot resume by id.
   */
  private agentSessionResumable(e: PersistedEntry): boolean {
    const tool = this.resumeToolFor(e);
    if (!tool || !(this.opts.agentRuntime ?? agentRuntime).get(tool)?.conversations?.[e.mode]?.includes("resume")) return false;
    if (e.agentSessionId === undefined) return true;
    const cached = this.resumableCache.get(e.id);
    if (cached && cached.agentSessionId === e.agentSessionId) return cached.resumable;
    const resumable = sessionResumable({
      tool,
      agentSessionId: e.agentSessionId,
      agentTranscriptPath: e.agentTranscriptPath,
      adapterOptions: this.opts.adapterOptions,
    }, (this.opts.agentRuntime ?? agentRuntime).get);
    // A missing transcript is not yet an answer: claude names the file at
    // SessionStart before writing it, and its per-turn re-reports carry the same
    // id and path, so setAgentSession never clears a `false` cached that early.
    if (resumable || !e.agentTranscriptPath) {
      this.resumableCache.set(e.id, { agentSessionId: e.agentSessionId, resumable });
    }
    return resumable;
  }

  /** `"<source> fork"`, numbered on collision the way [nextDefaultName] numbers
   *  slots. The suffix is stripped from the source first, so a fork of a fork
   *  reads "Auth fork 2" rather than "Auth fork fork". */
  private forkName(sourceName: string): string {
    const base = sourceName.replace(/ fork(?: \d+)?$/, "").trim() || sourceName;
    const taken = new Set(Array.from(this.entries.values(), (e) => e.name));
    let candidate = `${base} fork`;
    // Terminates: every miss consumes one of the finitely many taken names.
    for (let n = 2; taken.has(candidate); n++) candidate = `${base} fork ${n}`;
    return candidate;
  }

  private nextDefaultName(): string {
    let max = 0;
    for (const e of this.entries.values()) {
      const m = /^Session (\d+)$/.exec(e.name);
      if (m) {
        const n = parseInt(m[1], 10);
        if (n > max) max = n;
      }
    }
    return `Session ${max + 1}`;
  }

  private changed(): void {
    this.scheduleFlush();
    this.notifyObservers();
  }

  private notifyObservers(): void {
    for (const fn of this.observers) {
      try { fn(); } catch { /* ignore */ }
    }
  }

  /** Leading-coalesce the activity emit: the first touch in a window arms a
   *  timer that fires one session:updated (and one persist); touches during
   *  the window ride it. */
  private scheduleActivityEmit(): void {
    if (this.activityEmitTimer) return;
    this.activityEmitTimer = setTimeout(() => {
      this.activityEmitTimer = null;
      this.scheduleFlush();
      this.notifyObservers();
    }, ACTIVITY_EMIT_DEBOUNCE_MS);
  }

  private load(): void {
    let raw: string | null = null;
    let readable = true;
    try {
      if (existsSync(this.path)) raw = readFileSync(this.path, "utf8");
    } catch (err) {
      log.warn("sessions.json unreadable, treating as empty: %s", err);
      readable = false;
    }
    const parsed = parsePersistedDetailed(raw);
    this.loadedCompletely = readable && parsed.complete;
    for (const e of parsed.entries) this.entries.set(e.id, e);
  }

  private scheduleFlush(): void {
    if (this.flushTimer) return;
    this.flushTimer = setTimeout(() => {
      this.flushTimer = null;
      // Queued behind the awaited writers rather than firing into the middle of
      // one. Safe only because flush() snapshots `entries` when it RUNS, so a
      // queued flush publishes current state — never the set as of when it was
      // armed. flushNow() deliberately stays off the lock (see there).
      this.flushQueued = true;
      void withSessionsFile(this.path, async () => {
        this.flushQueued = false;
        this.flush();
      });
    }, FLUSH_DEBOUNCE_MS);
  }

  /** Must keep swallowing I/O errors — it runs from a timer nobody awaits, and
   *  its counterpart flushNowOrThrow is the one that reports them. Reads
   *  `entries` here rather than taking a snapshot at the call site: see
   *  scheduleFlush. */
  private flush(): void {
    try {
      writePersistedAtomic(this.path, Array.from(this.entries.values()));
    } catch (err) {
      log.error("failed to persist sessions.json: %s", err);
    }
  }
}
