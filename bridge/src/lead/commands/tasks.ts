// Task, goal and chat commands. Every command takes the actor; only "user" may
// record the owner's text, and the writers of it live in user-text.ts, whose
// call sites authorization-feed.test.ts scans.

import { createHash, randomUUID } from "node:crypto";
import { existsSync, realpathSync } from "node:fs";
import { lstat } from "node:fs/promises";
import { basename, dirname, join } from "node:path";
import { logger } from "../../logger";
import { checkCitation, normalizeForCitation } from "../../safety/evidence";
import { clipReport, reportForCitation } from "../report-clip";
import {
  isFinished,
  CLEANUP_HELD_CARD_MS,
  DAY_MS,
  EVIDENCE_TASK_MAX_BYTES,
  LeadRefusal,
  MAX_GOALS_PER_TASK,
  MAX_TASK_DEPS,
  NOW_TEXT_MAX,
  TITLE_MAX,
  WAITING_ON_MAX,
  attachedMessage,
  authorizes,
  citeMessage,
  citesTask,
  heldByOwnerElsewhere,
  inUsersPlace,
  isHandedOver,
  shortTitle,
  workerPlace,
  uncite,
  type ClosePreview,
  type CopyKeptReason,
  type LeadMarkDoneAfterDays,
  type HistoryEvent,
  type LeadApproval,
  type LeadEvidence,
  type LeadGoal,
  type LeadKeptCopies,
  type LeadKeptCopy,
  type LeadNeedsYou,
  type LeadStopKind,
  type LeadStoreState,
  type LeadTask,
  type LeadTaskBase,
  type LeadWorker,
  type LeadQuietPushKind,
  type LeadWorkerMode,
  type ProofSpec,
  type UserMessage,
} from "../contracts";
import { addAnswer, readAnswers, type UndoAnswer } from "../answers";
import { draftDigest } from "../draft-digest";
import { checkDeclaredWait, declaredWaitEnded, declaredWaitFact, deadDep, depBlocked, holdsSlot, queuedCause, slotUsage, slotsText, waitReaches } from "../slots";
import {
  copyCitedEvidence,
  evidenceInboxRoot,
  evidenceStoreDir,
  liveEvidenceIds,
  readEvidenceChunk,
  removeEvidenceFiles,
  removeEvidenceInbox,
  sweepEvidence,
} from "../evidence";
import { isUnfinishedGoal, stopAt, stopBefore, stopStillCounts, unpassedStop, workFollows } from "../stops";
import { firstUnfinishedDep, isOpenItem, keepGoingCandidates } from "../todo-order";
import { workersToSync } from "../decisions";
import { needsYouQuestion } from "../lead-advert";
import { leadBranchStem, taskSlug } from "../branch-names";
import { branchTexts, handedOverBranch, liveBranches, mergedTargets, timerCloseText } from "../done-log";
import { makeTaskRoom, ownsCopy, ring } from "../store";
import { workerModeFor } from "../worker-mode";
import { parseWorktreeList } from "../../worktrees/git-worktree-list";
import { autoCloseDueAt, changesState, cleanupPeriodDays, copyDirty, copyState, notePassStart, setCleanupPeriod, unseenSince } from "../cleanup-rules";
import {
  LEAD_EVENT,
  renderAtStop,
  renderGoalAdded,
  renderGoalDropped,
  renderGoalReplaced,
  renderLeadUser,
  renderNoGoalLeft,
  renderStopRemoved,
  renderStopSet,
} from "../templates";
import { changesView, fileDiff, readChanges, type LeadChanges } from "../changes";
import { buildLeadTaskDetail } from "../wire";
import type { LeadCtx } from "../service";
import { renderOkText, keepGoingPicks, onTaskFinishedForTodos } from "./todos";
import {
  adoptDecisions,
  followMessageDecisions,
  releaseTaskDecisions,
  syncWorkerDecisions,
} from "./decisions";
import { resolveLeadQuestionsFor } from "./ask-user";
import { withdrawStoppedWorkerQuestions } from "./questions";
import { removeEarlierAnswers } from "../earlier-answers";
import { attachSession, endPromise, endWorkers, givenBack, requireUnheld, sessionTool } from "./hand-over";
import { restartWorker } from "./workers";
import { sendToTaskWorker, sendToTaskWorkers, setTriage, type WorkerSendStatus } from "./triage";
import { recordPlanOk, recordUserText } from "./user-text";

export const GOAL_EXPECTS_DEFAULT = "The agent's report says what it did for this goal and how to check it.";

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

/** Why a closed task takes nothing more, with the branch its agent worked on. Whether that branch is still there is not known here. */
function closedTaskText(state: LeadStoreState, t: LeadTask): string {
  const last = state.workers.filter((w) => w.taskId === t.id && w.branch && !isHandedOver(w)).sort((a, b) => b.startedAt - a.startedAt)[0];
  const was = t.state === "done" ? "marked Done" : "cancelled and removed from the list";
  return last
    ? `Task "${t.title}" was ${was}, so it takes no more changes. Its agent worked on the branch ${last.branch}, which is deleted only if its work was already merged. More work needs a new task.`
    : `Task "${t.title}" was ${was}, so it takes no more changes. More work needs a new task.`;
}

/** Nobody is left to run a task whose session the user has back. */
export function refuseReleased(task: LeadTask): void {
  if (task.handOver?.step !== "released") return;
  throw new LeadRefusal("INVALID_ARGUMENT", "The user has this task's session back, so nothing can run the task. They can hand the session over again, which makes a new task.");
}

export function findTask(state: LeadStoreState, taskId: string): LeadTask {
  const t = state.tasks.find((x) => x.id === taskId);
  if (t?.closedAt !== undefined) throw new LeadRefusal("UNKNOWN_TASK", closedTaskText(state, t));
  if (!t) throw new LeadRefusal("UNKNOWN_TASK", `There is no task ${taskId}. Call get_state to see the current ids.`);
  return t;
}

export function findGoal(state: LeadStoreState, goalId: string): { task: LeadTask; goal: LeadGoal } {
  for (const task of state.tasks) {
    const goal = task.goals.find((g) => g.id === goalId);
    if (!goal) continue;
    if (task.closedAt !== undefined) throw new LeadRefusal("UNKNOWN_GOAL", closedTaskText(state, task));
    return { task, goal };
  }
  throw new LeadRefusal("UNKNOWN_GOAL", `There is no goal ${goalId}. Call get_state to see the current ids.`);
}

export function notBusy(task: LeadTask): void {
  if (task.busy) throw new LeadRefusal("TASK_BUSY", "Antgrid is still working on this task. Try again shortly.");
}

export function unfinished(task: LeadTask): void {
  if (isFinished(task)) throw new LeadRefusal("TASK_FINISHED", "This task is finished.");
}

/** A done task still takes a goal (how the work ends is decided after it is done); only a cancelled one is final. */
export function unfinishedForGoal(task: LeadTask): void {
  if (task.state === "cancelled" || task.closedAt !== undefined) throw new LeadRefusal("TASK_FINISHED", "This task is finished and closed.");
}

/** The task's one agent: the newest row that is not gone, running or stopped. A
 *  replacement continues in the predecessor's copy, so the older rows only
 *  matter for what they reported. */
export function currentWorker(d: Pick<LeadStoreState, "workers">, taskId: string): LeadWorker | undefined {
  return d.workers
    .filter((w) => w.taskId === taskId && !w.gone)
    .sort((a, b) => Number(b.wantRunning) - Number(a.wantRunning) || b.startedAt - a.startedAt)[0];
}

export function hist(task: LeadTask, at: number, kind: HistoryEvent["kind"], text: string, goalId?: string): void {
  ring.history(task, { id: randomUUID(), at, kind, text: text.slice(0, 200), ...(goalId ? { goalId } : {}) });
}

/** The Lead's own reason for a goal change on one line, or none: a blank one must not read as a reason.
 *  Every line that shows it supplies its own "because". */
const reasonOf = (because: string | undefined): string | undefined =>
  because?.replace(/\s+/g, " ").trim().replace(/^because\b[\s,:]*/i, "") || undefined;

function withReason(text: string, because: string | undefined): string {
  const full = because !== undefined ? `${text}, because ${because}` : text;
  return full.length > 200 ? `${full.slice(0, 199)}…` : full;
}

/** What each agent of a task was told, as a tool result. */
const toldOf = (sent: readonly WorkerSendStatus[]) =>
  sent.map(({ workerId, status, code }) => ({ workerId, status, ...(code !== undefined ? { code } : {}) }));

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

/** A proven, dropped or replaced goal no longer needs the user to accept it without proof. */
function resolveNoProof(state: LeadStoreState, at: number, goalId: string): void {
  resolveNeedsYou(state, at, (n) => n.kind === "no_proof" && n.goalId === goalId);
}

export function openNeedsYou(state: LeadStoreState, pred: (n: LeadNeedsYou) => boolean): LeadNeedsYou | undefined {
  return state.needsYou.find((n) => n.resolvedAt === undefined && pred(n));
}

/** Only a sign-in failure holds an agent: the user alone can sign in. After an
 *  unknown error the card still shows, but the Lead may resend, restart or hand on. */
