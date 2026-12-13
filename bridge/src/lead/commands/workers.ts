// Workers, the Lead's own lifecycle, and the cleanup of finished tasks.
//
// Slow operations follow claim, then work, then commit: a durable `busy` claim
// under the store lock, the git/session work outside it, then a commit that
// re-reads the task and refuses to finish anything the user changed meanwhile.

import { randomUUID } from "node:crypto";
import { basename, join, resolve } from "node:path";
import { stripAnsi } from "../../ansi";
import { logger } from "../../logger";
import type { AgentError } from "../../protocol";
import { classifyTurnEndError } from "../../turn-end-classify";
import {
  DONE_AUTO_CLOSE_MS,
  LEAD_WORKER_TOOLS,
  LeadRefusal,
  MAX_WORKERS_PER_LEAD,
  MAX_WORKERS_PER_TASK,
  REPORT_TAIL_CHARS,
  type ClosePreview,
  type LeadClientInfo,
  type LeadTask,
  type LeadWorker,
  type WorkerTurnEndInfo,
} from "../contracts";
import { nextLeadBranch } from "../branch-names";
import { gateOutbound, type GateOutcome } from "../outbound-gate";
import type { LeadCtx } from "../service";
import { progressKey } from "../stall";
import { ring } from "../store";
import { taskAuthorization } from "../task-authorization";
import { renderLeadReport, renderWorkerPreamble } from "../templates";
import { leadWorkerProfile } from "../worker-profile";
import {
  assignSlots,
  findTask,
  gitOut,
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
  unmergedWork,
  withdrawApprovals,
  type Actor,
  type Result,
} from "./tasks";

const log = logger.child({ component: "lead" });
const REPORT_RING = 20;
const CLOSE_HELD_CODE = "WORKTREE_DELETE_HELD";

// ---------------------------------------------------------------------------
// The gate
// ---------------------------------------------------------------------------

/** Every line from the Lead (or a user hint) to a worker goes through here, and
 *  the outcome is recorded so the app and the Lead both see what happened to it. */
export async function sendThroughGate(ctx: LeadCtx, taskId: string, workerId: string, text: string): Promise<GateOutcome> {
  const state = ctx.read();
  const task = findTask(state, taskId);
  const worker = state.workers.find((w) => w.sessionId === workerId);
  if (!worker || worker.gone) throw new LeadRefusal("WORKER_GONE", "That agent is gone.");
  const auth = taskAuthorization(task, state.userMessages, ctx.projectPath);
  const outcome = await gateOutbound(
    {
      projectPath: worker.profile.checkoutPath,
      runaway: ctx.runaway,
      ledger: ctx.ledger,
      workerPresent: (id) => {
        const w = ctx.read().workers.find((x) => x.sessionId === id);
        return !!w && !w.gone && ctx.deps.sessions.get(id) !== undefined;
      },
      enqueue: (line) => ctx.outbox.queue(line) as { ok: true } | { ok: false; code: "QUEUE_FULL" },
      now: ctx.now,
      emitEvent: (line) => ctx.eventLine(line),
    },
    { task, workerId, text, auth, approvedLines: ctx.approvedLines },
  );

  if (outcome.status === "queued") {
    if (outcome.safeguards.length > 0) {
      await ctx.mutate((d) => {
        const t = d.tasks.find((x) => x.id === taskId);
        if (t) appendSafeguards(t, outcome.safeguards);
      });
    }
  } else if (outcome.status === "held_for_approval") {
    await ctx.mutate((d) => {
      const t = d.tasks.find((x) => x.id === taskId);
      if (!t) return;
      const at = ctx.now();
      openApproval(d, outcome.approval, at);
      appendSafeguards(t, outcome.safeguards);
      hist(t, at, "approval_opened", "A message to an agent was held for approval.");
    });
    ctx.event("hard_line_held", {
      t: task.title,
      matched: outcome.safeguards[0]?.command ?? "",
      approvalId: outcome.approval.id,
    });
  } else if (outcome.code === "RUNAWAY") {
    const count = ctx.runaway.countInWindow(taskId);
    await ctx.mutate((d) => {
      const t = d.tasks.find((x) => x.id === taskId);
      if (!t || t.hold) return;
      const at = ctx.now();
      t.hold = { kind: "runaway", since: at };
      hist(t, at, "runaway_held", "Messages to the agents looked like a loop, so Antgrid held the task.");
      if (!openNeedsYou(d, (n) => n.kind === "runaway" && n.taskId === t.id)) {
        raiseNeedsYou(d, at, { taskId: t.id, kind: "runaway", workerId, detail: { count, workerId } });
      }
    });
    ctx.event("runaway_held", { t: task.title, count });
  }
  return outcome;
}

function appendSafeguards(t: LeadTask, list: readonly LeadTask["safeguards"][number][]): void {
  t.safeguards.push(...list);
  if (t.safeguards.length > 50) t.safeguards.splice(0, t.safeguards.length - 50);
}

function gateRefusal(outcome: Extract<GateOutcome, { status: "refused" }>, extra?: Record<string, unknown>): LeadRefusal {
  return new LeadRefusal(outcome.code, outcome.message, extra);
}

// ---------------------------------------------------------------------------
// Worker profile
// ---------------------------------------------------------------------------

