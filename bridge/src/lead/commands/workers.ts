// Workers, the Lead's own lifecycle, and the cleanup of finished tasks.
//
// Slow operations follow claim, then work, then commit: a durable `busy` claim
// under the store lock, the git/session work outside it, then a commit that
// re-reads the task and refuses to finish anything the user changed meanwhile.

import { randomUUID } from "node:crypto";
import { basename, join, resolve } from "node:path";
import { stripAnsi } from "../../ansi";
import { logger } from "../../logger";
import { AGENTS } from "antgrid-agents/builtins";
import {
  freshStartedAt,
  isFinished,
  isHandedOver,
  LEAD_WORKER_TOOLS,
  LeadRefusal,
  DEFAULT_CLEANUP_AFTER_DAYS,
  MAX_WORKERS_PER_LEAD,
  REPORT_TAIL_CHARS,
  sharesProjectFolder,
  workerPlace,
  type LeadStoreState,
  type LeadTask,
  type LeadTaskChanges,
  type LeadWorker,
  type WorkerTurnEndInfo,
} from "../contracts";
import { ANSWER_FILE_MAX_BYTES } from "../answers";
import { nextLeadBranch } from "../branch-names";
import { assertAnswersKept, placeEarlierAnswers, removeEarlierAnswers } from "../earlier-answers";
import { changesView, copyChanges, readChanges, reflogMark, saveCopyChanges, type LeadCopyChanges } from "../changes";
import { ensureEvidenceInbox, evidenceInboxDir } from "../evidence";
import { gateOutbound, normalizeOutboundText, type GateOutcome, type LineIdPrefix } from "../outbound-gate";
import { liveDecisionsFor } from "../decisions";
import { waitingArg } from "../lead-advert";
import { nowFromPlan, nowFromReport, workerNowText } from "../now-line";
import { STOP_PASSED_LINE, leadLineNeedsYouIds } from "../outbox";
import { WorktreeError } from "../../worktrees/worktree-manager";
import { classifyDestructive } from "../../safety/destructive-floor";
import { MAX_LINE_CHARS } from "../../safety/reply-shape";
import type { LeadCtx } from "../service";
import { progressKey } from "../stall";
import { isUnfinishedGoal, stopAt, stopPlan, unpassedStop } from "../stops";
import { escalatesToUser, turnOutcome, turnOutcomeLabel } from "../turn-outcome";
import { ring } from "../store";
import { taskAuthorization } from "../task-authorization";
import {
  renderLeadReport,
  renderStopPassed,
  renderUserToldAgent,
  renderWorkerDecisions,
  renderWorkerGoals,
  renderWorkerPreamble,
} from "../templates";
import { leadWorkerProfile } from "../worker-profile";
import { clipReport } from "../report-clip";
import { resolveLeadQuestionsFor } from "./ask-user";
import { syncWorkerDecisions } from "./decisions";
import { handHeldQuestionsToUser, withdrawStoppedWorkerQuestions, withdrawWorkerQuestionRows } from "./questions";
import {
  assignSlots,
  atStopNote,
  citeStopWords,
  claimedNewBranches,
  currentBranch,
  defaultBase,
  raiseCleanupHeld,
  recleanCopies,
  copyInUseRefusal,
  findTask,
  heldForSignIn,
  gitOut,
  hist,
  notBusy,
  openApproval,
  openNeedsYou,
  raiseNeedsYou,
  liveWriterFact,
  requireUser,
  resolveNeedsYou,
  stopWorkerSessions,
  unfinished,
  unmergedWork,
  userStopWords,
  withdrawApprovals,
  type Actor,
  type Result,
} from "./tasks";
import { adoptSession, givenBack, releaseHandedOver } from "./hand-over";

/** Failed turns in a row (sign-in or unknown) that raise the failed-agent card. */
export const WORKER_FAILED_AFTER = 2;

const WORKER_FAILED_MESSAGE =
  "This agent failed twice to sign in and the user was asked to sign in. Nothing can be sent to it, restarted or handed on until the user retries it or stops the task.";

/** Drops the failure count and closes the card that count raised. Only the
 *  user's answer, a finished turn, an exit, a hand-off or the task ending may
 *  call it: the Lead stopping the agent must not, or it could restart it past a
 *  sign-in card. */
export function clearWorkerFailed(d: LeadStoreState, at: number, sessionId: string): void {
  const row = d.workers.find((x) => x.sessionId === sessionId);
  if (row) delete row.failedTurns;
  resolveNeedsYou(d, at, (n) => n.kind === "worker_failed" && n.workerId === sessionId);
}

// Kept so existing importers of the worker commands still resolve closeTask.
export { closeTask } from "./tasks";

const log = logger.child({ component: "lead" });
const REPORT_RING = 20;

// A message has no size limit of its own. The head is past what the answer file takes, so it still reads as cut there, and the tail keeps its last lines citable.
const boundedReport = (report: string): string =>
  report.length <= ANSWER_FILE_MAX_BYTES + REPORT_TAIL_CHARS
    ? report
    : `${report.slice(0, ANSWER_FILE_MAX_BYTES)}\n${report.slice(-REPORT_TAIL_CHARS)}`;

// ---------------------------------------------------------------------------
// The gate
// ---------------------------------------------------------------------------

/** Every line from the Lead (or a user hint) to a worker goes through here, and
 *  the outcome is recorded so the app and the Lead both see what happened to it. */
export async function sendThroughGate(
  ctx: LeadCtx,
  taskId: string,
  workerId: string,
  text: string,
  opts: { lineIdPrefix?: LineIdPrefix; from?: "lead" | "user" } = {},
): Promise<GateOutcome> {
  const state = ctx.read();
  const task = findTask(state, taskId);
  const worker = state.workers.find((w) => w.sessionId === workerId);
  if (!worker || worker.gone) throw new LeadRefusal("WORKER_GONE", "That agent is gone.");
  const auth = taskAuthorization(task, state.userMessages, ctx.projectPath);
  const outcome = await gateOutbound(
    {
      projectPath: worker.profile.checkoutPath,
      ledger: ctx.ledger,
      workerPresent: (id) => {
        const w = ctx.read().workers.find((x) => x.sessionId === id);
        return !!w && !w.gone && ctx.deps.sessions.get(id) !== undefined;
      },
      enqueue: (line) => ctx.outbox.queue(line) as { ok: true } | { ok: false; code: "QUEUE_FULL" },
      now: ctx.now,
    },
    {
      task,
      workerId,
      text,
      auth,
      approvedLines: ctx.approvedLines,
      place: workerPlace(worker),
      evidenceDir: evidenceInboxDir(ctx.projectId, taskId),
      ...opts,
    },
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
    }, [taskId]);
  }
  return outcome;
}

function appendSafeguards(t: LeadTask, list: readonly LeadTask["safeguards"][number][]): void {
  t.safeguards.push(...list);
  if (t.safeguards.length > 50) t.safeguards.splice(0, t.safeguards.length - 50);
}

export function gateRefusal(outcome: Extract<GateOutcome, { status: "refused" }>, extra?: Record<string, unknown>): LeadRefusal {
  return new LeadRefusal(outcome.code, outcome.message, extra);
}

/** The floor an answer the Lead gives for the user takes before it reaches the
 *  agent, the same one a message to it takes. A hit means the user decides, so
 *  the caller hands the question over. */
export function gateLeadAnswer(ctx: LeadCtx, row: { taskId: string | null; workerId?: string }, text: string): void {
  const checkout = ctx.read().workers.find((w) => w.sessionId === row.workerId)?.profile.checkoutPath ?? ctx.projectPath;
  const floor = classifyDestructive(normalizeOutboundText(text), checkout);
  if (floor.hard.length > 0 || floor.warnings.length > 0) {
    throw new LeadRefusal("ANSWER_NEEDS_USER", "That answer touches something the user must decide.");
  }
}

// ---------------------------------------------------------------------------
// Worker profile
// ---------------------------------------------------------------------------

/** A null branch is a worker in the project folder: no git paths of its own to open up. */
export async function profileFor(ctx: LeadCtx, checkoutPath: string, branch: string | null, checkoutId: string) {
  if (branch === null) return { checkoutPath };
  const commonRaw = await gitOut(ctx, ctx.projectPath, ["rev-parse", "--git-common-dir"]);
  const common = commonRaw ? resolve(ctx.projectPath, commonRaw) : join(ctx.projectPath, ".git");
  const gitDir = await gitOut(ctx, checkoutPath, ["rev-parse", "--git-dir"]);
  const worktreeId = gitDir ? basename(gitDir) : checkoutId;
  const family = branch.split("/").slice(0, -1).join("/") || branch;
  return leadWorkerProfile({ checkoutPath, common, worktreeId, branchFamily: family });
}

function workerOf(d: LeadStoreState, workerId: string): LeadWorker {
  const w = d.workers.find((x) => x.sessionId === workerId);
  if (!w) throw new LeadRefusal("UNKNOWN_WORKER", `There is no agent ${workerId}. Call get_state to see the current ids.`);
  return w;
}

function liveWorker(ctx: LeadCtx, workerId: string, d: LeadStoreState = ctx.read()): LeadWorker {
  const w = workerOf(d, workerId);
  if (w.gone || givenBack(ctx, w)) throw new LeadRefusal("WORKER_GONE", "That agent's session is gone.");
  return w;
}

// ---------------------------------------------------------------------------
// Lead tools
// ---------------------------------------------------------------------------

