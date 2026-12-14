// The Lead service: one per project. It owns the store, the outbox and the
// guards, and is the only door for Lead tool calls and app actions. Authority
// lives in `commands/*`; this file wires them to the store lock, the choke
// point and the recovery pass.

import { AsyncLocalStorage } from "node:async_hooks";
import { randomBytes, randomUUID } from "node:crypto";
import { existsSync } from "node:fs";
import { join } from "node:path";
import { z } from "zod";
import { AGENTS } from "antgrid-agents/builtins";
import { errorName } from "../line-key";
import { sanitizeProvenanceLabel } from "../session-bus/delivery";
import { logger } from "../logger";
import { createKeyedLock } from "../keyed-lock";
import { LEAD_SNAPSHOT_NAMESPACE } from "../safety/snapshot";
import { SnapshotLedger } from "../safety/snapshot-ledger";
import type { SessionLaunchSpec, DeleteSessionOptions } from "../session-manager";
import type { BusInjectOutcome, QueuedLine, SessionBusDeliveryQueue } from "../session-bus/delivery-queue";
import type { RemoveWorktreeArgs } from "../worktrees/worktree-manager";
import type { LeadCaller } from "./caller";
import { resolveLeadCaller } from "./caller";
import {
  ACTIVITY_PERSIST_MS,
  AUTO_CLOSE_CHECK_MS,
  LeadActionSchema,
  LeadRefusal,
  VIEW_LEASE_TTL_MS,
  defaultLeadGit,
  type ClosePreview,
  type DriverWorkerProfile,
  type LeadAction,
  type LeadAdvertSummary,
  type LeadClientInfo,
  type LeadGit,
  type LeadGuardContext,
  type LeadNotice,
  type LeadRowFields,
  type LeadServiceHost,
  type LeadStateWire,
  type LeadStoreState,
  type LeadToolResult,
  type WorkerPermissionInfo,
  type WorkerQuestionInfo,
  type WorkerTurnEndInfo,
} from "./contracts";
import { sweepHandlerData } from "./handler-sweep";
import { UNREADABLE_LEAD_ADVERT, leadAdvertSummary } from "./lead-advert";
import { ProofChildren, sweepVerifyCopies, type CommandRunner, type ProofDeps } from "./proof-runner";
import { createLeadOutbox } from "./outbox";
import { LeadRunawayGuard } from "./runaway";
import { StallTracker } from "./stall";
import { LeadStore, ring, type LeadStoreIo } from "./store";
import { LEAD_EVENT, renderLeadEvent, type LeadEventName } from "./templates";
import { buildLeadStateWire } from "./wire";
import {
  answerApproval,
  answerNeedsYou,
  onWorkerPermissionRequest,
  onWorkerRequestRetracted,
} from "./commands/approvals";
import {
  onWorkerQuestion,
  onWorkerQuestionAnsweredInSession,
  onWorkerQuestionRetracted,
  withdrawStoppedWorkerQuestions,
} from "./commands/questions";
import {
  addGoalAction,
  addToTask,
  autoCloseFinished,
  cancelTask,
  closePreview,
  closeTask,
  discardDraft,
  dropGoal,
  editDraft,
  getEvidenceAction,
  getTaskAction,
  hist,
  listBranches,
  moveTask,
  pauseTask,
  rebindMessage,
  renameTask,
  reopenGoal,
  resetStore,
  resumeTask,
  say,
  startTask,
  undoSafeguard,
  openNeedsYou,
  raiseNeedsYou,
  resolveNeedsYou,
  withdrawApprovals,
  type Actor,
  type Result,
} from "./commands/tasks";
import {
  closeLead,
  onLeadExited,
  onUserPromptToWorker,
  onWorkerExited,
  noteWorkerTurnEnding,
  onWorkerTurnEnd,
  openLead,
  pauseLead,
  profileFor,
  restartLead,
  resumeLead,
  returnToLead,
  setConcurrency,
  stepIn,
  stopAll,
  WORKER_FAILED_AFTER,
} from "./commands/workers";
import { recoverOperations, startFinalCheck } from "./commands/proof";
import { LEAD_TOOLS, unknownTool } from "./tools";

const log = logger.child({ component: "lead" });

// ---------------------------------------------------------------------------
// Dependencies
// ---------------------------------------------------------------------------

export interface LeadSessionRow extends LeadRowFields {
  archived?: boolean;
  tool?: string;
  name?: string;
  checkoutId?: string;
}

/** The slice of `SessionManager` the service drives; agent-core adapts the real one. */
export interface LeadSessionsPort {
  get(id: string): LeadSessionRow | undefined;
  list(): LeadSessionRow[];
  create(name: string, spec: SessionLaunchSpec): LeadSessionRow | Promise<LeadSessionRow>;
  start(id: string, initialPrompt?: string): void | Promise<void>;
  stop(id: string): void | Promise<void>;
  archive(id: string): void;
  delete(id: string, options?: DeleteSessionOptions): boolean | Promise<boolean>;
  isRunning(id: string): boolean;
  isLiveRun(id: string, runId: string): boolean;
}

export interface LeadWorktreesPort {
  recordFor(
    projectId: string,
    checkoutId: string,
  ): Promise<{ path: string; branch: string | null; leadOwnerTaskId?: string } | undefined>;
  remove(args: RemoveWorktreeArgs): Promise<void>;
  /** Serializes worktree mutations of one project. Not re-entrant. A port without it runs the work directly. */
  withProjectLock?<T>(projectId: string, fn: () => Promise<T>): Promise<T>;
}

