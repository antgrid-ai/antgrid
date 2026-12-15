// Approvals and the user's answers to the bridge's questions. Answering is the
// user's act alone: every entry here refuses actor "lead" before it reads
// anything.

import { randomUUID } from "node:crypto";
import { logger } from "../../logger";
import { lineKey } from "../../line-key";
import { classifyDestructive } from "../../safety/destructive-floor";
import {
  COMMAND_MAX,
  LeadRefusal,
  type LeadApproval,
  type LeadNeedsYou,
  type LeadNeedsYouKind,
  type LeadSafeguard,
  type LeadTask,
  type WorkerPermissionInfo,
} from "../contracts";
import { commandsEqual, isSingleLineCommand } from "../command-match";
import { leadLineDigest } from "../outbound-gate";
import type { LeadCtx } from "../service";
import { LEAD_EVENT, renderLeadUser, TASK_DONE_REPLAN_TAIL } from "../templates";
import { answerWorkerPrompt, approvalForPrompt, decideWorkerPrompt, hooksPathInsideCheckout, promptRunsGitHooks } from "../worker-approvals";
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
  recordHintForUser,
  requireUser,
  resolveNeedsYou,
  stopWorkerSessions,
  unfinished,
  type Actor,
  type Result,
} from "./tasks";
import { answerLeadQuestion } from "./ask-user";
import { noteLandingRemote, settleLanding } from "./landings";
import { onTaskFinishedForBacklog } from "./backlog";
import { answerWorkerQuestion, takeQuestion } from "./questions";
import { clearWorkerFailed, handToFresh, restartLead, restartWorker, retryCleanup, sendThroughGate } from "./workers";
import { retryBlockedIntegration } from "./proof";

const log = logger.child({ component: "lead" });
const MAX_OPEN_LEAD_REQUESTS = 3;

// ---------------------------------------------------------------------------
// Lead tools
// ---------------------------------------------------------------------------

export async function requestApproval(
  ctx: LeadCtx,
  actor: Actor,
  input: { taskId: string; goalId?: string; command: string; question: string; touches?: string; blocksText?: string },
): Promise<Result> {
  if (actor !== "lead") throw new LeadRefusal("NOT_THE_LEAD", "Only the lead requests approvals this way.");
  if (!isSingleLineCommand(input.command)) {
    throw new LeadRefusal("COMMAND_NOT_SINGLE_LINE", "A command must be one single line with no line breaks.");
  }
  return ctx.mutate((d) => {
    const task = findTask(d, input.taskId);
    unfinished(task);
    if (input.goalId !== undefined && !task.goals.some((g) => g.id === input.goalId)) {
      throw new LeadRefusal("UNKNOWN_GOAL", `There is no goal ${input.goalId} on this task.`);
    }
    const known = [...task.allowedCommands.map((a) => a.command), ...task.approvedCommands.map((a) => a.command)];
    if (known.some((c) => commandsEqual(c, input.command))) {
      throw new LeadRefusal("INVALID_ARGUMENT", "Already allowed.");
    }
    const open = d.approvals.filter((a) => a.taskId === task.id && a.kind === "lead_request" && a.state === "open");
    if (open.length >= MAX_OPEN_LEAD_REQUESTS) {
      throw new LeadRefusal("INVALID_ARGUMENT", "Wait for the user to answer the open questions.");
    }
    const floor = classifyDestructive(input.command, ctx.projectPath);
    const flagged = floor.hard[0] ?? floor.warnings[0];
    const at = ctx.now();
    const approval: LeadApproval = {
      id: randomUUID(),
      taskId: task.id,
      ...(input.goalId ? { goalId: input.goalId } : {}),
      kind: "lead_request",
      command: input.command,
      commandExact: true,
      hard: floor.hard.length > 0,
      ...(flagged ? { risk: flagged.matched.slice(0, 200) } : {}),
      question: input.question,
      ...(input.touches ? { touches: input.touches } : {}),
      ...(input.blocksText ? { blocksText: input.blocksText } : {}),
      createdAt: at,
      state: "open",
    };
    openApproval(d, approval, at);
    hist(task, at, "approval_opened", `Asked to approve: ${input.command}`.slice(0, 200));
    return { approvalId: approval.id };
  });
}

