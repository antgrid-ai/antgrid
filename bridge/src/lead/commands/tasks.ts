// Task, goal and chat commands. Every command takes the actor, and only "user"
// may record user text: the one writer of it is module-private here, and
// authorization-feed.test.ts scans for every call site.

import { randomUUID } from "node:crypto";
import { logger } from "../../logger";
import { checkCitation, normalizeForCitation } from "../../safety/evidence";
import {
  DONE_AUTO_CLOSE_MS,
  LeadRefusal,
  MAX_GOALS_PER_TASK,
  NOW_TEXT_MAX,
  isReportOnly,
  TITLE_MAX,
  authorizes,
  shortTitle,
  type ClosePreview,
  type HistoryEvent,
  type LeadApproval,
  type LeadGoal,
  type LeadNeedsYou,
  type LeadStoreState,
  type LeadTask,
  type LeadTaskBase,
  type LeadWorker,
  type ProofSpec,
  type UserMessage,
} from "../contracts";
import { leadBranchStem, taskSlug } from "../branch-names";
import { commandsEqual, isSingleLineCommand } from "../command-match";
import { ring } from "../store";
import { proofLine as joinProofLine } from "../proof-runner";
import { renderLeadUser } from "../templates";
import { buildLeadTaskDetail, firstWords } from "../wire";
import type { LeadCtx } from "../service";
import { checkGoal, refreshFreshness } from "./proof";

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
  const t = state.tasks.find((x) => x.id === taskId && x.closedAt === undefined);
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

/** The only writer of user text. Module-private: a tool argument must never reach it. */
function recordUserText(
  draft: LeadStoreState,
  at: number,
  text: string,
  via: UserMessage["via"],
  taskId: string | null,
  binding: UserMessage["binding"],
): UserMessage {
  const m: UserMessage = { id: randomUUID(), at, text, via, taskId, binding };
  ring.userMessage(draft, m);
  return draft.userMessages.find((x) => x.id === m.id) ?? m;
}

