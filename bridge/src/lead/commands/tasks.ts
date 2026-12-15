// Task, goal and chat commands. Every command takes the actor; only "user" may
// record the owner's text, and the writers of it live in user-text.ts, whose
// call sites authorization-feed.test.ts scans.

import { randomUUID } from "node:crypto";
import { LS_REMOTE_TIMEOUT_MS, runGitRemote } from "../../git-branches";
import { logger } from "../../logger";
import { checkCitation, normalizeForCitation } from "../../safety/evidence";
import {
  COURSE_LEVER_TEXT,
  DONE_AUTO_CLOSE_MS,
  LeadRefusal,
  MAX_GOALS_PER_TASK,
  MAX_TASK_DEPS,
  NOW_TEXT_MAX,
  isReportOnly,
  isUnmergedDone,
  TITLE_MAX,
  authorizes,
  citesTask,
  shortTitle,
  taskBaseBranch,
  uncite,
  type ClosePreview,
  type CourseLever,
  type HistoryEvent,
  type LeadApproval,
  type LeadGoal,
  type LeadNeedsYou,
  REPLAN_WAIT_MS,
  type LeadStoreState,
  type LeadTask,
  type LeadTaskBase,
  type LeadWorker,
  type LeadWorkerMode,
  type ProofSpec,
  type UserMessage,
} from "../contracts";
import { draftDigest } from "../draft-digest";
import { isAncestor } from "../git-integrate";
import { firstUnfinishedDep, isOpenItem, itemReady, keepGoingCandidates, keepGoingWaits, openBacklogItems, positionOf } from "../backlog-order";
import { liveDecisionsFor, projectDecisions, unusedDecisions, workersToSync } from "../decisions";
import { leadBranchStem, taskSlug } from "../branch-names";
import { commandsEqual, isSingleLineCommand } from "../command-match";
import { ring } from "../store";
import { workerModeFor } from "../worker-mode";
import { proofLine as joinProofLine } from "../proof-runner";
import { LEAD_EVENT, renderGoalAdded, renderGoalReplaced, renderLeadUser, TASK_DONE_REPLAN_TAIL } from "../templates";
import { buildLeadTaskDetail } from "../wire";
import type { LeadCtx } from "../service";
import { renderOkText, keepGoingPicks, onTaskFinishedForBacklog } from "./backlog";
import {
  adoptDecisions,
  followMessageDecisions,
  releaseTaskDecisions,
  syncWorkerDecisions,
} from "./decisions";
import { resolveLeadQuestionsFor } from "./ask-user";
import { cutLanding, dropEmptyProposedLanding, failPublish, finishPublish, landingMembers, proposeLanding, settleLanding } from "./landings";
import { checkGoal, integrateForUser, refreshFreshness } from "./proof";
import { withdrawStoppedWorkerQuestions } from "./questions";
import { sendToTaskWorker, sendToTaskWorkers, setTriage } from "./triage";
import { recordPlanOk, recordUserText } from "./user-text";

export type Actor = "lead" | "user";
export type Result = Record<string, unknown>;

const log = logger.child({ component: "lead" });
const CLOSE_HELD_CODE = "WORKTREE_DELETE_HELD";

/** Messages bound to one task that the user may add before it is "full". */
const MAX_BOUND_MESSAGES = 50;

// ---------------------------------------------------------------------------
// Shared helpers
// ---------------------------------------------------------------------------

export function requireUser(actor: Actor, what: string): void {
  if (actor !== "user") throw new LeadRefusal("NOT_THE_LEAD", `Only the user can ${what}.`);
}

export const isFinished = (t: Pick<LeadTask, "state">): boolean => t.state === "done" || t.state === "cancelled";

export function findTask(state: LeadStoreState, taskId: string): LeadTask {
  const t = state.tasks.find((x) => x.id === taskId);
  if (t?.closedAt !== undefined) {
    throw new LeadRefusal(
      "UNKNOWN_TASK",
      `Task "${t.title}" is closed. Its unmerged branch is kept; a closed task cannot take new goals.`,
    );
  }
  if (!t) throw new LeadRefusal("UNKNOWN_TASK", `There is no task ${taskId}. Call get_state to see the current ids.`);
  return t;
}

export function findGoal(state: LeadStoreState, goalId: string): { task: LeadTask; goal: LeadGoal } {
  for (const task of state.tasks) {
    if (task.closedAt !== undefined) continue;
    const goal = task.goals.find((g) => g.id === goalId);
    if (goal) return { task, goal };
  }
  throw new LeadRefusal("UNKNOWN_GOAL", `There is no goal ${goalId}. Call get_state to see the current ids.`);
}

export function notBusy(task: LeadTask): void {
  if (task.busy) throw new LeadRefusal("TASK_BUSY", "Antgrid is still working on this task. Try again shortly.");
}

export function unfinished(task: LeadTask): void {
  if (isFinished(task)) throw new LeadRefusal("TASK_FINISHED", "This task is finished.");
}

/** The refusal for a goal added to a finished task; a done one still takes a merge goal, so the text says so. */
function unfinishedForGoal(task: LeadTask): void {
  if (task.state === "done") {
    throw new LeadRefusal(
      "TASK_FINISHED",
      `Task "${task.title}" is done. Only a merge goal can be added to it, while its work is not merged; anything else is a new task.`,
    );
  }
  if (task.state === "cancelled") throw new LeadRefusal("TASK_FINISHED", "This task was cancelled.");
}

/** The task's one agent that is running with its own copy, or undefined when
 *  there is none or several: the bridge never guesses which of two takes a goal. */
function soleLiveWorker(d: LeadStoreState, taskId: string): LeadWorker | undefined {
  const live = d.workers.filter(
    (w) => w.taskId === taskId && !w.gone && w.wantRunning && w.branch !== null && w.checkoutKind === "managed-worktree",
  );
  return live.length === 1 ? live[0] : undefined;
}

const MAX_GOALS_PER_WORKER = 10;

/** Gives a goal added after Start to the task's one agent, so run_proof can run
 *  it in that agent's copy. Grants nothing: proof commands still come only from
 *  the task's allowed commands. */
function attachToSoleWorker(d: LeadStoreState, task: LeadTask, goal: LeadGoal): string | null {
  if (task.state !== "working") return null;
  const w = soleLiveWorker(d, task.id);
  if (!w || w.goalIds.length >= MAX_GOALS_PER_WORKER) return null;
  w.goalIds.push(goal.id);
  goal.state = "active";
  return w.sessionId;
}

export function hist(task: LeadTask, at: number, kind: HistoryEvent["kind"], text: string, goalId?: string): void {
  ring.history(task, { id: randomUUID(), at, kind, text: text.slice(0, 200), ...(goalId ? { goalId } : {}) });
}

export function raiseNeedsYou(
  state: LeadStoreState,
  at: number,
  n: Omit<LeadNeedsYou, "id" | "since" | "resolvedAt">,
): LeadNeedsYou {
  const row: LeadNeedsYou = { id: randomUUID(), since: at, ...n };
  ring.needsYou(state, row);
  return row;
}

export function openApproval(state: LeadStoreState, a: LeadApproval, at: number): void {
  ring.approval(state, a);
  raiseNeedsYou(state, at, {
    taskId: a.taskId,
    ...(a.goalId ? { goalId: a.goalId } : {}),
    kind: "approval",
    approvalId: a.id,
    ...(a.workerId ? { workerId: a.workerId } : {}),
  });
}

export function resolveNeedsYou(state: LeadStoreState, at: number, pred: (n: LeadNeedsYou) => boolean): void {
  for (const n of state.needsYou) if (n.resolvedAt === undefined && pred(n)) n.resolvedAt = at;
}

export function openNeedsYou(state: LeadStoreState, pred: (n: LeadNeedsYou) => boolean): LeadNeedsYou | undefined {
  return state.needsYou.find((n) => n.resolvedAt === undefined && pred(n));
}

export function withdrawApprovals(state: LeadStoreState, at: number, pred: (a: LeadApproval) => boolean): string[] {
  const ids: string[] = [];
  for (const a of state.approvals) {
    if (a.state !== "open" || !pred(a)) continue;
    a.state = "withdrawn";
    a.answeredAt = at;
    ids.push(a.id);
    resolveNeedsYou(state, at, (n) => n.approvalId === a.id);
  }
  return ids;
}

export function quoteIn(quote: string, text: string): boolean {
  const q = normalizeForCitation(quote);
  return q.length >= 3 && normalizeForCitation(text).includes(q);
}

export async function gitOut(ctx: LeadCtx, cwd: string, args: string[]): Promise<string | null> {
  const r = await ctx.git(cwd, args);
  return r.exitCode === 0 ? r.stdout.trim() : null;
}

/** Local branch names, most recently committed first; null when git fails. */
async function localBranches(ctx: LeadCtx): Promise<string[] | null> {
  // %(refname), not :short, so a tag with the same name cannot make a name ambiguous.
  const out = await gitOut(ctx, ctx.projectPath, ["for-each-ref", "--sort=-committerdate", "--format=%(refname)", "refs/heads"]);
  if (out === null) return null;
  return out
    .split("\n")
    .map((l) => l.trim())
    .filter((l) => l.startsWith("refs/heads/"))
    .map((l) => l.slice("refs/heads/".length));
}

/** Exact and case-sensitive: refs are case-insensitive on Windows, so show-ref would accept "Main". */
async function localBranchExists(ctx: LeadCtx, name: string): Promise<boolean> {
  return ((await localBranches(ctx)) ?? []).includes(name);
}

// The base becomes a bare git argument (rev-list base..branch, merge-base), so
// this guards against option injection. Never remove it as redundant.
const BRANCH_NAME_OK = /^[^-\s][^\s]{0,199}$/;
const branchNameOk = (name: string): boolean => BRANCH_NAME_OK.test(name) && !name.includes("..") && name !== "HEAD";

async function isLeadBranch(ctx: LeadCtx, state: LeadStoreState, name: string, stem?: string): Promise<boolean> {
  if (state.workers.some((w) => w.branch === name)) return true;
  const s = stem ?? (await leadBranchStem(ctx.git, ctx.projectPath));
  return name.startsWith(`${s}/`);
}

const isWordChar = (c: string | undefined): boolean => c !== undefined && /[\p{L}\p{N}]/u.test(c);

/** A case-insensitive token match on the raw quote: "merge into main." names main, "domain" and "main-old" do not. */
function namesBranch(quote: string, branch: string): boolean {
  const q = quote.toLowerCase();
  const b = branch.toLowerCase();
  let from = 0;
  for (;;) {
    const i = q.indexOf(b, from);
    if (i < 0) return false;
    const before = i === 0 ? undefined : q[i - 1];
    const after = q[i + b.length];
    const startOk = before === undefined || !(isWordChar(before) || before === "_" || before === "/" || before === "-" || before === ".");
    const endOk =
      after === undefined ||
      !(isWordChar(after) || after === "_" || after === "/" || after === "-" || (after === "." && isWordChar(q[i + b.length + 1])));
    if (startOk && endOk) return true;
    from = i + 1;
  }
}

/** development when it exists, else the branch the project folder is on. */
async function defaultBase(ctx: LeadCtx): Promise<string | null> {
  if (await localBranchExists(ctx, "development")) return "development";
  const head = await gitOut(ctx, ctx.projectPath, ["symbolic-ref", "--short", "HEAD"]);
  return head !== null && branchNameOk(head) ? head : null;
}

const BASE_REQUIRED_TEXT = "This task merges, so it needs a branch to merge into. The user can pick one on the draft card.";
const AGENT_BRANCH_TEXT = "That branch belongs to an agent. Pick the branch the work should land on.";

/** The text of a hint is recorded through here so `commands/approvals.ts` never holds the writer itself. */
export function recordHintForUser(
  actor: Actor,
  draft: LeadStoreState,
  at: number,
  text: string,
  taskId: string,
): UserMessage {
  requireUser(actor, "send a hint");
  const id = recordUserText(draft, at, text, "hint", taskId, "explicit");
  return draft.userMessages.find((x) => x.id === id) ?? { id, at, text, via: "hint", taskId, binding: "explicit" };
}

function goalList(task: LeadTask): string {
  return task.goals
    .filter((g) => g.state !== "dropped")
    .map((g, i) => `${i + 1}. ${g.title}`)
    .join("; ");
}

function checkProof(task: Pick<LeadTask, "allowedCommands">, proof: ProofSpec): void {
  if (proof.kind !== "commands") return;
  for (const c of proof.commands) {
    if (!task.allowedCommands.some((a) => commandsEqual(a.command, c))) {
      throw new LeadRefusal("INVALID_ARGUMENT", "Every proof command must be one of the task's allowed commands.");
    }
  }
}

function singleLine(command: string): void {
  if (!isSingleLineCommand(command)) {
    throw new LeadRefusal("COMMAND_NOT_SINGLE_LINE", "A command must be one single line with no line breaks.");
  }
}

export function messageById(state: LeadStoreState, id: string): UserMessage {
  const m = state.userMessages.find((x) => x.id === id);
  if (!m) throw new LeadRefusal("UNKNOWN_MESSAGE", `There is no message ${id}. Call get_state to see the unbound messages.`);
  return m;
}

function nextOrder(state: LeadStoreState): number {
  return state.tasks.reduce((m, t) => Math.max(m, t.order), -1) + 1;
}

// ---------------------------------------------------------------------------
// Slot assignment
// ---------------------------------------------------------------------------