export async function profileFor(ctx: LeadCtx, task: LeadTask, base: string, checkoutPath: string, branch: string, checkoutId: string) {
  const commonRaw = await gitOut(ctx, ctx.projectPath, ["rev-parse", "--git-common-dir"]);
  const common = commonRaw ? resolve(ctx.projectPath, commonRaw) : join(ctx.projectPath, ".git");
  const gitDir = await gitOut(ctx, checkoutPath, ["rev-parse", "--git-dir"]);
  const worktreeId = gitDir ? basename(gitDir) : checkoutId;
  const family = branch.split("/").slice(0, -1).join("/") || branch;
  return leadWorkerProfile(task, base, { checkoutPath, common, worktreeId, branchFamily: family });
}

function workerOf(ctx: LeadCtx, workerId: string): LeadWorker {
  const w = ctx.read().workers.find((x) => x.sessionId === workerId);
  if (!w) throw new LeadRefusal("UNKNOWN_WORKER", `There is no agent ${workerId}. Call get_state to see the current ids.`);
  return w;
}

function liveWorker(ctx: LeadCtx, workerId: string): LeadWorker {
  const w = workerOf(ctx, workerId);
  if (w.gone) throw new LeadRefusal("WORKER_GONE", "That agent's session is gone.");
  return w;
}

// ---------------------------------------------------------------------------
// Lead tools
// ---------------------------------------------------------------------------

export async function startWorker(
  ctx: LeadCtx,
  actor: Actor,
  input: { taskId: string; goalIds: string[]; tool: string; name: string; instruction: string; baseBranch?: string },
): Promise<Result> {
  if (actor !== "lead") throw new LeadRefusal("NOT_THE_LEAD", "Only the lead starts agents.");
  if (!LEAD_WORKER_TOOLS.includes(input.tool) || ctx.deps.workerToolAvailable?.(input.tool) === false) {
    throw new LeadRefusal("TOOL_NOT_WORKER_CAPABLE", `${input.tool} cannot be started as an agent here. Use one of: ${LEAD_WORKER_TOOLS.join(", ")}.`);
  }
  const state = ctx.read();
  const task = findTask(state, input.taskId);
  assertCanSend(ctx, task, "start");
  for (const gid of input.goalIds) {
    const g = task.goals.find((x) => x.id === gid);
    if (!g) throw new LeadRefusal("UNKNOWN_GOAL", `There is no goal ${gid} on this task.`);
    if (g.state === "done" || g.state === "dropped") throw new LeadRefusal("GOAL_FINISHED", "That goal is already finished.");
  }
  const live = state.workers.filter((w) => !w.gone && w.wantRunning);
  if (live.filter((w) => w.taskId === task.id).length >= MAX_WORKERS_PER_TASK || live.length >= MAX_WORKERS_PER_LEAD) {
    throw new LeadRefusal("WORKER_LIMIT", "There are as many agents running as allowed. Stop one first.");
  }
  let base = task.integration?.base ?? "";
  if (input.baseBranch !== undefined) {
    const ok = await ctx.git(ctx.projectPath, ["show-ref", "--verify", "--quiet", `refs/heads/${input.baseBranch}`]);
    if (ok.exitCode !== 0) throw new LeadRefusal("INVALID_ARGUMENT", "baseBranch must be an existing local branch.");
    base = input.baseBranch;
  }
  if (!base) throw new LeadRefusal("TASK_NOT_ACTIVE", "This task has no base branch yet.");
  const chosenBase = base;

  const branch = await nextLeadBranch(ctx.git, ctx.projectPath, task.slug, input.name);
  const attemptId = randomUUID();
  await ctx.mutate(
    (d) => {
      const t = findTask(d, task.id);
      notBusy(t);
      if (t.state !== "working") throw new LeadRefusal("TASK_NOT_ACTIVE", "The task is not running.");
      t.busy = { op: "start_worker", attemptId, since: ctx.now() };
    },
    { durable: true },
  );

  let sessionId: string | undefined;
  // True once the session is either recorded as a worker or already torn down;
  // until then a failure has to put the created row away itself.
  let settled = false;
  try {
    const entry = await ctx.deps.sessions.create(input.name, {
      tool: input.tool,
      mode: "chat",
      isolation: "worktree",
      approvalPolicy: "default",
      baseBranch: chosenBase,
      leadWorker: { taskId: task.id, branch },
    });
    sessionId = entry.id;
    const checkoutId = ctx.deps.sessions.get(entry.id)?.checkoutId ?? entry.checkoutId;
    const record = checkoutId ? await ctx.deps.worktrees.recordFor(ctx.projectId, checkoutId) : undefined;
    if (!record) throw new Error("The agent's copy was not registered.");
    const profile = await profileFor(ctx, task, chosenBase, record.path, branch, checkoutId!);

    const committed = await ctx.mutate((d) => {
      const t = d.tasks.find((x) => x.id === task.id);
      if (!t || t.busy?.attemptId !== attemptId || t.state !== "working") {
        if (t?.busy?.attemptId === attemptId) delete t.busy;
        return false;
      }
      const at = ctx.now();
      delete t.busy;
      ring.worker(d, {
        sessionId: entry.id,
        taskId: t.id,
        goalIds: input.goalIds,
        tool: input.tool,
        name: input.name,
        branch,
        checkoutKind: "managed-worktree",
        startedAt: at,
        wantRunning: true,
        profile,
      });
      for (const g of t.goals) if (input.goalIds.includes(g.id) && g.state === "open") g.state = "active";
      hist(t, at, "worker_started", `Agent started: ${input.name}`);
      return true;
    });
    if (!committed) {
      await putAway(ctx, entry.id);
      settled = true;
      throw new LeadRefusal("TASK_NOT_ACTIVE", "The task changed while the agent was starting, so it was stopped.");
    }
    settled = true;

    await ctx.deps.sessions.start(entry.id);
    const preamble = renderWorkerPreamble({
      checkoutPath: record.path,
      branch,
      baseBranch: chosenBase,
      allowedCommands: task.allowedCommands.map((a) => a.command),
    });
    const outcome = await sendThroughGate(ctx, task.id, entry.id, `${preamble}\n\n${input.instruction}`);
    if (outcome.status === "refused") throw gateRefusal(outcome, { workerId: entry.id });
    return {
      workerId: entry.id,
      branch,
      ...(outcome.status === "held_for_approval" ? { status: "held_for_approval", approvalId: outcome.approval.id } : {}),
    };
  } catch (err) {
    await ctx.mutate((d) => {
      const t = d.tasks.find((x) => x.id === task.id);
      if (t?.busy?.attemptId === attemptId) delete t.busy;
    }).catch(() => undefined);
    if (sessionId !== undefined && !settled) await putAway(ctx, sessionId);
    throw err;
  }
}

