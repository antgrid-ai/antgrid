// The Lead's persisted state: one JSON file per project beside sessions.json.
//
// A file rather than `bus.db` because that database drops its tables on a schema
// version mismatch and caches a failed load as an empty store that a later write
// then lands on top of good rows. Here only ENOENT ever yields an empty state;
// every other failure makes the store unreadable and it then never writes.
//
// The store owns no lock. The service runs every `mutate` as the only step
// inside `withLock(projectId, ...)`, so a mutation is synchronous end to end and
// the lock is never held across git, a session create or a process start.

import {
  closeSync,
  copyFileSync,
  existsSync,
  fsyncSync,
  mkdirSync,
  openSync,
  readFileSync,
  renameSync,
  rmSync,
  writeSync,
} from "node:fs";
import { dirname, join } from "node:path";
import { atomicWriteFile } from "../discovery";
import { logger } from "../logger";
import {
  LEAD_STORE_VERSION,
  LeadRefusal,
  LeadStoreStateSchema,
  MAX_APPROVALS_KEPT,
  MAX_DECISIONS_STORED,
  MAX_LIVE_DECISIONS_PER_SCOPE,
  MAX_WORKERS_STORED,
  MAX_FINISHED_TASKS_KEPT,
  MAX_HISTORY_PER_TASK,
  MAX_NEEDS_YOU_KEPT,
  MAX_PAST_LEAD_SESSIONS,
  MAX_SAFEGUARDS_PER_TASK,
  MAX_TASKS_STORED,
  MAX_USER_MESSAGES,
  STORE_READ_RETRIES,
  STORE_READ_RETRY_MS,
  STORE_WRITE_RETRY_MS,
  STORE_WRITE_WARN_BYTES,
  STORE_WRITE_WARN_MS,
  USER_MESSAGE_PREVIEW_MAX,
  USER_TEXT_BUDGET,
  authorizes,
  backsProjectDecision,
  citesTask,
  emptyLeadTodos,
  keepRecentImports,
  workerPlace,
  type TodosChangeSet,
  type TodosPlan,
  type HistoryEvent,
  type LeadApproval,
  type LeadDecision,
  type LeadNeedsYou,
  type LeadStoreState,
  type LeadTask,
  type LeadWorker,
  type UserMessage,
} from "./contracts";

export type LeadLoad =
  | { kind: "empty" }
  | { kind: "ok"; state: LeadStoreState; trimmed: { field: string; dropped: number }[]; fromPrev: boolean }
  | { kind: "unreadable"; reason: "io" | "json" | "shape"; detail: string };

export interface LeadStoreIo {
  readFile(path: string): string;
  writeFile(path: string, data: string): void;
  writeFileDurable(path: string, data: string): void;
  copyFile(from: string, to: string): void;
  rename(from: string, to: string): void;
  sleepMs(ms: number): void;
  now(): number;
}

const TRANSIENT_CODES = new Set(["EBUSY", "EPERM", "EACCES"]);

function errCode(err: unknown): string | undefined {
  return (err as NodeJS.ErrnoException | undefined)?.code;
}

export function leadStorePath(abDir: string, projectId: string): string {
  return join(abDir, "agents", projectId, "lead.json");
}

export function emptyLeadState(projectId: string): LeadStoreState {
  return {
    version: LEAD_STORE_VERSION,
    projectId,
    lead: null,
    pastLeadSessionIds: [],
    tasks: [],
    userMessages: [],
    approvals: [],
    needsYou: [],
    workers: [],
    decisions: [],
    todos: emptyLeadTodos(),
  };
}

/** `atomicWriteFile` has no fsync and is shared, so claim records, which must
 *  survive a power loss between "claimed" and "committed", get their own
 *  variant here. */
export function writeLeadStoreDurable(path: string, data: string): void {
  mkdirSync(dirname(path), { recursive: true });
  // Pid-scoped like atomicWriteFile's scratch name: the CLI can write beside the host.
  const tmp = `${path}.${process.pid}.dur.tmp`;
  try {
    const fd = openSync(tmp, "w", 0o600);
    try {
      writeSync(fd, data);
      fsyncSync(fd);
    } finally {
      closeSync(fd);
    }
    renameDurable(tmp, path);
  } catch (err) {
    try { rmSync(tmp, { force: true }); } catch { /* best-effort */ }
    throw err;
  }
}