export type LeadToolStatus = "ok" | "unknown" | "not_capable";

export interface LeadServiceDeps {
  projectId: string;
  projectPath: string;
  abDir: string;
  sessions: LeadSessionsPort;
  worktrees: LeadWorktreesPort;
  delivery: { busDeliverable(sessionId: string): boolean };
  inject(line: QueuedLine): BusInjectOutcome;
  /** Answers a worker's open permission prompt with one of its own options. */
  answerPermission(sessionId: string, permissionId: string, optionId: string): void;
  /** Answers a worker's open question; a list for a multi-select. */
  answerQuestion(sessionId: string, questionId: string, answer: string | string[]): void;
  reportError?(err: unknown, context: string): void;
  onStoreLoaded?(): void;
  git?: LeadGit;
  now?: () => number;
  autoCloseIntervalMs?: number;
  leadToolStatus?(tool: string): LeadToolStatus;
  workerToolAvailable?(tool: string): boolean;
  /** The two checks above are synchronous, so whatever they read (which tools are installed) is refreshed here, before each call into the service and at boot. */
  refreshToolAvailability?(): Promise<void>;
  gatedChatMode?(tool: string | undefined, modeId: string): boolean;
  workerLaunchMode?(sessionId: string): string | undefined;
  ledger?: SnapshotLedger;
  storeIo?: Partial<LeadStoreIo>;
  /** Test seams for the proof runner and the merge's index.lock wait. */
  proofRun?: CommandRunner;
  proofTimeoutMs?: number;
  gitBash?: () => string | null;
  sleep?: (ms: number) => Promise<void>;
  /** Test seam for the one-time removal of what the retired Handler left behind. */
  sweepHandlerData?: typeof sweepHandlerData;
}

type ResolvedDeps = LeadServiceDeps & {
  reportError(err: unknown, context: string): void;
  leadToolStatus(tool: string): LeadToolStatus;
};

/** What the commands see of the service. */
export interface LeadCtx {
  readonly projectId: string;
  readonly projectPath: string;
  readonly deps: ResolvedDeps;
  readonly git: LeadGit;
  readonly now: () => number;
  readonly runaway: LeadRunawayGuard;
  readonly ledger: SnapshotLedger;
  readonly stall: StallTracker;
  readonly proof: ProofDeps;
  readonly sleep?: (ms: number) => Promise<void>;
  readonly outbox: SessionBusDeliveryQueue;
  readonly approvedLines: Set<string>;
  readonly reports: Map<string, string[]>;
  readonly bridgeStopped: Set<string>;
  readonly promptOptions: Map<string, WorkerPermissionInfo["options"]>;
  /** `${sessionId}\0${questionId}` of a question answered in the agent's own session whose card is not yet resolved; it makes a card answer arriving meanwhile lose. */
  readonly answeredInSession: Set<string>;
  /** The driver run each open question row was asked in, by row id. Drivers number their questions from zero again on every start, so the ids alone cannot tell a new question from a stale card. */
  readonly questionRuns: Map<string, string>;
  /** Per worker, the `at` of each failed turn end that could raise the failed-agent card and is not yet decided. */
  readonly failingTurnEnds: Map<string, number[]>;
  readonly noProofSeen: Map<string, string>;
  readonly stallGoalCount: Map<string, number>;
  read(): LeadStoreState;
  mutate<T>(fn: (draft: LeadStoreState) => T, opts?: { durable?: boolean; silent?: boolean }): Promise<T>;
  event(name: LeadEventName, args?: Record<string, string | number>): void;
  eventLine(line: string): void;
  queueLead(kind: "lead-report" | "lead-event", text: string): void;
  queueUser(messageId: string, text: string): void;
  notice(n: LeadNotice): void;
  shuttingDown(): boolean;
  resetStore(): Promise<void>;
}

export function staticLeadToolStatus(tool: string): LeadToolStatus {
  const spec = (AGENTS as Record<string, { lead?: { capable?: boolean } } | undefined>)[tool];
  if (!spec) return "unknown";
  return spec.lead?.capable === true ? "ok" : "not_capable";
}

function flattenZodError(error: z.ZodError): string {
  return error.issues
    .map((issue) => {
      const field = issue.path.join(".");
      return field ? `${field}: ${issue.message}` : issue.message;
    })
    .join("; ");
}

const lockWait = new AsyncLocalStorage<{ ms: number }>();

// ---------------------------------------------------------------------------
// Service
// ---------------------------------------------------------------------------

export class LeadService implements LeadServiceHost {
  readonly projectId: string;
  private readonly deps: ResolvedDeps;
  private readonly store: LeadStore;
  private readonly withLock = createKeyedLock();
  private readonly listeners = new Set<() => void>();
  private readonly noticeListeners = new Set<(n: LeadNotice) => void>();
  private readonly secrets = new Map<string, { secret: string; runId: string }>();
  private readonly leases = new Map<string, { until: number; local: boolean }>();
  /** Per worker: one busy worker must not hide another's activity inside its own window. */
  private readonly activityPersistedAt = new Map<string, number>();
  private lastWriteFailing = false;
  private shutdown = false;
  private disposed = false;
  private started = false;
  private afterLoaded = false;
  /** Settles when the start-up pass has finished; tool calls and requests wait on it so recovery never races them. */
  private ready: Promise<void> = Promise.resolve();
  /** The one-shot Handler data sweep; separate from `ready` so it never delays a call. */
  sweeping: Promise<void> = Promise.resolve();
  private timer: ReturnType<typeof setInterval> | null = null;
  private ioRetryTimer: ReturnType<typeof setInterval> | null = null;
  private readonly ctx: LeadCtx;
  /** Final checks recovery found to be unfinished; claimed once start-up has cleared stale claims. */
  private pendingFinalChecks: string[] = [];

