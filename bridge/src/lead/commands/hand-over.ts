// Handing a session of the user's to the Lead and giving it back. The folder, the
// branch and the conversation are the user's throughout: nothing here deletes or
// archives them.

import { randomUUID } from "node:crypto";
import {
  LeadRefusal,
  branchToStore,
  isFinished,
  isHandedOver,
  sharesProjectFolder,
  type LeadHandOver,
  type LeadStoreState,
  type LeadTask,
  type LeadWorker,
} from "../contracts";
import { ensureEvidenceInbox } from "../evidence";
import type { LeadCtx, LeadSessionRow } from "../service";
import { ring } from "../store";
import { renderLeadUser, renderWorkerPreamble } from "../templates";
import { syncWorkerDecisions } from "./decisions";
import {
  assignSlots,
  currentBranch,
  findTask,
  hist,
  markCancelled,
  notBusy,
  refuseReleased,
  releasingClaim,
  requireUser,
  resolveNeedsYou,
  stopWorkerSessions,
  uncommittedCount,
  withdrawApprovals,
  type Actor,
  type Result,
} from "./tasks";
import {
  assertCanSend,
  assertWorkerTool,
  firstMessage,
  freshWork,
  gateRefusal,
  makeAgentRoom,
  noteDecisionsSent,
  profileFor,
  sendThroughGate,
} from "./workers";

/** The folder a session runs in, or undefined when the session or its copy is gone. */
export async function sessionFolder(ctx: LeadCtx, sessionId: string): Promise<string | undefined> {
  const checkoutId = ctx.deps.sessions.get(sessionId)?.checkoutId;
  if (checkoutId === undefined) return undefined;
  if (checkoutId === "main") return ctx.projectPath;
  return (await ctx.deps.worktrees.recordFor(ctx.projectId, checkoutId))?.path;
}

const noSession = () => new LeadRefusal("HAND_OVER_NO_SESSION", "There is no such session in this project.");

export const sessionTool = (row: LeadSessionRow | undefined): string => row?.tool ?? row?.agentKey ?? "unknown";

/** Refuses a session that could not be continued now. */
async function requireContinuable(ctx: LeadCtx, sessionId: string): Promise<string> {
  const folder = await sessionFolder(ctx, sessionId);
  if (folder === undefined) throw noSession();
  const refusal = ctx.deps.sessions.handOverRefusal(sessionId, folder);
  if (refusal) throw refusal;
  return folder;
}

/** What a folder the user also works in has now. A folder that is gone answers nothing instead of failing the caller. */
async function folderNow(ctx: LeadCtx, folder: string): Promise<{ branch: string | null; uncommitted?: number }> {
  const [branch, uncommitted] = await Promise.all([
    currentBranch(ctx, folder).catch(() => null),
    uncommittedCount(ctx, folder).catch(() => null),
  ]);
  return { branch, ...(uncommitted !== null ? { uncommitted } : {}) };
}

/** The session is already the user's while the store still names it as an agent: the row changes first and the store after it. */
export function givenBack(ctx: LeadCtx, w: LeadWorker): boolean {
  if (!isHandedOver(w)) return false;
  const row = ctx.deps.sessions.get(w.sessionId);
  return row?.leadHandedOver !== true || row.leadTaskId !== w.taskId;
}

const heldBy = (d: Pick<LeadStoreState, "workers">, sessionId: string): LeadWorker | undefined =>
  d.workers.find((w) => w.sessionId === sessionId && isHandedOver(w) && !w.gone);

/** The live task a session is promised to or works on. */
function handOverHolder(d: LeadStoreState, sessionId: string, exceptTaskId?: string): LeadTask | undefined {
  const holder = heldBy(d, sessionId)?.taskId;
  return d.tasks.find((t) => t.id !== exceptTaskId && t.closedAt === undefined
    && (t.id === holder || (t.handOver?.sessionId === sessionId && t.handOver.step !== "released" && !isFinished(t))));
}

