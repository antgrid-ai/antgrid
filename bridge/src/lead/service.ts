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
import { readCustomInstructions } from "../custom-instructions";
import { errorName } from "../line-key";
import { sanitizeProvenanceLabel } from "../session-bus/delivery";
import { logger } from "../logger";
import { createKeyedLock } from "../keyed-lock";
import { LEAD_SNAPSHOT_NAMESPACE } from "../safety/snapshot";
import { SnapshotLedger } from "../safety/snapshot-ledger";
import type { SessionLaunchSpec, DeleteSessionOptions } from "../session-manager";
import type { BusInjectOutcome, QueuedLine, SessionBusDeliveryQueue } from "../session-bus/delivery-queue";
import type { RemoveWorktreeArgs } from "../worktrees/worktree-manager";
import type { AbMessage, WorkStatus } from "../protocol";
import type { LeadCaller } from "./caller";
import { resolveLeadCaller } from "./caller";
import {
  ACTIVITY_PERSIST_MS,
  LeadActionSchema,
  LeadRefusal,
  LIMIT_RETRY_FLOOR_MS,
  TIMER_CHECK_MS,
  VIEW_LEASE_TTL_MS,
  defaultLeadGit,
  type ClosePreview,
  type DriverWorkerProfile,
  type LeadAction,
  type LeadAdvertSummary,
  type LeadClientInfo,
  type LeadErrorCode,
  type LeadGit,
  type LeadGuardContext,
  type LeadNotice,
  type LeadRowFields,
  type LeadWorkerMode,
  type LeadServiceHost,
  type LeadStateWire,
  type LeadStoreState,
  type LeadToolResult,
  type WorkerPermissionInfo,
  type WorkerQuestionInfo,
  type WorkerTurnEndInfo,
  LEAD_DELIVERY_SETTLE_MS,
  isReadOnlyLeadTool,
} from "./contracts";
import { sweepHandlerData } from "./handler-sweep";
import { sweepEvidence } from "./evidence";
import { UNREADABLE_LEAD_ADVERT, leadAdvertSummary } from "./lead-advert";
import { positionOf } from "./todo-order";
import { workersToSync } from "./decisions";
import { DECISIONS_LINE, createLeadOutbox, leadLineNeedsYouIds, leadLineTaskIds, type LeadQueuedLine } from "./outbox";
import { withoutQuestionReports } from "./withdrawn-reports";
import { StallTracker } from "./stall";
import { LeadStore, ring, type LeadStoreIo } from "./store";
import { LeadDoneLog } from "./done-log";
import {
  CUSTOM_INSTRUCTIONS_LOST,
  customInstructionsAfterCompaction,
  restartedTaskIds,
  withCustomInstructions,
  withStateBlock,
} from "./state-header";
import { workerModeFor } from "./worker-mode";
import { stopAhead } from "./stops";
import { LEAD_EVENT, isTaskDoneLine, renderLeadEvent, renderStopHolds, type EventTaskIds, type LeadEventName } from "./templates";
import { turnOutcome, type TurnOutcome } from "./turn-outcome";
import { buildLeadStateWire } from "./wire";
import {
  answerApproval,
  answerNeedsYou,
  onLeadPermissionRequest,
  onWorkerPermissionRequest,
  onWorkerRequestRetracted,
  withdrawLeadPrompts,
} from "./commands/approvals";
import { cancelHandOver, givenBack, handOverNow, reconcileHandedOver, sweepHandOvers, takeBack } from "./commands/hand-over";
import { runIdleCheck } from "./commands/idle-check";
import {
  todoDrop,
  todoKeep,
  todoMove,
  todoOk,
  confirmPlan,
  getPlan,
  nextUpNotNow,
  setKeepGoing,
  suggestionAdd,
  suggestionDismiss,
} from "./commands/todos";
import { setDecisionScope, syncWorkerDecisions, undoDecision } from "./commands/decisions";
import {
  handHeldQuestionsToUser,
  onWorkerQuestion,
  onWorkerQuestionAnsweredInSession,
  onWorkerQuestionRetracted,
  withdrawStoppedWorkerQuestions,
} from "./commands/questions";
import { fileUnreadAsDiscussion, makeTaskFrom, notThis } from "./commands/triage";
import { declaredWaitEnded } from "./slots";
import { cancelWake, fireDueWakes, clearWakesOffUnfinished, nextWakeAt } from "./commands/wake";
import {
  addGoalAction,
  addToTask,
  assignSlots,
  cancelTask,
  closePreview,
  closeTask,
  discardDraft,
  dropGoal,
  editDraft,
  getAnswerAction,
  getChangeDiffAction,
  getChangesAction,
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
  autoCloseFinished,
  listKeptCopies,
  removeKeptCopy,
  finishInterruptedCloses,
  setCleanupAfter,
  setQuietPushes,
  setWorkerMode,
  startTask,
  undoSafeguard,
  heldForSignIn,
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
  onWorkerPlan,
  onWorkerTurnEnd,
  openLead,
  pauseLead,
  profileFor,
  compactLead,
  restartLead,
  resumeLead,
  returnToLead,
  startLeadFresh,
  switchLeadTool,
  setConcurrency,
  stepIn,
  stopAll,
  WORKER_FAILED_AFTER,
} from "./commands/workers";
import { LEAD_TOOLS, unknownTool } from "./tools";

const log = logger.child({ component: "lead" });

/** Longer than any compaction runs; a hold that nothing ended is not allowed to mute the Lead for good. */
const LEAD_COMPACTION_MAX_MS = 5 * 60_000;

// ---------------------------------------------------------------------------
// Dependencies
// ---------------------------------------------------------------------------

export interface LeadSessionRow extends LeadRowFields {
  archived?: boolean;
  tool?: string;
  /** The agent it runs when `tool` is not set: such a session follows the project's own. */
  agentKey?: string;
  name?: string;
  checkoutId?: string;
  workStatus?: WorkStatus;
}