// Windows refuses a rename onto a file another process has open; the handle
// usually closes within microseconds, so the ladder is short.
const RENAME_DELAYS_MS = process.platform === "win32" ? [0, 0, 1, 2, 5, 10, 25, 50] : [];

function renameDurable(tmp: string, path: string): void {
  for (const delay of RENAME_DELAYS_MS) {
    try {
      renameSync(tmp, path);
      return;
    } catch (err) {
      if (!TRANSIENT_CODES.has(errCode(err) ?? "")) throw err;
      if (delay > 0) Bun.sleepSync(delay);
    }
  }
  renameSync(tmp, path);
}

function defaultIo(): LeadStoreIo {
  return {
    readFile: (p) => readFileSync(p, "utf8"),
    writeFile: (p, d) => atomicWriteFile(p, d, { fileMode: 0o600 }),
    writeFileDurable: writeLeadStoreDurable,
    copyFile: (a, b) => copyFileSync(a, b),
    rename: (a, b) => renameSync(a, b),
    sleepMs: (ms) => Bun.sleepSync(ms),
    now: () => Date.now(),
  };
}

function resolveIo(io?: Partial<LeadStoreIo>): LeadStoreIo {
  return { ...defaultIo(), ...io };
}

// ---------------------------------------------------------------------------
// Load
// ---------------------------------------------------------------------------

type FileRead =
  | { kind: "missing" }
  | { kind: "io"; detail: string }
  | { kind: "ok"; text: string };

function readWithRetry(path: string, io: LeadStoreIo): FileRead {
  for (let attempt = 0; ; attempt++) {
    try {
      return { kind: "ok", text: io.readFile(path) };
    } catch (err) {
      const code = errCode(err);
      if (code === "ENOENT") return { kind: "missing" };
      if (TRANSIENT_CODES.has(code ?? "") && attempt < STORE_READ_RETRIES) {
        io.sleepMs(STORE_READ_RETRY_MS);
        continue;
      }
      return { kind: "io", detail: `${code ?? "error"}: ${(err as Error)?.message ?? String(err)}` };
    }
  }
}

const TOP_LEVEL_CAPS: [string, number][] = [
  ["pastLeadSessionIds", MAX_PAST_LEAD_SESSIONS],
  ["tasks", MAX_TASKS_STORED],
  ["userMessages", MAX_USER_MESSAGES],
  ["approvals", MAX_APPROVALS_KEPT],
  ["needsYou", MAX_NEEDS_YOU_KEPT],
  ["workers", MAX_WORKERS_STORED],
  ["decisions", MAX_DECISIONS_STORED],
];

const MAX_PLANS_KEPT = 10;
const MAX_LEFT_OUT_KEPT = 50;
const MAX_CHANGE_SETS_KEPT = 20;
const MAX_CHANGES_PER_ITEM = 30;

/** Oldest first, so an over-long array keeps its tail. Runs before the root
 *  parse because an array one row over its cap must not make a store unreadable. */