/** Open cards that stop a task's agents until the user answers. A question the
 *  Lead still holds is not one: the user has not been asked yet. */
const BLOCKING_NEEDS_YOU: ReadonlySet<LeadNeedsYou["kind"]> = new Set([
  "approval",
  "worker_question",
  "worker_failed",
  "stuck",
  "runaway",
  "base_blocked",
  "final_check_blocked",
  "worker_exited",
]);

function holdsSlot(d: LeadStoreState, t: LeadTask): boolean {
  if (t.state !== "working" || t.hold) return false;
  return !d.needsYou.some(
    (n) =>
      n.resolvedAt === undefined &&
      n.taskId === t.id &&
      BLOCKING_NEEDS_YOU.has(n.kind) &&
      !(n.kind === "worker_question" && n.waitsOn === "lead"),
  );
}

/** Only a finished dependency unblocks: one that was cancelled, dropped or deleted keeps the task waiting for the Lead or the user. */
function depBlocked(d: Pick<LeadStoreState, "tasks">, t: Pick<LeadTask, "afterTaskIds">): boolean {
  return t.afterTaskIds.some((id) => d.tasks.find((x) => x.id === id)?.state !== "done");
}

export function appendChange(
  t: LeadTask,
  at: number,
  actor: "user_panel" | "user_chat" | "lead" | "bridge",
  kind: NonNullable<LeadTask["backlog"]>["changes"][number]["kind"],
  detail: string,
  extra: { userMessageId?: string; reason?: string } = {},
): void {
  if (!t.backlog) return;
  t.backlog.changes.push({ id: randomUUID(), at, actor, kind, detail: detail.slice(0, 120), ...extra });
  if (t.backlog.changes.length > 30) t.backlog.changes.splice(0, t.backlog.changes.length - 30);
}

/** One writer of "this task begins": slot assignment, the owner's Start and keep going all end here. */
function beginTask(
  d: LeadStoreState,
  t: LeadTask,
  at: number,
  by: { kind: "user" | "keep_going" | "message"; userMessageId?: string },
  base: string | undefined,
): void {
  t.state = "queued";
  if (base) t.integration = { base, state: "pending" };
  if (t.backlog) {
    t.backlog.startedBy = { kind: by.kind, ...(by.userMessageId ? { userMessageId: by.userMessageId } : {}), at };
    appendChange(t, at, by.kind === "keep_going" ? "bridge" : "user_chat", "started", by.kind === "keep_going" ? "Started by keep going" : "Started", by.userMessageId ? { userMessageId: by.userMessageId } : {});
  }
  settleLanding(d, t.base?.landingId, at);
}

function pickId(p: unknown): string | undefined {
  if (typeof p === "string") return p;
  const o = p as { taskId?: unknown; id?: unknown } | null;
  const id = o?.taskId ?? o?.id;
  return typeof id === "string" ? id : undefined;
}

function keepGoingStillAllows(ctx: LeadCtx, d: LeadStoreState, t: LeadTask, at: number): boolean {
  if (!d.backlog.keepGoing || d.lead?.status !== "running" || !ctx.leadAvailable()) return false;
  const pending = d.backlog.replanPending;
  if (pending && pending.since + REPLAN_WAIT_MS > at) return false;
  return keepGoingCandidates(d).some((x) => x.id === t.id);
}

/** Runs after every state change that can free or take a slot. Lowering the
 *  limit never stops anything; it only blocks starts. A task that is paused,
 *  held or waiting on a card gives its slot up, and resuming or answering never
 *  waits for one, so more tasks can briefly run than the limit. */
export async function assignSlots(ctx: LeadCtx): Promise<void> {
  // Git and the keep-going choice stay outside the store lock. Only as many
  // picks as there are free slots are prepared, so keep going never cuts a
  // branch for an item that will not start now.
  const free = (() => {
    const s = ctx.read();
    return (s.lead?.concurrency ?? 1) - s.tasks.filter((t) => holdsSlot(s, t)).length - s.tasks.filter((t) => t.state === "queued" && !depBlocked(s, t)).length;
  })();
  const picked = free <= 0
    ? []
    : ((await keepGoingPicks(ctx)) as readonly unknown[]).map(pickId).filter((x): x is string => x !== undefined).slice(0, free);
  const pickBases = new Map<string, string | null>();
  if (picked.length > 0) {
    const fallback = await defaultBase(ctx).catch(() => null);
    for (const id of picked) {
      const t = ctx.read().tasks.find((x) => x.id === id);
      if (!t) continue;
      const landing = t.base?.landingId ? ctx.read().landings.find((l) => l.id === t.base!.landingId) : undefined;
      if (landing && (landing.state === "proposed" || landing.state === "cutting")) {
        try {
          await cutLanding(ctx, landing.id);
        } catch (err) {
          log.warn({ taskId: id, code: (err as { code?: string }).code }, "lead_keep_going_cut_failed");
          continue;
        }
      }
      const b = t.base?.branch ?? fallback;
      pickBases.set(id, b && (await localBranchExists(ctx, b)) ? b : null);
    }
  }

  const out = await ctx.mutate((d) => {
    const at = ctx.now();
    const concurrency = d.lead?.concurrency ?? 1;
    const open = d.lead !== null && d.lead.status !== "closed";
    const used = () => d.tasks.filter((t) => holdsSlot(d, t)).length;
    const started: { id: string; title: string; goals: string; base: string; newBranch: string; agents: number }[] = [];
    const promoted: { id: string; title: string }[] = [];
    const orphaned: { id: string; title: string; dep: string }[] = [];

    if (open) {
      const waiting = () => d.tasks.filter((t) => t.state === "queued" && !depBlocked(d, t)).length;
      for (const id of picked) {
        if (concurrency - used() - waiting() <= 0) break;
        const t = d.tasks.find((x) => x.id === id);
        const base = pickBases.get(id);
        if (!t || t.state !== "draft" || base === undefined) continue;
        if (base === null && !isReportOnly(t)) continue;
        // The picks were made before git was awaited; the user or the Lead may have changed what keep going may start since.
        if (!keepGoingStillAllows(ctx, d, t, at)) continue;
        beginTask(d, t, at, { kind: "keep_going" }, base ?? undefined);
        promoted.push({ id: t.id, title: t.title });
      }
    }

    for (const t of [...d.tasks].filter((x) => x.state === "queued").sort((a, b) => a.order - b.order)) {
      const blocked = depBlocked(d, t);
      if (!blocked && open && used() < concurrency) {
        t.state = "working";
        t.startedAt = at;
        delete t.now;
        ctx.idleTold.delete(t.id);
        hist(t, at, "task_started", "Task started.");
        const landing = t.base?.landingId ? d.landings.find((l) => l.id === t.base!.landingId) : undefined;
        started.push({
          id: t.id,
          title: t.title,
          goals: goalList(t),
          base: taskBaseBranch(t) ?? "",
          newBranch: landing && t.base?.from !== undefined ? landing.branch : "",
          // A reopened task still has its agent and its copy.
          agents: d.workers.filter((w) => w.taskId === t.id && !w.gone).length,
        });
        continue;
      }
      let text = "Queued · Starts when a slot frees up";
      if (blocked) {
        // A dropped dependency blocks for good, so it is named before one that is merely unfinished.
        const goneId = t.afterTaskIds.find((id) => {
          const s = d.tasks.find((x) => x.id === id)?.state;
          return s === undefined || s === "cancelled";
        });
        const dep = goneId === undefined ? firstUnfinishedDep(d, t) : undefined;
        if (goneId !== undefined || dep === undefined) {
          const title = d.tasks.find((x) => x.id === goneId)?.title ?? "a task that is gone";
          text = `Waits on ${title}, which was dropped`.slice(0, NOW_TEXT_MAX);
          if (t.now?.text !== text) {
            appendChange(t, at, "bridge", "dep_gone", `${title} was dropped`);
            orphaned.push({ id: t.id, title: t.title, dep: title });
          }
        } else {
          text = `Queued · Starts when ${dep.title} finishes`;
        }
      }
      t.now = { text: text.slice(0, NOW_TEXT_MAX), at, by: "bridge" };
    }
    return { started, promoted, orphaned };
  });
  for (const t of out.promoted) ctx.event("backlog_started", { t: t.title }, [t.id]);
  for (const t of out.orphaned) ctx.event("backlog_dep_gone", { t: t.title, dep: t.dep }, [t.id]);
  for (const t of out.started) {
    ctx.event(
      "task_started",
      { t: t.title, goals: t.goals, base: t.base, ...(t.newBranch ? { newBranch: t.newBranch } : {}), ...(t.agents > 0 ? { agents: t.agents } : {}) },
      [t.id],
    );
  }
}

// ---------------------------------------------------------------------------
// Lead tools
// ---------------------------------------------------------------------------

type CreateTaskInput = {
  title: string;
  short: string;
  slug?: string;
  areas: string[];
  userMessageIds: string[];
  goals: {
    title: string;
    ref?: string;
    quote: string;
    userMessageId: string;
    dependsOn?: number[];
    proof: ProofSpec;
    assumed?: string;
  }[];
  allowedCommands: { command: string; userMessageId: string }[];
  decisionIds?: string[];
  afterTaskIds?: string[];
  research?: true;
  replaceDraftId?: string;
  base?: { branch: string; quote: string; userMessageId: string };
  newBranch?: { name: string; from?: string; fromQuote?: string; userMessageId?: string };
};

const DRAFT_CHANGED_TEXT = "This changed since you looked. Review it again.";
const ANSWER_SOURCE_TEXT = "An answer to an agent's question can be a decision, not a goal or a task.";
function reachesTask(d: LeadStoreState, from: string, target: string, seen = new Set<string>()): boolean {
  if (from === target) return true;
  if (seen.has(from)) return false;
  seen.add(from);
  return (d.tasks.find((t) => t.id === from)?.afterTaskIds ?? []).some((id) => reachesTask(d, id, target, seen));
}

/** Another task already holds this message by the owner's choice, so the Lead may not share it. */
function heldByOwnerElsewhere(d: LeadStoreState, m: UserMessage, taskId: string | undefined): LeadTask | undefined {
  if (m.taskId === null || m.taskId === taskId || (taskId !== undefined && citesTask(m, taskId))) return undefined;
  if (m.binding === "lead") return undefined;
  return d.tasks.find((t) => t.id === m.taskId) ?? ({ title: "another task" } as LeadTask);
}

/** Every refusal that needs git, run before the store lock is taken. */
async function checkNewBranch(
  ctx: LeadCtx,
  nb: NonNullable<CreateTaskInput["newBranch"]>,
): Promise<{ name: string; from: string; fromDefault: boolean }> {
  const name = nb.name;
  const bad = (why: string) => new LeadRefusal("BRANCH_NAME_INVALID", `Git can't use "${name.slice(0, 60)}" as a branch name: ${why}. Pick another name.`);
  if (!branchNameOk(name)) throw bad("it is not a plain branch name");
  const lower = name.toLowerCase();
  if (lower === "lead" || lower === "antgrid-lead" || lower === "antgrid" || lower.startsWith("antgrid/") || lower.startsWith("antgrid-lead/") || lower.startsWith("lead/")) {
    throw bad("the name belongs to Antgrid's agents");
  }
  if (await isLeadBranch(ctx, ctx.read(), name)) throw bad("the name belongs to an agent");
  if ((await ctx.git(ctx.projectPath, ["check-ref-format", `refs/heads/${name}`])).exitCode !== 0) throw bad("git refuses it");

  const owner = ctx.read().landings.find((l) => l.branch === name);
  if (owner && (owner.state === "publishing" || owner.state === "published")) {
    throw new LeadRefusal("LANDING_PUBLISHED", "That branch already has a pull request. Pick another name.");
  }
  if (!owner) {
    for (const b of (await localBranches(ctx)) ?? []) {
      const l = b.toLowerCase();
      if (l === lower || lower.startsWith(`${l}/`) || l.startsWith(`${lower}/`)) {
        throw new LeadRefusal("BRANCH_EXISTS", "That branch already exists; pass it as base instead.");
      }
    }
  }
  const dflt = await defaultBase(ctx).catch(() => null);
  const from = nb.from ?? dflt;
  if (from === null) throw new LeadRefusal("BASE_NOT_FOUND", "There is no branch to make the new branch from. Ask the user which existing branch to use.");
  if (!branchNameOk(from) || !(await localBranchExists(ctx, from))) {
    throw new LeadRefusal("BASE_NOT_FOUND", `There is no local branch ${from}. Ask the user which existing branch to start from.`);
  }
  if (from !== dflt && (await isLeadBranch(ctx, ctx.read(), from))) throw new LeadRefusal("INVALID_ARGUMENT", AGENT_BRANCH_TEXT);
  return { name, from, fromDefault: from === dflt };
}