  constructor(deps: LeadServiceDeps) {
    this.projectId = deps.projectId;
    this.deps = {
      ...deps,
      reportError:
        deps.reportError ??
        ((err, context) => log.error({ context, errorName: errorName(err) }, "lead_unexpected")),
      leadToolStatus: deps.leadToolStatus ?? staticLeadToolStatus,
    };
    const now = deps.now ?? Date.now;
    this.store = new LeadStore(deps.abDir, deps.projectId, deps.storeIo);
    const ledger =
      deps.ledger ??
      new SnapshotLedger({ abDir: deps.abDir, projectId: deps.projectId, namespace: LEAD_SNAPSHOT_NAMESPACE, now });

    const reports = new Map<string, string[]>();
    const outbox = createLeadOutbox({
      abDir: deps.abDir,
      projectId: deps.projectId,
      canDeliver: (id) => this.canDeliver(id),
      inject: (line) => deps.inject(line),
      leadSessionId: () => this.currentLeadId(),
      onWorkerDrop: (line) => {
        const w = this.store.state().workers.find((x) => x.sessionId === line.sessionId);
        const task = w ? this.store.state().tasks.find((t) => t.id === w.taskId) : undefined;
        if (task) this.ctx.event("could_not_deliver", { t: task.title });
      },
      now,
    });

    const git = deps.git ?? defaultLeadGit;
    this.ctx = {
      projectId: deps.projectId,
      projectPath: deps.projectPath,
      deps: this.deps,
      git,
      now,
      proof: {
        abDir: deps.abDir,
        projectId: deps.projectId,
        repoPath: deps.projectPath,
        git,
        now,
        newId: randomUUID,
        children: new ProofChildren(),
        withProjectLock: (fn) => (deps.worktrees.withProjectLock ? deps.worktrees.withProjectLock(deps.projectId, fn) : fn()),
        ...(deps.proofRun ? { run: deps.proofRun } : {}),
        ...(deps.proofTimeoutMs !== undefined ? { timeoutMs: deps.proofTimeoutMs } : {}),
        ...(deps.gitBash ? { gitBash: deps.gitBash } : {}),
      },
      ...(deps.sleep ? { sleep: deps.sleep } : {}),
      runaway: new LeadRunawayGuard(undefined, now),
      ledger,
      stall: new StallTracker(),
      outbox,
      approvedLines: new Set(),
      reports,
      bridgeStopped: new Set(),
      promptOptions: new Map(),
      answeredInSession: new Set(),
      questionRuns: new Map(),
      failingTurnEnds: new Map(),
      noProofSeen: new Map(),
      stallGoalCount: new Map(),
      read: () => this.store.state(),
      mutate: (fn, opts) => this.mutate(fn, opts),
      event: (name, args = {}) => this.ctx.eventLine(LEAD_EVENT[name](args)),
      eventLine: (line) => this.ctx.queueLead("lead-event", renderLeadEvent([line])),
      queueLead: (kind, text) => {
        const id = this.currentLeadId();
        if (!id || this.store.unreadable || this.disposed) return;
        const r = this.ctx.outbox.queue({ id: crypto.randomUUID(), sessionId: id, kind, text });
        if (!r.ok) log.warn({ kind, code: r.code }, "lead_queue_refused");
      },
      queueUser: (messageId, text) => {
        const id = this.currentLeadId();
        if (!id || this.disposed) return;
        const r = this.ctx.outbox.queue({ id: messageId, sessionId: id, kind: "lead-user", text });
        if (!r.ok) log.warn({ kind: "lead-user", code: r.code }, "lead_queue_refused");
      },
      notice: (n) => {
        for (const fn of this.noticeListeners) fn(n);
      },
      shuttingDown: () => this.shutdown,
      resetStore: () => this.resetStore(),
    };
  }

  // -- plumbing ------------------------------------------------------------

  private get nowMs(): number {
    return this.ctx.now();
  }

  private currentLeadId(): string | undefined {
    const lead = this.store.state().lead;
    return lead && lead.status !== "closed" ? lead.sessionId : undefined;
  }

  private notify(): void {
    for (const fn of [...this.listeners]) {
      try {
        fn();
      } catch (err) {
        this.deps.reportError(err, "lead:onChange");
      }
    }
  }

  private async mutate<T>(
    fn: (draft: LeadStoreState) => T,
    opts: { durable?: boolean; silent?: boolean } = {},
  ): Promise<T> {
    const asked = Date.now();
    const out = await this.withLock(this.projectId, async () => {
      // A late write from a service that has been torn down would land on top of
      // whatever a newer one has saved since.
      if (this.disposed) throw new LeadRefusal("INTERNAL", "The lead service was shut down.");
      const slot = lockWait.getStore();
      if (slot) slot.ms += Date.now() - asked;
      return this.store.mutate(fn, opts.durable ? { durable: true } : {});
    });
    const failing = this.store.writeFailing;
    if (!opts.silent || failing !== this.lastWriteFailing) this.notify();
    this.lastWriteFailing = failing;
    return out;
  }

