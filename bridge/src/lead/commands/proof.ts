// Proof runs, merges and the final check. Every slow step here is claim, then
// work, then commit: a durable `busy` claim under the store lock, the git and
// the spawns outside it, and a commit that re-reads the task and refuses to
// record anything the user changed meanwhile.
//
// The store lock (`ctx.mutate`) is never held across git or a spawn, and the
// project's worktree lock is never held across a store write: the two are
// taken one after the other so neither can wait on the other.

import { randomUUID } from "node:crypto";
import { existsSync } from "node:fs";
import { logger } from "../../logger";
import {
  LeadRefusal,
  type LeadEvidence,
  type LeadGoal,
  type LeadNeedsYou,
  type LeadStoreState,
  type LeadTask,
  type LeadWorker,
} from "../contracts";
import { commandsEqual } from "../command-match";
import { integrateBranch, isAncestor, isCleanTree, revParse, type IntegrateResult } from "../git-integrate";
import {
  FinalCheckBlocked,
  isFresh,
  proofLine,
  proofShellFor,
  runFinalCheck,
  runProof as runProofCommands,
  type ProofShell,
  type ProofTarget,
} from "../proof-runner";
import type { LeadCtx } from "../service";
import { ring } from "../store";
import { LEAD_EVENT, TASK_DONE_REPLAN_TAIL } from "../templates";
import { onTaskFinishedForBacklog } from "./backlog";
import { noteLandingRemote, settleLanding } from "./landings";
import {
  assignSlots,
  findGoal,
  findTask,
  gitOut,
  hist,
  isFinished,
  notBusy,
  openNeedsYou,
  raiseNeedsYou,
  resolveNeedsYou,
  type Actor,
  type Result,
} from "./tasks";

const log = logger.child({ component: "lead" });

const EVIDENCE_REFS_PER_GOAL = 10;
const FINAL_CHECK_BLOCKED_GENERIC = "Antgrid could not run the final check.";

const short = (sha: string): string => sha.slice(0, 7);
const oneLine = (text: string): string => text.replace(/\s+/g, " ").trim();

function background(ctx: LeadCtx, work: Promise<unknown>, context: string): void {
  work.catch((err) => ctx.deps.reportError(err, context));
}

// ---------------------------------------------------------------------------
// Freshness: evidence counts only while it matches the branch tip, read live
// ---------------------------------------------------------------------------

export async function currentTip(ctx: LeadCtx, branch: string): Promise<string | null> {
  return revParse(ctx.git, ctx.projectPath, `refs/heads/${branch}`);
}

export type Freshness = "fresh" | "missing" | "stale";

export interface GoalCheck {
  verdict: Freshness;
  /** The newest row of every command, in the goal's command order, when each has one. */
  rows: LeadEvidence[];
  /** The command and row that decided a "missing" or "stale" verdict. */
  culprit?: { command: string; row?: LeadEvidence; tip: string | null };
}

function newestProofRow(state: LeadStoreState, goal: LeadGoal, command: string): LeadEvidence | undefined {
  let best: LeadEvidence | undefined;
  for (const e of state.evidence) {
    if (e.goalId !== goal.id || e.kind !== "proof" || !commandsEqual(e.command, command)) continue;
    if (!best || e.finishedAt >= best.finishedAt) best = e;
  }
  return best;
}

export async function checkGoal(ctx: LeadCtx, goal: LeadGoal): Promise<GoalCheck> {
  if (goal.proof.kind !== "commands") return { verdict: "fresh", rows: [] };
  const state = ctx.read();
  const rows: LeadEvidence[] = [];
  let stale: GoalCheck["culprit"];
  for (const command of goal.proof.commands) {
    const row = newestProofRow(state, goal, command);
    if (!row || row.exitCode !== 0 || !row.cleanTree) return { verdict: "missing", rows, culprit: { command, ...(row ? { row } : {}), tip: null } };
    rows.push(row);
    if (stale) continue;
    const tip = row.branch ? await currentTip(ctx, row.branch) : null;
    if (!isFresh(row, tip)) stale = { command, row, tip };
  }
  return stale ? { verdict: "stale", rows, culprit: stale } : { verdict: "fresh", rows };
}

export async function goalFreshness(ctx: LeadCtx, _task: LeadTask, goal: LeadGoal): Promise<Freshness> {
  return (await checkGoal(ctx, goal)).verdict;
}

/** Reopens every done command-proven goal whose evidence no longer matches its
 *  branch. Skipped once a merge is running or landed: proof is then of the
 *  commit that merged, and the branch moving on is the next piece of work. */