export async function createTask(ctx: LeadCtx, actor: Actor, input: CreateTaskInput): Promise<Result> {
  if (actor !== "lead") throw new LeadRefusal("NOT_THE_LEAD", "Only the lead proposes tasks.");
  if (input.base && input.newBranch) throw new LeadRefusal("INVALID_ARGUMENT", "Pass base or newBranch, not both.");
  if (input.research && input.replaceDraftId !== undefined) {
    throw new LeadRefusal("INVALID_ARGUMENT", "A research task starts at once, so it cannot replace a draft.");
  }
  if (input.research && input.newBranch) {
    throw new LeadRefusal("INVALID_ARGUMENT", "A research task does not land anywhere, so it takes no newBranch.");
  }
  // A research task starts without the owner's Start, so it may only read and report: nothing it does can land on a branch.
  if (input.research && (input.goals.length === 0 || input.goals.some((g) => g.proof.kind !== "report") || input.allowedCommands.length > 0)) {
    throw new LeadRefusal(
      "INVALID_ARGUMENT",
      "Research is for reading and reporting only: every goal must be proved by a report and no commands are allowed. Propose a draft for work that changes code.",
    );
  }
  // Git reads stay outside the store lock.
  if (input.base) {
    if (!branchNameOk(input.base.branch) || !(await localBranchExists(ctx, input.base.branch))) {
      throw new LeadRefusal(
        "BASE_NOT_FOUND",
        `There is no local branch ${input.base.branch}. Ask the user which existing branch to merge into, or leave base out.`,
      );
    }
    if (await isLeadBranch(ctx, ctx.read(), input.base.branch)) throw new LeadRefusal("INVALID_ARGUMENT", AGENT_BRANCH_TEXT);
  }
  const nb = input.newBranch ? await checkNewBranch(ctx, input.newBranch) : undefined;
  // Best effort: a failing git must not stop the proposal.
  const fallback = await defaultBase(ctx).catch(() => null);

  const made = await ctx.mutate((d) => {
    const at = ctx.now();
    if (input.research) requireLeadOpen(d);
    let draftOrder: number | undefined;
    let draftId: string | undefined;
    let oldBase: LeadTaskBase | undefined;
    if (input.replaceDraftId !== undefined) {
      const old = d.tasks.find((t) => t.id === input.replaceDraftId);
      if (!old) throw new LeadRefusal("UNKNOWN_TASK", `There is no task ${input.replaceDraftId}.`);
      if (old.state !== "draft") {
        throw new LeadRefusal(
          "TASK_NOT_DRAFT",
          "The task has started. Use add_goal for new goals and request_approval for new commands.",
        );
      }
      if (old.backlog?.confirmed !== undefined) {
        throw new LeadRefusal("ITEM_CONFIRMED", "The user confirmed this backlog item. Change it through update_backlog.");
      }
      draftOrder = old.order;
      draftId = old.id;
      oldBase = old.base;
    }
    const afterTaskIds = [...new Set(input.afterTaskIds ?? [])];
    if (afterTaskIds.length > MAX_TASK_DEPS) throw new LeadRefusal("INVALID_ARGUMENT", "A task waits on at most 10 others.");
    for (const dep of afterTaskIds) {
      if (draftId !== undefined && dep === draftId) throw new LeadRefusal("BAD_DEPENDENCY", "A task cannot wait on itself.");
      if (!d.tasks.some((t) => t.id === dep)) throw new LeadRefusal("UNKNOWN_TASK", `There is no task ${dep}.`);
      if (draftId !== undefined && reachesTask(d, dep, draftId)) {
        throw new LeadRefusal("BAD_DEPENDENCY", "That dependency would make tasks wait on each other.");
      }
    }

    const ids = new Set(input.userMessageIds);
    for (const id of ids) {
      const m = messageById(d, id);
      if (m.trimmed) throw new LeadRefusal("INVALID_ARGUMENT", "That message was cut short and cannot be a source.");
      if (m.via === "hint") throw new LeadRefusal("INVALID_ARGUMENT", "A hint cannot be the source of a task.");
      if (m.via === "answer") throw new LeadRefusal("INVALID_ARGUMENT", ANSWER_SOURCE_TEXT);
      const held = heldByOwnerElsewhere(d, m, draftId);
      if (held) {
        throw new LeadRefusal("MESSAGE_NOT_BOUND", `The user put this message on task "${held.title}"; quote it only there, or ask the user.`);
      }
    }

    for (const goal of input.goals) {
      if (!ids.has(goal.userMessageId)) {
        throw new LeadRefusal("INVALID_ARGUMENT", "A goal's userMessageId must be one of userMessageIds.");
      }
      if (!quoteIn(goal.quote, messageById(d, goal.userMessageId).text)) {
        throw new LeadRefusal("QUOTE_NOT_FOUND", "The quote is not a verbatim part of the user's message. Quote the user's own words.");
      }
    }
    for (const a of input.allowedCommands) {
      singleLine(a.command);
      const m = ids.has(a.userMessageId) ? messageById(d, a.userMessageId) : undefined;
      if (!m || !authorizes(m) || !quoteIn(a.command, m.text)) {
        throw new LeadRefusal(
          "QUOTE_NOT_FOUND",
          "An allowed command must appear in a message the user typed themselves. Ask with request_approval instead.",
        );
      }
    }
    if (input.base) {
      const m = ids.has(input.base.userMessageId) ? messageById(d, input.base.userMessageId) : undefined;
      if (!m || !authorizes(m) || !quoteIn(input.base.quote, m.text) || !namesBranch(input.base.quote, input.base.branch)) {
        throw new LeadRefusal("QUOTE_NOT_FOUND", "base must quote the user's own words that name the branch.");
      }
      if (d.workers.some((w) => w.branch === input.base!.branch)) throw new LeadRefusal("INVALID_ARGUMENT", AGENT_BRANCH_TEXT);
    }
    if (nb && !nb.fromDefault) {
      const spec = input.newBranch!;
      const m = spec.userMessageId !== undefined && ids.has(spec.userMessageId) ? messageById(d, spec.userMessageId) : undefined;
      if (!m || !spec.fromQuote || !authorizes(m) || !quoteIn(spec.fromQuote, m.text) || !namesBranch(spec.fromQuote, nb.from)) {
        throw new LeadRefusal("QUOTE_NOT_FOUND", "newBranch.from must quote the user's own words that name the branch.");
      }
    }
    if (input.goals.filter((g) => g.proof.kind === "merge").length > 1) {
      throw new LeadRefusal("INVALID_ARGUMENT", "A task has at most one merge goal.");
    }
    const probe = { allowedCommands: input.allowedCommands.map((a) => ({ command: a.command, sourceMessageId: a.userMessageId, at })) };
    for (const g of input.goals) checkProof(probe, g.proof);
    input.goals.forEach((g, i) => {
      for (const dep of g.dependsOn ?? []) {
        if (dep >= i) throw new LeadRefusal("INVALID_ARGUMENT", "A goal can only depend on an earlier goal.");
      }
    });

    let base: LeadTaskBase | undefined;
    let baseKept: string | undefined;
    let replacedLanding: string | undefined;
    if (draftId) {
      d.tasks = d.tasks.filter((t) => t.id !== draftId);
      replacedLanding = oldBase?.landingId;
      // The replacement keeps the draft's id, so messages the user put on this
      // task stay with it; only the ones the lead bound itself and no longer
      // cites are let go.
      const dropped: string[] = [];
      for (const m of d.userMessages) {
        if (!citesTask(m, draftId) || m.binding !== "lead" || ids.has(m.id)) continue;
        uncite(m, draftId);
        dropped.push(m.id);
      }
      if (dropped.length > 0) releaseTaskDecisions(d, draftId, dropped);
    }
    if (nb) {
      const owner = d.landings.find((l) => l.branch === nb.name && l.state !== "publishing" && l.state !== "published");
      const landingId = owner?.id ?? proposeLanding(d, { name: nb.name, from: nb.from, at });
      base = { branch: nb.name, by: "lead", at, landingId, from: nb.from };
    } else if (oldBase?.by === "user") {
      base = oldBase;
      if (input.base && input.base.branch !== oldBase.branch) baseKept = oldBase.branch;
    } else if (input.base) {
      base = { branch: input.base.branch, by: "lead", at, quote: input.base.quote.slice(0, 500), sourceMessageId: input.base.userMessageId };
    } else if (oldBase?.by === "lead") {
      base = oldBase;
    } else if (fallback !== null) {
      base = { branch: fallback, by: "default", at };
    }
    if (base && base.landingId === undefined) {
      const owner = d.landings.find((l) => l.branch === base!.branch && (l.state === "open" || l.state === "ready"));
      if (owner) base = { ...base, landingId: owner.id };
    }
    if (replacedLanding !== undefined && replacedLanding !== base?.landingId) dropEmptyProposedLanding(d, replacedLanding);

    const id = draftId ?? randomUUID();
    const goalIds = input.goals.map(() => randomUUID());
    const task: LeadTask = {
      id,
      title: input.title,
      short: input.short,
      slug: taskSlug(input.slug, input.title),
      areas: input.areas,
      state: "draft",
      order: draftOrder ?? nextOrder(d),
      createdAt: at,
      firstMessageId: input.userMessageIds[0]!,
      goals: input.goals.map((g, i) => ({
        id: goalIds[i]!,
        title: g.title,
        ref: g.ref ?? `G${i + 1}`,
        quote: g.quote,
        sourceMessageId: g.userMessageId,
        addedAt: at,
        addedAfterStart: false,
        dependsOn: (g.dependsOn ?? []).map((n) => goalIds[n]!),
        proof: g.proof,
        state: "open",
        evidence: [],
        ...(g.assumed !== undefined ? { assumed: g.assumed } : {}),
      })),
      allowedCommands: input.allowedCommands.map((a) => ({ command: a.command, sourceMessageId: a.userMessageId, at })),
      approvedCommands: [],
      afterTaskIds,
      backlog: { source: "user", handPlaced: false, changes: [] },
      ...(base ? { base } : {}),
      stall: { noProgressTurnEnds: 0, stalls: 0, recentProgressKeys: [] },
      history: [],
      safeguards: [],
    };
    hist(task, at, "task_created", "Task proposed.");
    d.tasks.push(task);
    for (const mid of ids) {
      const m = messageById(d, mid);
      if (m.taskId === null) {
        m.taskId = id;
        m.binding = "lead";
      } else if (!citesTask(m, id)) {
        if ((m.alsoTaskIds ?? []).length >= 5) throw new LeadRefusal("INVALID_ARGUMENT", "That message already backs as many tasks as it can.");
        m.alsoTaskIds = [...(m.alsoTaskIds ?? []), id];
      }
      setTriage(d, m, "new_ask", [id], undefined, at);
    }
    const adoptedDecisionIds = adoptDecisions(d, id, input.userMessageIds, input.decisionIds);

    if (input.research) {
      task.research = true;
      task.state = "queued";
    }
    return {
      taskId: id,
      title: task.title,
      researching: input.research === true,
      result: {
        taskId: id,
        state: task.state,
        base: task.base?.branch ?? null,
        baseBy: task.base?.by ?? null,
        ...(task.base?.landingId ? { landingId: task.base.landingId } : {}),
        adoptedDecisionIds,
        ...(baseKept !== undefined
          ? { baseKept, note: `The user picked ${baseKept} on the draft card, so it stays. Ask the user to change it there.` }
          : {}),
      } as Result,
    };
  });
  if (made.researching) {
    await assignSlots(ctx);
    const after = ctx.read().tasks.find((t) => t.id === made.taskId);
    if (after?.state === "queued") ctx.event("task_queued", { t: made.title, reason: after.now?.text ?? "waiting for a slot" }, [made.taskId]);
    return { ...made.result, state: after?.state ?? "queued" };
  }
  return made.result;
}

export async function listBranches(ctx: LeadCtx): Promise<Result> {
  try {
    const all = await localBranches(ctx);
    if (all === null) return { branches: [], readFailed: true };
    const state = ctx.read();
    const stem = await leadBranchStem(ctx.git, ctx.projectPath);
    const branches: string[] = [];
    for (const b of all) {
      if (!branchNameOk(b) || (await isLeadBranch(ctx, state, b, stem))) continue;
      branches.push(b);
      if (branches.length >= 300) break;
    }
    return { branches };
  } catch {
    return { branches: [], readFailed: true };
  }
}


/** Where a Lead-quoted message may be used for a task: one that cites it, or one nobody placed by choice. */
function quoteSource(d: LeadStoreState, task: LeadTask, id: string, quote: string): UserMessage {
  const m = messageById(d, id);
  if (m.via === "answer") throw new LeadRefusal("INVALID_ARGUMENT", ANSWER_SOURCE_TEXT);
  if (m.trimmed || m.via === "hint" || m.via === "add_goal" || m.via === "plan_ok" || m.via === "create_pr") {
    throw new LeadRefusal("MESSAGE_NOT_BOUND", "Quote a message the user typed in the chat.");
  }
  if (!citesTask(m, task.id)) {
    const held = heldByOwnerElsewhere(d, m, task.id);
    if (held) {
      throw new LeadRefusal(
        "MESSAGE_NOT_BOUND",
        `The user put this message on task "${held.title}". Quote a message from this task, or ask the user.`,
      );
    }
  }
  if (!quoteIn(quote, m.text)) {
    throw new LeadRefusal("QUOTE_NOT_FOUND", "The quote is not a verbatim part of the user's message.");
  }
  return m;
}

function citeQuoted(m: UserMessage, task: LeadTask): void {
  if (citesTask(m, task.id)) return;
  if (m.taskId === null) {
    m.taskId = task.id;
    m.binding = "lead";
    return;
  }
  if ((m.alsoTaskIds ?? []).length >= 5) throw new LeadRefusal("INVALID_ARGUMENT", "That message already backs as many tasks as it can.");
  m.alsoTaskIds = [...(m.alsoTaskIds ?? []), task.id];
}