export function heldForSignIn(state: LeadStoreState, workerId: string): boolean {
  return openNeedsYou(
    state,
    (n) => n.kind === "worker_failed" && n.workerId === workerId && n.detail?.reason === "sign_in",
  ) !== undefined;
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

/** Null on a detached HEAD. */
export const currentBranch = (ctx: LeadCtx, cwd: string): Promise<string | null> => gitOut(ctx, cwd, ["symbolic-ref", "--short", "HEAD"]);

/** Null when git fails. */
export async function uncommittedCount(ctx: LeadCtx, cwd: string): Promise<number | null> {
  const status = await gitOut(ctx, cwd, ["status", "--porcelain=v1", "-uall"]);
  return status === null ? null : status.split("\n").filter((l) => l.length > 0).length;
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

/** A branch the user named for a task's work is that task's agent's branch too, but it is theirs, not Antgrid's. */
function isNamedNewBranch(state: Pick<LeadStoreState, "tasks">, name: string): boolean {
  return state.tasks.some((t) => t.newBranch?.name === name);
}

/** Names that other live tasks have claimed for their own branch, whether or not their agent has made it yet. */
export function claimedNewBranches(state: Pick<LeadStoreState, "tasks">, exceptTaskId?: string): string[] {
  return state.tasks
    .filter((t) => t.id !== exceptTaskId && t.newBranch !== undefined && t.closedAt === undefined && t.state !== "cancelled")
    .map((t) => t.newBranch!.name);
}

/** A branch a worker row records, unless the user named it. A handed-over session is on a branch of the user's, which stays theirs. */
function isAgentMadeBranch(d: Pick<LeadStoreState, "tasks" | "workers">, name: string): boolean {
  return d.workers.some((w) => w.branch === name && !isHandedOver(w)) && !isNamedNewBranch(d, name);
}

export async function isLeadBranch(ctx: LeadCtx, state: LeadStoreState, name: string, stem?: string): Promise<boolean> {
  if (isAgentMadeBranch(state, name)) return true;
  const s = stem ?? (await leadBranchStem(ctx.git, ctx.projectPath));
  return name.startsWith(`${s}/`);
}

/** A merge or pull-request target is a bare git argument. An agent's branch is a fair target unless another task's agent is writing on it right now. */
export function checkGoalTargets(d: Pick<LeadStoreState, "tasks" | "workers">, goals: readonly { proof: ProofSpec }[], exceptTaskId?: string): void {
  for (const g of goals) {
    const into = g.proof.kind === "report" ? undefined : g.proof.into;
    if (into === undefined) continue;
    if (!branchNameOk(into)) {
      throw new LeadRefusal("BRANCH_NAME_INVALID", `Git can't use "${into.slice(0, 60)}" as a branch name. Pick the branch the user named.`);
    }
    refuseLiveWriter(d, into, exceptTaskId);
  }
}

/** The names Antgrid's agents use, plus any branch an agent made. */
function isAgentBranchName(d: Pick<LeadStoreState, "tasks" | "workers">, name: string): boolean {
  const lower = name.toLowerCase();
  if (lower === "orchestrator" || lower === "antgrid-orchestrator" || lower === "antgrid" || lower.startsWith("antgrid/") || lower.startsWith("antgrid-orchestrator/") || lower.startsWith("orchestrator/")) return true;
  return isAgentMadeBranch(d, name);
}

/** The unfinished task whose agent is still alive on this agent branch, if any. A branch the user named is theirs to stack work on, so it is not guarded. An agent still being started has no worker row yet, so the branch it was given is read from the task's claim. */
export function liveWriterOn(d: Pick<LeadStoreState, "tasks" | "workers">, name: string, exceptTaskId?: string): LeadTask | undefined {
  if (!isAgentBranchName(d, name)) return undefined;
  const w = d.workers.find((x) => x.branch === name && !x.gone && x.taskId !== exceptTaskId);
  const task = w ? d.tasks.find((t) => t.id === w.taskId) : undefined;
  if (task && !isFinished(task) && task.closedAt === undefined) return task;
  return d.tasks.find(
    (t) => t.id !== exceptTaskId && t.busy?.op === "start_worker" && t.busy.branch === name && !isFinished(t) && t.closedAt === undefined,
  );
}

/** For a merge or pull-request target only: a second writer on that branch is a real conflict. A base is read once, so it never refuses (see `liveWriterFact`). */
export function refuseLiveWriter(d: Pick<LeadStoreState, "tasks" | "workers">, name: string, exceptTaskId?: string): void {
  const task = liveWriterOn(d, name, exceptTaskId);
  if (task) {
    throw new LeadRefusal("INVALID_ARGUMENT", `The agent on task "${task.title.slice(0, 60)}" is still working on that branch. It can be a merge target once that task is done or cancelled, or its agent is gone.`);
  }
}

/** A base or a start point is only read when the copy is cut, so a branch another agent is writing is accepted; the Lead is told what the copy will start from. */
export function liveWriterFact(d: Pick<LeadStoreState, "tasks" | "workers">, name: string, exceptTaskId?: string): string | undefined {
  const task = liveWriterOn(d, name, exceptTaskId);
  if (!task) return undefined;
  return `A live agent on task "${task.title.slice(0, 60)}" is writing on ${name}; the new copy starts from what is committed there now, not from that agent's uncommitted work.`;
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
export async function defaultBase(ctx: LeadCtx): Promise<string | null> {
  if (await localBranchExists(ctx, "development")) return "development";
  const head = await currentBranch(ctx, ctx.projectPath);
  return head !== null && branchNameOk(head) ? head : null;
}

const NO_BRANCH_TEXT =
  "A task without a branch changes nothing in git, so it takes no base, new branch, merge or pull request goal.";

/** A worker in the user's own folder has no branch, so no goal may end in one. */
export function refuseNoBranchEnding(task: Pick<LeadTask, "noBranch">, goals: readonly { proof: ProofSpec }[]): void {
  if (task.noBranch !== true) return;
  if (goals.some((g) => g.proof.kind !== "report")) throw new LeadRefusal("NO_BRANCH_TASK", NO_BRANCH_TEXT);
}

function goalList(task: LeadTask): string {
  return task.goals
    .filter((g) => g.state !== "dropped")
    .map((g, i) => `${i + 1}. ${g.title}`)
    .join("; ");
}

/** A message the user wrote that the Lead has not dealt with, or whose reading the user rejected. */
export const isUntriaged = (m: UserMessage): boolean =>
  (m.via === "chat" || m.via === "add_to_task") && (m.triage === undefined || m.triage.notThisAt !== undefined);

export function messageById(state: LeadStoreState, id: string): UserMessage {
  const m = state.userMessages.find((x) => x.id === id);
  if (!m) throw new LeadRefusal("UNKNOWN_MESSAGE", `There is no message ${id}. Call get_state to see the current ids.`);
  return m;
}

function nextOrder(state: LeadStoreState): number {
  return state.tasks.reduce((m, t) => Math.max(m, t.order), -1) + 1;
}

// ---------------------------------------------------------------------------
// Slot assignment
// ---------------------------------------------------------------------------

export function appendChange(
  t: LeadTask,
  at: number,
  actor: "user_panel" | "user_chat" | "lead" | "bridge",
  kind: NonNullable<LeadTask["todos"]>["changes"][number]["kind"],
  detail: string,
  extra: { userMessageId?: string; reason?: string } = {},
): void {
  if (!t.todos) return;
  t.todos.changes.push({ id: randomUUID(), at, actor, kind, detail: detail.slice(0, 120), ...extra });
  if (t.todos.changes.length > 30) t.todos.changes.splice(0, t.todos.changes.length - 30);
}

/** One writer of "this task begins": slot assignment, the owner's Start and keep going all end here. */
function beginTask(
  d: LeadStoreState,
  t: LeadTask,
  at: number,
  by: { kind: "user" | "keep_going" | "message"; userMessageId?: string },
): void {
  t.state = "queued";
  if (t.todos) {
    t.todos.startedBy = { kind: by.kind, ...(by.userMessageId ? { userMessageId: by.userMessageId } : {}), at };
    appendChange(t, at, by.kind === "keep_going" ? "bridge" : "user_chat", "started", by.kind === "keep_going" ? "Started by keep going" : "Started", by.userMessageId ? { userMessageId: by.userMessageId } : {});
  }
}

function pickId(p: unknown): string | undefined {
  if (typeof p === "string") return p;
  const o = p as { taskId?: unknown; id?: unknown } | null;
  const id = o?.taskId ?? o?.id;
  return typeof id === "string" ? id : undefined;
}

function keepGoingStillAllows(ctx: LeadCtx, d: LeadStoreState, t: LeadTask): boolean {
  if (!d.todos.keepGoing || d.lead?.status !== "running" || !ctx.leadAvailable()) return false;
  if (d.todos.replanPending) return false;
  return keepGoingCandidates(d).some((x) => x.id === t.id);
}

/** Runs after every state change that can free or take a slot. Lowering the
 *  limit never stops anything; it only blocks starts. A task that is paused,
 *  held or waiting on a card gives its slot up, and resuming or answering never
 *  waits for one, so more tasks can briefly run than the limit. */
export async function assignSlots(ctx: LeadCtx): Promise<void> {
  // Git and the keep-going choice stay outside the store lock. Only as many
  // picks as there are free slots are prepared.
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
      // "" is "nothing to check": a task in the user's folder, or in a session of theirs, has no base.
      if (inUsersPlace(t)) {
        pickBases.set(id, "");
        continue;
      }
      const b = t.base?.branch ?? fallback;
      pickBases.set(id, b && (await localBranchExists(ctx, b)) ? b : null);
    }
  }

  const out = await ctx.mutate((d) => {
    const at = ctx.now();
    const concurrency = d.lead?.concurrency ?? 1;
    const open = d.lead !== null && d.lead.status !== "closed";
    // A paused Lead could not read a new task's reports, so the queue waits for it.
    const leadRunning = d.lead?.status === "running";
    const used = () => d.tasks.filter((t) => holdsSlot(d, t)).length;
    const started: { id: string; title: string; goals: string; base: string; newBranch: string; noBranch: boolean; session: string | undefined; agents: number }[] = [];
    const promoted: { id: string; title: string }[] = [];
    const orphaned: { id: string; title: string; dep: string }[] = [];
    const resumedWaits: { id: string; title: string; on: string; agents: number }[] = [];
    const goneWaits: { id: string; title: string; on: string; how: "cancelled" | "removed" }[] = [];

    // A declared wait ends here, in the one place every state change passes through. Only a done task
    // ends it; one that was dropped leaves the waiter paused for the Lead to decide.
    for (const t of d.tasks) {
      if (t.state !== "paused" || t.closedAt !== undefined || t.waitingOnTaskId === undefined) continue;
      const on = d.tasks.find((x) => x.id === t.waitingOnTaskId);
      if (on && declaredWaitEnded(d, t)) {
        // A busy task is left alone; the pass that clears busy handles it.
        if (!open || !leadRunning || t.busy) continue;
        t.state = "queued";
        delete t.waitingOnTaskId;
        delete t.waitingOn;
        hist(t, at, "task_resumed", `Queued again: ${on.title} is done.`);
        resumedWaits.push({ id: t.id, title: t.title, on: on.title, agents: d.workers.filter((w) => w.taskId === t.id && !w.gone).length });
      } else if (on === undefined || on.state === "cancelled") {
        delete t.waitingOnTaskId;
        hist(t, at, "task_paused", `${on?.title ?? "The task it waited for"} was dropped; this task stays paused.`);
        goneWaits.push({ id: t.id, title: t.title, on: on?.title ?? "a task that is gone", how: on ? "cancelled" : "removed" });
      }
    }

    if (open) {
      const waiting = () => d.tasks.filter((t) => t.state === "queued" && !depBlocked(d, t)).length;
      for (const id of picked) {
        if (concurrency - used() - waiting() <= 0) break;
        const t = d.tasks.find((x) => x.id === id);
        const base = pickBases.get(id);
        if (!t || t.state !== "draft" || base === undefined) continue;
        if (base === null) continue;
        // The picks were made before git was awaited; the user or the Lead may have changed what keep going may start since.
        if (!keepGoingStillAllows(ctx, d, t)) continue;
        beginTask(d, t, at, { kind: "keep_going" });
        promoted.push({ id: t.id, title: t.title });
      }
    }

    for (const t of [...d.tasks].filter((x) => x.state === "queued").sort((a, b) => a.order - b.order)) {
      const blocked = depBlocked(d, t);
      if (!blocked && open && leadRunning && used() < concurrency) {
        const again = t.startedAt !== undefined;
        t.state = "working";
        t.startedAt ??= at;
        delete t.now;
        ctx.idleTold.delete(t.id);
        hist(t, at, "task_started", again ? "Task started again from the queue." : "Task started.");
        started.push({
          id: t.id,
          title: t.title,
          goals: goalList(t),
          base: t.base?.branch ?? "",
          newBranch: t.newBranch?.name ?? "",
          noBranch: t.noBranch === true,
          session: t.handOver?.name,
          // A reopened task still has its agent and its copy.
          agents: d.workers.filter((w) => w.taskId === t.id && !w.gone).length,
        });
        continue;
      }
      let text = open && !leadRunning ? "Queued · Starts when the orchestrator resumes" : `Queued · No free slot (${slotsText(slotUsage(d))}), starts when one frees up`;
      if (blocked) {
        // A dropped dependency blocks for good, so it is named before one that is merely unfinished.
        const dead = deadDep(d, t.afterTaskIds);
        if (dead) {
          const title = dead.title ?? "a task that is gone";
          text = `Waits on ${title}, which was dropped`.slice(0, NOW_TEXT_MAX);
          if (t.now?.text !== text) {
            appendChange(t, at, "bridge", "dep_gone", `${title} was dropped`);
            orphaned.push({ id: t.id, title: t.title, dep: title });
          }
        } else {
          text = `Queued · Waits on ${firstUnfinishedDep(d, t)!.title}, starts when it finishes`;
        }
      }
      t.now = { text: text.slice(0, NOW_TEXT_MAX), at, by: "bridge" };
    }
    return { started, promoted, orphaned, resumedWaits, goneWaits };
  });
  for (const w of out.resumedWaits) ctx.event("declared_wait_over", { t: w.title, on: w.on, agents: w.agents }, [w.id]);
  for (const w of out.goneWaits) ctx.event("declared_wait_gone", { t: w.title, on: w.on, how: w.how }, [w.id]);
  for (const t of out.promoted) ctx.event("todo_started", { t: t.title }, [t.id]);
  for (const t of out.orphaned) ctx.event("todo_dep_gone", { t: t.title, dep: t.dep }, [t.id]);
  for (const t of out.started) {
    ctx.event(
      "task_started",
      {
        t: t.title,
        goals: t.goals,
        base: t.base,
        ...(t.newBranch ? { newBranch: t.newBranch } : {}),
        ...(t.noBranch ? { folder: 1 } : {}),
        ...(t.session !== undefined ? { handedOver: 1, w: t.session } : {}),
        ...(t.agents > 0 ? { agents: t.agents } : {}),
      },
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
    expects: string;
    assumed?: string;
    needsEvidence?: true;
    stop?: LeadStopKind;
  }[];
  noBranch?: true;
  /** The user's session the task continues. */
  sessionId?: string;
  decisionIds?: string[];
  afterTaskIds?: string[];
  replaceDraftId?: string;
  base?: { branch: string; quote: string; userMessageId: string };
  newBranch?: { name: string; from?: string; fromQuote?: string; userMessageId?: string };
};

const DRAFT_CHANGED_TEXT = "This changed since you looked. Review it again.";
const ANSWER_SOURCE_TEXT = "An answer to an agent's question can be a decision, not a goal or a task.";

/** Every refusal that needs git, run before the store lock is taken. */
async function checkNewBranch(
  ctx: LeadCtx,
  nb: NonNullable<CreateTaskInput["newBranch"]>,
  exceptTaskId?: string,
): Promise<{ name: string; from: string; fromDefault: boolean }> {
  const name = nb.name;
  const bad = (why: string) => new LeadRefusal("BRANCH_NAME_INVALID", `Git can't use "${name.slice(0, 60)}" as a branch name: ${why}. Pick another name.`);
  if (!branchNameOk(name)) throw bad("it is not a plain branch name");
  const lower = name.toLowerCase();
  if (lower === "orchestrator" || lower === "antgrid-orchestrator" || lower === "antgrid" || lower.startsWith("antgrid/") || lower.startsWith("antgrid-orchestrator/") || lower.startsWith("orchestrator/")) {
    throw bad("the name belongs to Antgrid's agents");
  }
  if (claimedNewBranches(ctx.read(), exceptTaskId).some((n) => n.toLowerCase() === lower)) {
    throw new LeadRefusal("BRANCH_EXISTS", "Another task already works on that new branch. Pick another name.");
  }
  if (await isLeadBranch(ctx, ctx.read(), name)) throw bad("the name belongs to an agent");
  if ((await ctx.git(ctx.projectPath, ["check-ref-format", `refs/heads/${name}`])).exitCode !== 0) throw bad("git refuses it");

  for (const b of (await localBranches(ctx)) ?? []) {
    const l = b.toLowerCase();
    if (l === lower || lower.startsWith(`${l}/`) || l.startsWith(`${lower}/`)) {
      throw new LeadRefusal("BRANCH_EXISTS", "That branch already exists. Pick another name, or pass it as base if the work should start from it.");
    }
  }
  const dflt = await defaultBase(ctx).catch(() => null);
  const from = nb.from ?? dflt;
  if (from === null) throw new LeadRefusal("BASE_NOT_FOUND", "There is no branch to make the new branch from. Ask the user which existing branch to use.");
  if (!branchNameOk(from) || !(await localBranchExists(ctx, from))) {
    throw new LeadRefusal("BASE_NOT_FOUND", `There is no local branch ${from}. Ask the user which existing branch to start from.`);
  }
  return { name, from, fromDefault: from === dflt };
}

export async function createTask(ctx: LeadCtx, actor: Actor, input: CreateTaskInput): Promise<Result> {
  if (actor !== "lead") throw new LeadRefusal("NOT_THE_LEAD", "Only the orchestrator proposes tasks.");
  if (input.base && input.newBranch) throw new LeadRefusal("INVALID_ARGUMENT", "Pass base or newBranch, not both.");
  if (input.noBranch) {
    if (input.base || input.newBranch) throw new LeadRefusal("NO_BRANCH_TASK", NO_BRANCH_TEXT);
    refuseNoBranchEnding({ noBranch: true }, input.goals);
  }
  if (input.sessionId !== undefined && (input.base || input.newBranch || input.noBranch)) {
    throw new LeadRefusal("INVALID_ARGUMENT", "A session the user hands over stays in its own folder on its own branch. Leave out base, newBranch and noBranch.");
  }
  // Git reads stay outside the store lock.
  if (input.base) {
    const planned = claimedNewBranches(ctx.read(), input.replaceDraftId).includes(input.base.branch);
    if (!branchNameOk(input.base.branch) || !(planned || (await localBranchExists(ctx, input.base.branch)))) {
      throw new LeadRefusal(
        "BASE_NOT_FOUND",
        `There is no local branch ${input.base.branch}. Ask the user which existing branch to merge into, or leave base out.`,
      );
    }
  }
  const nb = input.newBranch ? await checkNewBranch(ctx, input.newBranch, input.replaceDraftId) : undefined;
  // Best effort: a failing git must not stop the proposal.
  const fallback = input.noBranch || input.sessionId !== undefined ? null : await defaultBase(ctx).catch(() => null);

  const made = await ctx.mutate((d) => {
    const at = ctx.now();
    let draftOrder: number | undefined;
    let draftId: string | undefined;
    let oldBase: LeadTaskBase | undefined;
    let stopsLost: ReturnType<typeof lostStops>;
    if (input.replaceDraftId !== undefined) {
      const old = d.tasks.find((t) => t.id === input.replaceDraftId);
      if (!old) throw new LeadRefusal("UNKNOWN_TASK", `There is no task ${input.replaceDraftId}.`);
      if (old.state !== "draft") {
        throw new LeadRefusal(
          "TASK_NOT_DRAFT",
          "The task has started. Use add_goal for new goals.",
        );
      }
      if (old.todos?.confirmed !== undefined) {
        throw new LeadRefusal("ITEM_CONFIRMED", "The user confirmed this to-do item. Change it through update_todos.");
      }
      draftOrder = old.order;
      draftId = old.id;
      oldBase = old.base;
      stopsLost = lostStops(old.goals, [input.goals]);
      if (!coversLostStop(stopsLost, Math.max(...input.userMessageIds.map((id) => messageById(d, id).at)))) {
        throw new LeadRefusal("NOT_ASKED", `${stopsLost!.note} ${USER_STOP_TEXT}`);
      }
    }
    const afterTaskIds = [...new Set(input.afterTaskIds ?? [])];
    if (afterTaskIds.length > MAX_TASK_DEPS) throw new LeadRefusal("INVALID_ARGUMENT", "A task waits on at most 10 others.");
    for (const dep of afterTaskIds) {
      if (draftId !== undefined && dep === draftId) throw new LeadRefusal("BAD_DEPENDENCY", "A task cannot wait on itself.");
      if (!d.tasks.some((t) => t.id === dep)) throw new LeadRefusal("UNKNOWN_TASK", `There is no task ${dep}.`);
      if (draftId !== undefined && waitReaches(d, dep, draftId)) {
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

    let handOver: LeadTask["handOver"];
    if (input.sessionId !== undefined) {
      const sessionId = input.sessionId;
      const m = [...ids].map((id) => messageById(d, id)).find((x) => attachedMessage(x, sessionId));
      if (!m) {
        throw new LeadRefusal("INVALID_ARGUMENT", "sessionId must be the session the user handed over on one of userMessageIds. Once they have it back, only a new message hands it over again.");
      }
      requireUnheld(d, sessionId, draftId);
      const row = ctx.deps.sessions.get(sessionId);
      if (!row) throw new LeadRefusal("HAND_OVER_NO_SESSION", "The session the user handed over is gone. Ask them how to go on.");
      handOver = { sessionId, name: m.handOver!.name, tool: sessionTool(row), step: "planned", since: at };
    }

    for (const goal of input.goals) {
      if (!ids.has(goal.userMessageId)) {
        throw new LeadRefusal("INVALID_ARGUMENT", "A goal's userMessageId must be one of userMessageIds.");
      }
      if (!quoteIn(goal.quote, messageById(d, goal.userMessageId).text)) {
        throw new LeadRefusal("QUOTE_NOT_FOUND", "The quote is not a verbatim part of the user's message. Quote the user's own words.");
      }
    }
    if (input.base) {
      const m = ids.has(input.base.userMessageId) ? messageById(d, input.base.userMessageId) : undefined;
      if (!m || !authorizes(m) || !quoteIn(input.base.quote, m.text) || !namesBranch(input.base.quote, input.base.branch)) {
        throw new LeadRefusal("QUOTE_NOT_FOUND", "base must quote the user's own words that name the branch.");
      }
    }
    if (nb && !nb.fromDefault) {
      const spec = input.newBranch!;
      const m = spec.userMessageId !== undefined && ids.has(spec.userMessageId) ? messageById(d, spec.userMessageId) : undefined;
      if (!m || !spec.fromQuote || !authorizes(m) || !quoteIn(spec.fromQuote, m.text) || !namesBranch(spec.fromQuote, nb.from)) {
        throw new LeadRefusal("QUOTE_NOT_FOUND", "newBranch.from must quote the user's own words that name the branch.");
      }
    }
    checkGoalTargets(d, input.goals, draftId);
    input.goals.forEach((g, i) => {
      for (const dep of g.dependsOn ?? []) {
        if (dep >= i) throw new LeadRefusal("INVALID_ARGUMENT", "A goal can only depend on an earlier goal.");
      }
    });

    let base: LeadTaskBase | undefined;
    let baseKept: string | undefined;
    if (draftId) {
      d.tasks = d.tasks.filter((t) => t.id !== draftId);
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
    if (input.noBranch || handOver) {
      // The user's pick on the card outranks the Lead, so only they can trade it for their folder.
      if (oldBase?.by === "user") {
        throw new LeadRefusal(
          handOver ? "INVALID_ARGUMENT" : "NO_BRANCH_TASK",
          `The user picked ${oldBase.branch} on the draft card. Ask them before making this a task that works in their own ${handOver ? "session" : "folder"}.`,
        );
      }
    } else if (nb) {
      const spec = input.newBranch!;
      base = nb.fromDefault
        ? { branch: nb.from, by: "default", at }
        : { branch: nb.from, by: "lead", at, ...(spec.fromQuote ? { quote: spec.fromQuote.slice(0, 500) } : {}), ...(spec.userMessageId ? { sourceMessageId: spec.userMessageId } : {}) };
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

    const baseFact = base ? liveWriterFact(d, base.branch, draftId) : undefined;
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
        expects: g.expects,
        ...(g.assumed !== undefined ? { assumed: g.assumed } : {}),
        ...(g.needsEvidence ? { needsEvidence: true as const } : {}),
        ...(g.stop ? { stop: { kind: g.stop, setAt: at } } : {}),
      })),
      afterTaskIds,
      todos: { source: "user", handPlaced: false, changes: [] },
      ...(input.noBranch ? { noBranch: true as const } : {}),
      ...(handOver ? { handOver } : {}),
      ...(base ? { base } : {}),
      ...(nb ? { newBranch: { name: nb.name, at } } : {}),
      stall: { noProgressTurnEnds: 0, recentProgressKeys: [] },
      history: [],
      safeguards: [],
    };
    hist(task, at, "task_created", "Task proposed.");
    makeTaskRoom(d, 1, afterTaskIds);
    d.tasks.push(task);
    for (const mid of ids) {
      const m = messageById(d, mid);
      citeMessage(d, m, id);
      setTriage(d, m, "new_ask", [id], undefined, at);
    }
    const adoptedDecisionIds = adoptDecisions(d, id, input.userMessageIds, input.decisionIds);

    return {
      taskId: id,
      result: {
        taskId: id,
        state: task.state,
        base: task.base?.branch ?? null,
        baseBy: task.base?.by ?? null,
        ...(task.newBranch ? { newBranch: task.newBranch.name } : {}),
        adoptedDecisionIds,
        ...(baseKept !== undefined ? { baseKept } : {}),
        ...(baseKept !== undefined || baseFact !== undefined || stopsLost !== undefined
          ? {
            note: [
              baseKept !== undefined ? `The user picked ${baseKept} on the draft card, so it stays. Ask the user to change it there.` : undefined,
              baseFact,
              stopsLost?.note,
            ].filter((x) => x !== undefined).join(" "),
          }
          : {}),
      } as Result,
    };
  });
  return made.result;
}

export async function listBranches(ctx: LeadCtx): Promise<Result> {
  try {
    const all = await localBranches(ctx);
    if (all === null) return { branches: [], readFailed: true };
    const state = ctx.read();
    const branches: string[] = [];
    const agentBranches: { branch: string; taskId: string; title: string; agentRunning: boolean }[] = [];
    for (const b of all) {
      if (!branchNameOk(b)) continue;
      branches.push(b);
      const writer = liveWriterOn(state, b);
      // A user's session that was handed over does not make its branch an agent's.
      const rows = state.workers.filter((x) => x.branch === b && (writer !== undefined || !isHandedOver(x)));
      // A hand-off leaves the old row beside the live one on the same branch.
      const w = rows.find((x) => !x.gone) ?? rows[0];
      const owner = w ? state.tasks.find((t) => t.id === w.taskId) : undefined;
      // The same test the base and merge-target refusals use, so what reads as running is exactly what is refused.
      if (w && owner) agentBranches.push({ branch: b, taskId: owner.id, title: owner.title.slice(0, 60), agentRunning: writer !== undefined });
      if (branches.length >= 300) break;
    }
    return { branches, ...(agentBranches.length > 0 ? { agentBranches } : {}) };
  } catch {
    return { branches: [], readFailed: true };
  }
}


export function refuseHeldElsewhere(d: LeadStoreState, m: UserMessage, taskId: string): void {
  const held = heldByOwnerElsewhere(d, m, taskId);
  if (held) {
    throw new LeadRefusal(
      "MESSAGE_NOT_BOUND",
      `The user put this message on task "${held.title}". Quote a message from this task, or ask the user.`,
    );
  }
}

/** Where a Lead-quoted message may be used for a task: one that cites it, or one nobody placed by choice.
 *  `whole` also takes a quote too short to tell one message from another when it is all the user said. */
function quoteSource(d: LeadStoreState, task: LeadTask, id: string, quote: string, whole = false): UserMessage {
  const m = messageById(d, id);
  if (m.via === "answer") throw new LeadRefusal("INVALID_ARGUMENT", ANSWER_SOURCE_TEXT);
  if (m.trimmed || m.via === "hint" || m.via === "add_goal" || m.via === "plan_ok") {
    throw new LeadRefusal("MESSAGE_NOT_BOUND", "Quote a message the user typed in the chat.");
  }
  refuseHeldElsewhere(d, m, task.id);
  if (!quoteIn(quote, m.text) && !(whole && normalizeForCitation(quote) === normalizeForCitation(m.text))) {
    throw new LeadRefusal("QUOTE_NOT_FOUND", "The quote is not a verbatim part of the user's message.");
  }
  return m;
}

const USER_STOP_TEXT =
  "This stop is the user's, so passing, changing or dropping it needs their words from after it was set. Ask them with ask_user, then call this again citing their answer: its userMessageId and quote, or its id in userMessageIds for create_task.";

/** The words that let the Lead act on a stop only the user can end. A message from before the stop was set cannot
 *  count: it may be the very one that asked for the stop. */
export function userStopWords(d: LeadStoreState, task: LeadTask, goal: LeadGoal, words: { userMessageId?: string; quote?: string }): UserMessage {
  if (words.userMessageId === undefined || words.quote === undefined || messageById(d, words.userMessageId).at <= goal.stop!.setAt) {
    throw new LeadRefusal("NOT_ASKED", USER_STOP_TEXT);
  }
  return quoteSource(d, task, words.userMessageId, words.quote, true);
}

/** Puts the words that ended a stop on its task, so they are not handed to the Lead again as unhandled. */
export function citeStopWords(d: LeadStoreState, task: LeadTask, m: UserMessage, at: number): void {
  citeMessage(d, m, task.id);
  if (isUntriaged(m)) setTriage(d, m, "follow_up", [task.id], undefined, at);
}

export const atStopNote = (task: LeadTask): string | undefined => {
  const goal = stopAt(task);
  return goal ? renderAtStop({ goalId: goal.id, title: goal.title, kind: goal.stop!.kind }) : undefined;
};

/** What the Lead is told when rewritten goals carry fewer stops, or weaker ones, than those they take the place of,
 *  and when the user's was set if one of theirs no longer holds work back. `next` is the goals of each task made. */
export function lostStops(
  old: readonly LeadGoal[],
  next: readonly (readonly { stop?: LeadStopKind | undefined }[])[],
): { note: string; userSetAt?: number } | undefined {
  const had = old.filter((g) => unpassedStop(g));
  const holding = had.filter((g) => workFollows(old, g));
  const counting = had.filter((g) => stopStillCounts(old, g));
  const all = next.flat();
  // A stop on a task's last goal holds nothing back.
  const inside = next.flatMap((goals) => goals.slice(0, -1));
  const fewer = (was: readonly LeadGoal[], now: typeof all, userOnly = false): boolean => {
    const count = (kinds: readonly (LeadStopKind | undefined)[]): number => kinds.filter((k) => (userOnly ? k === "user" : k !== undefined)).length;
    return count(now.map((g) => g.stop)) < count(was.map((g) => g.stop?.kind));
  };
  // A stop whose later work was dropped may stay on the last goal, so it only has to be kept.
  const userLost = fewer(holding, inside, true) || fewer(counting, all, true);
  if (!userLost && !fewer(holding, inside) && !fewer(had, all) && !fewer(had, all, true)) return undefined;
  return {
    note: `The goals this replaces had a stop after ${had.map((g) => `"${g.title}" (${g.stop!.kind})`).join(", ")}, and the new ones do not keep every stop with work after it. Set it again unless the user no longer wants it.`,
    ...(userLost ? { userSetAt: Math.max(...counting.filter((g) => g.stop!.kind === "user").map((g) => g.stop!.setAt)) } : {}),
  };
}

/** A user stop is given up only on words from after it was set, however the goals that carry it are rewritten. */
export const coversLostStop = (lost: ReturnType<typeof lostStops>, wordsAt: number): boolean =>
  lost?.userSetAt === undefined || wordsAt > lost.userSetAt;

function refuseConfirmedItem(task: LeadTask): void {
  if (task.state === "draft" && task.todos?.confirmed !== undefined) {
    throw new LeadRefusal("ITEM_CONFIRMED", "The user confirmed this to-do item. Change it through update_todos.");
  }
}

/** Takes back everything finishing a task recorded, with the mark of a removal that did not complete: the checks it relaxes are safe only while nobody works in the copy. */
function unfinishTask(d: LeadStoreState, task: LeadTask, state: "working" | "queued", at: number): void {
  refuseReleased(task);
  // A finished task holds no session it never had, so another task can have been planned for it since.
  if (task.handOver) requireUnheld(d, task.handOver.sessionId, task.id);
  task.state = state;
  task.reopenedAt = at;
  delete task.finishedAt;
  delete task.doneSummary;
  delete task.doneWithoutProof;
  for (const w of d.workers) if (w.taskId === task.id) delete w.cleanupHeldSince;
}

/** Puts a finished task back to work to take a goal that ends it (a merge, a push, a pull request). It goes
 *  straight to working rather than waiting for a slot: its agent and copy already exist. */
function reopenForEnding(d: LeadStoreState, task: LeadTask, goal: LeadGoal, messageId: string, at: number): void {
  unfinishTask(d, task, "working", at);
  task.reopenedAfterDone = { at, goalId: goal.id, userMessageId: messageId };
  task.now = { text: `Working on: ${goal.title}`.slice(0, NOW_TEXT_MAX), at, by: "bridge" };
  hist(task, at, "task_reopened", `Reopened: ${goal.title}`.slice(0, 200), goal.id);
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
    expects: string;
    assumed?: string;
    needsEvidence?: true;
    stop?: LeadStopKind;
    because?: string;
  },
): Promise<Result> {
  if (actor !== "lead") throw new LeadRefusal("NOT_THE_LEAD", "Only the orchestrator adds goals this way.");
  const because = reasonOf(input.because);
  const added = await ctx.mutate((d) => {
    const task = findTask(d, input.taskId);
    unfinishedForGoal(task);
    notBusy(task);
    refuseNoBranchEnding(task, [input]);
    const m = quoteSource(d, task, input.userMessageId, input.quote);
    if (task.goals.length >= MAX_GOALS_PER_TASK) throw new LeadRefusal("TASK_FULL", "This task has as many goals as it can hold.");
    checkGoalTargets(d, [input], task.id);
    for (const dep of input.dependsOn ?? []) {
      if (!task.goals.some((g) => g.id === dep)) throw new LeadRefusal("UNKNOWN_GOAL", `There is no goal ${dep} on this task.`);
    }
    const at = ctx.now();
    citeMessage(d, m, task.id);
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
      expects: input.expects,
      ...(input.assumed !== undefined ? { assumed: input.assumed } : {}),
      ...(input.needsEvidence ? { needsEvidence: true as const } : {}),
      ...(because !== undefined ? { changedBecause: because } : {}),
      ...(input.stop ? { stop: { kind: input.stop, setAt: at } } : {}),
    };
    task.goals.push(goal);
    const reopened = task.state === "done";
    if (reopened) reopenForEnding(d, task, goal, m.id, at);
    const worker = currentWorker(d, task.id);
    setTriage(d, m, "new_goal", [task.id], undefined, at);
    ctx.idleTold.delete(task.id);
    hist(task, at, "goal_added", withReason(`Goal added: ${goal.title}`, because), goal.id);
    return {
      goalId: goal.id,
      taskId: task.id,
      reopened,
      behind: stopBefore(task.goals, goal.id)?.title,
      note: task.state === "working" ? atStopNote(task) : undefined,
      workerId: worker?.sessionId,
      stopped: worker !== undefined && (worker.stoppedAt !== undefined || !worker.wantRunning),
    };
  });
  if (added.reopened || added.note !== undefined) await assignSlots(ctx);
  const result: Result = {
    goalId: added.goalId,
    ...(added.reopened ? { reopened: true } : {}),
    ...(added.note !== undefined ? { note: added.note } : {}),
  };
  if (added.workerId === undefined) return { ...result, attachedTo: null };
  if (added.stopped) {
    try {
      await restartWorker(ctx, "lead", { workerId: added.workerId });
    } catch (err) {
      if (!(err instanceof LeadRefusal)) throw err;
      return { ...result, attachedTo: added.workerId, told: { status: "refused", code: err.code } };
    }
  }
  const told = await sendToTaskWorker(ctx, added.taskId, added.workerId, renderGoalAdded({
    title: input.title, quote: input.quote, expects: input.expects, needsEvidence: input.needsEvidence, because, stop: input.stop, behind: added.behind,
  }));
  return {
    ...result,
    attachedTo: added.workerId,
    told: { status: told.status, ...(told.code !== undefined ? { code: told.code } : {}) },
  };
}

