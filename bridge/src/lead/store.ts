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
  MAX_WORKERS_STORED,
  MAX_EVIDENCE_KEPT,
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
  type HistoryEvent,
  type LeadApproval,
  type LeadEvidence,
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
    evidence: [],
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
  ["evidence", MAX_EVIDENCE_KEPT],
];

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
    });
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
function makeRoom<T>(rows: T[], cap: number, expendable: (row: T) => boolean): void {
  while (rows.length >= cap) {
    const idx = rows.findIndex(expendable);
    rows.splice(idx >= 0 ? idx : 0, 1);
  }
}

function taskIsOpen(state: LeadStoreState, taskId: string | null): boolean {
  if (taskId === null) return false;
  const task = state.tasks.find((t) => t.id === taskId);
  return task !== undefined && task.closedAt === undefined;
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
    // open task is the evidence its allowed commands rest on.
    if (m.trimmed || m.binding === null) continue;
    if (authorizes(m) && taskIsOpen(state, m.taskId)) continue;
    const before = m.text.length;
    m.text = preview(m.text);
    m.trimmed = true;
    total -= before - m.text.length;
  }
}

function referencedEvidenceIds(state: LeadStoreState): Set<string> {
  const ids = new Set<string>();
  for (const task of state.tasks) {
    for (const goal of task.goals) for (const e of goal.evidence) ids.add(e.evidenceId);
    for (const e of task.finalCheck ?? []) ids.add(e.evidenceId);
  }
  return ids;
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

  evidence(state: LeadStoreState, e: LeadEvidence): void {
    const referenced = referencedEvidenceIds(state);
    makeRoom(state.evidence, MAX_EVIDENCE_KEPT, (x) => !referenced.has(x.id));
    state.evidence.push(e);
  },

  /** A full array must never refuse a new agent: rows of closed tasks go first,
   *  then any stopped row, and only then the oldest. */
  worker(state: LeadStoreState, w: LeadWorker): void {
    const finished = (x: LeadWorker): boolean => !x.wantRunning && x.gone === true && !taskIsOpen(state, x.taskId);
    const idle = (x: LeadWorker): boolean => !x.wantRunning;
    while (state.workers.length >= MAX_WORKERS_STORED) {
      const idx = [finished, idle].reduce(
        (found, pick) => (found >= 0 ? found : state.workers.findIndex(pick)),
        -1,
      );
      state.workers.splice(idx >= 0 ? idx : 0, 1);
    }
    state.workers.push(w);
  },

  userMessage(state: LeadStoreState, m: UserMessage): void {
    makeRoom(state.userMessages, MAX_USER_MESSAGES, (x) => x.taskId !== null && !taskIsOpen(state, x.taskId));
    state.userMessages.push(m);
    enforceUserTextBudget(state);
  },
};

function pruneFinishedTasks(state: LeadStoreState): void {
  const finished = state.tasks.filter((t) => t.closedAt !== undefined);
  const over = finished.length - MAX_FINISHED_TASKS_KEPT;
  if (over <= 0) return;
  const drop = new Set(
    [...finished].sort((a, b) => (a.closedAt ?? 0) - (b.closedAt ?? 0)).slice(0, over).map((t) => t.id),
  );
  state.tasks = state.tasks.filter((t) => !drop.has(t.id));
  state.workers = state.workers.filter((w) => !drop.has(w.taskId));
}

// ---------------------------------------------------------------------------
// Store
// ---------------------------------------------------------------------------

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
        "The lead's data could not be read, so nothing can change until the user resets it.",
      );
    }
    const draft = structuredClone(this.current);
    const result = fn(draft);
    pruneFinishedTasks(draft);
    const parsed = LeadStoreStateSchema.safeParse(draft);
    if (!parsed.success) {
      logger.error(
        { projectId: this.projectId, paths: parsed.error.issues.slice(0, 8).map((i) => i.path.join(".")) },
        "lead_store_mutation_invalid",
      );
      throw new LeadRefusal("INTERNAL", "That change would have corrupted the lead's data, so it was not applied.");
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