export async function addGoalTool(
  ctx: LeadCtx,
  actor: Actor,
  input: {
    taskId: string;
    title: string;
    ref?: string;
    quote: string;
    userMessageId: string;
    dependsOn?: string[];
    proof: ProofSpec;
    assumed?: string;
  },
): Promise<Result> {
  if (actor !== "lead") throw new LeadRefusal("NOT_THE_LEAD", "Only the lead adds goals this way.");
  if (input.proof.kind === "pull_request") throw new LeadRefusal("INVALID_ARGUMENT", "The pull request goal is Antgrid's; the user's Create PR tap adds it.");
  if (input.proof.kind === "merge" && findTask(ctx.read(), input.taskId).state === "done") {
    return mergeAfterDone(ctx, input.taskId, { by: "lead", ...input });
  }
  const added = await ctx.mutate((d) => {
    const task = findTask(d, input.taskId);
    unfinishedForGoal(task);
    const m = quoteSource(d, task, input.userMessageId, input.quote);
    if (task.goals.length >= MAX_GOALS_PER_TASK) throw new LeadRefusal("TASK_FULL", "This task has as many goals as it can hold.");
    checkProof(task, input.proof);
    if (input.proof.kind === "merge" && task.state !== "draft" && !task.integration?.base) {
      throw new LeadRefusal(
        "BASE_REQUIRED",
        "This task started without a branch to merge into, so it cannot get a merge goal. Propose a new task for work that merges.",
      );
    }
    if (input.proof.kind === "merge" && task.goals.some((g) => g.proof.kind === "merge" && g.state !== "dropped")) {
      throw new LeadRefusal("INVALID_ARGUMENT", "A task has at most one merge goal.");
    }
    for (const dep of input.dependsOn ?? []) {
      if (!task.goals.some((g) => g.id === dep)) throw new LeadRefusal("UNKNOWN_GOAL", `There is no goal ${dep} on this task.`);
    }
    const at = ctx.now();
    citeQuoted(m, task);
    const goal: LeadGoal = {
      id: randomUUID(),
      title: input.title,
      ref: input.ref ?? `G${task.goals.length + 1}`,
      quote: input.quote,
      sourceMessageId: m.id,
      addedAt: at,
      addedAfterStart: task.startedAt !== undefined,
      dependsOn: input.dependsOn ?? [],
      proof: input.proof,
      state: "open",
      evidence: [],
      ...(input.assumed !== undefined ? { assumed: input.assumed } : {}),
    };
    task.goals.push(goal);
    const attachedTo = input.proof.kind === "merge" ? null : attachToSoleWorker(d, task, goal);
    const several = task.state === "working" && attachedTo === null && input.proof.kind !== "merge"
      ? d.workers.filter((w) => w.taskId === task.id && !w.gone && w.wantRunning).map((w) => w.sessionId)
      : [];
    setTriage(d, m, "new_goal", [task.id], undefined, at);
    ctx.idleTold.delete(task.id);
    hist(task, at, "goal_added", `Goal added: ${goal.title}`, goal.id);
    return { goalId: goal.id, taskId: task.id, attachedTo, workers: several.length > 1 ? several : undefined };
  });
  if (added.attachedTo === null) {
    return { goalId: added.goalId, attachedTo: null, ...(added.workers ? { workers: added.workers } : {}) };
  }
  const told = await sendToTaskWorker(ctx, added.taskId, added.attachedTo, renderGoalAdded({ quote: input.quote, proof: input.proof }));
  return {
    goalId: added.goalId,
    attachedTo: added.attachedTo,
    told: { status: told.status, ...(told.code !== undefined ? { code: told.code } : {}) },
  };
}

type MergeSource =
  | { by: "lead"; title: string; ref?: string; quote: string; userMessageId: string; assumed?: string }
  | { by: "user"; /** Runs once the branches are known and before anything is written. */ gate?: (branches: MergeBranch[]) => void };

type MergeBranch = { workerId: string; branch: string; ahead: number; containsBase: boolean; running: boolean };

/** The checks that need no git: what a done task must be to take a merge goal. */
function checkMergeable(d: LeadStoreState, taskId: string): { task: LeadTask; base: string } {
  const task = findTask(d, taskId);
  if (task.state !== "done") throw new LeadRefusal("TASK_NOT_FINISHED", "This task is not done, so there is nothing to reopen for a merge.");
  notBusy(task);
  if (task.research) throw new LeadRefusal("RESEARCH_TASK", "A research task only reports; it has nothing to merge.");
  if (task.goals.some((g) => g.proof.kind === "merge" && g.state !== "dropped")) {
    throw new LeadRefusal("INVALID_ARGUMENT", "A task has at most one merge goal.");
  }
  const base = taskBaseBranch(task);
  if (base === undefined || isReportOnly(task)) {
    throw new LeadRefusal("BASE_REQUIRED", "This task has no branch to merge into, so it cannot be merged.");
  }
  if (task.integration?.state === "merged") {
    throw new LeadRefusal("NOTHING_TO_MERGE", `Task "${task.title}"'s work is already in ${base}.`);
  }
  if (task.goals.length >= MAX_GOALS_PER_TASK) throw new LeadRefusal("TASK_FULL", "This task has as many goals as it can hold.");
  const landing = task.base?.landingId ? d.landings.find((l) => l.id === task.base!.landingId) : undefined;
  if (landing && (landing.state === "publishing" || landing.state === "published")) {
    throw new LeadRefusal("LANDING_PUBLISHED", "This task's branch already has a pull request, so it cannot be merged this way.");
  }
  return { task, base };
}

/** Reopens a task that finished without a merge, to take exactly one merge goal.
 *
 *  The only Lead-reachable way from done back to working, and it is the user's
 *  own words (or their tap on the Done card) that opens it. It goes straight to
 *  working, as a resumed task does, rather than waiting for a slot: it starts
 *  no agent, and integrate needs only the worker row and its branch. The stall
 *  counter is left alone so the guard is not weakened. */
async function mergeAfterDone(ctx: LeadCtx, taskId: string, src: MergeSource): Promise<Result & { goalId: string; base: string; branches: MergeBranch[] }> {
  const first = checkMergeable(ctx.read(), taskId);
  const { base } = first;
  if (!branchNameOk(base) || !(await localBranchExists(ctx, base))) {
    throw new LeadRefusal("BASE_NOT_FOUND", `Branch ${base} no longer exists. Ask the user which branch to merge into.`);
  }
  const branches: MergeBranch[] = [];
  for (const w of ctx.read().workers) {
    if (w.taskId !== taskId || w.gone || !w.branch) continue;
    const ref = `refs/heads/${w.branch}`;
    const count = await gitOut(ctx, ctx.projectPath, ["rev-list", "--count", `refs/heads/${base}..${ref}`]);
    if (count === null) continue;
    branches.push({
      workerId: w.sessionId,
      branch: w.branch,
      ahead: Number.parseInt(count, 10) || 0,
      containsBase: await isAncestor(ctx.git, ctx.projectPath, `refs/heads/${base}`, ref),
      running: w.wantRunning,
    });
  }
  if (!branches.some((b) => b.ahead > 0)) {
    // Recorded before refusing so the Done card's Merge button and the Lead's
    // not-merged flag stop offering a merge that can never do anything.
    await ctx.mutate((d) => {
      const t = findTask(d, taskId);
      if (t.state === "done" && t.integration?.state !== "merged") t.integration = { base, state: "merged" };
    });
    throw new LeadRefusal("NOTHING_TO_MERGE", `Task "${first.task.title}"'s work is already in ${base}.`);
  }

  if (src.by === "user") src.gate?.(branches);

  const goalId = await ctx.mutate((d) => {
    let task: LeadTask;
    try {
      task = checkMergeable(d, taskId).task;
    } catch (err) {
      if (err instanceof LeadRefusal && (err.code === "TASK_NOT_FINISHED" || err.code === "TASK_BUSY" || err.code === "INVALID_ARGUMENT")) {
        throw new LeadRefusal("TASK_BUSY", "The task changed. Check it and try again.");
      }
      throw err;
    }
    const at = ctx.now();
    let title: string;
    let quote: string;
    let messageId: string;
    if (src.by === "lead") {
      const m = quoteSource(d, task, src.userMessageId, src.quote);
      citeQuoted(m, task);
      setTriage(d, m, "new_goal", [task.id], undefined, at);
      title = src.title;
      quote = src.quote;
      messageId = m.id;
    } else {
      // The tap is recorded as a goal the user added, which never authorizes a command: the merge goal needs none.
      title = `Merge into ${base}`.slice(0, TITLE_MAX);
      quote = title;
      messageId = recordUserText(d, at, title, "add_goal", task.id, "explicit");
    }
    const goal: LeadGoal = {
      id: randomUUID(),
      title,
      ref: src.by === "lead" && src.ref ? src.ref : `G${task.goals.length + 1}`,
      quote,
      sourceMessageId: messageId,
      addedAt: at,
      addedAfterStart: true,
      dependsOn: [],
      proof: { kind: "merge" },
      state: "open",
      evidence: [],
      ...(src.by === "lead" && src.assumed !== undefined ? { assumed: src.assumed } : {}),
    };
    task.goals.push(goal);
    task.state = "working";
    delete task.finishedAt;
    delete task.doneWithoutProof;
    delete task.finalCheck;
    task.integration = { base, state: "pending" };
    task.mergeAfterDone = { at, goalId: goal.id, userMessageId: messageId };
    task.now = { text: `Merging into ${base}`.slice(0, NOW_TEXT_MAX), at, by: "bridge" };
    hist(task, at, "task_reopened", `Reopened to merge into ${base}.`);
    hist(task, at, "goal_added", `Goal added: ${goal.title}`, goal.id);
    ctx.idleTold.delete(task.id);
    settleLanding(d, task.base?.landingId, at);
    return goal.id;
  });
  return { goalId, reopened: true, base, branches };
}

/** The Done card's merge button. One branch that holds the work and already
 *  contains the base merges at once as the user, with no Lead turn and no
 *  agent; anything else is handed to the Lead as a request. */
export async function mergeDoneTask(ctx: LeadCtx, actor: Actor, input: { taskId: string }): Promise<Result> {
  requireUser(actor, "merge a task");
  // Anything but the direct merge below is a request to the Lead, which a
  // closed Lead cannot take; refuse before the task is reopened for it.
  const gate = (branches: MergeBranch[]): void => {
    const held = branches.filter((b) => b.ahead > 0);
    if (held.length === 1 && held[0]!.containsBase) return;
    requireLeadOpen(ctx.read());
  };
  const r = await mergeAfterDone(ctx, input.taskId, { by: "user", gate });
  const ahead = r.branches.filter((b) => b.ahead > 0);
  const only = ahead.length === 1 ? ahead[0]! : undefined;
  const task = findTask(ctx.read(), input.taskId);
  if (only?.containsBase) {
    try {
      const out = await integrateForUser(ctx, input.taskId, only.workerId);
      if (out.status === "started") return { merging: true };
    } catch (err) {
      if (!(err instanceof LeadRefusal)) throw err;
    }
  }
  const next = ahead.length > 1
    ? "More than one agent branch holds work: have one agent bring the others and the base into its branch, run its proofs, then call integrate."
    : only && !only.containsBase
      ? `Branch ${only.branch} does not contain the latest ${r.base}: ask its agent to merge ${r.base} in (routine git), run the proofs again, then call integrate.`
      : "Run the proofs again if they are stale, then call integrate.";
  ctx.event("merge_requested", { t: task.title, g: task.goals.find((g) => g.id === r.goalId)?.title ?? "", base: r.base, next }, [task.id]);
  return { merging: false };
}

/** Records the user's choice of how much workers may do without asking and moves the running agents to it at once. It wakes nobody. */
export async function setWorkerMode(ctx: LeadCtx, actor: Actor, input: { mode: LeadWorkerMode }): Promise<Result> {
  requireUser(actor, "change what agents may do");
  await ctx.mutate((d) => {
    if (!d.lead || d.lead.status === "closed") throw new LeadRefusal("LEAD_NOT_OPEN", "The lead is not open.");
    d.lead.workerMode = input.mode;
  });
  // After the commit, from the committed state for every live worker: a
  // before/after diff taken outside the lock could skip a worker when two
  // requests overlap. The driver ignores a mode it already has. The stored
  // choice stands even when an agent cannot be moved.
  const state = ctx.read();
  for (const w of state.workers.filter((x) => !x.gone && x.stoppedAt === undefined)) {
    const sessionId = w.sessionId;
    const mode = workerModeFor(state, w);
    try {
      ctx.deps.applyWorkerMode?.(sessionId, mode);
    } catch (err) {
      log.warn({ workerId: sessionId, mode, err: err instanceof Error ? err.message : String(err) }, "lead_worker_mode_apply_failed");
    }
  }
  return {};
}