export function requireUnheld(d: LeadStoreState, sessionId: string, exceptTaskId?: string): void {
  const holder = handOverHolder(d, sessionId, exceptTaskId);
  if (holder) throw new LeadRefusal("HAND_OVER_TAKEN", `This session is already on the task "${holder.title}".`);
}

type ReplyState = "stopped" | "waiting_for_user" | "replying" | "idle";

function replyState(ctx: LeadCtx, sessionId: string): ReplyState {
  const { sessions, delivery } = ctx.deps;
  if (!sessions.isRunning(sessionId)) return "stopped";
  if (sessions.get(sessionId)?.workStatus === "attention") return "waiting_for_user";
  return delivery.busDeliverable(sessionId) ? "idle" : "replying";
}

/** What a task whose hand over has not begun waits for. */
export function handOverWaitsFor(ctx: LeadCtx, h: LeadHandOver): "lead_paused" | "waiting_for_user" | "replying" | "ready" {
  if (ctx.read().lead?.status !== "running") return "lead_paused";
  const state = replyState(ctx, h.sessionId);
  return h.now || state === "stopped" || state === "idle" ? "ready" : state;
}

/** Checks a session the user puts on a message, and gathers what the Lead is told about it. */
export async function attachSession(
  ctx: LeadCtx,
  sessionId: string,
): Promise<NonNullable<Parameters<typeof renderLeadUser>[0]["handOver"]>> {
  const folder = await requireContinuable(ctx, sessionId);
  const row = ctx.deps.sessions.get(sessionId);
  const tool = sessionTool(row);
  assertWorkerTool(ctx, tool);
  requireUnheld(ctx.read(), sessionId);
  const { branch, uncommitted } = await folderNow(ctx, folder);
  const name = (row?.name?.trim() || tool).slice(0, 60);
  return { name, sessionId, tool, branch, uncommitted, state: replyState(ctx, sessionId).replaceAll("_", " ") };
}

/** Ends every message that offers the session, so the Lead may neither read it nor plan with it until the user offers it again. */
export function endPromise(d: LeadStoreState, sessionId: string): void {
  for (const m of d.userMessages) if (m.handOver?.sessionId === sessionId) m.handOver.ended = true;
}

function dropCards(d: LeadStoreState, at: number, sessionId: string): void {
  withdrawApprovals(d, at, (a) => a.workerId === sessionId);
  resolveNeedsYou(d, at, (n) => n.workerId === sessionId);
}

function markReleased(d: LeadStoreState, at: number, sessionId: string, o: { branch?: string | null; takenBack?: true } = {}): void {
  const w = heldBy(d, sessionId);
  if (w) {
    w.gone = true;
    w.wantRunning = false;
    w.stoppedAt = at;
    delete w.inControl;
    delete w.cleanupHeldSince;
  }
  for (const t of d.tasks) {
    const h = t.handOver;
    if (h?.sessionId !== sessionId || (h.step !== "running" && h.step !== "restarting")) continue;
    h.step = "released";
    h.since = at;
    if (o.branch) h.branch = branchToStore(o.branch);
    if (o.takenBack) h.takenBack = true;
    // The end of a declared wait would queue a task that nobody is left to run.
    delete t.waitingOnTaskId;
    hist(t, at, "hand_over_released", `Session given back to the user: ${h.name}`);
  }
  endPromise(d, sessionId);
  dropCards(d, at, sessionId);
}

/** Runs after the caller's own changes, so a task they ended is not paused first. */
function pauseReleased(d: LeadStoreState, at: number, sessionIds: readonly string[]): void {
  for (const t of d.tasks) {
    if (t.handOver?.step !== "released" || !sessionIds.includes(t.handOver.sessionId)) continue;
    if (t.state !== "working" && t.state !== "queued") continue;
    t.state = "paused";
    hist(t, at, "task_paused", "Task paused: the user has the session back.");
  }
}

type ReleaseOptions = { takenBack?: true; commit?: (d: LeadStoreState, at: number) => void };