export async function refreshFreshness(ctx: LeadCtx, taskId: string): Promise<void> {
  const before = ctx.read().tasks.find((t) => t.id === taskId && t.closedAt === undefined);
  if (!before || isFinished(before) || before.integration?.state === "running" || before.integration?.state === "merged") return;
  const stale: { goalId: string; branch: string; tip: string }[] = [];
  for (const goal of before.goals) {
    if (goal.state !== "done" || goal.waived || goal.proof.kind !== "commands") continue;
    const check = await checkGoal(ctx, goal);
    if (check.verdict === "fresh") continue;
    // A newer failing or unclean row shadows an older passing one, so a
    // "missing" verdict with a row is as unproven as a moved branch.
    const row = check.culprit?.row;
    if (!row?.branch) continue;
    const tip = check.culprit?.tip ?? (await currentTip(ctx, row.branch)) ?? row.sha;
    stale.push({ goalId: goal.id, branch: row.branch, tip });
  }
  if (stale.length === 0) return;
  const reopened = await ctx.mutate((d) => {
    const t = d.tasks.find((x) => x.id === taskId && x.closedAt === undefined);
    if (!t || isFinished(t) || t.integration?.state === "running" || t.integration?.state === "merged") return [];
    const at = ctx.now();
    const out: { title: string; branch: string; tip: string; taskId: string }[] = [];
    for (const s of stale) {
      const g = t.goals.find((x) => x.id === s.goalId);
      if (!g || g.state !== "done" || g.waived) continue;
      g.state = "open";
      delete g.doneAt;
      delete g.proofLine;
      hist(t, at, "proof_stale", `Proof is out of date: ${g.title}`, g.id);
      out.push({ title: g.title, branch: s.branch, tip: s.tip, taskId: t.id });
    }
    return out;
  });
  for (const r of reopened) ctx.event("proof_stale", { g: r.title, branch: r.branch, shortSha: short(r.tip) }, [r.taskId]);
}

// ---------------------------------------------------------------------------
// run_proof
// ---------------------------------------------------------------------------

async function workerCopy(ctx: LeadCtx, worker: LeadWorker): Promise<{ path: string; branch: string } | undefined> {
  const checkoutId = ctx.deps.sessions.get(worker.sessionId)?.checkoutId;
  if (!checkoutId) return undefined;
  const record = await ctx.deps.worktrees.recordFor(ctx.projectId, checkoutId);
  const branch = record?.branch ?? worker.branch;
  return record && branch ? { path: record.path, branch } : undefined;
}

function provableWorker(task: LeadTask, workers: readonly LeadWorker[], goalId: string): LeadWorker | undefined {
  return workers
    .filter(
      (w) => w.taskId === task.id && !w.gone && w.goalIds.includes(goalId) && w.branch !== null && w.checkoutKind === "managed-worktree",
    )
    .sort((a, b) => b.startedAt - a.startedAt)[0];
}

export async function runProof(ctx: LeadCtx, actor: Actor, input: { goalId: string }): Promise<Result> {
  if (actor !== "lead") throw new LeadRefusal("NOT_THE_LEAD", "Only the lead runs proofs.");
  const claim = await ctx.mutate(
    (d) => {
      const { task, goal } = findGoal(d, input.goalId);
      if (goal.proof.kind !== "commands") throw new LeadRefusal("INVALID_ARGUMENT", "This goal is not proven by commands.");
      if (goal.state === "dropped") throw new LeadRefusal("GOAL_FINISHED", "This goal was dropped.");
      if (isFinished(task)) throw new LeadRefusal("TASK_FINISHED", "This task is finished.");
      if (goal.proofRun && task.busy?.op === "run_proof" && task.busy.attemptId === goal.proofRun.runId) {
        return { runId: goal.proofRun.runId, started: false as const };
      }
      const worker = provableWorker(task, d.workers, goal.id);
      if (!worker) throw new LeadRefusal(
          "PROOF_MISSING",
          "No agent with its own copy has this goal. Give it to the agent that did the work with send_to_worker and goalIds, then call run_proof again.",
        );
      notBusy(task);
      const runId = randomUUID();
      const at = ctx.now();
      task.busy = { op: "run_proof", attemptId: runId, since: at };
      goal.proofRun = { runId, startedAt: at };
      return { runId, started: true as const, taskId: task.id, goalId: goal.id, workerId: worker.sessionId };
    },
    { durable: true },
  );
  if (claim.started) background(ctx, completeProof(ctx, claim), "lead:runProof");
  return { status: "started", runId: claim.runId };
}