/** The goals an agent is told, with where their words came from, which ask for a file, what each waits on and where to stop. */
function goalsText(task: LeadTask, goals: readonly LeadTask["goals"][number][], quoteMax?: number): string {
  const stops = stopPlan(task.goals);
  return renderWorkerGoals(
    goals.map((g) => ({
      ref: g.ref, title: g.title, quote: g.quote, expects: g.expects, needsEvidence: g.needsEvidence, fromIssue: g.fromIssue,
      stop: stops.after.get(g.id),
      needs: task.goals.filter((x) => g.dependsOn.includes(x.id) && isUnfinishedGoal(x)).map((x) => x.ref),
    })),
    { fromFile: task.todos?.fromFile, link: task.todos?.link },
    quoteMax,
    stops.at ? { title: stops.at.title, kind: stops.at.stop!.kind } : undefined,
  );
}

const GOALS_ALL_DROPPED = "Every goal of this task was dropped while you were starting. Do no work yet; wait for the next message.";

/** The work a fresh agent is given, from the goals as they are now: a drop made while its
 *  session was starting had no agent to be sent to. `before` is the task as it was when the start began. */
export function freshWork(ctx: LeadCtx, before: LeadTask, instruction?: string): { text: (quoteMax: number) => string; allDropped: boolean } {
  const task = ctx.read().tasks.find((x) => x.id === before.id) ?? before;
  const goals = task.goals.filter(isUnfinishedGoal);
  if (goals.length === 0 && before.goals.some(isUnfinishedGoal)) return { text: () => GOALS_ALL_DROPPED, allDropped: true };
  return {
    text: (quoteMax) => `${instruction !== undefined ? `${instruction}\n\n` : ""}${goalsText(task, goals, quoteMax)}`,
    allDropped: false,
  };
}

/** Each goal's quoted words are cut to the first of these that leaves room for the decisions. */
const GOAL_QUOTE_STEPS = [300, 120, 60, 0] as const;

/** What a fresh agent is told first: the rules, then the decisions in force, then the work.
 *  Without decisions it is exactly the rules and the work. The user's decisions outrank the
 *  goals' quoted words: anything left for a later message waits until the agent's first turn
 *  ends, by which time it may already have done what a decision forbids. */
export function firstMessage(
  ctx: LeadCtx,
  taskId: string,
  preamble: string,
  instruction: (goalQuoteMax: number) => string,
): { text: string; ids: string[]; omitted: number } {
  const live = liveDecisionsFor(ctx.read(), taskId);
  const compose = (quoteMax: number) => {
    const work = instruction(quoteMax);
    const budget = MAX_LINE_CHARS - preamble.length - work.length - 4;
    const block = renderWorkerDecisions(live, budget);
    // A block that cannot fit even its header is left to the follow-up message.
    const fits = block.text.length > 0 && block.text.length <= budget;
    return { work, block, fits };
  };
  const shown = (c: ReturnType<typeof compose>) => (c.fits ? c.block.ids.length : 0);
  const tooLong = (c: ReturnType<typeof compose>) => preamble.length + 2 + c.work.length > MAX_LINE_CHARS;
  // Quotes are cut only as far as it makes the message fit or gets more decisions in, so where no cut makes it fit they stay.
  let pick = compose(GOAL_QUOTE_STEPS[0]);
  for (const step of GOAL_QUOTE_STEPS.slice(1)) {
    if (!tooLong(pick) && shown(pick) === live.length) break;
    const next = compose(step);
    if ((tooLong(pick) && !tooLong(next)) || shown(next) > shown(pick)) pick = next;
  }
  const { work, block, fits } = pick;
  return {
    text: [preamble, ...(fits ? [block.text] : []), work].join("\n\n"),
    ids: fits ? block.ids : [],
    omitted: fits ? block.omitted : live.length,
  };
}

/** Puts the earlier reports in the agent's folder. An agent without them still has its goals,
 *  so a failure holds nothing up: `notes` tells the Lead. Called before the agent is recorded,
 *  because a Stop between that and the agent's start would find nothing running to stop. */
async function giveEarlierAnswers(ctx: LeadCtx, taskId: string, folder: string, ids: readonly string[] | undefined): Promise<{ file?: string; notes: string[] }> {
  if (!ids || ids.length === 0) return { notes: [] };
  const placed = await placeEarlierAnswers({ abDir: ctx.deps.abDir, projectId: ctx.projectId, taskId, folder }, ids).catch((err) => {
    ctx.deps.reportError(err, "lead:earlierAnswers");
    return { missing: [...ids] };
  });
  return {
    ...placed,
    notes: placed.missing.length > 0 ? [`The reports of task ${placed.missing.join(", ")} could not be put in the agent's folder. Tell the agent what it needs from them.`] : [],
  };
}

/** Remembers which decisions an agent was told, once the line is queued or held for approval. */
export async function noteDecisionsSent(ctx: LeadCtx, workerId: string, ids: readonly string[]): Promise<void> {
  if (ids.length === 0) return;
  await ctx.mutate((d) => {
    const w = d.workers.find((x) => x.sessionId === workerId);
    if (!w) return;
    w.decisionIdsSent = [...ids];
    w.decisionIdsSeen = [...new Set([...(w.decisionIdsSeen ?? []), ...ids])].slice(-300);
  });
}

export function assertWorkerTool(ctx: LeadCtx, tool: string): void {
  if (!LEAD_WORKER_TOOLS.includes(tool) || ctx.deps.workerToolAvailable?.(tool) === false) {
    throw new LeadRefusal("TOOL_NOT_WORKER_CAPABLE", `${tool} cannot be started as an agent here. Use one of: ${LEAD_WORKER_TOOLS.filter((id) => ctx.deps.workerToolAvailable?.(id) !== false).join(", ")}.`);
  }
}