  private canDeliver(id: string): boolean {
    if (this.store.unreadable) return false;
    if (!this.deps.delivery.busDeliverable(id)) return false;
    const state = this.store.state();
    if (state.lead && id === state.lead.sessionId) return state.lead.status !== "closed";
    const worker = state.workers.find((w) => w.sessionId === id);
    if (!worker) return true;
    if (state.lead?.status !== "running") return false;
    const task = state.tasks.find((t) => t.id === worker.taskId);
    if (!task || task.state !== "working" || task.hold) return false;
    // Lines queued before a second failure wait here; the retry answer drains them.
    if (openNeedsYou(state, (n) => n.kind === "worker_failed" && n.workerId === id)) return false;
    // The turn end is delivered as work status before its card can be decided
    // (that waits on git), so a failure that would reach the card holds lines already.
    const undecided = this.ctx.failingTurnEnds.get(id)?.length ?? 0;
    if (undecided > 0 && (worker.failedTurns?.count ?? 0) + undecided >= WORKER_FAILED_AFTER) return false;
    return worker.inControl === undefined;
  }

  // -- LeadServiceApi ------------------------------------------------------

  state(): LeadStoreState {
    return this.store.state();
  }

  wire(): LeadStateWire {
    const now = this.nowMs;
    const quiet = [...this.leases.values()].some((l) => l.local && l.until > now);
    return buildLeadStateWire({
      state: this.store.state(),
      projectId: this.projectId,
      now,
      storeUnreadable: this.shownUnreadable(),
      storeWriteFailing: this.store.writeFailing,
      quiet,
      running: (id) => this.deps.sessions.isRunning(id),
    });
  }

  onChange(fn: () => void): () => void {
    this.listeners.add(fn);
    return () => this.listeners.delete(fn);
  }

  onNotice(fn: (n: LeadNotice) => void): () => void {
    this.noticeListeners.add(fn);
    return () => this.noticeListeners.delete(fn);
  }

  mintToolSecret(leadSessionId: string, runId: string): string {
    const secret = randomBytes(32).toString("base64url");
    this.secrets.set(leadSessionId, { secret, runId });
    return secret;
  }

  toolSecret(leadSessionId: string): { secret: string; runId: string } | undefined {
    return this.secrets.get(leadSessionId);
  }

  async tool(caller: { terminalId?: string; secret?: string }, name: unknown, rawArgs: unknown): Promise<LeadToolResult> {
    const started = Date.now();
    const slot = { ms: 0 };
    const toolName = typeof name === "string" ? name : "?";
    let outcome: LeadToolResult;
    try {
      await this.settle();
      outcome = await lockWait.run(slot, async () => {
        this.resolveCaller(caller);
        const tool = typeof name === "string" ? LEAD_TOOLS.get(name) : undefined;
        if (!tool) throw unknownTool(name);
        if (this.store.unreadable) {
          throw new LeadRefusal("LEAD_STORE_UNREADABLE", "The lead's data could not be read. The user must reset it.");
        }
        const parsed = tool.schema.safeParse(rawArgs ?? {});
        if (!parsed.success) throw new LeadRefusal("INVALID_ARGUMENT", flattenZodError(parsed.error));
        const result = await tool.run(this.ctx, parsed.data);
        return { ok: true as const, result: { ...result } };
      });
    } catch (err) {
      outcome = this.refusalResult(err, `lead:${toolName}`);
    }
    log.info(
      {
        tool: toolName,
        ok: outcome.ok,
        ...(outcome.ok ? {} : { code: outcome.error.code }),
        ms: Date.now() - started,
        lockWaitMs: slot.ms,
      },
      "lead_tool",
    );
    return outcome;
  }

  private resolveCaller(caller: { terminalId?: string; secret?: string }): LeadCaller {
    return resolveLeadCaller(
      {
        projectId: this.projectId,
        session: (id) => this.deps.sessions.get(id),
        isLiveRun: (id, runId) => this.deps.sessions.isLiveRun(id, runId),
        leadSessionId: () => this.currentLeadId(),
        toolSecret: (id) => this.secrets.get(id),
      },
      caller.terminalId,
      caller.secret,
    );
  }

  private refusalResult(err: unknown, context: string): LeadToolResult {
    if (err instanceof LeadRefusal) {
      return { ok: false, error: { code: err.code, message: err.message, ...(err.detail ? { detail: err.detail } : {}) } };
    }
    this.deps.reportError(err, context);
    return { ok: false, error: { code: "INTERNAL", message: "Something went wrong inside Antgrid. Try again." } };
  }

  async request(action: LeadAction, client: LeadClientInfo): Promise<Record<string, unknown>> {
    const started = Date.now();
    const slot = { ms: 0 };
    const parsed = LeadActionSchema.safeParse(action);
    if (!parsed.success) throw new LeadRefusal("INVALID_ARGUMENT", flattenZodError(parsed.error));
    const a = parsed.data;
    try {
      if (a.kind !== "reset_store") await this.settle();
      const out = await lockWait.run(slot, async () => {
        if (this.store.unreadable && a.kind !== "reset_store") {
          throw new LeadRefusal("LEAD_STORE_UNREADABLE", "The lead's data could not be read. The user must reset it.");
        }
        return this.dispatch(a, client);
      });
      log.info({ action: a.kind, ok: true, ms: Date.now() - started, lockWaitMs: slot.ms }, "lead_request");
      return out;
    } catch (err) {
      const code = err instanceof LeadRefusal ? err.code : "INTERNAL";
      log.info({ action: a.kind, ok: false, code, ms: Date.now() - started, lockWaitMs: slot.ms }, "lead_request");
      if (err instanceof LeadRefusal) throw err;
      this.deps.reportError(err, `lead:request:${a.kind}`);
      throw new LeadRefusal("INTERNAL", "Something went wrong inside Antgrid. Try again.");
    }
  }