/**
 * Gives the handed-over sessions among `workers` back to the user. `commit` always runs, in the same write that records
 * it: two writes would leave, after a crash between them, a task that looks alive with nobody to run it.
 *
 * Only a session the user takes back runs again.
 *
 * The session row changes before the store. A crash in between leaves an unmarked session with a live worker, which the
 * next start settles; the other order would leave a contained session that nobody manages.
 */
async function releaseHandedOver(ctx: LeadCtx, workers: readonly LeadWorker[], opts: ReleaseOptions): Promise<void> {
  const mine = workers.filter((w) => isHandedOver(w) && !w.gone);
  if (mine.length === 0 && !opts.commit) return;
  const branches = new Map<string, string | null>();
  for (const w of mine) {
    const id = w.sessionId;
    // Before the stop: once the agent runs again it can move to another branch.
    branches.set(id, await currentBranch(ctx, w.profile.checkoutPath).catch(() => null));
    ctx.outbox.forget(id);
    await ctx.deps.sessions.releaseFromLead(id, { restart: opts.takenBack === true });
  }
  try {
    await ctx.mutate((d) => {
      const at = ctx.now();
      for (const [id, branch] of branches) markReleased(d, at, id, { branch, takenBack: opts.takenBack });
      opts.commit?.(d, at);
      pauseReleased(d, at, [...branches.keys()]);
    }, { durable: true });
  } catch (err) {
    ctx.deps.reportError(err, "lead:releaseHandedOver");
    if (opts.commit) throw err;
  }
  for (const id of branches.keys()) {
    // A line may have been queued since the first time, and must not reach the user's own session.
    ctx.outbox.forget(id);
    ctx.bridgeStopped.delete(id);
    ctx.ledger.retire(id);
  }
}

/** Ends agents for good: all are stopped, and a session of the user's is given back. Stopping alone keeps it with the Lead. */
export async function endWorkers(ctx: LeadCtx, workers: readonly LeadWorker[], { why, ...release }: ReleaseOptions & { why?: string } = {}): Promise<void> {
  await stopWorkerSessions(ctx, workers.map((w) => w.sessionId), why);
  await releaseHandedOver(ctx, workers, release);
}

/** The user takes their session back: it runs again as their own, and the task ends unless it is done. */
export async function takeBack(ctx: LeadCtx, actor: Actor, input: { sessionId: string }): Promise<Result> {
  requireUser(actor, "take a session back");
  const attemptId = randomUUID();
  const claim = await ctx.mutate(
    (d) => {
      const w = heldBy(d, input.sessionId);
      if (!w) throw new LeadRefusal("UNKNOWN_WORKER", "The orchestrator does not have that session.");
      const t = findTask(d, w.taskId);
      notBusy(t);
      t.busy = { op: "cancel_task", attemptId, since: ctx.now() };
      w.wantRunning = false;
      return { worker: w, taskId: t.id, title: t.title, done: isFinished(t) };
    },
    { durable: true },
  );
  await releasingClaim(ctx, claim.taskId, attemptId, () => endWorkers(ctx, [claim.worker], {
    why: "the user took the session back",
    takenBack: true,
    commit: (d, at) => {
      const t = d.tasks.find((x) => x.id === claim.taskId);
      if (t?.busy?.attemptId !== attemptId) return;
      delete t.busy;
      if (!isFinished(t)) markCancelled(ctx, d, t, at, "You took this back.");
    },
  }));
  ctx.event("hand_over_taken_back", { t: claim.title, w: claim.worker.name, ...(claim.done ? { done: 1 } : {}) }, [claim.taskId]);
  await assignSlots(ctx);
  return {};
}

/**
 * At start-up, makes the session rows and the store agree on who has each session. Whatever they disagree on goes back
 * to the user and is never adopted: the session is theirs, and a task the store lost can no longer say what it was for.
 */