/** Which pushes the user turned off for this project. Only kinds that are not a request for their answer can be listed: the schema has no value for the rest. */
export async function setQuietPushes(ctx: LeadCtx, actor: Actor, input: { kinds: LeadQuietPushKind[] }): Promise<Result> {
  requireUser(actor, "change which notifications are sent");
  const kinds = [...new Set(input.kinds)];
  await ctx.mutate((d) => {
    if (!d.lead || d.lead.status === "closed") throw new LeadRefusal("LEAD_NOT_OPEN", "The orchestrator is not open.");
    if (kinds.length > 0) d.lead.quietPushes = kinds;
    else delete d.lead.quietPushes;
  });
  return {};
}

/** The user's period before a finished task is marked done by itself; 7 is what an older app sends for the default. It wakes nobody. */
export async function setCleanupAfter(ctx: LeadCtx, actor: Actor, input: { days: LeadMarkDoneAfterDays | 7 }): Promise<Result> {
  requireUser(actor, "change when finished tasks are marked done");
  await ctx.mutate((d) => {
    if (!d.lead || d.lead.status === "closed") throw new LeadRefusal("LEAD_NOT_OPEN", "The orchestrator is not open.");
    setCleanupPeriod(d, input.days, ctx.now());
  });
  return {};
}

/** Records the user's choice of how much workers may do without asking and moves the running agents to it at once. It wakes nobody. */
export async function setWorkerMode(ctx: LeadCtx, actor: Actor, input: { mode: LeadWorkerMode }): Promise<Result> {
  requireUser(actor, "change what agents may do");
  await ctx.mutate((d) => {
    if (!d.lead || d.lead.status === "closed") throw new LeadRefusal("LEAD_NOT_OPEN", "The orchestrator is not open.");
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
  input: { goalId: string; title: string; ref?: string; quote: string; userMessageId: string; proof: ProofSpec; expects: string; needsEvidence?: true; because?: string },
): Promise<Result> {
  if (actor !== "lead") throw new LeadRefusal("NOT_THE_LEAD", "Only the orchestrator replaces goals.");
  const because = reasonOf(input.because);
  const swapped = await ctx.mutate((d) => {
    const found = findGoal(d, input.goalId);
    const task = found.task;
    const old = found.goal;
    notBusy(task);
    unfinishedForGoal(task);
    refuseNoBranchEnding(task, [input]);
    // A done task holds only done goals, so the user changing their mind about one is the only way a goal on it can be replaced.
    const reopens = task.state === "done" && old.state === "done";
    if (old.state === "dropped" || (old.state === "done" && !reopens)) throw new LeadRefusal("GOAL_FINISHED", "That goal is already finished.");
    const m = quoteSource(d, task, input.userMessageId, input.quote);
    checkGoalTargets(d, [input], task.id);
    // The replaced goal stays stored beside its replacement, so the cap counts every goal.
    if (task.goals.length >= MAX_GOALS_PER_TASK) {
      throw new LeadRefusal("TASK_FULL", "This task has as many goals as it can hold.");
    }
    const at = ctx.now();
    citeMessage(d, m, task.id);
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
      expects: input.expects,
      replaces: old.id,
      ...(input.needsEvidence ? { needsEvidence: true as const } : {}),
      ...(because !== undefined ? { changedBecause: because } : {}),
      // Passing the old goal's stop let the agent past that goal, not past the one that replaces it.
      ...(old.stop ? { stop: { kind: old.stop.kind, setAt: old.stop.passedAt ?? old.stop.setAt } } : {}),
    };
    delete old.stop;
    old.state = "dropped";
    // On a dropped goal the reason reads as why it was dropped, and this one was why it was added.
    delete old.changedBecause;
    resolveNoProof(d, at, old.id);
    clearPrFor(task, old.id);
    old.replacedBy = goal.id;
    task.goals.splice(task.goals.indexOf(old) + 1, 0, goal);
    for (const g of task.goals) g.dependsOn = g.dependsOn.map((x) => (x === old.id ? goal.id : x));
    if (reopens) reopenForEnding(d, task, goal, m.id, at);
    const worker = currentWorker(d, task.id);
    setTriage(d, m, "new_goal", [task.id], undefined, at);
    ctx.idleTold.delete(task.id);
    hist(task, at, "goal_replaced", withReason(`Goal replaced: ${old.title}`, because), goal.id);
    return {
      goalId: goal.id,
      taskId: task.id,
      reopened: reopens,
      working: task.state === "working",
      old: { title: old.title, quote: old.quote },
      stop: goal.stop?.kind,
      behind: stopBefore(task.goals, goal.id)?.title,
      restartWorkerId: reopens && worker !== undefined && (worker.stoppedAt !== undefined || !worker.wantRunning) ? worker.sessionId : undefined,
    };
  });
  if (swapped.reopened) await assignSlots(ctx);
  if (swapped.restartWorkerId !== undefined) {
    try {
      await restartWorker(ctx, "lead", { workerId: swapped.restartWorkerId });
    } catch (err) {
      if (!(err instanceof LeadRefusal)) throw err;
    }
  }
  const told = swapped.working
    ? toldOf(
        await sendToTaskWorkers(
          ctx,
          swapped.taskId,
          renderGoalReplaced({
            old: swapped.old, title: input.title, quote: input.quote, expects: input.expects, needsEvidence: input.needsEvidence, because,
            stop: swapped.stop, behind: swapped.behind,
          }),
        ),
      )
    : [];
  return { newGoalId: swapped.goalId, ...(swapped.reopened ? { reopened: true } : {}), told };
}

export async function changeTask(
  ctx: LeadCtx,
  actor: Actor,
  input:
    | { taskId: string; op: "move"; beforeTaskId: string | null }
    | { taskId: string; op: "pause"; waitingOn?: string; waitingOnTaskId?: string }
    | { taskId: string; op: "resume" | "cancel" }
    | { taskId: string; op: "rename"; title: string; short?: string }
    | { taskId: string; op: "drop_goal"; goalId: string; because?: string; userMessageId?: string; quote?: string }
    | { taskId: string; op: "set_stop"; goalId: string; stop: LeadStopKind | null; userMessageId?: string; quote?: string },
): Promise<Result> {
  switch (input.op) {
    case "move": return moveTask(ctx, actor, input.taskId, input.beforeTaskId);
    case "pause": return pauseTask(ctx, actor, input.taskId, input.waitingOn, input.waitingOnTaskId);
    case "resume": return resumeTask(ctx, actor, input.taskId);
    case "cancel": return cancelTask(ctx, actor, { taskId: input.taskId, confirmed: false });
    case "rename": return renameTask(ctx, actor, input.taskId, input.title, input.short);
    case "drop_goal": return dropGoal(ctx, actor, input.goalId, input.taskId, input.because, input);
    case "set_stop": return setStop(ctx, input);
  }
}

async function setStop(
  ctx: LeadCtx,
  input: { taskId: string; goalId: string; stop: LeadStopKind | null; userMessageId?: string; quote?: string },
): Promise<Result> {
  const r = await ctx.mutate((d) => {
    const { task, goal } = findGoal(d, input.goalId);
    if (task.id !== input.taskId) throw new LeadRefusal("UNKNOWN_GOAL", `There is no goal ${input.goalId} on this task.`);
    unfinished(task);
    refuseConfirmedItem(task);
    if (goal.state === "dropped") throw new LeadRefusal("GOAL_FINISHED", "This goal was dropped.");
    if (goal.state === "done" && input.stop !== null && !workFollows(task.goals, goal)) {
      throw new LeadRefusal("GOAL_FINISHED", "This goal is done and no unfinished goal follows it, so a stop there would hold nothing.");
    }
    const before = unpassedStop(goal);
    if ((before?.kind ?? null) === input.stop) return undefined;
    const at = ctx.now();
    if (before?.kind === "user") citeStopWords(d, task, userStopWords(d, task, goal, input), at);
    const held = stopAt(task) !== undefined;
    if (input.stop === null) delete goal.stop;
    else goal.stop = { kind: input.stop, setAt: at };
    ctx.idleTold.delete(task.id);
    hist(task, at, "goal_stop", `${input.stop === null ? "Stop removed" : `Stop set (${input.stop})`}: ${goal.title}`, goal.id);
    const working = task.state === "working";
    return {
      working,
      note: working ? atStopNote(task) : undefined,
      line:
        input.stop === null
          ? renderStopRemoved({ title: goal.title, goOn: held && stopAt(task) === undefined })
          : renderStopSet({
              title: goal.title, kind: input.stop, done: goal.state === "done",
              earlierLeft: task.goals.slice(0, task.goals.indexOf(goal)).some(isUnfinishedGoal),
            }),
    };
  });
  if (!r) return { told: [] };
  await assignSlots(ctx);
  const told = r.working ? toldOf(await sendToTaskWorkers(ctx, input.taskId, r.line, `${GOAL_STOP_LINE}${input.goalId}`)) : [];
  return { told, ...(r.note !== undefined ? { note: r.note } : {}) };
}

export async function moveTask(ctx: LeadCtx, actor: Actor, taskId: string, beforeTaskId: string | null): Promise<Result> {
  const r = await ctx.mutate((d) => {
    const task = findTask(d, taskId);
    unfinished(task);
    if (actor === "lead" && task.todos?.handPlaced) {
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
    const draftMove = actor === "user" && task.state === "draft" && task.todos !== undefined;
    if (draftMove) {
      task.todos!.handPlaced = true;
      appendChange(task, at, "user_panel", "moved", "Moved by the user");
    }
    return { id: task.id, title: task.title, n: rest.findIndex((t) => t.id === taskId) + 1, draftMove };
  });
  if (actor === "user") {
    if (r.draftMove) ctx.event("todo_user_moved", { t: r.title, n: r.n }, [r.id]);
    else ctx.event("user_changed_task", { t: r.title, verb: "moved" }, [r.id]);
  }
  await assignSlots(ctx);
  return {};
}

export async function pauseTask(ctx: LeadCtx, actor: Actor, taskId: string, waitingOn?: string, waitingOnTaskId?: string): Promise<Result> {
  const r = await ctx.mutate((d) => {
    const task = findTask(d, taskId);
    notBusy(task);
    if (task.state !== "working" && task.state !== "queued") throw new LeadRefusal("TASK_NOT_ACTIVE", "Only a working or queued task can be paused.");
    const awaited = waitingOnTaskId !== undefined ? checkDeclaredWait(d, taskId, waitingOnTaskId) : undefined;
    task.state = "paused";
    const reason = waitingOn?.replace(/\s+/g, " ").trim();
    if (reason) task.waitingOn = reason.slice(0, WAITING_ON_MAX);
    else delete task.waitingOn;
    if (awaited) task.waitingOnTaskId = awaited.id;
    else delete task.waitingOnTaskId;
    ctx.idleTold.delete(task.id);
    const text = awaited
      ? `Task paused, waiting for task ${awaited.title}${task.waitingOn ? `: ${task.waitingOn}` : ""}`
      : task.waitingOn
        ? `Task paused, waiting on: ${task.waitingOn}`
        : "Task paused.";
    hist(task, ctx.now(), "task_paused", text.slice(0, 200));
    return { id: task.id, title: task.title, waitingOn: task.waitingOn, awaited: awaited ? { title: awaited.title, state: awaited.state } : undefined };
  });
  if (actor === "user") {
    ctx.event("user_changed_task", { t: r.title, verb: "paused", ...(r.waitingOn ? { waitingOn: r.waitingOn } : {}) }, [r.id]);
  }
  await assignSlots(ctx);
  if (!r.awaited) return {};
  const fact = declaredWaitFact(r.awaited);
  // Read after the queue pass: a wait on a done task is already over, so the task may be back in the queue or running.
  const now = ctx.read().tasks.find((t) => t.id === r.id)?.state;
  const where = r.awaited.state === "done" && now !== undefined ? ` This task is now ${now}${now === "paused" ? ": it was not put back in the queue" : ""}.` : "";
  return { waitsFor: r.awaited.title, waitsForState: r.awaited.state, ...(fact !== undefined ? { note: `${fact}${where}`, taskState: now } : {}) };
}

export async function resumeTask(ctx: LeadCtx, actor: Actor, taskId: string): Promise<Result> {
  const r = await ctx.mutate((d) => {
    const task = findTask(d, taskId);
    notBusy(task);
    if (task.state !== "paused") throw new LeadRefusal("TASK_NOT_ACTIVE", "Only a paused task can be resumed.");
    refuseReleased(task);
    if (task.handOver?.cancelled) {
      requireUser(actor, "resume a task after they cancelled handing its session over");
      delete task.handOver.cancelled;
    }
    // A task that never got a slot goes back to waiting for one; a started one has its agent and copy.
    // The Lead's resume goes through the queue so it cannot take a slot past the user's limit.
    task.state = task.startedAt === undefined || actor === "lead" ? "queued" : "working";
    delete task.waitingOn;
    delete task.waitingOnTaskId;
    ctx.idleTold.delete(task.id);
    hist(task, ctx.now(), "task_resumed", "Task resumed.");
    return { id: task.id, title: task.title };
  });
  if (actor === "user") ctx.event("user_changed_task", { t: r.title, verb: "resumed" }, [r.id]);
  await assignSlots(ctx);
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

/** The link was proven by one goal, so it goes when that goal is no longer done. */
function clearPrFor(task: LeadTask, goalId: string): void {
  if (task.pr?.goalId === goalId) delete task.pr;
}

const GOAL_DROPPED_LINE = "goal-dropped:";
const GOAL_STOP_LINE = "goal-stop:";

/** Takes back the drop and stop lines a just-finished task's agents have not read, because a finished task
 *  delivers none and a line left queued keeps its agent from being cleaned up. Returns what the
 *  finished-task line must say about the drops. */
export function takeBackDrops(ctx: LeadCtx, taskId: string): Record<string, string | number> {
  const d = ctx.read();
  const task = findTask(d, taskId);
  const worker = currentWorker(d, taskId);
  const ids = new Set(d.workers.filter((w) => w.taskId === taskId).map((w) => w.sessionId));
  const taken = ctx.outbox.take((l) => ids.has(l.sessionId) && (l.id.startsWith(GOAL_DROPPED_LINE) || l.id.startsWith(GOAL_STOP_LINE)));
  // A submitted line is already in the agent's composer.
  const unread = taken.filter((l) => l.sentAt === undefined && l.sessionId === worker?.sessionId);
  const goals = task.goals.filter((g) => g.state === "dropped" && unread.some((l) => l.id.startsWith(`${GOAL_DROPPED_LINE}${g.id}:`)));
  if (!worker || goals.length === 0) return {};
  return {
    undelivered: goals.map((g) => `"${g.title}"`).join(", "),
    copy: task.noBranch === true ? 0 : 1,
    inTurn: midTurn(ctx, worker.sessionId) ? 1 : 0,
  };
}

export async function dropGoal(
  ctx: LeadCtx,
  actor: Actor,
  goalId: string,
  taskId?: string,
  reason?: string,
  words: { userMessageId?: string; quote?: string } = {},
): Promise<Result> {
  const because = reasonOf(reason);
  const r = await ctx.mutate((d) => {
    const { task, goal } = findGoal(d, goalId);
    if (taskId !== undefined && task.id !== taskId) throw new LeadRefusal("UNKNOWN_GOAL", `There is no goal ${goalId} on this task.`);
    unfinished(task);
    if (actor === "lead") refuseConfirmedItem(task);
    if (goal.state === "done") throw new LeadRefusal("GOAL_FINISHED", "A goal that is done cannot be dropped.");
    const at = ctx.now();
    // A replaced goal is dropped too, and telling its agent to stop would stop the work on its replacement.
    const already = goal.state === "dropped";
    const stop = workFollows(task.goals, goal) ? unpassedStop(goal) : undefined;
    if (actor === "lead" && unpassedStop(goal)?.kind === "user" && stopStillCounts(task.goals, goal)) citeStopWords(d, task, userStopWords(d, task, goal, words), at);
    if (!already) {
      goal.state = "dropped";
      if (because !== undefined) goal.changedBecause = because;
      else delete goal.changedBecause;
      resolveNoProof(d, at, goal.id);
      clearPrFor(task, goal.id);
      hist(task, at, "goal_dropped", withReason(`Goal dropped: ${goal.title}`, because), goal.id);
    }
    // Dropping the last open goal leaves nothing to wait for, so the task is done.
    let finished: { args: Record<string, string | number> } | undefined;
    if (task.state === "working" && finishIfAllDone(task, at, "Remaining goals were dropped.")) {
      finished = onTaskFinishedForTodos(d, task);
    }
    if (stopAt(task)) ctx.idleTold.delete(task.id);
    return {
      id: task.id,
      title: task.title,
      goal: goal.title,
      quote: goal.quote,
      already,
      finished,
      goalsLeft: task.goals.some(isUnfinishedGoal),
      stopGone: stop !== undefined,
      note: task.state === "working" ? atStopNote(task) : undefined,
      ownCopy: task.noBranch !== true,
      workerId: task.state === "draft" ? undefined : currentWorker(d, task.id)?.sessionId,
    };
  });
  const untold: Record<string, string | number> | undefined =
    r.workerId !== undefined && !r.goalsLeft && !r.already
      ? { untold: "last", copy: r.ownCopy ? 1 : 0, inTurn: midTurn(ctx, r.workerId) ? 1 : 0 }
      : undefined;
  // Only while a goal is left: a finished task delivers no line, and one left in the queue would keep its agent from being cleaned up.
  const told =
    r.workerId !== undefined && r.goalsLeft && !r.already
      ? toldOf(await sendToTaskWorkers(ctx, r.id, renderGoalDropped({ title: r.goal, quote: r.quote, because, stopGone: r.stopGone }), `${GOAL_DROPPED_LINE}${goalId}`))
      : undefined;
  if (actor === "user" && !r.already) {
    const missed = told?.find((x) => x.status !== "queued");
    ctx.event(
      "goal_dropped_by_user",
      {
        g: r.goal,
        t: r.title,
        ...(told ? { told: told.length > 0 && !missed ? 1 : 0 } : {}),
        ...(missed ? { why: missed.code ?? missed.status } : {}),
        // The finished-task line below carries these when there is one.
        ...(untold && !r.finished ? untold : {}),
      },
      [r.id],
    );
  }
  if (r.finished) {
    ctx.eventLine(LEAD_EVENT.task_done({ ...r.finished.args, ...untold, ...takeBackDrops(ctx, r.id) }), [r.id]);
  }
  if (r.finished || r.note !== undefined) await assignSlots(ctx);
  if (actor === "user") return {};
  return {
    ...(told ? { told } : {}),
    ...(untold && !r.finished ? { note: renderNoGoalLeft(untold) } : r.note !== undefined ? { note: r.note } : {}),
  };
}

// ---------------------------------------------------------------------------
// Cancel
// ---------------------------------------------------------------------------

/** Commits on a worker branch that are not on the base, and copies with uncommitted work. */
export async function unmergedWork(ctx: LeadCtx, task: LeadTask): Promise<{ commits: number; branches: string[]; dirty: number }> {
  // With no base the copy is compared against the commit the project folder is on.
  const ref = task.base?.branch ?? "HEAD";
  const branches: string[] = [];
  let commits = 0;
  let dirty = 0;
  // Without a copy of its own, what a worker's folder holds is the user's and stays.
  const rows = ctx.read().workers.filter((x) => x.taskId === task.id && workerPlace(x) === "copy");
  // A fresh hand-off leaves two rows on one copy and one branch; each counts once.
  for (const branch of new Set(rows.flatMap((w) => (w.branch ? [w.branch] : [])))) {
    const n = await gitOut(ctx, ctx.projectPath, ["rev-list", "--count", `${ref}..${branch}`]);
    const count = n === null ? 0 : Number.parseInt(n, 10) || 0;
    if (count > 0) { commits += count; branches.push(branch); }
  }
  // A gone row's folder is deleted, and copyDirty reads an unreadable folder as work.
  for (const path of new Set(rows.filter((w) => !w.gone).map((w) => w.profile.checkoutPath))) {
    if (await copyDirty(ctx.git, path)) dirty += 1;
  }
  return { commits, branches, dirty };
}

/** Ends an unfinished task without its work being done. */
export function markCancelled(ctx: LeadCtx, d: LeadStoreState, t: LeadTask, at: number, text: string): void {
  t.state = "cancelled";
  t.finishedAt = at;
  delete t.hold;
  // A session it only waited for is no longer promised to it. Once given back, a later hand over may have attached the same session again.
  const h = t.handOver;
  if (h && h.step !== "released") endPromise(d, h.sessionId);
  withdrawApprovals(d, at, (a) => a.taskId === t.id);
  resolveNeedsYou(d, at, (n) => n.taskId === t.id);
  ctx.idleTold.delete(t.id);
  hist(t, at, "task_cancelled", text);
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
            ...(before.base ? { base: before.base.branch } : {}),
          },
        });
      }
    });
    throw new LeadRefusal("NEEDS_CONFIRM", "Cancelling needs the user's confirmation. The user was asked.", {
      commits: u.commits,
      branches: u.branches,
      ...(before.base ? { base: before.base.branch } : {}),
    });
  }

  if (!input.confirmed) {
    const u = await unmergedWork(ctx, before);
    if (u.commits > 0 || u.dirty > 0) return { needsConfirm: true, commits: u.commits, branches: u.branches, ...(before.base ? { base: before.base.branch } : {}) };
  }

  const attemptId = randomUUID();
  const claim = await ctx.mutate(
    (d) => {
      const t = findTask(d, input.taskId);
      unfinished(t);
      notBusy(t);
      t.busy = { op: "cancel_task", attemptId, since: ctx.now() };
      const live = d.workers.filter((w) => w.taskId === t.id && !w.gone);
      for (const w of d.workers.filter((x) => x.taskId === t.id)) w.wantRunning = false;
      return live;
    },
    { durable: true },
  );
  await releasingClaim(ctx, input.taskId, attemptId, async () => {
    await endWorkers(ctx, claim, {
      commit: (d, at) => {
        const t = d.tasks.find((x) => x.id === input.taskId);
        if (t?.busy?.attemptId !== attemptId) return;
        delete t.busy;
        markCancelled(ctx, d, t, at, "Task cancelled. Copies and branches are kept.");
      },
    });
  });
  ctx.event("user_changed_task", { t: before.title, verb: "cancelled" }, [before.id]);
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
  // Read after the last wait: a session given back meanwhile is the user's to stop.
  const own = ids.filter((id) => !ctx.read().workers.some((w) => w.sessionId === id && givenBack(ctx, w)));
  for (const id of own) ctx.bridgeStopped.add(id);
  await Promise.all(
    own.map(async (id) => {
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

const PR_LINK_TEXT = "Quote the pull request link (http or https) from the agent's report.";

/** The first http or https link in the quoted report line, so a pull request task finishes only on a real one. Self-hosted forges may serve plain http. */
function pullRequestUrl(citation: string): string {
  for (const word of citation.split(/\s+/)) {
    const raw = word.replace(/^[<(\[]+|[>)\].,;]+$/g, "");
    try {
      const u = new URL(raw);
      if ((u.protocol === "https:" || u.protocol === "http:") && raw.length <= 500) return raw;
    } catch {
      // not a link
    }
  }
  throw new LeadRefusal("PR_LINK_MISSING", PR_LINK_TEXT);
}

/** Marks the task done when every live goal is. The caller settles the to-do list. */
function finishIfAllDone(task: LeadTask, at: number, summary: string): boolean {
  const live = task.goals.filter((g) => g.state !== "dropped");
  if (live.length === 0 || !live.every((g) => g.state === "done")) return false;
  task.state = "done";
  task.finishedAt = at;
  task.doneSummary = summary.slice(0, 120);
  hist(task, at, "task_done", "Task done.");
  return true;
}

/** The report line sharing the most words with the citation, so a copy that slipped can be fixed. */
function closestReportLine(citation: string, reports: readonly string[]): string | undefined {
  const words = new Set(normalizeForCitation(citation).split(/\s+/).filter((w) => w.length > 2));
  let best: { line: string; score: number } | undefined;
  for (const report of reports) {
    for (const line of report.split(/\r?\n/)) {
      const trimmed = line.trim();
      if (trimmed === "") continue;
      const score = normalizeForCitation(trimmed).split(/\s+/).filter((w) => words.has(w)).length;
      if (score > 0 && (!best || score > best.score)) best = { line: trimmed, score };
    }
  }
  return best?.line.slice(0, 300);
}

function goalUnsettled(goal: LeadGoal): void {
  if (goal.state === "done") throw new LeadRefusal("GOAL_FINISHED", "This goal is already done.");
  if (goal.state === "dropped") throw new LeadRefusal("GOAL_FINISHED", "This goal was dropped.");
}

/** Keeps the report the citation came from. A failure is logged and holds nothing up: the goal is proved either way. */
function keepAnswer(ctx: LeadCtx, task: LeadTask, goal: LeadGoal, rows: readonly LeadWorker[], citation: string): UndoAnswer | undefined {
  const cited = rows
    .flatMap((w) => ctx.fullReports.get(w.sessionId) ?? [])
    .filter((r) => checkCitation(citation, [reportForCitation(clipReport(r.text))]))
    .sort((a, b) => a.at - b.at)
    .at(-1);
  if (!cited) return undefined;
  try {
    return addAnswer(ctx.deps.abDir, ctx.projectId, task.id, { goal, report: cited.text, at: cited.at });
  } catch (err) {
    log.warn({ taskId: task.id, code: (err as NodeJS.ErrnoException | undefined)?.code }, "lead_answer_write_failed");
    return undefined;
  }
}

const CITATION_NEXT = "If a report gives the confirmation, quote it verbatim; if none does, ask the agent for the missing part.";

export async function markGoalDone(
  ctx: LeadCtx,
  actor: Actor,
  input: { goalId: string; summary: string; citation?: string; evidence?: string[]; askUser?: boolean; blocker?: string },
): Promise<Result> {
  if (actor !== "lead") throw new LeadRefusal("NOT_THE_LEAD", "Only the orchestrator marks goals done.");
  const { task, goal } = findGoal(ctx.read(), input.goalId);
  unfinished(task);
  notBusy(task);
  goalUnsettled(goal);
  const proof = goal.proof;

  // Every row the task ever had counts: a replacement agent continues in its
  // predecessor's copy, so the report that proves a goal may be the older one.
  const rows = ctx.read().workers.filter((w) => w.taskId === task.id);
  const reportKey = (() => {
    const last = [...rows].sort((a, b) => (b.lastReportAt ?? 0) - (a.lastReportAt ?? 0))[0];
    return last ? `${last.sessionId}:${last.lastReportAt ?? 0}` : "";
  })();
  const hay = rows.flatMap((w) => ctx.reports.get(w.sessionId) ?? []).map(reportForCitation);
  // The Lead decides when the user is asked; the card only waits for the user's choice.
  if (input.askUser === true) {
    await ctx.mutate((d) => {
      // Re-read under the lock: accepting a card on a goal settled meanwhile would bring that goal back.
      goalUnsettled(findGoal(d, goal.id).goal);
      const detail = input.blocker !== undefined ? { blocker: input.blocker } : undefined;
      const card = openNeedsYou(d, (n) => n.kind === "no_proof" && n.goalId === goal.id);
      if (!card) raiseNeedsYou(d, ctx.now(), { taskId: task.id, goalId: goal.id, kind: "no_proof", ...(detail ? { detail } : {}) });
      else if (detail) card.detail = detail;
    });
    return { asked: true };
  }
  const missing = (message: string, code: "CITATION_NOT_FOUND" | "EVIDENCE_REQUIRED" | "EVIDENCE_NOT_IN_REPORT" = "CITATION_NOT_FOUND"): never => {
    const seen = ctx.noProofSeen.get(goal.id);
    const misses = seen?.reportKey === reportKey ? seen.misses + 1 : 1;
    ctx.noProofSeen.set(goal.id, { reportKey, misses });
    const closest = input.citation ? closestReportLine(input.citation, hay) : undefined;
    const facts = ` Misses on this goal since the agent's last report: ${misses}.${closest ? ` Closest line in the reports: "${closest}"` : ""}`;
    throw new LeadRefusal(code, `${message}${facts}`, { misses, ...(closest ? { closestLine: closest } : {}) });
  };
  if (!input.citation) return missing(`Quote the agent's own report in \`citation\`. ${CITATION_NEXT}`);
  const prUrl = proof.kind === "pull_request" ? pullRequestUrl(input.citation) : undefined;
  if (!checkCitation(input.citation, hay)) {
    return missing(`The citation is not in any agent's report on this task. ${CITATION_NEXT}`);
  }
  const citation = input.citation;

  const cited = [...new Set(input.evidence ?? [])];
  if (goal.needsEvidence && cited.length === 0) {
    return missing(
      "This goal needs a file as proof. Pass `evidence`: the full path of each file, exactly as the agent's report wrote it. Ask the agent to save the file and name its path if the report has none.",
      "EVIDENCE_REQUIRED",
    );
  }
  for (const path of cited) {
    // Raw substring, no normalising: a path that differs by case or a slash is a different file.
    if (!hay.some((h) => h.includes(path))) {
      return missing("That path is not in any agent's report on this task. Pass it exactly as the report wrote it, or ask the agent to report the path if none does.", "EVIDENCE_NOT_IN_REPORT");
    }
  }
  // Copies are made off the store lock; the commit below re-reads the goal and
  // the copies are deleted again if it refuses.
  const storeDir = evidenceStoreDir(ctx.deps.abDir, ctx.projectId, task.id);
  const copied: LeadEvidence[] = [];
  if (cited.length > 0) {
    const inbox = await evidenceInboxRoot(ctx.projectId, task.id);
    const roots = [...new Set([...rows.map((w) => w.profile.checkoutPath), ...(inbox ? [inbox] : [])])];
    let bytesSoFar = task.goals.reduce((n, g) => n + (g.evidence ?? []).reduce((m, e) => m + e.bytes, 0), 0);
    try {
      for (const path of cited) {
        const ev = await copyCitedEvidence({ cited: path, roots, storeDir, taskBytesSoFar: bytesSoFar, at: ctx.now() });
        copied.push(ev);
        bytesSoFar += ev.bytes;
      }
    } catch (err) {
      await removeEvidenceFiles(storeDir, copied);
      throw err;
    }
  }

  const undoAnswer = keepAnswer(ctx, task, goal, rows, citation);

  const done = await ctx.mutate((d) => {
    const found = findGoal(d, goal.id);
    unfinished(found.task);
    if (copied.length > 0 && found.goal.state !== "open" && found.goal.state !== "active") {
      throw new LeadRefusal("GOAL_FINISHED", "This goal was finished while its files were being kept.");
    }
    if (copied.length > 0) {
      // The cap was checked against a read taken before the copies; another goal of
      // this task may have kept its own files since.
      const kept = found.task.goals.filter((g) => g.id !== goal.id).reduce((n, g) => n + (g.evidence ?? []).reduce((m, e) => m + e.bytes, 0), 0);
      if (kept + copied.reduce((n, e) => n + e.bytes, 0) > EVIDENCE_TASK_MAX_BYTES) {
        throw new LeadRefusal("EVIDENCE_TOO_LARGE", "This task already keeps as much evidence as it can. Ask the agent for a smaller file.");
      }
    }
    const at = ctx.now();
    found.goal.state = "done";
    found.goal.doneAt = at;
    resolveNoProof(d, at, goal.id);
    found.goal.proofLine = input.summary.slice(0, 120);
    found.goal.citation = citation;
    if (copied.length > 0) found.goal.evidence = copied;
    if (undoAnswer) found.task.answeredAt = at;
    hist(found.task, at, "goal_done", `Goal done: ${found.goal.title}`, goal.id);
    if (prUrl !== undefined) found.task.pr = { url: prUrl, at, goalId: goal.id };
    const opened = prUrl !== undefined ? (found.task.newBranch?.name ?? d.workers.find((w) => w.taskId === found.task.id && !w.gone)?.branch ?? "") : undefined;
    if (finishIfAllDone(found.task, at, input.summary)) {
      ctx.idleTold.delete(found.task.id);
      const { args } = onTaskFinishedForTodos(d, found.task);
      return { finished: args, id: found.task.id, opened, prUrl, proofLine: found.goal.proofLine ?? "" };
    }
    // At a stop the task waits for the Lead or the user again, which is a new idle period.
    if (stopAt(found.task)) ctx.idleTold.delete(found.task.id);
    return { id: found.task.id, opened, prUrl, proofLine: found.goal.proofLine ?? "", note: atStopNote(found.task) };
  }).catch(async (err: unknown) => {
    undoAnswer?.();
    await removeEvidenceFiles(storeDir, copied);
    throw err;
  });
  ctx.noProofSeen.delete(goal.id);
  if (done.finished) {
    ctx.eventLine(LEAD_EVENT.task_done({ ...done.finished, ...takeBackDrops(ctx, done.id!) }), [done.id!]);
  }
  if (done.finished || done.note !== undefined) await assignSlots(ctx);
  if (done.prUrl) ctx.event("pr_opened", { branch: done.opened ?? "", url: done.prUrl }, [done.id!]);
  return { done: true, proofLine: done.proofLine, ...(done.note !== undefined ? { note: done.note } : {}) };
}

// ---------------------------------------------------------------------------
// App actions: chat and drafts
// ---------------------------------------------------------------------------

export function requireLeadOpen(state: LeadStoreState): void {
  if (!state.lead || state.lead.status === "closed") {
    throw new LeadRefusal("LEAD_NOT_OPEN", "The orchestrator is not open.");
  }
}

export async function say(
  ctx: LeadCtx,
  actor: Actor,
  input: { text: string; targetTaskId?: string; replyToTaskId?: string; handOverSessionId?: string },
): Promise<Result> {
  requireUser(actor, "write in the orchestrator chat");
  const target = input.targetTaskId ?? input.replyToTaskId;
  let session: Awaited<ReturnType<typeof attachSession>> | undefined;
  if (input.handOverSessionId !== undefined) {
    if (target !== undefined) throw new LeadRefusal("INVALID_ARGUMENT", "A session can only be handed over with a new request, not on a message for a task.");
    requireLeadOpen(ctx.read());
    session = await attachSession(ctx, input.handOverSessionId);
  }
  const out = await ctx.mutate((d) => {
    requireLeadOpen(d);
    const task = target !== undefined ? findTask(d, target) : undefined;
    if (task) unfinishedForGoal(task);
    const at = ctx.now();
    const id = recordUserText(d, at, input.text, "chat", task?.id ?? null, task ? "explicit" : null,
      session ? { handOver: { sessionId: session.sessionId, name: session.name } } : {});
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
  ctx.queueUser(out.id, renderLeadUser({ messageId: out.id, text: out.text, ...(out.title ? { taskTitle: out.title } : {}), ...(session ? { handOver: session } : {}) }));
  return { messageId: out.id };
}

/** Whether a draft still has the owner behind it: their OK holds it without the
 *  message that first asked, and a draft they never OK'd needs one that asks. */
export function draftStillAsked(d: LeadStoreState, t: LeadTask): boolean {
  return t.todos?.confirmed !== undefined || d.userMessages.some((m) => citesTask(m, t.id));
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
    const left = followMessageDecisions(d, m.id, before, to?.id ?? null, at);
    const touched = new Set<string>([...before, ...left]);
    if (to) touched.add(to.id);
    // A draft nobody asks for any more has nothing left to start once the
    // message leaves, so it goes in the same write: a second request from the
    // app could lose the race with another device's Start.
    for (const id of before) {
      const t = d.tasks.find((x) => x.id === id);
      if (!t || t.id === to?.id || t.state !== "draft") continue;
      if (draftStillAsked(d, t)) continue;
      if (t.todos) {
        t.state = "cancelled";
        t.finishedAt = at;
        t.closedAt = at;
        t.todos.dropped = { at, by: "bridge", reason: "Its message moved to another task" };
      } else {
        d.tasks = d.tasks.filter((x) => x.id !== t.id);
      }
      releaseTaskDecisions(d, t.id);
      resolveLeadQuestionsFor(d, at, t.id);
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

/** The Lead's Start for a draft that is not on the to-do list, on the user's own typed words. */
export async function startTaskOnWords(
  ctx: LeadCtx,
  actor: Actor,
  input: { taskId: string; userMessageId: string; quote: string },
): Promise<Result> {
  if (actor !== "lead") throw new LeadRefusal("NOT_THE_LEAD", "Only the orchestrator starts a task this way.");
  const s = ctx.read();
  requireLeadOpen(s);
  const m = messageById(s, input.userMessageId);
  if (!authorizes(m) || !quoteIn(input.quote, m.text)) {
    throw new LeadRefusal("MESSAGE_NOT_ASKING", "Start a task only when the user's own message asks for the work, typed in the chat or given as an answer to your question, and quote their words.");
  }
  const t = findTask(s, input.taskId);
  if (t.state !== "draft") throw new LeadRefusal("TASK_NOT_DRAFT", `${t.title} has already started.`);
  const b = t.todos;
  if (isOpenItem(t) || (b !== undefined && (b.needsOk || b.pending || b.fromFile || b.link))) {
    throw new LeadRefusal("INVALID_ARGUMENT", `${t.title} is a to-do item; items start with start_items.`);
  }
  const asked = t.goals.some((g) => g.sourceMessageId === m.id) || citesTask(m, t.id);
  if (!asked) throw new LeadRefusal("MESSAGE_NOT_ASKING", `That message is not one ${t.title} was made from.`);
  return startTaskAs(ctx, actor, t.id, { kind: "message", userMessageId: m.id });
}

function notWaitingOnOk(t: LeadTask, by: StartedBy): void {
  if (t.todos?.needsOk !== undefined) {
    throw new LeadRefusal("NEEDS_OK", "The user has to OK this item's change before it starts.");
  }
  // A start on the user's words is checked by its caller: start_items for a confirmed item, startTaskOnWords for a plain draft.
  if (by.kind === "keep_going" && t.todos?.confirmed === undefined) {
    throw new LeadRefusal("NOT_CONFIRMED", "The user has not confirmed this item.");
  }
}

export async function startTaskAs(ctx: LeadCtx, actor: Actor, taskId: string, by: StartedBy, digest?: string): Promise<Result> {
  if (by.kind === "user") requireUser(actor, "start a task");
  else if (actor !== "lead") throw new LeadRefusal("NOT_THE_LEAD", "Only the orchestrator starts a task this way.");
  const draft = findTask(ctx.read(), taskId);
  if (draft.state !== "draft") throw new LeadRefusal("TASK_NOT_DRAFT", "This task has already started.");
  // Checked before git; the lock check below is the one that decides.
  if (digest !== undefined && digest !== draftDigest(draft)) throw new LeadRefusal("DRAFT_CHANGED", DRAFT_CHANGED_TEXT);
  notWaitingOnOk(draft, by);
  if (by.kind === "message") {
    const m = by.userMessageId !== undefined ? ctx.read().userMessages.find((x) => x.id === by.userMessageId) : undefined;
    if (!m || !authorizes(m)) throw new LeadRefusal("INVALID_ARGUMENT", "Start only on a message the user typed.");
  }

  // Git stays outside the store lock. A base another task will create is checked when its agent starts.
  const pick = inUsersPlace(draft) ? null : (draft.base?.branch ?? (await defaultBase(ctx)));
  const planned = pick !== null && claimedNewBranches(ctx.read(), taskId).includes(pick);
  if (pick && !planned && !(await localBranchExists(ctx, pick))) {
    throw new LeadRefusal("BASE_NOT_FOUND", `Branch ${pick} no longer exists. The user can pick another branch on the draft card.`);
  }
  const title = await ctx.mutate((d) => {
    requireLeadOpen(d);
    const t = findTask(d, taskId);
    if (t.state !== "draft") throw new LeadRefusal("TASK_NOT_DRAFT", "This task has already started.");
    if (digest !== undefined && digest !== draftDigest(t)) throw new LeadRefusal("DRAFT_CHANGED", DRAFT_CHANGED_TEXT);
    notWaitingOnOk(t, by);
    if ((t.base?.branch ?? null) !== (draft.base?.branch ?? null)) throw new LeadRefusal("TASK_BUSY", "The task changed while it was starting. Try again.");
    const at = ctx.now();
    let startedBy: StartedBy = by;
    if (by.kind === "user" && t.todos && t.todos.confirmed === undefined) {
      // The tap OKs the card's text, so that OK is what authorizes the goals.
      const okId = recordPlanOk(d, at, renderOkText(t), t.id);
      for (const g of t.goals) g.sourceMessageId = okId;
      t.todos.confirmed = { at, by: "card", okMessageId: okId };
      delete t.todos.suggested;
      startedBy = { kind: "user", userMessageId: okId };
    }
    beginTask(d, t, at, startedBy);
    ctx.idleTold.delete(t.id);
    return t.title;
  });
  await assignSlots(ctx);
  const snap = ctx.read();
  const after = findTask(snap, taskId);
  if (after.state !== "queued") return { state: after.state };
  const why = queuedCause(snap, after);
  const usage = slotUsage(snap);
  const holders = usage.holders.map((h) => h.title);
  if (why.cause === "no_free_slot") {
    ctx.event("task_queued", { t: title, cause: why.cause, slots: slotsText(usage), holders: holders.join("\n") }, [taskId]);
    return { state: "queued", reason: "no free slot", slots: slotsText(usage), holders };
  }
  ctx.event("task_queued", { t: title, cause: why.cause, ...(why.cause === "dependency" ? { on: why.on } : {}) }, [taskId]);
  return {
    state: "queued",
    reason: why.cause === "dependency" ? `waits on ${why.on}` : "the orchestrator is paused",
    slots: slotsText(usage),
    holders,
  };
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
    if (t.todos) {
      t.todos.dropped = { at, by: "user", ...(t.todos.pending?.drop ? { leadSuggested: t.todos.pending.drop.why } : {}) };
    }
    if (t.handOver) endPromise(d, t.handOver.sessionId);
    releaseTaskDecisions(d, t.id);
    resolveLeadQuestionsFor(d, at, t.id);
    resolveNeedsYou(d, at, (n) => n.taskId === t.id);
    ctx.idleTold.delete(t.id);
    return { id: t.id, title: t.title, todos: t.todos !== undefined };
  });
  ctx.event("todo_user_dropped", { t: out.title }, [out.id]);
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
    base?: string;
  },
): Promise<Result> {
  requireUser(actor, "edit a draft");
  if (input.base !== undefined) {
    const draft = ctx.read().tasks.find((t) => t.id === input.taskId);
    if (draft?.noBranch) throw new LeadRefusal("NO_BRANCH_TASK", NO_BRANCH_TEXT);
    if (draft?.handOver) throw new LeadRefusal("INVALID_ARGUMENT", "This task continues a session of yours on the branch it is on, so it has no base branch.");
    const planned = claimedNewBranches(ctx.read(), input.taskId).includes(input.base);
    if (!branchNameOk(input.base) || !(planned || (await localBranchExists(ctx, input.base)))) {
      throw new LeadRefusal("BASE_NOT_FOUND", `There is no local branch ${input.base}.`);
    }
  }
  const fact = await ctx.mutate((d) => {
    const t = findTask(d, input.taskId);
    if (t.state !== "draft") throw new LeadRefusal("TASK_NOT_DRAFT", "This task has already started.");
    const at = ctx.now();
    let baseFact: string | undefined;
    if (input.base !== undefined) {
      baseFact = liveWriterFact(d, input.base, t.id);
      // The owner's own act, so it needs no quote.
      t.base = { branch: input.base, by: "user", at };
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
      delete g.changedBecause;
    }
    const remove = new Set(input.removeGoalIds ?? []);
    if (remove.size > 0) {
      t.goals = t.goals.filter((g) => !remove.has(g.id));
      for (const g of t.goals) g.dependsOn = g.dependsOn.filter((x) => !remove.has(x));
    }
    if (t.goals.length === 0) throw new LeadRefusal("INVALID_ARGUMENT", "A task needs at least one goal.");
    return baseFact;
  });
  return fact !== undefined ? { note: fact } : {};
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
      expects: GOAL_EXPECTS_DEFAULT,
    };
    t.goals.push(goal);
    const attachedTo = currentWorker(d, t.id)?.sessionId ?? null;
    hist(t, at, "goal_added", `Goal added by the user: ${goal.title}`, goal.id);
    ctx.idleTold.delete(t.id);
    return { goalId: goal.id, title: goal.title, quote: goal.quote, t: t.title, id: t.id, started: t.startedAt !== undefined, attachedTo, behind: stopBefore(t.goals, goal.id)?.title };
  });
  if (out.behind !== undefined) await assignSlots(ctx);
  let notTold: string | undefined;
  if (out.attachedTo !== null) {
    const told = await sendToTaskWorker(ctx, out.id, out.attachedTo, renderGoalAdded({ title: out.title, quote: out.quote, expects: GOAL_EXPECTS_DEFAULT, behind: out.behind }));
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
    const at = ctx.now();
    if (goal.state === "dropped") delete goal.changedBecause;
    goal.state = "open";
    goal.reopenedAt = at;
    delete goal.doneAt;
    delete goal.proofLine;
    delete goal.citation;
    delete goal.waived;
    const droppedEvidence = goal.evidence ?? [];
    delete goal.evidence;
    clearPrFor(task, goal.id);
    hist(task, at, "goal_reopened", `Goal reopened: ${goal.title}`, goal.id);
    if (task.state === "done") {
      unfinishTask(d, task, "queued", at);
      hist(task, at, "task_reopened", "Task reopened.");
    }
    ctx.idleTold.delete(task.id);
    return { t: task.title, g: goal.title, id: task.id, droppedEvidence };
  });
  // The files go now rather than at the next sweep, whose grace period spares young files.
  await removeEvidenceFiles(evidenceStoreDir(ctx.deps.abDir, ctx.projectId, out.id), out.droppedEvidence);
  await sweepEvidenceNow(ctx);
  await assignSlots(ctx);
  ctx.event("goal_added_by_user", { g: out.g, t: out.t }, [out.id]);
  return {};
}