export async function startWorker(
  ctx: LeadCtx,
  actor: Actor,
  input: { taskId: string; tool: string; name: string; instruction: string; earlierTaskIds?: string[] | undefined },
): Promise<Result> {
  if (actor !== "lead") throw new LeadRefusal("NOT_THE_LEAD", "Only the orchestrator starts agents.");
  const state = ctx.read();
  const task = findTask(state, input.taskId);
  if (task.handOver) return adoptSession(ctx, task, input);
  assertWorkerTool(ctx, input.tool);
  assertCanSend(ctx, task, "start");
  if (state.workers.some((w) => w.taskId === task.id && !w.gone)) {
    throw new LeadRefusal(
      "WORKER_LIMIT",
      "This task already has an agent; send it the work. To start over with an empty conversation, stop it with stop_worker and call restart_worker with fresh: true.",
    );
  }
  const earlierTaskIds = input.earlierTaskIds && [...new Set(input.earlierTaskIds)];
  if (earlierTaskIds) assertAnswersKept(ctx.deps.abDir, ctx.projectId, earlierTaskIds);
  // A task with no branch runs in the user's own folder: nothing to cut, nothing to check.
  const inFolder = task.noBranch === true;
  const base = inFolder ? "" : task.base?.branch ?? "";
  // A base another task's agent will create must exist by now; otherwise the new copy has nothing to start from.
  if (base && claimedNewBranches(state, task.id).includes(base) && (await gitOut(ctx, ctx.projectPath, ["rev-parse", "--verify", "--quiet", `refs/heads/${base}`])) === null) {
    throw new LeadRefusal("BASE_NOT_FOUND", `Branch ${base} does not exist yet; its own task has to create it first.`);
  }
  // The user's own branch is never reused or reset: a name that already exists here is theirs to resolve.
  if (!inFolder && task.newBranch && (await gitOut(ctx, ctx.projectPath, ["rev-parse", "--verify", "--quiet", `refs/heads/${task.newBranch.name}`])) !== null) {
    throw new LeadRefusal("BRANCH_EXISTS", branchTakenText(task.newBranch.name));
  }

  const branch = inFolder ? null : task.newBranch?.name ?? (await nextLeadBranch(ctx.git, ctx.projectPath, task.slug, input.name));
  const attemptId = randomUUID();
  ring.assertWorkerFits(ctx.read());
  // After every other refusal, so no agent is stopped for a start that is then refused.
  await makeAgentRoom(ctx);
  const baseFact = await ctx.mutate(
    (d) => {
      const t = findTask(d, task.id);
      notBusy(t);
      if (t.state !== "working") throw new LeadRefusal("TASK_NOT_ACTIVE", "The task is not running.");
      t.busy = { op: "start_worker", attemptId, since: ctx.now(), ...(branch !== null ? { branch } : {}) };
      // The base may be an agent's branch that is being written on again since the task was planned; the copy is cut from what is committed.
      return !inFolder && t.base ? liveWriterFact(d, t.base.branch, t.id) : undefined;
    },
    { durable: true },
  );

  let sessionId: string | undefined;
  // True once the session is either recorded as a worker or already torn down;
  // until then a failure has to put the created row away itself.
  let settled = false;
  // The user's own folder holds a file of earlier reports that no worker row accounts for yet.
  let looseAnswers = false;
  try {
    // Before the session exists, so a folder that cannot be made leaves nothing to put away.
    const evidenceDir = await ensureEvidenceInbox(ctx.projectId, task.id);
    const entry = await ctx.deps.sessions.create(
      input.name,
      branch === null
        ? { tool: input.tool, mode: "chat", isolation: "shared", approvalPolicy: "default", leadWorker: { taskId: task.id } }
        : {
          tool: input.tool,
          mode: "chat",
          isolation: "worktree",
          approvalPolicy: "default",
          ...(task.base?.branch ? { baseBranch: task.base.branch } : {}),
          leadWorker: { taskId: task.id, branch },
        },
    );
    sessionId = entry.id;
    let checkoutPath = ctx.projectPath;
    let profile;
    if (branch === null) {
      profile = await profileFor(ctx, checkoutPath, null, "main");
    } else {
      const checkoutId = ctx.deps.sessions.get(entry.id)?.checkoutId ?? entry.checkoutId;
      const record = checkoutId ? await ctx.deps.worktrees.recordFor(ctx.projectId, checkoutId) : undefined;
      if (!record) throw new Error("The agent's copy was not registered.");
      checkoutPath = record.path;
      profile = await profileFor(ctx, checkoutPath, branch, checkoutId!);
    }
    // An earlier start of this task may have left its own there.
    if (inFolder && task.earlierTaskIds) await removeEarlierAnswers(checkoutPath, task.id);
    looseAnswers = inFolder && earlierTaskIds !== undefined;
    const earlier = await giveEarlierAnswers(ctx, task.id, checkoutPath, earlierTaskIds);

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
        tool: input.tool,
        name: input.name,
        branch,
        checkoutKind: branch === null ? "project" : "managed-worktree",
        startedAt: at,
        wantRunning: true,
        profile,
      });
      if (earlierTaskIds) t.earlierTaskIds = earlierTaskIds;
      else delete t.earlierTaskIds;
      for (const g of t.goals) if (g.state === "open") g.state = "active";
      hist(t, at, "worker_started", `Agent started: ${input.name}`);
      return true;
    });
    if (!committed) {
      await putAway(ctx, entry.id);
      settled = true;
      throw new LeadRefusal("TASK_NOT_ACTIVE", "The task changed while the agent was starting, so it was stopped.");
    }
    settled = true;
    looseAnswers = false;

    try {
      await ctx.deps.sessions.start(entry.id);
    } catch (err) {
      // The worker is already recorded as wanted, so leaving it that way would
      // have the next recovery pass resume an agent that never started.
      await ctx.mutate((d) => {
        const w = d.workers.find((x) => x.sessionId === entry.id);
        const t = w ? d.tasks.find((x) => x.id === w.taskId) : undefined;
        if (!w || !t) return;
        const at = ctx.now();
        w.wantRunning = false;
        w.stoppedAt = at;
        hist(t, at, "worker_exited", `Agent could not start: ${input.name}`);
        raiseNeedsYou(d, at, { taskId: t.id, kind: "worker_exited", workerId: entry.id, detail: { exitCode: -1, during: "start" } });
      }).catch(() => undefined);
      throw err;
    }
    const preamble = renderWorkerPreamble({
      checkoutPath,
      ...(branch !== null ? { branch, baseBranch: base } : { place: "read_only_folder" as const }),
      evidenceDir,
      earlierAnswers: earlier.file,
    });
    const work = freshWork(ctx, task, input.instruction);
    const first = firstMessage(ctx, task.id, preamble, work.text);
    const [outcome, folder] = await Promise.all([
      sendThroughGate(ctx, task.id, entry.id, first.text),
      inFolder ? folderFacts(ctx) : undefined,
    ]);
    if (outcome.status === "refused") throw gateRefusal(outcome, { workerId: entry.id });
    await noteDecisionsSent(ctx, entry.id, first.ids);
    if (first.omitted > 0) void syncWorkerDecisions(ctx, [entry.id]);
    const notes = [
      ...(baseFact !== undefined ? [baseFact] : []),
      ...earlier.notes,
      ...(work.allDropped ? ["Every goal was dropped while the agent was starting, so it was told to wait and did not get your instruction."] : []),
    ];
    return {
      workerId: entry.id,
      ...(branch !== null ? { branch } : { folder }),
      ...(notes.length > 0 ? { note: notes.join(" ") } : {}),
      ...(outcome.status === "queued" && outcome.savedCopyFor !== undefined ? { savedCopyFor: outcome.savedCopyFor } : {}),
      ...(outcome.status === "held_for_approval" ? { status: "held_for_approval", approvalId: outcome.approval.id } : {}),
    };
  } catch (err) {
    await ctx.mutate((d) => {
      const t = d.tasks.find((x) => x.id === task.id);
      if (t?.busy?.attemptId === attemptId) delete t.busy;
    }).catch(() => undefined);
    if (sessionId !== undefined && !settled) await putAway(ctx, sessionId);
    if (looseAnswers) await removeEarlierAnswers(ctx.projectPath, task.id);
    // A branch made between the check above and the copy being cut is the same refusal.
    if (!inFolder && task.newBranch && err instanceof WorktreeError && err.code === "WORKTREE_CONFLICT" && sessionId === undefined) {
      throw new LeadRefusal("BRANCH_EXISTS", branchTakenText(task.newBranch.name));
    }
    throw err;
  }
}

/** What the agent will read, and what a later copy would start from: the two differ when the
 *  user is on another branch or has uncommitted work, and a finding then may not hold in the copy. */
async function folderFacts(ctx: LeadCtx): Promise<Record<string, unknown>> {
  const [branch, commit, status, base] = await Promise.all([
    currentBranch(ctx, ctx.projectPath),
    gitOut(ctx, ctx.projectPath, ["rev-parse", "--short", "HEAD"]),
    gitOut(ctx, ctx.projectPath, ["status", "--porcelain=v1", "-uall"]),
    defaultBase(ctx).catch(() => null),
  ]);
  return {
    branch,
    commit,
    ...(status !== null ? { uncommittedFiles: status.split("\n").filter((l) => l.length > 0).length } : {}),
    ...(base !== null ? { newCopiesStartFrom: base } : {}),
  };
}

const branchTakenText = (name: string): string =>
  `The branch ${name} already exists, so the agent cannot start on it. Ask the user whether to use another name or to start from that branch.`;

/** A row created for a worker that was never recorded: stopped and archived so
 *  it cannot linger as an agent the store knows nothing about. */
async function putAway(ctx: LeadCtx, sessionId: string): Promise<void> {
  ctx.bridgeStopped.add(sessionId);
  try { await ctx.deps.sessions.stop(sessionId); } catch { /* already stopped */ }
  try { ctx.deps.sessions.archive(sessionId); } catch { /* row may be gone */ }
}

/** An agent with nothing left to do: its task is finished and no turn, card or queued line is waiting on it. */
function idleOnFinishedTask(ctx: LeadCtx, state: LeadStoreState, w: LeadWorker): boolean {
  const t = state.tasks.find((x) => x.id === w.taskId);
  return (
    t !== undefined &&
    isFinished(t) &&
    !t.busy &&
    !w.inControl &&
    !state.approvals.some((a) => a.state === "open" && a.taskId === t.id) &&
    !state.needsYou.some((n) => n.resolvedAt === undefined && n.taskId === t.id && n.kind === "worker_question") &&
    (!ctx.deps.sessions.isRunning(w.sessionId) || ctx.deps.delivery.busDeliverable(w.sessionId)) &&
    !ctx.reportsPending.get(w.sessionId) &&
    !ctx.outbox.lines.some((l) => l.sessionId === w.sessionId)
  );
}

/** Frees a place for one more agent by stopping idle agents of finished tasks, oldest finished first. Their copies and rows stay, so they can be restarted. `replacing` is the row the new agent takes over, so it is not counted. */
export async function makeAgentRoom(ctx: LeadCtx, replacing?: string): Promise<void> {
  const full = () => new LeadRefusal("WORKER_LIMIT", "There are as many agents running as allowed. Stop one first.");
  const state = ctx.read();
  const wanted = state.workers.filter((w) => !w.gone && w.wantRunning && w.sessionId !== replacing);
  const excess = wanted.length - MAX_WORKERS_PER_LEAD + 1;
  if (excess <= 0) return;
  const finishedAt = (w: LeadWorker): number => state.tasks.find((t) => t.id === w.taskId)?.finishedAt ?? 0;
  const idle = wanted.filter((w) => idleOnFinishedTask(ctx, state, w)).sort((a, b) => finishedAt(a) - finishedAt(b));
  if (idle.length < excess) throw full();
  const ids = await ctx.mutate((d) => {
    // Checked again under the lock: the user may have taken one over since the read.
    const rows = idle.slice(0, excess).map((w) => d.workers.find((x) => x.sessionId === w.sessionId));
    if (!rows.every((r) => r !== undefined && idleOnFinishedTask(ctx, d, r))) throw full();
    const at = ctx.now();
    return rows.map((r) => {
      r!.wantRunning = false;
      r!.stoppedAt = at;
      const t = d.tasks.find((x) => x.id === r!.taskId)!;
      hist(t, at, "worker_stopped", `Agent stopped to make room: ${r!.name}`.slice(0, 200));
      return r!.sessionId;
    });
  });
  await stopWorkerSessions(ctx, ids, "the agent was stopped to make room for another");
}

function assertNotFailed(ctx: LeadCtx, workerId: string): void {
  if (heldForSignIn(ctx.read(), workerId)) throw new LeadRefusal("WORKER_FAILED", WORKER_FAILED_MESSAGE);
}

/** The refusals every delivery shares: a task that is not running, held, busy or waiting on a new plan. */
export function assertCanSend(ctx: LeadCtx, task: LeadTask, what: "start" | "send"): void {
  notBusy(task);
  if (task.state !== "working") throw new LeadRefusal("TASK_NOT_ACTIVE", "The task is not running.");
  if (task.hold) throw new LeadRefusal("TASK_NOT_ACTIVE", "The task is on hold until the user answers.");
  void what;
}