async function completeProof(
  ctx: LeadCtx,
  args: { taskId: string; goalId: string; workerId: string; runId: string },
): Promise<void> {
  let evidence: LeadEvidence[] = [];
  let settingsChanged = false;
  let refusal: string | undefined;
  let tip: string | null = null;
  try {
    const state = ctx.read();
    const task = state.tasks.find((t) => t.id === args.taskId);
    const goal = task?.goals.find((g) => g.id === args.goalId);
    const worker = state.workers.find((w) => w.sessionId === args.workerId);
    const copy = worker ? await workerCopy(ctx, worker) : undefined;
    if (!task || !goal || !worker) {
      refusal = "The goal or its agent is gone.";
    } else if (!copy) {
      refusal = "This agent works in your project folder, so Antgrid cannot rerun its proof. Use a report goal.";
    } else {
      const target: ProofTarget = { task, goal, workerId: worker.sessionId, tool: worker.tool, checkoutPath: copy.path, branch: copy.branch };
      const ran = await runProofCommands(ctx.proof, args, target);
      evidence = ran.evidence;
      settingsChanged = ran.settingsChanged;
      tip = await currentTip(ctx, copy.branch);
    }
  } catch (err) {
    if (err instanceof LeadRefusal) refusal = err.message;
    else {
      ctx.deps.reportError(err, "lead:completeProof");
      refusal = "Antgrid could not run the proof.";
    }
  }

  let lines: {
    goal: string;
    refusal?: string;
    rows: { evidenceId: string; command: string; code: string; sha: string; clean: boolean; fresh: boolean }[];
  };
  try {
    lines = await ctx.mutate(
      (d) => {
        const t = d.tasks.find((x) => x.id === args.taskId);
        const g = t?.goals.find((x) => x.id === args.goalId);
        for (const e of evidence) ring.evidence(d, e);
        const mine = t?.busy?.attemptId === args.runId;
        if (!t || !g || !mine) {
          log.info({ taskId: args.taskId, runId: args.runId, rows: evidence.length }, "lead_proof_discarded");
          return { goal: g?.title ?? "", rows: [] };
        }
        const at = ctx.now();
        delete t.busy;
        delete g.proofRun;
        for (const e of evidence) g.evidence = [...g.evidence, { evidenceId: e.id }].slice(-EVIDENCE_REFS_PER_GOAL);
        const w = d.workers.find((x) => x.sessionId === args.workerId);
        if (w && evidence[0]) w.lastHeadSha = evidence[0].sha;
        if (settingsChanged && !openNeedsYou(d, (n) => n.kind === "base_blocked" && n.taskId === t.id && n.detail?.reason === "git_settings_changed")) {
          raiseNeedsYou(d, at, { taskId: t.id, kind: "base_blocked", detail: { reason: "git_settings_changed" } });
        }
        return {
          goal: g.title,
          ...(refusal !== undefined ? { refusal } : {}),
          rows: evidence.map((e) => ({
            evidenceId: e.id,
            command: e.command,
            code: e.exitCode === null ? "timeout" : String(e.exitCode),
            sha: e.sha,
            clean: e.cleanTree,
            fresh: isFresh(e, tip),
          })),
        };
      },
      { durable: true },
    );
  } catch (err) {
    ctx.deps.reportError(err, "lead:commitProof");
    return;
  }
  for (const r of lines.rows) {
    ctx.event(
      "proof_result",
      {
        g: lines.goal,
        command: r.command,
        code: r.code,
        evidence: r.evidenceId,
        shortSha: short(r.sha),
        clean: r.clean ? 1 : 0,
        fresh: r.fresh ? 1 : 0,
      },
      [args.taskId],
    );
  }
  if (lines.refusal !== undefined) ctx.eventLine(`Proof for goal "${oneLine(lines.goal)}": ${oneLine(lines.refusal)}`, [args.taskId]);
}

// ---------------------------------------------------------------------------
// integrate
// ---------------------------------------------------------------------------

const BLOCKED_TEXT: Record<string, (base: string, path: string) => string> = {
  BASE_DIRTY: () => "the project folder has uncommitted changes",
  BASE_MOVED: (base) => `${base} changed while merging`,
  BASE_CHECKED_OUT_ELSEWHERE: (base, path) => `${base} is checked out in another folder (${path})`,
  NOT_FAST_FORWARD: (base) => `${base} has new commits`,
  INTEGRATE_FAILED: () => "Git could not merge it",
  busy: () => "Git is busy in the project folder",
};

async function baseCheckedOutInFolder(ctx: LeadCtx, base: string): Promise<boolean> {
  return (await gitOut(ctx, ctx.projectPath, ["symbolic-ref", "--short", "HEAD"])) === base;
}

/** Another task's merge is why the base no longer matches: the Lead can fix
 *  that by merging the base into its copy again, so nobody is asked. */
async function movedByAnotherTask(ctx: LeadCtx, task: LeadTask, base: string): Promise<LeadTask | undefined> {
  const tip = await revParse(ctx.git, ctx.projectPath, `refs/heads/${base}`);
  if (!tip) return undefined;
  const other = ctx.read().tasks.find((t) => t.id !== task.id && t.integration?.mergedSha === tip);
  if (!other) return undefined;
  if (await baseCheckedOutInFolder(ctx, base)) {
    if (!(await isCleanTree(ctx.git, ctx.projectPath))) return undefined;
  }
  return other;
}

const GIT_SETTINGS_REFUSAL = "A test run changed this copy's Git settings or hooks. The user must check them first.";

/** Only the user's Retry on the card may clear it; other refusals and a restart must not. */
const isGitSettingsCard = (n: LeadNeedsYou): boolean => n.kind === "base_blocked" && n.detail?.reason === "git_settings_changed";

/** What the preconditions looked at, so a goal added, reopened or finished,
 *  or a proof run that lands a new row, while they awaited git is noticed
 *  before the claim lands. */
function goalFingerprint(state: LeadStoreState, task: LeadTask): string {
  return task.goals
    .filter((g) => g.state !== "dropped" && g.proof.kind !== "merge")
    .map((g) => {
      const rows = g.proof.kind === "commands" ? g.proof.commands.map((c) => newestProofRow(state, g, c)?.id ?? "").join(",") : "";
      return `${g.id}:${g.state}:${g.doneAt ?? ""}:${g.waived ? "w" : ""}:${rows}`;
    })
    .join("|");
}

type Claimed = { status: "claimed"; attemptId: string } | { status: "base_moved" };

/** The synchronous preconditions, then the durable claim. `answers` is the
 *  needs-you card a user's Retry answers: it is resolved only once the claim
 *  holds, so a refusal leaves the card for the user to see. */