// ---------------------------------------------------------------------------
// Read actions
// ---------------------------------------------------------------------------

/** One chunk of a stored evidence file, found by ids the bridge issued; the app never names a path. */
export async function getEvidenceAction(
  ctx: LeadCtx,
  input: { taskId: string; goalId: string; evidenceId: string; offset?: number },
): Promise<Result> {
  const task = ctx.read().tasks.find((t) => t.id === input.taskId);
  const ev = task?.goals.find((g) => g.id === input.goalId)?.evidence?.find((e) => e.id === input.evidenceId);
  if (!task || !ev) throw new LeadRefusal("EVIDENCE_NOT_FOUND", "There is no such evidence file.");
  const offset = input.offset ?? 0;
  const chunk = await readEvidenceChunk(evidenceStoreDir(ctx.deps.abDir, ctx.projectId, task.id), ev, offset);
  return { name: ev.name, mediaType: ev.mediaType, size: chunk.size, offset, data: chunk.data, eof: chunk.eof };
}

/** Found by id alone: the file outlives the task's row in the store. */
export function getAnswerAction(ctx: LeadCtx, input: { taskId: string }): Result {
  const kept = readAnswers(ctx.deps.abDir, ctx.projectId, input.taskId);
  if (!kept) throw new LeadRefusal("ANSWER_NOT_FOUND", "No answer is kept for that task.");
  return { ...kept };
}