/** A row created for a worker that was never recorded: stopped and archived so
 *  it cannot linger as an agent the store knows nothing about. */
async function putAway(ctx: LeadCtx, sessionId: string): Promise<void> {
  ctx.bridgeStopped.add(sessionId);
  try { await ctx.deps.sessions.stop(sessionId); } catch { /* already stopped */ }
  try { ctx.deps.sessions.archive(sessionId); } catch { /* row may be gone */ }
}

/** The refusals every delivery shares: a task that is not running, held, busy or waiting on a new plan. */
function assertCanSend(ctx: LeadCtx, task: LeadTask, what: "start" | "send"): void {
  notBusy(task);
  if (task.state !== "working") throw new LeadRefusal("TASK_NOT_ACTIVE", "The task is not running.");
  if (task.hold) throw new LeadRefusal("TASK_HELD", "The task is on hold until the user answers.");
  if (ctx.stall.sendGateClosed(task.stall)) throw new LeadRefusal("TASK_HELD", "Call update_plan first.");
  void what;
}

export async function sendToWorker(ctx: LeadCtx, actor: Actor, input: { workerId: string; text: string }): Promise<Result> {
  if (actor !== "lead") throw new LeadRefusal("NOT_THE_LEAD", "Only the lead sends messages to agents.");
  const w = liveWorker(ctx, input.workerId);
  if (w.inControl) throw new LeadRefusal("WORKER_BUSY_USER", "The user is working with this agent directly. Do not message it.");
  const task = findTask(ctx.read(), w.taskId);
  assertCanSend(ctx, task, "send");
  const outcome = await sendThroughGate(ctx, task.id, w.sessionId, input.text);
  if (outcome.status === "refused") throw gateRefusal(outcome);
  if (outcome.status === "held_for_approval") return { status: "held_for_approval", approvalId: outcome.approval.id };
  return { status: "queued" };
}

export async function stopWorker(ctx: LeadCtx, actor: Actor, input: { workerId: string }): Promise<Result> {
  if (actor !== "lead") throw new LeadRefusal("NOT_THE_LEAD", "Only the lead stops agents this way.");
  const w = liveWorker(ctx, input.workerId);
  await ctx.mutate((d) => {
    const t = d.tasks.find((x) => x.id === w.taskId);
    if (t) notBusy(t);
    const row = d.workers.find((x) => x.sessionId === w.sessionId);
    if (row) {
      row.wantRunning = false;
      row.stoppedAt = ctx.now();
    }
    if (t) hist(t, ctx.now(), "worker_stopped", `Agent stopped: ${w.name}`.slice(0, 200));
  });
  await stopWorkerSessions(ctx, [w.sessionId]);
  return { stopped: true };
}

export async function restartWorker(ctx: LeadCtx, actor: Actor, input: { workerId: string }): Promise<Result> {
  const w = liveWorker(ctx, input.workerId);
  if (ctx.deps.sessions.isRunning(w.sessionId)) throw new LeadRefusal("WORKER_RUNNING", "That agent is still running.");
  if (actor === "lead" && w.inControl) throw new LeadRefusal("WORKER_BUSY_USER", "The user is working with this agent directly.");
  const task = findTask(ctx.read(), w.taskId);
  notBusy(task);
  if (actor === "lead" ? task.state !== "working" : isFinished(task)) {
    throw new LeadRefusal("TASK_NOT_ACTIVE", "The task is not running.");
  }
  const attemptId = randomUUID();
  await ctx.mutate(
    (d) => {
      const t = findTask(d, task.id);
      notBusy(t);
      t.busy = { op: "restart_worker", attemptId, since: ctx.now() };
      const row = d.workers.find((x) => x.sessionId === w.sessionId);
      if (row) {
        row.wantRunning = true;
        delete row.stoppedAt;
      }
    },
    { durable: true },
  );
  try {
    ctx.bridgeStopped.delete(w.sessionId);
    await ctx.deps.sessions.start(w.sessionId);
  } catch (err) {
    await ctx.mutate((d) => {
      const t = d.tasks.find((x) => x.id === task.id);
      if (t?.busy?.attemptId === attemptId) delete t.busy;
      const row = d.workers.find((x) => x.sessionId === w.sessionId);
      if (row) row.wantRunning = false;
    }).catch(() => undefined);
    throw err;
  }
  await ctx.mutate((d) => {
    const t = d.tasks.find((x) => x.id === task.id);
    if (!t || t.busy?.attemptId !== attemptId) return;
    delete t.busy;
    hist(t, ctx.now(), "worker_restarted", `Agent restarted: ${w.name}`.slice(0, 200));
  });
  if (actor === "user") ctx.event("user_restarted_worker", { t: task.title, restarted: 1 });
  return { restarted: true };
}