async function claimIntegrate(
  ctx: LeadCtx,
  taskId: string,
  workerId: string,
  answers?: string,
): Promise<Claimed> {
  const first = findTask(ctx.read(), taskId);
  if (first.publishes !== undefined) throw new LeadRefusal("PUBLISH_TASK", "This task only opens the pull request.");
  if (first.research) throw new LeadRefusal("RESEARCH_TASK", "A research task only reports; it has nothing to merge.");
  if (first.state !== "working") throw new LeadRefusal("TASK_NOT_ACTIVE", "The task is not running.");
  notBusy(first);
  if (openNeedsYou(ctx.read(), (n) => isGitSettingsCard(n) && n.taskId === taskId && n.id !== answers)) {
    throw new LeadRefusal("GIT_SETTINGS_CHANGED", GIT_SETTINGS_REFUSAL);
  }
  await refreshFreshness(ctx, taskId);

  const task = findTask(ctx.read(), taskId);
  const worker = ctx.read().workers.find((w) => w.sessionId === workerId && w.taskId === taskId);
  if (!worker || !worker.branch) throw new LeadRefusal("UNKNOWN_WORKER", `There is no agent ${workerId} on this task. Call get_state to see the current ids.`);
  const branch = worker.branch;

  const fingerprint = goalFingerprint(ctx.read(), task);
  const open: LeadGoal[] = [];
  for (const goal of task.goals) {
    if (goal.state === "dropped" || goal.proof.kind === "merge") continue;
    if (goal.state !== "done") open.push(goal);
    else if (goal.proof.kind === "commands" && !goal.waived && (await checkGoal(ctx, goal)).verdict !== "fresh") open.push(goal);
  }
  if (open.length > 0) {
    throw new LeadRefusal("GOALS_OPEN", `Goals still open: ${open.map((g) => g.ref).join(", ")}.`, { goalIds: open.map((g) => g.id) });
  }

  const base = task.integration?.base;
  if (!base) throw new LeadRefusal("BASE_REQUIRED", "This task has no branch to merge into, so it cannot merge.");
  const branchRef = `refs/heads/${branch}`;
  if (!(await revParse(ctx.git, ctx.projectPath, branchRef))) {
    throw new LeadRefusal("INTEGRATE_FAILED", `Branch ${branch} could not be found.`);
  }
  if (!(await isAncestor(ctx.git, ctx.projectPath, `refs/heads/${base}`, branchRef))) {
    const other = await movedByAnotherTask(ctx, task, base);
    if (other) {
      ctx.event("base_moved", { t: task.title, base, other: other.title }, [task.id]);
      if (answers) await ctx.mutate((d) => resolveNeedsYou(d, ctx.now(), (n) => n.id === answers));
      return { status: "base_moved" };
    }
    throw new LeadRefusal("BRANCH_BEHIND_BASE", `Branch ${branch} does not contain the latest ${base}. Ask the agent to bring ${base} into its branch first.`);
  }

  const behind: string[] = [];
  for (const other of ctx.read().workers) {
    if (other.taskId !== taskId || other.gone || !other.branch || other.branch === branch) continue;
    const tip = await revParse(ctx.git, ctx.projectPath, `refs/heads/${other.branch}`);
    if (!tip) continue;
    const ahead = await gitOut(ctx, ctx.projectPath, ["rev-list", "--count", `refs/heads/${base}..refs/heads/${other.branch}`]);
    if ((Number.parseInt(ahead ?? "0", 10) || 0) > 0 && !(await isAncestor(ctx.git, ctx.projectPath, `refs/heads/${other.branch}`, branchRef))) {
      behind.push(other.branch);
    }
  }
  if (behind.length > 0) {
    throw new LeadRefusal("UNMERGED_WORKER_BRANCHES", `${branch} does not contain the work on ${behind.join(", ")}. One branch must contain all of the task's work first.`, { branches: behind });
  }

  const copy = worker.profile.checkoutPath;
  if (worker.checkoutKind === "managed-worktree" && existsSync(copy) && !(await isCleanTree(ctx.git, copy))) {
    throw new LeadRefusal("INVALID_ARGUMENT", "Its copy has uncommitted changes.");
  }

  // Both tips are read inside the project lock and the store written after it
  // is released, so the two locks are never nested. The compare-and-swap in
  // the merge makes the gap between them harmless.
  const tips = await ctx.proof.withProjectLock(async () => ({
    expectedBaseSha: await revParse(ctx.git, ctx.projectPath, `refs/heads/${base}`),
    branchSha: await revParse(ctx.git, ctx.projectPath, branchRef),
  }));
  if (!tips.expectedBaseSha || !tips.branchSha) throw new LeadRefusal("INTEGRATE_FAILED", "Git could not read the branch tips.");
  const { expectedBaseSha, branchSha } = tips;

  // The freshness check above read the tip earlier than the one merged; every
  // newest row must be of the commit that will merge (or of one inside it).
  const unproven: LeadGoal[] = [];
  for (const goal of task.goals) {
    if (goal.state === "dropped" || goal.proof.kind !== "commands" || goal.waived) continue;
    const check = await checkGoal(ctx, goal);
    let ok = check.verdict !== "missing";
    for (const row of ok ? check.rows : []) {
      if (!row.branch) continue;
      if (row.branch === branch ? row.sha !== branchSha : !(await isAncestor(ctx.git, ctx.projectPath, row.sha, branchSha))) ok = false;
    }
    if (!ok) unproven.push(goal);
  }
  if (unproven.length > 0) {
    throw new LeadRefusal("PROOF_STALE", `The branch moved while the merge was being prepared; run the proof again: ${unproven.map((g) => g.ref).join(", ")}.`, {
      goalIds: unproven.map((g) => g.id),
    });
  }

  const attemptId = randomUUID();
  await ctx.mutate(
    (d) => {
      const t = findTask(d, taskId);
      if (t.state !== "working") throw new LeadRefusal("TASK_NOT_ACTIVE", "The task is not running.");
      notBusy(t);
      if (goalFingerprint(d, t) !== fingerprint) {
        throw new LeadRefusal("GOALS_OPEN", "The goals changed while the merge was being prepared. Check them and try again.");
      }
      if (openNeedsYou(d, (n) => isGitSettingsCard(n) && n.taskId === taskId && n.id !== answers)) {
        throw new LeadRefusal("GIT_SETTINGS_CHANGED", GIT_SETTINGS_REFUSAL);
      }
      const at = ctx.now();
      t.busy = { op: "integrate", attemptId, since: at };
      t.integration = { base, workerId, branch, state: "running", attemptId, expectedBaseSha, branchSha, startedAt: at };
      if (answers) resolveNeedsYou(d, at, (n) => n.id === answers);
    },
    { durable: true },
  );
  return { status: "claimed", attemptId };
}