/** The slice of `SessionManager` the service drives; agent-core adapts the real one. */
export interface LeadSessionsPort {
  get(id: string): LeadSessionRow | undefined;
  list(): LeadSessionRow[];
  create(name: string, spec: SessionLaunchSpec): LeadSessionRow | Promise<LeadSessionRow>;
  /** A new Lead row of `tool` whose first start hands it `sourceId`'s conversation as files. */
  forkLead(sourceId: string, tool: string): Promise<LeadSessionRow>;
  start(id: string, initialPrompt?: string): void | Promise<void>;
  stop(id: string): void | Promise<void>;
  archive(id: string): void;
  delete(id: string, options?: DeleteSessionOptions): boolean | Promise<boolean>;
  isRunning(id: string): boolean;
  isLiveRun(id: string, runId: string): boolean;
  /** A mode switch or restart is under way, so the session stops and comes back. */
  isFlipping(id: string): boolean;
  /** Why the user's own session cannot continue as a chat in `folder`; null when it can. */
  handOverRefusal(id: string, folder: string): { code: LeadErrorCode; message: string } | null;
  /** Restarts the session as this task's agent. `record` runs once it has stopped and before it is marked, so a stop that fails leaves nothing recorded. */
  handOverToLead(id: string, taskId: string, folder: string, record: () => Promise<void>): Promise<void>;
  /** Stops the session and makes it the user's again. Never throws. */
  releaseFromLead(id: string, opts: { restart: boolean }): Promise<{ restarted: boolean }>;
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
  /** Answers a worker's open permission prompt with one of its own options; `note` is the user's reason for a deny. */
  answerPermission(sessionId: string, permissionId: string, optionId: string, note?: string): void;
  /** Answers a worker's open question; a list for a multi-select. */
  answerQuestion(sessionId: string, questionId: string, answer: string | string[]): void;
  reportError?(err: unknown, context: string): void;
  onStoreLoaded?(): void;
  git?: LeadGit;
  now?: () => number;
  /** How long an idle Lead waits from the first queued event or report before it is handed the batch. */
  deliverySettleMs?: number;
  /** Overrides {@link LEAD_COMPACTION_MAX_MS}. */
  compactionMaxMs?: number;
  tickIntervalMs?: number;
  leadToolStatus?(tool: string): LeadToolStatus;
  /** Starts the Lead driver's own compaction; resolves once it has begun, and rejects when the driver cannot. `finished` settles when the compaction is over, for a driver that can say so. */
  compactLead?(sessionId: string): Promise<{ finished?: Promise<void> }>;
  workerToolAvailable?(tool: string): boolean;
  /** The two checks above are synchronous, so whatever they read (which tools are installed) is refreshed here, before each call into the service and at boot. */
  refreshToolAvailability?(): Promise<void>;
  gatedChatMode?(tool: string | undefined, modeId: string): boolean;
  /** The vendor chat mode a worker of `tool` runs in for `mode`; the set-config guard accepts only that one. */
  workerChatMode?(tool: string, mode: LeadWorkerMode): string | undefined;
  /** Moves one running worker to `mode` at once; a failure is logged and never fails the user's change. */
  applyWorkerMode?(sessionId: string, mode: LeadWorkerMode): void;
  ledger?: SnapshotLedger;
  storeIo?: Partial<LeadStoreIo>;
  /** Test seam for the one-time removal of what the retired Handler left behind. */
  sweepHandlerData?: typeof sweepHandlerData;
  /** An agent's chat as the app would read it; absent reads as no chat. */
  transcript?(sessionId: string): Promise<{ liveTurn: string | null | undefined; frames: AbMessage[] }>;
  /** The agent's chat from its vendor's own saved conversation, for when no live
   *  driver holds it; undefined when the vendor keeps nothing Antgrid can read. */
  savedTranscript?(sessionId: string, checkoutPath: string): Promise<AbMessage[] | undefined>;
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
  readonly ledger: SnapshotLedger;
  readonly stall: StallTracker;
  readonly outbox: SessionBusDeliveryQueue;
  readonly approvedLines: Set<string>;
  readonly reports: Map<string, string[]>;
  /** The same reports uncut, for the file that keeps what proved a goal (answers.ts). */
  readonly fullReports: Map<string, { at: number; text: string }[]>;
  readonly bridgeStopped: Set<string>;
  readonly promptOptions: Map<string, WorkerPermissionInfo["options"]>;
  /** `${sessionId}\0${questionId}` of a question answered in the agent's own session whose card is not yet resolved; it makes a card answer arriving meanwhile lose. */
  readonly answeredInSession: Set<string>;
  /** The driver run each open question row was asked in, by row id. Drivers number their questions from zero again on every start, so the ids alone cannot tell a new question from a stale card. */
  readonly questionRuns: Map<string, string>;
  /** Per worker, the `at` of each failed turn end that could raise the failed-agent card and is not yet decided. */
  readonly failingTurnEnds: Map<string, number[]>;
  /** Per goal, citation misses since the agent's last report. */
  readonly noProofSeen: Map<string, { reportKey: string; misses: number }>;
  /** Workers whose last prompt was a decisions update: that turn is not the agent's own progress. */
  readonly decisionTurns: Set<string>;
  /** Tasks the Lead was told have nothing running; cleared as soon as something changes. */
  readonly idleTold: Set<string>;
  /** Per worker, turn ends whose report is still being built. */
  readonly reportsPending: Map<string, number>;
  /** The Lead's open turn: the line that opened it and how many writes it made, so a failed turn that changed nothing can be retried. */
  leadTurn: { line?: QueuedLine; changes: number } | undefined;
  leadFailures: number;
  /** Mirrors "unavailable and not woken" synchronously: the store write that records it lands after the frame that caused it is forwarded. */
  leadHeld: boolean;
  /** Holds lines back from the Lead while its context is being rewritten; released by the end of a Lead turn, an exit or {@link LEAD_COMPACTION_MAX_MS}. Never by the compaction item: Codex adds it when compaction starts. */
  beginLeadCompaction(): void;
  /** Ends the hold when `finished` settles, for a driver whose compaction opens no turn (Claude's `/compact`). */
  endLeadCompactionWhen(finished: Promise<void>): void;
  endLeadCompaction(): void;
  leadCompacting(): boolean;
  /** The Lead read this copy of the custom instructions through get_state, not on a line. */
  customInstructionsShown(revision: string): void;
  /** True when a line handed to the Lead now would be read. */
  leadAvailable(): boolean;
  read(): LeadStoreState;
  mutate<T>(fn: (draft: LeadStoreState) => T, opts?: { durable?: boolean; silent?: boolean }): Promise<T>;
  event<N extends LeadEventName>(name: N, args: Record<string, string | number>, taskIds: EventTaskIds<N>): void;
  eventLine(line: string, taskIds: readonly [string, ...string[]]): void;
  /** `needsYouIds` names the held agent questions the text carries: delivering the line is the only proof the Lead has read them. */
  queueLead(
    kind: "lead-report" | "lead-event",
    text: string,
    taskIds: readonly [string, ...string[]],
    needsYouIds?: readonly string[],
  ): void;
  queueUser(messageId: string, text: string): void;
  notice(n: LeadNotice): void;
  shuttingDown(): boolean;
  /** False until start-up recovery has settled. Recovery drops every task's claim, so work that claims a task by itself must not start before. */
  recovered: boolean;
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

/** When a usage limit ends, if the vendor said so and nobody has woken the Lead since. */
function unavailableUntil(state: LeadStoreState): number | undefined {
  const u = state.lead?.unavailable;
  if (!state.lead || state.lead.status === "closed" || u?.reason !== "usage_limit" || u.wokenAt !== undefined) return undefined;
  return u.resetsAt;
}

export class LeadService implements LeadServiceHost {
  readonly projectId: string;
  private readonly deps: ResolvedDeps;
  private readonly store: LeadStore;
  private readonly doneLog: LeadDoneLog;
  private readonly withLock = createKeyedLock();
  private readonly listeners = new Set<() => void>();
  private readonly noticeListeners = new Set<(n: LeadNotice) => void>();
  private readonly secrets = new Map<string, { secret: string; runId: string }>();
  private readonly leases = new Map<string, { until: number; local: boolean }>();
  /** Per worker: one busy worker must not hide another's activity inside its own window. */
  private readonly activityPersistedAt = new Map<string, number>();
  private lastWriteFailing = false;
  private shutdown = false;
  private compactionTimer: ReturnType<typeof setTimeout> | undefined;
  private disposed = false;
  private started = false;
  private afterLoaded = false;
  /** Settles when the start-up pass has finished; tool calls and requests wait on it so recovery never races them. */
  private ready: Promise<void> = Promise.resolve();
  /** The one-shot Handler data sweep; separate from `ready` so it never delays a call. */
  sweeping: Promise<void> = Promise.resolve();
  private autoClosing: Promise<void> | null = null;
  private timer: ReturnType<typeof setInterval> | null = null;
  private ioRetryTimer: ReturnType<typeof setInterval> | null = null;
  private limitTimer: ReturnType<typeof setTimeout> | null = null;
  private wakeTimer: ReturnType<typeof setTimeout> | null = null;
  private settleTimer: ReturnType<typeof setTimeout> | null = null;
  /** What the store's `customInstructionsRead` will hold once the writes under way have landed; the next line can go out before they do. */
  private instructionsRead: { sessionId: string; seen: string | undefined } | undefined;
  /** The last line handed over with custom instructions on it; `seen` until the Lead has it. */
  private instructionsLine: { id: string; seen?: string } | undefined;
  private readonly ctx: LeadCtx;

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
    this.doneLog = new LeadDoneLog(deps.abDir, deps.projectId);
    this.store = new LeadStore(deps.abDir, deps.projectId, deps.storeIo, (d, t) => this.doneLog.holds(d, t));
    const ledger =
      deps.ledger ??
      new SnapshotLedger({ abDir: deps.abDir, projectId: deps.projectId, namespace: LEAD_SNAPSHOT_NAMESPACE, now });