export async function sendToWorker(
  ctx: LeadCtx,
  actor: Actor,
  input: { workerId: string; text: string; pastStop?: string; userMessageId?: string; quote?: string },
): Promise<Result> {
  if (actor !== "lead") throw new LeadRefusal("NOT_THE_LEAD", "Only the orchestrator sends messages to agents.");
  const w = liveWorker(ctx, input.workerId);
  if (w.inControl) throw new LeadRefusal("WORKER_BUSY_USER", "The user is working with this agent directly. Do not message it.");
  const task = findTask(ctx.read(), w.taskId);
  assertNotFailed(ctx, w.sessionId);
  assertCanSend(ctx, task, "send");
  const passed = input.pastStop === undefined ? undefined : task.goals.find((g) => g.id === input.pastStop);
  if (input.pastStop !== undefined && !passed) throw new LeadRefusal("UNKNOWN_GOAL", `There is no goal ${input.pastStop} on this agent's task.`);
  const stop = passed && unpassedStop(passed);
  if (passed && !stop) throw new LeadRefusal("INVALID_ARGUMENT", "That goal has no stop left to pass. Send the message without pastStop.");
  const words = passed && stop?.kind === "user" ? userStopWords(ctx.read(), task, passed, input) : undefined;
  const outcome = passed
    ? await sendThroughGate(ctx, task.id, w.sessionId, `${renderStopPassed(passed.title)}\n\n${input.text}`, { lineIdPrefix: `${STOP_PASSED_LINE}${passed.id}` })
    : await sendThroughGate(ctx, task.id, w.sessionId, input.text);
  if (outcome.status === "refused") throw gateRefusal(outcome);
  const note = passed ? await recordStopPassed(ctx, task.id, passed.id, words?.id) : undefined;
  const extra = note !== undefined ? { note } : {};
  if (outcome.status === "held_for_approval") return { status: "held_for_approval", approvalId: outcome.approval.id, ...extra };
  return { status: "queued", ...extra, ...(outcome.savedCopyFor !== undefined ? { savedCopyFor: outcome.savedCopyFor } : {}) };
}

/** Returns what the Lead is told when the task is still at another stop. */
async function recordStopPassed(ctx: LeadCtx, taskId: string, goalId: string, messageId: string | undefined): Promise<string | undefined> {
  const note = await ctx.mutate((d) => {
    const t = d.tasks.find((x) => x.id === taskId);
    const goal = t?.goals.find((g) => g.id === goalId);
    if (!t || !goal || !unpassedStop(goal)) return undefined;
    const at = ctx.now();
    goal.stop = { ...goal.stop!, passedAt: at, ...(messageId !== undefined ? { sourceMessageId: messageId } : {}) };
    const m = messageId === undefined ? undefined : d.userMessages.find((x) => x.id === messageId);
    if (m) citeStopWords(d, t, m, at);
    hist(t, at, "goal_stop", `Stop passed: ${goal.title}`, goal.id);
    ctx.idleTold.delete(t.id);
    return atStopNote(t);
  });
  await assignSlots(ctx);
  return note;
}

export async function stopWorker(ctx: LeadCtx, actor: Actor, input: { workerId: string }): Promise<Result> {
  if (actor !== "lead") throw new LeadRefusal("NOT_THE_LEAD", "Only the orchestrator stops agents this way.");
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
  await stopWorkerSessions(ctx, [w.sessionId], "the orchestrator stopped this agent");
  return { stopped: true };
}

export async function restartWorker(ctx: LeadCtx, actor: Actor, input: { workerId: string; fresh?: boolean | undefined; tool?: string | undefined }): Promise<Result> {
  const w = liveWorker(ctx, input.workerId);
  if (ctx.deps.sessions.isRunning(w.sessionId)) throw new LeadRefusal("WORKER_RUNNING", "That agent is still running. Stop it with stop_worker first.");
  if (input.fresh === true) {
    if (actor === "lead" && w.inControl) throw new LeadRefusal("WORKER_BUSY_USER", "The user is working with this agent directly.");
    if (actor === "lead") {
      assertNotFailed(ctx, w.sessionId);
      if (findTask(ctx.read(), w.taskId).state !== "working") throw new LeadRefusal("TASK_NOT_ACTIVE", "The task is not running.");
    }
    return handToFresh(ctx, w.sessionId, actor, input.tool);
  }
  if (input.tool !== undefined) throw new LeadRefusal("INVALID_ARGUMENT", "A restarted agent keeps its conversation and its kind. tool goes with fresh: true.");
  if (actor === "lead" && w.inControl) throw new LeadRefusal("WORKER_BUSY_USER", "The user is working with this agent directly.");
  if (actor === "lead") assertNotFailed(ctx, w.sessionId);
  const restartable = (d: LeadStoreState): LeadTask => {
    const t = findTask(d, w.taskId);
    notBusy(t);
    if (actor === "lead" ? t.state !== "working" : isFinished(t)) throw new LeadRefusal("TASK_NOT_ACTIVE", "The task is not running.");
    return t;
  };
  const task = restartable(ctx.read());
  if (actor === "lead") await makeAgentRoom(ctx, w.sessionId);
  const attemptId = randomUUID();
  await ctx.mutate(
    (d) => {
      // Making room stops other agents first, and the user can end the task or take the session back meanwhile.
      const t = restartable(d);
      const row = liveWorker(ctx, w.sessionId, d);
      t.busy = { op: "restart_worker", attemptId, since: ctx.now() };
      row.wantRunning = true;
      delete row.stoppedAt;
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
  if (actor === "user") ctx.event("user_restarted_worker", { t: task.title, restarted: 1 }, [task.id]);
  void syncWorkerDecisions(ctx, [w.sessionId]);
  return { restarted: true };
}

/** The old row stays, stopped; a new row continues in the same copy and branch with an empty conversation. */
export async function handToFresh(ctx: LeadCtx, workerId: string, by: Actor, tool?: string): Promise<Result> {
  const old = liveWorker(ctx, workerId);
  if (isHandedOver(old)) {
    throw new LeadRefusal("INVALID_ARGUMENT", "This agent is the user's own session, so it is never replaced by a fresh one or moved to another tool. It can be restarted with its conversation.");
  }
  if (tool !== undefined) assertWorkerTool(ctx, tool);
  const nextTool = tool ?? old.tool;
  const task = findTask(ctx.read(), old.taskId);
  unfinished(task);
  notBusy(task);
  const inFolder = old.checkoutKind === "project";
  const checkoutId = ctx.deps.sessions.get(old.sessionId)?.checkoutId;
  // A worker in the project folder has no copy that could be gone; the folder is the project.
  if (!inFolder && (!checkoutId || !old.branch)) throw new LeadRefusal("WORKER_GONE", "That agent's copy is gone.");
  ring.assertWorkerFits(ctx.read());
  await makeAgentRoom(ctx, old.sessionId);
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
      // The card names the agent being replaced, so it has nothing left to retry.
      clearWorkerFailed(d, ctx.now(), old.sessionId);
    },
    { durable: true },
  );
  // Set until the new session has a row, so a failure before that puts it away here.
  let unrecorded: string | undefined;
  try {
    const evidenceDir = await ensureEvidenceInbox(ctx.projectId, task.id);
    const earlier = await giveEarlierAnswers(ctx, task.id, old.profile.checkoutPath, task.earlierTaskIds);
    const entry = await ctx.deps.sessions.create(
      old.name,
      inFolder
        ? { tool: nextTool, mode: "chat", isolation: "shared", approvalPolicy: "default", leadWorker: { taskId: task.id } }
        : {
          tool: nextTool,
          mode: "chat",
          isolation: "worktree",
          approvalPolicy: "default",
          leadWorker: { taskId: task.id, branch: old.branch!, checkoutId: checkoutId! },
        },
    );
    unrecorded = entry.id;
    await ctx.mutate((d) => {
      const t = d.tasks.find((x) => x.id === task.id);
      if (t?.busy?.attemptId === attemptId) delete t.busy;
      const at = ctx.now();
      ring.worker(d, {
        sessionId: entry.id, taskId: task.id, tool: nextTool, name: old.name, branch: old.branch,
        checkoutKind: old.checkoutKind, startedAt: at, wantRunning: true, profile: old.profile,
      });
      if (t) hist(t, at, "worker_replaced", `Handed to a fresh agent: ${old.name}`.slice(0, 200));
    });
    unrecorded = undefined;
    await ctx.deps.sessions.start(entry.id);
    const preamble = renderWorkerPreamble({
      checkoutPath: old.profile.checkoutPath,
      ...(inFolder ? { place: "read_only_folder" as const } : { branch: old.branch ?? "", baseBranch: task.base?.branch ?? "" }),
      evidenceDir,
      earlierAnswers: earlier.file,
    });
    const first = firstMessage(ctx, task.id, preamble, freshWork(ctx, task).text);
    const outcome = await sendThroughGate(ctx, task.id, entry.id, first.text);
    if (outcome.status !== "refused") await noteDecisionsSent(ctx, entry.id, first.ids);
    if (outcome.status !== "refused" && first.omitted > 0) void syncWorkerDecisions(ctx, [entry.id]);
    // The Lead made its own call, so it is not told what it did.
    if (by === "user") ctx.event("user_restarted_worker", { t: task.title, restarted: 0 }, [task.id]);
    return {
      workerId: entry.id,
      ...(outcome.status === "refused" ? { status: outcome.code } : {}),
      ...(earlier.notes.length > 0 ? { note: earlier.notes.join(" ") } : {}),
    };
  } catch (err) {
    await ctx.mutate((d) => {
      const t = d.tasks.find((x) => x.id === task.id);
      if (t?.busy?.attemptId === attemptId) delete t.busy;
    }).catch(() => undefined);
    if (unrecorded !== undefined) await putAway(ctx, unrecorded);
    throw err;
  }
}