export async function reconcileHandedOver(ctx: LeadCtx): Promise<void> {
  const before = ctx.read();
  const leadOpen = before.lead !== null && before.lead.status !== "closed";
  for (const row of ctx.deps.sessions.list()) {
    if (!row.leadHandedOver) continue;
    const w = heldBy(before, row.id);
    const t = w && before.tasks.find((x) => x.id === w.taskId);
    if (leadOpen && w && !givenBack(ctx, w) && t && t.closedAt === undefined && t.state !== "cancelled" && t.handOver?.step === "running") continue;
    // It can be running: the user resets damaged data while sessions are open.
    await ctx.deps.sessions.releaseFromLead(row.id, { restart: false });
    ctx.outbox.forget(row.id);
  }

  const interrupted = before.tasks.flatMap((t) => (t.handOver?.step === "restarting" ? [t.handOver.sessionId] : []));
  const loose = before.workers.filter((w) => !w.gone && !interrupted.includes(w.sessionId) && givenBack(ctx, w)).map((w) => w.sessionId);
  const unmanned = before.tasks
    .filter((t) => t.handOver?.step === "running" && !heldBy(before, t.handOver.sessionId))
    .map((t) => t.handOver!.sessionId);
  const over = [...new Set([...loose, ...unmanned])];
  if (interrupted.length === 0 && over.length === 0) return;
  await ctx.mutate((d) => {
    const at = ctx.now();
    for (const t of d.tasks) {
      if (t.handOver?.step !== "restarting") continue;
      t.handOver.step = "waiting";
      t.handOver.since = at;
    }
    d.workers = d.workers.filter((w) => w.gone || !isHandedOver(w) || !interrupted.includes(w.sessionId));
    for (const id of interrupted) dropCards(d, at, id);
    for (const id of over) markReleased(d, at, id);
    pauseReleased(d, at, over);
  }, { durable: true });
  // The queue is stored apart from the workers, so a line from before could still reach the user's session.
  for (const id of [...interrupted, ...over]) ctx.outbox.forget(id);
}

// ---------------------------------------------------------------------------
// Taking a session
// ---------------------------------------------------------------------------

/** The Lead's start of a task that continues the user's session. It only asks: the session is taken once its reply or question ends. */
export async function adoptSession(ctx: LeadCtx, task: LeadTask, input: { instruction: string; earlierTaskIds?: string[] | undefined }): Promise<Result> {
  refuseReleased(task);
  assertCanSend(ctx, task, "start");
  const { sessionId, name, tool } = task.handOver!;
  if (heldBy(ctx.read(), sessionId)) {
    throw new LeadRefusal("WORKER_LIMIT", "The user's session already works on this task; send it the work with send_to_worker.");
  }
  if (input.earlierTaskIds) {
    throw new LeadRefusal("INVALID_ARGUMENT", "earlierTaskIds is not for a session the user handed over. Put what it needs from those reports in the instruction.");
  }
  await requireContinuable(ctx, sessionId);
  assertWorkerTool(ctx, tool);
  const reason = await ctx.mutate((d) => {
    const t = findTask(d, task.id);
    assertCanSend(ctx, t, "start");
    const h = t.handOver;
    if (!h || (h.step !== "planned" && h.step !== "waiting")) throw new LeadRefusal("TASK_BUSY", "The session is already being taken over.");
    h.instruction = input.instruction;
    if (h.step === "planned") plannedToWaiting(t, h, ctx.now());
    // Read before this write is out, because the write itself can begin the hand over.
    return handOverWaitsFor(ctx, h);
  }, { durable: true });
  return { status: "waiting", workerId: sessionId, tool, name, reason };
}

/** A mode switch under way always finishes first: it stops and starts the session itself. */
function readyToTake(ctx: LeadCtx, h: LeadHandOver): boolean {
  if (ctx.deps.sessions.isFlipping(h.sessionId)) return false;
  return h.now === true || !ctx.deps.sessions.isRunning(h.sessionId) || ctx.deps.delivery.busDeliverable(h.sessionId);
}