    const reports = new Map<string, string[]>();
    const outbox = createLeadOutbox({
      abDir: deps.abDir,
      projectId: deps.projectId,
      canDeliver: (id) => this.canDeliver(id),
      // The state block is built when the Lead can read the line, so a retry carries a fresh one.
      inject: (line) => {
        const outcome = deps.inject(this.withInstructions(withStateBlock(line as LeadQueuedLine, this.store.state(), now())));
        if (outcome !== "refused" && line.id.startsWith(DECISIONS_LINE)) this.ctx.decisionTurns.add(line.sessionId);
        // An agent that does not announce its turns never confirms a line, so the hand-over is all the proof there is.
        if (outcome === "submitted" && line.sessionId === this.currentLeadId()) this.noteLeadRead(line);
        return outcome;
      },
      leadSessionId: () => this.currentLeadId(),
      stopNote: (id) => {
        const state = this.store.state();
        const w = state.workers.find((x) => x.sessionId === id);
        const stop = stopAhead(state.tasks.find((t) => t.id === w?.taskId)?.goals ?? []);
        return stop && renderStopHolds({ title: stop.goal.title, kind: stop.kind });
      },
      onWorkerDrop: (line) => {
        const w = this.store.state().workers.find((x) => x.sessionId === line.sessionId);
        const task = w ? this.store.state().tasks.find((t) => t.id === w.taskId) : undefined;
        if (task) this.ctx.event("could_not_deliver", { t: task.title }, [task.id]);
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
      ledger,
      stall: new StallTracker(),
      outbox,
      approvedLines: new Set(),
      reports,
      fullReports: new Map(),
      bridgeStopped: new Set(),
      promptOptions: new Map(),
      answeredInSession: new Set(),
      questionRuns: new Map(),
      failingTurnEnds: new Map(),
      noProofSeen: new Map(),
      decisionTurns: new Set(),
      idleTold: new Set(),
      reportsPending: new Map(),
      leadTurn: undefined,
      leadFailures: 0,
      leadHeld: false,
      recovered: false,
      beginLeadCompaction: () => this.beginLeadCompaction(),
      endLeadCompactionWhen: (finished) => this.endLeadCompactionWhen(finished),
      endLeadCompaction: () => this.endLeadCompaction(),
      leadCompacting: () => this.compactionTimer !== undefined,
      customInstructionsShown: (revision) => this.noteInstructionsShown(revision),
      leadAvailable: () => this.leadAvailable(),
      read: () => this.store.state(),
      mutate: (fn, opts) => this.mutate(fn, opts),
      event: (name, args, taskIds) => this.queueLeadLine("lead-event", renderLeadEvent([LEAD_EVENT[name](args)]), taskIds),
      eventLine: (line, taskIds) => this.queueLeadLine("lead-event", renderLeadEvent([line]), taskIds),
      queueLead: (kind, text, taskIds, needsYouIds) => this.queueLeadLine(kind, text, taskIds, needsYouIds),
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

  private queueLeadLine(
    kind: "lead-report" | "lead-event",
    text: string,
    taskIds: readonly string[],
    needsYouIds: readonly string[] = [],
  ): void {
    const id = this.currentLeadId();
    if (!id || this.store.unreadable || this.disposed) return;
    const line: Omit<LeadQueuedLine, "queuedAt"> = {
      id: crypto.randomUUID(),
      sessionId: id,
      kind,
      text,
      ...(taskIds.length > 0 ? { taskIds: [...taskIds] } : {}),
      ...(needsYouIds.length > 0 ? { needsYouIds: [...needsYouIds] } : {}),
    };
    const r = this.ctx.outbox.queue(line);
    if (!r.ok) log.warn({ kind, code: r.code }, "lead_queue_refused");
  }

  private leadAvailable(): boolean {
    const lead = this.store.state().lead;
    return (
      lead !== null &&
      lead.status === "running" &&
      this.deps.sessions.isRunning(lead.sessionId) &&
      !this.ctx.leadHeld &&
      !(lead.unavailable && lead.unavailable.wokenAt === undefined)
    );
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
      if (this.disposed) throw new LeadRefusal("INTERNAL", "The orchestrator service was shut down.");
      const slot = lockWait.getStore();
      if (slot) slot.ms += Date.now() - asked;
      // Every write passes the invariant: a task that is finished, closed or still a to-do item holds no wake.
      return this.store.mutate((d) => {
        const r = fn(d);
        clearWakesOffUnfinished(d, this.nowMs);
        // A held-task reason means nothing once the task is no longer paused.
        for (const t of d.tasks) {
          if (t.state === "paused") continue;
          delete t.waitingOn;
          delete t.waitingOnTaskId;
        }
        return r;
      }, opts.durable ? { durable: true } : {});
    });
    // Before the frame below, which carries the count.
    this.recordClosed();
    this.armTimers();
    this.requeueEndedWaits();
    this.sweepHandOvers();
    const failing = this.store.writeFailing;
    if (!opts.silent || failing !== this.lastWriteFailing) this.notify();
    this.lastWriteFailing = failing;
    return out;
  }

  /** Every write passes here, so a row whose append failed, or that a crash kept from being written, is caught up by the next one. */
  private recordClosed(): void {
    // A close that is not on disk yet could be undone by a restart.
    if (this.store.unreadable || this.store.writeFailing) return;
    this.doneLog.reconcile(this.store.state());
  }

  /** A declared wait whose task finished while the waiter was busy is skipped by assignSlots, and
   *  clearing busy does not always run it again; every write checks, so one pass always follows. */
  private requeueEndedWaits(): void {
    if (this.disposed || this.store.unreadable) return;
    const s = this.store.state();
    if (s.lead?.status !== "running") return;
    if (!s.tasks.some((t) => !t.busy && declaredWaitEnded(s, t))) return;
    void assignSlots(this.ctx).catch((err) => this.deps.reportError(err, "lead:requeueEndedWaits"));
  }

  private sweepHandOvers(): void {
    if (this.disposed || this.shutdown || this.store.unreadable) return;
    sweepHandOvers(this.ctx);
  }

  private canDeliver(id: string): boolean {
    if (this.store.unreadable) return false;
    if (!this.deps.delivery.busDeliverable(id)) return false;
    const state = this.store.state();
    if (state.lead && id === state.lead.sessionId) {
      if (state.lead.status === "closed" || this.ctx.leadHeld || this.compactionTimer !== undefined || (state.lead.unavailable && state.lead.unavailable.wokenAt === undefined)) return false;
      return !this.settling(id);
    }
    const worker = state.workers.find((w) => w.sessionId === id);
    // A marked session nobody here knows is not the Lead's to write to, nor is one that was already given back.
    if (!worker) return this.deps.sessions.get(id)?.leadHandedOver !== true;
    if (givenBack(this.ctx, worker)) return false;
    if (state.lead?.status !== "running") return false;
    const task = state.tasks.find((t) => t.id === worker.taskId);
    if (!task || task.state !== "working" || task.hold) return false;
    // Lines queued before a second sign-in failure wait here; the retry answer drains them.
    if (heldForSignIn(state, id)) return false;
    // The turn end is delivered as work status before its card can be decided
    // (that waits on git), so a failure that would reach the card holds lines already.
    const undecided = this.ctx.failingTurnEnds.get(id)?.length ?? 0;
    if (undecided > 0 && (worker.failedTurns?.count ?? 0) + undecided >= WORKER_FAILED_AFTER) return false;
    return worker.inControl === undefined;
  }

  /** True while an idle Lead's oldest queued event or report is younger than the settle window, so a burst of worker turn ends becomes one turn. The window runs from the first line, not the latest, so it cannot be extended by a steady trickle; the owner's own lines are never held. */
  private settling(id: string): boolean {
    const settleMs = this.deps.deliverySettleMs ?? LEAD_DELIVERY_SETTLE_MS;
    if (settleMs <= 0) return false;
    const mine = this.ctx.outbox.lines.filter((l) => l.sessionId === id);
    const head = mine[0];
    // A user line anywhere in the queue ends the wait: the line ahead of it goes at once, so the owner's words are not held behind a batch.
    if (!head || head.sentAt !== undefined || mine.some((l) => l.kind !== "lead-event" && l.kind !== "lead-report")) return false;
    const remaining = head.queuedAt + settleMs - this.nowMs;
    if (remaining <= 0) return false;
    if (!this.settleTimer && !this.disposed && !this.shutdown) {
      // Unref'd: a pending settle must never keep the bridge alive.
      this.settleTimer = setTimeout(() => {
        this.settleTimer = null;
        if (!this.disposed && !this.shutdown) this.ctx.outbox.drain(id);
      }, remaining);
      this.settleTimer.unref?.();
    }
    return true;
  }

  private clearSettleTimer(): void {
    if (this.settleTimer) clearTimeout(this.settleTimer);
    this.settleTimer = null;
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
      compacting: this.compactionTimer !== undefined,
      doneCount: this.doneLog.count,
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

  async tool(
    caller: { terminalId?: string; secret?: string },
    name: unknown,
    rawArgs: unknown,
    meta: { callId?: string } = {},
  ): Promise<LeadToolResult> {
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
          throw new LeadRefusal("LEAD_STORE_UNREADABLE", "The orchestrator's data could not be read. The user must reset it.");
        }
        const parsed = tool.schema.safeParse(rawArgs ?? {});
        if (!parsed.success) throw new LeadRefusal("INVALID_ARGUMENT", flattenZodError(parsed.error));
        const result = await tool.run(this.ctx, parsed.data);
        // A turn that only read can be retried without repeating anything.
        if (!isReadOnlyLeadTool(tool.name) && this.ctx.leadTurn) this.ctx.leadTurn.changes++;
        return { ok: true as const, result: { ...result } };
      });
    } catch (err) {
      outcome = this.refusalResult(err, `lead:${toolName}`);
    }
    log.info(
      {
        tool: toolName,
        ...(meta.callId ? { callId: meta.callId } : {}),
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
          throw new LeadRefusal("LEAD_STORE_UNREADABLE", "The orchestrator's data could not be read. The user must reset it.");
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
      case "switch_tool": return switchLeadTool(c, u, a);
      case "start_fresh": return startLeadFresh(c, u);
      case "compact_lead": return compactLead(c, u);
      case "set_concurrency": return setConcurrency(c, u, a);
      case "set_worker_mode": return setWorkerMode(c, u, a);
      case "set_cleanup_after": {
        const r = await setCleanupAfter(c, u, a);
        void this.runAutoClose();
        return r;
      }
      case "set_quiet_pushes": return setQuietPushes(c, u, a);
      case "cancel_wake": return cancelWake(c, u, a);
      case "say": return say(c, u, a);
      case "rebind_message": return rebindMessage(c, u, a);
      case "start_task": return startTask(c, u, a);
      case "discard_draft": return discardDraft(c, u, a);
      case "edit_draft": return editDraft(c, u, a);
      case "add_goal": return addGoalAction(c, u, a);
      case "add_to_task": return addToTask(c, u, a);
      case "rename_task": return renameTask(c, u, a.taskId, a.title);
      case "move_up": return this.moveUp(a.taskId);
      case "pause_task": return pauseTask(c, u, a.taskId, a.waitingOn);
      case "resume_task": return resumeTask(c, u, a.taskId);
      case "cancel_task": return cancelTask(c, u, a);
      case "close_task": return this.thenSweepEvidence(await closeTask(c, u, a));
      case "close_preview": return { ...(await closePreview(c, a.taskId)) };
      case "list_kept_copies": return { ...(await listKeptCopies(c, u, a)) };
      case "remove_kept_copy": return removeKeptCopy(c, u, a);
      case "reopen_goal": return this.thenSweepEvidence(await reopenGoal(c, u, a));
      case "answer_approval": return answerApproval(c, u, a);
      case "answer_needs_you": return answerNeedsYou(c, u, a);
      case "drop_goal": return dropGoal(c, u, a.goalId);
      case "step_in": return stepIn(c, u, a);
      case "return_to_lead": return returnToLead(c, u, a);
      case "list_branches": return listBranches(c);
      case "take_back": return takeBack(c, u, a);
      case "hand_over_now": return handOverNow(c, u, a);
      case "cancel_hand_over": return cancelHandOver(c, u, a);
      case "view": return this.view(a.visible, client);
      case "get_task": return getTaskAction(c, a);
      case "list_done": return { ...this.doneLog.page(a.offset, a.limit) };
      case "get_evidence": return getEvidenceAction(c, a);
      case "get_answer": return getAnswerAction(c, a);
      case "get_changes": return getChangesAction(c, a);
      case "get_change_diff": return getChangeDiffAction(c, a);
      case "undo_safeguard": return undoSafeguard(c, u, a);
      case "reset_store": return resetStore(c, u);
      case "undo_decision": return undoDecision(c, u, a);
      case "set_decision_scope": return setDecisionScope(c, u, a);
      case "not_this": return notThis(c, u, a);
      case "make_task_from": return makeTaskFrom(c, u, a);
      case "confirm_plan": return confirmPlan(c, u, a);
      case "get_plan": return getPlan(c, u, a);
      case "todo_move": return todoMove(c, u, a);
      case "todo_drop": return todoDrop(c, u, a);
      case "todo_ok": return todoOk(c, u, a);
      case "todo_keep": return todoKeep(c, u, a);
      case "suggestion_add": return suggestionAdd(c, u, a);
      case "suggestion_dismiss": return suggestionDismiss(c, u, a);
      case "set_keep_going": return setKeepGoing(c, u, a);
      case "next_up_not_now": return nextUpNotNow(c, u, a);
    }
  }

