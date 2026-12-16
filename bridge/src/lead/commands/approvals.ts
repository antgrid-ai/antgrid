// Approvals and the user's answers to the bridge's questions. Answering is the
// user's act alone: every entry here refuses actor "lead" before it reads
// anything.

import {
  LeadRefusal,
  type LeadNeedsYou,
  type LeadNeedsYouKind,
  type LeadTask,
  type WorkerPermissionInfo,
} from "../contracts";
import { leadLineDigest } from "../outbound-gate";
import type { LeadCtx } from "../service";
import { LEAD_EVENT, TASK_DONE_REPLAN_TAIL } from "../templates";
import { answerWorkerPrompt, approvalForPrompt } from "../worker-approvals";
import {
  assignSlots,
  cancelTask,
  findTask,
  hist,
  isFinished,
  notBusy,
  openApproval,
  openNeedsYou,
  raiseNeedsYou,
  requireUser,
  resolveNeedsYou,
  stopWorkerSessions,
  unfinished,
  withdrawApprovals,
  type Actor,
  type Result,
} from "./tasks";
import { answerLeadQuestion } from "./ask-user";
import { onTaskFinishedForTodos } from "./todos";
import { answerWorkerQuestion, takeQuestion } from "./questions";
import { clearWorkerFailed, handToFresh, restartLead, restartWorker, retryCleanup, sendThroughGate } from "./workers";

// ---------------------------------------------------------------------------
// Lead tools
// ---------------------------------------------------------------------------

export async function describeApproval(
  ctx: LeadCtx,
  actor: Actor,
  input: { approvalId: string; question: string; touches?: string; blocksText?: string },
): Promise<Result> {
  if (actor !== "lead") throw new LeadRefusal("NOT_THE_LEAD", "Only the lead describes approvals.");
  return ctx.mutate((d) => {
    const a = d.approvals.find((x) => x.id === input.approvalId);
    if (!a) throw new LeadRefusal("UNKNOWN_APPROVAL", `There is no approval ${input.approvalId}.`);
    // The user often answers before the Lead's turn runs; that is not an error worth a reply.
    if (a.state !== "open") return { described: false, reason: "already_answered" };
    // The Lead's own request is shown as the vendor raised it; the Lead has no say in its wording.
    if (a.kind === "lead_prompt") throw new LeadRefusal("INVALID_ARGUMENT", "That approval is your own request; the user sees it as it was raised.");
    a.question = input.question;
    if (input.touches !== undefined) a.touches = input.touches;
    if (input.blocksText !== undefined) a.blocksText = input.blocksText;
    return {};
  });
}

// ---------------------------------------------------------------------------
// Answering an approval
// ---------------------------------------------------------------------------

export async function answerApproval(
  ctx: LeadCtx,
  actor: Actor,
  input: { approvalId: string; decision: "deny" | "approve_once" },
): Promise<Result> {
  requireUser(actor, "answer an approval");
  const before = ctx.read().approvals.find((a) => a.id === input.approvalId);
  if (!before) throw new LeadRefusal("UNKNOWN_APPROVAL", `There is no approval ${input.approvalId}.`);
  if (before.state !== "open") {
    throw new LeadRefusal("ALREADY_ANSWERED", "That was already answered.", { state: before.state });
  }
  let option: { optionId: string } | undefined;
  if (before.kind === "worker_prompt" || before.kind === "lead_prompt") {
    const options = ctx.promptOptions.get(before.id);
    if (!options || !before.permission) {
      await ctx.mutate((d) => withdrawOne(d, before.id, ctx.now()));
      throw new LeadRefusal("ALREADY_ANSWERED", "The agent no longer waits for this answer.", { state: "withdrawn" });
    }
    option = answerWorkerPrompt(input.decision, options);
  }

  const decided = await ctx.mutate((d) => {
    const a = d.approvals.find((x) => x.id === before.id)!;
    if (a.state !== "open") throw new LeadRefusal("ALREADY_ANSWERED", "That was already answered.", { state: a.state });
    const at = ctx.now();
    const task = d.tasks.find((t) => t.id === a.taskId);
    a.state = input.decision === "deny" ? "denied" : "approved_once";
    a.answeredAt = at;
    a.answeredBy = "app";
    resolveNeedsYou(d, at, (n) => n.approvalId === a.id);
    if (task) {
      hist(task, at, "approval_answered", `${a.state.replace("_", " ")}: ${a.command}`.slice(0, 200));
    }
    return { taskTitle: task?.title ?? "", kind: a.kind, workerId: a.workerId, taskId: a.taskId, lineText: a.lineText, command: a.command };
  });

  // The worker already has the user's answer and the card shows the command, so only an
  // answer about a hard line is news that needs its turn.
  const prompt = decided.kind === "worker_prompt" || decided.kind === "lead_prompt";
  if (!prompt && decided.taskId) {
    const phrase = input.decision === "deny" ? "denied" : "approved once";
    ctx.event("approval_answered", { t: decided.taskTitle, command: decided.command, decision: phrase }, [decided.taskId]);
  }

  if (prompt && option && before.permission && decided.workerId) {
    ctx.deps.answerPermission(decided.workerId, before.permission.permissionId, option.optionId);
    ctx.promptOptions.delete(before.id);
  }
  if (decided.kind === "hard_line" && input.decision !== "deny" && decided.lineText && decided.workerId && decided.taskId) {
    ctx.approvedLines.add(leadLineDigest(decided.lineText));
    const task = findTask(ctx.read(), decided.taskId);
    try {
      await sendThroughGate(ctx, task.id, decided.workerId, decided.lineText);
    } finally {
      // One use only: a second identical line must be approved again.
      ctx.approvedLines.delete(leadLineDigest(decided.lineText));
    }
  }
  await assignSlots(ctx);
  return {};
}