const mayTake = (ctx: LeadCtx, d: LeadStoreState, t: LeadTask): boolean =>
  t.handOver?.step === "waiting" && t.state === "working" && !t.hold && !t.busy && d.lead?.status === "running" && readyToTake(ctx, t.handOver);

/**
 * Begins every hand over whose session is free now, and stops waiting for a task that no longer runs. It is called while a
 * status change is being published, so it only starts work: nothing here writes or stops before it returns.
 */
export function sweepHandOvers(ctx: LeadCtx): void {
  if (!ctx.recovered) return;
  const report = (err: unknown) => ctx.deps.reportError(err, "lead:sweepHandOvers");
  const state = ctx.read();
  for (const task of state.tasks) {
    if (task.handOver?.step !== "waiting") continue;
    if (mayTake(ctx, state, task)) void tryHandOver(ctx, task.id).catch(report);
    if (task.state === "working") continue;
    void ctx.mutate((d) => {
      const t = d.tasks.find((x) => x.id === task.id);
      if (t?.handOver?.step === "waiting" && t.state !== "working") backToPlanned(t, ctx.now());
    }).catch(report);
  }
}

function plannedToWaiting(t: LeadTask, h: LeadHandOver, at: number): void {
  h.step = "waiting";
  h.since = at;
  delete h.failed;
  hist(t, at, "hand_over_waiting", `Waiting to take over the session: ${h.name}`);
}

function backToPlanned(t: LeadTask, at: number): void {
  t.handOver!.step = "planned";
  t.handOver!.since = at;
  delete t.handOver!.now;
}