  private async dispatch(a: LeadAction, client: LeadClientInfo): Promise<Result> {
    const c = this.ctx;
    const u: Actor = "user";
    switch (a.kind) {
      case "open": return openLead(c, u, a);
      case "close": return closeLead(c, u);
      case "pause_lead": return pauseLead(c, u);
      case "resume_lead": return resumeLead(c, u);
      case "stop_all": return stopAll(c, u);
      case "restart_lead": return restartLead(c, u);
      case "set_concurrency": return setConcurrency(c, u, a);
      case "say": return say(c, u, a);
      case "rebind_message": return rebindMessage(c, u, a);
      case "start_task": return startTask(c, u, a);
      case "discard_draft": return discardDraft(c, u, a);
      case "edit_draft": return editDraft(c, u, a);
      case "add_goal": return addGoalAction(c, u, a);
      case "add_to_task": return addToTask(c, u, a);
      case "rename_task": return renameTask(c, u, a.taskId, a.title);
      case "move_up": return this.moveUp(a.taskId);
      case "pause_task": return pauseTask(c, u, a.taskId);
      case "resume_task": return resumeTask(c, u, a.taskId);
      case "cancel_task": return cancelTask(c, u, a);
      case "close_task": return closeTask(c, u, a);
      case "close_preview": return { ...(await closePreview(c, a.taskId)) };
      case "reopen_goal": return reopenGoal(c, u, a);
      case "answer_approval": return answerApproval(c, u, a);
      case "answer_needs_you": return answerNeedsYou(c, u, a);
      case "drop_goal": return dropGoal(c, u, a.goalId);
      case "step_in": return stepIn(c, u, client, a);
      case "return_to_lead": return returnToLead(c, u, a);
      case "list_branches": return listBranches(c);
      case "view": return this.view(a.visible, client);
      case "get_task": return getTaskAction(c, a);
      case "get_evidence": return getEvidenceAction(c, a);
      case "undo_safeguard": return undoSafeguard(c, u, a);
      case "reset_store": return resetStore(c, u);
    }
  }

  private async moveUp(taskId: string): Promise<Result> {
    const open = this.store.state().tasks.filter((t) => t.closedAt === undefined).sort((a, b) => a.order - b.order);
    const idx = open.findIndex((t) => t.id === taskId);
    if (idx < 0) throw new LeadRefusal("UNKNOWN_TASK", `There is no task ${taskId}.`);
    return moveTask(this.ctx, "user", taskId, idx === 0 ? open[0]!.id : open[idx - 1]!.id);
  }

  /** In memory only: a lease refresh must never write or push. */
  private view(visible: boolean, client: LeadClientInfo): Result {
    if (visible) this.leases.set(client.clientId, { until: this.nowMs + VIEW_LEASE_TTL_MS, local: client.local });
    else this.leases.delete(client.clientId);
    return {};
  }

  // -- worker and lead events ---------------------------------------------

  onWorkerTurnEnding(sessionId: string, info: Omit<WorkerTurnEndInfo, "reportTail">): void {
    if (this.store.unreadable || this.shutdown) return;
    noteWorkerTurnEnding(this.ctx, sessionId, info);
  }

  onWorkerTurnEnd(sessionId: string, info: WorkerTurnEndInfo): void {
    onWorkerTurnEnd(this.ctx, sessionId, info);
  }

  /** Updates memory only. It is persisted at a turn end, or at most once per
   *  ACTIVITY_PERSIST_MS, and never pushes a state frame by itself. */
  onWorkerItem(sessionId: string, at: number): void {
    if (this.shutdown || this.store.unreadable) return;
    const last = this.activityPersistedAt.get(sessionId);
    if (last !== undefined && at - last < ACTIVITY_PERSIST_MS) return;
    const w = this.store.state().workers.find((x) => x.sessionId === sessionId);
    if (!w) return;
    this.activityPersistedAt.set(sessionId, at);
    void this.mutate(
      (d) => {
        const t = d.tasks.find((x) => x.id === w.taskId);
        // Two workers share a task, so a late report from one must not move the clock back.
        if (t) t.lastActivityAt = Math.max(t.lastActivityAt ?? 0, at);
      },
      { silent: true },
    ).catch((err) => this.deps.reportError(err, "lead:onWorkerItem"));
  }

  onWorkerPermissionRequest(sessionId: string, req: WorkerPermissionInfo): "auto_allowed" | "held" {
    if (this.store.unreadable) return "held";
    return onWorkerPermissionRequest(this.ctx, sessionId, req);
  }

  onWorkerRequestRetracted(sessionId: string, permissionId: string): void {
    if (this.store.unreadable) return;
    onWorkerRequestRetracted(this.ctx, sessionId, permissionId);
  }

  // Shutdown disposes every driver, and each retracts its open questions as it
  // goes; those are not the agent's choice, and the next start withdraws them
  // itself with the real reason.
  onWorkerQuestion(sessionId: string, info: WorkerQuestionInfo): void {
    if (this.store.unreadable || this.shutdown) return;
    onWorkerQuestion(this.ctx, sessionId, info);
  }