/** The Done card's merge: the same claim and merge as the Lead's integrate, run as the user. */
export async function integrateForUser(ctx: LeadCtx, taskId: string, workerId: string): Promise<Result> {
  const claimed = await claimIntegrate(ctx, taskId, workerId);
  if (claimed.status === "base_moved") return { status: "base_moved" };
  background(ctx, executeIntegrate(ctx, taskId, claimed.attemptId), "lead:integrate");
  return { status: "started" };
}

export async function integrate(ctx: LeadCtx, actor: Actor, input: { taskId: string; workerId: string }): Promise<Result> {
  if (actor !== "lead") throw new LeadRefusal("NOT_THE_LEAD", "Only the lead merges tasks.");
  const claimed = await claimIntegrate(ctx, input.taskId, input.workerId);
  if (claimed.status === "base_moved") return { status: "base_moved" };
  background(ctx, executeIntegrate(ctx, input.taskId, claimed.attemptId), "lead:integrate");
  return { status: "started" };
}

async function executeIntegrate(ctx: LeadCtx, taskId: string, attemptId: string): Promise<void> {
  const began = Date.now();
  const rec = ctx.read().tasks.find((t) => t.id === taskId)?.integration;
  if (!rec?.branch || !rec.expectedBaseSha || !rec.branchSha) return;
  const { base, branch, expectedBaseSha, branchSha } = rec;

  let result: IntegrateResult;
  try {
    result = await ctx.proof.withProjectLock(() =>
      integrateBranch(ctx.git, { repoPath: ctx.projectPath, base, branch, expectedBaseSha, branchSha }, ctx.sleep ? { sleep: ctx.sleep } : {}),
    );
  } catch (err) {
    ctx.deps.reportError(err, "lead:integrateBranch");
    result = { ok: false, code: "INTEGRATE_FAILED", detail: "internal" };
  }
  log.info(
    {
      taskId,
      attemptId,
      expectedBaseSha,
      branchSha,
      result: result.ok ? "ok" : result.code,
      ...(result.ok ? { mergedSha: result.mergedSha } : { partial: result.partial === true }),
      ms: Date.now() - began,
    },
    "lead_integrate_phase",
  );

  const task = ctx.read().tasks.find((t) => t.id === taskId);
  const movedBy =
    task && !result.ok && (result.code === "BASE_MOVED" || result.code === "NOT_FAST_FORWARD") && !result.partial
      ? await movedByAnotherTask(ctx, task, base)
      : undefined;

  const finalCheckAttempt = randomUUID();
  const outcome = await ctx.mutate(
    (d) => {
      const t = d.tasks.find((x) => x.id === taskId);
      if (!t) return { kind: "gone" as const };
      const at = ctx.now();
      const mine = t.busy?.attemptId === attemptId;
      if (!mine || t.state !== "working" || t.closedAt !== undefined) {
        if (result.ok) hist(t, at, "integrated", `Merged into ${base} at ${short(result.mergedSha)} after the task changed.`);
        if (t.integration?.attemptId === attemptId && t.integration.state === "running") {
          t.integration = { ...t.integration, state: "failed", refusedCode: "TASK_CHANGED", at };
        }
        if (mine) delete t.busy;
        return { kind: "changed" as const, merged: result.ok };
      }
      const integration = t.integration;
      if (!integration) return { kind: "gone" as const };
      if (result.ok) {
        t.integration = {
          ...integration,
          state: "merged",
          mergedSha: result.mergedSha,
          mode: result.mode,
          preMergeBaseSha: expectedBaseSha,
          at,
          finalCheck: "running",
        };
        t.busy = { op: "final_check", attemptId: finalCheckAttempt, since: at };
        resolveNeedsYou(d, at, (n) => n.taskId === t.id && ((n.kind === "base_blocked" && !isGitSettingsCard(n)) || n.kind === "final_check_blocked"));
        hist(t, at, "integrated", `Merged into ${base} at ${short(result.mergedSha)}.`);
        return { kind: "merged" as const, taskId: t.id, title: t.title, sha: result.mergedSha };
      }
      if (movedBy) {
        t.integration = { ...integration, state: "pending" };
        delete t.busy;
        return { kind: "moved" as const, taskId: t.id, title: t.title, other: movedBy.title };
      }
      const reason = result.reason === "busy" ? "busy" : result.code;
      t.integration = {
        ...integration,
        state: result.code === "INTEGRATE_FAILED" ? "failed" : "refused",
        refusedCode: reason,
        ...(result.partial ? { partial: true } : {}),
        at,
      };
      resolveNeedsYou(d, at, (n) => n.kind === "base_blocked" && n.taskId === t.id && !isGitSettingsCard(n));
      raiseNeedsYou(d, at, {
        taskId: t.id,
        kind: "base_blocked",
        detail: {
          reason,
          ...(result.partial ? { partial: true } : {}),
          ...(result.code === "BASE_CHECKED_OUT_ELSEWHERE" ? { path: result.detail.slice(0, 500) } : {}),
        },
      });
      hist(t, at, "integrate_refused", `Merge refused: ${reason}`);
      delete t.busy;
      return {
        kind: "refused" as const,
        taskId: t.id,
        title: t.title,
        text: (BLOCKED_TEXT[reason] ?? BLOCKED_TEXT.INTEGRATE_FAILED!)(base, result.detail),
      };
    },
    { durable: true },
  );

  switch (outcome.kind) {
    case "merged":
      ctx.notice({ kind: "integrated", taskId, sha: outcome.sha });
      ctx.event("integrate_ok", { t: outcome.title, base, shortSha: short(outcome.sha) }, [outcome.taskId]);
      background(ctx, runFinalCheckFor(ctx, taskId, finalCheckAttempt), "lead:finalCheck");
      break;
    case "moved":
      ctx.event("base_moved", { t: outcome.title, base, other: outcome.other }, [outcome.taskId]);
      break;
    case "refused":
      ctx.event("integrate_refused", { t: outcome.title, reason: outcome.text }, [outcome.taskId]);
      break;
    case "changed":
      log.info({ taskId, attemptId, merged: outcome.merged }, "lead_integrate_after_change");
      break;
    case "gone":
      break;
  }
}

