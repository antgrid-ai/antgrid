// The record of closed tasks: one JSON line per task beside the store, kept after
// the store has pruned the task itself. Append-only, so no write can lose a row
// already there, and separate from lead.json, so a reset leaves it alone.

import { appendFileSync, mkdirSync, readFileSync } from "node:fs";
import { dirname, join } from "node:path";
import { logger } from "../logger";
import { DONE_BRANCHES_MAX, DONE_BRANCH_TEXT_MAX, LeadDoneRecordSchema, type LeadDonePage, type LeadDoneRecord, type LeadStoreState, type LeadTask } from "./contracts";
import { leadStorePath, ownsCopy } from "./store";

const TIMER_CLOSE_PREFIX = "Closed by itself";
export const timerCloseText = (days: number): string => `${TIMER_CLOSE_PREFIX} ${days} ${days === 1 ? "day" : "days"} after it finished.`;

/** Branch names as a stored row keeps them: no empty or repeated ones, clipped. */
export const branchTexts = (values: readonly string[], max = DONE_BRANCHES_MAX): string[] =>
  [...new Set(values.filter((v) => v.length > 0).map((v) => v.slice(0, DONE_BRANCH_TEXT_MAX)))].slice(0, max);

/** Branches of the task's agents whose copies are still there. */
export const liveBranches = (state: Pick<LeadStoreState, "workers">, taskId: string): string[] =>
  state.workers.flatMap((w) => (w.taskId === taskId && !w.gone && w.branch ? [w.branch] : []));

/** The branch a session of the user's was on when it was given back, which the close leaves alone. */
export const handedOverBranch = (task: Pick<LeadTask, "handOver">): string[] => (task.handOver?.branch ? [task.handOver.branch] : []);

/** Branches the task's work was merged into, by its done merge goals. */
export const mergedTargets = (task: Pick<LeadTask, "goals">): string[] =>
  task.goals.flatMap((g) => (g.proof.kind === "merge" && g.state === "done" ? [g.proof.into] : []));

export function doneLogPath(abDir: string, projectId: string): string {
  return join(dirname(leadStorePath(abDir, projectId)), "lead-done.jsonl");
}

/** Copies the close did not delete. Agents that shared one copy count once. */
function copiesLeft(state: Pick<LeadStoreState, "workers">, taskId: string): number {
  return new Set(state.workers.filter((w) => w.taskId === taskId && ownsCopy(w)).map((w) => w.profile.checkoutPath)).size;
}

/** The row for a closed task, or undefined for one that was never work: a dismissed to-do, or a draft or queued task that never started. */
export function doneRecordFor(state: Pick<LeadStoreState, "workers">, task: LeadTask): LeadDoneRecord | undefined {
  if (task.closedAt === undefined || (task.state !== "done" && task.state !== "cancelled")) return undefined;
  if (task.startedAt === undefined || task.todos?.dropped) return undefined;
  const live = task.goals.filter((g) => g.state !== "dropped");
  const copiesKept = copiesLeft(state, task.id);
  // Absent on a task an earlier version closed.
  const branches = task.branchesLeft ?? [...liveBranches(state, task.id), ...handedOverBranch(task)];
  const closedBy =
    task.closedBy ?? (task.history.some((h) => h.kind === "task_closed" && h.text.startsWith(TIMER_CLOSE_PREFIX)) ? "timer" : undefined);
  return {
    id: task.id,
    title: task.title,
    ...(task.doneSummary !== undefined ? { summary: task.doneSummary.slice(0, 120) } : {}),
    state: task.state,
    finishedAt: task.finishedAt ?? task.closedAt,
    closedAt: task.closedAt,
    ...(closedBy !== undefined ? { closedBy } : {}),
    n: live.filter((g) => g.state === "done").length,
    m: live.length,
    branches: branchTexts(branches),
    mergedInto: branchTexts(mergedTargets(task), 5),
    ...(task.pr ? { pr: task.pr.url } : {}),
    ...(task.noBranch ? { noBranch: true as const } : {}),
    ...(task.handOver?.step === "running" || task.handOver?.step === "released" ? { handedOver: true as const } : {}),
    ...(task.handOver?.takenBack && task.state === "cancelled" ? { takenBack: true as const } : {}),
    ...(task.answeredAt !== undefined ? { answer: true as const } : {}),
    ...(task.changes ? { changes: task.changes } : {}),
    ...(copiesKept > 0 ? { copiesKept } : {}),
  };
}

export interface DoneLogIo {
  readFile(path: string): string;
  appendFile(path: string, data: string): void;
}

const defaultIo: DoneLogIo = {
  readFile: (p) => readFileSync(p, "utf8"),
  appendFile: (p, data) => {
    mkdirSync(dirname(p), { recursive: true });
    appendFileSync(p, data, { mode: 0o600 });
  },
};