  onWorkerQuestionRetracted(sessionId: string, questionId: string): void {
    if (this.store.unreadable || this.shutdown) return;
    onWorkerQuestionRetracted(this.ctx, sessionId, questionId);
  }

  onWorkerStopped(sessionId: string): void {
    if (this.store.unreadable || this.shutdown) return;
    void withdrawStoppedWorkerQuestions(this.ctx, sessionId, "the agent was stopped").catch((err) =>
      this.deps.reportError(err, "lead:onWorkerStopped"),
    );
  }

  onWorkerQuestionAnsweredInSession(sessionId: string, questionId: string, answer: string | string[]): void {
    if (this.store.unreadable || this.shutdown) return;
    onWorkerQuestionAnsweredInSession(this.ctx, sessionId, questionId, answer);
  }

  onWorkerExited(sessionId: string, info: { exitCode: number | null; during?: string }): void {
    if (this.store.unreadable) return;
    onWorkerExited(this.ctx, sessionId, info);
  }

  onLeadExited(info: { exitCode: number | null }): void {
    if (this.store.unreadable) return;
    onLeadExited(this.ctx, info);
  }

  onUserPromptToWorker(sessionId: string, _text: string): void {
    if (this.store.unreadable || this.shutdown) return;
    onUserPromptToWorker(this.ctx, sessionId);
  }

  // -- queries -------------------------------------------------------------

  isLeadOwned(sessionId: string): boolean {
    const row = this.deps.sessions.get(sessionId);
    return row !== undefined && row.leadTaskId !== undefined;
  }

  isLeadSession(sessionId: string): boolean {
    const row = this.deps.sessions.get(sessionId);
    return row !== undefined && row.role !== undefined;
  }

  isCurrentLeadRow(sessionId: string): boolean {
    return this.currentLeadId() === sessionId;
  }

  keepsWarm(): boolean {
    const s = this.store.state();
    // Every slow operation holds a claim for its whole duration, so any claim
    // already covers a merge, a final check, a proof run and a close.
    return (
      s.tasks.some(
        (t) =>
          t.state === "working" ||
          t.busy !== undefined ||
          t.integration?.state === "running" ||
          t.goals.some((g) => g.proofRun !== undefined),
      ) ||
      s.workers.some((w) => !w.gone && this.deps.sessions.isRunning(w.sessionId)) ||
      this.ctx.proof.children.liveCount() > 0
    );
  }

  closePreview(taskId: string): Promise<ClosePreview> {
    return closePreview(this.ctx, taskId);
  }

  advert(): LeadAdvertSummary | undefined {
    if (this.shownUnreadable()) {
      return UNREADABLE_LEAD_ADVERT;
    }
    return leadAdvertSummary(this.store.state());
  }

  workerProfile(sessionId: string): DriverWorkerProfile | undefined {
    return this.store.state().workers.find((w) => w.sessionId === sessionId)?.profile;
  }

  guardContext(): LeadGuardContext {
    return {
      taskClosed: (taskId) => {
        if (this.store.unreadable) return undefined;
        const t = this.store.state().tasks.find((x) => x.id === taskId);
        return t ? t.closedAt !== undefined : undefined;
      },
      gatedChatMode: (tool, modeId) => this.deps.gatedChatMode?.(tool, modeId) ?? false,
      workerLaunchMode: (id) => this.deps.workerLaunchMode?.(id),
      permissionOptionKind: (sessionId, permissionId, optionId) => {
        const a = this.store
          .state()
          .approvals.find((x) => x.state === "open" && x.workerId === sessionId && x.permission?.permissionId === permissionId);
        return a ? this.ctx.promptOptions.get(a.id)?.find((o) => o.optionId === optionId)?.kind : undefined;
      },
    };
  }

  deliveryEdges(released: readonly string[], opened: readonly string[]): void {
    for (const id of opened) this.ctx.outbox.confirm(id);
    for (const id of released) this.ctx.outbox.drain(id);
  }

  drainOutbox(): void {
    if (!this.store.unreadable) this.ctx.outbox.drainAll();
  }

  // -- lifecycle -----------------------------------------------------------

  beginShutdown(): void {
    this.shutdown = true;
  }

  start(): Promise<void> {
    if (this.started) return this.ready;
    this.started = true;
    this.ready = this.boot().catch((err) => this.deps.reportError(err, "lead:start"));
    return this.ready;
  }

  private async boot(): Promise<void> {
    this.deps.onStoreLoaded?.();
    if (this.store.unreadable) {
      this.armIoRetry();
      return;
    }
    await this.afterLoad();
  }