  private async moveUp(taskId: string): Promise<Result> {
    const task = this.store.state().tasks.find((t) => t.id === taskId);
    const position = task?.state === "draft" ? positionOf(this.store.state(), taskId) : 0;
    if (position > 0) {
      return todoMove(this.ctx, "user", { taskId, toPosition: Math.max(1, position - 1) });
    }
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
    this.ctx.reportsPending.set(sessionId, (this.ctx.reportsPending.get(sessionId) ?? 0) + 1);
    noteWorkerTurnEnding(this.ctx, sessionId, info);
  }

  /** Synchronous and ahead of the forward: forwarding the frame releases the outbox, and a Lead that just failed must not be handed the next line. */
  onLeadTurnEnding(sessionId: string, info: Omit<WorkerTurnEndInfo, "reportTail">): void {
    if (this.shutdown || this.disposed || this.store.unreadable) return;
    if (!this.isCurrentLeadRow(sessionId)) return;
    const compacting = this.compactionTimer !== undefined;
    this.endLeadCompaction();
    const outcome = turnOutcome({ ...info, reportTail: "" });
    const turn = this.ctx.leadTurn;
    this.ctx.leadTurn = undefined;
    log.info({ category: outcome.kind, failures: this.ctx.leadFailures, changes: turn?.changes ?? 0, compaction: compacting && !turn }, "lead_turn_end");
    // A Codex compaction runs as a turn of its own. The Lead read nothing in it,
    // so it neither answers held questions nor counts against the Lead's health;
    // only an account-level stop (usage limit, sign-in) is news about the Lead.
    if (compacting && !turn && outcome.kind !== "usage_limit" && outcome.kind !== "sign_in") return;
    try {
      this.settleLeadTurn(sessionId, outcome, turn, info.at);
    } catch (err) {
      this.deps.reportError(err, "lead:onLeadTurnEnding");
    }
  }