// ---------------------------------------------------------------------------
// The user acts directly
// ---------------------------------------------------------------------------

export async function stepIn(ctx: LeadCtx, actor: Actor, input: { sessionId: string }): Promise<Result> {
  requireUser(actor, "step in");
  const task = findTask(ctx.read(), liveWorker(ctx, input.sessionId).taskId);
  if (await markInControl(ctx, input.sessionId, "step_in")) ctx.event("user_stepped_in", { t: task.title }, [task.id]);
  await handWorkerQuestions(ctx, input.sessionId);
  return {};
}

/** A question the Lead was still reading becomes the user's when they take the agent over. */
async function handWorkerQuestions(ctx: LeadCtx, sessionId: string): Promise<void> {
  if (!ctx.read().needsYou.some((n) => n.waitsOn === "lead" && n.resolvedAt === undefined && n.workerId === sessionId)) return;
  await ctx.mutate((d) => {
    handHeldQuestionsToUser(ctx, d, ctx.now(), (n) => n.workerId === sessionId, "user_in_control");
  });
}

/** True only for the call that actually took control, so a caller announces a take-over once. */
async function markInControl(ctx: LeadCtx, sessionId: string, via: "step_in" | "typed"): Promise<boolean> {
  const w = liveWorker(ctx, sessionId);
  if (w.inControl) return false;
  const baseSha = await gitOut(ctx, w.profile.checkoutPath, ["rev-parse", "HEAD"]);
  return ctx.mutate((d) => {
    const row = d.workers.find((x) => x.sessionId === sessionId);
    if (!row || row.inControl) return false;
    const at = ctx.now();
    const t = d.tasks.find((x) => x.id === row.taskId);
    // Nothing else drives the agent of a closed task, and its control could not be given back.
    if (t?.closedAt !== undefined) return false;
    row.inControl = { since: at, via, ...(baseSha ? { baseSha } : {}) };
    if (t) {
      hist(t, at, "user_stepped_in", via === "typed" ? "The user typed to an agent and took control of it." : "The user took control of an agent.");
    }
    return true;
  });
}

export async function returnToLead(ctx: LeadCtx, actor: Actor, input: { sessionId: string }): Promise<Result> {
  requireUser(actor, "return control");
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
  ctx.event("user_returned", { t: task.title, w: w.name, workerId: w.sessionId, headBefore, headAfter, ...(sharesProjectFolder(w) ? (isHandedOver(w) ? { shared: 1 } : { folder: 1 }) : {}), ...waitingArg(ctx.read()) }, [task.id]);
  ctx.outbox.drain(w.sessionId);
  return {};
}

/** Typing to a lead-made worker is taking control of it.
 *  The Lead hears every prompt, since what the user told the agent may change its plans. */
export function onUserPromptToWorker(ctx: LeadCtx, sessionId: string, text: string, commandId?: string): void {
  const w = ctx.read().workers.find((x) => x.sessionId === sessionId);
  if (!w || w.gone) return;
  const task = ctx.read().tasks.find((t) => t.id === w.taskId);
  if (!task) return;
  void markInControl(ctx, sessionId, "typed")
    .then(async (took) => {
      await handWorkerQuestions(ctx, sessionId);
      // Characters only: what the user typed to the agent never reaches a log.
      log.info({ workerId: sessionId, chars: text.length, took }, "lead_user_prompted_worker");
      ctx.queueLead(
        "lead-report",
        renderUserToldAgent({
          taskTitle: task.title,
          workerName: w.name,
          workerId: sessionId,
          text,
          ...(commandId !== undefined ? { commandId } : {}),
          tookControl: took,
        }),
        [task.id],
      );
    })
    .catch((err) => ctx.deps.reportError(err, "lead:onUserPromptToWorker"));
}

/** Plan updates keep the task's "now" line current between reports. */
export function onWorkerPlan(
  ctx: LeadCtx,
  sessionId: string,
  entries: ReadonlyArray<{ text: string; status: string }>,
  at: number,
): void {
  if (ctx.shuttingDown()) return;
  const state = ctx.read();
  const w = state.workers.find((x) => x.sessionId === sessionId);
  const task = w ? state.tasks.find((t) => t.id === w.taskId) : undefined;
  if (!w || w.gone || !task || task.state !== "working") return;
  const running = nowFromPlan(entries);
  if (running === undefined) return;
  const live = state.workers.filter((x) => x.taskId === task.id && !x.gone).length;
  const text = workerNowText(running, live > 1 ? w.name : undefined);
  if (text === undefined || text === task.now?.text) return;
  void ctx
    .mutate((d) => {
      const t = d.tasks.find((x) => x.id === task.id);
      if (!t || t.state !== "working") return;
      t.now = { text, at, by: "worker" };
    })
    .catch((err) => ctx.deps.reportError(err, "lead:onWorkerPlan"));
}

// ---------------------------------------------------------------------------
// Worker events
// ---------------------------------------------------------------------------

/**
 * Saves what the agent's copy has committed, while the copy is there to be asked. After "failed" the
 * files saved before stay and the next turn end tries again.
 */
async function saveTurnChanges(ctx: LeadCtx, worker: LeadWorker): Promise<"saved" | "unchanged" | "failed"> {
  const copy = worker.profile.checkoutPath;
  const kept = () => readChanges(ctx.deps.abDir, ctx.projectId, worker.taskId)?.copies[copy];
  const save = (changes: LeadCopyChanges | undefined) => saveCopyChanges(ctx.deps.abDir, ctx.projectId, worker.taskId, copy, changes);
  let code = "CHANGES_UNKNOWN";
  try {
    const mark = await reflogMark(ctx.git, copy);
    if (mark !== undefined && mark === kept()?.mark) return "unchanged";
    // The copy's folder that matches the project's, so paths read the same in both.
    const prefix = await gitOut(ctx, ctx.projectPath, ["rev-parse", "--show-prefix"]);
    const changes = prefix === null ? undefined : await copyChanges(ctx.git, join(copy, prefix));
    if (changes) {
      save({ ...changes, mark });
      return "saved";
    }
  } catch (err) {
    code = (err as NodeJS.ErrnoException).code ?? "CHANGES_ERROR";
  }
  try {
    // "No files" may no longer be true, and another agent's turn end would sum it again.
    const before = kept();
    if (before && changesView({ copies: { [copy]: before } }).totals.files === 0) save(undefined);
  } catch {
    // The number on the task itself is cleared all the same.
  }
  log.warn({ code }, "lead_changes_not_saved");
  return "failed";
}

/** The task's numbers over all its copies. Undefined when nothing is kept, or when "no files" would not be the whole truth. */
function taskChanges(ctx: LeadCtx, state: LeadStoreState, taskId: string, at: number): LeadTaskChanges | undefined {
  let kept;
  try {
    kept = readChanges(ctx.deps.abDir, ctx.projectId, taskId);
  } catch {
    return undefined;
  }
  if (!kept) return undefined;
  const { totals } = changesView(kept);
  const unread = state.workers.some(
    (w) => w.taskId === taskId && workerPlace(w) === "copy" && !kept.copies[w.profile.checkoutPath],
  );
  const outside = Object.values(kept.copies).some((c) => c.outside);
  return totals.files === 0 && (unread || outside) ? undefined : { ...totals, at };
}

/** Runs before the turn end is forwarded: forwarding it as work status can
 *  drain the outbox before {@link workerTurnEnd} has decided on the card. */
export function noteWorkerTurnEnding(ctx: LeadCtx, sessionId: string, info: Omit<WorkerTurnEndInfo, "reportTail">): void {
  // Only a sign-in failure can hold lines, so only it is undecided.
  if (turnOutcome({ ...info, reportTail: "" }).kind !== "sign_in") return;
  if (!ctx.read().workers.some((w) => w.sessionId === sessionId && !w.gone)) return;
  const pending = ctx.failingTurnEnds.get(sessionId) ?? [];
  pending.push(info.at);
  ctx.failingTurnEnds.set(sessionId, pending);
}

/** True when the turn end had been noted as undecided. */
function settleTurnEnding(ctx: LeadCtx, sessionId: string, at: number): boolean {
  const pending = ctx.failingTurnEnds.get(sessionId);
  const i = pending?.indexOf(at) ?? -1;
  if (!pending || i < 0) return false;
  pending.splice(i, 1);
  if (pending.length === 0) ctx.failingTurnEnds.delete(sessionId);
  return true;
}

/** A turn end counts as pending from the moment it is noticed until its report is queued or dropped. */
function reportSettled(ctx: LeadCtx, sessionId: string): void {
  const left = (ctx.reportsPending.get(sessionId) ?? 0) - 1;
  if (left > 0) ctx.reportsPending.set(sessionId, left);
  else ctx.reportsPending.delete(sessionId);
}