// ---------------------------------------------------------------------------
// The final check
// ---------------------------------------------------------------------------

interface CheckPlan {
  base: string;
  mergedSha: string;
  preMergeBaseSha: string;
  commands: { command: string; shell: ProofShell }[];
}

function planFinalCheck(state: LeadStoreState, task: LeadTask): CheckPlan | undefined {
  const rec = task.integration;
  if (!rec?.mergedSha || !rec.preMergeBaseSha) return undefined;
  const integrated = state.workers.find((w) => w.sessionId === rec.workerId);
  const fallback = proofShellFor(integrated?.tool ?? "");
  const commands: CheckPlan["commands"] = [];
  for (const goal of task.goals) {
    if (goal.state === "dropped" || goal.proof.kind !== "commands") continue;
    for (const wanted of goal.proof.commands) {
      const entry = task.allowedCommands.find((a) => commandsEqual(a.command, wanted));
      if (!entry || commands.some((c) => commandsEqual(c.command, entry.command))) continue;
      const row = state.evidence
        .filter((e) => e.taskId === task.id && e.kind === "proof" && e.exitCode === 0 && commandsEqual(e.command, entry.command))
        .sort((a, b) => b.finishedAt - a.finishedAt)[0];
      commands.push({ command: entry.command, shell: row?.shell ?? fallback });
    }
  }
  return { base: rec.base, mergedSha: rec.mergedSha, preMergeBaseSha: rec.preMergeBaseSha, commands };
}