export async function describeApproval(
  ctx: LeadCtx,
  actor: Actor,
  input: { approvalId: string; question: string; touches?: string; blocksText?: string },
): Promise<Result> {
  if (actor !== "lead") throw new LeadRefusal("NOT_THE_LEAD", "Only the lead describes approvals.");
  return ctx.mutate((d) => {
    const a = d.approvals.find((x) => x.id === input.approvalId);
    if (!a) throw new LeadRefusal("UNKNOWN_APPROVAL", `There is no approval ${input.approvalId}.`);
    if (a.kind === "lead_request") {
      throw new LeadRefusal("INVALID_ARGUMENT", "Only an approval raised by an agent or a held message can be described.");
    }
    // The user often answers before the Lead's turn runs; that is not an error worth a reply.
    if (a.state !== "open") return { described: false, reason: "already_answered" };
    a.question = input.question;
    if (input.touches !== undefined) a.touches = input.touches;
    if (input.blocksText !== undefined) a.blocksText = input.blocksText;
    return {};
  });
}

export async function suggestHint(ctx: LeadCtx, actor: Actor, input: { taskId: string; hint: string }): Promise<Result> {
  if (actor !== "lead") throw new LeadRefusal("NOT_THE_LEAD", "Only the lead suggests hints.");
  return ctx.mutate((d) => {
    const task = findTask(d, input.taskId);
    const ny = openNeedsYou(d, (n) => n.kind === "stuck" && n.taskId === task.id);
    if (!ny) throw new LeadRefusal("INVALID_ARGUMENT", "A hint can only be suggested while the task is stuck.");
    ny.detail = { ...(ny.detail ?? {}), hint: input.hint.slice(0, 500) };
    return {};
  });
}

// ---------------------------------------------------------------------------
// Answering an approval
// ---------------------------------------------------------------------------