function withdrawOne(d: Parameters<Parameters<LeadCtx["mutate"]>[0]>[0], id: string, at: number): void {
  const a = d.approvals.find((x) => x.id === id);
  if (a && a.state === "open") {
    a.state = "withdrawn";
    a.answeredAt = at;
    resolveNeedsYou(d, at, (n) => n.approvalId === id);
  }
}

// ---------------------------------------------------------------------------
// Worker prompts
// ---------------------------------------------------------------------------

/** Synchronous by contract: the driver is waiting on the answer. Persisting is
 *  fire-and-forget because the in-memory decision never depends on the write. */
export function onWorkerPermissionRequest(ctx: LeadCtx, sessionId: string, req: WorkerPermissionInfo): "held" {
  const state = ctx.read();
  const worker = state.workers.find((w) => w.sessionId === sessionId);
  const task = worker ? state.tasks.find((t) => t.id === worker.taskId) : undefined;
  if (!worker || !task || isFinished(task)) return "held";

  // The Lead is not woken: it sees open cards in its state block, and the user answers them.
  const approval = approvalForPrompt(task, undefined, sessionId, req, ctx.now());
  ctx.promptOptions.set(approval.id, req.options);
  void ctx
    .mutate((d) => {
      const at = ctx.now();
      openApproval(d, approval, at);
      const t = d.tasks.find((x) => x.id === task.id);
      if (t) hist(t, at, "approval_opened", `Agent asked to run: ${approval.command}`.slice(0, 200));
    })
    .catch((err) => ctx.deps.reportError(err, "lead:onWorkerPermissionRequest"));
  return "held";
}

/** The Lead's own vendor request. Like a worker's it is held for the user and does not wake the Lead,
 *  which is blocked on the answer; a request that cannot be answered once or refused is refused now. */
export function onLeadPermissionRequest(ctx: LeadCtx, sessionId: string, req: WorkerPermissionInfo): void {
  if (ctx.read().lead?.sessionId !== sessionId) return;
  const approval = approvalForPrompt(null, undefined, sessionId, req, ctx.now(), "lead_prompt");
  if (!approval.permission) {
    const reject = req.options.find((o) => o.kind === "reject");
    if (reject) ctx.deps.answerPermission(sessionId, req.permissionId, reject.optionId);
    return;
  }
  ctx.promptOptions.set(approval.id, req.options);
  void ctx
    .mutate((d) => openApproval(d, approval, ctx.now()))
    .catch((err) => ctx.deps.reportError(err, "lead:onLeadPermissionRequest"));
}

/** The Lead's driver is gone or starting over, so nothing waits on its open requests any more. */
export function withdrawLeadPrompts(ctx: LeadCtx): void {
  const ids = ctx.read().approvals.filter((a) => a.kind === "lead_prompt" && a.state === "open").map((a) => a.id);
  if (ids.length === 0) return;
  for (const id of ids) ctx.promptOptions.delete(id);
  void ctx
    .mutate((d) => withdrawApprovals(d, ctx.now(), (a) => a.kind === "lead_prompt"))
    .catch((err) => ctx.deps.reportError(err, "lead:withdrawLeadPrompts"));
}

/** The agent withdrew its question, normally because the user answered it in the session itself. */
export function onWorkerRequestRetracted(ctx: LeadCtx, sessionId: string, permissionId: string): void {
  const a = ctx.read().approvals.find((x) => x.state === "open" && x.workerId === sessionId && x.permission?.permissionId === permissionId);
  if (!a) return;
  ctx.promptOptions.delete(a.id);
  void ctx
    .mutate((d) => withdrawOne(d, a.id, ctx.now()))
    .catch((err) => ctx.deps.reportError(err, "lead:onWorkerRequestRetracted"));
}