/** By id alone, like the kept answer: both outlive the task's row. */
function keptChanges(ctx: LeadCtx, taskId: string): LeadChanges {
  const kept = readChanges(ctx.deps.abDir, ctx.projectId, taskId);
  if (!kept) throw new LeadRefusal("CHANGES_NOT_FOUND", "No changed files are kept for that task.");
  return kept;
}

export function getChangesAction(ctx: LeadCtx, input: { taskId: string }): Result {
  return { ...changesView(keptChanges(ctx, input.taskId)) };
}

export async function getChangeDiffAction(ctx: LeadCtx, input: { taskId: string; fileId: string }): Promise<Result> {
  const kept = keptChanges(ctx, input.taskId);
  // In the project folder, since the copy that made the commits may be gone.
  const found = await fileDiff(ctx.git, ctx.projectPath, kept, input.fileId).catch(() => ({ kind: "failed" as const }));
  if (!found) throw new LeadRefusal("CHANGES_NOT_FOUND", "That file is not among the task's changes.");
  if (found.kind === "gone") throw new LeadRefusal("CHANGES_GONE", "Git no longer has the commits of this change.");
  if (found.kind === "failed") throw new LeadRefusal("CHANGES_FAILED", "The change could not be read from git.");
  const { kind: _, truncated, ...diff } = found;
  return { ...diff, ...(truncated ? { truncated: true as const } : {}) };
}

