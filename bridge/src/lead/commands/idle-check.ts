// A Lead that ends a turn with a working task and nothing running for it would
// otherwise leave the task waiting on nobody. This tells it once per idle
// period. It starts nothing and writes nothing: a Lead that only acknowledges
// must not be able to loop with it.

import type { LeadStoreState, LeadTask } from "../contracts";
import type { LeadCtx } from "../service";
import { waitingArg } from "../lead-advert";

function coveredByWorker(ctx: LeadCtx, state: LeadStoreState, task: LeadTask, queuedFor: ReadonlySet<string>): boolean {
  return state.workers.some((w) => {
    if (w.taskId !== task.id || w.gone || !ctx.deps.sessions.isRunning(w.sessionId)) return false;
    return (
      w.inControl !== undefined ||
      !ctx.deps.delivery.busDeliverable(w.sessionId) ||
      queuedFor.has(w.sessionId) ||
      (ctx.reportsPending.get(w.sessionId) ?? 0) > 0
    );
  });
}

function isCovered(ctx: LeadCtx, state: LeadStoreState, task: LeadTask, queuedFor: ReadonlySet<string>): boolean {
  return (
    task.wake !== undefined ||
    task.busy !== undefined ||
    task.handOver?.step === "waiting" ||
    state.needsYou.some((n) => n.taskId === task.id && n.resolvedAt === undefined) ||
    state.approvals.some((a) => a.taskId === task.id && a.state === "open") ||
    coveredByWorker(ctx, state, task, queuedFor)
  );
}

/** Runs only after a finished Lead turn. */
export function runIdleCheck(ctx: LeadCtx): void {
  const state = ctx.read();
  const lead = state.lead;
  if (!lead || lead.status !== "running" || !ctx.leadAvailable()) return;
  // Another turn follows anyway, and it will see the task as it stands then.
  if (ctx.outbox.lines.some((l) => l.sessionId === lead.sessionId)) return;

  const queuedFor = new Set(ctx.outbox.lines.map((l) => l.sessionId));
  for (const task of state.tasks) {
    if (task.state !== "working" || task.closedAt !== undefined || task.hold) continue;
    if (ctx.idleTold.has(task.id) || isCovered(ctx, state, task, queuedFor)) continue;
    ctx.idleTold.add(task.id);
    ctx.event("nothing_running", { t: task.title, ...waitingArg(state) }, [task.id]);
  }
}