// ---------------------------------------------------------------------------
// Answering a needs-you item
// ---------------------------------------------------------------------------

const CHOICES: Record<LeadNeedsYouKind, readonly string[]> = {
  approval: [],
  worker_exited: ["hand_to_fresh", "restart"],
  no_proof: ["mark_done_anyway", "ask_for_proof"],
  cleanup_held: ["retry"],
  lead_stopped: ["restart_lead"],
  cancel_confirm: ["cancel_task", "keep_working"],
  worker_question: ["answer", "take"],
  worker_failed: ["stop_task", "retry"],
  lead_question: ["answer"],
  lead_unavailable: ["wake_lead"],
};

type NeedsYouAnswer = {
  needsYouId: string;
  choice: string;
  text?: string;
  optionIds?: string[];
  plainOptionIndex?: number;
  answers?: { questionId: string; optionId?: string; text?: string }[];
};

/** Any answer can free what a card was holding, so slots are reassigned once it lands. */
export async function answerNeedsYou(ctx: LeadCtx, actor: Actor, input: NeedsYouAnswer): Promise<Result> {
  const out = await answerNeedsYouOnce(ctx, actor, input);
  await assignSlots(ctx);
  return out;
}

async function answerNeedsYouOnce(ctx: LeadCtx, actor: Actor, input: NeedsYouAnswer): Promise<Result> {
  requireUser(actor, "answer this");
  const ny = ctx.read().needsYou.find((n) => n.id === input.needsYouId);
  if (!ny) throw new LeadRefusal("INVALID_ARGUMENT", `There is no item ${input.needsYouId}.`);
  if (ny.resolvedAt !== undefined) throw new LeadRefusal("ALREADY_ANSWERED", "That was already answered.", { state: "resolved" });
  if (!CHOICES[ny.kind].includes(input.choice)) {
    throw new LeadRefusal("INVALID_ARGUMENT", `${input.choice} is not an answer to this.`);
  }
  if (input.answers !== undefined && ny.kind !== "lead_question") {
    throw new LeadRefusal("INVALID_ARGUMENT", "Only a question from the Lead takes answers.");
  }
  if (input.plainOptionIndex !== undefined && (ny.kind !== "worker_question" || input.choice !== "answer")) {
    throw new LeadRefusal("INVALID_ARGUMENT", "Only an answer to an agent's question picks a card option.");
  }

  const resolve = () =>
    ctx.mutate((d) => {
      resolveNeedsYou(d, ctx.now(), (n) => n.id === ny.id);
    });
  const taskOf = (): LeadTask | undefined => (ny.taskId ? ctx.read().tasks.find((t) => t.id === ny.taskId) : undefined);

  switch (`${ny.kind}:${input.choice}`) {
    case "worker_failed:stop_task":
      await stopTask(ctx, ny);
      await ctx.mutate((d) => {
        if (ny.workerId) clearWorkerFailed(d, ctx.now(), ny.workerId);
      });
      return {};
    case "worker_failed:retry": {
      const task = taskOf();
      const worker = ctx.read().workers.find((w) => w.sessionId === ny.workerId);
      if (!task || !worker) {
        await resolve();
        return {};
      }
      // Re-checked under the lock: a finished turn, an exit or a second tap may have
      // closed the card since it was read, and the Lead must hear one retry, not two.
      const retried = await ctx.mutate((d) => {
        if (!openNeedsYou(d, (n) => n.id === ny.id)) return false;
        const at = ctx.now();
        clearWorkerFailed(d, at, worker.sessionId);
        const t = d.tasks.find((x) => x.id === task.id);
        if (t) hist(t, at, "worker_retried", "The user asked the agent to try again.");
        return true;
      });
      if (!retried) throw new LeadRefusal("ALREADY_ANSWERED", "That was already answered.", { state: "resolved" });
      ctx.event("worker_retry", { t: task.title, w: worker.name }, [task.id]);
      ctx.outbox.drain(worker.sessionId);
      return {};
    }
    case "worker_question:answer":
      return answerWorkerQuestion(ctx, actor, ny, {
        ...(input.text !== undefined ? { text: input.text } : {}),
        ...(input.optionIds ? { optionIds: input.optionIds } : {}),
        ...(input.plainOptionIndex !== undefined ? { plainOptionIndex: input.plainOptionIndex } : {}),
      });
    case "worker_question:take":
      return takeQuestion(ctx, actor, ny);
    case "lead_question:answer":
      return answerLeadQuestion(ctx, actor, { needsYouId: ny.id, answers: input.answers ?? [] });
    case "lead_unavailable:wake_lead": {
      const reason = await ctx.mutate((d) => {
        const row = d.needsYou.find((n) => n.id === ny.id);
        const u = d.lead?.unavailable;
        if (!row || row.resolvedAt !== undefined || !u || u.wokenAt !== undefined) {
          throw new LeadRefusal("ALREADY_ANSWERED", "The Lead was already woken.", { state: "resolved" });
        }
        const at = ctx.now();
        u.wokenAt = at;
        row.detail = { ...(row.detail ?? {}), wokenAt: at };
        return u.reason;
      });
      ctx.leadHeld = false;
      ctx.leadFailures = 0;
      const why = reason === "usage_limit" ? "a usage limit" : reason === "sign_in" ? "a sign-in failure" : "repeated errors";
      ctx.event("lead_woken", { reason: why }, []);
      ctx.outbox.drainAll();
      return {};
    }
    case "worker_exited:restart": {
      const r = await restartWorker(ctx, "user", { workerId: ny.workerId ?? "" });
      await resolve();
      return r;
    }
    case "worker_exited:hand_to_fresh": {
      const r = await handToFresh(ctx, ny.workerId ?? "");
      await resolve();
      return r;
    }
    case "no_proof:mark_done_anyway":
      return markDoneAnyway(ctx, ny);
    case "no_proof:ask_for_proof": {
      const goal = ny.goalId ? ctx.read().tasks.flatMap((t) => t.goals).find((g) => g.id === ny.goalId) : undefined;
      await resolve();
      if (goal && ny.taskId) ctx.event("no_proof_asked", { g: goal.title }, [ny.taskId]);
      return {};
    }
    case "cleanup_held:retry": {
      return retryCleanup(ctx, ny.id);
    }
    case "lead_stopped:restart_lead":
      await restartLead(ctx, "user");
      return {};
    case "cancel_confirm:cancel_task": {
      if (!ny.taskId) return {};
      const r = await cancelTask(ctx, "user", { taskId: ny.taskId, confirmed: true });
      await resolve();
      return r;
    }
    case "cancel_confirm:keep_working":
      await resolve();
      return {};
    default:
      throw new LeadRefusal("INVALID_ARGUMENT", `${input.choice} is not an answer to this.`);
  }
}

