// get_state: the Lead's one read of the record. Every mode must fit
// GET_STATE_RESULT_CHARS, so what does not fit is cut in a fixed order and each
// cut is stated in `omitted`.

import {
  GET_STATE_FINISHED_CHARS,
  GET_STATE_OLD_MESSAGE_CHARS,
  GET_STATE_RESULT_CHARS,
  LeadRefusal,
  hasAnswer,
  isHandedOver,
  sharesProjectFolder,
  workerPlace,
  type LeadDoneRecord,
  type LeadAnswer,
  type LeadAnswers,
  type LeadHandOver,
  type LeadStoreState,
  type LeadTask,
  type LeadWorker,
  type UserMessage,
} from "../contracts";
import { holdsReport, readAnswers } from "../answers";
import { autoCloseDueAt } from "../cleanup-rules";
import { leadReportingDecisions, liveDecisionsFor, projectDecisions, unusedDecisions } from "../decisions";
import { LeadDoneLog, liveBranches, mergedTargets } from "../done-log";
import { openUserWaits } from "../lead-advert";
import { readCustomInstructions } from "../../custom-instructions";
import type { LeadCtx } from "../service";
import { lastReportAt, queuedCause, slotUsage } from "../slots";
import { stopAt } from "../stops";
import { firstUnfinishedDep, isOpenItem, itemReady, keepGoingWaits, openTodoItems, positionOf } from "../todo-order";
import { handOverWaitsFor } from "./hand-over";
import { currentBranch, isUntriaged, type Result } from "./tasks";

const DIRTY_FILES_MAX = 50;
/** Stands for changed files git could not list; never a count of one. */
const UNKNOWN_CHANGES = ["?"];
const MESSAGES_SHOWN_MAX = 30;
const SEARCH_MATCHES_MAX = 100;
/** Every search reads the files again, on the thread that also carries the terminals. */
const SEARCH_ANSWERS_MAX = 100;
const SEARCH_ANSWERS_CHARS = 4_000_000;
/** The first sizes the kept answers of a task are cut to, together; the rest of the record gives way before the smaller ones. */
const ANSWER_CHARS = [20_000, 10_000, 4_000];
/** Room kept for the `omitted` sentences while the rest is being cut. */
const NOTE_RESERVE = 4_000;
const LIMIT = GET_STATE_RESULT_CHARS - NOTE_RESERVE;

type Row = Record<string, unknown>;

/** The size the Lead's tool call returns. */
const sizeOf = (result: unknown): number => JSON.stringify({ ok: true, result }).length;
const jsonLength = (v: unknown): number => JSON.stringify(v).length;

export async function getState(ctx: LeadCtx, input: { taskIds?: string[]; messageIds?: string[]; search?: string } = {}): Promise<Result> {
  if ([input.taskIds, input.messageIds, input.search].filter((v) => v !== undefined).length > 1) {
    throw new LeadRefusal("INVALID_ARGUMENT", "Pass only one of taskIds, messageIds or search.");
  }
  if (input.taskIds !== undefined) return readTasks(ctx, input.taskIds);
  if (input.messageIds !== undefined) return readMessages(ctx, input.messageIds);
  if (input.search !== undefined) return searchTasks(ctx, input.search);
  return overview(ctx);
}

// ---------------------------------------------------------------------------
// One task
// ---------------------------------------------------------------------------

async function workerFacts(ctx: LeadCtx, task: LeadTask, w: LeadWorker): Promise<Row> {
  const report = ctx.reports.get(w.sessionId);
  const lastReport = report && report.length > 0 && w.lastReportAt !== undefined
    ? { lastReport: { at: w.lastReportAt, text: report[report.length - 1]! } }
    : {};
  // A closed task's copies are gone, so there is nothing for git to read.
  if (task.closedAt !== undefined) {
    return { workerId: w.sessionId, tool: w.tool, branch: w.branch, ...(w.gone ? { gone: true } : {}), ...lastReport };
  }
  const session = {
    running: ctx.deps.sessions.isRunning(w.sessionId),
    wantRunning: w.wantRunning,
    inControl: w.inControl !== undefined,
  };
  if (workerPlace(w) === "read_only_folder") {
    // The folder is the user's: its commits and changes are not this worker's, so they say nothing about it.
    return { workerId: w.sessionId, tool: w.tool, branch: null, folder: "works in the project folder, no branch", ...lastReport, ...session };
  }
  const base = task.base?.branch;
  const handedOver = isHandedOver(w);
  const cwd = w.profile.checkoutPath;
  const [head, counts, status, liveBranch] = await Promise.all([
    ctx.git(cwd, ["rev-parse", "HEAD"]),
    base ? ctx.git(cwd, ["rev-list", "--left-right", "--count", `${base}...HEAD`]) : Promise.resolve(undefined),
    ctx.git(cwd, ["status", "--porcelain=v1", "-uall"]),
    handedOver ? currentBranch(ctx, cwd) : Promise.resolve(w.branch),
  ]);
  let behind = 0;
  let ahead = 0;
  if (counts && counts.exitCode === 0) {
    const [b, a] = counts.stdout.trim().split(/\s+/);
    behind = Number.parseInt(b ?? "0", 10) || 0;
    ahead = Number.parseInt(a ?? "0", 10) || 0;
  }
  const changed = status.exitCode !== 0 ? UNKNOWN_CHANGES : status.stdout.split("\n").filter((l) => l.length > 0).map((l) => l.slice(3));
  return {
    workerId: w.sessionId,
    tool: w.tool,
    branch: liveBranch,
    ...(handedOver ? { handedOver: true, folder: `the user's own session, in ${sharesProjectFolder(w) ? "their project folder, so what follows may include other work" : "its own copy"}` } : {}),
    headSha: head.exitCode === 0 ? head.stdout.trim() : null,
    // A session of the user's was cut from no base the task knows.
    ...(handedOver ? {} : { aheadOfBase: ahead, behindBase: behind }),
    dirtyFiles: changed.slice(0, DIRTY_FILES_MAX),
    ...(changed.length > DIRTY_FILES_MAX ? { moreDirtyFiles: changed.length - DIRTY_FILES_MAX } : {}),
    ...lastReport,
    ...session,
  };
}