  /** Everything that needs a readable store. Each step stands alone so one
   *  failure cannot leave the timer unarmed or the Lead row stopped. It runs
   *  once: at start-up, or after a reset or a recovered read. */
  private async afterLoad(): Promise<void> {
    if (this.afterLoaded || this.disposed) return;
    this.afterLoaded = true;
    const step = async (name: string, fn: () => void | Promise<void>): Promise<void> => {
      try {
        await fn();
      } catch (err) {
        this.deps.reportError(err, `lead:${name}`);
      }
    };
    await step("toolAvailability", () => this.deps.refreshToolAvailability?.());
    await step("checkLeadTool", () => this.checkLeadTool());
    await step("recover", () => this.recover());
    // Swept before any recovered check makes its own copy, or the sweep would remove it.
    await step("sweepVerifyCopies", () => sweepVerifyCopies(this.ctx.proof));
    // After recovery has cleared every stale claim, so these claims are the live ones.
    await step("finalChecks", async () => {
      const pending = this.pendingFinalChecks;
      this.pendingFinalChecks = [];
      for (const id of pending) await startFinalCheck(this.ctx, id);
    });
    await step("startLead", async () => {
      const lead = this.store.state().lead;
      // A paused Lead is a live session that only receives nothing, so it comes back too.
      if (lead && (lead.status === "running" || lead.status === "paused") && !this.deps.sessions.isRunning(lead.sessionId)) {
        await this.deps.sessions.start(lead.sessionId);
      }
    });
    const every = this.deps.autoCloseIntervalMs ?? AUTO_CLOSE_CHECK_MS;
    this.timer = setInterval(() => {
      if (this.shutdown || this.store.unreadable) return;
      void autoCloseFinished(this.ctx).catch((err) => this.deps.reportError(err, "lead:autoClose"));
    }, every);
    this.timer.unref?.();
    this.drainOutbox();
    // Off the `ready` chain: the sweep removes a machine-wide trash tree and spawns git per ref,
    // and no tool call or request should wait on that.
    this.sweeping = this.sweepHandlerLeftovers().catch((err) => this.deps.reportError(err, "lead:sweepHandlerData"));
  }

  /** Last, so recovery never waits on git. Runs outside the store lock because it spawns git; only the marker write takes it. */
  private async sweepHandlerLeftovers(): Promise<void> {
    if (this.disposed || this.store.unreadable || this.store.state().sweptHandlerDataAt !== undefined) return;
    // A linked worktree's `.git` is a file, so existence rather than directory-ness.
    const repoPath = existsSync(join(this.deps.projectPath, ".git")) ? this.deps.projectPath : undefined;
    const r = await (this.deps.sweepHandlerData ?? sweepHandlerData)(this.deps.abDir, this.projectId, repoPath, this.ctx.git);
    if (r.failed !== 0 || this.disposed || this.shutdown) return;
    const at = this.nowMs;
    await this.mutate((d) => {
      d.sweptHandlerDataAt = at;
    });
  }

  /** Waits out the start-up pass, and gives a store that failed to read only
   *  transiently another chance first. */
  private async settle(): Promise<void> {
    await this.refreshAvailability();
    await this.retryTransientLoad();
    await this.ready;
  }

  private async refreshAvailability(): Promise<void> {
    try {
      await this.deps.refreshToolAvailability?.();
    } catch (err) {
      this.deps.reportError(err, "lead:refreshToolAvailability");
    }
  }

  private async retryTransientLoad(): Promise<void> {
    if (this.store.unreadable?.reason !== "io" || !this.store.retryLoad()) return;
    if (this.ioRetryTimer) clearInterval(this.ioRetryTimer);
    this.ioRetryTimer = null;
    // The baseline taken at boot was of an empty store; without a fresh one the
    // real contents would read as new and ring all at once.
    this.deps.onStoreLoaded?.();
    this.notify();
    await this.afterLoad();
  }

  private armIoRetry(): void {
    if (this.ioRetryTimer) return;
    this.ioRetryTimer = setInterval(() => {
      void this.retryTransientLoad().catch((err) => this.deps.reportError(err, "lead:retryLoad"));
    }, 2000);
    this.ioRetryTimer.unref?.();
  }

  /** The Reset offer is only for a file that is damaged; a read that merely
   *  failed is retried instead, so a reset never discards an intact store. */
  private shownUnreadable(): boolean {
    const u = this.store.unreadable;
    return u !== null && u.reason !== "io";
  }

  private async resetStore(): Promise<void> {
    await this.withLock(this.projectId, async () => {
      const u = this.store.unreadable;
      if (!u || u.reason === "io") {
        throw new LeadRefusal("INVALID_ARGUMENT", "There is nothing to reset: the lead's data is readable.");
      }
      this.store.reset();
    });
    this.notify();
    await this.afterLoad();
  }

  private async checkLeadTool(): Promise<void> {
    const lead = this.store.state().lead;
    if (!lead || lead.status === "closed" || lead.status === "stopped") return;
    const status = this.deps.leadToolStatus(lead.tool);
    if (status === "ok") return;
    const reason = status === "unknown" ? "LEAD_VENDOR_UNKNOWN" : "LEAD_NOT_CAPABLE";
    await this.mutate((d) => {
      if (!d.lead) return;
      const at = this.nowMs;
      d.lead.status = "stopped";
      d.lead.stoppedAt = at;
      for (const t of d.tasks) {
        if (t.closedAt === undefined && t.state !== "draft" && t.state !== "done" && t.state !== "cancelled") {
          t.hold ??= { kind: "lead_stopped", since: at };
        }
      }
      raiseNeedsYou(d, at, { taskId: null, kind: "lead_stopped", detail: { reason } });
    });
  }