async function runFinalCheckFor(ctx: LeadCtx, taskId: string, attemptId: string): Promise<void> {
  const began = Date.now();
  const task = ctx.read().tasks.find((t) => t.id === taskId);
  const plan = task ? planFinalCheck(ctx.read(), task) : undefined;
  if (!task || !plan) {
    await ctx.mutate((d) => {
      const t = d.tasks.find((x) => x.id === taskId);
      if (t?.busy?.attemptId === attemptId) delete t.busy;
    });
    return;
  }

  let rows: LeadEvidence[] = [];
  let blocked: string | undefined;
  try {
    rows = await runFinalCheck(
      ctx.proof,
      { taskId, base: plan.base, sha: plan.mergedSha },
      { commands: plan.commands, preMergeBaseSha: plan.preMergeBaseSha },
    );
  } catch (err) {
    if (err instanceof FinalCheckBlocked) blocked = err.reason;
    else {
      ctx.deps.reportError(err, "lead:runFinalCheck");
      blocked = FINAL_CHECK_BLOCKED_GENERIC;
    }
  }
  log.info({ taskId, attemptId, rows: rows.length, blocked: blocked !== undefined, exitCodes: rows.map((r) => r.exitCode), ms: Date.now() - began }, "lead_final_check");

  const outcome = await ctx.mutate(
    (d) => {
      const t = d.tasks.find((x) => x.id === taskId);
      for (const e of rows) ring.evidence(d, e);
      if (!t || t.busy?.attemptId !== attemptId || !t.integration) return { kind: "dropped" as const };
      const at = ctx.now();
      delete t.busy;
      if (blocked !== undefined) {
        t.integration = { ...t.integration, finalCheck: "blocked" };
        raiseNeedsYou(d, at, { taskId: t.id, kind: "final_check_blocked", detail: { reason: blocked.slice(0, 200) } });
        hist(t, at, "final_check_blocked", "The final check could not be set up.");
        return { kind: "blocked" as const, title: t.title, reason: blocked };
      }
      t.finalCheck = rows.map((e) => ({ evidenceId: e.id }));
      hist(t, at, "final_check", rows.length === 0 ? "Final check: nothing to run." : `Final check ran ${rows.length} command${rows.length === 1 ? "" : "s"}.`);
      const passed = rows.every((e) => e.exitCode === 0);
      if (!passed) {
        t.integration = { ...t.integration, finalCheck: "failed" };
        if (!openNeedsYou(d, (n) => n.kind === "base_blocked" && n.taskId === t.id && n.detail?.reason === "final_check_failed")) {
          raiseNeedsYou(d, at, { taskId: t.id, kind: "base_blocked", detail: { reason: "final_check_failed" } });
        }
        return { kind: "failed" as const, title: t.title };
      }
      t.integration = { ...t.integration, finalCheck: "passed" };
      resolveNeedsYou(d, at, (n) => n.taskId === t.id && n.kind === "base_blocked" && n.detail?.reason === "final_check_failed");
      const line = `merge commit ${short(plan.mergedSha)} on ${plan.base}`;
      const merge = t.goals.find((g) => g.proof.kind === "merge" && g.state !== "dropped");
      if (merge) {
        merge.state = "done";
        merge.doneAt = at;
        merge.proofLine = line;
        hist(t, at, "goal_done", `Goal done: ${merge.title}`, merge.id);
      }
      const live = t.goals.filter((g) => g.state !== "dropped");
      if (live.length === 0 || live.every((g) => g.state === "done")) {
        t.state = "done";
        t.finishedAt = at;
        t.doneSummary = line;
        hist(t, at, "task_done", "Task done.");
        const landing = settleLanding(d, t.base?.landingId, at);
        // A merge after done already had its backlog turn when the task first finished.
        const replan = t.mergeAfterDone ? false : onTaskFinishedForBacklog(d, t, at);
        return {
          kind: "done" as const,
          title: t.title,
          replan,
          landingId: t.base?.landingId,
          ...(landing.ready !== undefined ? { landingReady: landing.ready } : {}),
        };
      }
      return { kind: "passed" as const, title: t.title };
    },
    { durable: true },
  );

  if (outcome.kind === "blocked") {
    ctx.event("final_check_blocked", { t: outcome.title, reason: outcome.reason }, [taskId]);
    return;
  }
  if (outcome.kind === "dropped") return;
  for (const row of rows) {
    ctx.event(
      "final_check",
      {
        base: plan.base,
        shortSha: short(plan.mergedSha),
        command: row.command,
        code: row.exitCode === null ? "timeout" : String(row.exitCode),
        evidence: row.id,
      },
      [taskId],
    );
  }
  if (outcome.kind === "done") {
    const doneLine = LEAD_EVENT.task_done({ t: outcome.title });
    ctx.eventLine(outcome.replan ? `${doneLine}${TASK_DONE_REPLAN_TAIL}` : doneLine, [taskId]);
    if (outcome.landingReady !== undefined) {
      ctx.event("landing_ready", { branch: outcome.landingReady }, [taskId]);
    }
    await assignSlots(ctx);
    if (outcome.landingId !== undefined) {
      await noteLandingRemote(ctx, outcome.landingId).catch((err) => ctx.deps.reportError(err, "lead:noteLandingRemote"));
    }
  }
}

/** Claims a merged task's final check and starts it; false when the task is not in a state to run one. */
export async function startFinalCheck(ctx: LeadCtx, taskId: string, answers?: string): Promise<boolean> {
  const attemptId = randomUUID();
  const claimed = await ctx.mutate(
    (d) => {
      const t = d.tasks.find((x) => x.id === taskId && x.closedAt === undefined);
      if (!t || t.integration?.state !== "merged" || isFinished(t)) return false;
      notBusy(t);
      const at = ctx.now();
      t.busy = { op: "final_check", attemptId, since: at };
      t.integration = { ...t.integration, finalCheck: "running" };
      if (answers) resolveNeedsYou(d, at, (n) => n.id === answers);
      return true;
    },
    { durable: true },
  );
  if (claimed) background(ctx, runFinalCheckFor(ctx, taskId, attemptId), "lead:finalCheck");
  return claimed;
}

// ---------------------------------------------------------------------------
// The user's Retry on a blocked merge or final check
// ---------------------------------------------------------------------------