const handOverView = (ctx: LeadCtx, h: LeadHandOver): Row => ({
  sessionId: h.sessionId,
  step: h.step,
  ...(h.step === "waiting" ? { waitingFor: handOverWaitsFor(ctx, h) } : {}),
  ...(h.failed ? { failed: h.failed } : {}),
});

async function taskRecord(ctx: LeadCtx, state: LeadStoreState, waits: ReturnType<typeof openUserWaits>, task: LeadTask) {
  const workers = await Promise.all(
    state.workers
      .filter((w) => w.taskId === task.id && (task.closedAt !== undefined || !w.gone))
      .map((w) => workerFacts(ctx, task, w)),
  );
  const closesAt = autoCloseDueAt(state, task);
  const stopped = stopAt(task);
  return {
    id: task.id,
    title: task.title,
    state: task.state,
    order: task.order,
    ...(task.busy ? { busy: task.busy.op } : {}),
    ...(task.reopenedAfterDone ? { reopenedAfterDone: true } : {}),
    ...(task.finishedAt !== undefined ? { finishedAt: task.finishedAt } : {}),
    ...(closesAt !== undefined ? { closesAt } : {}),
    ...(task.closedAt !== undefined ? { closedAt: task.closedAt } : {}),
    ...(isOpenItem(task) ? { toDoItem: true } : {}),
    goals: task.goals.map((g): Row => ({
      id: g.id,
      title: g.title,
      state: g.state,
      proof: g.proof,
      expects: g.expects,
      dependsOn: g.dependsOn,
      ...(g.state === "done" && g.proofLine !== undefined ? { proofLine: g.proofLine } : {}),
      // The report itself goes with its agent, so this can be the only record of what was found.
      ...(g.state === "done" && g.citation !== undefined ? { provedBy: g.citation } : {}),
      ...(g.needsEvidence ? { needsEvidence: true } : {}),
      ...(g.stop && g.state !== "dropped" ? { stop: { kind: g.stop.kind, ...(g.stop.passedAt !== undefined ? { passed: true } : {}) } } : {}),
      ...(g.evidence && g.evidence.length > 0 ? { evidence: g.evidence.map((e) => ({ name: e.name, bytes: e.bytes })) } : {}),
    })),
    ...(stopped ? { atStop: { goalId: stopped.id, kind: stopped.stop!.kind } } : {}),
    ...(hasAnswer(task) ? { answerKept: true } : {}),
    ...(task.noBranch ? { noBranch: true, folder: "works in the user's project folder, no branch, changes nothing" } : {}),
    ...(task.handOver ? { handOver: handOverView(ctx, task.handOver) } : {}),
    ...(task.todos?.link ? { link: task.todos.link } : {}),
    ...(task.hold ? { hold: task.hold } : {}),
    stall: { noProgressTurnEnds: task.stall.noProgressTurnEnds },
    now: task.now ? { text: task.now.text, by: task.now.by, at: task.now.at } : null,
    decisions: liveDecisionsFor(state, task.id).map(decisionView),
    leadQuestions: leadCards(state, task.id),
    ...(task.wake ? { wake: { dueAt: task.wake.dueAt, note: task.wake.note } } : {}),
    ...(task.waitingOn !== undefined ? { waitingOn: task.waitingOn } : {}),
    ...(task.waitingOnTaskId !== undefined ? { waitingOnTaskId: task.waitingOnTaskId } : {}),
    ...(task.state === "queued" ? { queuedBecause: queuedCause(state, task).cause } : {}),
    waitingOnUser: waits.filter((w) => w.taskId === task.id).map((w) => w.label),
    afterTaskIds: task.afterTaskIds,
    workers,
    openApprovals: state.approvals
      .filter((a) => a.taskId === task.id && a.state === "open")
      .map((a) => ({ id: a.id, command: a.command, state: a.state })),
    base: task.base ? { branch: task.base.branch, by: task.base.by } : null,
    ...(task.newBranch ? { newBranch: task.newBranch.name } : {}),
    ...(task.pr ? { pr: { url: task.pr.url, at: task.pr.at } } : {}),
    // Ids only: the question text reaches the Lead inside a fenced report.
    openQuestions: state.needsYou
      .filter((n) => !n.resolvedAt && n.kind === "worker_question" && n.taskId === task.id)
      .map((n) => ({ needsYouId: n.id, workerId: n.workerId, since: n.since, waitsOn: n.waitsOn ?? "user" })),
  };
}

type TaskRecord = Awaited<ReturnType<typeof taskRecord>>;

const doneRecords = (ctx: LeadCtx): LeadDoneRecord[] =>
  new LeadDoneLog(ctx.deps.abDir, ctx.projectId).page(0, Number.MAX_SAFE_INTEGER).rows;