export async function replaceGoal(
  ctx: LeadCtx,
  actor: Actor,
  input: { goalId: string; title: string; ref?: string; quote: string; userMessageId: string; proof: ProofSpec },
): Promise<Result> {
  if (actor !== "lead") throw new LeadRefusal("NOT_THE_LEAD", "Only the lead replaces goals.");
  const swapped = await ctx.mutate((d) => {
    const found = findGoal(d, input.goalId);
    const task = found.task;
    const old = found.goal;
    notBusy(task);
    unfinished(task);
    if (old.proof.kind === "merge") throw new LeadRefusal("MERGE_GOAL_BRIDGE_OWNED", "The merge goal is the bridge's. Cancel the task or ask the user.");
    if (old.state === "done" || old.state === "dropped") throw new LeadRefusal("GOAL_FINISHED", "That goal is already finished.");
    if (old.proof.kind === "pull_request") throw new LeadRefusal("INVALID_ARGUMENT", "The pull request goal is the bridge's. Cancel the task or ask the user.");
    if (input.proof.kind === "merge" || input.proof.kind === "pull_request") throw new LeadRefusal("INVALID_ARGUMENT", "A replacement goal cannot be a merge or pull request goal.");
    const m = quoteSource(d, task, input.userMessageId, input.quote);
    checkProof(task, input.proof);
    // The replaced goal stays stored beside its replacement, so the cap counts every goal.
    if (task.goals.length >= MAX_GOALS_PER_TASK) {
      throw new LeadRefusal("TASK_FULL", "This task has as many goals as it can hold.");
    }
    const at = ctx.now();
    citeQuoted(m, task);
    const goal: LeadGoal = {
      id: randomUUID(),
      title: input.title,
      ref: input.ref ?? old.ref,
      quote: input.quote,
      sourceMessageId: m.id,
      addedAt: at,
      addedAfterStart: task.startedAt !== undefined,
      dependsOn: old.dependsOn,
      proof: input.proof,
      state: "open",
      evidence: [],
      replaces: old.id,
    };
    old.state = "dropped";
    old.replacedBy = goal.id;
    task.goals.push(goal);
    for (const g of task.goals) g.dependsOn = g.dependsOn.map((x) => (x === old.id ? goal.id : x));
    for (const w of d.workers) {
      if (w.taskId === task.id) w.goalIds = w.goalIds.map((x) => (x === old.id ? goal.id : x));
    }
    // A replaced goal nobody held still needs an agent whose copy can prove it.
    if (!d.workers.some((w) => w.taskId === task.id && !w.gone && w.goalIds.includes(goal.id))) attachToSoleWorker(d, task, goal);
    setTriage(d, m, "new_goal", [task.id], undefined, at);
    ctx.idleTold.delete(task.id);
    hist(task, at, "goal_replaced", `Goal replaced: ${old.title}`, goal.id);
    return { goalId: goal.id, taskId: task.id, working: task.state === "working", oldQuote: old.quote };
  });
  const told = swapped.working
    ? (await sendToTaskWorkers(ctx, swapped.taskId, renderGoalReplaced(swapped.oldQuote, input.quote))).map(
        ({ workerId, status, code }) => ({ workerId, status, ...(code !== undefined ? { code } : {}) }),
      )
    : [];
  return { newGoalId: swapped.goalId, told };
}

export async function changeCourse(
  ctx: LeadCtx,
  actor: Actor,
  input: { taskId: string; lever: CourseLever; why: string },
): Promise<Result> {
  if (actor !== "lead") throw new LeadRefusal("NOT_THE_LEAD", "Only the lead changes course.");  if (/[\u0000-\u001f\u007f]/.test(input.why)) {
    throw new LeadRefusal("INVALID_ARGUMENT", "why is one line without control characters.");
  }
  return ctx.mutate((d) => {
    const task = findTask(d, input.taskId);
    if (task.state !== "working") throw new LeadRefusal("TASK_NOT_ACTIVE", "The task is not running.");
    if (!ctx.stall.sendGateClosed(task.stall)) {
      throw new LeadRefusal("INVALID_ARGUMENT", "The task has not stalled, so there is no course to change.");
    }
    const at = ctx.now();
    task.stall = ctx.stall.onCourseChanged(task.stall, input.lever, at);
    hist(task, at, "course_changed", `Changed course: ${COURSE_LEVER_TEXT[input.lever]}. ${input.why}`);
    return { changedAt: at, lever: input.lever };
  });
}

export async function changeTask(
  ctx: LeadCtx,
  actor: Actor,
  input:
    | { taskId: string; op: "move"; beforeTaskId: string | null }
    | { taskId: string; op: "pause" | "resume" | "cancel" }
    | { taskId: string; op: "rename"; title: string; short?: string }
    | { taskId: string; op: "drop_goal"; goalId: string },
): Promise<Result> {
  switch (input.op) {
    case "move": return moveTask(ctx, actor, input.taskId, input.beforeTaskId);
    case "pause": return pauseTask(ctx, actor, input.taskId);
    case "resume": return resumeTask(ctx, actor, input.taskId);
    case "cancel": return cancelTask(ctx, actor, { taskId: input.taskId, confirmed: false });
    case "rename": return renameTask(ctx, actor, input.taskId, input.title, input.short);
    case "drop_goal": return dropGoal(ctx, actor, input.goalId, input.taskId);
  }
}

export async function moveTask(ctx: LeadCtx, actor: Actor, taskId: string, beforeTaskId: string | null): Promise<Result> {
  const r = await ctx.mutate((d) => {
    const task = findTask(d, taskId);
    unfinished(task);
    if (actor === "lead" && task.backlog?.handPlaced) {
      throw new LeadRefusal("HAND_PLACED", "The user placed this item by hand. Suggest a move instead.");
    }
    const rest = d.tasks.filter((t) => t.id !== taskId).sort((a, b) => a.order - b.order);
    let idx = rest.length;
    if (beforeTaskId !== null) {
      idx = rest.findIndex((t) => t.id === beforeTaskId);
      if (idx < 0) throw new LeadRefusal("UNKNOWN_TASK", `There is no task ${beforeTaskId}.`);
    }
    rest.splice(idx, 0, task);
    rest.forEach((t, i) => { t.order = i; });
    const at = ctx.now();
    hist(task, at, "task_moved", "The task moved in the queue.");
    const draftMove = actor === "user" && task.state === "draft" && task.backlog !== undefined;
    if (draftMove) {
      task.backlog!.handPlaced = true;
      appendChange(task, at, "user_panel", "moved", "Moved by the user");
    }
    return { id: task.id, title: task.title, n: rest.findIndex((t) => t.id === taskId) + 1, draftMove };
  });
  if (actor === "user") {
    if (r.draftMove) ctx.event("backlog_user_moved", { t: r.title, n: r.n }, [r.id]);
    else ctx.event("user_changed_task", { t: r.title, verb: "moved" }, [r.id]);
  }
  await assignSlots(ctx);
  return {};
}

export async function pauseTask(ctx: LeadCtx, actor: Actor, taskId: string): Promise<Result> {
  const r = await ctx.mutate((d) => {
    const task = findTask(d, taskId);
    notBusy(task);
    if (task.state !== "working") throw new LeadRefusal("TASK_NOT_ACTIVE", "Only a working task can be paused.");
    task.state = "paused";
    ctx.idleTold.delete(task.id);
    hist(task, ctx.now(), "task_paused", "Task paused.");
    return { id: task.id, title: task.title };
  });
  if (actor === "user") ctx.event("user_changed_task", { t: r.title, verb: "paused" }, [r.id]);
  await assignSlots(ctx);
  return {};
}

export async function resumeTask(ctx: LeadCtx, actor: Actor, taskId: string): Promise<Result> {
  const r = await ctx.mutate((d) => {
    const task = findTask(d, taskId);
    notBusy(task);
    if (task.state !== "paused") throw new LeadRefusal("TASK_NOT_ACTIVE", "Only a paused task can be resumed.");
    task.state = "working";
    ctx.idleTold.delete(task.id);
    hist(task, ctx.now(), "task_resumed", "Task resumed.");
    return { id: task.id, title: task.title };
  });
  if (actor === "user") ctx.event("user_changed_task", { t: r.title, verb: "resumed" }, [r.id]);
  ctx.outbox.drainAll();
  return {};
}

export async function renameTask(ctx: LeadCtx, actor: Actor, taskId: string, title: string, short?: string): Promise<Result> {
  const r = await ctx.mutate((d) => {
    const task = findTask(d, taskId);
    unfinished(task);
    task.title = title;
    task.short = short ?? shortTitle(title);
    hist(task, ctx.now(), "task_renamed", "Task renamed.");
    return { id: task.id, title };
  });
  if (actor === "user") ctx.event("user_changed_task", { t: r.title, verb: "renamed" }, [r.id]);
  return {};
}

export async function dropGoal(ctx: LeadCtx, actor: Actor, goalId: string, taskId?: string): Promise<Result> {
  const r = await ctx.mutate((d) => {
    const { task, goal } = findGoal(d, goalId);
    if (taskId !== undefined && task.id !== taskId) throw new LeadRefusal("UNKNOWN_GOAL", `There is no goal ${goalId} on this task.`);
    unfinished(task);
    if (actor === "lead" && task.state === "draft" && task.backlog?.confirmed !== undefined) {
      throw new LeadRefusal("ITEM_CONFIRMED", "The user confirmed this backlog item. Change it through update_backlog.");
    }
    if (goal.state === "done") throw new LeadRefusal("GOAL_FINISHED", "A goal that is done cannot be dropped.");
    if (goal.proof.kind === "merge") notBusy(task);
    const at = ctx.now();
    goal.state = "dropped";
    hist(task, at, "goal_dropped", `Goal dropped: ${goal.title}`, goal.id);
    // Without its goal nothing is opening the pull request, so the branch waits for another tap.
    if (goal.proof.kind === "pull_request") failPublish(d, goal.proof.landingId, at);
    // Dropping the last open goal leaves nothing to wait for, so the task is done.
    let finished: { ready?: string; replan: boolean } | undefined;
    if (task.state === "working" && finishIfAllDone(task, at, "Remaining goals were dropped.")) {
      // Cards and a failed merge attempt belonged to goals that are no longer
      // wanted; the git-settings card is about the repository, not a goal.
      resolveNeedsYou(
        d,
        at,
        (n) =>
          n.taskId === task.id &&
          ((n.kind === "base_blocked" && n.detail?.reason !== "git_settings_changed") || n.kind === "final_check_blocked"),
      );
      if (task.integration && task.integration.state !== "merged") task.integration = { base: task.integration.base, state: "pending" };
      delete task.finalCheck;
      finished = {
        ready: settleLanding(d, task.base?.landingId, at).ready,
        replan: task.mergeAfterDone || goal.proof.kind === "pull_request" ? false : onTaskFinishedForBacklog(d, task, at),
      };
    }
    return { id: task.id, title: task.title, goal: goal.title, finished };
  });
  if (actor === "user") ctx.event("user_changed_task", { t: r.title, verb: "dropped a goal from" }, [r.id]);
  if (r.finished) {
    const doneLine = LEAD_EVENT.task_done({ t: r.title });
    ctx.eventLine(r.finished.replan ? `${doneLine}${TASK_DONE_REPLAN_TAIL}` : doneLine, [r.id]);
    if (r.finished.ready) ctx.event("landing_ready", { branch: r.finished.ready }, [r.id]);
    await assignSlots(ctx);
  }
  return {};
}

// ---------------------------------------------------------------------------
// Cancel
// ---------------------------------------------------------------------------

/** Commits on a worker branch that are not on the base, and copies with uncommitted work. */
export async function unmergedWork(ctx: LeadCtx, task: LeadTask): Promise<{ commits: number; branches: string[]; dirty: number }> {
  // With no base the copy is compared against the commit the project folder is on.
  const ref = task.integration?.base ?? "HEAD";
  const branches: string[] = [];
  let commits = 0;
  let dirty = 0;
  for (const w of ctx.read().workers.filter((x) => x.taskId === task.id)) {
    if (w.branch) {
      const n = await gitOut(ctx, ctx.projectPath, ["rev-list", "--count", `${ref}..${w.branch}`]);
      const count = n === null ? 0 : Number.parseInt(n, 10) || 0;
      if (count > 0) { commits += count; branches.push(w.branch); }
    }
    const path = w.profile.checkoutPath;
    const status = await gitOut(ctx, path, ["status", "--porcelain=v1", "-uall"]);
    if (status !== null && status.length > 0) dirty += 1;
  }
  return { commits, branches, dirty };
}

export async function cancelTask(ctx: LeadCtx, actor: Actor, input: { taskId: string; confirmed: boolean }): Promise<Result> {
  const before = findTask(ctx.read(), input.taskId);
  unfinished(before);
  notBusy(before);

  if (actor === "lead") {
    const u = await unmergedWork(ctx, before);
    await ctx.mutate((d) => {
      const t = findTask(d, input.taskId);
      if (!openNeedsYou(d, (n) => n.kind === "cancel_confirm" && n.taskId === t.id)) {
        raiseNeedsYou(d, ctx.now(), {
          taskId: t.id,
          kind: "cancel_confirm",
          detail: {
            commits: u.commits,
            branches: u.branches.join(", ").slice(0, 500),
            ...(before.integration?.base ? { base: before.integration.base } : {}),
          },
        });
      }
    });
    throw new LeadRefusal("NEEDS_CONFIRM", "Cancelling needs the user's confirmation. The user was asked.", {
      commits: u.commits,
      branches: u.branches,
      ...(before.integration?.base ? { base: before.integration.base } : {}),
    });
  }

  if (!input.confirmed) {
    const u = await unmergedWork(ctx, before);
    if (u.commits > 0 || u.dirty > 0) return { needsConfirm: true, commits: u.commits, branches: u.branches, ...(before.integration?.base ? { base: before.integration.base } : {}) };
  }

  const attemptId = randomUUID();
  const claim = await ctx.mutate(
    (d) => {
      const t = findTask(d, input.taskId);
      unfinished(t);
      notBusy(t);
      t.busy = { op: "cancel_task", attemptId, since: ctx.now() };
      const ids = d.workers.filter((w) => w.taskId === t.id && !w.gone);
      for (const w of d.workers.filter((x) => x.taskId === t.id)) w.wantRunning = false;
      return ids.map((w) => w.sessionId);
    },
    { durable: true },
  );
  await stopWorkerSessions(ctx, claim);
  const ready = await ctx.mutate((d): string | undefined => {
    const t = d.tasks.find((x) => x.id === input.taskId);
    if (!t || t.busy?.attemptId !== attemptId) return undefined;
    const at = ctx.now();
    delete t.busy;
    t.state = "cancelled";
    t.finishedAt = at;
    delete t.hold;
    withdrawApprovals(d, at, (a) => a.taskId === t.id);
    resolveNeedsYou(d, at, (n) => n.taskId === t.id);
    ctx.idleTold.delete(t.id);
    hist(t, at, "task_cancelled", "Task cancelled. Copies and branches are kept.");
    // A task that was opening the pull request gives the branch back as ready.
    // Settling would read its cancelled work as no merged member and demote the branch.
    const publishing = d.landings.find((l) => l.state === "publishing" && l.publish?.taskId === t.id);
    if (publishing) {
      failPublish(d, publishing.id, at);
      return undefined;
    }
    return settleLanding(d, t.base?.landingId, at).ready;
  });
  ctx.event("user_changed_task", { t: before.title, verb: "cancelled" }, [before.id]);
  if (ready) ctx.event("landing_ready", { branch: ready }, [before.id]);
  await assignSlots(ctx);
  return { cancelled: true };
}