export function onWorkerTurnEnd(ctx: LeadCtx, sessionId: string, info: WorkerTurnEndInfo): void {
  if (ctx.shuttingDown()) {
    settleTurnEnding(ctx, sessionId, info.at);
    reportSettled(ctx, sessionId);
    return;
  }
  void workerTurnEnd(ctx, sessionId, info)
    .catch((err) => ctx.deps.reportError(err, "lead:onWorkerTurnEnd"))
    .finally(() => {
      reportSettled(ctx, sessionId);
      // Lines held only for this decision go now; an open card still holds them in canDeliver.
      if (settleTurnEnding(ctx, sessionId, info.at)) ctx.outbox.drain(sessionId);
    });
}

async function workerTurnEnd(ctx: LeadCtx, sessionId: string, info: WorkerTurnEndInfo): Promise<void> {
  const state = ctx.read();
  const worker = state.workers.find((w) => w.sessionId === sessionId);
  const task = worker ? state.tasks.find((t) => t.id === worker.taskId) : undefined;
  if (!worker || !task || worker.gone) return;

  const outcome = turnOutcome(info);
  const report = stripAnsi(info.reportTail);
  const tail = clipReport(report);
  // A failed turn's tail is stale text from an earlier turn, so it is neither cited nor reported.
  if (!outcome.failed) {
    const ringBuf = ctx.reports.get(sessionId) ?? [];
    ringBuf.push(tail);
    if (ringBuf.length > REPORT_RING) ringBuf.splice(0, ringBuf.length - REPORT_RING);
    ctx.reports.set(sessionId, ringBuf);
    const full = [...(ctx.fullReports.get(sessionId) ?? []), { at: info.at, text: boundedReport(report) }];
    ctx.fullReports.set(sessionId, full.slice(-REPORT_RING));
  }

  const cwd = worker.profile.checkoutPath;
  const place = workerPlace(worker);
  // For an agent that only reads the user's folder the tip, the branch counts and the dirty files are the user's, not its own.
  const inFolder = place === "read_only_folder";
  const base = place === "copy" ? task.base?.branch ?? "" : "";
  // A copy that is gone makes git fail to start, which must not cost the report.
  const read = (args: string[]) => (inFolder ? Promise.resolve(null) : gitOut(ctx, cwd, args).catch(() => null));
  // A failed turn may have committed all the same. Saved before the report is queued, so the numbers are there when it is acted on.
  const [tip, counts, status, liveBranch, changes] = await Promise.all([
    read(["rev-parse", "HEAD"]),
    base ? read(["rev-list", "--left-right", "--count", `${base}...HEAD`]) : Promise.resolve(null),
    read(["status", "--porcelain=v1", "-uall"]),
    // The user or the agent can switch the branch of a session that is the user's own.
    place === "handed_over" ? currentBranch(ctx, cwd).catch(() => null) : Promise.resolve(worker.branch),
    place === "copy" ? saveTurnChanges(ctx, worker) : Promise.resolve("unchanged" as const),
  ]);
  const [behindRaw, aheadRaw] = (counts ?? "0 0").split(/\s+/);
  const dirtyCount = status ? status.split("\n").filter((l) => l.length > 0).length : 0;

  const live = state.workers.filter((w) => w.taskId === task.id && !w.gone);
  const goalsDone = task.goals.filter((g) => g.state === "done").length;
  const countStalls = !worker.inControl && !isFinished(task);
  const key = countStalls && !outcome.failed
    ? await progressKey(ctx.git, live.map((w) => ({
      sessionId: w.sessionId,
      checkoutPath: w.profile.checkoutPath,
      base,
      ...(sharesProjectFolder(w) ? { projectReport: w.sessionId === sessionId ? tail : "" } : {}),
    })), goalsDone).catch(() => "")
    : "";

  const excerpt = outcome.excerpt;
  // A turn that follows a decisions update is the agent reading it, not its own progress.
  const decisionTurn = ctx.decisionTurns.delete(sessionId);
  const said = outcome.failed ? undefined : nowFromReport(tail);
  const nowText = said === undefined ? undefined : workerNowText(said, live.length > 1 ? worker.name : undefined);
  const result = await ctx.mutate((d) => {
    const t = d.tasks.find((x) => x.id === task.id);
    const w = d.workers.find((x) => x.sessionId === sessionId);
    if (!t || !w) return { step: "none" as const, raised: false };
    // Read before lastReportAt moves: a question raised since the previous report belongs to this turn.
    const asked = d.needsYou.some(
      (n) => n.kind === "worker_question" && n.workerId === sessionId && n.since >= (w.lastReportAt ?? w.startedAt),
    );
    if (!outcome.failed) w.lastReportAt = info.at;
    if (tip) {
      w.lastHeadSha = tip;
      w.branch = liveBranch;
    }
    const at = ctx.now();
    if (changes === "failed") {
      if (t.changes?.files === 0) delete t.changes;
    } else if (changes === "saved" || !t.changes) {
      // Summed under the lock, so two agents ending turns at once cannot leave the older sum.
      const sum = taskChanges(ctx, d, t.id, at);
      if (sum) t.changes = sum;
      else delete t.changes;
    }
    let raised = false;
    if (outcome.kind === "finished") {
      clearWorkerFailed(d, at, sessionId);
    } else if (
      escalatesToUser(outcome) &&
      !w.inControl &&
      w.wantRunning &&
      t.state === "working" &&
      !openNeedsYou(d, (n) => n.kind === "worker_exited" && n.workerId === sessionId)
    ) {
      w.failedTurns = {
        count: (w.failedTurns?.count ?? 0) + 1,
        kind: outcome.kind === "sign_in" ? "sign_in" : "unknown",
        at,
        ...(excerpt ? { message: excerpt } : {}),
      };
      const card = openNeedsYou(d, (n) => n.kind === "worker_failed" && n.workerId === sessionId);
      const detail = { agent: (AGENTS as Record<string, { label?: string } | undefined>)[w.tool]?.label ?? w.tool, reason: outcome.kind, ...(excerpt ? { message: excerpt } : {}) };
      if (w.failedTurns.count >= WORKER_FAILED_AFTER && !card) {
        hist(t, at, "worker_failed", `Agent failed twice: ${w.name}`);
        raiseNeedsYou(d, at, { taskId: t.id, kind: "worker_failed", workerId: sessionId, detail });
        raised = true;
      } else if (card && outcome.kind === "sign_in" && card.detail?.reason !== "sign_in") {
        // An error card the Lead was free to act on now needs the user to sign in.
        card.detail = detail;
        raised = true;
      }
    }
    if (nowText !== undefined && !isFinished(t)) t.now = { text: nowText, at, by: "worker" };
    if (!countStalls || t.state !== "working") return { step: "none" as const, raised };
    const r = ctx.stall.onTurnEnd(t.stall, key, { failed: outcome.failed, asked: asked || decisionTurn || info.awaitingBackground === true || stopAt(t) !== undefined, now: ctx.now() });
    t.stall = r.next;
    if (r.step === "no_progress") hist(t, at, "stall", "No progress over several turns; the orchestrator was told.");
    return { step: r.step, raised };
  });
  if (outcome.failed) {
    // Category and count only: the message text can carry anything the tool printed.
    const rawCategory = (info.error as { category?: unknown } | undefined)?.category;
    log.warn(
      {
        component: "lead",
        outcome: outcome.kind,
        category: typeof rawCategory === "string" ? rawCategory.slice(0, 40) : undefined,
        count: ctx.read().workers.find((x) => x.sessionId === sessionId)?.failedTurns?.count,
      },
      "lead_worker_turn_failed",
    );
  }
  if (result.step === "no_progress") ctx.event("no_progress", { t: task.title, ...(inFolder ? { folder: 1 } : {}) }, [task.id]);
  if (result.raised) {
    ctx.event("worker_failed", { t: task.title, w: worker.name, reason: outcome.kind === "sign_in" ? "sign-in" : "an error" }, [task.id]);
  }
  ctx.idleTold.delete(task.id);

  ctx.queueLead(
    "lead-report",
    renderLeadReport({
      taskTitle: task.title,
      goalTitles: task.goals.filter((g) => g.state !== "dropped").map((g) => g.title),
      workerName: worker.name,
      tool: worker.tool,
      branch: liveBranch ?? "",
      shortSha: (tip ?? "unknown").slice(0, 8),
      ahead: Number.parseInt(aheadRaw ?? "0", 10) || 0,
      behind: Number.parseInt(behindRaw ?? "0", 10) || 0,
      baseBranch: base,
      dirtyCount,
      place,
      shared: place === "handed_over" && sharesProjectFolder(worker),
      outcome: turnOutcomeLabel(outcome, info.at),
      reportTail: outcome.failed ? "" : tail,
      ...(outcome.failed ? { failure: { ...(excerpt ? { excerpt } : {}) } } : {}),
    }),
    [task.id],
  );
}