function trimOverlong(raw: unknown): { field: string; dropped: number }[] {
  const trimmed: { field: string; dropped: number }[] = [];
  if (raw === null || typeof raw !== "object") return trimmed;
  const root = raw as Record<string, unknown>;
  const trimArray = (holder: Record<string, unknown>, key: string, cap: number, label: string): void => {
    const value = holder[key];
    if (!Array.isArray(value) || value.length <= cap) return;
    const dropped = value.length - cap;
    holder[key] = value.slice(dropped);
    trimmed.push({ field: label, dropped });
  };
  for (const [key, cap] of TOP_LEVEL_CAPS) trimArray(root, key, cap, key);
  if (Array.isArray(root.tasks)) {
    root.tasks.forEach((task, i) => {
      if (task === null || typeof task !== "object") return;
      const t = task as Record<string, unknown>;
      const before = Array.isArray(t.history) ? t.history.length : 0;
      trimArray(t, "history", MAX_HISTORY_PER_TASK, `tasks[${i}].history`);
      if (Array.isArray(t.history) && t.history.length < before) {
        const prior = typeof t.historyDropped === "number" ? t.historyDropped : 0;
        t.historyDropped = prior + (before - t.history.length);
      }
      trimArray(t, "safeguards", MAX_SAFEGUARDS_PER_TASK, `tasks[${i}].safeguards`);
      if (t.todos !== null && typeof t.todos === "object") {
        trimArray(t.todos as Record<string, unknown>, "changes", MAX_CHANGES_PER_ITEM, `tasks[${i}].todos.changes`);
      }
    });
  }
  if (Array.isArray(root.workers)) {
    root.workers.forEach((worker, i) => {
      if (worker === null || typeof worker !== "object") return;
      const w = worker as Record<string, unknown>;
      trimArray(w, "decisionIdsSent", 2 * MAX_LIVE_DECISIONS_PER_SCOPE, `workers[${i}].decisionIdsSent`);
      trimArray(w, "decisionIdsSeen", MAX_DECISIONS_STORED, `workers[${i}].decisionIdsSeen`);
    });
  }
  const todos = root.todos;
  if (todos !== null && typeof todos === "object") {
    const b = todos as Record<string, unknown>;
    // A waiting plan is the card the owner is looking at, so it outlives older ones.
    if (Array.isArray(b.plans) && b.plans.length > MAX_PLANS_KEPT) {
      const plans = [...b.plans] as { status?: unknown }[];
      while (plans.length > MAX_PLANS_KEPT) {
        const idx = plans.findIndex((p) => p?.status !== "waiting");
        plans.splice(idx >= 0 ? idx : 0, 1);
      }
      trimmed.push({ field: "todos.plans", dropped: b.plans.length - plans.length });
      b.plans = plans;
    }
    trimArray(b, "leftOut", MAX_LEFT_OUT_KEPT, "todos.leftOut");
    trimArray(b, "changeSets", MAX_CHANGE_SETS_KEPT, "todos.changeSets");
    // A row that is not an object is left for the schema to refuse.
    if (Array.isArray(b.imports) && b.imports.every((x) => x !== null && typeof x === "object")) {
      const kept = keepRecentImports(b.imports as { path?: unknown; url?: unknown }[]);
      if (kept.length < b.imports.length) {
        trimmed.push({ field: "todos.imports", dropped: b.imports.length - kept.length });
        b.imports = kept;
      }
    }
  }
  return trimmed;
}

type Parsed =
  | { ok: true; state: LeadStoreState; trimmed: { field: string; dropped: number }[] }
  | { ok: false; reason: "json" | "shape"; detail: string };

function parseStoreText(text: string): Parsed {
  let raw: unknown;
  try {
    raw = JSON.parse(text);
  } catch (err) {
    return { ok: false, reason: "json", detail: (err as Error).message };
  }
  const trimmed = trimOverlong(raw);
  const result = LeadStoreStateSchema.safeParse(raw);
  if (!result.success) {
    // Paths only: an issue message can quote a stored value.
    const paths = result.error.issues.slice(0, 5).map((i) => i.path.join("."));
    return { ok: false, reason: "shape", detail: `invalid at ${paths.join(", ")}` };
  }
  return { ok: true, state: result.data, trimmed };
}

export function loadLeadStore(abDir: string, projectId: string, ioOverride?: Partial<LeadStoreIo>): LeadLoad {
  const io = resolveIo(ioOverride);
  const path = leadStorePath(abDir, projectId);
  const main = readWithRetry(path, io);
  if (main.kind === "missing") return { kind: "empty" };
  if (main.kind === "io") return { kind: "unreadable", reason: "io", detail: main.detail };

  const parsedMain = parseStoreText(main.text);
  if (parsedMain.ok) {
    for (const t of parsedMain.trimmed) logger.warn({ projectId, ...t }, "lead_store_trimmed");
    return { kind: "ok", state: parsedMain.state, trimmed: parsedMain.trimmed, fromPrev: false };
  }

  const prev = readWithRetry(`${path}.prev`, io);
  if (prev.kind === "ok") {
    const parsedPrev = parseStoreText(prev.text);
    if (parsedPrev.ok) {
      logger.warn({ projectId, reason: parsedMain.reason }, "lead_store_recovered_prev");
      for (const t of parsedPrev.trimmed) logger.warn({ projectId, ...t }, "lead_store_trimmed");
      return { kind: "ok", state: parsedPrev.state, trimmed: parsedPrev.trimmed, fromPrev: true };
    }
  }
  return { kind: "unreadable", reason: parsedMain.reason, detail: parsedMain.detail };
}