/** The text of a hint is recorded through here so `commands/approvals.ts` never holds the writer itself. */
export function recordHintForUser(
  actor: Actor,
  draft: LeadStoreState,
  at: number,
  text: string,
  taskId: string,
): UserMessage {
  requireUser(actor, "send a hint");
  return recordUserText(draft, at, text, "hint", taskId, "explicit");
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

function messageById(state: LeadStoreState, id: string): UserMessage {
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

/** Runs after every state change that can free or take a slot. Lowering the
 *  limit never stops anything; it only blocks starts. */
export async function assignSlots(ctx: LeadCtx): Promise<void> {
  const started = await ctx.mutate((d) => {
    const used = () => d.tasks.filter((t) => t.state === "working" || t.state === "paused").length;
    const out: LeadTask[] = [];
    const at = ctx.now();
    const concurrency = d.lead?.concurrency ?? 1;
    for (const t of [...d.tasks].filter((x) => x.state === "queued").sort((a, b) => a.order - b.order)) {
      const dep = t.dependsOnTaskId ? d.tasks.find((x) => x.id === t.dependsOnTaskId) : undefined;
      const depOpen = dep !== undefined && !isFinished(dep);
      if (!depOpen && used() < concurrency && d.lead?.status !== "closed") {
        t.state = "working";
        t.startedAt = at;
        delete t.now;
        hist(t, at, "task_started", "Task started.");
        out.push(t);
      } else {
        const text = depOpen
          ? `Queued · Starts when ${dep.title} finishes`
          : "Queued · Starts when a slot frees up";
        t.now = { text: text.slice(0, NOW_TEXT_MAX), at, by: "bridge" };
      }
    }
    return out.map((t) => ({ title: t.title, goals: goalList(t), base: t.integration?.base ?? "" }));
  });
  for (const t of started) ctx.event("task_started", { t: t.title, goals: t.goals, base: t.base });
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
  }[];
  allowedCommands: { command: string; userMessageId: string }[];
  plan: { goal: number; text: string }[];
  dependsOnTaskId?: string;
  replaceDraftId?: string;
  base?: { branch: string; quote: string; userMessageId: string };
};

export async function createTask(ctx: LeadCtx, actor: Actor, input: CreateTaskInput): Promise<Result> {
  if (actor !== "lead") throw new LeadRefusal("NOT_THE_LEAD", "Only the lead proposes tasks.");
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
  // Best effort: a failing git must not stop the proposal.
  const fallback = await defaultBase(ctx).catch(() => null);
  return ctx.mutate((d) => {
    const at = ctx.now();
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
      draftOrder = old.order;
      draftId = old.id;
      oldBase = old.base;
    }
    if (input.dependsOnTaskId !== undefined && !d.tasks.some((t) => t.id === input.dependsOnTaskId && t.id !== draftId)) {
      throw new LeadRefusal("UNKNOWN_TASK", `There is no task ${input.dependsOnTaskId}.`);
    }

    const ids = new Set(input.userMessageIds);
    for (const id of ids) {
      const m = messageById(d, id);
      if (m.trimmed) throw new LeadRefusal("INVALID_ARGUMENT", "That message was cut short and cannot be a source.");
      if (m.via === "hint") throw new LeadRefusal("INVALID_ARGUMENT", "A hint cannot be the source of a task.");
      if (m.taskId !== null && m.taskId !== draftId) {
        throw new LeadRefusal("MESSAGE_NOT_BOUND", "This message already belongs to another task.");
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
    for (const p of input.plan) {
      if (p.goal >= input.goals.length) throw new LeadRefusal("INVALID_ARGUMENT", "A plan step names a goal that does not exist.");
    }

    if (draftId) {
      d.tasks = d.tasks.filter((t) => t.id !== draftId);
      // The replacement keeps the draft's id, so messages the user put on this
      // task stay with it; only the ones the lead bound itself and no longer
      // cites are let go.
      for (const m of d.userMessages) {
        if (m.taskId === draftId && m.binding === "lead" && !ids.has(m.id)) { m.taskId = null; m.binding = null; }
      }
    }
    let base: LeadTaskBase | undefined;
    let baseKept: string | undefined;
    if (oldBase?.by === "user") {
      base = oldBase;
      if (input.base && input.base.branch !== oldBase.branch) baseKept = oldBase.branch;
    } else if (input.base) {
      base = { branch: input.base.branch, by: "lead", at, quote: input.base.quote.slice(0, 500), sourceMessageId: input.base.userMessageId };
    } else if (oldBase?.by === "lead") {
      base = oldBase;
    } else if (fallback !== null) {
      base = { branch: fallback, by: "default", at };
    }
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
      })),
      allowedCommands: input.allowedCommands.map((a) => ({ command: a.command, sourceMessageId: a.userMessageId, at })),
      approvedCommands: [],
      plan: { steps: input.plan.map((p) => ({ goalId: goalIds[p.goal]!, text: p.text, state: "next" as const })) },
      ...(input.dependsOnTaskId ? { dependsOnTaskId: input.dependsOnTaskId } : {}),
      ...(base ? { base } : {}),
      stall: { noProgressTurnEnds: 0, stalls: 0, recentProgressKeys: [] },
      history: [],
      safeguards: [],
    };
    hist(task, at, "task_created", "Task proposed.");
    d.tasks.push(task);
    for (const mid of ids) {
      const m = messageById(d, mid);
      if (m.taskId === null) { m.taskId = id; m.binding = "lead"; }
    }
    return {
      taskId: id,
      state: "draft",
      base: task.base?.branch ?? null,
      baseBy: task.base?.by ?? null,
      ...(baseKept !== undefined
        ? { baseKept, note: `The user picked ${baseKept} on the draft card, so it stays. Ask the user to change it there.` }
        : {}),
    };
  });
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