/** The old row stays, stopped; a new row continues in the same copy and branch with an empty conversation. */
export async function handToFresh(ctx: LeadCtx, workerId: string): Promise<Result> {
  const old = liveWorker(ctx, workerId);
  const task = findTask(ctx.read(), old.taskId);
  unfinished(task);
  notBusy(task);
  const checkoutId = ctx.deps.sessions.get(old.sessionId)?.checkoutId;
  if (!checkoutId || !old.branch) throw new LeadRefusal("WORKER_GONE", "That agent's copy is gone.");
  const attemptId = randomUUID();
  await ctx.mutate(
    (d) => {
      const t = findTask(d, task.id);
      notBusy(t);
      t.busy = { op: "start_worker", attemptId, since: ctx.now() };
      const row = d.workers.find((x) => x.sessionId === old.sessionId);
      if (row) {
        row.wantRunning = false;
        row.stoppedAt = ctx.now();
      }
    },
    { durable: true },
  );
  try {
    const entry = await ctx.deps.sessions.create(old.name, {
      tool: old.tool,
      mode: "chat",
      isolation: "worktree",
      approvalPolicy: "default",
      leadWorker: { taskId: task.id, branch: old.branch, checkoutId },
    });
    await ctx.mutate((d) => {
      const t = d.tasks.find((x) => x.id === task.id);
      if (t?.busy?.attemptId === attemptId) delete t.busy;
      const at = ctx.now();
      ring.worker(d, {
        sessionId: entry.id, taskId: task.id, goalIds: old.goalIds, tool: old.tool, name: old.name, branch: old.branch,
        checkoutKind: old.checkoutKind, startedAt: at, wantRunning: true, profile: old.profile,
      });
      if (t) hist(t, at, "worker_replaced", `Handed to a fresh agent: ${old.name}`.slice(0, 200));
    });
    await ctx.deps.sessions.start(entry.id);
    const preamble = renderWorkerPreamble({
      checkoutPath: old.profile.checkoutPath,
      branch: old.branch,
      baseBranch: task.integration?.base ?? "",
      allowedCommands: task.allowedCommands.map((a) => a.command),
    });
    const outcome = await sendThroughGate(ctx, task.id, entry.id, preamble);
    ctx.event("user_restarted_worker", { t: task.title, restarted: 0 });
    return { workerId: entry.id, ...(outcome.status === "refused" ? { status: outcome.code } : {}) };
  } catch (err) {
    await ctx.mutate((d) => {
      const t = d.tasks.find((x) => x.id === task.id);
      if (t?.busy?.attemptId === attemptId) delete t.busy;
    }).catch(() => undefined);
    throw err;
  }
}

// ---------------------------------------------------------------------------
// The user acts directly
// ---------------------------------------------------------------------------

const LOCAL_ONLY = "Step in on your computer.";

export async function stepIn(ctx: LeadCtx, actor: Actor, client: LeadClientInfo, input: { sessionId: string }): Promise<Result> {
  requireUser(actor, "step in");
  if (!client.local) throw new LeadRefusal("LEAD_ROW_LOCKED", LOCAL_ONLY);
  await markInControl(ctx, input.sessionId, true);
  return {};
}

async function markInControl(ctx: LeadCtx, sessionId: string, announce: boolean): Promise<void> {
  const w = liveWorker(ctx, sessionId);
  if (w.inControl) return;
  const task = findTask(ctx.read(), w.taskId);
  const baseSha = await gitOut(ctx, w.profile.checkoutPath, ["rev-parse", "HEAD"]);
  await ctx.mutate((d) => {
    const row = d.workers.find((x) => x.sessionId === sessionId);
    if (!row || row.inControl) return;
    const at = ctx.now();
    row.inControl = { since: at, ...(baseSha ? { baseSha } : {}) };
    const t = d.tasks.find((x) => x.id === row.taskId);
    if (t) hist(t, at, "user_stepped_in", "The user took control of an agent.");
  });
  if (announce) ctx.event("user_stepped_in", { t: task.title });
}

export async function returnToLead(ctx: LeadCtx, actor: Actor, client: LeadClientInfo, input: { sessionId: string }): Promise<Result> {
  requireUser(actor, "return control");
  if (!client.local) throw new LeadRefusal("LEAD_ROW_LOCKED", LOCAL_ONLY);
  const w = liveWorker(ctx, input.sessionId);
  if (!w.inControl) throw new LeadRefusal("INVALID_ARGUMENT", "The user is not in control of this agent.");
  const task = findTask(ctx.read(), w.taskId);
  const headBefore = w.inControl.baseSha ?? "unknown";
  const headAfter = (await gitOut(ctx, w.profile.checkoutPath, ["rev-parse", "HEAD"])) ?? "unknown";
  await ctx.mutate((d) => {
    const row = d.workers.find((x) => x.sessionId === w.sessionId);
    if (row) delete row.inControl;
    const t = d.tasks.find((x) => x.id === w.taskId);
    if (t) {
      t.stall = { ...t.stall, noProgressTurnEnds: 0 };
      hist(t, ctx.now(), "user_returned", "The user gave the agent back.");
    }
  });
  ctx.event("user_returned", { t: task.title, headBefore, headAfter });
  ctx.outbox.drain(w.sessionId);
  return {};
}

/** Typing to a lead-made worker is taking control of it. The caller has already refused a phone. */
export function onUserPromptToWorker(ctx: LeadCtx, sessionId: string): void {
  const w = ctx.read().workers.find((x) => x.sessionId === sessionId);
  if (!w || w.gone) return;
  const task = ctx.read().tasks.find((t) => t.id === w.taskId);
  void markInControl(ctx, sessionId, false)
    .then(() => {
      if (task) ctx.event("user_prompted_worker", { t: task.title });
    })
    .catch((err) => ctx.deps.reportError(err, "lead:onUserPromptToWorker"));
}