// ---------------------------------------------------------------------------
// Ring helpers: every append goes through one so no array passes its cap
// ---------------------------------------------------------------------------

/** Drops rows until one slot is free, preferring rows `expendable` accepts and
 *  falling back to the oldest, so a full array can never refuse an append. */
function makeRoom<T>(rows: T[], cap: number, ...expendable: ((row: T) => boolean)[]): void {
  while (rows.length >= cap) {
    const idx = expendable.reduce((found, pick) => (found >= 0 ? found : rows.findIndex(pick)), -1);
    rows.splice(idx >= 0 ? idx : 0, 1);
  }
}

function taskIsOpen(state: LeadStoreState, taskId: string | null): boolean {
  if (taskId === null) return false;
  const task = state.tasks.find((t) => t.id === taskId);
  return task !== undefined && task.closedAt === undefined;
}

/** A message cited by several tasks stays authoritative while any one is open. */
function messageIsOnOpenTask(state: LeadStoreState, m: UserMessage): boolean {
  return [m.taskId, ...(m.alsoTaskIds ?? [])].some((id) => taskIsOpen(state, id));
}

function messageIsOnTask(m: UserMessage): boolean {
  return m.taskId !== null || (m.alsoTaskIds ?? []).length > 0;
}

function preview(text: string): string {
  return text.length > USER_MESSAGE_PREVIEW_MAX ? text.slice(0, USER_MESSAGE_PREVIEW_MAX) : text;
}

function enforceUserTextBudget(state: LeadStoreState): void {
  const fullLength = () =>
    state.userMessages.reduce((sum, m) => sum + (m.trimmed ? 0 : m.text.length), 0);
  let total = fullLength();
  for (const m of state.userMessages) {
    if (total <= USER_TEXT_BUDGET) return;
    // Unbound text is still waiting for its task; an authorizing message of an
    // open task is the user's own word for what the Lead may do.
    if (m.trimmed || m.binding === null) continue;
    // The Lead quotes a rule for every task again in each new one, however old the message is.
    if (backsProjectDecision(state, m.id)) continue;
    // A plan_ok is the user's own word for its item's goals.
    if ((authorizes(m) || m.via === "plan_ok") && messageIsOnOpenTask(state, m)) continue;
    const before = m.text.length;
    m.text = preview(m.text);
    m.trimmed = true;
    total -= before - m.text.length;
  }
}