  /** In the order that keeps its claims honest: adopt, recover, clear claims,
   *  withdraw questions nobody can answer any more, resume, tidy, tell the Lead. */
  private async recover(): Promise<void> {
    const rows = this.deps.sessions.list().filter((r) => typeof r.leadTaskId === "string" && r.leadTaskId !== "unreadable");
    const known = new Set(this.store.state().workers.map((w) => w.sessionId));
    const orphans: { row: LeadSessionRow; branch: string | null; profile: DriverWorkerProfile }[] = [];
    for (const row of rows) {
      if (known.has(row.id)) continue;
      const task = this.store.state().tasks.find((t) => t.id === row.leadTaskId);
      if (!task || !row.checkoutId) continue;
      // One row that cannot be inspected is skipped, never the whole recovery.
      try {
        const rec = await this.deps.worktrees.recordFor(this.projectId, row.checkoutId);
        if (!rec) continue;
        const profile = await profileFor(this.ctx, task, task.integration?.base ?? "", rec.path, rec.branch ?? "", row.checkoutId);
        orphans.push({ row, branch: rec.branch, profile });
      } catch (err) {
        this.deps.reportError(err, "lead:adoptWorker");
      }
    }

    if (orphans.length > 0) {
      try {
        await this.mutate((d) => {
          const at = this.nowMs;
          for (const o of orphans) {
            const t = d.tasks.find((x) => x.id === o.row.leadTaskId);
            if (!t || d.workers.some((w) => w.sessionId === o.row.id)) continue;
            ring.worker(d, {
              sessionId: o.row.id, taskId: t.id, goalIds: [], tool: o.row.tool ?? "unknown", name: (o.row.name ?? "Agent").slice(0, 60),
              branch: o.branch, checkoutKind: "managed-worktree", startedAt: at, stoppedAt: at, wantRunning: false,
              profile: o.profile,
            });
            hist(t, at, "worker_adopted", "An agent from before the restart was found and kept stopped.");
          }
        });
      } catch (err) {
        this.deps.reportError(err, "lead:adoptWorkers");
      }
    }

    const operations = await recoverOperations(this.ctx);
    this.pendingFinalChecks = operations.finalChecks;

    const summary = await this.mutate((d) => {
      const at = this.nowMs;
      const rowIds = new Set(this.deps.sessions.list().map((r) => r.id));
      for (const w of d.workers) if (!w.gone && !rowIds.has(w.sessionId)) w.gone = true;

      for (const t of d.tasks) delete t.busy;

      const withdrawn = d.approvals.filter((a) => a.kind === "worker_prompt" && a.state === "open");
      const withdrawnQuestions: string[] = [];
      withdrawApprovals(d, at, (a) => a.kind === "worker_prompt");
      for (const n of d.needsYou) {
        if (n.resolvedAt !== undefined || n.kind !== "worker_question") continue;
        const t = n.taskId ? d.tasks.find((x) => x.id === n.taskId) : undefined;
        if (t) {
          hist(t, at, "question_withdrawn", "Withdrawn: Antgrid restarted.");
          withdrawnQuestions.push(`a question from the agent on task "${sanitizeProvenanceLabel(t.title) ?? "unnamed"}"`);
        }
      }
      resolveNeedsYou(d, at, (n) => n.kind === "worker_question");

      // Whatever the Lead's own status, a worker that was meant to run resumes.
      const toResume: { id: string; name: string }[] = [];
      for (const w of d.workers) {
        const t = d.tasks.find((x) => x.id === w.taskId);
        if (!w.wantRunning || w.gone || !t || t.state !== "working" || t.hold) continue;
        toResume.push({ id: w.sessionId, name: w.name });
      }
      return { toResume, withdrawn: [...withdrawn.map((a) => a.command), ...withdrawnQuestions] };
    });

    const resumed: { id: string; name: string }[] = [];
    const failed: { id: string; name: string }[] = [];
    for (const r of summary.toResume) {
      try {
        this.ctx.bridgeStopped.delete(r.id);
        await this.deps.sessions.start(r.id);
        resumed.push(r);
      } catch (err) {
        this.deps.reportError(err, "lead:resumeWorker");
        failed.push(r);
      }
    }
    if (resumed.length > 0 || failed.length > 0) {
      await this.mutate((d) => {
        const at = this.nowMs;
        for (const r of resumed) {
          const w = d.workers.find((x) => x.sessionId === r.id);
          const t = w ? d.tasks.find((x) => x.id === w.taskId) : undefined;
          if (t) hist(t, at, "worker_resumed", `Agent resumed: ${r.name}`.slice(0, 200));
        }
        for (const r of failed) {
          const w = d.workers.find((x) => x.sessionId === r.id);
          const t = w ? d.tasks.find((x) => x.id === w.taskId) : undefined;
          if (!w || !t) continue;
          w.wantRunning = false;
          w.stoppedAt = at;
          hist(t, at, "worker_exited", `Agent could not be resumed: ${r.name}`.slice(0, 200));
          raiseNeedsYou(d, at, { taskId: t.id, kind: "worker_exited", workerId: r.id, detail: { exitCode: -1, during: "resume" } });
        }
      });
    }
    await autoCloseFinished(this.ctx);

    if (resumed.length > 0 || failed.length > 0 || summary.withdrawn.length > 0 || operations.interrupted.length > 0) {
      this.ctx.event("restarted", {
        resumed: resumed.map((r) => r.name).join(", "),
        withdrawn: summary.withdrawn.join(", "),
        interrupted: [...failed.map((r) => r.name), ...operations.interrupted].join(", "),
      });
    }
  }

  dispose(): void {
    this.disposed = true;
    // A killed proof leaves its claim and `proofRun` on disk, which the next
    // start reports as interrupted.
    void this.ctx.proof.children.killAll();
    if (this.timer) clearInterval(this.timer);
    this.timer = null;
    if (this.ioRetryTimer) clearInterval(this.ioRetryTimer);
    this.ioRetryTimer = null;
    this.store.dispose();
    this.ctx.outbox.dispose();
    this.listeners.clear();
    this.noticeListeners.clear();
  }
}

export function createLeadService(deps: LeadServiceDeps): LeadService {
  return new LeadService(deps);
}