// ---------------------------------------------------------------------------
// Worker events
// ---------------------------------------------------------------------------

export function onWorkerTurnEnd(ctx: LeadCtx, sessionId: string, info: WorkerTurnEndInfo): void {
  if (ctx.shuttingDown()) return;
  void workerTurnEnd(ctx, sessionId, info).catch((err) => ctx.deps.reportError(err, "lead:onWorkerTurnEnd"));
}

async function workerTurnEnd(ctx: LeadCtx, sessionId: string, info: WorkerTurnEndInfo): Promise<void> {
  const state = ctx.read();
  const worker = state.workers.find((w) => w.sessionId === sessionId);
  const task = worker ? state.tasks.find((t) => t.id === worker.taskId) : undefined;
  if (!worker || !task || worker.gone) return;

  const tail = stripAnsi(info.reportTail).slice(-REPORT_TAIL_CHARS);
  const ringBuf = ctx.reports.get(sessionId) ?? [];
  ringBuf.push(tail);
  if (ringBuf.length > REPORT_RING) ringBuf.splice(0, ringBuf.length - REPORT_RING);
  ctx.reports.set(sessionId, ringBuf);

  const cwd = worker.profile.checkoutPath;
  const base = task.integration?.base ?? "";
  const [tip, counts, status] = await Promise.all([
    gitOut(ctx, cwd, ["rev-parse", "HEAD"]),
    base ? gitOut(ctx, cwd, ["rev-list", "--left-right", "--count", `${base}...HEAD`]) : Promise.resolve(null),
    gitOut(ctx, cwd, ["status", "--porcelain=v1", "-uall"]),
  ]);
  const [behindRaw, aheadRaw] = (counts ?? "0 0").split(/\s+/);
  const dirtyCount = status ? status.split("\n").filter((l) => l.length > 0).length : 0;

  const limitHit = info.error !== undefined && classifyTurnEndError(info.error as AgentError, info.at)?.kind === "limit_hit";
  const live = state.workers.filter((w) => w.taskId === task.id && !w.gone);
  const goalsDone = task.goals.filter((g) => g.state === "done").length;
  const countStalls = !worker.inControl && !isFinished(task);
  const key = countStalls
    ? await progressKey(ctx.git, live.map((w) => ({ sessionId: w.sessionId, checkoutPath: w.profile.checkoutPath, base })), goalsDone)
    : "";

  const outcome = await ctx.mutate((d) => {
    const t = d.tasks.find((x) => x.id === task.id);
    const w = d.workers.find((x) => x.sessionId === sessionId);
    if (!t || !w) return { step: "none" as const, progressed: false };
    w.lastReportAt = info.at;
    if (tip) w.lastHeadSha = tip;
    if (!countStalls || t.state !== "working") return { step: "none" as const, progressed: false };
    const sinceStall = goalsDone > (ctx.stallGoalCount.get(t.id) ?? goalsDone);
    const r = ctx.stall.onTurnEnd(t.stall, key, { limitHit, goalDoneSinceStall: sinceStall, now: ctx.now() });
    t.stall = r.next;
    const at = ctx.now();
    if (r.step === "replan") {
      ctx.stallGoalCount.set(t.id, goalsDone);
      hist(t, at, "stall", "No progress over several turns; the lead was asked to change the plan.");
    } else if (r.step === "stuck") {
      t.hold = { kind: "stuck", since: at };
      hist(t, at, "stuck", "Stuck a second time; the user was asked.");
      raiseNeedsYou(d, at, { taskId: t.id, kind: "stuck", workerId: sessionId });
    }
    return { step: r.step, progressed: r.step === "progress" };
  });
  if (outcome.progressed) ctx.runaway.recordProgress(sessionId);
  if (outcome.step === "replan") ctx.event("stall_1", { t: task.title });
  if (outcome.step === "stuck") ctx.event("stall_2", { t: task.title });

  ctx.queueLead(
    "lead-report",
    renderLeadReport({
      taskTitle: task.title,
      goalTitles: task.goals.filter((g) => worker.goalIds.includes(g.id)).map((g) => g.title),
      workerName: worker.name,
      tool: worker.tool,
      branch: worker.branch ?? "",
      shortSha: (tip ?? "unknown").slice(0, 8),
      ahead: Number.parseInt(aheadRaw ?? "0", 10) || 0,
      behind: Number.parseInt(behindRaw ?? "0", 10) || 0,
      baseBranch: base,
      dirtyCount,
      reportTail: tail,
    }),
  );
}

export function onWorkerExited(ctx: LeadCtx, sessionId: string, info: { exitCode: number | null; during?: string }): void {
  if (ctx.shuttingDown()) return;
  if (ctx.bridgeStopped.delete(sessionId)) return;
  const state = ctx.read();
  const w = state.workers.find((x) => x.sessionId === sessionId);
  const task = w ? state.tasks.find((t) => t.id === w.taskId) : undefined;
  if (!w || !task || !w.wantRunning) return;
  void ctx
    .mutate((d) => {
      const row = d.workers.find((x) => x.sessionId === sessionId);
      const t = d.tasks.find((x) => x.id === task.id);
      if (!row || !t) return;
      const at = ctx.now();
      row.wantRunning = false;
      row.stoppedAt = at;
      if (isFinished(t)) return;
      hist(t, at, "worker_exited", `Agent stopped unexpectedly: ${row.name}`.slice(0, 200));
      raiseNeedsYou(d, at, {
        taskId: t.id,
        kind: "worker_exited",
        workerId: sessionId,
        detail: { exitCode: info.exitCode ?? -1, ...(info.during ? { during: info.during.slice(0, 64) } : {}) },
      });
    })
    .then(() => {
      if (!isFinished(task)) ctx.event("worker_exited", { t: task.title, code: info.exitCode ?? "unknown", ...(info.during ? { during: info.during } : {}) });
    })
    .catch((err) => ctx.deps.reportError(err, "lead:onWorkerExited"));
}