export const ring = {
  history(task: LeadTask, e: HistoryEvent): void {
    task.history.push(e);
    const over = task.history.length - MAX_HISTORY_PER_TASK;
    if (over > 0) {
      task.history.splice(0, over);
      task.historyDropped = (task.historyDropped ?? 0) + over;
    }
  },

  pastLead(state: LeadStoreState, id: string): void {
    state.pastLeadSessionIds = state.pastLeadSessionIds.filter((x) => x !== id);
    state.pastLeadSessionIds.push(id);
    const over = state.pastLeadSessionIds.length - MAX_PAST_LEAD_SESSIONS;
    if (over > 0) state.pastLeadSessionIds.splice(0, over);
  },

  approval(state: LeadStoreState, a: LeadApproval): void {
    makeRoom(state.approvals, MAX_APPROVALS_KEPT, (x) => x.state !== "open");
    state.approvals.push(a);
  },

  needsYou(state: LeadStoreState, n: LeadNeedsYou): void {
    makeRoom(state.needsYou, MAX_NEEDS_YOU_KEPT, (x) => x.resolvedAt !== undefined);
    state.needsYou.push(n);
  },

  /** The row is the only record of its copy, so one whose copy may still be on
   *  disk is never dropped: a full array with nothing else to drop refuses. */
  worker(state: LeadStoreState, w: LeadWorker): void {
    while (state.workers.length >= MAX_WORKERS_STORED) {
      const idx = expendableWorker(state);
      if (idx < 0) {
        throw workersFull();
      }
      state.workers.splice(idx, 1);
    }
    state.workers.push(w);
  },

  /** Whether `worker` would take one more row, for a caller that must not make a copy first and be refused after. */
  workerFits(state: LeadStoreState): boolean {
    return state.workers.length < MAX_WORKERS_STORED || expendableWorker(state) >= 0;
  },

  /** The refusal `worker` would give, before the caller has made a session or stopped another agent. */
  assertWorkerFits(state: LeadStoreState): void {
    if (!ring.workerFits(state)) throw workersFull();
  },

  userMessage(state: LeadStoreState, m: UserMessage): void {
    makeRoom(
      state.userMessages,
      MAX_USER_MESSAGES,
      (x) => messageIsOnTask(x) && !messageIsOnOpenTask(state, x) && !backsProjectDecision(state, x.id),
      (x) => !messageIsOnTask(x) && x.via !== "plan_ok" && !backsProjectDecision(state, x.id),
      (x) => !(x.via === "plan_ok" && messageIsOnOpenTask(state, x)) && !backsProjectDecision(state, x.id),
    );
    state.userMessages.push(m);
    enforceUserTextBudget(state);
  },

  /** An ended decision goes first, then a live one of a closed task, then the
   *  oldest: a full ring never refuses a new one. */
  decision(state: LeadStoreState, d: LeadDecision): void {
    makeRoom(
      state.decisions,
      MAX_DECISIONS_STORED,
      (x) => x.state !== "live",
      (x) => x.taskId !== null && !taskIsOpen(state, x.taskId),
    );
    state.decisions.push(d);
  },

  /** A waiting plan is never the one dropped while an older settled one exists. */
  plan(state: LeadStoreState, p: TodosPlan): void {
    makeRoom(state.todos.plans, MAX_PLANS_KEPT, (x) => x.status !== "waiting");
    state.todos.plans.push(p);
  },

  leftOut(state: LeadStoreState, row: LeadStoreState["todos"]["leftOut"][number]): void {
    makeRoom(state.todos.leftOut, MAX_LEFT_OUT_KEPT);
    state.todos.leftOut.push(row);
  },

  changeSet(state: LeadStoreState, c: TodosChangeSet): void {
    makeRoom(state.todos.changeSets, MAX_CHANGE_SETS_KEPT);
    state.todos.changeSets.push(c);
  },
};

const workersFull = (): LeadRefusal =>
  new LeadRefusal(
    "WORKER_LIMIT",
    `The copies of ${MAX_WORKERS_STORED} agents are stored, so no more can start; the user can mark finished tasks done to free some.`,
  );

/** The row to drop first: gone before stopped, closed tasks before open ones; -1 when every row is needed. */
function expendableWorker(state: LeadStoreState): number {
  const gone = (x: LeadWorker): boolean => x.gone === true;
  const spare = (x: LeadWorker): boolean => !x.wantRunning && !mustKeep(x);
  const closed = (x: LeadWorker): boolean => !taskIsOpen(state, x.taskId);
  for (const pick of [(x: LeadWorker) => gone(x) && closed(x), gone, (x: LeadWorker) => spare(x) && closed(x), spare]) {
    const idx = state.workers.findIndex(pick);
    if (idx >= 0) return idx;
  }
  return -1;
}

/** False for a row in the user's own folder and for the user's own session, which are never the bridge's to remove. */
export function ownsCopy(w: LeadWorker): boolean {
  return w.gone !== true && workerPlace(w) === "copy";
}

/** Without its row nothing would ever remove its copy, or give the user's session back. */
const mustKeep = (w: LeadWorker): boolean => w.gone !== true && workerPlace(w) !== "read_only_folder";

/** Closed tasks that can leave the store, oldest first. */
function prunableTasks(state: LeadStoreState, keep: Iterable<string> = []): LeadTask[] {
  const needed = new Set(keep);
  // A missing dependency never counts as done, so pruning one would hold its open dependent forever.
  for (const t of state.tasks) {
    if (t.closedAt !== undefined) continue;
    for (const id of t.afterTaskIds) needed.add(id);
    if (t.waitingOnTaskId !== undefined) needed.add(t.waitingOnTaskId);
  }
  // Its worker rows go with a task.
  for (const w of state.workers) if (mustKeep(w)) needed.add(w.taskId);
  return state.tasks
    .filter((t) => t.closedAt !== undefined && !needed.has(t.id))
    .sort((a, b) => (a.closedAt ?? 0) - (b.closedAt ?? 0));
}

function pruneFinishedTasks(state: LeadStoreState, mayPrune: MayPrune): void {
  const over = state.tasks.filter((t) => t.closedAt !== undefined).length - MAX_FINISHED_TASKS_KEPT;
  if (over <= 0) return;
  dropTasks(state, prunableTasks(state).filter((t) => mayPrune(state, t)).slice(0, over));
}