export class LeadDoneLog {
  private readonly path: string;
  private readonly io: DoneLogIo;
  /** Null until the file has been read; a read that failed is tried again. */
  private rows: Map<string, LeadDoneRecord> | null = null;
  /** Newest first; rebuilt after an append. */
  private sorted: LeadDoneRecord[] | null = null;
  /** The file may end in half a line, which would swallow the next one. */
  private torn = false;
  private failing = false;

  constructor(abDir: string, private readonly projectId: string, io: Partial<DoneLogIo> = {}) {
    this.path = doneLogPath(abDir, projectId);
    this.io = { ...defaultIo, ...io };
  }

  get count(): number {
    return this.load()?.size ?? 0;
  }

  page(offset: number, limit: number): LeadDonePage {
    const rows = this.load();
    if (!rows) return { rows: [], total: 0 };
    this.sorted ??= [...rows.values()].reverse().sort((a, b) => b.closedAt - a.closedAt);
    return { rows: this.sorted.slice(offset, offset + limit), total: rows.size };
  }

  /** Appends every closed task the record does not have yet. False when one could not be written: it is logged and the next call tries again. */
  reconcile(state: Pick<LeadStoreState, "tasks" | "workers">): boolean {
    const rows = this.load();
    if (!rows) return false;
    for (const task of state.tasks) {
      // Compared by closing time: a task whose close the store lost is closed again later.
      if (task.closedAt === undefined) continue;
      const known = rows.get(task.id);
      if (known?.closedAt === task.closedAt) {
        // A copy the close had to leave can be removed later.
        if (known.copiesKept === undefined) continue;
        const left = copiesLeft(state, task.id);
        if (left >= known.copiesKept) continue;
        const { copiesKept: _, ...rest } = known;
        // A branch can go with its copy, and the record must not name one that did.
        const branches = task.branchesLeft ?? rest.branches;
        if (!this.append(rows, { ...rest, branches, ...(left > 0 ? { copiesKept: left } : {}) })) return false;
        continue;
      }
      const record = doneRecordFor(state, task);
      if (!record) continue;
      const parsed = LeadDoneRecordSchema.safeParse(record);
      if (parsed.success && !this.append(rows, parsed.data)) return false;
    }
    return true;
  }

  /** Whether nothing would be lost if the store dropped this closed task: its close is recorded, or it never gets a row. */
  holds(state: Pick<LeadStoreState, "workers">, task: LeadTask): boolean {
    const rows = this.load();
    if (!rows) return false;
    if (rows.get(task.id)?.closedAt === task.closedAt) return true;
    return !LeadDoneRecordSchema.safeParse(doneRecordFor(state, task)).success;
  }

  private append(rows: Map<string, LeadDoneRecord>, record: LeadDoneRecord): boolean {
    try {
      this.io.appendFile(this.path, `${this.torn ? "\n" : ""}${JSON.stringify(record)}\n`);
    } catch (err) {
      this.torn = true;
      this.warnOnce(err, "lead_done_append_failed");
      return false;
    }
    this.torn = false;
    this.failing = false;
    // Re-inserted, so a later row sorts as later than one closed in the same millisecond.
    rows.delete(record.id);
    rows.set(record.id, record);
    this.sorted = null;
    return true;
  }

  private load(): Map<string, LeadDoneRecord> | null {
    if (this.rows) return this.rows;
    let text = "";
    try {
      text = this.io.readFile(this.path);
    } catch (err) {
      if ((err as NodeJS.ErrnoException).code !== "ENOENT") {
        this.warnOnce(err, "lead_done_read_failed");
        return null;
      }
    }
    const rows = new Map<string, LeadDoneRecord>();
    let skipped = 0;
    for (const line of text.split("\n")) {
      if (line.trim().length === 0) continue;
      const record = parseLine(line);
      if (!record) {
        skipped += 1;
        continue;
      }
      rows.delete(record.id);
      rows.set(record.id, record);
    }
    if (skipped > 0) logger.warn({ projectId: this.projectId, skipped }, "lead_done_lines_skipped");
    this.torn = text.length > 0 && !text.endsWith("\n");
    this.rows = rows;
    return rows;
  }

  /** Every store write tries again, so a lasting failure is logged only when it starts. */
  private warnOnce(err: unknown, event: string): void {
    if (this.failing) return;
    this.failing = true;
    logger.warn({ projectId: this.projectId, code: (err as NodeJS.ErrnoException | undefined)?.code }, event);
  }
}

function parseLine(line: string): LeadDoneRecord | undefined {
  try {
    const parsed = LeadDoneRecordSchema.safeParse(JSON.parse(line));
    return parsed.success ? parsed.data : undefined;
  } catch {
    return undefined;
  }
}