export async function retryBlockedIntegration(ctx: LeadCtx, ny: LeadNeedsYou): Promise<Result> {
  const task = ny.taskId ? ctx.read().tasks.find((t) => t.id === ny.taskId && t.closedAt === undefined) : undefined;
  if (!task) throw new LeadRefusal("UNKNOWN_TASK", "That task is gone.");
  const resolve = () => ctx.mutate((d) => resolveNeedsYou(d, ctx.now(), (n) => n.id === ny.id));

  if (ny.kind === "final_check_blocked") {
    notBusy(task);
    if (!(await startFinalCheck(ctx, task.id, ny.id))) {
      throw new LeadRefusal("INVALID_ARGUMENT", "There is no merge to check.");
    }
    return { status: "started" };
  }

  const reason = ny.detail?.reason;
  if (reason === "final_check_failed") {
    throw new LeadRefusal("INVALID_ARGUMENT", "There is nothing to retry; the lead fixes it forward.");
  }
  notBusy(task);
  if (reason === "git_settings_changed") {
    // The user's answer is the gate: nothing is running, and the next proof
    // run takes its own before-hash as the new baseline.
    await resolve();
    return {};
  }
  const workerId = task.integration?.workerId;
  if (!workerId) throw new LeadRefusal("INVALID_ARGUMENT", "There is no merge to retry.");
  const claimed = await claimIntegrate(ctx, task.id, workerId, ny.id);
  if (claimed.status === "base_moved") return { status: "base_moved" };
  background(ctx, executeIntegrate(ctx, task.id, claimed.attemptId), "lead:integrate");
  return { status: "started" };
}

// ---------------------------------------------------------------------------
// Restart recovery (step 2 of the start-up pass)
// ---------------------------------------------------------------------------

export interface RecoveredOperations {
  /** Titles of what a restart cut off, for the one `restarted` event. */
  interrupted: string[];
  /** Merged tasks whose final check must run again; claimed once start-up has cleared stale claims. */
  finalChecks: string[];
}

export async function recoverOperations(ctx: LeadCtx): Promise<RecoveredOperations> {
  const interrupted: string[] = [];
  const finalChecks: string[] = [];
  const open = ctx.read().tasks.filter((t) => t.closedAt === undefined);

  const landed = new Map<string, "ff_in_folder" | "fetch_ref" | null>();
  for (const t of open) {
    const rec = t.integration;
    if (rec?.state !== "running") continue;
    const tip = await revParse(ctx.git, ctx.projectPath, `refs/heads/${rec.base}`);
    const merged = tip !== null && rec.branchSha !== undefined && (await isAncestor(ctx.git, ctx.projectPath, rec.branchSha, tip));
    landed.set(t.id, merged ? ((await baseCheckedOutInFolder(ctx, rec.base)) ? "ff_in_folder" : "fetch_ref") : null);
  }

  const events = await ctx.mutate(
    (d) => {
      const lines: (() => void)[] = [];
      const at = ctx.now();
      for (const t of d.tasks) {
        if (t.closedAt !== undefined) continue;
        const rec = t.integration;
        if (rec?.state === "running" && landed.has(t.id)) {
          const mode = landed.get(t.id);
          if (mode && rec.branchSha && !isFinished(t)) {
            t.integration = {
              ...rec,
              state: "merged",
              mergedSha: rec.branchSha,
              mode,
              ...(rec.expectedBaseSha ? { preMergeBaseSha: rec.expectedBaseSha } : {}),
              at,
              finalCheck: "running",
            };
            hist(t, at, "integrated", `Merged into ${rec.base} at ${short(rec.branchSha)}.`);
            finalChecks.push(t.id);
            const sha = rec.branchSha;
            const { title } = t;
            lines.push(() => {
              ctx.notice({ kind: "integrated", taskId: t.id, sha });
              ctx.event("integrate_ok", { t: title, base: rec.base, shortSha: short(sha) }, [t.id]);
            });
          } else if (isFinished(t)) {
            t.integration = { ...rec, state: "refused", refusedCode: "INTERRUPTED", at };
          } else {
            t.integration = { ...rec, state: "refused", refusedCode: "INTERRUPTED", at };
            resolveNeedsYou(d, at, (n) => n.kind === "base_blocked" && n.taskId === t.id && !isGitSettingsCard(n));
            raiseNeedsYou(d, at, { taskId: t.id, kind: "base_blocked", detail: { reason: "INTERRUPTED" } });
            hist(t, at, "integrate_interrupted", "The merge was cut off by a restart.");
            interrupted.push(t.title);
            const { title } = t;
            lines.push(() => ctx.event("integrate_interrupted", { t: title }, [t.id]));
          }
        } else if (rec?.state === "merged" && (rec.finalCheck === undefined || rec.finalCheck === "running") && !isFinished(t)) {
          finalChecks.push(t.id);
        }
        for (const g of t.goals) {
          if (!g.proofRun) continue;
          delete g.proofRun;
          hist(t, at, "proof_interrupted", `The proof run was cut off by a restart: ${g.title}`, g.id);
          interrupted.push(g.title);
          const title = g.title;
          lines.push(() => ctx.event("proof_interrupted", { g: title }, [t.id]));
        }
      }
      return lines;
    },
    { durable: true },
  );
  for (const emit of events) emit();
  return { interrupted, finalChecks };
}