export function onLeadExited(ctx: LeadCtx, info: { exitCode: number | null }): void {
  if (ctx.shuttingDown()) return;
  const lead = ctx.read().lead;
  if (!lead || (lead.status !== "running" && lead.status !== "paused")) return;
  if (ctx.bridgeStopped.delete(lead.sessionId)) return;
  log.warn({ exitCode: info.exitCode }, "lead_exited");
  void ctx
    .mutate((d) => {
      if (!d.lead || d.lead.sessionId !== lead.sessionId) return;
      const at = ctx.now();
      d.lead.status = "stopped";
      d.lead.stoppedAt = at;
      for (const t of d.tasks) if (!isFinished(t) && t.closedAt === undefined && t.state !== "draft") t.hold ??= { kind: "lead_stopped", since: at };
      if (!openNeedsYou(d, (n) => n.kind === "lead_stopped")) {
        raiseNeedsYou(d, at, { taskId: null, kind: "lead_stopped", detail: { exitCode: info.exitCode ?? -1 } });
      }
    })
    .catch((err) => ctx.deps.reportError(err, "lead:onLeadExited"));
}

// ---------------------------------------------------------------------------
// Lead lifecycle
// ---------------------------------------------------------------------------

export async function openLead(ctx: LeadCtx, actor: Actor, input: { tool: string; concurrency: number }): Promise<Result> {
  requireUser(actor, "open the lead");
  const existing = ctx.read().lead;
  if (existing && existing.status !== "closed") throw new LeadRefusal("LEAD_ALREADY_OPEN", "The lead is already open.");
  const status = ctx.deps.leadToolStatus(input.tool);
  if (status === "unknown") throw new LeadRefusal("LEAD_VENDOR_UNKNOWN", `${input.tool} is not a tool this computer knows.`);
  if (status === "not_capable") throw new LeadRefusal("LEAD_NOT_CAPABLE", `${input.tool} cannot be the lead on this computer.`);
  const entry = await ctx.deps.sessions.create("Lead", {
    tool: input.tool,
    mode: "chat",
    approvalPolicy: "default",
    leadRole: "lead",
  });
  // Written before the row starts: a crash in between leaves a lead the store
  // knows, never a running agent with tools and no record.
  await ctx.mutate((d) => {
    if (d.lead) ring.pastLead(d, d.lead.sessionId);
    d.lead = { sessionId: entry.id, tool: input.tool, concurrency: input.concurrency, status: "running", openedAt: ctx.now() };
  });
  await ctx.deps.sessions.start(entry.id);
  return { sessionId: entry.id };
}

export async function closeLead(ctx: LeadCtx, actor: Actor): Promise<Result> {
  requireUser(actor, "close the lead");
  const lead = ctx.read().lead;
  if (!lead || lead.status === "closed") throw new LeadRefusal("LEAD_NOT_OPEN", "The lead is not open.");
  const kept: { taskId: string; title: string; branches: string[] }[] = [];
  for (const t of ctx.read().tasks.filter((x) => x.closedAt === undefined && x.state !== "draft")) {
    const u = await unmergedWork(ctx, t);
    if (u.branches.length > 0) kept.push({ taskId: t.id, title: t.title, branches: u.branches.slice(0, 10) });
  }
  const ids = await ctx.mutate((d) => {
    if (!d.lead) return [];
    const at = ctx.now();
    for (const t of d.tasks) {
      if (t.state === "working") {
        t.state = "paused";
        hist(t, at, "task_paused", "The lead was closed.");
      }
    }
    const running = d.workers.filter((w) => !w.gone);
    for (const w of d.workers) w.wantRunning = false;
    ring.pastLead(d, d.lead.sessionId);
    d.lead.status = "closed";
    d.lead.closedAt = at;
    return running.map((w) => w.sessionId);
  });
  ctx.bridgeStopped.add(lead.sessionId);
  await stopWorkerSessions(ctx, ids);
  try { await ctx.deps.sessions.stop(lead.sessionId); } catch (err) { ctx.deps.reportError(err, "lead:closeLead"); }
  ctx.outbox.forget(lead.sessionId);
  ctx.notice({ kind: "closed", kept: kept.slice(0, 50) });
  return {};
}

export async function pauseLead(ctx: LeadCtx, actor: Actor): Promise<Result> {
  requireUser(actor, "pause the lead");
  await ctx.mutate((d) => {
    if (!d.lead || d.lead.status !== "running") throw new LeadRefusal("LEAD_NOT_OPEN", "The lead is not running.");
    d.lead.status = "paused";
    d.lead.pausedAt = ctx.now();
  });
  ctx.event("lead_paused");
  return {};
}