export function onWorkerExited(ctx: LeadCtx, sessionId: string, info: { exitCode: number | null; during?: string }): void {
  if (ctx.shuttingDown()) return;
  const state = ctx.read();
  const w = state.workers.find((x) => x.sessionId === sessionId);
  const task = w ? state.tasks.find((t) => t.id === w.taskId) : undefined;
  if (ctx.bridgeStopped.delete(sessionId) || !w || !task || !w.wantRunning) {
    // Not an exit to report, yet a question it left open can no longer be answered.
    void withdrawStoppedWorkerQuestions(ctx, sessionId, "the agent stopped").catch((err) =>
      ctx.deps.reportError(err, "lead:onWorkerExited"),
    );
    return;
  }
  void ctx
    .mutate((d) => {
      const row = d.workers.find((x) => x.sessionId === sessionId);
      const t = d.tasks.find((x) => x.id === task.id);
      if (!row || !t) return;
      const at = ctx.now();
      row.wantRunning = false;
      row.stoppedAt = at;
      withdrawWorkerQuestionRows(ctx, d, at, sessionId, "the agent stopped");
      clearWorkerFailed(d, at, sessionId);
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
      if (!isFinished(task)) ctx.event("worker_exited", { t: task.title, code: info.exitCode ?? "unknown", ...(info.during ? { during: info.during } : {}) }, [task.id]);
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
      handHeldQuestionsToUser(ctx, d, at, () => true, "lead_unavailable");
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
  requireUser(actor, "open the orchestrator");
  const existing = ctx.read().lead;
  if (existing && existing.status !== "closed") throw new LeadRefusal("LEAD_ALREADY_OPEN", "The orchestrator is already open.");
  const status = ctx.deps.leadToolStatus(input.tool);
  if (status === "unknown") throw new LeadRefusal("LEAD_VENDOR_UNKNOWN", `${input.tool} is not a tool this computer knows.`);
  if (status === "not_capable") throw new LeadRefusal("LEAD_NOT_CAPABLE", `${input.tool} cannot be the orchestrator on this computer.`);
  const entry = await ctx.deps.sessions.create("Orchestrator", {
    tool: input.tool,
    mode: "chat",
    approvalPolicy: "default",
    leadRole: "lead",
  });
  // Written before the row starts: a crash in between leaves a lead the store
  // knows, never a running agent with tools and no record.
  await ctx.mutate((d) => {
    // A past Lead's requests died with it.
    withdrawLeadPromptRows(ctx, d, ctx.now());
    if (d.lead) ring.pastLead(d, d.lead.sessionId);
    // The mode is the user's choice for this project, so it outlives one Lead session.
    d.lead = {
      sessionId: entry.id,
      tool: input.tool,
      concurrency: input.concurrency,
      workerMode: d.lead?.workerMode ?? "auto",
      // Copied as stored: the legacy key never holds 5, and null is the user's "never".
      cleanupAfterDays: d.lead ? d.lead.cleanupAfterDays : DEFAULT_CLEANUP_AFTER_DAYS,
      ...(d.lead?.markDoneAfterDays !== undefined ? { markDoneAfterDays: d.lead.markDoneAfterDays } : {}),
      ...(d.lead?.quietPushes !== undefined ? { quietPushes: d.lead.quietPushes } : {}),
      status: "running",
      openedAt: ctx.now(),
    };
  });
  await ctx.deps.sessions.start(entry.id);
  return { sessionId: entry.id };
}

/** Withdraws the Lead's own permission cards: the run that raised them is gone, so nothing can answer them. */
function withdrawLeadPromptRows(ctx: LeadCtx, d: LeadStoreState, at: number): void {
  for (const id of withdrawApprovals(d, at, (a) => a.kind === "lead_prompt")) ctx.promptOptions.delete(id);
}

export async function closeLead(ctx: LeadCtx, actor: Actor): Promise<Result> {
  requireUser(actor, "close the orchestrator");
  const lead = ctx.read().lead;
  if (!lead || lead.status === "closed") throw new LeadRefusal("LEAD_NOT_OPEN", "The orchestrator is not open.");
  const kept: { taskId: string; title: string; branches: string[] }[] = [];
  for (const t of ctx.read().tasks.filter((x) => x.closedAt === undefined && x.state !== "draft")) {
    const u = await unmergedWork(ctx, t);
    if (u.branches.length > 0) kept.push({ taskId: t.id, title: t.title, branches: u.branches.slice(0, 10) });
  }
  const live = await ctx.mutate((d) => {
    if (!d.lead) return [];
    const at = ctx.now();
    for (const t of d.tasks) {
      // A closed orchestrator brings nothing back by itself, so a declared wait does not outlive it.
      delete t.waitingOnTaskId;
      if (t.state === "working") {
        t.state = "paused";
        hist(t, at, "task_paused", "The orchestrator was closed.");
      }
    }
    const running = d.workers.filter((w) => !w.gone);
    for (const w of d.workers) w.wantRunning = false;
    handHeldQuestionsToUser(ctx, d, at, () => true, "lead_unavailable");
    resolveLeadQuestionsFor(d, at, "all");
    resolveNeedsYou(d, at, (n) => n.kind === "lead_unavailable");
    withdrawLeadPromptRows(ctx, d, at);
    ring.pastLead(d, d.lead.sessionId);
    d.lead.status = "closed";
    d.lead.closedAt = at;
    delete d.todos.replanPending;
    // The wake was a note to this Lead; a Lead opened later starts without it.
    for (const t of d.tasks) delete t.wake;
    return running;
  });
  ctx.leadHeld = false;
  ctx.leadFailures = 0;
  ctx.idleTold.clear();
  ctx.bridgeStopped.add(lead.sessionId);
  await stopWorkerSessions(ctx, live.map((w) => w.sessionId));
  await releaseHandedOver(ctx, live);
  try { await ctx.deps.sessions.stop(lead.sessionId); } catch (err) { ctx.deps.reportError(err, "lead:closeLead"); }
  ctx.outbox.forget(lead.sessionId);
  ctx.notice({ kind: "closed", kept: kept.slice(0, 50) });
  return {};
}

export async function pauseLead(ctx: LeadCtx, actor: Actor): Promise<Result> {
  requireUser(actor, "pause the orchestrator");
  await ctx.mutate((d) => {
    if (!d.lead || d.lead.status !== "running") throw new LeadRefusal("LEAD_NOT_OPEN", "The orchestrator is not running.");
    d.lead.status = "paused";
    d.lead.pausedAt = ctx.now();
    delete d.todos.replanPending;
    handHeldQuestionsToUser(ctx, d, ctx.now(), () => true, "lead_unavailable");
  });
  ctx.event("lead_paused", {}, []);
  await assignSlots(ctx);
  return {};
}

export async function resumeLead(ctx: LeadCtx, actor: Actor): Promise<Result> {
  requireUser(actor, "resume the orchestrator");
  await ctx.mutate((d) => {
    if (!d.lead || d.lead.status !== "paused") throw new LeadRefusal("LEAD_NOT_OPEN", "The orchestrator is not paused.");
    d.lead.status = "running";
    delete d.lead.pausedAt;
  });
  ctx.event("lead_resumed", {}, []);
  // A bridge restart can leave a paused Lead's row stopped; resuming has to bring it back.
  const lead = ctx.read().lead;
  if (lead && !ctx.deps.sessions.isRunning(lead.sessionId)) {
    // A paused Lead that is still running may be waiting on one of its cards, which stays.
    await ctx.mutate((d) => withdrawLeadPromptRows(ctx, d, ctx.now()));
    ctx.bridgeStopped.delete(lead.sessionId);
    try { await ctx.deps.sessions.start(lead.sessionId); } catch (err) { ctx.deps.reportError(err, "lead:resumeLead"); }
  }
  ctx.outbox.drainAll();
  await assignSlots(ctx);
  return {};
}

export async function stopAll(ctx: LeadCtx, actor: Actor): Promise<Result> {
  requireUser(actor, "stop all work");
  const ids = await ctx.mutate((d) => {
    if (!d.lead || d.lead.status === "closed") throw new LeadRefusal("LEAD_NOT_OPEN", "The orchestrator is not open.");
    const at = ctx.now();
    if (d.lead.status === "running") {
      d.lead.status = "paused";
      d.lead.pausedAt = at;
    }
    delete d.todos.replanPending;
    handHeldQuestionsToUser(ctx, d, at, () => true, "lead_unavailable");
    for (const t of d.tasks) {
      // Only the user's resume brings a stopped task back, so a declared wait is dropped with the rest.
      delete t.waitingOnTaskId;
      if (t.state === "working" || t.state === "queued") {
        t.state = "paused";
        hist(t, at, "task_paused", "The user stopped all work.");
      }
    }
    const live = d.workers.filter((w) => !w.gone);
    for (const w of live) w.wantRunning = false;
    return live.map((w) => w.sessionId);
  });
  await stopWorkerSessions(ctx, ids);
  ctx.event("lead_paused", {}, []);
  return {};
}

export async function restartLead(ctx: LeadCtx, actor: Actor): Promise<Result> {
  requireUser(actor, "restart the orchestrator");
  const lead = ctx.read().lead;
  if (!lead || lead.status !== "stopped") throw new LeadRefusal("LEAD_NOT_OPEN", "The orchestrator has not stopped.");
  await ctx.mutate((d) => {
    if (!d.lead) return;
    const at = ctx.now();
    d.lead.status = "running";
    delete d.lead.stoppedAt;
    delete d.lead.unavailable;
    handHeldQuestionsToUser(ctx, d, at, () => true, "lead_unavailable");
    for (const t of d.tasks) if (t.hold?.kind === "lead_stopped") delete t.hold;
    resolveNeedsYou(d, at, (n) => n.kind === "lead_stopped" || n.kind === "lead_unavailable");
    withdrawLeadPromptRows(ctx, d, at);
  });
  ctx.leadHeld = false;
  ctx.leadFailures = 0;
  ctx.idleTold.clear();
  ctx.bridgeStopped.delete(lead.sessionId);
  await ctx.deps.sessions.start(lead.sessionId);
  ctx.event("restarted", { resumed: "", withdrawn: "", interrupted: "" }, []);
  ctx.outbox.drainAll();
  return {};
}

type OpenLead = NonNullable<LeadStoreState["lead"]>;

/** The open Lead, and the tool checks every replacement of its row shares. */
function leadToReplace(ctx: LeadCtx, tool: string): OpenLead {
  const lead = ctx.read().lead;
  if (!lead || lead.status === "closed") throw new LeadRefusal("LEAD_NOT_OPEN", "The orchestrator is not open.");
  const status = ctx.deps.leadToolStatus(tool);
  if (status === "unknown") throw new LeadRefusal("LEAD_VENDOR_UNKNOWN", `${tool} is not a tool this computer knows.`);
  if (status === "not_capable") throw new LeadRefusal("LEAD_NOT_CAPABLE", `${tool} cannot be the orchestrator on this computer.`);
  return lead;
}

/** Hands the Lead to another tool. Workers, tasks, held questions, wakes and the
 *  re-plan flag belong to the project rather than to one Lead session, so they
 *  all stay, and lines waiting for the old Lead wait for the new one. Only the
 *  old run's own permission cards go with it. */
export async function switchLeadTool(ctx: LeadCtx, actor: Actor, input: { tool: string }): Promise<Result> {
  requireUser(actor, "switch the orchestrator to another tool");
  const lead = leadToReplace(ctx, input.tool);
  if (input.tool === lead.tool) throw new LeadRefusal("LEAD_SAME_TOOL", `${input.tool} is already the orchestrator.`);
  return replaceLeadRow(ctx, lead, input.tool, "lead_switched", { from: lead.tool, to: input.tool }, () =>
    ctx.deps.sessions.forkLead(lead.sessionId, input.tool),
  );
}

/** The same tool in a new row that opens as a first Lead does, with nothing of
 *  the old conversation handed over. Everything else stays as in a switch. */
export async function startLeadFresh(ctx: LeadCtx, actor: Actor): Promise<Result> {
  requireUser(actor, "start the orchestrator fresh");
  const current = ctx.read().lead;
  const lead = leadToReplace(ctx, current?.tool ?? "");
  return replaceLeadRow(ctx, lead, lead.tool, "lead_started_fresh", {}, () =>
    ctx.deps.sessions.create("Orchestrator", { tool: lead.tool, mode: "chat", approvalPolicy: "default", leadRole: "lead" }),
  );
}

async function replaceLeadRow(
  ctx: LeadCtx,
  lead: OpenLead,
  tool: string,
  event: "lead_switched" | "lead_started_fresh",
  eventArgs: Record<string, string>,
  makeRow: () => Promise<{ id: string }> | { id: string },
): Promise<Result> {
  const oldId = lead.sessionId;
  const toolChanged = tool !== lead.tool;
  const entry = await makeRow();
  let paused: boolean;
  try {
    // Written before the new row starts, as in openLead: a crash in between
    // leaves a Lead the store knows, never a running agent with no record.
    paused = await ctx.mutate((d) => {
      if (!d.lead || d.lead.status === "closed" || d.lead.sessionId !== oldId) {
        throw new LeadRefusal("LEAD_NOT_OPEN", "The orchestrator changed while it was being replaced.");
      }
      const at = ctx.now();
      withdrawLeadPromptRows(ctx, d, at);
      ring.pastLead(d, oldId);
      const wasPaused = d.lead.status === "paused";
      d.lead.sessionId = entry.id;
      d.lead.tool = tool;
      // A switch hands the conversation over, so its fresh start is still the one that counts.
      const freshAt = event === "lead_started_fresh" ? at : freshStartedAt(d.lead);
      if (freshAt !== undefined) d.lead.freshAt = freshAt;
      d.lead.openedAt = at;
      delete d.lead.customInstructionsRead;
      if (event === "lead_started_fresh") d.lead.freshFrom = oldId;
      else delete d.lead.freshFrom;
      if (!wasPaused) d.lead.status = "running";
      delete d.lead.stoppedAt;
      // A usage limit or a failed sign-in belongs to the tool, so the same tool
      // keeps it; repeated failures may have been this conversation's, which a
      // fresh row does not have.
      const clearUnavailable = toolChanged || d.lead.unavailable?.reason === "error";
      if (clearUnavailable) delete d.lead.unavailable;
      for (const t of d.tasks) if (t.hold?.kind === "lead_stopped") delete t.hold;
      resolveNeedsYou(d, at, (n) => n.kind === "lead_stopped" || (clearUnavailable && n.kind === "lead_unavailable"));
      return wasPaused;
    });
  } catch (err) {
    // Never recorded, so nothing would ever start or retire it.
    try { await ctx.deps.sessions.delete(entry.id); } catch (e) { ctx.deps.reportError(e, "lead:replaceLeadRow"); }
    throw err;
  }
  // The old Lead's open turn will never end, so its line is read again by the
  // new Lead unless that turn already changed something, as after a failed turn.
  const cut = ctx.leadTurn;
  ctx.leadTurn = undefined;
  ctx.endLeadCompaction();
  ctx.outbox.moveSession(oldId, entry.id);
  const retry = cut?.line !== undefined && cut.changes === 0 ? cut.line : undefined;
  if (retry) {
    ctx.outbox.requeueFront(entry.id, retry);
    const named = leadLineNeedsYouIds(retry);
    // Seen by a Lead that is gone: the new one has not read them yet.
    await ctx.mutate((d) => {
      for (const n of d.needsYou) {
        if (n.resolvedAt === undefined && n.waitsOn === "lead" && (named.includes(n.id) || retry.text.includes(n.id))) delete n.leadSeenAt;
      }
    });
  }
  ctx.leadHeld = false;
  ctx.leadFailures = 0;
  ctx.idleTold.clear();
  ctx.bridgeStopped.add(oldId);
  try { await ctx.deps.sessions.stop(oldId); } catch (err) { ctx.deps.reportError(err, "lead:replaceLeadRow"); }
  ctx.event(event, eventArgs, []);
  // A paused Lead's row is started by resumeLead, which starts any Lead row that is not running.
  if (!paused) {
    await ctx.deps.sessions.start(entry.id);
    ctx.outbox.drainAll();
  }
  return { sessionId: entry.id };
}

/** Summarises the Lead's conversation in place. Lines wait for the Lead while
 *  it runs, because a line handed over mid-compaction would be read against a
 *  context that is being rewritten. */
export async function compactLead(ctx: LeadCtx, actor: Actor): Promise<Result> {
  requireUser(actor, "compact the orchestrator's context");
  const lead = ctx.read().lead;
  if (!lead || lead.status === "closed" || !ctx.deps.sessions.isRunning(lead.sessionId)) {
    throw new LeadRefusal("LEAD_NOT_OPEN", "The orchestrator is not running.");
  }
  if (ctx.leadTurn || ctx.leadCompacting() || !ctx.deps.delivery.busDeliverable(lead.sessionId)) {
    throw new LeadRefusal("LEAD_TURN_OPEN", "The orchestrator is working. Try again once its turn ends.");
  }
  const compact = ctx.deps.compactLead;
  if (!compact) throw new LeadRefusal("LEAD_CANNOT_COMPACT", `${lead.tool} cannot compact its context here.`);
  ctx.beginLeadCompaction();
  try {
    const started = await compact(lead.sessionId);
    if (started.finished) ctx.endLeadCompactionWhen(started.finished);
  } catch (err) {
    ctx.endLeadCompaction();
    ctx.outbox.drainAll();
    ctx.deps.reportError(err, "lead:compactLead");
    throw new LeadRefusal("LEAD_CANNOT_COMPACT", `${lead.tool} could not compact its context.`);
  }
  return {};
}

export async function setConcurrency(ctx: LeadCtx, actor: Actor, input: { concurrency: number }): Promise<Result> {
  requireUser(actor, "change the limit");
  await ctx.mutate((d) => {
    if (!d.lead || d.lead.status === "closed") throw new LeadRefusal("LEAD_NOT_OPEN", "The orchestrator is not open.");
    d.lead.concurrency = input.concurrency;
  });
  await assignSlots(ctx);
  return {};
}

/** Retries a held cleanup: the same checks and removal, against whatever copies are still registered. */
export async function retryCleanup(ctx: LeadCtx, needsYouId: string): Promise<Result> {
  const ny = ctx.read().needsYou.find((n) => n.id === needsYouId);
  const task = ny?.taskId ? ctx.read().tasks.find((t) => t.id === ny.taskId) : undefined;
  if (!ny || !task) throw new LeadRefusal("UNKNOWN_TASK", "That task is gone.");
  notBusy(task);
  let heldInUse = false;
  const result = await recleanCopies(
    ctx,
    task.id,
    "user",
    (d, t) => {
      notBusy(t);
      return d.workers.filter((w) => w.taskId === t.id && !w.gone);
    },
    (d, at, r) => {
      heldInUse = d.workers.some((w) => !w.gone && w.cleanupHeldSince !== undefined && r.inUse.includes(w.sessionId));
      // The card stays for the copy that is still to go.
      if (heldInUse) return;
      resolveNeedsYou(d, at, (n) => n.id === needsYouId);
      raiseCleanupHeld(d, at, task.id, r.held);
    },
  );
  if (!result) throw new LeadRefusal("UNKNOWN_TASK", "That task is gone.");
  if (heldInUse) throw copyInUseRefusal();
  return { removed: result.removed, kept: result.kept };
}