/** Stops sessions the bridge itself decided to stop, so their exit raises nothing. */
export async function stopWorkerSessions(
  ctx: LeadCtx,
  ids: readonly string[],
  why = "the agent was stopped",
): Promise<void> {
  // Before the stop, so the history names who stopped it rather than the bare
  // stop the session manager reports afterwards.
  for (const id of ids) await withdrawStoppedWorkerQuestions(ctx, id, why);
  for (const id of ids) ctx.bridgeStopped.add(id);
  await Promise.all(
    ids.map(async (id) => {
      try {
        await ctx.deps.sessions.stop(id);
      } catch (err) {
        ctx.deps.reportError(err, "lead:stopWorkerSessions");
      }
    }),
  );
}

// ---------------------------------------------------------------------------
// Proof (report and commands arms; the runner is separate)
// ---------------------------------------------------------------------------

const PR_LINK_TEXT = "Quote the pull request link from the agent's report.";

/** The first https link in the quoted report line, so a pull request task finishes only on a real one. */
function pullRequestUrl(citation: string): string {
  for (const word of citation.split(/\s+/)) {
    const raw = word.replace(/^[<(\[]+|[>)\].,;]+$/g, "");
    try {
      const u = new URL(raw);
      if (u.protocol === "https:" && raw.length <= 500) return raw;
    } catch {
      // not a link
    }
  }
  throw new LeadRefusal("PR_LINK_MISSING", PR_LINK_TEXT);
}

/** Done only counts once the branch is on the remote at the finished work. */
async function requirePushed(ctx: LeadCtx, landingId: string): Promise<void> {
  const l = ctx.read().landings.find((x) => x.id === landingId);
  const pub = l?.publish;
  if (!l || !pub) throw new LeadRefusal("NOT_PUSHED", "Antgrid has no record of the user's Create PR tap for this task.");
  const notPushed = new LeadRefusal(
    "NOT_PUSHED",
    `${l.branch} is not on ${pub.remote} at the finished work yet. Ask the agent to send it, then try again.`,
  );
  let r: { exitCode: number; stdout: string };
  try {
    r = await runGitRemote(ctx.projectPath, ["ls-remote", "--heads", "--", pub.remote, `refs/heads/${l.branch}`], LS_REMOTE_TIMEOUT_MS);
  } catch {
    throw notPushed;
  }
  const sha = r.exitCode === 0 ? r.stdout.trim().split(/\s+/)[0] : undefined;
  if (!sha || sha !== pub.tipSha) throw notPushed;
}

/** Marks the task done when every live goal is. The caller settles the landing and the backlog. */
function finishIfAllDone(task: LeadTask, at: number, summary: string): boolean {
  const live = task.goals.filter((g) => g.state !== "dropped");
  if (live.length === 0 || !live.every((g) => g.state === "done")) return false;
  task.state = "done";
  task.finishedAt = at;
  task.doneSummary = summary.slice(0, 120);
  hist(task, at, "task_done", "Task done.");
  return true;
}

export async function markGoalDone(
  ctx: LeadCtx,
  actor: Actor,
  input: { goalId: string; summary: string; citation?: string },
): Promise<Result> {
  if (actor !== "lead") throw new LeadRefusal("NOT_THE_LEAD", "Only the lead marks goals done.");
  const { task, goal } = findGoal(ctx.read(), input.goalId);
  unfinished(task);
  notBusy(task);
  if (goal.state === "done") throw new LeadRefusal("GOAL_FINISHED", "This goal is already done.");
  if (goal.state === "dropped") throw new LeadRefusal("GOAL_FINISHED", "This goal was dropped.");
  const proof = goal.proof;
  if (proof.kind === "merge") {
    throw new LeadRefusal("MERGE_GOAL_BRIDGE_OWNED", "The merge goal is completed by Antgrid when you call integrate.");
  }

  const state = ctx.read();
  const workers = state.workers.filter((w) => w.taskId === task.id && !w.gone && (w.goalIds.includes(goal.id) || proof.kind === "report" || proof.kind === "pull_request"));
  let citation: string | undefined;
  let proofText: string | undefined;
  let prUrl: string | undefined;
  if (proof.kind === "report" || proof.kind === "pull_request") {
    if (!input.citation) throw new LeadRefusal("CITATION_NOT_FOUND", "Quote the agent's own report in `citation`.");
    if (proof.kind === "pull_request") prUrl = pullRequestUrl(input.citation);
    const hay = workers.flatMap((w) => ctx.reports.get(w.sessionId) ?? []);
    if (!checkCitation(input.citation, hay)) {
      throw new LeadRefusal("CITATION_NOT_FOUND", "The citation is not in any agent's report. Quote it verbatim.");
    }
    citation = input.citation;
    if (proof.kind === "pull_request") await requirePushed(ctx, proof.landingId);
  } else {
    await refreshFreshness(ctx, task.id);
    const w = workers.find((x) => x.goalIds.includes(goal.id));
    const tip = w ? await gitOut(ctx, w.profile.checkoutPath, ["rev-parse", "HEAD"]) : null;
    const noEvidence = async (message: string): Promise<never> => {
      const key = `${goal.id}`;
      const repeat = tip !== null && ctx.noProofSeen.get(key) === tip;
      if (tip !== null) ctx.noProofSeen.set(key, tip);
      if (repeat) {
        await ctx.mutate((d) => {
          if (!openNeedsYou(d, (n) => n.kind === "no_proof" && n.goalId === goal.id)) {
            raiseNeedsYou(d, ctx.now(), { taskId: task.id, goalId: goal.id, kind: "no_proof" });
          }
        });
      }
      throw new LeadRefusal("PROOF_MISSING", message);
    };
    const current = findGoal(ctx.read(), goal.id).goal;
    const check = await checkGoal(ctx, current);
    const command = check.culprit?.command ?? "";
    if (check.verdict === "missing") {
      return noEvidence(`Goal "${goal.title}" has no passing, clean proof for "${command}". Call run_proof first.`);
    }
    if (check.verdict === "stale") {
      const row = check.culprit?.row;
      throw new LeadRefusal(
        "PROOF_STALE",
        `The proof for "${command}" is from ${(row?.sha ?? "").slice(0, 7)}, but branch ${row?.branch ?? "its branch"} has moved. Call run_proof again.`,
      );
    }
    proofText = joinProofLine(check.rows);
  }

  const done = await ctx.mutate((d) => {
    const found = findGoal(d, goal.id);
    unfinished(found.task);
    const at = ctx.now();
    found.goal.state = "done";
    found.goal.doneAt = at;
    found.goal.proofLine = (proofText ?? input.summary).slice(0, 120);
    if (citation !== undefined) found.goal.citation = citation;
    hist(found.task, at, "goal_done", `Goal done: ${found.goal.title}`, goal.id);
    // The pull request is the whole point of this goal, so the branch is published
    // as soon as its link is proven, whatever else the task still holds open.
    const pr = found.goal.proof.kind === "pull_request" && prUrl !== undefined ? found.goal.proof.landingId : undefined;
    if (pr !== undefined) finishPublish(d, pr, prUrl!, at);
    const opened = pr !== undefined ? d.landings.find((l) => l.id === pr)?.branch : undefined;
    if (finishIfAllDone(found.task, at, input.summary)) {
      ctx.idleTold.delete(found.task.id);
      // A task reopened for its pull request already had its branch settled and its backlog re-planned once.
      const settled: { ready?: string } = pr === undefined ? settleLanding(d, found.task.base?.landingId, at) : {};
      const replan = pr !== undefined || found.task.mergeAfterDone ? false : onTaskFinishedForBacklog(d, found.task, at);
      return { finished: found.task.title, id: found.task.id, replan, ready: settled.ready, opened, prUrl, proofLine: found.goal.proofLine ?? "" };
    }
    if (opened !== undefined && prUrl !== undefined) return { id: found.task.id, opened, prUrl, proofLine: found.goal.proofLine ?? "" };
    return { proofLine: found.goal.proofLine ?? "" };
  });
  ctx.noProofSeen.delete(goal.id);
  if (done.finished) {
    const doneLine = LEAD_EVENT.task_done({ t: String(done.finished) });
    ctx.eventLine(done.replan ? `${doneLine}${TASK_DONE_REPLAN_TAIL}` : doneLine, [done.id!]);
    if (done.ready) ctx.event("landing_ready", { branch: done.ready }, [done.id!]);
    await assignSlots(ctx);
  }
  if (done.opened && done.prUrl) ctx.event("pr_opened", { branch: done.opened, url: done.prUrl }, [done.id!]);
  return { done: true, proofLine: done.proofLine };
}

// ---------------------------------------------------------------------------
// get_state: the Lead's one read of everything
// ---------------------------------------------------------------------------

const DIRTY_FILES_MAX = 50;

async function workerFacts(ctx: LeadCtx, state: LeadStoreState, task: LeadTask, w: LeadStoreState["workers"][number]) {
  const base = task.integration?.base;
  const cwd = w.profile.checkoutPath;
  const [head, counts, status] = await Promise.all([
    ctx.git(cwd, ["rev-parse", "HEAD"]),
    base ? ctx.git(cwd, ["rev-list", "--left-right", "--count", `${base}...HEAD`]) : Promise.resolve(undefined),
    ctx.git(cwd, ["status", "--porcelain=v1", "-uall"]),
  ]);
  let behind = 0;
  let ahead = 0;
  if (counts && counts.exitCode === 0) {
    const [b, a] = counts.stdout.trim().split(/\s+/);
    behind = Number.parseInt(b ?? "0", 10) || 0;
    ahead = Number.parseInt(a ?? "0", 10) || 0;
  }
  const gitFailed = head.exitCode === -1 || status.exitCode === -1;
  const dirtyFiles = status.exitCode === -1
    ? ["?"]
    : status.stdout.split("\n").filter((l) => l.length > 0).slice(0, DIRTY_FILES_MAX).map((l) => l.slice(3));
  const report = ctx.reports.get(w.sessionId);
  return {
    gitFailed,
    worker: {
      workerId: w.sessionId,
      goalIds: w.goalIds,
      tool: w.tool,
      branch: w.branch,
      headSha: head.exitCode === 0 ? head.stdout.trim() : null,
      aheadOfBase: ahead,
      behindBase: behind,
      dirtyFiles,
      ...(report && report.length > 0 && w.lastReportAt !== undefined
        ? { lastReport: { at: w.lastReportAt, text: report[report.length - 1]! } }
        : {}),
      running: ctx.deps.sessions.isRunning(w.sessionId),
      wantRunning: w.wantRunning,
      inControl: w.inControl !== undefined,
    },
  };
}

