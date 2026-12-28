import { LeadRefusal, type LeadNeedsYou, type LeadStoreState, type LeadTask } from "./contracts";
import { stopAt } from "./stops";
import { firstUnfinishedDep } from "./todo-order";

/** Open cards that stop a task's agents until the user answers. A question the
 *  Lead still holds is not one: the user has not been asked yet. */
export const BLOCKING_NEEDS_YOU: ReadonlySet<LeadNeedsYou["kind"]> = new Set([
  "approval",
  "worker_question",
  "worker_failed",
  "worker_exited",
]);

/** The one definition of a taken slot, shared by slot assignment and anything that reports on slots. */
export function holdsSlot(d: LeadStoreState, t: LeadTask): boolean {
  if (t.state !== "working" || t.hold) return false;
  // At a stop only the user can end, or one the Lead asked them about, the agent waits for them as it does on a card.
  const stop = stopAt(t)?.stop;
  if (stop?.kind === "user") return false;
  if (stop && d.needsYou.some((n) => n.resolvedAt === undefined && n.taskId === t.id && n.kind === "lead_question")) return false;
  return !d.needsYou.some(
    (n) =>
      n.resolvedAt === undefined &&
      n.taskId === t.id &&
      BLOCKING_NEEDS_YOU.has(n.kind) &&
      !(n.kind === "worker_question" && n.waitsOn === "lead"),
  );
}

/** Only a finished dependency unblocks: one that was cancelled, dropped or deleted keeps the task waiting for the Lead or the user. */
export function depBlocked(d: Pick<LeadStoreState, "tasks">, t: Pick<LeadTask, "afterTaskIds">): boolean {
  return t.afterTaskIds.some((id) => d.tasks.find((x) => x.id === id)?.state !== "done");
}

/** A dependency that can no longer finish, so naming it as merely awaited would mislead. No `title` when the task no longer exists. */
export function deadDep(d: Pick<LeadStoreState, "tasks">, ids: readonly string[]): { title?: string } | undefined {
  for (const id of ids) {
    const dep = d.tasks.find((x) => x.id === id);
    if (!dep) return {};
    if (dep.state === "cancelled") return { title: dep.title };
  }
  return undefined;
}

/** What a waiting task waits for in vain: a queued task's dependency, or the task a paused one was held for. */
export function goneWait(d: Pick<LeadStoreState, "tasks">, t: LeadTask): { title?: string } | undefined {
  if (t.state === "queued") return deadDep(d, t.afterTaskIds);
  if (t.state === "paused" && t.waitingOnTaskId !== undefined) return deadDep(d, [t.waitingOnTaskId]);
  return undefined;
}

/** True when `from` waits on `target`, through dependencies or through a paused task's declared wait. */
export function waitReaches(d: Pick<LeadStoreState, "tasks">, from: string, target: string): boolean {
  const byId = new Map(d.tasks.map((t) => [t.id, t]));
  const seen = new Set<string>();
  const stack = [from];
  while (stack.length > 0) {
    const id = stack.pop()!;
    if (id === target) return true;
    if (seen.has(id)) continue;
    seen.add(id);
    const t = byId.get(id);
    if (!t) continue;
    stack.push(...t.afterTaskIds);
    if (t.state === "paused" && t.waitingOnTaskId !== undefined) stack.push(t.waitingOnTaskId);
  }
  return false;
}

/** A declared wait needs a task that exists and would not close a loop (a deadlock). Whatever state that task is in is a fact for the pause result, not a reason to refuse. */
export function checkDeclaredWait(d: LeadStoreState, taskId: string, awaitedId: string): LeadTask {
  if (awaitedId === taskId) throw new LeadRefusal("BAD_DEPENDENCY", "A task cannot wait for itself.");
  const on = d.tasks.find((t) => t.id === awaitedId);
  if (!on) throw new LeadRefusal("BAD_DEPENDENCY", `There is no task ${awaitedId} to wait for.`);
  if (waitReaches(d, awaitedId, taskId)) throw new LeadRefusal("BAD_DEPENDENCY", "That would make the tasks wait on each other.");
  return on;
}

/** What the state of the awaited task means for the wait, stated as a fact. Only a done task ends a wait. */
export function declaredWaitFact(on: Pick<LeadTask, "title" | "state">): string | undefined {
  if (on.state === "done") return `Task "${on.title}" is already done, so the wait is over.`;
  if (on.state === "draft") return `Task "${on.title}" has not started yet; the wait ends only after it is started and done.`;
  if (on.state === "cancelled") return `Task "${on.title}" is cancelled, so the wait cannot end; this task stays paused until it is resumed.`;
  return undefined;
}

/** True when a paused task's declared wait is over: the task it waited for is done. */
export function declaredWaitEnded(d: Pick<LeadStoreState, "tasks">, t: LeadTask): boolean {
  if (t.state !== "paused" || t.closedAt !== undefined || t.waitingOnTaskId === undefined) return false;
  return d.tasks.find((x) => x.id === t.waitingOnTaskId)?.state === "done";
}

export interface SlotUsage {
  used: number;
  limit: number;
  /** Tasks holding a slot now, in the order the owner made them. */
  holders: LeadTask[];
}

export function slotUsage(d: LeadStoreState): SlotUsage {
  const holders = d.tasks.filter((t) => holdsSlot(d, t)).sort((a, b) => a.order - b.order);
  return { used: holders.length, limit: d.lead?.concurrency ?? 1, holders };
}

export const slotsText = (u: Pick<SlotUsage, "used" | "limit">): string => `${u.used} of ${u.limit} in use`;

/** When a holder's agent last reported, from the workers' own record; undefined when none has. */
export function lastReportAt(d: Pick<LeadStoreState, "workers">, taskId: string): number | undefined {
  let at: number | undefined;
  for (const w of d.workers) {
    if (w.taskId !== taskId || w.gone || w.lastReportAt === undefined) continue;
    if (at === undefined || w.lastReportAt > at) at = w.lastReportAt;
  }
  return at;
}

export type QueuedCause =
  | { cause: "dependency"; on: string }
  | { cause: "orchestrator_paused" }
  | { cause: "no_free_slot" };

/** Why a queued task has not started: what it waits on, a paused orchestrator, or full slots. */
export function queuedCause(d: LeadStoreState, t: LeadTask): QueuedCause {
  if (depBlocked(d, t)) {
    const dead = deadDep(d, t.afterTaskIds);
    if (dead) {
      // Clipped first: the Lead's line cuts a name at 60, which would drop the mark.
      return { cause: "dependency", on: dead.title === undefined ? "a task that was removed" : `${dead.title.slice(0, 48)} (cancelled)` };
    }
    return { cause: "dependency", on: firstUnfinishedDep(d, t)!.title };
  }
  if (d.lead?.status !== "running") return { cause: "orchestrator_paused" };
  return { cause: "no_free_slot" };
}