/** Undefined also when the file cannot be read, which must not fail the rest of a read. */
function keptAnswers(ctx: LeadCtx, taskId: string): LeadAnswers | undefined {
  try {
    const kept = readAnswers(ctx.deps.abDir, ctx.projectId, taskId);
    // Which report is newest is the app's question.
    return kept && { ...kept, answers: kept.answers.map(({ at: _at, ...answer }) => answer) };
  } catch {
    return undefined;
  }
}

function decisionView(d: LeadStoreState["decisions"][number]) {
  return {
    id: d.id,
    text: d.text,
    quote: d.quote,
    userMessageId: d.sourceMessageId,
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
// Cuts
// ---------------------------------------------------------------------------

const clipped = (text: string, max: number, what: string): string =>
  text.length <= max ? text : `${text.slice(0, max)} [cut: ${text.length - max} more characters of this ${what} are not shown]`;

/** Keeps both ends: a report leads with its claim and ends with what was not done. */
function clipMiddle(text: string, max: number, what = "report", rest = "read_agent_history reads the agent's chat"): string {
  if (text.length <= max) return text;
  const head = Math.ceil(max * 0.4);
  const tail = max - head;
  return `${text.slice(0, head)}\n[cut: ${text.length - max} characters of this ${what} left out here; ${rest}]\n${text.slice(-tail)}`;
}

const stripDoneGoals = (goals: Row[]): number => {
  let n = 0;
  for (let i = 0; i < goals.length; i++) {
    const g = goals[i]!;
    if (g.state !== "done" || g.expects === undefined) continue;
    goals[i] = { id: g.id, title: g.title, state: g.state, ...(g.stop ? { stop: g.stop } : {}) };
    n++;
  }
  return n;
};

const countDirtyFiles = (workers: Row[]): number => {
  let n = 0;
  for (const w of workers) {
    const files = w.dirtyFiles as string[] | undefined;
    if (!files || files.length === 0 || files[0] === UNKNOWN_CHANGES[0]) continue;
    w.dirtyFileCount = files.length + ((w.moreDirtyFiles as number | undefined) ?? 0);
    delete w.dirtyFiles;
    delete w.moreDirtyFiles;
    n++;
  }
  return n;
};

const bareDecision = (d: Row): Row => ({ id: d.id, text: d.text, userMessageId: d.userMessageId });

/** Replaces entries from the end until the whole result fits; returns how many changed. */
function shrinkFromEnd<T>(list: T[], to: (item: T) => T, result: unknown, limit = LIMIT): number {
  let size = sizeOf(result);
  let n = 0;
  for (let i = list.length - 1; i >= 0 && size > limit; i--) {
    const next = to(list[i]!);
    size -= jsonLength(list[i]) - jsonLength(next);
    list[i] = next;
    n++;
  }
  return n;
}

/** Removes entries from one end until the whole result fits; returns how many went. */
function dropUntilFits(list: unknown[], result: unknown, from: "start" | "end" = "end", keep = 0): number {
  let size = sizeOf(result);
  let n = 0;
  while (size > LIMIT && list.length > keep) {
    const gone = from === "end" ? list.pop() : list.shift();
    size -= jsonLength(gone) + 1;
    n++;
  }
  return n;
}

const withOmitted = (notes: readonly string[], body: Row): Result => (notes.length > 0 ? { omitted: notes, ...body } : body);

// ---------------------------------------------------------------------------
// Overview
// ---------------------------------------------------------------------------

/** What still waits on somebody for this task, by id; keys with nothing open are left out. */
function openThings(state: LeadStoreState, taskId: string): Row {
  const cards = state.needsYou.filter((n) => n.resolvedAt === undefined && n.taskId === taskId);
  const openCards = cards.filter((n) => n.kind !== "worker_question").map((n) => ({ needsYouId: n.id, kind: n.kind }));
  const agentQuestions = cards
    .filter((n) => n.kind === "worker_question")
    .map((n) => ({ needsYouId: n.id, workerId: n.workerId, waitsOn: n.waitsOn ?? "user" }));
  const openApprovals = state.approvals
    .filter((a) => a.taskId === taskId && a.state === "open")
    .map((a) => ({ id: a.id, command: clipped(a.command, 120, "command") }));
  return {
    ...(openCards.length > 0 ? { openCards } : {}),
    ...(openApprovals.length > 0 ? { openApprovals } : {}),
    ...(agentQuestions.length > 0 ? { agentQuestions } : {}),
  };
}

function finishedEntry(state: LeadStoreState, task: LeadTask): { row: Row; open: boolean } {
  const branches = [...new Set(liveBranches(state, task.id))];
  const closesAt = autoCloseDueAt(state, task);
  const waiting = openThings(state, task.id);
  const unfinishedGoals = task.goals.filter((g) => g.state !== "done" && g.state !== "dropped").map((g) => ({ id: g.id, title: g.title }));
  return {
    open: Object.keys(waiting).length + unfinishedGoals.length > 0,
    row: {
      id: task.id,
      title: task.title,
      finishedAt: task.finishedAt,
      ...(hasAnswer(task) ? { answerKept: true } : {}),
      ...(closesAt !== undefined ? { closesAt } : {}),
      ...(task.pr ? { pr: task.pr.url } : {}),
      ...(branches.length === 1 ? { branch: branches[0] } : branches.length > 1 ? { branches } : {}),
      ...waiting,
      ...(unfinishedGoals.length > 0 ? { unfinishedGoals } : {}),
    },
  };
}

/** The finished entries that fit `budget`: those with something open first, then the newest. */
function pickFinished(all: { row: Row; open: boolean }[], budget: number): { row: Row; open: boolean }[] {
  const kept = new Set<number>();
  let size = 2;
  for (const open of [true, false]) {
    for (let i = 0; i < all.length; i++) {
      const e = all[i]!;
      if (e.open !== open) continue;
      const cost = jsonLength(e.row) + 1;
      // One oversized open entry must not push out the other open ones.
      if (size + cost > budget) {
        if (open) continue;
        break;
      }
      size += cost;
      kept.add(i);
    }
  }
  return all.filter((_, i) => kept.has(i));
}

async function overview(ctx: LeadCtx): Promise<Result> {
  const state = ctx.read();
  const waits = openUserWaits(state);
  const unclosed = state.tasks.filter((t) => t.closedAt === undefined && !isOpenItem(t));
  const open = unclosed.filter((t) => t.state !== "done").sort((a, b) => a.order - b.order);
  const tasks: Row[] = [];
  for (const task of open) {
    const record = await taskRecord(ctx, state, waits, task);
    for (const w of record.workers) {
      const report = w.lastReport as { at: number } | undefined;
      if (report) w.lastReport = { at: report.at };
    }
    for (const g of record.goals) delete g.provedBy;
    tasks.push(record);
  }

  let finished = unclosed
    .filter((t) => t.state === "done")
    .sort((a, b) => (b.finishedAt ?? 0) - (a.finishedAt ?? 0))
    .map((t) => finishedEntry(state, t));
  const finishedTotal = finished.length;
  const finishedIds = finished.map((e) => e.row.id as string);
  const openTotal = finished.filter((e) => e.open).length;
  let finishedCompacted = false;
  if (jsonLength(finished.map((e) => e.row)) > GET_STATE_FINISHED_CHARS) {
    finishedCompacted = true;
    for (const e of finished) {
      delete e.row.closesAt;
      const title = e.row.title as string;
      if (title.length > 24) e.row.title = `${title.slice(0, 23)}…`;
    }
    finished = pickFinished(finished, GET_STATE_FINISHED_CHARS);
  }

  const allItems = openTodoItems(state).map((t): Row => {
    const b = t.todos!;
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
      ...(b.link ? { link: b.link } : {}),
      goals: t.goals.filter((g) => g.state !== "dropped").map((g) => ({ title: g.title })),
    };
  });

  const untriagedAll = state.userMessages.filter(isUntriaged);
  const unboundAll = state.userMessages.filter((m) => m.taskId === null && m.via === "chat" && !isUntriaged(m));
  const untriagedMessages: Row[] = untriagedAll.slice(-MESSAGES_SHOWN_MAX).map((m) => ({ id: m.id, at: m.at, taskId: m.taskId, text: m.text }));
  const messageCuts = new Set<Row>();
  const unboundMessages: Row[] = unboundAll.slice(-MESSAGES_SHOWN_MAX).map((m) => {
    const row: Row = { id: m.id, at: m.at, text: clipped(m.text, GET_STATE_OLD_MESSAGE_CHARS, "message") };
    if (m.text.length > GET_STATE_OLD_MESSAGE_CHARS) messageCuts.add(row);
    return row;
  });

  const bl = state.todos;
  const lead = state.lead;
  const usage = slotUsage(state);
  const waitingPlan = bl.plans.find((p) => p.status === "waiting");
  const finishedTasks = finished.map((e) => e.row);
  const shownFinished = new Set(finishedTasks.map((r) => r.id));
  const moreFinishedTaskIds = finishedIds.filter((id) => !shownFinished.has(id));
  const projectViews: Row[] = projectDecisions(state).map(decisionView);
  const reportingViews: Row[] = leadReportingDecisions(state).map(decisionView);
  const unusedViews: Row[] = unusedDecisions(state).map(decisionView);
  const chatQuestions: Row[] = leadCards(state, null);
  const recentlyDismissed = state.tasks
    .filter((t) => t.todos?.dropped !== undefined)
    .sort((a, b) => b.todos!.dropped!.at - a.todos!.dropped!.at)
    .slice(0, 10)
    .map((t) => t.title);
  const todos = {
    keepGoing: bl.keepGoing,
    keepGoingWaits: keepGoingWaits(state, ctx.leadAvailable()),
    ...(bl.replanPending ? { replanPendingFor: bl.replanPending.taskId } : {}),
    ...(waitingPlan ? { waitingPlanId: waitingPlan.id } : {}),
    imports: bl.imports.map((i) => ({ ...(i.path !== undefined ? { path: i.path } : {}), ...(i.url !== undefined ? { url: i.url } : {}), at: i.at })),
    suggestionsWaiting: allItems.filter((i) => i.state === "suggested").length,
    recentlyDismissed,
    items: allItems,
  };
  const read = readCustomInstructions(ctx.deps.abDir);
  const instructions = read.ok && read.text !== "" ? read : undefined;
  if (instructions) ctx.customInstructionsShown(instructions.revision);
  const body = {
    nowMs: ctx.now(),
    // Never cut below: after a handover or a compaction this can be the only copy the Lead has.
    ...(instructions ? { customInstructions: instructions.text } : {}),
    slots: {
      used: usage.used,
      limit: usage.limit,
      limitSetBy: "user",
      holders: usage.holders.map((h) => ({ taskId: h.id, title: h.title, lastReportAt: lastReportAt(state, h.id) ?? null })),
    },
    lead: lead
      ? {
          concurrency: lead.concurrency,
          workerMode: lead.workerMode,
          quietPushes: lead.quietPushes ?? [],
          status: lead.status,
          ...(lead.unavailable ? { unavailable: { reason: lead.unavailable.reason, resetsAt: lead.unavailable.resetsAt ?? null } } : {}),
        }
      : null,
    tasks,
    finishedTasks,
    moreFinishedTaskIds: moreFinishedTaskIds as string[] | undefined,
    projectDecisions: projectViews,
    reportingDecisions: reportingViews,
    unusedDecisions: unusedViews,
    chatQuestions,
    untriagedMessages,
    todos,
    unboundMessages,
  };

  const notes: string[] = [];
  const note = (n: number, text: string) => {
    if (n > 0) notes.push(text);
  };
  const over = () => sizeOf(body) > GET_STATE_RESULT_CHARS;
  // Each step runs only while the result is still too large, so the order is the order of what is given up.
  // A note that is already certain needs its room too, also when nothing else is cut.
  const noted =
    messageCuts.size > 0 || untriagedAll.length > untriagedMessages.length || unboundAll.length > unboundMessages.length || finishedCompacted;
  let cutting = noted ? sizeOf(body) > LIMIT : over();
  const step = (run: () => void) => {
    if (cutting && sizeOf(body) > LIMIT) run();
  };

  step(() => {
    const n = tasks.reduce((sum, t) => sum + stripDoneGoals(t.goals as Row[]), 0);
    note(n, `${n} done goals are listed without what they expected and their evidence; get_state with taskIds reads them.`);
  });
  step(() => {
    const n = tasks.reduce((sum, t) => sum + countDirtyFiles(t.workers as Row[]), 0);
    note(n, `The changed file names of ${n} agents are given as a count; get_state with taskIds lists them.`);
  });
  const clipMessages = (max: number) => {
    for (const m of [...untriagedMessages, ...unboundMessages]) {
      const next = clipped(state.userMessages.find((x) => x.id === m.id)!.text, max, "message");
      // The mark adds length, and a message may already be cut shorter than this step asks.
      if (next.length >= (m.text as string).length) continue;
      m.text = next;
      messageCuts.add(m);
    }
  };
  step(() => clipMessages(1_000));
  step(() => {
    let n = 0;
    for (const item of allItems) {
      const goals = item.goals as unknown[];
      if (goals.length === 0) continue;
      item.goalCount = goals.length;
      delete item.goals;
      n++;
    }
    note(n, `The goals of ${n} to-do items are given as a count; get_state with taskIds reads them.`);
  });
  step(() => {
    const shared = new Set(projectViews.map((d) => d.id));
    let n = 0;
    for (const t of tasks) {
      const all = t.decisions as Row[];
      t.decisions = all.filter((d) => !shared.has(d.id));
      n += all.length - (t.decisions as Row[]).length;
    }
    note(n, "Tasks list only their own decisions; the project-wide ones are in projectDecisions and hold for every task.");
  });
  /** Oldest first, each leaving its id behind so taskIds can still read it. */
  const finishedToIds = (alsoOpen: boolean) => {
    let size = sizeOf(body);
    for (let i = finished.length - 1; i >= 0 && size > LIMIT; i--) {
      if (finished[i]!.open && !alsoOpen) continue;
      const { row } = finished[i]!;
      size -= jsonLength(row) - jsonLength(row.id);
      finished.splice(i, 1);
      finishedTasks.splice(i, 1);
      moreFinishedTaskIds.push(row.id as string);
    }
    moreFinishedTaskIds.sort((a, b) => finishedIds.indexOf(a) - finishedIds.indexOf(b));
  };
  step(() => finishedToIds(false));
  step(() => clipMessages(200));
  step(() => {
    let n = 0;
    const bare = (list: Row[]) => {
      for (let i = 0; i < list.length; i++) {
        if (list[i]!.quote === undefined) continue;
        list[i] = bareDecision(list[i]!);
        n++;
      }
    };
    for (const t of tasks) bare(t.decisions as Row[]);
    for (const list of [projectViews, reportingViews, unusedViews]) bare(list);
    note(n, `${n} decisions are listed without the user's quoted words; get_state with taskIds reads a task's decisions in full.`);
  });
  step(() => {
    const n = shrinkFromEnd(tasks, (t) => ({
      id: t.id,
      title: t.title,
      state: t.state,
      goalIds: (t.goals as Row[]).map((g) => g.id),
      ...openThings(state, t.id as string),
    }), body);
    note(n, `${n} unfinished tasks are listed only by id, title, state, goal ids and what is open on them; get_state with taskIds reads them in full.`);
  });
  step(() => void dropUntilFits(moreFinishedTaskIds, body));
  step(() => {
    const n = dropUntilFits(unusedViews, body) + dropUntilFits(reportingViews, body) + dropUntilFits(projectViews, body);
    note(n, `${n} project-level decisions are not listed, and no call reads them here.`);
  });
  step(() => {
    const n = shrinkFromEnd(chatQuestions, (q) => ({ needsYouId: q.needsYouId, since: q.since }), body);
    note(n, `${n} of your open questions in the chat are listed by id only.`);
  });
  step(() => {
    const n = shrinkFromEnd(allItems, (i) => ({ id: i.id, position: i.position, title: i.title, state: i.state }), body);
    note(n, `${n} to-do items are listed only by id, position, title and state; get_state with taskIds reads them.`);
  });
  step(() => {
    const n = dropUntilFits(allItems, body);
    note(n, `${n} to-do items at the end of the list are not listed; get_state with search finds them by words from their titles or goals.`);
  });
  let olderUntriaged = untriagedAll.length - untriagedMessages.length;
  let olderUnbound = unboundAll.length - unboundMessages.length;
  step(() => {
    olderUntriaged += dropUntilFits(untriagedMessages, body, "start", 5);
    olderUnbound += dropUntilFits(unboundMessages, body, "start", 5);
  });
  step(() => {
    const n = shrinkFromEnd(tasks, (t) => ({ id: t.id, title: t.title, state: t.state, ...openThings(state, t.id as string) }), body);
    note(n, `${n} unfinished tasks are listed without goal ids; get_state with taskIds reads them.`);
  });
  step(() => {
    const n = shrinkFromEnd(tasks, (t) => ({ id: t.id }), body);
    const waiting = tasks.slice(tasks.length - n).filter((t) => Object.keys(openThings(state, t.id as string)).length > 0).length;
    note(
      n,
      `${n} unfinished tasks are listed by id only` +
        `${waiting > 0 ? `, ${waiting} of them with open cards, approvals or agent questions` : ""}; get_state with taskIds reads them.`,
    );
  });
  step(() => finishedToIds(true));
  step(() => void dropUntilFits(moreFinishedTaskIds, body));
  step(() => {
    const n = todos.imports.length + recentlyDismissed.length;
    todos.imports.length = 0;
    recentlyDismissed.length = 0;
    note(n, `${n} imported files or links and dismissed to-do titles are not listed.`);
  });
  step(() => {
    const n = dropUntilFits(tasks, body);
    note(n, `${n} unfinished tasks are not listed at all; get_state with search finds them by words from their titles or goals.`);
  });

  const cutShown = [...untriagedMessages, ...unboundMessages].filter((m) => messageCuts.has(m)).length;
  if (cutShown > 0) {
    notes.push(
      `${cutShown} of the user's messages in untriagedMessages and unboundMessages are cut short where marked; get_state with messageIds reads them in full. Never quote across a cut mark.`,
    );
  }
  if (olderUntriaged > 0) notes.push(`${olderUntriaged} older messages you have not dealt with are not listed.`);
  if (olderUnbound > 0) notes.push(`${olderUnbound} older messages that belong to no task are not listed.`);
  if (finishedCompacted) notes.push("Finished entries leave out closesAt and the ends of long titles; get_state with taskIds reads them.");
  if (finished.length < finishedTotal) {
    const openGone = openTotal - finished.filter((e) => e.open).length;
    const unlisted = finishedTotal - finished.length - moreFinishedTaskIds.length;
    notes.push(
      `${finishedTotal - finished.length} of ${finishedTotal} finished tasks are not in finishedTasks` +
        `${openGone > 0 ? `, ${openGone} of them with something still open` : ""}.` +
        `${moreFinishedTaskIds.length > 0 ? ` moreFinishedTaskIds gives ${moreFinishedTaskIds.length} of them by id, newest first; get_state with taskIds reads them.` : ""}` +
        `${unlisted > 0 ? ` ${unlisted} are not listed at all; get_state with search finds them by words from their titles or goals.` : ""}`,
    );
  }
  if (moreFinishedTaskIds.length === 0) delete body.moreFinishedTaskIds;
  return withOmitted(notes, body);
}

// ---------------------------------------------------------------------------
// taskIds
// ---------------------------------------------------------------------------

/** The most each text may take of `max` together; what a short one leaves goes to the longer ones. */
function evenShare(texts: readonly string[], max: number): number {
  const lengths = texts.map((t) => t.length).sort((a, b) => a - b);
  let left = max;
  for (const [i, n] of lengths.entries()) {
    const share = Math.floor(left / (lengths.length - i));
    if (n > share) return share;
    left -= n;
  }
  return max;
}

/** Cuts the kept answers to each size in turn, together, until the result fits. */
function cutAnswers(row: Row, full: readonly LeadAnswer[] | undefined, body: Row, sizes: readonly number[]): void {
  if (!full) return;
  for (const max of sizes) {
    if (sizeOf(body) <= LIMIT) return;
    const share = evenShare(full.map((a) => a.text), max);
    row.answers = full.map((a) => ({ ...a, text: clipMiddle(a.text, share, "answer", "the user can read all of it in the app") }));
  }
}

/** Makes one record that is too large on its own fit, reports first. */
function shrinkRecord(record: TaskRecord, body: Row, notes: string[], answers: readonly LeadAnswer[] | undefined): void {
  const goals = record.goals as Row[];
  const workers = record.workers as Row[];
  const over = () => sizeOf(body) > LIMIT;
  const reports = workers.flatMap((w) => {
    const last = w.lastReport as { text?: string } | undefined;
    return last?.text !== undefined ? [last as { text: string }] : [];
  });
  const full = reports.map((r) => r.text);
  // Answers over this size are what is too large, and cutting the reports first would lose them for nothing.
  cutAnswers(record, answers, body, ANSWER_CHARS.slice(0, 1));
  for (const max of [3_000, 1_500, 600, 200]) {
    if (!over()) break;
    reports.forEach((r, i) => (r.text = clipMiddle(full[i]!, max)));
  }
  if (reports.some((r, i) => r.text !== full[i])) {
    notes.push("The agents' reports on this task are cut where marked; read_agent_history reads an agent's chat.");
  }
  cutAnswers(record, answers, body, ANSWER_CHARS.slice(1));
  if (over() && stripDoneGoals(goals) > 0) notes.push("Done goals are listed without what they expected and their evidence.");
  if (over() && countDirtyFiles(workers) > 0) notes.push("Changed file names are given as a count.");
  if (over()) {
    record.decisions = record.decisions.map(bareDecision) as typeof record.decisions;
    notes.push("Decisions are listed without the user's quoted words.");
  }
  if (over()) {
    for (const g of goals) {
      if (typeof g.expects === "string") g.expects = clipped(g.expects, 80, "expectation");
      if (g.evidence) delete g.evidence;
    }
    notes.push("What goals expect is cut where marked, and their evidence is left out.");
  }
  if (over()) {
    const n = dropUntilFits(workers, body, "start", 1);
    if (n > 0) notes.push(`${n} older agents of this task are not listed.`);
  }
  for (const [list, what] of [
    [record.openApprovals, "open approvals"],
    [record.openQuestions, "agent questions"],
    [record.leadQuestions, "of your open questions"],
  ] as const) {
    const n = over() ? dropUntilFits(list, body, "start") : 0;
    if (n > 0) notes.push(`${n} older ${what} on this task are not listed.`);
  }
}

async function readTasks(ctx: LeadCtx, ids: readonly string[]): Promise<Result> {
  const state = ctx.read();
  const waits = openUserWaits(state);
  const asked = [...new Set(ids)];
  const stored = new Map(state.tasks.map((t) => [t.id, t]));
  // All that is left of a task the store dropped is its done record, worth reading here only for its answer.
  const recorded = new Map((asked.every((id) => stored.has(id)) ? [] : doneRecords(ctx)).filter((r) => r.noBranch && r.answer).map((r) => [r.id, r]));
  const found = asked.filter((id) => stored.has(id) || recorded.has(id));
  const notFound = asked.filter((id) => !found.includes(id));
  if (found.length === 0) {
    throw new LeadRefusal("UNKNOWN_TASK", `There is no task ${notFound.join(", ")}. Call get_state to see the current ids.`);
  }
  const tasks: Row[] = [];
  const body = { nowMs: ctx.now(), tasks, ...(notFound.length > 0 ? { notFound } : {}) };
  const notes: string[] = [];
  for (let i = 0; i < found.length; i++) {
    const id = found[i]!;
    const task = stored.get(id);
    const record = task ? await taskRecord(ctx, state, waits, task) : undefined;
    const row: Row = record ?? recordRow(recorded.get(id)!);
    const kept = row.answerKept ? keptAnswers(ctx, id) : undefined;
    if (kept) {
      delete row.answerKept;
      row.answers = kept.answers;
      if (kept.olderDropped) row.olderAnswersDropped = true;
      for (const w of record?.workers ?? []) {
        const last = w.lastReport as { at: number } | undefined;
        const report = ctx.fullReports.get(w.workerId as string)?.at(-1)?.text;
        // The whole report is in an answer, and a cut copy says to ask the agent for the rest.
        if (last && report !== undefined && holdsReport(kept, report)) w.lastReport = { at: last.at };
      }
    }
    tasks.push(row);
    if (sizeOf(body) <= LIMIT) continue;
    if (tasks.length === 1) {
      if (record) shrinkRecord(record, body, notes, kept?.answers);
      cutAnswers(row, kept?.answers, body, record ? [1_000] : [...ANSWER_CHARS, 1_000]);
      if (kept && row.answers !== kept.answers) {
        notes.push("The kept answers are cut where marked.");
        const n = dropUntilFits(row.answers as LeadAnswer[], body, "start", 1);
        if (n > 0) notes.push(`${n} older kept answers of this task are not listed.`);
      }
      continue;
    }
    tasks.pop();
    const rest = found.slice(i);
    notes.push(`${rest.length} of the tasks asked for did not fit; call get_state again with taskIds ${rest.join(", ")}.`);
    break;
  }
  return withOmitted(notes, body);
}

// ---------------------------------------------------------------------------
// messageIds
// ---------------------------------------------------------------------------

function messageView(m: UserMessage): Row {
  return {
    id: m.id,
    at: m.at,
    taskId: m.taskId,
    text: m.text,
    ...(m.alsoTaskIds && m.alsoTaskIds.length > 0 ? { alsoTaskIds: m.alsoTaskIds } : {}),
    ...(m.trimmed ? { trimmed: true } : {}),
    ...(m.handOver ? { handOver: m.handOver } : {}),
  };
}

function readMessages(ctx: LeadCtx, ids: readonly string[]): Result {
  const state = ctx.read();
  const asked = [...new Set(ids)];
  const found = asked.flatMap((id) => state.userMessages.find((m) => m.id === id) ?? []);
  const notFound = asked.filter((id) => !found.some((m) => m.id === id));
  if (found.length === 0) {
    throw new LeadRefusal("UNKNOWN_MESSAGE", `There is no message ${notFound.join(", ")}. Call get_state to see the current ids.`);
  }
  const messages: Row[] = [];
  const body = { nowMs: ctx.now(), messages, ...(notFound.length > 0 ? { notFound } : {}) };
  const notes: string[] = [];
  for (let i = 0; i < found.length; i++) {
    const row = messageView(found[i]!);
    messages.push(row);
    if (sizeOf(body) <= LIMIT) continue;
    if (messages.length === 1) {
      // Escaping can make a text several times its own length, so the cut is found by trying.
      for (let max = found[i]!.text.length; max > 0 && sizeOf(body) > LIMIT; ) {
        max = Math.floor(max * 0.9);
        row.text = clipped(found[i]!.text, max, "message");
      }
      notes.push(`Message ${found[i]!.id} is too large to show in full and is cut where marked. Never quote across a cut mark.`);
      continue;
    }
    messages.pop();
    const rest = found.slice(i).map((m) => m.id);
    notes.push(`${rest.length} of the messages asked for did not fit; call get_state again with messageIds ${rest.join(", ")}.`);
    break;
  }
  const trimmed = messages.filter((m) => m.trimmed).map((m) => m.id);
  if (trimmed.length > 0) notes.push(`Antgrid kept only the opening of these messages: ${trimmed.join(", ")}.`);
  return withOmitted(notes, body);
}

// ---------------------------------------------------------------------------
// search
// ---------------------------------------------------------------------------

interface Match {
  at: number;
  row: Row;
}

/** Where a closed task's work is, as its done record has it. */
function whereWork(r: LeadDoneRecord): Row {
  return {
    ...(r.summary ? { summary: r.summary } : {}),
    ...(r.branches.length > 0 ? { branches: r.branches } : {}),
    ...(r.mergedInto.length > 0 ? { mergedInto: r.mergedInto } : {}),
    ...(r.pr ? { pr: r.pr } : {}),
    ...(r.noBranch ? { noBranch: true } : {}),
    ...(r.noBranch && r.answer ? { answerKept: true } : {}),
  };
}

/** A task the store has dropped, as its done record has it. */
const recordRow = (r: LeadDoneRecord): Row => ({
  id: r.id,
  title: r.title,
  state: r.state,
  closed: true,
  finishedAt: r.finishedAt,
  recordOnly: true,
  ...whereWork(r),
});

/** The text a stored task can be found by. */
function searchableParts(state: LeadStoreState, t: LeadTask, record: LeadDoneRecord | undefined): string[] {
  const branches = t.closedAt !== undefined ? (t.branchesLeft ?? record?.branches ?? []) : liveBranches(state, t.id);
  return [
    t.title,
    t.doneSummary ?? "",
    ...branches,
    t.newBranch?.name ?? "",
    t.pr?.url ?? "",
    ...mergedTargets(t),
    ...t.goals.flatMap((g) => [g.title, g.quote]),
    ...state.decisions.filter((d) => d.taskId === t.id).flatMap((d) => [d.text, d.quote]),
  ];
}

function searchTasks(ctx: LeadCtx, search: string): Result {
  const state = ctx.read();
  const words = search.toLowerCase().split(/\s+/).filter((w) => w.length > 0);
  if (words.length === 0) throw new LeadRefusal("INVALID_ARGUMENT", "Give search at least one word.");
  const hit = (parts: readonly string[]): boolean => {
    const hay = parts.join("\n").toLowerCase();
    return words.every((w) => hay.includes(w));
  };
  const records = doneRecords(ctx);
  const recordById = new Map(records.map((r) => [r.id, r]));
  const matches: Match[] = [];
  /** Not found by anything else, so their answers have to be read. */
  const unread: { parts: string[]; match: Match }[] = [];
  const consider = (parts: string[], match: Match): void => {
    if (hit(parts)) matches.push(match);
    else if (match.row.answerKept) unread.push({ parts, match });
  };
  for (const t of state.tasks) {
    const record = t.closedAt !== undefined ? recordById.get(t.id) : undefined;
    consider(searchableParts(state, t, record), {
      at: t.finishedAt ?? t.lastActivityAt ?? t.createdAt,
      row: {
        id: t.id,
        title: t.title,
        state: t.state,
        closed: t.closedAt !== undefined,
        ...(t.finishedAt !== undefined ? { finishedAt: t.finishedAt } : {}),
        ...(hasAnswer(t) ? { answerKept: true } : {}),
        ...(record ? whereWork(record) : {}),
      },
    });
  }
  // The store drops old closed tasks; the done record is all that is left of them.
  const stored = new Set(state.tasks.map((t) => t.id));
  const gone = records.filter((r) => !stored.has(r.id));
  for (const r of gone) {
    consider([r.title, r.summary ?? "", ...r.branches, ...r.mergedInto, r.pr ?? ""], { at: r.finishedAt, row: recordRow(r) });
  }
  unread.sort((a, b) => b.match.at - a.match.at);
  let answersRead = 0;
  for (let chars = 0; answersRead < Math.min(unread.length, SEARCH_ANSWERS_MAX) && chars < SEARCH_ANSWERS_CHARS; answersRead++) {
    const { parts, match } = unread[answersRead]!;
    const texts = keptAnswers(ctx, match.row.id as string)?.answers.flatMap((a) => [...a.goals.map((g) => g.title), a.text]) ?? [];
    chars += texts.reduce((n, t) => n + t.length, 0);
    if (hit([...parts, ...texts])) matches.push(match);
  }
  matches.sort((a, b) => b.at - a.at);
  const shown = matches.slice(0, SEARCH_MATCHES_MAX).map((m) => m.row);
  const body = { nowMs: ctx.now(), searched: state.tasks.length + gone.length, matches: shown as Row[], ...(matches.length === 0 ? { note: "No task matched all of these words." } : {}) };
  dropUntilFits(shown, body);
  const notes: string[] = [];
  if (shown.length < matches.length) {
    notes.push(`${matches.length - shown.length} more matching tasks are not shown; add words to narrow the search.`);
  }
  if (answersRead < unread.length) {
    notes.push(
      `One search reads at most ${SEARCH_ANSWERS_MAX} kept answers, or ${SEARCH_ANSWERS_CHARS / 1_000_000} million characters of them, newest first; the answers of ${unread.length - answersRead} older tasks were not searched.`,
    );
  }
  if (shown.some((r) => r.recordOnly)) {
    notes.push(
      "Matches marked recordOnly are long closed: taskIds cannot read them, and what the match holds is all that is kept of them" +
        `${shown.some((r) => r.recordOnly && r.answerKept) ? ", except that taskIds reads the answers of one marked answerKept" : ""}.`,
    );
  }
  return withOmitted(notes, body);
}