  private settleLeadTurn(
    sessionId: string,
    outcome: TurnOutcome,
    turn: LeadCtx["leadTurn"],
    at: number,
  ): void {
    // A stopped turn says nothing about the Lead's health, but a question it was shown is no longer being answered.
    if (outcome.kind === "cancelled") {
      this.passHeldQuestions(at, false);
      return;
    }
    if (!outcome.failed) {
      this.ctx.leadFailures = 0;
      this.ctx.leadHeld = false;
      // Before the held-question pass, so a message the Lead read and did not file is already a discussion when anything else reads the store.
      if (turn?.line?.kind === "lead-user") {
        void fileUnreadAsDiscussion(this.ctx, turn.line.id).catch((err) => this.deps.reportError(err, "lead:fileUnreadAsDiscussion"));
      }
      this.passHeldQuestions(at, true);
      return;
    }

    let unavailable: "usage_limit" | "sign_in" | "error" | undefined;
    if (outcome.kind === "usage_limit") unavailable = "usage_limit";
    else if (outcome.kind === "sign_in") unavailable = "sign_in";
    else {
      this.ctx.leadFailures++;
      if (this.ctx.leadFailures >= WORKER_FAILED_AFTER) unavailable = "error";
    }
    // Not delivered if the turn changed something: the Lead may already have acted on it.
    const retry = turn?.line !== undefined && turn.changes === 0 ? turn.line : undefined;
    if (unavailable) this.ctx.leadHeld = true;
    if (retry) {
      // The failed turn may or may not have left the copy in the conversation.
      if (this.instructionsLine?.id === retry.id) this.setInstructionsRead(sessionId, CUSTOM_INSTRUCTIONS_LOST);
      this.ctx.outbox.requeueFront(sessionId, retry);
    }
    if (unavailable) this.becomeUnavailable(unavailable, outcome, at);
    else if (retry) this.unseeQuestions(retry);
    // Nothing to read again, and a turn that failed did not pass on the question: it could not finish.
    else this.passHeldQuestions(at, false, "lead_unavailable");
  }

  onLeadCompacted(sessionId: string): void {
    if (this.disposed || this.store.unreadable || !this.isCurrentLeadRow(sessionId)) return;
    const seen = this.instructionsSeen(sessionId);
    const left = customInstructionsAfterCompaction(seen);
    if (left !== seen) this.setInstructionsRead(sessionId, left);
    // A line on its way in can be summarised with the rest before the Lead reads it.
    const sent = this.instructionsLine;
    if (sent?.seen !== undefined) sent.seen = customInstructionsAfterCompaction(sent.seen);
  }

  onLeadConversationStarted(sessionId: string): void {
    if (this.disposed || this.store.unreadable || !this.isCurrentLeadRow(sessionId)) return;
    this.instructionsLine = undefined;
    if (this.instructionsSeen(sessionId) !== undefined) this.setInstructionsRead(sessionId, undefined);
  }

  private instructionsSeen(sessionId: string): string | undefined {
    if (this.instructionsRead?.sessionId === sessionId) return this.instructionsRead.seen;
    const lead = this.store.state().lead;
    return lead?.sessionId === sessionId ? lead.customInstructionsRead : undefined;
  }

  private setInstructionsRead(sessionId: string, seen: string | undefined): void {
    this.instructionsRead = { sessionId, seen };
    void this.mutate((d) => {
      if (d.lead?.sessionId !== sessionId) return;
      if (seen === undefined) delete d.lead.customInstructionsRead;
      else d.lead.customInstructionsRead = seen;
    }, { silent: true }).catch((err) => this.deps.reportError(err, "lead:setInstructionsRead"));
  }

  /** Without this, a copy the Lead has only from get_state could be removed or
   *  changed back and no later line would tell it so. */
  private noteInstructionsShown(revision: string): void {
    const id = this.currentLeadId();
    if (id === undefined) return;
    const seen = this.instructionsSeen(id);
    if (seen !== revision && seen !== CUSTOM_INSTRUCTIONS_LOST) this.setInstructionsRead(id, CUSTOM_INSTRUCTIONS_LOST);
  }

  private withInstructions(line: LeadQueuedLine): LeadQueuedLine {
    if (line.sessionId !== this.currentLeadId()) return line;
    const added = withCustomInstructions(line, readCustomInstructions(this.deps.abDir), this.instructionsSeen(line.sessionId));
    if (added.seen !== undefined) this.instructionsLine = { id: line.id, seen: added.seen };
    else if (this.instructionsLine?.id === line.id) this.instructionsLine = undefined;
    return added.line;
  }

  private beginLeadCompaction(): void {
    this.endLeadCompaction();
    this.compactionTimer = setTimeout(() => {
      this.compactionTimer = undefined;
      this.notify();
      this.ctx.outbox.drainAll();
    }, this.deps.compactionMaxMs ?? LEAD_COMPACTION_MAX_MS);
    this.compactionTimer.unref?.();
    this.notify();
  }

  private endLeadCompaction(): void {
    if (this.compactionTimer === undefined) return;
    clearTimeout(this.compactionTimer);
    this.compactionTimer = undefined;
    if (!this.disposed) this.notify();
  }

  private endLeadCompactionWhen(finished: Promise<void>): void {
    const timer = this.compactionTimer;
    if (timer === undefined) return;
    const release = (): void => {
      // A later compaction has its own hold.
      if (this.compactionTimer !== timer || this.disposed) return;
      this.endLeadCompaction();
      this.ctx.outbox.drainAll();
    };
    // A failed compaction is the vendor's ordinary answer (too little to
    // compact, a session that ended), and the Lead's chat already shows it.
    finished.then(release, (err) => {
      log.info({ err: err instanceof Error ? err.message : String(err) }, "lead_compaction_failed");
      release();
    });
  }