/** Takes a waiting session over: restarted in chat as the task's agent, or left with the user and stopped when anything fails. */
async function tryHandOver(ctx: LeadCtx, taskId: string): Promise<void> {
  const attemptId = randomUUID();
  const ours = (t: LeadTask | undefined): t is LeadTask & { handOver: LeadHandOver } =>
    t?.busy?.attemptId === attemptId && t.handOver?.step === "restarting";
  const task = await ctx.mutate((d) => {
    const t = d.tasks.find((x) => x.id === taskId);
    if (!t || !mayTake(ctx, d, t)) return undefined;
    t.busy = { op: "start_worker", attemptId, since: ctx.now() };
    t.handOver!.step = "restarting";
    t.handOver!.since = ctx.now();
    return t;
  }, { durable: true });
  if (!task || ctx.shuttingDown()) return;
  const { sessionId, name, tool, instruction } = task.handOver!;

  /** True when a reply opened since the claim: the task then waits again, and nothing was done to the session. */
  const waitsAgain = async (): Promise<boolean> => {
    const h = ctx.read().tasks.find((x) => x.id === taskId)?.handOver;
    if (!h || readyToTake(ctx, h)) return false;
    await ctx.mutate((d) => {
      const t = d.tasks.find((x) => x.id === taskId);
      if (!ours(t)) return;
      delete t.busy;
      t.handOver.step = "waiting";
      t.handOver.since = ctx.now();
    }, { durable: true });
    return true;
  };
  if (await waitsAgain()) return;
  // An attempt that a crash cut off may have left its first message here.
  ctx.outbox.forget(sessionId);

  // At shutdown every session is being stopped, so a failure then is not one; the next start redoes the whole attempt.
  const whileUp = async <T>(work: Promise<T>): Promise<T> => {
    const v = await work;
    if (ctx.shuttingDown()) throw new Error("The bridge is shutting down.");
    return v;
  };
  const changed = () => new LeadRefusal("TASK_NOT_ACTIVE", "The task changed while the session was being taken over.");
  let sent: { decisionIds: string[]; omitted: number; held: boolean; branch: string | null; uncommitted: number; shared: boolean };
  try {
    // Before room is made, so no other agent is stopped for a session that cannot be taken.
    const folder = await whileUp(requireContinuable(ctx, sessionId));
    const checkoutId = ctx.deps.sessions.get(sessionId)?.checkoutId;
    if (checkoutId === undefined) throw noSession();
    ring.assertWorkerFits(ctx.read());
    await whileUp(makeAgentRoom(ctx));
    const evidenceDir = await whileUp(ensureEvidenceInbox(ctx.projectId, taskId));
    const { branch, uncommitted = 0 } = await whileUp(folderNow(ctx, folder));
    const profile = await whileUp(profileFor(ctx, folder, checkoutId === "main" ? null : branch, checkoutId));
    // The user can have typed during the git calls or while room was made, and the stop would cut that reply off.
    if (await waitsAgain()) return;

    await whileUp(ctx.deps.sessions.handOverToLead(sessionId, taskId, folder, async () => {
      if (ctx.shuttingDown()) throw changed();
      // What the session reported for an earlier task proves nothing for this one.
      ctx.reports.delete(sessionId);
      ctx.fullReports.delete(sessionId);
      ctx.bridgeStopped.delete(sessionId);
      ctx.decisionTurns.delete(sessionId);
      await ctx.mutate((d) => {
        const t = d.tasks.find((x) => x.id === taskId);
        if (!ours(t) || t.state !== "working") throw changed();
        // Agents are looked up by session, so a row left from an earlier hand over would be found first.
        d.workers = d.workers.filter((w) => w.sessionId !== sessionId);
        ring.worker(d, {
          sessionId,
          taskId,
          tool,
          name,
          branch: branch && branchToStore(branch),
          checkoutKind: checkoutId === "main" ? "project" : "managed-worktree",
          handedOver: true,
          startedAt: ctx.now(),
          wantRunning: true,
          profile,
        });
      }, { durable: true });
    }));

    const holds = (d: LeadStoreState): boolean => {
      const t = d.tasks.find((x) => x.id === taskId);
      return ours(t) && t.state === "working" && heldBy(d, sessionId)?.taskId === taskId;
    };
    if (!holds(ctx.read())) throw changed();
    const preamble = renderWorkerPreamble({ place: "handed_over", checkoutPath: folder, ...(branch !== null ? { branch } : {}), evidenceDir });
    const first = firstMessage(ctx, taskId, preamble, freshWork(ctx, task, instruction).text);
    const outcome = await whileUp(sendThroughGate(ctx, taskId, sessionId, first.text));
    if (outcome.status === "refused") throw gateRefusal(outcome);

    await ctx.mutate((d) => {
      if (!holds(d)) throw changed();
      const t = findTask(d, taskId);
      const h = t.handOver!;
      const at = ctx.now();
      delete t.busy;
      h.step = "running";
      h.since = at;
      delete h.instruction;
      delete h.now;
      delete h.failed;
      for (const g of t.goals) if (g.state === "open") g.state = "active";
      hist(t, at, "worker_started", `Agent started: ${name}`);
    }, { durable: true });
    sent = {
      decisionIds: first.ids, omitted: first.omitted, held: outcome.status === "held_for_approval", branch, uncommitted, shared: checkoutId === "main",
    };
  } catch (err) {
    if (ctx.shuttingDown()) return;
    await failHandOver(ctx, taskId, sessionId, attemptId, err);
    return;
  }
  await noteDecisionsSent(ctx, sessionId, sent.decisionIds);
  if (sent.omitted > 0) void syncWorkerDecisions(ctx, [sessionId]);
  ctx.event("hand_over_ready", {
    t: task.title, w: name, workerId: sessionId, branch: sent.branch ?? "", n: sent.uncommitted, ...(sent.shared ? { shared: 1 } : {}), ...(sent.held ? { held: 1 } : {}),
  }, [taskId]);
}