async function stopTask(ctx: LeadCtx, ny: LeadNeedsYou): Promise<void> {
  if (!ny.taskId) return;
  const taskId = ny.taskId;
  const ids = await ctx.mutate((d) => {
    const t = findTask(d, taskId);
    notBusy(t);
    const at = ctx.now();
    const running = d.workers.filter((w) => w.taskId === taskId && !w.gone);
    for (const w of running) w.wantRunning = false;
    if (t.state === "working") {
      t.state = "paused";
      hist(t, at, "task_paused", "The user stopped the task.");
    }
    delete t.hold;
    resolveNeedsYou(d, at, (n) => n.id === ny.id);
    return running.map((w) => w.sessionId);
  });
  await stopWorkerSessions(ctx, ids);
}

async function markDoneAnyway(ctx: LeadCtx, ny: LeadNeedsYou): Promise<Result> {
  let replan = false;
  const out = await ctx.mutate((d) => {
    const t = ny.taskId ? d.tasks.find((x) => x.id === ny.taskId) : undefined;
    const g = t?.goals.find((x) => x.id === ny.goalId);
    if (!t || !g) throw new LeadRefusal("UNKNOWN_GOAL", "That goal is gone.");
    // A second tap must not finish the task or open a re-plan window twice.
    if (!openNeedsYou(d, (n) => n.id === ny.id)) throw new LeadRefusal("ALREADY_ANSWERED", "That was already answered.", { state: "resolved" });
    const at = ctx.now();
    g.state = "done";
    g.doneAt = at;
    // The user's waiver also stands in for a file the goal asked for; no evidence is recorded.
    g.waived = true;
    g.proofLine = "Marked done by the user without proof";
    t.doneWithoutProof = true;
    hist(t, at, "goal_done", `Marked done without proof: ${g.title}`, g.id);
    resolveNeedsYou(d, at, (n) => n.id === ny.id);
    const live = t.goals.filter((x) => x.state !== "dropped");
    if (live.every((x) => x.state === "done")) {
      t.state = "done";
      t.finishedAt = at;
      hist(t, at, "task_done", "Task done.");
      replan = t.reopenedAfterDone ? false : onTaskFinishedForTodos(d, t, at);
    }
    return { g: g.title, title: t.title, taskId: t.id, noBranch: t.noBranch === true, finished: t.state === "done" };
  });
  ctx.event("done_anyway", { g: out.g }, [out.taskId]);
  if (replan) ctx.eventLine(`${LEAD_EVENT.task_done({ t: out.title, ...(out.noBranch ? { noBranch: 1, id: out.taskId } : {}) })}${TASK_DONE_REPLAN_TAIL}`, [out.taskId]);
  if (out.finished) await assignSlots(ctx);
  return {};
}