export async function answerApproval(
  ctx: LeadCtx,
  actor: Actor,
  input: { approvalId: string; decision: "deny" | "approve_once" | "approve_task" },
): Promise<Result> {
  requireUser(actor, "answer an approval");
  const before = ctx.read().approvals.find((a) => a.id === input.approvalId);
  if (!before) throw new LeadRefusal("UNKNOWN_APPROVAL", `There is no approval ${input.approvalId}.`);
  if (before.state !== "open") {
    throw new LeadRefusal("ALREADY_ANSWERED", "That was already answered.", { state: before.state });
  }
  if (input.decision === "approve_task" && (!before.commandExact || before.hard)) {
    throw new LeadRefusal("APPROVE_ONCE_ONLY", "This can only be approved once: it is not one exact command line, or it is destructive.");
  }

  let option: { optionId: string; addApproved?: string } | undefined;
  if (before.kind === "worker_prompt") {
    const options = ctx.promptOptions.get(before.id);
    if (!options || !before.permission) {
      await ctx.mutate((d) => withdrawOne(d, before.id, ctx.now()));
      throw new LeadRefusal("ALREADY_ANSWERED", "The agent no longer waits for this answer.", { state: "withdrawn" });
    }
    option = answerWorkerPrompt(before, input.decision, options);
  }

  const decided = await ctx.mutate((d) => {
    const a = d.approvals.find((x) => x.id === before.id)!;
    if (a.state !== "open") throw new LeadRefusal("ALREADY_ANSWERED", "That was already answered.", { state: a.state });
    const at = ctx.now();
    const task = d.tasks.find((t) => t.id === a.taskId);
    a.state = input.decision === "deny" ? "denied" : input.decision === "approve_once" ? "approved_once" : "approved_task";
    a.answeredAt = at;
    a.answeredBy = "app";
    resolveNeedsYou(d, at, (n) => n.approvalId === a.id);
    if (task) {
      hist(task, at, "approval_answered", `${a.state.replace("_", " ")}: ${a.command}`.slice(0, 200));
      if (input.decision !== "deny" && a.kind === "lead_request") {
        task.approvedCommands.push({ command: a.command, approvalId: a.id, at, ...(input.decision === "approve_once" ? { once: true } : {}) });
      } else if (input.decision === "approve_task" && a.kind === "worker_prompt") {
        task.approvedCommands.push({ command: a.command, approvalId: a.id, at });
      }
    }
    return { taskTitle: task?.title ?? "", kind: a.kind, workerId: a.workerId, taskId: a.taskId, lineText: a.lineText, command: a.command };
  });

  // The worker already has the user's answer and the card shows the command, so only an answer
  // to something the Lead asked for (or a held line it sent) is news that needs its turn.
  if (decided.kind !== "worker_prompt") {
    const phrase = input.decision === "deny" ? "denied" : input.decision === "approve_once" ? "approved once" : "approved for this task";
    ctx.event("approval_answered", { t: decided.taskTitle, command: decided.command, decision: phrase }, [decided.taskId]);
  }

  if (decided.kind === "worker_prompt" && option && before.permission && decided.workerId) {
    ctx.deps.answerPermission(decided.workerId, before.permission.permissionId, option.optionId);
    ctx.promptOptions.delete(before.id);
  }
  if (decided.kind === "hard_line" && input.decision !== "deny" && decided.lineText && decided.workerId) {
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
export function onWorkerPermissionRequest(ctx: LeadCtx, sessionId: string, req: WorkerPermissionInfo): "auto_allowed" | "held" {
  const state = ctx.read();
  const worker = state.workers.find((w) => w.sessionId === sessionId);
  const task = worker ? state.tasks.find((t) => t.id === worker.taskId) : undefined;
  if (!worker || !task || isFinished(task)) return "held";

  const base = task.integration?.base ?? "";
  const landing = task.publishes !== undefined ? state.landings.find((l) => l.id === task.publishes) : undefined;
  const publish = landing?.publish
    ? { branch: landing.branch, from: landing.from, remote: landing.publish.remote, tipSha: landing.publish.tipSha }
    : undefined;
  const decision = decideWorkerPrompt(
    {
      ...(req.command !== undefined ? { command: req.command } : {}),
      ...(req.commandExact !== undefined ? { commandExact: req.commandExact } : {}),
      ...(req.cwd !== undefined ? { cwd: req.cwd } : {}),
      ...(req.commandShell !== undefined ? { commandShell: req.commandShell } : {}),
      checkoutPath: worker.profile.checkoutPath,
      ...(req.command !== undefined && promptRunsGitHooks(req.command, req.commandShell)
        ? { hooksInCheckout: hooksPathInsideCheckout(worker.profile.checkoutPath) }
        : {}),
    },
    task,
    base,
    publish,
  );
  const hasAllowOnce = req.options.some((o) => o.kind === "allow_once");
  const persist = (fn: Parameters<LeadCtx["mutate"]>[0]) => {
    void ctx.mutate(fn).catch((err) => ctx.deps.reportError(err, "lead:onWorkerPermissionRequest"));
  };

  if (decision.answer === "allow" && hasAllowOnce) {
    const shown = (req.command ?? req.title).slice(0, COMMAND_MAX);
    const partReasons = decision.parts?.map((p) => p.reason);
    log.info(
      { taskId: task.id, workerId: sessionId, reason: decision.reason, ...(partReasons ? { partReasons } : {}), ...lineKey(shown) },
      "worker_prompt_auto",
    );
    const label = (r: string) => r.replaceAll("_", " ");
    const described = partReasons
      ? `chain: ${[...new Set(partReasons)].map(label).join(", ")}`
      : label(decision.reason);
    persist((d) => {
      const t = d.tasks.find((x) => x.id === task.id);
      if (!t) return;
      const at = ctx.now();
      hist(t, at, "approval_auto_answered", `Allowed: ${shown}`);
      const sg: LeadSafeguard = {
        id: randomUUID(), at, kind: "unallowed_prompt_held", routine: true, command: shown,
        description: `Allowed (${described})`.slice(0, 200),
      };
      t.safeguards.push(sg);
      if (t.safeguards.length > 50) t.safeguards.splice(0, t.safeguards.length - 50);
      const consumed = decision.parts
        ? decision.parts.filter((p) => p.reason === "approved_command").map((p) => p.command)
        : decision.reason === "approved_command" ? [shown] : [];
      if (consumed.length > 0) {
        t.approvedCommands = t.approvedCommands.filter((a) => !(a.once === true && consumed.some((c) => commandsEqual(a.command, c))));
      }
    });
    return "auto_allowed";
  }

  const approval = approvalForPrompt(task, worker.goalIds[0], sessionId, req, worker.profile.checkoutPath, ctx.now());
  ctx.promptOptions.set(approval.id, req.options);
  persist((d) => {
    const at = ctx.now();
    openApproval(d, approval, at);
    const t = d.tasks.find((x) => x.id === task.id);
    if (t) hist(t, at, "approval_opened", `Agent asked to run: ${approval.command}`.slice(0, 200));
  });
  // Only a card with no single exact command needs the Lead's plain-language description.
  if (approval.commandExact !== true) {
    ctx.event("worker_prompt_held", { t: task.title, command: approval.command, approvalId: approval.id }, [task.id]);
  }
  return "held";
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
  stuck: ["stop_task", "send_hint"],
  runaway: ["stop_task", "let_continue"],
  worker_exited: ["hand_to_fresh", "restart"],
  no_proof: ["mark_done_anyway", "ask_for_proof"],
  base_blocked: ["retry"],
  final_check_blocked: ["retry"],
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
    case "stuck:stop_task":
    case "runaway:stop_task":
      await stopTask(ctx, ny);
      return {};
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
    case "stuck:send_hint":
      return sendHint(ctx, ny, input.text);
    case "runaway:let_continue": {
      const task = taskOf();
      if (!task) return {};
      const workerIds = ctx.read().workers.filter((w) => w.taskId === task.id).map((w) => w.sessionId);
      ctx.runaway.release(task.id, workerIds);
      await ctx.mutate((d) => {
        const t = d.tasks.find((x) => x.id === task.id);
        if (t) {
          delete t.hold;
          hist(t, ctx.now(), "runaway_released", "The user let the task continue.");
        }
        resolveNeedsYou(d, ctx.now(), (n) => n.id === ny.id);
      });
      ctx.event("runaway_released", { t: task.title }, [task.id]);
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
    case "base_blocked:retry":
    case "final_check_blocked:retry":
      return retryBlockedIntegration(ctx, ny);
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

async function sendHint(ctx: LeadCtx, ny: LeadNeedsYou, text: string | undefined): Promise<Result> {
  if (!text || text.trim().length === 0) throw new LeadRefusal("INVALID_ARGUMENT", "A hint needs some text.");
  const taskId = ny.taskId;
  if (!taskId) throw new LeadRefusal("INVALID_ARGUMENT", "This item has no task.");
  const task = findTask(ctx.read(), taskId);
  const workers = ctx.read().workers.filter((w) => w.taskId === taskId && !w.gone);
  const target = [...workers].sort((a, b) => (b.lastReportAt ?? b.startedAt) - (a.lastReportAt ?? a.startedAt))[0];
  if (!target) throw new LeadRefusal("WORKER_GONE", "No agent is left on this task to send it to.");

  const message = await ctx.mutate((d) => recordHintForUser("user", d, ctx.now(), text, taskId));
  const outcome = await sendThroughGate(ctx, taskId, target.sessionId, text);
  if (outcome.status === "refused") throw new LeadRefusal(outcome.code, outcome.message);
  if (outcome.status === "held_for_approval") return { status: "held_for_approval", approvalId: outcome.approval.id };

  await ctx.mutate((d) => {
    const t = d.tasks.find((x) => x.id === taskId);
    if (t) {
      delete t.hold;
      t.stall = ctx.stall.afterHint(t.stall);
    }
    resolveNeedsYou(d, ctx.now(), (n) => n.id === ny.id);
  });
  ctx.queueUser(message.id, renderLeadUser({ messageId: message.id, text, taskTitle: task.title, clause: "hint" }));
  ctx.outbox.drainAll();
  return { status: "queued" };
}

async function markDoneAnyway(ctx: LeadCtx, ny: LeadNeedsYou): Promise<Result> {
  let landing: { ready?: string } = {};
  let replan = false;
  const out = await ctx.mutate((d) => {
    const t = ny.taskId ? d.tasks.find((x) => x.id === ny.taskId) : undefined;
    const g = t?.goals.find((x) => x.id === ny.goalId);
    if (!t || !g) throw new LeadRefusal("UNKNOWN_GOAL", "That goal is gone.");
    // A second tap must not finish the task, open a re-plan window or settle its branch twice.
    if (!openNeedsYou(d, (n) => n.id === ny.id)) throw new LeadRefusal("ALREADY_ANSWERED", "That was already answered.", { state: "resolved" });
    // Only a pull request link finishes a publish; without one the branch would stay publishing for good.
    if (t.publishes !== undefined) throw new LeadRefusal("PUBLISH_TASK", "This task only opens the pull request.");
    const at = ctx.now();
    g.state = "done";
    g.doneAt = at;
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
      landing = settleLanding(d, t.base?.landingId, at);
      replan = onTaskFinishedForBacklog(d, t, at);
    }
    return { g: g.title, title: t.title, taskId: t.id, landingId: t.base?.landingId, finished: t.state === "done" };
  });
  ctx.event("done_anyway", { g: out.g }, [out.taskId]);
  if (replan) ctx.eventLine(`${LEAD_EVENT.task_done({ t: out.title })}${TASK_DONE_REPLAN_TAIL}`, [out.taskId]);
  if (landing.ready !== undefined) ctx.event("landing_ready", { branch: landing.ready }, [out.taskId]);
  if (landing.ready !== undefined && out.landingId !== undefined) await noteLandingRemote(ctx, out.landingId);
  if (out.finished) await assignSlots(ctx);
  return {};
}