export async function resumeLead(ctx: LeadCtx, actor: Actor): Promise<Result> {
  requireUser(actor, "resume the lead");
  await ctx.mutate((d) => {
    if (!d.lead || d.lead.status !== "paused") throw new LeadRefusal("LEAD_NOT_OPEN", "The lead is not paused.");
    d.lead.status = "running";
    delete d.lead.pausedAt;
  });
  ctx.event("lead_resumed");
  // A bridge restart can leave a paused Lead's row stopped; resuming has to bring it back.
  const lead = ctx.read().lead;
  if (lead && !ctx.deps.sessions.isRunning(lead.sessionId)) {
    ctx.bridgeStopped.delete(lead.sessionId);
    try { await ctx.deps.sessions.start(lead.sessionId); } catch (err) { ctx.deps.reportError(err, "lead:resumeLead"); }
  }
  ctx.outbox.drainAll();
  return {};
}

export async function stopAll(ctx: LeadCtx, actor: Actor): Promise<Result> {
  requireUser(actor, "stop all work");
  const ids = await ctx.mutate((d) => {
    if (!d.lead || d.lead.status === "closed") throw new LeadRefusal("LEAD_NOT_OPEN", "The lead is not open.");
    const at = ctx.now();
    if (d.lead.status === "running") {
      d.lead.status = "paused";
      d.lead.pausedAt = at;
    }
    for (const t of d.tasks) {
      if (t.state === "working") {
        t.state = "paused";
        hist(t, at, "task_paused", "The user stopped all work.");
      }
    }
    const live = d.workers.filter((w) => !w.gone);
    for (const w of live) w.wantRunning = false;
    return live.map((w) => w.sessionId);
  });
  await stopWorkerSessions(ctx, ids);
  ctx.event("lead_paused");
  return {};
}

export async function restartLead(ctx: LeadCtx, actor: Actor): Promise<Result> {
  requireUser(actor, "restart the lead");
  const lead = ctx.read().lead;
  if (!lead || lead.status !== "stopped") throw new LeadRefusal("LEAD_NOT_OPEN", "The lead has not stopped.");
  await ctx.mutate((d) => {
    if (!d.lead) return;
    const at = ctx.now();
    d.lead.status = "running";
    delete d.lead.stoppedAt;
    for (const t of d.tasks) if (t.hold?.kind === "lead_stopped") delete t.hold;
    resolveNeedsYou(d, at, (n) => n.kind === "lead_stopped");
  });
  ctx.bridgeStopped.delete(lead.sessionId);
  await ctx.deps.sessions.start(lead.sessionId);
  ctx.event("restarted", { resumed: "", withdrawn: "", interrupted: "" });
  ctx.outbox.drainAll();
  return {};
}

export async function setConcurrency(ctx: LeadCtx, actor: Actor, input: { concurrency: number }): Promise<Result> {
  requireUser(actor, "change the limit");
  await ctx.mutate((d) => {
    if (!d.lead || d.lead.status === "closed") throw new LeadRefusal("LEAD_NOT_OPEN", "The lead is not open.");
    d.lead.concurrency = input.concurrency;
  });
  await assignSlots(ctx);
  return {};
}

// ---------------------------------------------------------------------------
// Close task, auto-close and cleanup
// ---------------------------------------------------------------------------

interface Copy {
  worker: LeadWorker;
  removable: boolean;
  reason?: "unmerged" | "uncommitted";
}

async function inspectCopies(ctx: LeadCtx, task: LeadTask, workers: readonly LeadWorker[]): Promise<Copy[]> {
  const base = task.integration?.base;
  const out: Copy[] = [];
  for (const worker of workers) {
    const cwd = worker.profile.checkoutPath;
    const status = await ctx.git(cwd, ["status", "--porcelain=v1", "-uall"]);
    if (status.exitCode !== 0 || status.stdout.trim().length > 0) {
      out.push({ worker, removable: false, reason: "uncommitted" });
      continue;
    }
    const tip = worker.branch ? await gitOut(ctx, ctx.projectPath, ["rev-parse", worker.branch]) : null;
    const merged = tip && base ? (await ctx.git(ctx.projectPath, ["merge-base", "--is-ancestor", tip, base])).exitCode === 0 : false;
    const checkoutId = ctx.deps.sessions.get(worker.sessionId)?.checkoutId;
    const record = checkoutId ? await ctx.deps.worktrees.recordFor(ctx.projectId, checkoutId) : undefined;
    const owned = record?.leadOwnerTaskId === task.id;
    out.push(merged && owned ? { worker, removable: true } : { worker, removable: false, reason: "unmerged" });
  }
  return out;
}

export async function closePreview(ctx: LeadCtx, taskId: string): Promise<ClosePreview> {
  const task = findTask(ctx.read(), taskId);
  if (!isFinished(task)) throw new LeadRefusal("TASK_NOT_FINISHED", "Only a finished task can be closed.");
  const copies = await inspectCopies(ctx, task, ctx.read().workers.filter((w) => w.taskId === taskId && !w.gone));
  return {
    removable: copies.filter((c) => c.removable).length,
    kept: copies.filter((c) => !c.removable).map((c) => ({ branch: c.worker.branch ?? "", reason: c.reason ?? "unmerged" })),
  };
}

