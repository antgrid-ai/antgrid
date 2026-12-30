// Shared by the wire, get_state, the close commands and the service so one rule
// decides when a finished task is closed. Imports no other lead module: tasks.ts
// already imports wire.ts, so the rule cannot live in either.
import { isConflictCode } from "../git";
import {
  isFinished,
  citesTask,
  DAY_MS,
  DEFAULT_CLEANUP_AFTER_DAYS,
  DEFAULT_MARK_DONE_AFTER_DAYS,
  type LeadGit,
  type LeadMarkDoneAfterDays,
  type LeadStoreState,
  type LeadTask,
} from "./contracts";

/** Never `??`: null is the user's "never", not a missing value. */
export function cleanupPeriodDays(state: Pick<LeadStoreState, "lead">): LeadMarkDoneAfterDays {
  if (!state.lead) return DEFAULT_MARK_DONE_AFTER_DAYS;
  if (state.lead.markDoneAfterDays !== undefined) return state.lead.markDoneAfterDays;
  const legacy = state.lead.cleanupAfterDays;
  return legacy === DEFAULT_CLEANUP_AFTER_DAYS ? DEFAULT_MARK_DONE_AFTER_DAYS : legacy;
}

/** Stores the user's period under both keys, so an older bridge or app still reads one it knows. */
export function setCleanupPeriod(state: LeadStoreState, days: LeadMarkDoneAfterDays | typeof DEFAULT_CLEANUP_AFTER_DAYS, at: number): void {
  if (!state.lead) return;
  const before = cleanupPeriodDays(state) ?? Infinity;
  const next = days === DEFAULT_CLEANUP_AFTER_DAYS ? DEFAULT_MARK_DONE_AFTER_DAYS : days;
  state.lead.markDoneAfterDays = next;
  state.lead.cleanupAfterDays = next === DEFAULT_MARK_DONE_AFTER_DAYS ? DEFAULT_CLEANUP_AFTER_DAYS : next;
  // lastPassAt moves too: a pass that finds a long absence would replace this grace with a narrower one.
  if ((next ?? Infinity) < before) state.cleanup = { lastPassAt: at, graceFrom: 0, graceUntil: at + CLEANUP_GRACE_MS };
}

const CLEANUP_GRACE_MS = DAY_MS;
const CLEANUP_ABSENCE_MS = 2 * DAY_MS;

/** Tasks due after this moment came due while no pass ran, so nobody had a chance to look at them. Undefined when passes ran as usual. */
export function unseenSince(state: Pick<LeadStoreState, "cleanup">, at: number): number | undefined {
  if (!state.cleanup) return 0;
  return at - state.cleanup.lastPassAt > CLEANUP_ABSENCE_MS ? state.cleanup.lastPassAt : undefined;
}

/** Records that a cleanup pass starts now, giving what came due unseen a day of grace. */
export function notePassStart(state: LeadStoreState, at: number): void {
  const from = unseenSince(state, at);
  const prev = state.cleanup;
  if (from !== undefined) {
    // A grace that had not run out when passes stopped was never fully given, so what it covered is covered again.
    const unspent = prev?.graceUntil !== undefined && prev.graceUntil > prev.lastPassAt;
    const graceFrom = unspent ? Math.min(prev.graceFrom ?? 0, from) : from;
    state.cleanup = { lastPassAt: at, graceFrom, graceUntil: at + CLEANUP_GRACE_MS };
  }
  else if (prev?.graceUntil !== undefined && prev.graceUntil > at) prev.lastPassAt = at;
  else state.cleanup = { lastPassAt: at };
}

/** An open approval, or an unresolved needs-you row that is more than the orchestrator asking how the work should end or a card about cleanup itself. */
export function somethingOpenOn(state: Pick<LeadStoreState, "approvals" | "needsYou">, taskId: string): boolean {
  return (
    state.approvals.some((a) => a.state === "open" && a.taskId === taskId) ||
    state.needsYou.some((n) => n.resolvedAt === undefined && n.taskId === taskId && n.kind !== "lead_question" && n.kind !== "cleanup_held")
  );
}