  /** The Lead's turn ended with a question still held that its report reached: the user answers it. */
  private passHeldQuestions(at: number, finished: boolean, reason: "lead_passed" | "lead_unavailable" = "lead_passed"): void {
    const s = this.store.state();
    const heldRows = s.needsYou.some((n) => n.resolvedAt === undefined && n.waitsOn === "lead");
    if (!s.lead?.unavailable && s.todos.replanPending === undefined && !heldRows) {
      if (finished) runIdleCheck(this.ctx);
      return;
    }
    void this.mutate((d) => {
      if (finished && d.lead?.unavailable) {
        delete d.lead.unavailable;
        for (const n of d.needsYou) if (n.kind === "lead_unavailable" && n.resolvedAt === undefined) n.resolvedAt = at;
      }
      // The line asking for the re-plan leaves the outbox once the Lead has been
      // handed it, and a task finished mid-turn queues that line behind the turn.
      // While it is still held the Lead has not read it, so the window stays open.
      // A stopped or failed turn that was handed the line ends the window too: nothing hands it over again.
      const pending = d.todos.replanPending;
      const replanUnread = pending !== undefined && this.ctx.outbox.lines.some((l) => isTaskDoneLine(l.text) && leadLineTaskIds(l).includes(pending.taskId));
      const hadReplan = pending !== undefined && !replanUnread;
      if (hadReplan) delete d.todos.replanPending;
      const handed = handHeldQuestionsToUser(this.ctx, d, at, (n) => n.leadSeenAt !== undefined, reason).flatMap((id) => {
        const row = d.needsYou.find((n) => n.id === id);
        const task = row?.taskId ? d.tasks.find((t) => t.id === row.taskId) : undefined;
        return task ? [{ id: task.id, title: task.title }] : [];
      });
      return { handed, hadReplan };
    })
      .then(async ({ handed, hadReplan }) => {
        for (const h of handed) this.ctx.event("question_to_user_unhandled", { t: h.title }, [h.id]);
        if (hadReplan) await assignSlots(this.ctx);
        if (finished) runIdleCheck(this.ctx);
      })
      .catch((err) => this.deps.reportError(err, "lead:turnEnd"));
  }

  /** A requeued line is read again, so the questions it carries have not been seen yet. */
  private unseeQuestions(line: QueuedLine): void {
    const ids = this.questionIdsIn(line);
    if (ids.length === 0) return;
    void this.mutate((d) => {
      for (const n of d.needsYou) if (n.resolvedAt === undefined && ids.includes(n.id)) delete n.leadSeenAt;
    }).catch((err) => this.deps.reportError(err, "lead:unseeQuestions"));
  }

  private questionIdsIn(line: QueuedLine): string[] {
    const named = new Set(leadLineNeedsYouIds(line));
    // A report names its question in its header, whichever caller queued it.
    return this.store
      .state()
      .needsYou.filter((n) => n.resolvedAt === undefined && n.waitsOn === "lead" && (named.has(n.id) || line.text.includes(n.id)))
      .map((n) => n.id);
  }