async function cleanupCopies(
  ctx: LeadCtx,
  task: LeadTask,
  workers: readonly LeadWorker[],
): Promise<{ removed: number; kept: { branch: string; reason: "unmerged" | "uncommitted" | "held" }[]; held: { branch: string; reason: string }[] }> {
  const copies = await inspectCopies(ctx, task, workers);
  let removed = 0;
  const kept: { branch: string; reason: "unmerged" | "uncommitted" | "held" }[] = [];
  const held: { branch: string; reason: string }[] = [];
  const goneIds: string[] = [];
  for (const c of copies) {
    const id = c.worker.sessionId;
    const branch = c.worker.branch ?? "";
    ctx.ledger.retire(id);
    const checkoutId = ctx.deps.sessions.get(id)?.checkoutId;
    if (c.removable && checkoutId) {
      try {
        await ctx.deps.worktrees.remove({ checkoutId, force: true, deleteBranch: true });
        await ctx.deps.sessions.delete(id);
        removed += 1;
        goneIds.push(id);
        continue;
      } catch (err) {
        const code = (err as { code?: string }).code ?? "ERROR";
        log.warn({ taskId: task.id, workerId: id, code }, "lead_cleanup_failed");
        held.push({ branch, reason: code === CLOSE_HELD_CODE ? "held" : code });
        kept.push({ branch, reason: "held" });
      }
    } else {
      kept.push({ branch, reason: c.reason ?? "unmerged" });
    }
    try { ctx.deps.sessions.archive(id); } catch { /* the row may already be gone */ }
  }
  if (goneIds.length > 0) {
    await ctx.mutate((d) => {
      for (const w of d.workers) if (goneIds.includes(w.sessionId)) w.gone = true;
    });
  }
  return { removed, kept, held };
}

export async function closeTask(
  ctx: LeadCtx,
  actor: Actor,
  input: { taskId: string },
  cause: "user" | "auto" = "user",
): Promise<Result> {
  requireUser(actor, "close a task");
  const attemptId = randomUUID();
  const claim = await ctx.mutate(
    (d) => {
      const t = findTask(d, input.taskId);
      if (!isFinished(t)) throw new LeadRefusal("TASK_NOT_FINISHED", "Only a finished task can be closed.");
      notBusy(t);
      t.busy = { op: "close_task", attemptId, since: ctx.now() };
      const live = d.workers.filter((w) => w.taskId === t.id && !w.gone);
      for (const w of live) w.wantRunning = false;
      return { workers: live, task: t as LeadTask };
    },
    { durable: true },
  );
  try {
    await stopWorkerSessions(ctx, claim.workers.map((w) => w.sessionId));
    const result = await cleanupCopies(ctx, claim.task, claim.workers);
    await ctx.mutate((d) => {
      const t = d.tasks.find((x) => x.id === input.taskId);
      if (!t || t.busy?.attemptId !== attemptId) return;
      const at = ctx.now();
      delete t.busy;
      t.closedAt = at;
      hist(t, at, cause === "auto" ? "auto_closed" : "task_closed", cause === "auto" ? "Closed after 7 days." : "Task closed.");
      withdrawApprovals(d, at, (a) => a.taskId === t.id);
      resolveNeedsYou(d, at, (n) => n.taskId === t.id && n.kind !== "cleanup_held");
      for (const h of result.held) raiseNeedsYou(d, at, { taskId: t.id, kind: "cleanup_held", detail: { branch: h.branch.slice(0, 200), reason: h.reason.slice(0, 100) } });
    });
    if (cause === "auto") ctx.event("auto_closed", { t: claim.task.title });
    return { removed: result.removed, kept: result.kept };
  } catch (err) {
    await ctx.mutate((d) => {
      const t = d.tasks.find((x) => x.id === input.taskId);
      if (t?.busy?.attemptId === attemptId) delete t.busy;
    }).catch(() => undefined);
    throw err;
  }
}

/** Retries a held cleanup: the same checks and removal, against whatever copies are still registered. */
export async function retryCleanup(ctx: LeadCtx, needsYouId: string): Promise<Result> {
  const ny = ctx.read().needsYou.find((n) => n.id === needsYouId);
  const task = ny?.taskId ? ctx.read().tasks.find((t) => t.id === ny.taskId) : undefined;
  if (!ny || !task) throw new LeadRefusal("UNKNOWN_TASK", "That task is gone.");
  notBusy(task);
  const attemptId = randomUUID();
  const workers = await ctx.mutate(
    (d) => {
      const t = d.tasks.find((x) => x.id === task.id)!;
      notBusy(t);
      t.busy = { op: "close_task", attemptId, since: ctx.now() };
      return d.workers.filter((w) => w.taskId === t.id && !w.gone);
    },
    { durable: true },
  );
  try {
    const result = await cleanupCopies(ctx, task, workers);
    await ctx.mutate((d) => {
      const t = d.tasks.find((x) => x.id === task.id);
      if (t?.busy?.attemptId === attemptId) delete t.busy;
      const at = ctx.now();
      resolveNeedsYou(d, at, (n) => n.id === needsYouId);
      for (const h of result.held) raiseNeedsYou(d, at, { taskId: task.id, kind: "cleanup_held", detail: { branch: h.branch.slice(0, 200), reason: h.reason.slice(0, 100) } });
    });
    return { removed: result.removed, kept: result.kept };
  } catch (err) {
    await ctx.mutate((d) => {
      const t = d.tasks.find((x) => x.id === task.id);
      if (t?.busy?.attemptId === attemptId) delete t.busy;
    }).catch(() => undefined);
    throw err;
  }
}

export async function autoCloseFinished(ctx: LeadCtx): Promise<string[]> {
  const now = ctx.now();
  const due = ctx.read().tasks.filter(
    (t) => t.closedAt === undefined && isFinished(t) && !t.busy && t.finishedAt !== undefined && now - t.finishedAt >= DONE_AUTO_CLOSE_MS,
  );
  const closed: string[] = [];
  for (const t of due) {
    try {
      await closeTask(ctx, "user", { taskId: t.id }, "auto");
      closed.push(t.id);
    } catch (err) {
      ctx.deps.reportError(err, "lead:autoClose");
    }
  }
  return closed;
}
