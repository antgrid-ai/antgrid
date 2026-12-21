// Shared by the wire, get_state, the close commands and the service so one rule
// decides when a finished task is closed. Imports only contracts: tasks.ts
// already imports wire.ts, so the rule cannot live in either.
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

/** Uncommitted work in a copy. A change that is only line endings is not work: numstat with --ignore-cr-at-eol leaves it out, and --name-only would not. An unreadable answer counts as work. */
export async function copyDirty(git: LeadGit, cwd: string): Promise<boolean> {
  const status = await git(cwd, ["status", "--porcelain=v1", "-uall"]);
  if (status.exitCode !== 0) return true;
  for (const line of status.stdout.split("\n")) {
    if (line.trim().length === 0) continue;
    const xy = line.slice(0, 2);
    if (xy === "??" || xy.includes("U") || xy === "AA" || xy === "DD") return true;
  }
  for (const staged of [false, true]) {
    const diff = await git(cwd, ["diff", ...(staged ? ["--cached"] : []), "--numstat", "--ignore-cr-at-eol", "--no-ext-diff", "--no-textconv"]);
    if (diff.exitCode !== 0 || diff.stdout.trim().length > 0) return true;
  }
  return false;
}
