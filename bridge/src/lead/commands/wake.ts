// A wake is the Lead's note to itself: Antgrid says so when the time comes and
// does nothing else. It never starts, restarts or resumes a session, and the
// note allows nothing.

import { isFinished, LeadRefusal, type LeadStoreState } from "../contracts";
import type { LeadCtx } from "../service";
import { findTask, hist, requireUser, type Actor, type Result } from "./tasks";

type WakeInput =
  | { op: "set"; taskId: string; afterMinutes: number; note: string }
  | { op: "clear"; taskId: string };

const UNSAFE_TEXT_RE = /[\u0000-\u001f\u007f-\u009f\u200e\u200f\u202a-\u202e\u2066-\u2069]/;
const MS_PER_MINUTE = 60_000;

/** A task that is running, queued or paused has something to check back on; a to-do item has not started. */
const wakeable = (t: LeadStoreState["tasks"][number]): boolean =>
  (t.state === "working" || t.state === "paused" || t.state === "queued") && t.closedAt === undefined;

export async function wakeMe(ctx: LeadCtx, actor: Actor, i: WakeInput): Promise<Result> {
  if (actor !== "lead") throw new LeadRefusal("NOT_THE_LEAD", "Only the orchestrator can set a wake.");
  const note = i.op === "set" ? i.note.replace(/\s+/g, " ").trim() : "";
  if (i.op === "set" && (note === "" || UNSAFE_TEXT_RE.test(note))) {
    throw new LeadRefusal("INVALID_ARGUMENT", "The note must be plain text.");
  }
  const out = await ctx.mutate((d) => {
    const task = findTask(d, i.taskId);
    if (isFinished(task)) throw new LeadRefusal("TASK_FINISHED", "This task is finished.");
    if (!wakeable(task)) {
      throw new LeadRefusal("TASK_NOT_ACTIVE", "This task has not started. A wake is kept only for a queued, working or paused task.");
    }
    const at = ctx.now();
    if (i.op === "clear") {
      const had = task.wake !== undefined;
      if (had) {
        delete task.wake;
        hist(task, at, "wake_cleared", "The orchestrator's wake was cleared.");
      }
      return { cleared: had };
    }
    const replaced = task.wake !== undefined;
    const dueAt = at + i.afterMinutes * MS_PER_MINUTE;
    task.wake = { dueAt, note, setAt: at };
    hist(task, at, "wake_set", `The orchestrator set a wake: ${note}`);
    return { dueAt, replaced };
  });
  ctx.idleTold.delete(i.taskId);
  return out;
}

/** The user's way to stop a pending wake; the Lead's own is `wake_me` with op clear. */
export async function cancelWake(ctx: LeadCtx, actor: Actor, i: { taskId: string }): Promise<Result> {
  requireUser(actor, "cancel the orchestrator's wake");
  const gone = await ctx.mutate((d) => {
    const task = findTask(d, i.taskId);
    if (task.wake === undefined) return null;
    const note = task.wake.note;
    delete task.wake;
    hist(task, ctx.now(), "wake_cleared", "The user cancelled the orchestrator's wake.");
    return { title: task.title, note };
  });
  ctx.idleTold.delete(i.taskId);
  // The Lead learns the wake was removed on purpose, so a missing wake is not read as lost.
  if (gone) ctx.event("wake_cancelled", { t: gone.title, note: gone.note }, [i.taskId]);
  return { cleared: gone !== null };
}

/** Pure, so the service can run it inside every write: any path that finishes,
 *  cancels or closes a task drops its wake without each command remembering to.
 *  A pause keeps it: the Lead may be waiting on exactly what the user paused for. */
export function clearWakesOffUnfinished(d: LeadStoreState, now: number): void {
  for (const t of d.tasks) {
    if (t.wake === undefined) continue;
    if (wakeable(t)) continue;
    delete t.wake;
    hist(t, now, "wake_cleared", "The orchestrator's wake was cleared.");
  }
}

/** Tells the Lead about each due wake once, then forgets it. A stopped or
 *  unavailable Lead keeps the line queued, so nothing is lost while it is away. */
export async function fireDueWakes(ctx: LeadCtx): Promise<void> {
  const at = ctx.now();
  const due = (t: LeadStoreState["tasks"][number]): boolean =>
    wakeable(t) && t.wake !== undefined && t.wake.dueAt <= at;
  // Every tick comes through here; a write that changes nothing would still push a frame.
  if (!ctx.read().tasks.some(due)) return;
  const fired = await ctx.mutate((d) => {
    const out: { id: string; title: string; note: string }[] = [];
    for (const t of d.tasks) {
      if (!due(t)) continue;
      out.push({ id: t.id, title: t.title, note: t.wake!.note });
      delete t.wake;
      hist(t, at, "wake_fired", "The orchestrator's wake came due.");
    }
    return out;
  });
  for (const f of fired) {
    ctx.idleTold.delete(f.id);
    ctx.event("wake_due", { t: f.title, note: f.note }, [f.id]);
  }
}

export function nextWakeAt(state: LeadStoreState): number | undefined {
  let next: number | undefined;
  for (const t of state.tasks) {
    // A wake that cannot fire would re-arm the timer at zero forever.
    if (t.wake === undefined || !wakeable(t)) continue;
    if (next === undefined || t.wake.dueAt < next) next = t.wake.dueAt;
  }
  return next;
}