export async function getState(ctx: LeadCtx): Promise<Result> {
  const state = ctx.read();
  const tasks = [];
  for (const task of state.tasks.filter((t) => t.closedAt === undefined && !isOpenItem(t)).sort((a, b) => a.order - b.order)) {
    const facts = await Promise.all(
      state.workers.filter((w) => w.taskId === task.id && !w.gone).map((w) => workerFacts(ctx, state, task, w)),
    );
    const anyFailed = facts.some((f) => f.gitFailed);
    // Read live and never written: reopening a goal is done at a turn end, at
    // return_to_lead, and by mark_goal_done and integrate. Once a merge is
    // running or landed the proof is of the commit that merged.
    const merging = task.integration?.state === "running" || task.integration?.state === "merged";
    const fresh = new Map<string, boolean>();
    for (const g of task.goals) {
      if (g.state !== "done") continue;
      const live = g.proof.kind === "commands" && !g.waived && !merging;
      fresh.set(g.id, !anyFailed && (!live || (await checkGoal(ctx, g)).verdict === "fresh"));
    }
    tasks.push({
      id: task.id,
      title: task.title,
      state: task.state,
      order: task.order,
      ...(task.busy ? { busy: task.busy.op } : {}),
      ...(task.integration ? { integration: task.integration.state } : {}),
      ...(task.mergeAfterDone ? { mergeAfterDone: true } : {}),
      ...(isUnmergedDone(task, state.landings) ? { notMerged: true } : {}),
      goals: task.goals.map((g) => ({
        id: g.id,
        title: g.title,
        state: g.state,
        proof: g.proof,
        dependsOn: g.dependsOn,
        evidenceFresh: fresh.get(g.id) ?? false,
      })),
      allowedCommands: task.allowedCommands.map((a) => a.command),
      approvedCommands: task.approvedCommands.map((a) => a.command),
      ...(task.hold ? { hold: task.hold } : {}),
      stall: {
        noProgressTurnEnds: task.stall.noProgressTurnEnds,
        stalls: task.stall.stalls,
        waitingForChangeOfCourse: ctx.stall.sendGateClosed(task.stall),
        ...(task.stall.course ? { lastCourse: task.stall.course.lever } : {}),
      },
      now: task.now ? { text: task.now.text, by: task.now.by, at: task.now.at } : null,
      decisions: liveDecisionsFor(state, task.id).map(decisionView),
      leadQuestions: leadCards(state, task.id),
      ...(task.wake ? { wake: { dueAt: task.wake.dueAt, note: task.wake.note } } : {}),
      ...(task.research ? { research: true } : {}),
      afterTaskIds: task.afterTaskIds,
      workers: facts.map((f) => f.worker),
      openApprovals: state.approvals
        .filter((a) => a.taskId === task.id && a.state === "open")
        .map((a) => ({ id: a.id, command: a.command, state: a.state })),
      base: taskBaseBranch(task)
        ? { branch: taskBaseBranch(task)!, by: task.base?.by ?? "default", ...(task.base?.landingId ? { landingId: task.base.landingId } : {}) }
        : null,
      // Ids only: the question text reaches the Lead inside a fenced report.
      openQuestions: state.needsYou
        .filter((n) => !n.resolvedAt && n.kind === "worker_question" && n.taskId === task.id)
        .map((n) => ({ needsYouId: n.id, workerId: n.workerId, since: n.since, waitsOn: n.waitsOn ?? "user" })),
    });
  }
  const items = openBacklogItems(state).map((t) => {
    const b = t.backlog!;
    const dep = firstUnfinishedDep(state, t);
    const itemState = b.suggested !== undefined && b.confirmed === undefined ? "suggested" : b.needsOk !== undefined ? "needs_ok" : "up_next";
    return {
      id: t.id,
      position: positionOf(state, t.id),
      title: t.title,
      source: b.source,
      state: itemState,
      handPlaced: b.handPlaced,
      afterTaskIds: t.afterTaskIds,
      ready: itemReady(state, t),
      ...(dep ? { blockedBy: dep.title } : {}),
      ...(b.confirmed ? { confirmedAt: b.confirmed.at } : {}),
      goals: t.goals.filter((g) => g.state !== "dropped").map((g) => ({ title: g.title })),
      commands: t.allowedCommands.map((c) => c.command),
    };
  });
  const bl = state.backlog;
  const lead = state.lead;
  return {
    nowMs: ctx.now(),
    lead: lead
      ? {
          concurrency: lead.concurrency,
          workerMode: lead.workerMode,
          status: lead.status,
          ...(lead.unavailable ? { unavailable: { reason: lead.unavailable.reason, resetsAt: lead.unavailable.resetsAt ?? null } } : {}),
        }
      : null,
    tasks,
    projectDecisions: projectDecisions(state).map(decisionView),
    unusedDecisions: unusedDecisions(state).map(decisionView),
    chatQuestions: leadCards(state, null),
    untriagedMessages: state.userMessages
      .filter((m) => (m.via === "chat" || m.via === "add_to_task") && (m.triage === undefined || m.triage.notThisAt !== undefined))
      .slice(-30)
      .map((m) => ({ id: m.id, at: m.at, taskId: m.taskId, text: m.text })),
    landings: state.landings.map((l) => ({
      id: l.id,
      branch: l.branch,
      from: l.from,
      state: l.state,
      taskIds: landingMembers(state, l.id).map((t) => t.id),
      remote: l.remote ?? null,
      ...(l.publish?.prUrl ? { prUrl: l.publish.prUrl } : {}),
    })),
    backlog: {
      keepGoing: bl.keepGoing,
      keepGoingWaits: keepGoingWaits(state, ctx.leadAvailable()),
      ...(bl.replanPending ? { replanPendingFor: bl.replanPending.taskId } : {}),
      ...(bl.plans.find((p) => p.status === "waiting") ? { waitingPlanId: bl.plans.find((p) => p.status === "waiting")!.id } : {}),
      imports: bl.imports.map((i) => ({ path: i.path, at: i.at })),
      suggestionsWaiting: items.filter((i) => i.state === "suggested").length,
      recentlyDismissed: state.tasks
        .filter((t) => t.backlog?.dropped !== undefined)
        .sort((a, b) => b.backlog!.dropped!.at - a.backlog!.dropped!.at)
        .slice(0, 10)
        .map((t) => t.title),
      items,
    },
    unboundMessages: state.userMessages
      .filter((m) => m.taskId === null && m.via === "chat")
      .slice(-30)
      .map((m) => ({ id: m.id, at: m.at, text: m.text })),
  };
}

function decisionView(d: LeadStoreState["decisions"][number]) {
  return {
    id: d.id,
    text: d.text,
    quote: d.quote,
    ...(d.why ? { why: d.why.quote } : {}),
    scopeBy: d.scopeBy,
    at: d.at,
  };
}

/** Open cards the Lead itself raised, for one task or (null) for the chat. */
function leadCards(state: LeadStoreState, taskId: string | null) {
  return state.needsYou
    .filter((n) => n.resolvedAt === undefined && n.kind === "lead_question" && n.ask !== undefined && n.taskId === taskId)
    .map((n) => ({
      needsYouId: n.id,
      since: n.since,
      questions: n.ask!.questions.map((q) => ({ id: q.id, text: q.text, options: q.options.map((o) => o.label) })),
    }));
}

// ---------------------------------------------------------------------------
// App actions: chat and drafts
// ---------------------------------------------------------------------------

export function requireLeadOpen(state: LeadStoreState): void {
  if (!state.lead || state.lead.status === "closed") {
    throw new LeadRefusal("LEAD_NOT_OPEN", "The lead is not open.");
  }
}

export async function say(
  ctx: LeadCtx,
  actor: Actor,
  input: { text: string; targetTaskId?: string; replyToTaskId?: string },
): Promise<Result> {
  requireUser(actor, "write in the lead chat");
  const target = input.targetTaskId ?? input.replyToTaskId;
  const out = await ctx.mutate((d) => {
    requireLeadOpen(d);
    const task = target !== undefined ? findTask(d, target) : undefined;
    if (task) unfinished(task);
    const at = ctx.now();
    const id = recordUserText(d, at, input.text, "chat", task?.id ?? null, task ? "explicit" : null);
    // A message the owner types is the one thing that brings an unavailable Lead back.
    const u = d.lead?.unavailable;
    let woke = false;
    if (u && u.wokenAt === undefined) {
      u.wokenAt = at;
      woke = true;
    }
    if (task) ctx.idleTold.delete(task.id);
    return { id, text: input.text, title: task?.title, woke };
  });
  if (out.woke) {
    ctx.leadHeld = false;
    ctx.leadFailures = 0;
  }
  ctx.queueUser(out.id, renderLeadUser({ messageId: out.id, text: out.text, ...(out.title ? { taskTitle: out.title } : {}) }));
  return { messageId: out.id };
}

export async function rebindMessage(
  ctx: LeadCtx,
  actor: Actor,
  input: { userMessageId: string; taskId: string | null },
): Promise<Result> {
  requireUser(actor, "move a message");
  const out = await ctx.mutate((d) => {
    const m = messageById(d, input.userMessageId);
    const from = m.taskId ? d.tasks.find((t) => t.id === m.taskId) : undefined;
    const to = input.taskId !== null ? findTask(d, input.taskId) : undefined;
    if (from && from.firstMessageId === m.id && from.state !== "draft" && from.id !== to?.id) {
      throw new LeadRefusal("INVALID_ARGUMENT", "This message started a task, so it cannot move away from it.");
    }
    const at = ctx.now();
    const before = [m.taskId, ...(m.alsoTaskIds ?? [])].filter((x): x is string => x !== null);
    m.taskId = to?.id ?? null;
    m.binding = "user_rebind";
    delete m.alsoTaskIds;
    followMessageDecisions(d, m.id, to?.id ?? null);
    const touched = new Set<string>(before);
    if (to) touched.add(to.id);
    // A draft nothing cites any more has nothing left to start once the
    // message leaves, so it goes in the same write: a second request from the
    // app could lose the race with another device's Start.
    for (const id of before) {
      const t = d.tasks.find((x) => x.id === id);
      if (!t || t.id === to?.id || t.state !== "draft") continue;
      if (d.userMessages.some((x) => citesTask(x, t.id) && x.via !== "plan_ok")) continue;
      if (t.backlog) {
        t.state = "cancelled";
        t.finishedAt = at;
        t.closedAt = at;
        t.backlog.dropped = { at, by: "bridge", reason: "Its message moved to another task" };
      } else {
        d.tasks = d.tasks.filter((x) => x.id !== t.id);
      }
      releaseTaskDecisions(d, t.id);
      resolveLeadQuestionsFor(d, at, t.id);
      dropEmptyProposedLanding(d, t.base?.landingId);
    }
    for (const id of touched) ctx.idleTold.delete(id);
    if (to) hist(to, at, "message_rebound", "A message was moved to this task.");
    return {
      from: from?.title ?? "",
      t: to?.title ?? "",
      ids: [...touched].filter((id) => d.tasks.some((t) => t.id === id)),
      workers: workersToSync(d, [...touched]).map((w) => w.sessionId),
    };
  });
  ctx.event("message_rebound", { from: out.from, t: out.t }, out.ids);
  await syncWorkerDecisions(ctx, out.workers);
  return {};
}

export type StartedBy = { kind: "user" | "keep_going" | "message"; userMessageId?: string };

export async function startTask(ctx: LeadCtx, actor: Actor, input: { taskId: string; digest?: string }): Promise<Result> {
  requireUser(actor, "start a task");
  return startTaskAs(ctx, actor, input.taskId, { kind: "user" }, input.digest);
}

function notWaitingOnOk(t: LeadTask, by: StartedBy): void {
  if (t.backlog?.needsOk !== undefined) {
    throw new LeadRefusal("NEEDS_OK", "The user has to OK this item's change before it starts.");
  }
  if (by.kind !== "user" && t.backlog?.confirmed === undefined) {
    throw new LeadRefusal("NOT_CONFIRMED", "The user has not confirmed this item.");
  }
}

export async function startTaskAs(ctx: LeadCtx, actor: Actor, taskId: string, by: StartedBy, digest?: string): Promise<Result> {
  if (by.kind === "user") requireUser(actor, "start a task");
  else if (actor !== "lead") throw new LeadRefusal("NOT_THE_LEAD", "Only the lead starts a task this way.");
  const draft = findTask(ctx.read(), taskId);
  if (draft.state !== "draft") throw new LeadRefusal("TASK_NOT_DRAFT", "This task has already started.");
  // Checked before git so a changed card never costs a cut branch; the lock check below is the one that decides.
  if (digest !== undefined && digest !== draftDigest(draft)) throw new LeadRefusal("DRAFT_CHANGED", DRAFT_CHANGED_TEXT);
  notWaitingOnOk(draft, by);
  if (by.kind === "message") {
    const m = by.userMessageId !== undefined ? ctx.read().userMessages.find((x) => x.id === by.userMessageId) : undefined;
    if (!m || !authorizes(m)) throw new LeadRefusal("INVALID_ARGUMENT", "Start only on a message the user typed.");
  }

  // Git stays outside the store lock; the new branch is cut before the base check so a name that now exists leaves a draft.
  const landing = draft.base?.landingId ? ctx.read().landings.find((l) => l.id === draft.base!.landingId) : undefined;
  let cut: { branch: string; from: string; created: boolean } | undefined;
  if (landing && (landing.state === "proposed" || landing.state === "cutting")) {
    requireLeadOpen(ctx.read());
    cut = await cutLanding(ctx, landing.id);
  }
  const pick = draft.base?.branch ?? (await defaultBase(ctx));
  if (pick && !(await localBranchExists(ctx, pick))) {
    throw new LeadRefusal("BASE_NOT_FOUND", `Branch ${pick} no longer exists. The user can pick another branch on the draft card.`);
  }
  if (!pick && !isReportOnly(draft)) throw new LeadRefusal("BASE_REQUIRED", BASE_REQUIRED_TEXT);
  const title = await ctx.mutate((d) => {
    requireLeadOpen(d);
    const t = findTask(d, taskId);
    if (t.state !== "draft") throw new LeadRefusal("TASK_NOT_DRAFT", "This task has already started.");
    if (digest !== undefined && digest !== draftDigest(t)) throw new LeadRefusal("DRAFT_CHANGED", DRAFT_CHANGED_TEXT);
    notWaitingOnOk(t, by);
    if ((t.base?.branch ?? null) !== (draft.base?.branch ?? null)) throw new LeadRefusal("TASK_BUSY", "The task changed while it was starting. Try again.");
    if (!pick && !isReportOnly(t)) throw new LeadRefusal("BASE_REQUIRED", BASE_REQUIRED_TEXT);
    const at = ctx.now();
    let startedBy: StartedBy = by;
    if (by.kind === "user" && t.backlog && t.backlog.confirmed === undefined) {
      // The tap OKs the card's text, commands included, so that OK is what authorizes the goals and commands.
      const okId = recordPlanOk(d, at, renderOkText(t), t.id);
      for (const g of t.goals) g.sourceMessageId = okId;
      t.allowedCommands = t.allowedCommands.map((a) => ({ ...a, sourceMessageId: okId }));
      t.backlog.confirmed = { at, by: "card", okMessageId: okId };
      delete t.backlog.suggested;
      startedBy = { kind: "user", userMessageId: okId };
    }
    beginTask(d, t, at, startedBy, pick ?? undefined);
    ctx.idleTold.delete(t.id);
    return t.title;
  });
  if (cut?.created) ctx.event("branch_cut", { branch: cut.branch, from: cut.from, t: title }, [taskId]);
  await assignSlots(ctx);
  const after = findTask(ctx.read(), taskId);
  if (after.state === "queued") ctx.event("task_queued", { t: title, reason: after.now?.text ?? "waiting for a slot" }, [taskId]);
  return { state: after.state };
}