/** The oldest closed tasks that must go for `count` new ones to fit; refuses when too few can. Drops nothing itself. */
export function assertTaskRoom(state: LeadStoreState, count: number, keep: Iterable<string> = []): LeadTask[] {
  const over = state.tasks.length + count - MAX_TASKS_STORED;
  if (over <= 0) return [];
  const spare = prunableTasks(state, keep);
  if (spare.length < over) {
    throw new LeadRefusal("TODOS_FULL", `${MAX_TASKS_STORED} tasks are stored; ask the user to mark finished ones done or cancel some.`);
  }
  return spare.slice(0, over);
}

/** Frees space for `count` new tasks. `keep` names tasks the new ones will wait on, which nothing in the store points at yet. */
export function makeTaskRoom(state: LeadStoreState, count = 1, keep: Iterable<string> = []): void {
  dropTasks(state, assertTaskRoom(state, count, keep));
}

function dropTasks(state: LeadStoreState, tasks: readonly LeadTask[]): void {
  if (tasks.length === 0) return;
  const drop = new Set(tasks.map((t) => t.id));
  state.tasks = state.tasks.filter((t) => !drop.has(t.id));
  state.workers = state.workers.filter((w) => !drop.has(w.taskId));
  state.decisions = state.decisions.filter((d) => d.taskId === null || !drop.has(d.taskId));

  const onlyPruned = (ids: readonly (string | undefined)[]): boolean => {
    const named = ids.filter((id): id is string => id !== undefined);
    return named.length > 0 && named.every((id) => drop.has(id));
  };
  const b = state.todos;
  const prunedPlans = new Set(
    b.plans.filter((p) => p.status !== "waiting" && onlyPruned(p.taskIds ?? [])).map((p) => p.id),
  );
  b.plans = b.plans.filter((p) => !prunedPlans.has(p.id));
  b.changeSets = b.changeSets.filter((c) => !onlyPruned([c.finishedTaskId, c.nextUpTaskId]));
  b.leftOut = b.leftOut.filter((l) => !prunedPlans.has(l.planId));
  if (b.replanPending && drop.has(b.replanPending.taskId)) delete b.replanPending;
}

// ---------------------------------------------------------------------------
// Store
// ---------------------------------------------------------------------------

/** Whether a closed task's done record is safe, so the task itself may go. */
export type MayPrune = (state: LeadStoreState, task: LeadTask) => boolean;

export class LeadStore {
  private readonly path: string;
  private readonly io: LeadStoreIo;
  private current: LeadStoreState;
  private unreadableInfo: { reason: "io" | "json" | "shape"; detail: string } | null = null;
  private failing = false;
  private retryTimer: ReturnType<typeof setTimeout> | null = null;

  constructor(
    private readonly abDir: string,
    private readonly projectId: string,
    io?: Partial<LeadStoreIo>,
    private readonly mayPrune: MayPrune = () => true,
  ) {
    this.io = resolveIo(io);
    this.path = leadStorePath(abDir, projectId);
    const load = loadLeadStore(abDir, projectId, this.io);
    if (load.kind === "ok") {
      this.current = load.state;
      if (load.fromPrev) this.setAsideCorruptMain();
    } else {
      this.current = emptyLeadState(projectId);
      if (load.kind === "unreadable") {
        this.unreadableInfo = { reason: load.reason, detail: load.detail };
        logger.error({ projectId, reason: load.reason }, "lead_store_unreadable");
      }
    }
  }

  get unreadable(): { reason: "io" | "json" | "shape"; detail: string } | null {
    return this.unreadableInfo;
  }

  /** A transient read failure (an antivirus or indexer lock) is not a damaged
   *  file: it is retried rather than left to a reset that would throw away an
   *  intact store. Returns true when the store became readable. */
  retryLoad(): boolean {
    if (this.unreadableInfo?.reason !== "io") return false;
    const load = loadLeadStore(this.abDir, this.projectId, this.io);
    if (load.kind === "unreadable") {
      this.unreadableInfo = { reason: load.reason, detail: load.detail };
      return false;
    }
    this.current = load.kind === "ok" ? load.state : emptyLeadState(this.projectId);
    this.unreadableInfo = null;
    if (load.kind === "ok" && load.fromPrev) this.setAsideCorruptMain();
    logger.info({ projectId: this.projectId }, "lead_store_load_recovered");
    return true;
  }