/** The user's newest act on a task: a message citing it or an answer to one of its cards. An answer waits for the Lead, so the period must not run out before the Lead has acted on it. */
export function lastUserWordOn(state: Pick<LeadStoreState, "approvals" | "needsYou" | "userMessages">, taskId: string): number {
  let at = 0;
  for (const m of state.userMessages) if (citesTask(m, taskId)) at = Math.max(at, m.at);
  for (const n of state.needsYou) if (n.taskId === taskId && n.resolvedAt !== undefined) at = Math.max(at, n.resolvedAt);
  for (const a of state.approvals) if (a.taskId === taskId && a.answeredAt !== undefined) at = Math.max(at, a.answeredAt);
  return at;
}

/** When the cleanup timer will close this task, if it will. Busy and live workers are moments, not holds, so they are left to the timer. */
export function autoCloseDueAt(state: Pick<LeadStoreState, "lead" | "approvals" | "needsYou" | "userMessages" | "cleanup">, task: LeadTask): number | undefined {
  if (!isFinished(task)) return undefined;
  if (task.closedAt !== undefined || task.finishedAt === undefined) return undefined;
  const period = cleanupPeriodDays(state);
  if (period === null || somethingOpenOn(state, task.id)) return undefined;
  const due = Math.max(task.finishedAt, lastUserWordOn(state, task.id)) + period * DAY_MS;
  const until = state.cleanup?.graceUntil;
  return until !== undefined && due > (state.cleanup?.graceFrom ?? 0) ? Math.max(due, until) : due;
}

export type CopyState = "clean" | "dirty" | "unreadable";

/**
 * Uncommitted work in a copy. A change that is only line endings is not work: numstat with --ignore-cr-at-eol leaves it out, and --name-only would not.
 * `partlyRemoved` is for a copy whose removal already started: Git deletes files as it goes, so a file that is only missing is not work, while an edit or a new file still is.
 */
export async function copyState(git: LeadGit, cwd: string, partlyRemoved = false): Promise<CopyState> {
  const status = await git(cwd, ["status", "--porcelain=v1", "-uall"]);
  if (status.exitCode !== 0) return "unreadable";
  const codes = status.stdout.split("\n").filter((line) => line.trim().length > 0).map((line) => line.slice(0, 2));
  return changesState(git, cwd, codes, partlyRemoved);
}

async function sideHasWork(git: LeadGit, cwd: string, side: readonly string[]): Promise<boolean> {
  const diff = async (format: string): Promise<string | null> => {
    const r = await git(cwd, ["diff", ...side, format, "--ignore-cr-at-eol", "--no-ext-diff", "--no-textconv"]);
    return r.exitCode === 0 ? r.stdout.trim() : null;
  };
  const counts = await diff("--numstat");
  if (counts === null) return true;
  if (counts === "") return false;
  if (counts.split("\n").some((line) => !line.startsWith("-\t-\t"))) return true;
  // numstat also lists a binary file whose timestamp changed and content did not (see git-spawn.ts); the patch leaves it out.
  return (await diff("--patch")) !== "";
}

/** The same answer for a caller that has read the status already, from its two-letter codes. */
export async function changesState(git: LeadGit, cwd: string, codes: readonly string[], partlyRemoved: boolean): Promise<CopyState> {
  let staged = false;
  let unstaged = false;
  for (const xy of codes) {
    if (xy === "??" || isConflictCode(xy)) return "dirty";
    if (partlyRemoved && xy === " D") continue;
    staged ||= xy[0] !== " ";
    unstaged ||= xy[1] !== " ";
  }
  const sides = [...(staged ? [["--cached"]] : []), ...(unstaged ? [partlyRemoved ? ["--diff-filter=d"] : []] : [])];
  return (await Promise.all(sides.map((side) => sideHasWork(git, cwd, side)))).includes(true) ? "dirty" : "clean";
}

/** An unreadable copy counts as work. */
export const copyDirty = async (git: LeadGit, cwd: string): Promise<boolean> => (await copyState(git, cwd)) !== "clean";