export async function discardDraft(ctx: LeadCtx, actor: Actor, input: { taskId: string }): Promise<Result> {
  requireUser(actor, "discard a draft");
  const out = await ctx.mutate((d) => {
    const t = findTask(d, input.taskId);
    if (t.state !== "draft") throw new LeadRefusal("TASK_NOT_DRAFT", "This task has already started.");
    const at = ctx.now();
    for (const m of d.userMessages) {
      if (!citesTask(m, t.id) || m.via === "plan_ok") continue;
      if (m.via === "chat" || m.via === "add_to_task") uncite(m, t.id);
    }
    t.state = "cancelled";
    t.finishedAt = at;
    t.closedAt = at;
    if (t.backlog) {
      t.backlog.dropped = { at, by: "user", ...(t.backlog.pending?.drop ? { leadSuggested: t.backlog.pending.drop.why } : {}) };
    }
    releaseTaskDecisions(d, t.id);
    resolveLeadQuestionsFor(d, at, t.id);
    resolveNeedsYou(d, at, (n) => n.taskId === t.id);
    dropEmptyProposedLanding(d, t.base?.landingId);
    ctx.idleTold.delete(t.id);
    return { id: t.id, title: t.title, backlog: t.backlog !== undefined };
  });
  ctx.event("backlog_user_dropped", { t: out.title }, [out.id]);
  await assignSlots(ctx);
  return {};
}

export async function editDraft(
  ctx: LeadCtx,
  actor: Actor,
  input: {
    taskId: string;
    title?: string;
    short?: string;
    goalEdits?: { goalId: string; title: string }[];
    removeGoalIds?: string[];
    removeAllowedCommands?: string[];
    base?: string;
  },
): Promise<Result> {
  requireUser(actor, "edit a draft");
  let stem = "";
  if (input.base !== undefined) {
    if (!branchNameOk(input.base) || !(await localBranchExists(ctx, input.base))) {
      throw new LeadRefusal("BASE_NOT_FOUND", `There is no local branch ${input.base}.`);
    }
    stem = await leadBranchStem(ctx.git, ctx.projectPath);
  }
  await ctx.mutate((d) => {
    const t = findTask(d, input.taskId);
    if (t.state !== "draft") throw new LeadRefusal("TASK_NOT_DRAFT", "This task has already started.");
    const at = ctx.now();
    if (input.base !== undefined) {
      if (d.workers.some((w) => w.branch === input.base) || input.base.startsWith(`${stem}/`)) {
        throw new LeadRefusal("INVALID_ARGUMENT", AGENT_BRANCH_TEXT);
      }
      // The owner's own act, so it needs no quote.
      const old = t.base?.landingId;
      const landing = d.landings.find((l) => l.branch === input.base && (l.state === "open" || l.state === "ready"));
      t.base = { branch: input.base, by: "user", at, ...(landing ? { landingId: landing.id } : {}) };
      if (old !== undefined && old !== landing?.id) dropEmptyProposedLanding(d, old);
    }
    if (input.title !== undefined) {
      t.title = input.title;
      t.short = input.short ?? shortTitle(input.title);
    } else if (input.short !== undefined) {
      t.short = input.short;
    }
    for (const e of input.goalEdits ?? []) {
      const g = t.goals.find((x) => x.id === e.goalId);
      if (!g) throw new LeadRefusal("UNKNOWN_GOAL", `There is no goal ${e.goalId} on this task.`);
      // A retyped goal is the user's own text, so it becomes the quote's source.
      const mid = recordUserText(d, at, e.title, "add_goal", t.id, "explicit");
      g.title = e.title.slice(0, TITLE_MAX);
      g.quote = e.title.slice(0, 500);
      g.sourceMessageId = mid;
    }
    const remove = new Set(input.removeGoalIds ?? []);
    if (remove.size > 0) {
      t.goals = t.goals.filter((g) => !remove.has(g.id));
      for (const g of t.goals) g.dependsOn = g.dependsOn.filter((x) => !remove.has(x));
    }
    if (t.goals.length === 0) throw new LeadRefusal("INVALID_ARGUMENT", "A task needs at least one goal.");
    for (const cmd of input.removeAllowedCommands ?? []) {
      t.allowedCommands = t.allowedCommands.filter((a) => !commandsEqual(a.command, cmd));
      for (const g of t.goals) {
        if (g.proof.kind !== "commands") continue;
        const left = g.proof.commands.filter((c) => !commandsEqual(c, cmd));
        g.proof = left.length > 0 ? { kind: "commands", commands: left } : { kind: "report" };
      }
    }
  });
  return {};
}

export async function addGoalAction(ctx: LeadCtx, actor: Actor, input: { taskId: string; text: string }): Promise<Result> {
  requireUser(actor, "add a goal");
  const out = await ctx.mutate((d) => {
    const t = findTask(d, input.taskId);
    unfinished(t);
    if (t.goals.length >= MAX_GOALS_PER_TASK) throw new LeadRefusal("TASK_FULL", "This task has as many goals as it can hold.");
    const at = ctx.now();
    const mid = recordUserText(d, at, input.text, "add_goal", t.id, "explicit");
    const goal: LeadGoal = {
      id: randomUUID(),
      title: input.text.slice(0, TITLE_MAX),
      ref: `G${t.goals.length + 1}`,
      quote: input.text.slice(0, 500),
      sourceMessageId: mid,
      addedAt: at,
      addedAfterStart: t.startedAt !== undefined,
      dependsOn: [],
      proof: { kind: "report" },
      state: "open",
      evidence: [],
    };
    t.goals.push(goal);
    const attachedTo = attachToSoleWorker(d, t, goal);
    hist(t, at, "goal_added", `Goal added by the user: ${goal.title}`, goal.id);
    ctx.idleTold.delete(t.id);
    return { goalId: goal.id, title: goal.title, quote: goal.quote, t: t.title, id: t.id, started: t.startedAt !== undefined, attachedTo };
  });
  let notTold: string | undefined;
  if (out.attachedTo !== null) {
    const told = await sendToTaskWorker(ctx, out.id, out.attachedTo, renderGoalAdded({ quote: out.quote, proof: { kind: "report" } }));
    if (told.status !== "queued") notTold = told.code ?? told.status;
  }
  // The Lead is told the agent has the goal only when the line was queued for it.
  if (out.started) {
    ctx.event(
      "goal_added_by_user",
      { g: out.title, t: out.t, attached: out.attachedTo !== null && notTold === undefined ? 1 : 0, ...(notTold !== undefined ? { why: notTold } : {}) },
      [out.id],
    );
  }
  return { goalId: out.goalId };
}

export async function addToTask(ctx: LeadCtx, actor: Actor, input: { taskId: string; text: string }): Promise<Result> {
  requireUser(actor, "add to a task");
  const out = await ctx.mutate((d) => {
    requireLeadOpen(d);
    const t = findTask(d, input.taskId);
    unfinished(t);
    if (d.userMessages.filter((m) => citesTask(m, t.id)).length >= MAX_BOUND_MESSAGES) {
      throw new LeadRefusal("TASK_FULL", "This task has as many messages as it can hold. Start a new task.");
    }
    const id = recordUserText(d, ctx.now(), input.text, "add_to_task", t.id, "explicit");
    ctx.idleTold.delete(t.id);
    return { id, title: t.title };
  });
  ctx.queueUser(out.id, renderLeadUser({ messageId: out.id, text: input.text, taskTitle: out.title, clause: "added" }));
  return { messageId: out.id };
}

export async function reopenGoal(ctx: LeadCtx, actor: Actor, input: { goalId: string }): Promise<Result> {
  requireUser(actor, "reopen a goal");
  const out = await ctx.mutate((d) => {
    const { task, goal } = findGoal(d, input.goalId);
    notBusy(task);
    if (goal.state === "open" || goal.state === "active") throw new LeadRefusal("INVALID_ARGUMENT", "This goal is already open.");
    const landing = task.base?.landingId ? d.landings.find((l) => l.id === task.base!.landingId) : undefined;
    if (landing && (landing.state === "publishing" || landing.state === "published")) {
      throw new LeadRefusal("LANDING_PUBLISHED", "This task's branch already has a pull request, so its goals cannot be reopened.");
    }
    const at = ctx.now();
    goal.state = "open";
    goal.reopenedAt = at;
    delete goal.doneAt;
    delete goal.proofLine;
    delete goal.citation;
    delete goal.waived;
    delete goal.proofRun;
    hist(task, at, "goal_reopened", `Goal reopened: ${goal.title}`, goal.id);
    // The merge and its checks belonged to the goals as they were.
    if (task.integration) task.integration = { base: task.integration.base, state: "pending" };
    delete task.finalCheck;
    for (const g of task.goals) {
      if (g.proof.kind === "merge" && g.state === "done") {
        g.state = "open";
        g.reopenedAt = at;
        delete g.doneAt;
        delete g.proofLine;
      }
    }
    resolveNeedsYou(d, at, (n) => n.taskId === task.id && (n.kind === "base_blocked" || n.kind === "final_check_blocked" || n.kind === "cleanup_held"));
    if (task.state === "done") {
      task.state = "queued";
      delete task.finishedAt;
      delete task.doneSummary;
      delete task.doneWithoutProof;
      hist(task, at, "task_reopened", "Task reopened.");
    }
    settleLanding(d, task.base?.landingId, at);
    ctx.idleTold.delete(task.id);
    return { t: task.title, g: goal.title, id: task.id };
  });
  await assignSlots(ctx);
  ctx.event("goal_added_by_user", { g: out.g, t: out.t }, [out.id]);
  return {};
}

// ---------------------------------------------------------------------------
// Read actions
// ---------------------------------------------------------------------------

export function getTaskAction(ctx: LeadCtx, input: { taskId: string }): Result {
  const detail = buildLeadTaskDetail(ctx.read(), input.taskId);
  return detail as unknown as Result;
}

export function getEvidenceAction(ctx: LeadCtx, input: { evidenceId: string }): Result {
  const e = ctx.read().evidence.find((x) => x.id === input.evidenceId);
  if (!e) throw new LeadRefusal("INVALID_ARGUMENT", `There is no evidence ${input.evidenceId}.`);
  return e as unknown as Result;
}

export async function undoSafeguard(ctx: LeadCtx, actor: Actor, input: { safeguardId: string }): Promise<Result> {
  requireUser(actor, "undo a safeguard");
  const state = ctx.read();
  const sg = state.tasks.flatMap((t) => t.safeguards).find((s) => s.id === input.safeguardId);
  if (!sg || !sg.snapshotId) throw new LeadRefusal("INVALID_ARGUMENT", "There is nothing to undo for that safeguard.");
  const outcome = await ctx.ledger.undo(sg.snapshotId);
  if (outcome.kind === "unknown") throw new LeadRefusal("INVALID_ARGUMENT", "That safeguard can no longer be undone.");
  if (outcome.kind === "busy") throw new LeadRefusal("TASK_BUSY", "An undo is already running.");
  if (outcome.kind === "already") throw new LeadRefusal("ALREADY_ANSWERED", "That was already undone.", { state: "resolved" });
  await ctx.mutate((d) => {
    for (const t of d.tasks) for (const s of t.safeguards) if (s.id === input.safeguardId) s.undoneAt = ctx.now();
  });
  return { undone: true };
}

export async function resetStore(ctx: LeadCtx, actor: Actor): Promise<Result> {
  requireUser(actor, "reset the store");
  await ctx.resetStore();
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
  const ref = task.integration?.base ?? "HEAD";
  const out: Copy[] = [];
  for (const worker of workers) {
    const cwd = worker.profile.checkoutPath;
    const status = await ctx.git(cwd, ["status", "--porcelain=v1", "-uall"]);
    if (status.exitCode !== 0 || status.stdout.trim().length > 0) {
      out.push({ worker, removable: false, reason: "uncommitted" });
      continue;
    }
    const tip = worker.branch ? await gitOut(ctx, ctx.projectPath, ["rev-parse", worker.branch]) : null;
    const merged = tip ? (await ctx.git(ctx.projectPath, ["merge-base", "--is-ancestor", tip, ref])).exitCode === 0 : false;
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

export async function cleanupCopies(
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
      resolveLeadQuestionsFor(d, at, t.id);
      ctx.idleTold.delete(t.id);
      for (const h of result.held) raiseNeedsYou(d, at, { taskId: t.id, kind: "cleanup_held", detail: { branch: h.branch.slice(0, 200), reason: h.reason.slice(0, 100) } });
    });
    if (cause === "auto") ctx.event("auto_closed", { t: claim.task.title }, [input.taskId]);
    return { removed: result.removed, kept: result.kept };
  } catch (err) {
    await ctx.mutate((d) => {
      const t = d.tasks.find((x) => x.id === input.taskId);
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