export async function bindMessage(ctx: LeadCtx, actor: Actor, input: { userMessageId: string; taskId: string }): Promise<Result> {
  if (actor !== "lead") throw new LeadRefusal("NOT_THE_LEAD", "Only the lead binds messages.");
  return ctx.mutate((d) => {
    const m = messageById(d, input.userMessageId);
    const task = findTask(d, input.taskId);
    unfinished(task);
    if (m.binding === "explicit" || m.binding === "user_rebind") {
      throw new LeadRefusal("MESSAGE_NOT_BOUND", "The user chose this message's task.");
    }
    if (m.taskId !== null) throw new LeadRefusal("INVALID_ARGUMENT", "This message is already bound to a task.");
    if (m.via !== "chat") throw new LeadRefusal("INVALID_ARGUMENT", "Only a chat message can be bound.");
    m.taskId = task.id;
    m.binding = "lead";
    hist(task, ctx.now(), "message_bound", "A message was attached to this task.");
    return { bound: true };
  });
}

export async function addGoalTool(
  ctx: LeadCtx,
  actor: Actor,
  input: { taskId: string; title: string; ref?: string; quote: string; userMessageId: string; dependsOn?: string[]; proof: ProofSpec },
): Promise<Result> {
  if (actor !== "lead") throw new LeadRefusal("NOT_THE_LEAD", "Only the lead adds goals this way.");
  return ctx.mutate((d) => {
    const task = findTask(d, input.taskId);
    unfinished(task);
    const m = messageById(d, input.userMessageId);
    if (m.taskId !== task.id || m.trimmed || m.via === "hint") {
      throw new LeadRefusal("MESSAGE_NOT_BOUND", "Quote a message the user bound to this task.");
    }
    if (!quoteIn(input.quote, m.text)) {
      throw new LeadRefusal("QUOTE_NOT_FOUND", "The quote is not a verbatim part of the user's message.");
    }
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
    };
    task.goals.push(goal);
    hist(task, at, "goal_added", `Goal added: ${goal.title}`, goal.id);
    return { goalId: goal.id };
  });
}

export async function updatePlan(
  ctx: LeadCtx,
  actor: Actor,
  input: { taskId: string; steps: { goalId: string; text: string; state: "next" | "now" | "done" }[] },
): Promise<Result> {
  if (actor !== "lead") throw new LeadRefusal("NOT_THE_LEAD", "Only the lead changes the plan.");
  return ctx.mutate((d) => {
    const task = findTask(d, input.taskId);
    unfinished(task);
    for (const s of input.steps) {
      if (!task.goals.some((g) => g.id === s.goalId)) throw new LeadRefusal("UNKNOWN_GOAL", `There is no goal ${s.goalId} on this task.`);
    }
    const at = ctx.now();
    task.plan = { steps: input.steps };
    // Lifts the send gate only: three more idle turn-ends must still reach the second stall.
    task.stall = ctx.stall.onPlanUpdated(task.stall);
    hist(task, at, "plan_changed", "The plan changed.");
    return { changedAt: at };
  });
}

export async function setNow(ctx: LeadCtx, actor: Actor, input: { taskId: string; text: string }): Promise<Result> {
  if (actor !== "lead") throw new LeadRefusal("NOT_THE_LEAD", "Only the lead sets the status line.");
  if (/[\u0000-\u001f\u007f]/.test(input.text)) throw new LeadRefusal("INVALID_ARGUMENT", "The status line is one line without control characters.");
  return ctx.mutate((d) => {
    const task = findTask(d, input.taskId);
    unfinished(task);
    if (task.state !== "working" && task.state !== "paused") {
      throw new LeadRefusal("TASK_NOT_ACTIVE", "The task has not started, so its status line is Antgrid's.");
    }
    task.now = { text: input.text, at: ctx.now(), by: "lead" };
    return {};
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
    const rest = d.tasks.filter((t) => t.id !== taskId).sort((a, b) => a.order - b.order);
    let idx = rest.length;
    if (beforeTaskId !== null) {
      idx = rest.findIndex((t) => t.id === beforeTaskId);
      if (idx < 0) throw new LeadRefusal("UNKNOWN_TASK", `There is no task ${beforeTaskId}.`);
    }
    rest.splice(idx, 0, task);
    rest.forEach((t, i) => { t.order = i; });
    hist(task, ctx.now(), "task_moved", "The task moved in the queue.");
    return { title: task.title };
  });
  if (actor === "user") ctx.event("user_changed_task", { t: String(r.title), verb: "moved" });
  await assignSlots(ctx);
  return {};
}