  private becomeUnavailable(reason: "usage_limit" | "sign_in" | "error", outcome: TurnOutcome, at: number): void {
    void this.mutate((d) => {
      const lead = d.lead;
      if (!lead || lead.status === "closed") return;
      const resetsAt = outcome.resetsAt === undefined ? undefined : Math.max(outcome.resetsAt, at + LIMIT_RETRY_FLOOR_MS);
      lead.unavailable = {
        reason,
        since: at,
        ...(resetsAt !== undefined ? { resetsAt } : {}),
        ...(outcome.excerpt ? { message: outcome.excerpt } : {}),
      };
      const detail: Record<string, string | number> = {
        reason,
        tool: (AGENTS as Record<string, { label?: string } | undefined>)[lead.tool]?.label ?? lead.tool,
        ...(resetsAt !== undefined ? { resetsAt } : {}),
        ...(outcome.excerpt ? { message: outcome.excerpt } : {}),
      };
      // In place, so a second failure does not ring the owner again.
      const open = d.needsYou.find((n) => n.kind === "lead_unavailable" && n.resolvedAt === undefined);
      if (open) open.detail = detail;
      else raiseNeedsYou(d, at, { taskId: null, kind: "lead_unavailable", detail });
      handHeldQuestionsToUser(this.ctx, d, at, () => true, "lead_unavailable");
      // No turn can end while the Lead is down, so nothing would ever clear the hold.
      delete d.todos.replanPending;
    }).then(() => this.armTimers()).catch((err) => this.deps.reportError(err, "lead:becomeUnavailable"));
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

  onWorkerPermissionRequest(sessionId: string, req: WorkerPermissionInfo): "held" {
    if (this.store.unreadable) return "held";
    return onWorkerPermissionRequest(this.ctx, sessionId, req);
  }

  /** The Lead's own vendor request; not part of the contract interface because only agent-core calls it. */
  onLeadPermissionRequest(sessionId: string, req: WorkerPermissionInfo): void {
    if (this.store.unreadable || this.shutdown) return;
    onLeadPermissionRequest(this.ctx, sessionId, req);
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
    // A turn the exit cut short is over: a later turn end must not requeue its line or count its changes.
    this.ctx.leadTurn = undefined;
    this.endLeadCompaction();
    if (this.store.unreadable) return;
    withdrawLeadPrompts(this.ctx);
    onLeadExited(this.ctx, info);
  }

  onWorkerPlan(sessionId: string, entries: ReadonlyArray<{ text: string; status: string }>, at: number): void {
    if (this.store.unreadable || this.shutdown) return;
    onWorkerPlan(this.ctx, sessionId, entries, at);
  }

  onUserPromptToWorker(sessionId: string, text: string, commandId?: string): void {
    if (this.store.unreadable || this.shutdown) return;
    onUserPromptToWorker(this.ctx, sessionId, text, commandId);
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
    // already covers a close or a start.
    return (
      s.tasks.some((t) => t.state === "working" || t.busy !== undefined) ||
      s.workers.some((w) => !w.gone && this.deps.sessions.isRunning(w.sessionId))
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

  workerProfile(sessionId: string): (DriverWorkerProfile & { mode: LeadWorkerMode }) | undefined {
    const state = this.store.state();
    const w = state.workers.find((x) => x.sessionId === sessionId);
    return w ? { ...w.profile, mode: workerModeFor(state, w) } : undefined;
  }

  get storeUnreadable(): boolean {
    return this.store.unreadable !== null;
  }

  guardContext(): LeadGuardContext {
    return {
      taskClosed: (taskId) => {
        if (this.store.unreadable) return undefined;
        const t = this.store.state().tasks.find((x) => x.id === taskId);
        return t ? t.closedAt !== undefined : undefined;
      },
      gatedChatMode: (tool, modeId) => this.deps.gatedChatMode?.(tool, modeId) ?? false,
      workerLaunchMode: (id) => {
        const state = this.store.state();
        const w = state.workers.find((x) => x.sessionId === id);
        return w ? this.deps.workerChatMode?.(w.tool, workerModeFor(state, w)) : undefined;
      },
      permissionOptionKind: (sessionId, permissionId, optionId) => {
        const a = this.store
          .state()
          .approvals.find((x) => x.state === "open" && x.workerId === sessionId && x.permission?.permissionId === permissionId);
        return a ? this.ctx.promptOptions.get(a.id)?.find((o) => o.optionId === optionId)?.kind : undefined;
      },
    };
  }

  deliveryEdges(released: readonly string[], opened: readonly string[]): void {
    for (const id of opened) {
      const line = this.ctx.outbox.confirm(id);
      if (id === this.currentLeadId()) {
        this.ctx.leadTurn = { ...(line ? { line } : {}), changes: 0 };
        if (line) this.noteLeadRead(line);
        continue;
      }
      const w = this.store.state().workers.find((x) => x.sessionId === id);
      if (w) this.ctx.idleTold.delete(w.taskId);
    }
    for (const id of released) this.ctx.outbox.drain(id);
    this.sweepHandOvers();
  }

  /** The line is the Lead's now, so a question it carries has been put in front of it. */
  private noteLeadRead(line: QueuedLine): void {
    const sent = this.instructionsLine;
    if (sent?.id === line.id && sent.seen !== undefined) {
      this.setInstructionsRead(line.sessionId, sent.seen);
      delete sent.seen;
    }
    // Not filtered on leadSeenAt here: a failed turn's unseeing can still be waiting
    // for the lock, and skipping on the mark it is about to clear would leave the
    // question held after the Lead has read it. Mutations apply in order.
    const ids = this.questionIdsIn(line);
    if (ids.length === 0) return;
    const at = this.nowMs;
    void this.mutate((d) => {
      for (const n of d.needsYou) if (ids.includes(n.id) && n.resolvedAt === undefined && n.leadSeenAt === undefined) n.leadSeenAt = at;
    }, { silent: true }).catch((err) => this.deps.reportError(err, "lead:noteLeadRead"));
  }

  drainOutbox(): void {
    if (this.store.unreadable) return;
    this.ctx.outbox.drainAll();
    this.sweepHandOvers();
  }

  // -- lifecycle -----------------------------------------------------------

  beginShutdown(): void {
    this.shutdown = true;
    this.clearSettleTimer();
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
    const unavailable = this.store.state().lead?.unavailable;
    this.ctx.leadHeld = unavailable !== undefined && unavailable.wokenAt === undefined;
    const step = async (name: string, fn: () => void | Promise<void>): Promise<void> => {
      try {
        await fn();
      } catch (err) {
        this.deps.reportError(err, `lead:${name}`);
      }
    };
    // First, so the count the app gets includes a close that a crash kept from being recorded.
    await step("recordClosed", () => this.recordClosed());
    await step("toolAvailability", () => this.deps.refreshToolAvailability?.());
    await step("checkLeadTool", () => this.checkLeadTool());
    await step("recover", () => this.recover());
    this.ctx.recovered = true;
    await step("startLead", async () => {
      const lead = this.store.state().lead;
      // A paused Lead is a live session that only receives nothing, so it comes back too.
      if (lead && (lead.status === "running" || lead.status === "paused") && !this.deps.sessions.isRunning(lead.sessionId)) {
        await this.deps.sessions.start(lead.sessionId);
      }
    });
    const every = this.deps.tickIntervalMs ?? TIMER_CHECK_MS;
    this.timer = setInterval(() => {
      if (this.shutdown || this.store.unreadable) return;
      void this.checkWakes();
      void this.comeBackAfterLimit();
      void this.runAutoClose();
    }, every);
    this.timer.unref?.();
    // After recovery, so a wake that came due while the bridge was down fires now.
    // No Lead turn is open after a restart, so a hold whose line is no longer queued has nothing left to wait for.
    await step("releaseHold", () => this.releaseStaleHold());
    await step("assignSlots", () => assignSlots(this.ctx));
    this.armTimers();
    void this.checkWakes();
    this.drainOutbox();
    // Off the `ready` chain like the sweep below: it spawns git and deletes folders.
    void this.runAutoClose();
    // Off the `ready` chain: the sweep removes a machine-wide trash tree and spawns git per ref,
    // and no tool call or request should wait on that.
    this.sweeping = this.sweepHandlerLeftovers().catch((err) => this.deps.reportError(err, "lead:sweepHandlerData"));
    void this.runEvidenceSweep();
  }

  /** Returns `result` so a command's reply is not held up by the file walk that follows it. */
  private thenSweepEvidence<T>(result: T): T {
    void this.runEvidenceSweep();
    return result;
  }

  /** Off the store lock: it walks the evidence folder, and a file nothing references is deleted only against a store state read just before. Sweeps are serialized so two never race over one folder. */
  private evidenceSweeping: Promise<void> = Promise.resolve();
  private runEvidenceSweep(): Promise<void> {
    const next = this.evidenceSweeping.then(async () => {
      if (this.disposed || this.store.unreadable) return;
      const live = new Map<string, Set<string>>();
      for (const t of this.store.state().tasks) {
        live.set(t.id, new Set(t.goals.flatMap((g) => (g.evidence ?? []).map((e) => e.id))));
      }
      await sweepEvidence(this.deps.abDir, this.projectId, live);
    });
    this.evidenceSweeping = next.catch((err) => this.deps.reportError(err, "lead:sweepEvidence"));
    return this.evidenceSweeping;
  }

  /** An overdue wake fires at once; a later one waits on a single timer. The delay is clamped because setTimeout wraps past 2^31 ms. */
  private armTimers(): void {
    if (this.wakeTimer) clearTimeout(this.wakeTimer);
    this.wakeTimer = null;
    if (this.limitTimer) clearTimeout(this.limitTimer);
    this.limitTimer = null;
    if (this.disposed || this.shutdown || this.store.unreadable) return;
    const state = this.store.state();
    const now = this.nowMs;
    const clamp = (ms: number): number => Math.min(Math.max(ms, 0), 2 ** 31 - 1);

    const wakeAt = nextWakeAt(state);
    if (wakeAt !== undefined) {
      this.wakeTimer = setTimeout(() => void this.checkWakes(), clamp(wakeAt - now));
      this.wakeTimer.unref?.();
    }
    const back = unavailableUntil(state);
    if (back !== undefined) {
      this.limitTimer = setTimeout(() => void this.comeBackAfterLimit(), clamp(back - now));
      this.limitTimer.unref?.();
    }
  }

  private async checkWakes(): Promise<void> {
    if (this.shutdown || this.disposed || this.store.unreadable) return;
    try {
      await fireDueWakes(this.ctx);
    } catch (err) {
      this.deps.reportError(err, "lead:checkWakes");
    }
    this.armTimers();
  }

  /** A usage limit with a known reset time ends by itself: nothing is answered, the Lead is simply available again. */
  private async comeBackAfterLimit(): Promise<void> {
    if (this.shutdown || this.disposed || this.store.unreadable) return;
    // The hourly tick lands here too; a write that changes nothing would still push a frame.
    const due = unavailableUntil(this.store.state());
    if (due === undefined) return;
    // A timer that fired a hair early re-arms rather than waiting for the next tick.
    if (due > this.nowMs) return this.armTimers();
    try {
      const woke = await this.mutate((d) => {
        const u = d.lead?.unavailable;
        if (!d.lead || d.lead.status === "closed" || u?.reason !== "usage_limit" || u.wokenAt !== undefined) return false;
        if (u.resetsAt === undefined || u.resetsAt > this.nowMs) return false;
        const at = this.nowMs;
        u.wokenAt = at;
        // The card stays until the Lead's next finished turn, as after the user's wake; its Wake button would only be refused now.
        const row = d.needsYou.find((n) => n.kind === "lead_unavailable" && n.resolvedAt === undefined);
        if (row) row.detail = { ...(row.detail ?? {}), wokenAt: at };
        return true;
      });
      if (woke) {
        this.ctx.leadHeld = false;
        this.ctx.leadFailures = 0;
        this.ctx.event("lead_back", {}, []);
        this.ctx.outbox.drainAll();
        // Keep going waited while the Lead was down.
        await assignSlots(this.ctx);
      }
    } catch (err) {
      this.deps.reportError(err, "lead:comeBackAfterLimit");
    }
    this.armTimers();
  }

  private async releaseStaleHold(): Promise<void> {
    const pending = this.store.state().todos.replanPending;
    if (!pending) return;
    if (this.ctx.outbox.lines.some((l) => isTaskDoneLine(l.text) && leadLineTaskIds(l).includes(pending.taskId))) return;
    await this.mutate((d) => {
      delete d.todos.replanPending;
    });
  }

  /** One pass at a time; each task is claimed on its own, so this only saves a second scan when the tick and a start-up run meet. */
  private runAutoClose(): Promise<void> {
    if (this.autoClosing) return this.autoClosing;
    if (this.shutdown || this.disposed || this.store.unreadable) return Promise.resolve();
    this.autoClosing = autoCloseFinished(this.ctx, () => this.shutdown || this.disposed || this.store.unreadable !== null)
      .catch((err) => this.deps.reportError(err, "lead:autoClose"))
      .finally(() => {
        this.autoClosing = null;
      });
    return this.autoClosing;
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
        throw new LeadRefusal("INVALID_ARGUMENT", "There is nothing to reset: the orchestrator's data is readable.");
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
      handHeldQuestionsToUser(this.ctx, d, at, () => true, "lead_unavailable");
    });
  }

  /** In the order that keeps its claims honest: adopt, recover, clear claims,
   *  withdraw questions nobody can answer any more, resume, tidy, tell the Lead. */
  private async recover(): Promise<void> {
    try {
      await reconcileHandedOver(this.ctx);
    } catch (err) {
      this.deps.reportError(err, "lead:reconcileHandedOver");
    }
    const rows = this.deps.sessions.list().filter((r) => !r.leadHandedOver && typeof r.leadTaskId === "string" && r.leadTaskId !== "unreadable");
    const known = new Set(this.store.state().workers.map((w) => w.sessionId));
    const orphans: { row: LeadSessionRow; branch: string | null; profile: DriverWorkerProfile; kind: "managed-worktree" | "project" }[] = [];
    for (const row of rows) {
      if (known.has(row.id)) continue;
      const task = this.store.state().tasks.find((t) => t.id === row.leadTaskId);
      if (!task || !row.checkoutId) continue;
      // A worker in the user's own folder has no worktree record to look up and no git paths of its own to open.
      if (row.checkoutId === "main") {
        orphans.push({ row, branch: null, profile: { checkoutPath: this.deps.projectPath }, kind: "project" });
        continue;
      }
      // One row that cannot be inspected is skipped, never the whole recovery.
      try {
        const rec = await this.deps.worktrees.recordFor(this.projectId, row.checkoutId);
        if (!rec) continue;
        const profile = await profileFor(this.ctx, rec.path, rec.branch ?? "", row.checkoutId);
        orphans.push({ row, branch: rec.branch, profile, kind: "managed-worktree" });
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
            // A refusal drops the whole write, and with it the agents that did fit.
            if (!ring.workerFits(d)) {
              log.warn({ workerId: o.row.id }, "lead_adopt_no_room");
              continue;
            }
            ring.worker(d, {
              sessionId: o.row.id, taskId: t.id, tool: o.row.tool ?? "unknown", name: (o.row.name ?? "Agent").slice(0, 60),
              branch: o.branch, checkoutKind: o.kind, startedAt: at, stoppedAt: at, wantRunning: false,
              profile: o.profile,
            });
            hist(t, at, "worker_adopted", "An agent from before the restart was found and kept stopped.");
          }
        });
      } catch (err) {
        this.deps.reportError(err, "lead:adoptWorkers");
      }
    }

    const summary = await this.mutate((d) => {
      const at = this.nowMs;
      const rowIds = new Set(this.deps.sessions.list().map((r) => r.id));
      for (const w of d.workers) if (!w.gone && !rowIds.has(w.sessionId)) w.gone = true;

      const closing: string[] = [];
      for (const t of d.tasks) {
        // A close the timer began simply comes due again; the user will not press the button twice.
        if (t.closedAt === undefined && t.busy?.op === "close_task" && t.busy.by === "user") closing.push(t.id);
        delete t.busy;
      }

      const withdrawn = d.approvals.filter((a) => a.kind === "worker_prompt" && a.state === "open");
      const withdrawnQuestions: string[] = [];
      const questionIds: string[] = [];
      withdrawApprovals(d, at, (a) => a.kind === "worker_prompt" || a.kind === "lead_prompt");
      for (const n of d.needsYou) {
        if (n.resolvedAt !== undefined || n.kind !== "worker_question") continue;
        questionIds.push(n.id);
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
      return { toResume, questionIds, closing, withdrawn: [...withdrawn.map((a) => a.command), ...withdrawnQuestions] };
    });
    // Not awaited: it spawns git and deletes folders, and no request should wait on that.
    void finishInterruptedCloses(this.ctx, summary.closing);
    this.dropWithdrawnReports(summary.questionIds);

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
    // A crash between a decision's write and its queued update leaves a worker behind.
    try {
      await syncWorkerDecisions(this.ctx, workersToSync(this.store.state(), "all").map((w) => w.sessionId));
    } catch (err) {
      this.deps.reportError(err, "lead:syncDecisions");
    }

    if (resumed.length > 0 || failed.length > 0 || summary.withdrawn.length > 0) {
      this.ctx.event(
        "restarted",
        {
          resumed: resumed.map((r) => r.name).join(", "),
          withdrawn: summary.withdrawn.join(", "),
          interrupted: failed.map((r) => r.name).join(", "),
        },
        restartedTaskIds(this.store.state()),
      );
    }
  }

  /** Rewrites the queues holding a report of a question the restart withdrew.
   *  Each queue is rebuilt in order, as the outbox has no in-place edit. */
  private dropWithdrawnReports(ids: readonly string[]): void {
    if (ids.length === 0) return;
    const outbox = this.ctx.outbox;
    const touched = new Set(outbox.lines.filter((l) => withoutQuestionReports(l, ids) !== l).map((l) => l.sessionId));
    for (const sessionId of touched) {
      const kept = outbox.lines
        .filter((l) => l.sessionId === sessionId)
        .flatMap((l) => {
          const next = withoutQuestionReports(l, ids);
          return next ? [next] : [];
        });
      outbox.forget(sessionId);
      for (const l of kept.reverse()) outbox.requeueFront(sessionId, l);
      log.info({ sessionId, kept: kept.length }, "lead_withdrawn_reports_dropped");
    }
  }

  dispose(): void {
    this.disposed = true;
    this.endLeadCompaction();
    this.clearSettleTimer();
    if (this.timer) clearInterval(this.timer);
    this.timer = null;
    if (this.wakeTimer) clearTimeout(this.wakeTimer);
    this.wakeTimer = null;
    if (this.limitTimer) clearTimeout(this.limitTimer);
    this.limitTimer = null;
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