export function getTaskAction(ctx: LeadCtx, input: { taskId: string }): Result {
  const detail = buildLeadTaskDetail(ctx.read(), input.taskId);
  return detail as unknown as Result;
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

/** One folder; a fresh hand-off leaves the predecessor's row on the same checkout as its successor's. */
type Copy = {
  workers: LeadWorker[];
  /** The newest row, which says where the copy is. */
  worker: LeadWorker;
  branch: string;
  checkoutId?: string;
} & (
  | { kind: "keep"; reason: CopyKeptReason }
  /** `mergedTip`: the branch tip whose work was found merged, the only one the branch may be deleted at. */
  | { kind: "remove"; checkoutId: string; mergedTip: string | null }
  /** Nothing is left on disk or in the checkout records, so only the rows are. */
  | { kind: "removed"; branchLeft: boolean }
  /** A removal that started, whose record cannot be read while the folder is still there. */
  | { kind: "unread" }
);

interface CopyGroup {
  /** `session:<id>` when the session row no longer names a checkout. */
  copyId: string;
  checkoutId: string | undefined;
  workers: LeadWorker[];
  /** The newest row, which says where the copy is and what branch it is on. */
  worker: LeadWorker;
}

function copyGroups(ctx: LeadCtx, workers: readonly LeadWorker[]): CopyGroup[] {
  const groups = new Map<string, CopyGroup>();
  for (const w of workers.filter((x) => workerPlace(x) === "copy")) {
    const checkoutId = ctx.deps.sessions.get(w.sessionId)?.checkoutId;
    const copyId = checkoutId ?? `session:${w.sessionId}`;
    const g = groups.get(copyId);
    if (!g) groups.set(copyId, { copyId, checkoutId, workers: [w], worker: w });
    else {
      g.workers.push(w);
      if (w.startedAt > g.worker.startedAt) g.worker = w;
    }
  }
  return [...groups.values()];
}

async function branchTip(ctx: LeadCtx, worker: LeadWorker): Promise<string | null> {
  return worker.branch ? gitOut(ctx, ctx.projectPath, ["rev-parse", worker.branch]) : null;
}

/** Commits on a detached HEAD, or on another branch, would not be on the agent's branch once the folder is gone. */
async function onOwnBranch(ctx: LeadCtx, cwd: string, tip: string | null, commit = "HEAD"): Promise<boolean> {
  return tip !== null && (await ctx.git(cwd, ["merge-base", "--is-ancestor", commit, tip])).exitCode === 0;
}

/** Whether an unclosed task still builds on this branch or ends in it, so deleting it would break that task even when its work is merged. */
function branchNeeded(d: Pick<LeadStoreState, "tasks">, branch: string, exceptTaskId: string): boolean {
  return d.tasks.some(
    (t) =>
      t.id !== exceptTaskId &&
      t.closedAt === undefined &&
      (t.base?.branch === branch ||
        t.newBranch?.name === branch ||
        t.goals.some((g) => g.state !== "dropped" && g.proof.kind !== "report" && g.proof.into === branch)),
  );
}

/** Whether a session other than the task's own agents is open on this copy, which would lose its folder with it. */
const openedByUser = (ctx: LeadCtx, checkoutId: string, rows: readonly LeadWorker[]): boolean =>
  ctx.deps.sessions
    .list()
    .some((r) => r.checkoutId === checkoutId && !rows.some((w) => w.sessionId === r.id) && (!r.archived || ctx.deps.sessions.isRunning(r.id)));

async function inspectCopies(ctx: LeadCtx, task: LeadTask, workers: readonly LeadWorker[]): Promise<Copy[]> {
  const ref = task.base?.branch ?? "HEAD";
  // A merge goal can name a branch other than the base; work that landed there counts as merged too.
  const goalTargets = mergedTargets(task);
  const out: Copy[] = [];
  for (const { checkoutId, workers: rows, worker } of copyGroups(ctx, workers)) {
    const branch = worker.branch ?? "";
    const base = { workers: rows, worker, branch, checkoutId };
    const keep = (reason: CopyKeptReason): void => void out.push({ ...base, kind: "keep", reason });
    const record = checkoutId ? await ctx.deps.worktrees.recordFor(ctx.projectId, checkoutId) : undefined;
    // A removal that already started passed these checks once. Git may have deleted files or the folder's `.git` since; anything the user changed after still keeps the copy.
    const started = rows.some((r) => r.cleanupHeldSince !== undefined);
    // The record is the last thing a removal deletes, but a file that could not be read also gives none, so only a missing folder proves nothing is left.
    if (checkoutId && !record) {
      if (!existsSync(worker.profile.checkoutPath)) {
        const left = branch !== "" && (await localBranchExists(ctx, branch));
        out.push({ ...base, kind: "removed", branchLeft: left });
        continue;
      }
      if (started) {
        out.push({ ...base, kind: "unread" });
        continue;
      }
    }
    if (!checkoutId || record?.leadOwnerTaskId !== task.id || openedByUser(ctx, checkoutId, rows)) {
      keep("unowned");
      continue;
    }
    const cwd = worker.profile.checkoutPath;
    const state = await copyState(ctx.git, cwd, started);
    if (state === "dirty" || (state === "unreadable" && !started)) {
      keep("uncommitted");
      continue;
    }
    const tip = await branchTip(ctx, worker);
    if (state === "clean" && !(await onOwnBranch(ctx, cwd, tip))) {
      keep("no_branch");
      continue;
    }
    // A branch the user named is theirs, so only its copy goes; work that is only on its own branch, or on another agent's, has not landed anywhere.
    let merged = false;
    if (tip !== null && task.newBranch === undefined && !branchNeeded(ctx.read(), branch, task.id)) {
      for (const target of [ref, ...goalTargets.filter((t) => t !== worker.branch && !isAgentBranchName(ctx.read(), t))]) {
        if ((await ctx.git(ctx.projectPath, ["merge-base", "--is-ancestor", tip, target])).exitCode === 0) {
          merged = true;
          break;
        }
      }
    }
    out.push({ ...base, checkoutId, kind: "remove", mergedTip: merged ? tip : null });
  }
  return out;
}

const ASK_TEXT_MAX = 200;

/** What a close would leave unanswered on the task. */
function openAsks(state: LeadStoreState, task: LeadTask): ClosePreview["asks"] {
  const line = (text: string): string => {
    const one = text.replace(/\s+/g, " ").trim();
    return one.length > ASK_TEXT_MAX ? `${one.slice(0, ASK_TEXT_MAX - 1).trimEnd()}…` : one;
  };
  const asks: ClosePreview["asks"] = [];
  for (const n of state.needsYou) {
    if (n.resolvedAt !== undefined || n.taskId !== task.id || n.kind === "cleanup_held" || n.kind === "approval") continue;
    asks.push({ kind: "question", text: line(needsYouQuestion(n, state)) });
  }
  for (const a of state.approvals) {
    if (a.state === "open" && a.taskId === task.id) asks.push({ kind: "approval", text: line(a.kind === "hard_line" ? (a.lineText ?? a.command) : a.command) });
  }
  for (const m of state.userMessages) {
    if (citesTask(m, task.id) && m.at > (task.finishedAt ?? 0) && isUntriaged(m)) asks.push({ kind: "message", text: line(m.text) });
  }
  return asks;
}

export async function closePreview(ctx: LeadCtx, taskId: string): Promise<ClosePreview> {
  const task = findTask(ctx.read(), taskId);
  if (!isFinished(task)) throw new LeadRefusal("TASK_NOT_FINISHED", "Only a finished task can be closed.");
  const copies = await inspectCopies(ctx, task, ctx.read().workers.filter((w) => w.taskId === taskId && !w.gone));
  const branchesKept = new Set<string>();
  const kept: ClosePreview["kept"] = [];
  let removable = 0;
  for (const c of copies) {
    if (c.kind === "keep") {
      kept.push({ branch: c.branch, reason: c.reason });
      continue;
    }
    if (c.kind === "unread") {
      kept.push({ branch: c.branch, reason: "unowned" });
      continue;
    }
    if (c.kind === "removed") continue;
    removable += 1;
    if (c.mergedTip === null) branchesKept.add(c.branch);
  }
  const now = ctx.read();
  return { removable, branchesKept: [...branchesKept], kept, asks: openAsks(now, now.tasks.find((t) => t.id === taskId) ?? task) };
}

export interface CleanupResult {
  removed: number;
  kept: { branch: string; reason: CopyKeptReason | "held" }[];
  held: { branch: string; reason: string }[];
  /** Every branch the work is still on, whether its copy went or stayed. */
  branches: string[];
}

interface CleanupOptions {
  /** Ends other programs that hold a copy's folder, so only a Retry the user pressed on a held copy passes it. */
  evictHolders: boolean;
  /** What to do with these copies, when the caller has judged them itself. */
  copies?: Copy[];
  /** Asked before a copy is touched and again just before its folder goes; a copy it rejects is left exactly as it was. */
  stillOk?: (copy: Copy) => Promise<boolean>;
  /** A removal that fails leaves the copy and its rows as they were instead of holding it for the timer. */
  keepOnFailure?: boolean;
}

export async function cleanupCopies(ctx: LeadCtx, task: LeadTask, all: readonly LeadWorker[], opts: CleanupOptions): Promise<CleanupResult> {
  // Everything below deletes or archives, and a handed-over session is the user's.
  const workers = all.filter((w) => !isHandedOver(w));
  const copies = opts.copies ?? (await inspectCopies(ctx, task, workers));
  let removed = 0;
  const branches = new Set<string>();
  /** Branches of copies that went, which may have gone with them. */
  const dropped = new Set<string>();
  const kept: CleanupResult["kept"] = [];
  const held: CleanupResult["held"] = [];
  const rowFate = new Map<string, "gone" | "held" | "kept">();
  // Called once the folder is gone or was never the bridge's, so every row is gone whatever its delete did.
  const dropSessions = async (ids: readonly string[], label: string): Promise<void> => {
    for (const id of ids) {
      try {
        await ctx.deps.sessions.delete(id);
      } catch (err) {
        ctx.deps.reportError(err, label);
        try { ctx.deps.sessions.archive(id); } catch { /* the row may already be gone */ }
      }
      rowFate.set(id, "gone");
    }
  };
  // Deleting the session row never touches the folder, which is the user's.
  for (const w of workers.filter((x) => workerPlace(x) === "read_only_folder")) {
    ctx.ledger.retire(w.sessionId);
    await dropSessions([w.sessionId], "lead:cleanupProjectWorker");
  }
  if (task.noBranch && task.earlierTaskIds) await removeEarlierAnswers(ctx.projectPath, task.id);
  for (const c of copies) {
    if (opts.stillOk && !(await opts.stillOk(c))) continue;
    const ids = c.workers.map((w) => w.sessionId);
    for (const id of ids) ctx.ledger.retire(id);
    const archiveAll = (fate: "held" | "kept"): void => {
      for (const id of ids) {
        rowFate.set(id, fate);
        try { ctx.deps.sessions.archive(id); } catch { /* the row may already be gone */ }
      }
    };
    if (c.kind === "keep") {
      kept.push({ branch: c.branch, reason: c.reason });
      // Commits on a detached HEAD are not on the branch.
      if (c.reason !== "no_branch" && c.branch !== "") branches.add(c.branch);
      archiveAll("kept");
      continue;
    }
    if (c.kind === "unread") {
      if (c.branch !== "") branches.add(c.branch);
      held.push({ branch: c.branch, reason: "WORKTREE_MISSING" });
      kept.push({ branch: c.branch, reason: "held" });
      archiveAll("held");
      continue;
    }
    if (c.kind === "removed") {
      dropped.add(c.branch);
      if (c.branchLeft) branches.add(c.branch);
      await dropSessions(ids, "lead:cleanupCopy");
      continue;
    }
    // Stored before the folder is touched: after a crash half way, the missing files must not read as the user's own changes.
    const marked = new Set<string>();
    await ctx.mutate((d) => {
      for (const w of d.workers) {
        if (!ids.includes(w.sessionId) || w.cleanupHeldSince !== undefined) continue;
        w.cleanupHeldSince = ctx.now();
        marked.add(w.sessionId);
      }
    }, { durable: true, silent: true });
    const unmark = (): Promise<void> =>
      ctx.mutate((d) => {
        for (const w of d.workers) if (marked.has(w.sessionId)) delete w.cleanupHeldSince;
      }, { durable: true, silent: true });
    if (opts.stillOk && !(await opts.stillOk(c))) {
      await unmark();
      continue;
    }
    // Read again: the branch may have got a commit, or a task been based on it, since the copies were inspected.
    const tipKept = c.mergedTip !== null && (await gitOut(ctx, ctx.projectPath, ["rev-parse", c.branch])) === c.mergedTip;
    const deleteBranch = tipKept && !branchNeeded(ctx.read(), c.branch, task.id);
    if (!deleteBranch) branches.add(c.branch);
    // Without `stillOk` nothing has looked since the copies were inspected, and the user can open a session at any moment.
    if (!opts.stillOk && openedByUser(ctx, c.checkoutId, c.workers)) {
      await unmark();
      kept.push({ branch: c.branch, reason: "unowned" });
      branches.add(c.branch);
      archiveAll("kept");
      continue;
    }
    try {
      await ctx.deps.worktrees.remove({ checkoutId: c.checkoutId, force: true, deleteBranch, evictHolders: opts.evictHolders });
    } catch (err) {
      const code = (err as { code?: string }).code ?? "ERROR";
      log.warn({ taskId: task.id, workerId: ids[0], code }, "lead_cleanup_failed");
      held.push({ branch: c.branch, reason: code === CLOSE_HELD_CODE ? "held" : code });
      kept.push({ branch: c.branch, reason: "held" });
      if (opts.keepOnFailure) await unmark();
      else archiveAll("held");
      continue;
    }
    dropped.add(c.branch);
    removed += 1;
    await dropSessions(ids, "lead:cleanupCopy");
  }
  if (rowFate.size > 0) {
    const at = ctx.now();
    await ctx.mutate((d) => {
      // In the same commit that drops the rows, so the done record never names a branch that went with them.
      const closed = d.tasks.find((t) => t.id === task.id && t.closedAt !== undefined);
      if (closed) {
        const before = closed.branchesLeft ?? liveBranches(d, task.id);
        closed.branchesLeft = branchTexts([...before.filter((b) => !dropped.has(b)), ...branches]);
      }
      for (const w of d.workers) {
        const fate = rowFate.get(w.sessionId);
        if (fate === "held") w.cleanupHeldSince ??= at;
        else if (fate !== undefined) delete w.cleanupHeldSince;
        if (fate === "gone") w.gone = true;
      }
    });
    // No goal is proved after this. A folder task's stay: get_state reads them to leave out a report its answers already hold.
    if (!task.noBranch) for (const id of rowFate.keys()) ctx.fullReports.delete(id);
  }
  return { removed, kept, held, branches: [...branches] };
}

export function raiseCleanupHeld(d: LeadStoreState, at: number, taskId: string, held: CleanupResult["held"]): void {
  for (const h of held) raiseNeedsYou(d, at, { taskId, kind: "cleanup_held", detail: { branch: h.branch.slice(0, 200), reason: h.reason.slice(0, 100) } });
}

/** Runs work under a task claim taken with `attemptId`, dropping the claim if the work throws. The caller's commit drops it on success. */
export async function releasingClaim<T>(ctx: LeadCtx, taskId: string, attemptId: string, work: () => Promise<T>): Promise<T> {
  try {
    return await work();
  } catch (err) {
    await ctx.mutate((d) => {
      const t = d.tasks.find((x) => x.id === taskId);
      if (t?.busy?.attemptId === attemptId) delete t.busy;
    }).catch(() => undefined);
    throw err;
  }
}

export interface RecleanResult extends CleanupResult {
  /** Rows of the copies left alone because a session is open on them. */
  inUse: string[];
}

export const copyInUseRefusal = (): LeadRefusal =>
  new LeadRefusal("COPY_IN_USE", "A session is open on this folder. Archive or delete that session first.");

/** Cleans a closed task's copies again under its claim, never one a session is open on. `pick` names the workers, or null to leave the task alone; `settle` runs in the commit that drops the claim. */
export async function recleanCopies(
  ctx: LeadCtx,
  taskId: string,
  by: CloseBy,
  pick: (d: LeadStoreState, t: LeadTask) => LeadWorker[] | null,
  settle: (d: LeadStoreState, at: number, result: RecleanResult) => void,
  stillOk?: (copy: Copy) => Promise<boolean>,
): Promise<RecleanResult | null> {
  const attemptId = randomUUID();
  const claim = await ctx.mutate(
    (d) => {
      const t = d.tasks.find((x) => x.id === taskId);
      const workers = t ? pick(d, t) : null;
      if (!t || !workers) return null;
      t.busy = { op: "close_task", attemptId, since: ctx.now() };
      return { task: t as LeadTask, workers };
    },
    { durable: true },
  );
  if (!claim) return null;
  return releasingClaim(ctx, taskId, attemptId, async () => {
    const inUse: string[] = [];
    const cleaned = await cleanupCopies(ctx, claim.task, claim.workers, {
      evictHolders: by === "user",
      stillOk: async (c) => {
        if (copyInUse(ctx, c.checkoutId, c.workers)) {
          inUse.push(...c.workers.map((w) => w.sessionId));
          return false;
        }
        return stillOk ? stillOk(c) : true;
      },
    });
    const result = { ...cleaned, inUse };
    await ctx.mutate((d) => {
      const t = d.tasks.find((x) => x.id === taskId);
      if (t?.busy?.attemptId === attemptId) delete t.busy;
      settle(d, ctx.now(), result);
    });
    return result;
  });
}

/** Off the store lock: the committed state names what is still referenced. */
async function sweepEvidenceNow(ctx: LeadCtx): Promise<void> {
  await sweepEvidence(ctx.deps.abDir, ctx.projectId, liveEvidenceIds(ctx.read().tasks));
}

export type CloseBy = "user" | "timer";

const midTurn = (ctx: LeadCtx, workerId: string): boolean =>
  ctx.deps.sessions.isRunning(workerId) && !ctx.deps.delivery.busDeliverable(workerId);

/** Whether a non-gone worker of the task is in the user's hands or mid-turn. An idle agent is stopped by the close. */
function workerLive(ctx: LeadCtx, d: LeadStoreState, taskId: string): boolean {
  return d.workers.some(
    (w) =>
      w.taskId === taskId &&
      !w.gone &&
      (w.inControl !== undefined || midTurn(ctx, w.sessionId)),
  );
}

/** Closes a finished task: stops its agents, cleans up its copies, records the close. The timer's claim re-checks every gate under the lock, so a user action between the scan and the claim wins; it returns null then. */
export async function closeFinishedTask(ctx: LeadCtx, taskId: string, by: CloseBy): Promise<CleanupResult | null> {
  const attemptId = randomUUID();
  const claim = await ctx.mutate(
    (d) => {
      let t: LeadTask;
      if (by === "user") {
        t = findTask(d, taskId);
        if (!isFinished(t)) throw new LeadRefusal("TASK_NOT_FINISHED", "Only a finished task can be closed.");
        notBusy(t);
      } else {
        const found = d.tasks.find((x) => x.id === taskId);
        if (!found) return null;
        const due = autoCloseDueAt(d, found);
        if (due === undefined || due > ctx.now() || found.busy || workerLive(ctx, d, found.id)) return null;
        t = found;
      }
      t.busy = { op: "close_task", attemptId, by, since: ctx.now() };
      const live = d.workers.filter((w) => w.taskId === t.id && !w.gone);
      for (const w of live) w.wantRunning = false;
      return { workers: live, task: t, days: cleanupPeriodDays(d) };
    },
    { durable: true },
  );
  if (!claim) return null;
  return releasingClaim(ctx, taskId, attemptId, async () => {
    await endWorkers(ctx, claim.workers);
    const result = await cleanupCopies(ctx, claim.task, claim.workers, { evictHolders: false });
    await ctx.mutate((d) => {
      const t = d.tasks.find((x) => x.id === taskId);
      if (!t || t.busy?.attemptId !== attemptId) return;
      const at = ctx.now();
      delete t.busy;
      t.closedAt = at;
      t.closedBy = by;
      t.branchesLeft = branchTexts([...result.branches, ...handedOverBranch(t)]);
      hist(t, at, "task_closed", by === "user" || claim.days === null ? "Task closed." : timerCloseText(claim.days));
      withdrawApprovals(d, at, (a) => a.taskId === t.id);
      resolveNeedsYou(d, at, (n) => n.taskId === t.id && n.kind !== "cleanup_held");
      resolveLeadQuestionsFor(d, at, t.id);
      ctx.idleTold.delete(t.id);
      // Control cannot be given back on a closed task, so a mark left here would hold a kept copy for good.
      for (const w of d.workers) if (w.taskId === t.id) delete w.inControl;
      // The timer retries a held copy and asks only after a day; a manual Close asks at once.
      if (by === "user") raiseCleanupHeld(d, at, t.id, result.held);
    });
    for (const w of claim.workers) {
      if (!isHandedOver(w)) continue;
      ctx.reports.delete(w.sessionId);
      ctx.fullReports.delete(w.sessionId);
    }
    // The inbox only holds what a worker saved for a citation that either was copied already or never will be.
    await removeEvidenceInbox(ctx.projectId, taskId);
    // The timer sweeps once after its whole pass.
    if (by === "user") await sweepEvidenceNow(ctx);
    else log.info({ taskId, days: claim.days, removed: result.removed, kept: result.kept.length, held: result.held.length }, "lead_task_auto_closed");
    return result;
  });
}

export async function closeTask(ctx: LeadCtx, actor: Actor, input: { taskId: string }): Promise<Result> {
  requireUser(actor, "close a task");
  const r = (await closeFinishedTask(ctx, input.taskId, "user"))!;
  return { removed: r.removed, kept: r.kept };
}

const stillHeld = (d: LeadStoreState, taskId: string): LeadWorker[] =>
  d.workers.filter((w) => w.taskId === taskId && !w.gone && w.cleanupHeldSince !== undefined);

async function retryHeldCleanups(ctx: LeadCtx, stopped: () => boolean): Promise<void> {
  const ids = ctx.read().tasks.filter((t) => t.closedAt !== undefined && !t.busy && stillHeld(ctx.read(), t.id).length > 0).map((t) => t.id);
  for (const id of ids) {
    if (stopped()) return;
    try {
      await recleanCopies(
        ctx,
        id,
        "timer",
        (d, t) => {
          const workers = stillHeld(d, id);
          return t.closedAt === undefined || t.busy || workers.length === 0 ? null : workers;
        },
        (d, at, result) => {
          const still = stillHeld(d, id);
          if (still.length === 0) {
            resolveNeedsYou(d, at, (n) => n.taskId === id && n.kind === "cleanup_held");
            return;
          }
          const carded = d.needsYou.some((n) => n.taskId === id && n.kind === "cleanup_held" && n.resolvedAt === undefined);
          const since = Math.min(...still.map((w) => w.cleanupHeldSince!));
          if (!carded && since + CLEANUP_HELD_CARD_MS <= at) raiseCleanupHeld(d, at, id, result.held);
        },
      );
    } catch (err) {
      ctx.deps.reportError(err, "lead:retryHeldCleanup");
    }
  }
}

/** A person can open their own session on a copy, so every session row counts, not only the task's agents. */
function copyInUse(ctx: LeadCtx, checkoutId: string | undefined, rows: readonly LeadWorker[]): boolean {
  const ids = new Set(rows.map((w) => w.sessionId));
  const paths = new Set(rows.map((w) => w.profile.checkoutPath));
  return (
    ctx.deps.sessions
      .list()
      .some((r) => (checkoutId ? r.checkoutId === checkoutId : ids.has(r.id)) && (ctx.deps.sessions.isRunning(r.id) || !r.archived)) ||
    ctx.read().workers.some((w) => w.inControl !== undefined && ownsCopy(w) && paths.has(w.profile.checkoutPath))
  );
}

/**
 * Looks again at the copies closed tasks had to leave. A copy that has become safe to remove goes only after a day of
 * being so at one commit, so that somebody working in that folder by hand does not lose it between two commits.
 */
async function recheckKeptCopies(ctx: LeadCtx, stopped: () => boolean): Promise<void> {
  const ids = ctx.read().tasks.filter((t) => t.closedAt !== undefined && !t.busy).map((t) => t.id);
  for (const id of ids) {
    if (stopped()) return;
    try {
      await recheckTaskCopies(ctx, id);
    } catch (err) {
      ctx.deps.reportError(err, "lead:recheckKeptCopies");
    }
  }
}

async function recheckTaskCopies(ctx: LeadCtx, taskId: string): Promise<void> {
  const state = ctx.read();
  const task = state.tasks.find((t) => t.id === taskId);
  const rows = state.workers.filter((w) => w.taskId === taskId && ownsCopy(w));
  if (!task || task.closedAt === undefined || task.busy || rows.length === 0) return;
  // A held copy is the retry's, together with every row that shares its folder.
  const heldPaths = new Set(rows.filter((w) => w.cleanupHeldSince !== undefined).map((w) => w.profile.checkoutPath));
  const unheld = copyGroups(ctx, rows.filter((w) => !heldPaths.has(w.profile.checkoutPath)));
  // Asked first because it costs no git, and it settles the copy.
  const idle = unheld.filter((g) => !copyInUse(ctx, g.checkoutId, g.workers));
  const copies = await inspectCopies(ctx, task, idle.flatMap((g) => g.workers));
  const now = ctx.now();
  /** Head each copy was seen at; null for one with nothing left on disk. */
  const due = new Map<string, string | null>();
  const marks = new Map<string, LeadWorker["copyFreeSince"]>(unheld.flatMap((g) => g.workers.map((w) => [w.sessionId, undefined])));
  for (const c of copies) {
    let mark: LeadWorker["copyFreeSince"];
    if (c.kind === "removed") for (const w of c.workers) due.set(w.sessionId, null);
    if (c.kind === "remove") {
      const head = await gitOut(ctx, c.worker.profile.checkoutPath, ["rev-parse", "HEAD"]);
      if (head !== null) {
        const seen = c.workers.find((w) => w.copyFreeSince?.head === head)?.copyFreeSince;
        mark = seen ?? { at: now, head };
        if (now - mark.at >= DAY_MS) for (const w of c.workers) due.set(w.sessionId, head);
      }
    }
    for (const w of c.workers) marks.set(w.sessionId, mark);
  }
  const differs = (w: LeadWorker): boolean => {
    if (!marks.has(w.sessionId)) return false;
    const next = marks.get(w.sessionId);
    return w.copyFreeSince?.at !== next?.at || w.copyFreeSince?.head !== next?.head;
  };
  if (rows.some(differs)) {
    await ctx.mutate((d) => {
      for (const w of d.workers) {
        if (!differs(w)) continue;
        const next = marks.get(w.sessionId);
        if (next) w.copyFreeSince = next;
        else delete w.copyFreeSince;
      }
    }, { silent: true });
  }
  if (due.size === 0) return;
  await recleanCopies(
    ctx,
    taskId,
    "timer",
    (d, t) => {
      const workers = d.workers.filter((w) => due.has(w.sessionId) && ownsCopy(w) && w.cleanupHeldSince === undefined);
      return t.closedAt === undefined || t.busy || workers.length === 0 ? null : workers;
    },
    () => {},
    async (c) => {
      if (c.kind === "removed") return true;
      if (c.kind !== "remove") return false;
      const cwd = c.worker.profile.checkoutPath;
      const head = await gitOut(ctx, cwd, ["rev-parse", "HEAD"]);
      return head !== null && c.workers.every((w) => due.get(w.sessionId) === head) && (await copyState(ctx.git, cwd)) === "clean";
    },
  );
}

// ---------------------------------------------------------------------------
// Copies a closed task left, as the user sees and removes them
// ---------------------------------------------------------------------------

interface SeenCopy {
  copy: LeadKeptCopy;
  /** Whether nothing is left of it: no folder and no record. */
  gone: boolean;
}

/** Entries of `status -z` output; a rename is followed by its old path, which is not a file of its own. */
function statusEntries(out: string): { code: string; path: string }[] {
  const parts = out.split("\0");
  const entries: { code: string; path: string }[] = [];
  for (let i = 0; i < parts.length; i++) {
    const entry = parts[i]!;
    if (entry.length < 4) continue;
    const code = entry.slice(0, 2);
    entries.push({ code, path: entry.slice(3) });
    if (/[RC]/.test(code)) i++;
  }
  return entries;
}

interface FolderWork {
  entries: { code: string; path: string }[];
  /** An entry that is a folder, so the number of entries is not a number of files. */
  hasFolder: boolean;
  /** Changes with the status and with what is in the files it names, since an edit to a file that is already dirty leaves the status as it was. */
  fingerprint: string;
}

/** Uncommitted work in a repository's folder, or null when git cannot list it. */
async function readWork(ctx: LeadCtx, cwd: string): Promise<FolderWork | null> {
  const listed = await ctx.git(cwd, ["status", "--porcelain=v1", "-uall", "-z"]);
  if (listed.exitCode !== 0) return null;
  const entries = statusEntries(listed.stdout);
  let hasFolder = false;
  const stats = await Promise.all(
    entries.map(async ({ path }) => {
      const full = join(cwd, path);
      const s = await lstat(full).catch(() => null);
      if (!s) return "-";
      if (!s.isDirectory()) return `${s.size}:${s.mtimeMs}`;
      hasFolder = true;
      return existsSync(join(full, ".git")) ? nestedRepository(ctx, full) : "-";
    }),
  );
  const staged = entries.some((e) => !/^[ ?]/.test(e.code)) ? (await ctx.git(cwd, ["diff", "--cached", "--raw", "--no-renames"])).stdout : "";
  return { entries, hasFolder, fingerprint: JSON.stringify([listed.stdout, staged, stats]) };
}

/** Status gives a repository inside a copy as one entry, but its commits and files go with the folder too. */
async function nestedRepository(ctx: LeadCtx, cwd: string): Promise<string> {
  const [head, refs, work] = await Promise.all([
    gitOut(ctx, cwd, ["rev-parse", "HEAD"]),
    gitOut(ctx, cwd, ["for-each-ref"]),
    readWork(ctx, cwd),
  ]);
  return JSON.stringify([head, refs, work?.fingerprint]);
}

/** Resolves the part of a path that still exists, so a missing folder compares equal however it was spelled. */
function realPath(path: string): string {
  try {
    return realpathSync.native(path);
  } catch {
    const up = dirname(path);
    return up === path ? path : join(realPath(up), basename(path));
  }
}

/** The commit Git still keeps for a copy whose own folder cannot say. */
async function registeredHead(ctx: LeadCtx, cwd: string): Promise<string | null> {
  const list = await ctx.git(ctx.projectPath, ["worktree", "list", "--porcelain", "-z"]);
  if (list.exitCode !== 0) return null;
  const path = realPath(cwd);
  const head = parseWorktreeList(list.stdout).find((w) => realPath(w.path) === path)?.head ?? null;
  // Git gives a commit of zeros for a branch that no longer exists.
  return head === null || /^0+$/.test(head) ? null : head;
}

async function describeCopy(ctx: LeadCtx, task: LeadTask, group: CopyGroup): Promise<SeenCopy> {
  const { checkoutId, worker, workers: rows } = group;
  const cwd = worker.profile.checkoutPath;
  const record = checkoutId ? await ctx.deps.worktrees.recordFor(ctx.projectId, checkoutId) : undefined;
  const exists = existsSync(cwd);
  const owned = record !== undefined && record.leadOwnerTaskId === task.id;
  const gone = !exists && !record;
  const held = rows.some((w) => w.cleanupHeldSince !== undefined);

  const [work, folderHead, tip] = await Promise.all([
    exists ? readWork(ctx, cwd) : null,
    exists ? gitOut(ctx, cwd, ["rev-parse", "HEAD"]) : null,
    branchTip(ctx, worker),
  ]);
  const state = work ? await changesState(ctx.git, cwd, work.entries.map((e) => e.code), held) : "unreadable";
  const head = folderHead ?? (record ? await registeredHead(ctx, cwd) : null);
  const ownBranch = head !== null && (await onOwnBranch(ctx, ctx.projectPath, tip, head));
  let looseCommit: string | undefined;
  if (head !== null && !ownBranch) {
    const holders = await ctx.git(ctx.projectPath, ["for-each-ref", "--contains", head, "--format=%(refname)", "refs/heads", "refs/remotes"]);
    if (holders.exitCode === 0 && holders.stdout.trim() === "") looseCommit = head;
  }
  // A removal that started deletes files as it goes, so one that is only missing is not the user's change.
  const changedFiles = work && !work.hasFolder ? work.entries.filter((e) => !(held && e.code === " D")).length : 0;

  // `held` comes after everything that says what would be lost, which the user must hear before they confirm.
  const reason: LeadKeptCopy["reason"] =
    gone ? "missing"
    : !owned ? (held && !record ? "held" : "unowned")
    : !exists ? "missing"
    : state === "unreadable" ? "unreadable"
    : state === "dirty" ? "uncommitted"
    : !ownBranch ? "no_branch"
    : held ? "held"
    : "free";
  return {
    gone,
    copy: {
      copyId: group.copyId,
      path: cwd,
      branch: worker.branch ?? null,
      reason,
      ...(reason === "uncommitted" && changedFiles > 0 ? { changedFiles } : {}),
      ...(looseCommit !== undefined && owned ? { looseCommit } : {}),
      inUse: copyInUse(ctx, checkoutId, rows),
      removable: owned || gone,
      seen: createHash("sha256").update(JSON.stringify([reason, head, work?.fingerprint ?? ""])).digest("hex").slice(0, 32),
    },
  };
}

const keptGroups = (ctx: LeadCtx, taskId: string): CopyGroup[] =>
  copyGroups(ctx, ctx.read().workers.filter((w) => w.taskId === taskId && ownsCopy(w)));

/** A closed task, which `findTask` refuses because it takes no more changes. */
function closedTask(state: LeadStoreState, taskId: string): LeadTask {
  const task = state.tasks.find((t) => t.id === taskId);
  if (!task) throw new LeadRefusal("UNKNOWN_TASK", `There is no task ${taskId}.`);
  if (task.closedAt === undefined) throw new LeadRefusal("TASK_NOT_FINISHED", "This task is not closed yet.");
  return task;
}

export async function listKeptCopies(ctx: LeadCtx, actor: Actor, input: { taskId: string }): Promise<LeadKeptCopies> {
  requireUser(actor, "look at the copies a task left");
  const task = closedTask(ctx.read(), input.taskId);
  // Git started in a folder that is being deleted would hold it on Windows, and the app asks again and again during a slow removal.
  notBusy(task);
  const copies: LeadKeptCopy[] = [];
  for (const group of keptGroups(ctx, task.id)) copies.push((await describeCopy(ctx, task, group)).copy);
  return { copies };
}

function refuseRemoval(seenBefore: string, now: SeenCopy["copy"]): void {
  if (!now.removable) throw new LeadRefusal("COPY_NOT_OWNED", "Antgrid cannot tell that this folder belongs to this task, so it will not remove it.");
  if (now.inUse) throw copyInUseRefusal();
  if (now.seen !== seenBefore) throw new LeadRefusal("COPY_CHANGED", "This folder has changed since you looked at it. Check it again.");
}

/** The user has seen what would be lost and confirmed, so this removes what the timer would keep. */
export async function removeKeptCopy(ctx: LeadCtx, actor: Actor, input: { taskId: string; copyId: string; seen: string }): Promise<Result> {
  requireUser(actor, "remove a copy");
  const attemptId = randomUUID();
  const task = await ctx.mutate(
    (d) => {
      const t = closedTask(d, input.taskId);
      notBusy(t);
      t.busy = { op: "close_task", attemptId, since: ctx.now() };
      return t;
    },
    { durable: true },
  );
  await releasingClaim(ctx, task.id, attemptId, async () => {
    const group = keptGroups(ctx, task.id).find((g) => g.copyId === input.copyId);
    if (!group) throw new LeadRefusal("COPY_NOT_FOUND", "That copy is no longer there.");
    const first = await describeCopy(ctx, task, group);
    refuseRemoval(input.seen, first.copy);
    const branch = group.worker.branch ?? "";
    const base = { workers: group.workers, worker: group.worker, branch, checkoutId: group.checkoutId };
    let copy: Copy;
    if (first.gone || group.checkoutId === undefined) {
      copy = { ...base, kind: "removed", branchLeft: branch !== "" && (await localBranchExists(ctx, branch)) };
    } else {
      const judged = (await inspectCopies(ctx, task, group.workers))[0];
      copy = { ...base, checkoutId: group.checkoutId, kind: "remove", mergedTip: judged?.kind === "remove" ? judged.mergedTip : null };
    }
    let refused: unknown;
    const result = await cleanupCopies(ctx, task, group.workers, {
      evictHolders: false,
      copies: [copy],
      keepOnFailure: true,
      stillOk: async () => {
        try {
          // The rows as they were before the removal marked them, so the mark alone does not read as a change.
          refuseRemoval(input.seen, (await describeCopy(ctx, task, group)).copy);
          return true;
        } catch (err) {
          refused = err;
          return false;
        }
      },
    });
    if (refused !== undefined) throw refused;
    if (result.held.length > 0) {
      throw new LeadRefusal("COPY_HELD", "The folder could not be removed. Close the programs that use it and try again.");
    }
    await ctx.mutate((d) => {
      const t = d.tasks.find((x) => x.id === task.id);
      if (t?.busy?.attemptId === attemptId) delete t.busy;
      if (stillHeld(d, task.id).length === 0) resolveNeedsYou(d, ctx.now(), (n) => n.taskId === task.id && n.kind === "cleanup_held");
    });
  });
  // The removal can let the store drop this old task, which leaves nothing to list.
  const after = ctx.read().tasks.find((t) => t.id === task.id);
  return { removed: 1, copies: after ? (await listKeptCopies(ctx, actor, { taskId: task.id })).copies : [] };
}

/** Finishes closes the user asked for that a restart cut short. Each claims its task before the first wait, so no request gets at a copy that is half removed. */
export function finishInterruptedCloses(ctx: LeadCtx, taskIds: readonly string[]): Promise<unknown> {
  return Promise.all(taskIds.map((id) => closeFinishedTask(ctx, id, "user").catch((err) => ctx.deps.reportError(err, "lead:finishClose"))));
}

/** One cleanup pass: retries held copies of closed tasks, looks again at the kept ones, then closes each finished task whose period has run out. */
export async function autoCloseFinished(ctx: LeadCtx, stopped: () => boolean): Promise<void> {
  const before = ctx.read();
  // Nothing to look after, and a project that never had an orchestrator must not get a store file.
  if (before.lead === null && before.tasks.length === 0) return;
  // Only a new grace moves a date the app shows.
  await ctx.mutate((d) => notePassStart(d, ctx.now()), { silent: unseenSince(before, ctx.now()) === undefined });
  await retryHeldCleanups(ctx, stopped);
  await recheckKeptCopies(ctx, stopped);
  const now = ctx.now();
  const state = ctx.read();
  const due = state.tasks.filter((t) => !t.busy && (autoCloseDueAt(state, t) ?? Infinity) <= now).map((t) => t.id);
  let closed = 0;
  for (const id of due) {
    if (stopped()) break;
    try {
      if (await closeFinishedTask(ctx, id, "timer")) closed += 1;
    } catch (err) {
      ctx.deps.reportError(err, "lead:autoClose");
    }
  }
  if (closed > 0) await sweepEvidenceNow(ctx);
}