export async function pauseTask(ctx: LeadCtx, actor: Actor, taskId: string): Promise<Result> {
  const r = await ctx.mutate((d) => {
    const task = findTask(d, taskId);
    notBusy(task);
    if (task.state !== "working") throw new LeadRefusal("TASK_NOT_ACTIVE", "Only a working task can be paused.");
    task.state = "paused";
    hist(task, ctx.now(), "task_paused", "Task paused.");
    return { title: task.title };
  });
  if (actor === "user") ctx.event("user_changed_task", { t: r.title, verb: "paused" });
  return {};
}

export async function resumeTask(ctx: LeadCtx, actor: Actor, taskId: string): Promise<Result> {
  const r = await ctx.mutate((d) => {
    const task = findTask(d, taskId);
    notBusy(task);
    if (task.state !== "paused") throw new LeadRefusal("TASK_NOT_ACTIVE", "Only a paused task can be resumed.");
    task.state = "working";
    hist(task, ctx.now(), "task_resumed", "Task resumed.");
    return { title: task.title };
  });
  if (actor === "user") ctx.event("user_changed_task", { t: r.title, verb: "resumed" });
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
    return { title };
  });
  if (actor === "user") ctx.event("user_changed_task", { t: r.title, verb: "renamed" });
  return {};
}

export async function dropGoal(ctx: LeadCtx, actor: Actor, goalId: string, taskId?: string): Promise<Result> {
  const r = await ctx.mutate((d) => {
    const { task, goal } = findGoal(d, goalId);
    if (taskId !== undefined && task.id !== taskId) throw new LeadRefusal("UNKNOWN_GOAL", `There is no goal ${goalId} on this task.`);
    unfinished(task);
    if (goal.state === "done") throw new LeadRefusal("GOAL_FINISHED", "A goal that is done cannot be dropped.");
    goal.state = "dropped";
    hist(task, ctx.now(), "goal_dropped", `Goal dropped: ${goal.title}`, goal.id);
    return { title: task.title, goal: goal.title };
  });
  if (actor === "user") ctx.event("user_changed_task", { t: r.title, verb: "dropped a goal from" });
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
  await ctx.mutate((d) => {
    const t = d.tasks.find((x) => x.id === input.taskId);
    if (!t || t.busy?.attemptId !== attemptId) return;
    const at = ctx.now();
    delete t.busy;
    t.state = "cancelled";
    t.finishedAt = at;
    delete t.hold;
    withdrawApprovals(d, at, (a) => a.taskId === t.id);
    resolveNeedsYou(d, at, (n) => n.taskId === t.id);
    hist(t, at, "task_cancelled", "Task cancelled. Copies and branches are kept.");
  });
  ctx.event("user_changed_task", { t: before.title, verb: "cancelled" });
  await assignSlots(ctx);
  return { cancelled: true };
}

/** Stops sessions the bridge itself decided to stop, so their exit raises nothing. */
export async function stopWorkerSessions(ctx: LeadCtx, ids: readonly string[]): Promise<void> {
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
  // A stopped agent can no longer take an answer, and the user or the Lead
  // caused the stop, so the card goes quietly.
  const asked = (n: LeadNeedsYou): boolean => n.kind === "worker_question" && n.workerId !== undefined && ids.includes(n.workerId);
  // Every write notifies the app, so a stop with no open question writes nothing.
  if (openNeedsYou(ctx.read(), asked)) await ctx.mutate((d) => resolveNeedsYou(d, ctx.now(), asked));
}