  /** The first write would copy the corrupt main over the only good `.prev`. */
  private setAsideCorruptMain(): void {
    try {
      this.io.rename(this.path, `${this.path}.bad-${this.io.now()}`);
    } catch (err) {
      logger.warn({ projectId: this.projectId, code: errCode(err) }, "lead_store_set_aside_failed");
    }
  }

  get writeFailing(): boolean {
    return this.failing;
  }

  state(): LeadStoreState {
    return this.current;
  }

  mutate<T>(fn: (draft: LeadStoreState) => T, opts: { durable?: boolean } = {}): T {
    if (this.unreadableInfo) {
      throw new LeadRefusal(
        "LEAD_STORE_UNREADABLE",
        "The orchestrator's data could not be read, so nothing can change until the user resets it.",
      );
    }
    const draft = structuredClone(this.current);
    const result = fn(draft);
    pruneFinishedTasks(draft, this.mayPrune);
    const parsed = LeadStoreStateSchema.safeParse(draft);
    if (!parsed.success) {
      logger.error(
        { projectId: this.projectId, paths: parsed.error.issues.slice(0, 8).map((i) => i.path.join(".")) },
        "lead_store_mutation_invalid",
      );
      throw new LeadRefusal("INTERNAL", "That change would have corrupted the orchestrator's data, so it was not applied.");
    }
    this.current = parsed.data;
    this.persist(opts.durable === true);
    return result;
  }

  /** Renames rather than deletes: the unreadable bytes are the only copy of
   *  whatever the user had, and a person may still want to recover them. */
  reset(): void {
    const stamp = this.io.now();
    for (const file of [this.path, `${this.path}.prev`]) {
      try {
        this.io.rename(file, `${file}.bad-${stamp}`);
      } catch (err) {
        if (errCode(err) !== "ENOENT") throw err;
      }
    }
    this.clearRetry();
    this.failing = false;
    this.unreadableInfo = null;
    this.current = emptyLeadState(this.projectId);
    logger.warn({ projectId: this.projectId }, "lead_store_reset");
  }

  /** One last attempt at a write that has been failing, so the newest state is
   *  not dropped with the retry timer. */
  dispose(): void {
    if (this.failing && !this.unreadableInfo) this.tryWrite(false);
    this.clearRetry();
  }

  private persist(durable: boolean): void {
    if (this.tryWrite(durable)) return;
    this.failing = true;
    this.armRetry();
  }

  private tryWrite(durable: boolean): boolean {
    const data = JSON.stringify(this.current);
    const started = this.io.now();
    try {
      mkdirSync(dirname(this.path), { recursive: true });
      if (existsSync(this.path)) {
        // A missing .prev only costs the recovery path, never the write itself.
        try { this.io.copyFile(this.path, `${this.path}.prev`); } catch (err) {
          logger.warn({ projectId: this.projectId, code: errCode(err) }, "lead_store_prev_copy_failed");
        }
      }
      (durable ? this.io.writeFileDurable : this.io.writeFile)(this.path, data);
    } catch (err) {
      logger.warn({ projectId: this.projectId, code: errCode(err) }, "lead_store_write_failed");
      return false;
    }
    this.failing = false;
    this.clearRetry();
    const bytes = Buffer.byteLength(data);
    const ms = this.io.now() - started;
    const slow = ms > STORE_WRITE_WARN_MS || bytes > STORE_WRITE_WARN_BYTES;
    (slow ? logger.warn : logger.info)({ projectId: this.projectId, bytes, ms }, "lead_store_write");
    return true;
  }

  private armRetry(): void {
    if (this.retryTimer) return;
    // The in-memory state is the truth; the disk catches up when it can, and the
    // timer never reloads, because the disk is the stale side.
    this.retryTimer = setTimeout(() => {
      this.retryTimer = null;
      if (this.failing && !this.tryWrite(false)) this.armRetry();
    }, STORE_WRITE_RETRY_MS);
    this.retryTimer.unref?.();
  }

  private clearRetry(): void {
    if (this.retryTimer) clearTimeout(this.retryTimer);
    this.retryTimer = null;
  }
}
