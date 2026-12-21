// Shared by the wire, get_state, the close commands and the service so one rule
// decides when a finished task is closed. Imports no other lead module: tasks.ts
// already imports wire.ts, so the rule cannot live in either.
import { isConflictCode } from "../git";
import {
  citesTask,
  DAY_MS,
  DEFAULT_CLEANUP_AFTER_DAYS,
  type LeadCleanupAfterDays,
  type LeadGit,
  type LeadStoreState,
  type LeadTask,
} from "./contracts";

/** Never `??`: null is the user's "never", not a missing value. */
export function cleanupPeriodDays(state: Pick<LeadStoreState, "lead">): LeadCleanupAfterDays {
  return state.lead ? state.lead.cleanupAfterDays : DEFAULT_CLEANUP_AFTER_DAYS;
}

/** An open approval or an unresolved needs-you row of any kind (including a Lead question and a worker question held with the Lead). */
export function somethingOpenOn(state: Pick<LeadStoreState, "approvals" | "needsYou">, taskId: string): boolean {
  return (
    state.approvals.some((a) => a.state === "open" && a.taskId === taskId) ||
    state.needsYou.some((n) => n.resolvedAt === undefined && n.taskId === taskId)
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
export function autoCloseDueAt(state: Pick<LeadStoreState, "lead" | "approvals" | "needsYou" | "userMessages">, task: LeadTask): number | undefined {
  if (task.state !== "done" && task.state !== "cancelled") return undefined;
  if (task.closedAt !== undefined || task.finishedAt === undefined) return undefined;
  const period = cleanupPeriodDays(state);
  if (period === null || somethingOpenOn(state, task.id)) return undefined;
  return Math.max(task.finishedAt, lastUserWordOn(state, task.id)) + period * DAY_MS;
}

export type CopyState = "clean" | "dirty" | "unreadable";

/**
 * Uncommitted work in a copy. A change that is only line endings is not work: numstat with --ignore-cr-at-eol leaves it out, and --name-only would not.
 * `partlyRemoved` is for a copy whose removal already started: Git deletes files as it goes, so a file that is only missing is not work, while an edit or a new file still is.
 */
export async function copyState(git: LeadGit, cwd: string, partlyRemoved = false): Promise<CopyState> {
  const status = await git(cwd, ["status", "--porcelain=v1", "-uall"]);
  if (status.exitCode !== 0) return "unreadable";
  let staged = false;
  let unstaged = false;
  for (const line of status.stdout.split("\n")) {
    if (line.trim().length === 0) continue;
    const xy = line.slice(0, 2);
    if (xy === "??" || isConflictCode(xy)) return "dirty";
    if (partlyRemoved && xy === " D") continue;
    staged ||= xy[0] !== " ";
    unstaged ||= xy[1] !== " ";
  }
  const diffs = [...(staged ? [["--cached"]] : []), ...(unstaged ? [partlyRemoved ? ["--diff-filter=d"] : []] : [])].map((side) =>
    git(cwd, ["diff", ...side, "--numstat", "--ignore-cr-at-eol", "--no-ext-diff", "--no-textconv"]),
  );
  return (await Promise.all(diffs)).some((d) => d.exitCode !== 0 || d.stdout.trim().length > 0) ? "dirty" : "clean";
}

/** An unreadable copy counts as work. */
export const copyDirty = async (git: LeadGit, cwd: string): Promise<boolean> => (await copyState(git, cwd)) !== "clean";