// ---------------------------------------------------------------------------
// Proof (report and commands arms; the runner is separate)
// ---------------------------------------------------------------------------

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
  const workers = state.workers.filter((w) => w.taskId === task.id && !w.gone && (w.goalIds.includes(goal.id) || proof.kind === "report"));
  let citation: string | undefined;
  let proofText: string | undefined;
  if (proof.kind === "report") {
    if (!input.citation) throw new LeadRefusal("CITATION_NOT_FOUND", "Quote the agent's own report in `citation`.");
    const hay = workers.flatMap((w) => ctx.reports.get(w.sessionId) ?? []);
    if (!checkCitation(input.citation, hay)) {
      throw new LeadRefusal("CITATION_NOT_FOUND", "The citation is not in any agent's report. Quote it verbatim.");
    }
    citation = input.citation;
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
    const live = found.task.goals.filter((g) => g.state !== "dropped");
    if (live.length > 0 && live.every((g) => g.state === "done")) {
      found.task.state = "done";
      found.task.finishedAt = at;
      found.task.doneSummary = input.summary.slice(0, 120);
      hist(found.task, at, "task_done", "Task done.");
      return { finished: found.task.title, proofLine: found.goal.proofLine ?? "" };
    }
    return { proofLine: found.goal.proofLine ?? "" };
  });
  ctx.noProofSeen.delete(goal.id);
  if (done.finished) {
    ctx.event("task_done", { t: String(done.finished) });
    await assignSlots(ctx);
  }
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
  for (const task of state.tasks.filter((t) => t.closedAt === undefined).sort((a, b) => a.order - b.order)) {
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
      stall: { noProgressTurnEnds: task.stall.noProgressTurnEnds, stalls: task.stall.stalls },
      workers: facts.map((f) => f.worker),
      openApprovals: state.approvals
        .filter((a) => a.taskId === task.id && a.state === "open")
        .map((a) => ({ id: a.id, command: a.command, state: a.state })),
      ...(task.dependsOnTaskId ? { dependsOnTaskId: task.dependsOnTaskId } : {}),
      base: (task.integration?.base ?? task.base?.branch)
        ? { branch: task.integration?.base ?? task.base!.branch, by: task.base?.by ?? "default" }
        : null,
      // Ids only: the question text reaches the Lead inside a fenced report.
      openQuestions: state.needsYou
        .filter((n) => !n.resolvedAt && n.kind === "worker_question" && n.taskId === task.id)
        .map((n) => ({ needsYouId: n.id, workerId: n.workerId, since: n.since })),
    });
  }
  return {
    nowMs: ctx.now(),
    lead: state.lead ? { concurrency: state.lead.concurrency, status: state.lead.status } : null,
    tasks,
    unboundMessages: state.userMessages
      .filter((m) => m.taskId === null && m.via === "chat")
      .slice(-30)
      .map((m) => ({ id: m.id, at: m.at, text: m.text })),
  };
}

// ---------------------------------------------------------------------------
// App actions: chat and drafts
// ---------------------------------------------------------------------------

function requireLeadOpen(state: LeadStoreState): void {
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
    const m = recordUserText(d, ctx.now(), input.text, "chat", task?.id ?? null, task ? "explicit" : null);
    return { id: m.id, text: input.text, title: task?.title };
  });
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
    m.taskId = to?.id ?? null;
    m.binding = "user_rebind";
    // A draft the lead made from this message alone has nothing left to start
    // once the message leaves, so it goes in the same write: a second request
    // from the app could lose the race with another device's Start.
    if (from && from.state === "draft" && from.id !== to?.id && !d.userMessages.some((x) => x.taskId === from.id)) {
      d.tasks = d.tasks.filter((t) => t.id !== from.id);
    }
    if (to) hist(to, ctx.now(), "message_rebound", "A message was moved to this task.");
    return { from: from?.title ?? "", t: to?.title ?? "" };
  });
  ctx.event("message_rebound", out);
  return {};
}