/** Ends an attempt that did not finish. What it writes depends on what the task says now: the user may have stopped it, or closed the Lead, meanwhile. */
async function failHandOver(ctx: LeadCtx, taskId: string, sessionId: string, attemptId: string, err: unknown): Promise<void> {
  await ctx.deps.sessions.releaseFromLead(sessionId, { restart: false });
  ctx.outbox.forget(sessionId);
  if (ctx.shuttingDown()) return;
  if (!(err instanceof LeadRefusal)) ctx.deps.reportError(err, "lead:tryHandOver");
  const failed = err instanceof LeadRefusal
    ? { code: err.code, message: err.message.slice(0, 300) }
    : { code: "HAND_OVER_FAILED", message: "Something went wrong while the session was being taken over." };
  const told = await ctx.mutate((d) => {
    const t = d.tasks.find((x) => x.id === taskId);
    if (t?.busy?.attemptId !== attemptId) return undefined;
    delete t.busy;
    // Closing the Lead has given the session back already.
    if (t.handOver?.step !== "restarting") return undefined;
    const at = ctx.now();
    // The close is about to: whichever of the two is first, the task ends the same.
    if (d.lead?.status === "closed" && heldBy(d, sessionId)) {
      markReleased(d, at, sessionId, { branch: heldBy(d, sessionId)!.branch });
      return undefined;
    }
    d.workers = d.workers.filter((w) => w.sessionId !== sessionId || w.taskId !== taskId);
    dropCards(d, at, sessionId);
    backToPlanned(t, at);
    // A task that was stopped meanwhile did not fail.
    if (t.state !== "working") return undefined;
    t.handOver.failed = failed;
    hist(t, at, "hand_over_failed", `Session not taken over: ${failed.message}`.slice(0, 200));
    return { t: t.title, w: t.handOver.name };
  }, { durable: true });
  if (!told) return;
  const session = ctx.deps.sessions.get(sessionId) === undefined ? "gone" : ctx.deps.sessions.isRunning(sessionId) ? "running" : "stopped";
  ctx.event("hand_over_failed", { ...told, code: failed.code, reason: failed.message, session }, [taskId]);
}

/** Take it now, for a session that is still waited for; Try again, for one that could not be taken. */
export async function handOverNow(ctx: LeadCtx, actor: Actor, input: { taskId: string }): Promise<Result> {
  requireUser(actor, "hand a session over");
  await ctx.mutate((d) => {
    const t = findTask(d, input.taskId);
    refuseReleased(t);
    notBusy(t);
    const h = t.handOver;
    const again = h?.step === "planned" && h.failed !== undefined && h.instruction !== undefined;
    if (!h || (h.step !== "waiting" && !again)) throw new LeadRefusal("HAND_OVER_NOT_WAITING", "This task is not waiting to take a session over.");
    if (t.state !== "working" || t.hold) throw new LeadRefusal("TASK_NOT_ACTIVE", "The task is not running.");
    if (d.lead?.status !== "running") throw new LeadRefusal("LEAD_NOT_OPEN", "The orchestrator is not running.");
    if (!again) {
      h.now = true;
      return;
    }
    plannedToWaiting(t, h, ctx.now());
  }, { durable: true });
  return {};
}

export async function cancelHandOver(ctx: LeadCtx, actor: Actor, input: { taskId: string }): Promise<Result> {
  requireUser(actor, "cancel handing a session over");
  const told = await ctx.mutate((d) => {
    const t = findTask(d, input.taskId);
    notBusy(t);
    const h = t.handOver;
    if (!h || (h.step !== "waiting" && h.step !== "planned") || t.state === "draft" || isFinished(t)) {
      throw new LeadRefusal("HAND_OVER_NOT_WAITING", "This task is not waiting to take a session over.");
    }
    const at = ctx.now();
    backToPlanned(t, at);
    delete h.failed;
    delete h.instruction;
    h.cancelled = true;
    // The end of a declared wait would queue the task again without the user.
    delete t.waitingOnTaskId;
    if (t.state === "working" || t.state === "queued") t.state = "paused";
    hist(t, at, "hand_over_cancelled", `Taking over the session was cancelled: ${h.name}`);
    return { t: t.title, w: h.name };
  }, { durable: true });
  ctx.event("hand_over_cancelled", told, [input.taskId]);
  await assignSlots(ctx);
  return {};
}