export async function startTask(ctx: LeadCtx, actor: Actor, input: { taskId: string }): Promise<Result> {
  requireUser(actor, "start a task");
  const draft = findTask(ctx.read(), input.taskId);
  if (draft.state !== "draft") throw new LeadRefusal("TASK_NOT_DRAFT", "This task has already started.");
  // Read outside the store lock: git can take as long as it likes.
  const pick = draft.base?.branch ?? (await defaultBase(ctx));
  if (pick && !(await localBranchExists(ctx, pick))) {
    throw new LeadRefusal("BASE_NOT_FOUND", `Branch ${pick} no longer exists. The user can pick another branch on the draft card.`);
  }
  if (!pick && !isReportOnly(draft)) throw new LeadRefusal("BASE_REQUIRED", BASE_REQUIRED_TEXT);
  const title = await ctx.mutate((d) => {
    requireLeadOpen(d);
    const t = findTask(d, input.taskId);
    if (t.state !== "draft") throw new LeadRefusal("TASK_NOT_DRAFT", "This task has already started.");
    if ((t.base?.branch ?? null) !== (draft.base?.branch ?? null)) throw new LeadRefusal("TASK_BUSY", "The task changed while it was starting. Try again.");
    if (!pick && !isReportOnly(t)) throw new LeadRefusal("BASE_REQUIRED", BASE_REQUIRED_TEXT);
    t.state = "queued";
    if (pick) t.integration = { base: pick, state: "pending" };
    return t.title;
  });
  await assignSlots(ctx);
  const after = findTask(ctx.read(), input.taskId);
  if (after.state === "queued") ctx.event("task_queued", { t: title, reason: after.now?.text ?? "waiting for a slot" });
  return { state: after.state };
}

export async function discardDraft(ctx: LeadCtx, actor: Actor, input: { taskId: string }): Promise<Result> {
  requireUser(actor, "discard a draft");
  await ctx.mutate((d) => {
    const t = findTask(d, input.taskId);
    if (t.state !== "draft") throw new LeadRefusal("TASK_NOT_DRAFT", "This task has already started.");
    d.tasks = d.tasks.filter((x) => x.id !== t.id);
    for (const m of d.userMessages) if (m.taskId === t.id) { m.taskId = null; m.binding = null; }
  });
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
      const m = recordUserText(d, at, e.title, "add_goal", t.id, "explicit");
      g.title = e.title.slice(0, TITLE_MAX);
      g.quote = e.title.slice(0, 500);
      g.sourceMessageId = m.id;
    }
    const remove = new Set(input.removeGoalIds ?? []);
    if (remove.size > 0) {
      t.goals = t.goals.filter((g) => !remove.has(g.id));
      for (const g of t.goals) g.dependsOn = g.dependsOn.filter((x) => !remove.has(x));
      t.plan.steps = t.plan.steps.filter((s) => !remove.has(s.goalId));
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
    const m = recordUserText(d, at, input.text, "add_goal", t.id, "explicit");
    const goal: LeadGoal = {
      id: randomUUID(),
      title: input.text.slice(0, TITLE_MAX),
      ref: `G${t.goals.length + 1}`,
      quote: input.text.slice(0, 500),
      sourceMessageId: m.id,
      addedAt: at,
      addedAfterStart: t.startedAt !== undefined,
      dependsOn: [],
      proof: { kind: "report" },
      state: "open",
      evidence: [],
    };
    t.goals.push(goal);
    hist(t, at, "goal_added", `Goal added by the user: ${goal.title}`, goal.id);
    return { goalId: goal.id, title: goal.title, t: t.title, started: t.startedAt !== undefined };
  });
  if (out.started) ctx.event("goal_added_by_user", { g: out.title, t: out.t });
  return { goalId: out.goalId };
}

export async function addToTask(ctx: LeadCtx, actor: Actor, input: { taskId: string; text: string }): Promise<Result> {
  requireUser(actor, "add to a task");
  const out = await ctx.mutate((d) => {
    requireLeadOpen(d);
    const t = findTask(d, input.taskId);
    unfinished(t);
    if (d.userMessages.filter((m) => m.taskId === t.id).length >= MAX_BOUND_MESSAGES) {
      throw new LeadRefusal("TASK_FULL", "This task has as many messages as it can hold. Start a new task.");
    }
    const m = recordUserText(d, ctx.now(), input.text, "add_to_task", t.id, "explicit");
    return { id: m.id, title: t.title };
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
    return { t: task.title, g: goal.title };
  });
  await assignSlots(ctx);
  ctx.event("goal_added_by_user", { g: out.g, t: out.t });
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
